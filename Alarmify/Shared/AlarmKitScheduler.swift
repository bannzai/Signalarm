import ActivityKit
import AlarmKit
import Foundation
import SwiftUI

/// 整理の判定に使う、登録済みアラームの見え方。AlarmKit の `Alarm` が準拠し、ユニットテストはメモリ上の値を渡す
/// (`Alarm` は外部から生成できないため、判定ロジックはこのプロトコル越しに書く)
protocol RegisteredAlarm: Sendable {
    var id: UUID { get }
    /// 固定日時のアラームの発火時刻。繰り返し・カウントダウンのアラームでは nil
    var fixedFireDate: Date? { get }
    /// 鳴動中かどうか。鳴っている最中のアラームは整理で取り消さない
    var isAlerting: Bool { get }
}

extension Alarm: RegisteredAlarm {
    var fixedFireDate: Date? {
        if case .fixed(let fireDate)? = schedule { return fireDate }
        return nil
    }

    var isAlerting: Bool {
        state == .alerting
    }
}

/// `AlarmKitScheduler` が依存する外部リソース。
/// 実体は `AlarmManager.shared` と App Group の UserDefaults で、ユニットテストはメモリ上の実装に差し替える
/// (`AlarmManager.shared` はテストホストで権限の状態に左右され、`Alarm` は外部から生成できないため)。
/// `@unchecked` なのは UserDefaults がスレッドセーフ (Apple のドキュメント) でありながら Sendable 注釈を持たないため
struct AlarmSchedulerDependencies: @unchecked Sendable {
    /// 登録済みアラーム。取得に失敗したら throw する
    var registeredAlarms: @Sendable () throws -> [any RegisteredAlarm]
    /// 固定日時のアラームを 1 件登録する。引数は (id, 発火日時, タイトル, 鳴らす音のファイル名)。ファイル名が nil なら標準のアラーム音
    var schedule: @Sendable (UUID, Date, String, String?) async throws -> Void
    var cancel: @Sendable (UUID) throws -> Void
    /// 利用者が登録したアラーム音と、その割り当て
    var sounds: AlarmSoundStore
    /// タイトル (`AlarmTitleStore`) と適用結果の報告キュー (`AlarmApplyReportQueue`) の保存先
    var userDefaults: UserDefaults
    /// 保存先の書き換えを app 本体と Extension の間で直列化するロック
    var storeLock: SharedStoreLock
    /// 指示の反映を app 本体と Extension の間で 1 件ずつにするロック
    var applyLock: SharedStoreLock
    /// 最後に反映した指示の世代の記録
    var generations: AlarmGenerationStore
    var now: @Sendable () -> Date

    /// 実体の AlarmKit に登録する依存
    static let live = AlarmSchedulerDependencies(
        registeredAlarms: { try AlarmManager.shared.alarms },
        schedule: { id, fireDate, title, soundFileName in
            let attributes = AlarmAttributes<AlarmifyAlarmMetadata>(
                presentation: AlarmPresentation(alert: AlarmKitScheduler.alert(title: title)),
                metadata: AlarmifyAlarmMetadata(title: title),
                tintColor: .signal
            )
            _ = try await AlarmManager.shared.schedule(
                id: id,
                configuration: .alarm(
                    schedule: .fixed(fireDate),
                    attributes: attributes,
                    sound: AlarmKitScheduler.sound(fileName: soundFileName)
                )
            )
        },
        cancel: { id in try AlarmManager.shared.cancel(id: id) },
        sounds: .shared,
        userDefaults: AppGroup.userDefaults,
        storeLock: .appGroup,
        applyLock: .alarmApply,
        generations: .appGroup,
        now: { .now }
    )
}

/// AlarmKit への登録・取消。app 本体と Notification Service Extension の両方から同じ経路で呼ぶ
enum AlarmKitScheduler {
    static var authorizationState: AlarmManager.AuthorizationState {
        AlarmManager.shared.authorizationState
    }

    static func requestAuthorization() async throws -> AlarmManager.AuthorizationState {
        try await AlarmManager.shared.requestAuthorization()
    }

    /// 登録済みアラーム。取得に失敗した場合は空 (表示用途のため例外にしない)
    static var alarms: [Alarm] {
        (try? AlarmManager.shared.alarms) ?? []
    }

    /// 登録済みアラームの変化 (登録・取消・発火)。別プロセス (Notification Service Extension) からの登録も AlarmKit 側で 1 つに合流して届くため、
    /// ホームはこれを購読して push で届いたアラームをその場で表示に反映する
    static var alarmUpdates: some AsyncSequence<[Alarm], Never> {
        AlarmManager.shared.alarmUpdates
    }

