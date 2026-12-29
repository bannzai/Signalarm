import SnapshotTesting
import SwiftUI
import Testing
import UIKit

@testable import Alarmify

/// 主要な画面を見本のデータで描き、基準画像 (snapshot-tests/__Snapshots__/app/<アプリの画面の言語>/app.<画面の名前>-<外観>.png) と比べるテスト。
/// 基準画像は CI (.github/workflows/snapshot-testing.yml) の simulator で撮ったものだけを使う (機種・OS で描画が変わるため)。同じ workflow が日本語と英語で流す。
/// 描画の違う手元の simulator で落ちないよう、make test と ci.yml はこのテストを飛ばす。
/// 画面が共有の `AccountSession.shared` を読むため、直列に流す
@MainActor
@Suite(.serialized)
struct AppScreenSnapshotTests {
    /// 見本のデータの日時。1_780_000_000 (2026-05-28): 過ぎた時刻なら、撮る日で「登録済み」「鳴りました」の表示が変わらない
    private let sampleDate = Date(timeIntervalSince1970: 1_780_000_000)

    /// content を simulator の window に height ポイントの高さで出し、ライトとダークのそれぞれで screenName の基準画像と比べる。
    /// 一致するまで上限の時間だけ待ち、それでも違う時と基準画像が無い時にテストを失敗させる。
    /// height は、1 画面で見える範囲を撮る画面では iPhone 17 の画面の高さ (874)、下端まで撮る画面では見本のデータで中身が切れない高さの見当にする
    private func expectMatchesBaseline(content: some View, screenName: String, height: CGFloat) async throws {
        for (appearanceName, userInterfaceStyle) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
            defer {
                window.rootViewController = nil
                window.isHidden = true
            }
            // 402: iPhone 17 の画面の幅 (ポイント)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = userInterfaceStyle
            window.rootViewController = UIHostingController(rootView: content)
            window.makeKeyAndVisible()
            let format = UIGraphicsImageRendererFormat()
            // 1: 基準画像のファイルを小さく保つため、1 ポイントを 1 ピクセルで描く
            format.scale = 1
            format.opaque = true
            let imageRenderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
            // 0.98: 人の目で見分けられない色の差 (文字の縁のにじみの揺れ) だけを通す値 (swift-snapshot-testing の perceptualPrecision の説明の「98-99% mimics the precision of the human eye」)。
            // precision は既定 (全部のピクセルが一致) のままにし、小さな文字だけの変化も落とす
            let snapshotting = Snapshotting<UIImage, UIImage>.image(perceptualPrecision: 0.98, scale: 1)
            let baselineDirectory = URL(filePath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "snapshot-tests/__Snapshots__/app/\(try #require(Bundle.main.preferredLocalizations.first))")
            // 基準画像が無い時 (撮り直しを含む) は nil になり、下の期限まで待ってから撮る
            let baseline = (try? Data(contentsOf: baselineDirectory.appending(path: "app.\(screenName)-\(appearanceName).png"))).map(snapshotting.diffing.fromData)
            // 10 秒: 画面を出した時の非同期の読み込み (スタブの応答・権限の状態) を待つ上限。起動直後の CI の simulator では固定の 2 秒で足りず、
            // ホームが読み込み前の表示で撮れた (https://github.com/bannzai/Signalarm/actions/runs/52131397030 )
            let deadline = ContinuousClock.now + .seconds(10)
            var image: UIImage
            repeat {
                // 1 秒: 一致した画面を早く終わらせつつ、撮影の負荷で読み込みを遅らせない間隔の見当
                try await Task.sleep(for: .seconds(1))
                // PNG にしてから読む: swift-snapshot-testing の色の差の計算は色空間を揃えないため、描いたままの画像 (拡張 sRGB) と PNG の基準画像 (Display P3) では、
                // 同じ見た目でも色の付いた部分が perceptualPrecision を下回る (https://github.com/bannzai/Signalarm/actions/runs/52136473271 )
                image = snapshotting.diffing.fromData(imageRenderer.pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                })
            } while ContinuousClock.now < deadline && baseline.map { snapshotting.diffing.diffV2($0, image) == nil } != true
            if let failure = verifySnapshot(
                of: image,
                as: snapshotting,
                named: "\(screenName)-\(appearanceName)",
                snapshotDirectory: baselineDirectory.path(percentEncoded: false),
                testName: "app"
            ) {
                Issue.record("\(screenName)-\(appearanceName): \(failure)")
            }
        }
    }

    /// オンボーディングの最初の画面が基準画像と一致する
    @Test func onboardingMatchesBaseline() async throws {
        try await expectMatchesBaseline(content: OnboardingView(), screenName: "onboarding", height: 874)
    }

    /// 新機能の説明の画面が、設定へ進むボタンまで基準画像と一致する
    @Test func releaseNoteMatchesBaseline() async throws {
        try await expectMatchesBaseline(content: ReleaseNotePage(), screenName: "release-note", height: 874)
    }

    /// サインイン済みで、権限をまだ許可しておらず、新機能のお知らせが未読のホームが、履歴と連携の行まで基準画像と一致する
    @Test func homeMatchesBaseline() async throws {
        UserDefaults.standard.removeObject(forKey: .latestReadReleaseNoteVersion)
        AccountSession.shared.showSampleAccount(fixedNow: sampleDate)
        try await expectMatchesBaseline(content: ContentView(), screenName: "home", height: 1200)
    }

    /// ホームの警告のカードが、アラームの拒否・通知の拒否・端末の登録の失敗 (直すボタンが枠線の副ボタンになる 3 つ) で基準画像と一致する。
    /// 権限を求める主ボタンのカードは `homeMatchesBaseline` が撮る
    @Test func homeAttentionCardsMatchBaseline() async throws {
        try await expectMatchesBaseline(
            content: VStack(spacing: 12) {
                HomeAttentionCard(attention: .alarmPermissionMissing, action: .openSettings, isDisabled: false, perform: { _ in })
                HomeAttentionCard(attention: .notificationPermissionMissing, action: .openSettings, isDisabled: false, perform: { _ in })
                HomeAttentionCard(attention: .deviceRegistrationFailed("offline"), action: .retryDeviceRegistration, isDisabled: false, perform: { _ in })
            }
            .padding()
            .frame(maxHeight: .infinity)
            .screenBackground(),
            screenName: "home-attentions",
            height: 600
        )
    }

    /// タイトルのあるアラームと無いアラームが並んだ、登録済みのアラームの一覧が基準画像と一致する
    @Test func scheduledAlarmsMatchesBaseline() async throws {
        // App Group の実体に書かず、テストごとに空の suite を使う
        let titles = AlarmTitleStore(userDefaults: try #require(UserDefaults(suiteName: "AppScreenSnapshotTests.\(UUID().uuidString)")), lock: SharedStoreLock(fileURL: nil))
        let alarms = [
            // 翌日・翌々日: 行ごとに日付が変わる見本にするため
            FakeAlarmStore.Registered(id: UUID(), entry: FakeAlarmStore.Entry(fireDate: sampleDate, title: "", isAlerting: false)),
            FakeAlarmStore.Registered(id: UUID(), entry: FakeAlarmStore.Entry(fireDate: sampleDate.addingTimeInterval(24 * 60 * 60), title: "", isAlerting: false)),
            FakeAlarmStore.Registered(id: UUID(), entry: FakeAlarmStore.Entry(fireDate: sampleDate.addingTimeInterval(2 * 24 * 60 * 60), title: "", isAlerting: false)),
        ]
        titles.save(title: "Deploy finished", id: alarms[0].id)
        titles.save(title: "Nightly backup", id: alarms[1].id)
        try await expectMatchesBaseline(
            content: NavigationStack { ScheduledAlarmsList(alarms: alarms, titles: titles, errorMessage: nil, cancel: { _ in }) },
            screenName: "scheduled-alarms",
            height: 874
        )
    }

    /// 履歴の行が、鳴った・鳴らさない時間帯で飛ばした・取り消したの 3 つの状態で基準画像と一致する
    @Test func historyRowsMatchBaseline() async throws {
        let token = APIToken(id: "sample", name: "GitHub Actions", prefix: "alm_9f2c", createdAt: sampleDate, lastUsedAt: nil, quietHours: nil)
        try await expectMatchesBaseline(
            content: VStack(spacing: 0) {
                ForEach([
                    AlarmHistoryEntry(
                        id: "rang",
                        status: .scheduled,
                        title: "Deploy finished",
                        fireAt: sampleDate,
                        createdAt: sampleDate,
                        tokenID: token.id,
                        delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                        deviceReports: [AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .schedule, result: .applied, error: nil, occurredAt: sampleDate)],
                        suppressedByQuietHours: false,
                        deliveredToDevices: true
                    ),
                    AlarmHistoryEntry(
                        id: "skipped",
                        status: .scheduled,
                        title: "Nightly backup",
                        fireAt: sampleDate,
                        createdAt: sampleDate,
                        tokenID: token.id,
                        delivery: AlarmHistoryEntry.Delivery(successCount: 0, failureCount: 0),
                        deviceReports: [],
                        suppressedByQuietHours: true,
                        deliveredToDevices: false
                    ),
                    AlarmHistoryEntry(
                        id: "canceled",
                        status: .canceled,
                        title: nil,
                        fireAt: sampleDate,
                        createdAt: sampleDate,
                        tokenID: token.id,
                        delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                        deviceReports: [AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .cancel, result: .applied, error: nil, occurredAt: sampleDate)],
                        suppressedByQuietHours: false,
                        deliveredToDevices: true
                    ),
                ]) { entry in
                    AlarmHistoryRow(entry: entry, tokens: [token])
                    HairlineDivider()
                }
            }
            .card()
            .padding()
            .frame(maxHeight: .infinity)
            .screenBackground(),
            screenName: "history-rows",
            height: 400
        )
    }

    /// トークンがまだ無い API トークンの画面が基準画像と一致する
    @Test func apiTokensMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(fixedNow: sampleDate)
        try await expectMatchesBaseline(content: NavigationStack { APITokenView() }, screenName: "api-tokens", height: 874)
    }

    /// 時間帯を設定済みの、鳴らさない時間帯の画面が基準画像と一致する
    @Test func quietHoursMatchesBaseline() async throws {
        try await expectMatchesBaseline(
            content: NavigationStack {
                QuietHoursView(
                    model: APITokenModel(),
                    token: APIToken(
                        id: "sample",
                        name: "GitHub Actions",
                        prefix: "alm_9f2c",
                        createdAt: .distantPast,
                        lastUsedAt: nil,
                        // 23:00〜07:00
                        quietHours: QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "Asia/Tokyo")
                    )
                )
            },
            screenName: "quiet-hours",
            height: 874
        )
    }

    /// 連携レシピの一覧と、レシピ 1 件の画面が基準画像と一致する
    @Test func recipesMatchBaseline() async throws {
        try await expectMatchesBaseline(content: NavigationStack { RecipesView(apiToken: nil, backend: .production) }, screenName: "recipes", height: 874)
        try await expectMatchesBaseline(
            content: NavigationStack { RecipeDetailView(recipe: .githubActions, apiToken: nil, backend: .production) },
            screenName: "recipe-github-actions",
            height: 874
        )
    }

    /// 無料プランの設定の画面が、下端まで基準画像と一致する
    @Test func settingsMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(fixedNow: sampleDate)
        try await expectMatchesBaseline(content: NavigationStack { SettingsView() }, screenName: "settings", height: 1300)
    }

    /// 音を 2 つ登録し、片方を既定にしたアラーム音の画面が基準画像と一致する
    @Test func alarmSoundsMatchesBaseline() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "AppScreenSnapshotTests.\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AlarmSoundStore(
            userDefaults: try #require(UserDefaults(suiteName: "AppScreenSnapshotTests.\(UUID().uuidString)")),
            lock: SharedStoreLock(fileURL: nil),
            directory: directory
        )
        for name in ["my_voice", "server-down"] {
            // 画面は名前だけを出すため、中身は音声でなくてよい
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
            try Data(name.utf8).write(to: file)
            try store.register(name: name, fileURL: file)
        }
        store.setDefaultAlarmSoundName(name: "my_voice")
        try await expectMatchesBaseline(content: NavigationStack { AlarmSoundsView(store: store) }, screenName: "alarm-sounds", height: 874)
    }

    /// 音に名前を付けるシートと、登録に失敗した 4 つの理由の文が基準画像と一致する
    @Test func alarmSoundNameAndErrorsMatchBaseline() async throws {
        try await expectMatchesBaseline(
            content: AlarmSoundNameView(model: AlarmSoundsModel(store: .shared), file: PendingAlarmSoundFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf"), suggestedName: "my_voice")),
            screenName: "alarm-sound-name",
            height: 437
        )
        try await expectMatchesBaseline(
            content: VStack(alignment: .leading, spacing: 12) {
                AlarmSoundErrorText(error: .invalidName)
                AlarmSoundErrorText(error: .duplicateName)
                AlarmSoundErrorText(error: .unreadableFile)
                AlarmSoundErrorText(error: .tooLong)
            }
            .padding(),
            screenName: "alarm-sound-errors",
            height: 300
        )
    }

    /// トークンごとの音の行が、割り当て無し・割り当て済み・幅に収まらない名前・選べる音が無い時 (何も出さない) のそれぞれで基準画像と一致する
    @Test func apiTokenSoundRowMatchesBaseline() async throws {
        let longName = String(repeating: "long-name-", count: 6)
        try await expectMatchesBaseline(
            content: VStack(alignment: .leading, spacing: 12) {
                APITokenSoundRow(soundNames: ["my_voice"], tokenID: "default", selectedName: .constant(nil))
                APITokenSoundRow(soundNames: ["my_voice"], tokenID: "assigned", selectedName: .constant("my_voice"))
                APITokenSoundRow(soundNames: [longName], tokenID: "long", selectedName: .constant(longName))
                APITokenSoundRow(soundNames: [], tokenID: "empty", selectedName: .constant(nil))
            }
            .padding(),
            screenName: "api-token-sound-row",
            height: 300
        )
    }

    /// お問い合わせの画面が基準画像と一致する
    @Test func contactUsMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(fixedNow: sampleDate)
        try await expectMatchesBaseline(content: NavigationStack { ContactUsView() }, screenName: "contact-us", height: 1000)
    }

    /// 価格を取得できない時のペイウォールが基準画像と一致する (テストでは RevenueCat を初期化しないため、価格のカードは出ない)
    @Test func paywallMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(fixedNow: sampleDate)
        try await expectMatchesBaseline(content: PaywallPage(trigger: .settings), screenName: "paywall", height: 874)
    }
}