    /// AlarmRequest を AlarmKit に反映し、結果 (登録できた / 失敗した / 取り消した) を報告キューへ積む。
    /// 同じ id の再 schedule は登録し直し (取消 → 登録) で上書きするため、同じ指示の再送は冪等。
    /// 同じ id で先に反映した指示より古い指示は、反映も報告もせずに捨てる。世代の無い指示は比べずに反映する。
    /// 登録は途中で中断するため、反映を 1 件ずつ行う。前の反映を待ちきれずに重なった時も最後の指示の状態になるよう、
    /// 指示を反映の前に記録し、反映を終えた後に新しい指示が記録されていれば、その指示を反映し直す。
    /// 登録に失敗したら前の記録へ戻す。取り消しでは失敗しても戻さない
    /// (登録より先に届いた取り消しは、未登録の id の取り消しとして失敗し得て、登録済みの一覧も取得できないことがあるが、その後に届く古い登録は捨てる必要があるため)。
    /// 報告キューは push の到着元 (Notification Service Extension / background push / 開発者メニュー) を問わず app 本体がバックエンドへ送る
    /// - Parameter dependencies: 既定は AlarmKit と App Group の実体。差し替えるのはテストだけ
    /// - Returns: 反映したら true、古い指示として捨てるか、反映中に届いた新しい指示へ戻したら false
    @discardableResult
    static func apply(_ request: AlarmRequest, dependencies: AlarmSchedulerDependencies = .live) async throws -> Bool {
        try await dependencies.applyLock.withLockAcrossSuspension {
            let record = request.generation.map {
                AlarmGenerationStore.Record(id: request.id.uuidString, date: $0, action: request.action, fireDate: request.fireDate, title: request.title, silent: request.silent, soundName: request.soundName, tokenID: request.tokenID)
            }
            let previous = record.flatMap { dependencies.generations.save(record: $0, now: dependencies.now()) }
            if let record, let previous, record.date < previous.date { return false }
            do {
                try await reflect(id: request.id, action: request.action, fireDate: request.fireDate, title: request.title, silent: request.silent, soundName: request.soundName, tokenID: request.tokenID, hasGeneration: record != nil, dependencies: dependencies)
            } catch {
                if let record, await reflectNewerInstruction(record: record, id: request.id, dependencies: dependencies) { return false }
                report(id: request.id, action: request.action, fireDate: request.fireDate, error: error, dependencies: dependencies)
                if let record, record.action == .schedule {
                    dependencies.generations.revert(record: record, previous: previous) {
                        (try? dependencies.registeredAlarms())?.contains { $0.id == request.id && $0.fixedFireDate == request.fireDate } == true
                    }
                }
                throw error
            }
            if let record {
                // 同じ世代の送り直しが重なって失敗し、記録を戻していることがある
                _ = dependencies.generations.save(record: record, now: dependencies.now())
                if await reflectNewerInstruction(record: record, id: request.id, dependencies: dependencies) { return false }
            }
            report(id: request.id, action: request.action, fireDate: request.fireDate, error: nil, dependencies: dependencies)
            return true
        }
    }

    /// 新旧を比べずに 1 件の指示を AlarmKit に反映する。fireDate の無い登録は何もしない
    /// - Parameter hasGeneration: 世代のある指示か
    private static func reflect(id: UUID, action: AlarmRequest.Action, fireDate: Date?, title: String?, silent: Bool, soundName: String?, tokenID: String?, hasGeneration: Bool, dependencies: AlarmSchedulerDependencies) async throws {
        switch action {
        case .schedule:
            guard let fireDate else { return }
            try await schedule(id: id, fireDate: fireDate, title: title, silent: silent, soundName: soundName, tokenID: tokenID, acceptsOverlappingRegistration: hasGeneration, dependencies: dependencies)
        case .cancel:
            try cancel(id: id, dependencies: dependencies)
        }
    }

    /// 指示 record の反映を終えるまでの間に、アラーム id へのより新しい指示が記録されていれば、record の反映で上書きした状態をその指示の状態に戻す。
    /// 新しい指示を受けた側が失敗し、記録を戻して失敗を報告していることがあるため、戻せた指示は記録し直して、適用できたと報告する。
    /// 戻せなかった時は、新しい指示を受けた側が先に適用できたと報告していることがあるため、失敗を報告する
    /// - Returns: より新しい指示があったら true
    private static func reflectNewerInstruction(record: AlarmGenerationStore.Record, id: UUID, dependencies: AlarmSchedulerDependencies) async -> Bool {
        var reflected = record
        while let latest = dependencies.generations.latest(id: record.id), latest.date > reflected.date {
            do {
                try await reflect(id: id, action: latest.action, fireDate: latest.fireDate, title: latest.title, silent: latest.silent, soundName: latest.soundName, tokenID: latest.tokenID, hasGeneration: true, dependencies: dependencies)
                _ = dependencies.generations.save(record: latest, now: dependencies.now())
                report(id: id, action: latest.action, fireDate: latest.fireDate, error: nil, dependencies: dependencies)
            } catch {
                report(id: id, action: latest.action, fireDate: latest.fireDate, error: error, dependencies: dependencies)
            }
            reflected = latest
        }
        return reflected.date > record.date
    }

    /// 指示の適用結果を報告キューへ積む。error が nil なら適用できた結果、あれば失敗の結果
    private static func report(id: UUID, action: AlarmRequest.Action, fireDate: Date?, error: (any Error)?, dependencies: AlarmSchedulerDependencies) {
        AlarmApplyReportQueue(userDefaults: dependencies.userDefaults, lock: dependencies.storeLock).enqueue(AlarmApplyReport(
            alarmID: id,
            action: action,
            result: error == nil ? .applied : .failed,
            error: error.map { String($0.localizedDescription.prefix(AlarmApplyReport.maxErrorLength)) },
            occurredAt: dependencies.now(),
            fireAt: fireDate
        ))
    }

    /// タイトルの無いアラームを鳴らす時の、AlarmKit のアラーム画面のタイトル。
    /// AlarmKit の `AlarmPresentation.Alert` の `title` は非 Optional の `LocalizedStringResource` で省略できない (iOS 26 SDK の AlarmKit.swiftinterface の `init(title:...)`)。
    /// 空文字を渡した時のシステムの画面は確かめていないため、どのアプリのアラームか分かる製品名にする。
    /// アプリの画面 (次に鳴るアラーム・登録済みの一覧・履歴) はこの値を使わず、どれも「タイトルなし」と出す
    static let untitledAlertTitle = "Signalarm"

    /// 無音の音源のファイル名 (生成: `scripts/generate_silent_alarm_sound.py`)。
    /// AlarmKit に音を消す指定は無いため、無音のファイルを音に指定する。実機で、音は鳴らずバイブは動くことを確かめた (#288)。
    /// `AlertSound.named` が探すのはアプリのバンドルか Library/Sounds
    /// (https://developer.apple.com/documentation/activitykit/alertconfiguration/alertsound/named(_:) )。
    /// Notification Service Extension から登録した時にどちらのバンドルを探すかは文書に無いため、両方のターゲットに入れる
    static let silentSoundFileName = "SilentAlarm.caf"

    /// ファイル名が指す音を AlarmKit に渡す形にする。nil なら AlarmKit の標準のアラーム音
    static func sound(fileName: String?) -> AlertConfiguration.AlertSound {
        fileName.map { .named($0) } ?? .default
    }

    /// 固定日時のアラームを登録する。同じ id が登録済みなら取り消してから登録する。
    /// 登録の前に発火済み・過去日時のアラームを整理し、外部サービスからの登録で AlarmKit の件数上限に達しにくくする
    /// (`.claude/rules/ios-alarmkit-constraints.md`)。整理しても上限に達した場合のエラー (`maximumLimitReached`) はそのまま投げ、
    /// 未来のアラームを勝手に消して枠を作ることはしない。
    /// - Parameter title: 外部サービスが送ったタイトル。nil ならタイトル無しとして記録し、アラーム画面には `untitledAlertTitle` を出す
    /// - Parameter silent: 音を鳴らさないか。既定の false は、アプリ内のテストアラームがアプリの既定の音を試すためのもの。true なら `soundName` より優先する
    /// - Parameter soundName: API の要求が指定した音の名前。既定の nil は、アプリ内からの登録に指定が無いため
    /// - Parameter tokenID: アラームを登録した API トークンの id。既定の nil は、アプリ内からの登録がトークンを使わないため
    /// - Parameter acceptsOverlappingRegistration: 登録がエラーでも、取り消して無くなった id が同じ日時で登録されていれば、重なった別の反映が登録し終えたものとして投げないか。
    ///   AlarmKit の一覧からはタイトルと音が分からないため、違う内容の登録だった時に世代の比較で最後の指示の内容へ戻せる、世代のある指示だけ true にする。
    ///   既定の false は、アプリ内からの登録が毎回新しい id を使い、ほかの登録と重ならないため
    static func schedule(id: UUID, fireDate: Date, title: String?, silent: Bool = false, soundName: String? = nil, tokenID: String? = nil, acceptsOverlappingRegistration: Bool = false, dependencies: AlarmSchedulerDependencies = .live) async throws {
        let titles = AlarmTitleStore(userDefaults: dependencies.userDefaults, lock: dependencies.storeLock)
        // 一覧の取得に失敗しても登録は進める (整理は次の登録で再試行できる)
        if let alarms = try? dependencies.registeredAlarms() {
            for expiredID in expiredAlarmIDs(alarms: alarms, now: dependencies.now()) {
                try? dependencies.cancel(expiredID)
                titles.remove(id: expiredID)
            }
        }
        try? dependencies.cancel(id)
        // 取り消せずに残った前の登録を、下で登録できたものと取り違えないために確かめる。一覧を取得できない時は、残っているものとして扱う
        let isRemoved = (try? dependencies.registeredAlarms())?.contains { $0.id == id } == false
        do {
            try await dependencies.schedule(id, fireDate, title ?? untitledAlertTitle, silent ? silentSoundFileName : dependencies.sounds.fileName(requestedName: soundName, tokenID: tokenID))
        } catch {
            guard acceptsOverlappingRegistration, isRemoved, (try? dependencies.registeredAlarms())?.contains(where: { $0.id == id && $0.fixedFireDate == fireDate }) == true else { throw error }
        }
        // タイトル無しで登録し直した時に、前の登録のタイトルを残さない
        if let title {
            titles.save(title: title, id: id)
        } else {
            titles.remove(id: id)
        }
    }

    /// アプリで取り消したアラームの、サーバーが確定した取り消しの世代 generation を記録し、この端末から消す。
    /// サーバーは取り消した端末へ取り消しの push を送らないため、ここで記録しないと、遅れて届いた古い登録を捨てられない。
    /// 応答を待つ間に古い登録が届いていれば、それも消す。消せたかどうかは、取り消しの適用結果として報告する。取り消しより新しい指示を反映済みなら何もせず、消す間に届いたらその指示の状態に戻す。何度呼んでも結果は同じ
    /// - Parameter dependencies: 既定は AlarmKit と App Group の実体。差し替えるのはテストだけ
    static func confirmAppCancel(id: UUID, generation: Date, dependencies: AlarmSchedulerDependencies = .live) async {
        await dependencies.applyLock.withLockAcrossSuspension {
            let record = AlarmGenerationStore.Record(id: id.uuidString, date: generation, action: .cancel, fireDate: nil, title: nil, silent: false, soundName: nil, tokenID: nil)
            if let previous = dependencies.generations.save(record: record, now: dependencies.now()), generation < previous.date { return }
            // 応答を待つ間に反映した登録の報告が後からサーバーへ届き、取り消し済みの記録を書き換えることがある
            do {
                try cancel(id: id, dependencies: dependencies)
                report(id: id, action: .cancel, fireDate: nil, error: nil, dependencies: dependencies)
            } catch {
                report(id: id, action: .cancel, fireDate: nil, error: error, dependencies: dependencies)
            }
            _ = await reflectNewerInstruction(record: record, id: id, dependencies: dependencies)
        }
    }

    /// アラームを取り消し、記録したタイトルも消す。取り消しがエラーでも、登録済みの一覧に id が無いと確かめられた時は、消し終えているものとして投げない
    /// - Parameter dependencies: 既定は AlarmKit と App Group の実体。差し替えるのはテストだけ
    static func cancel(id: UUID, dependencies: AlarmSchedulerDependencies = .live) throws {
        do {
            try dependencies.cancel(id)
        } catch {
            guard (try? dependencies.registeredAlarms())?.contains(where: { $0.id == id }) == false else { throw error }
        }
        AlarmTitleStore(userDefaults: dependencies.userDefaults, lock: dependencies.storeLock).remove(id: id)
    }

    /// 整理の対象にする id。発火時刻を過ぎた固定日時のアラームのうち、鳴動中でないもの
    /// (発火して止められた後も一覧に残るものと、端末の停止中に発火時刻を過ぎて鳴らなかったものの両方が該当する)
    static func expiredAlarmIDs(alarms: [any RegisteredAlarm], now: Date) -> [UUID] {
        alarms.compactMap { alarm in
            guard let fireDate = alarm.fixedFireDate, fireDate < now, !alarm.isAlerting else { return nil }
            return alarm.id
        }
    }

    /// 発火画面の alert を作成する。
    /// stopButton を渡さない init は iOS 26.1 以降にしか存在しないため、iOS 26.0 のみ stopButton 付きの init へフォールバックする
    /// (iOS 26.1 以降では指定した stopButton は使われず、停止 UI はシステム標準描画になる)
    static func alert(title: String) -> AlarmPresentation.Alert {
        let resource = LocalizedStringResource(String.LocalizationValue(title))
        if #available(iOS 26.1, *) {
            return .init(title: resource)
        } else {
            // ja: 止める
            return .init(title: resource, stopButton: .init(text: "Stop", textColor: .white, systemImageName: "stop.circle"))
        }
    }
}
