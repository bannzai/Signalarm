import ActivityKit
import Foundation

/// 音のファイルを指定したアラームを AlarmKit がどう鳴らすか (無音になるか、短い音を繰り返すか) を実機で確かめる検証操作 (#288)。
/// rawValue はアプリのバンドルに入れた音源のファイル名 (生成: `scripts/generate_debug_alarm_sounds.py`)。
/// `AlertSound.named` に渡せるのは、アプリのバンドルか Library/Sounds にあるファイルの名前
/// (https://developer.apple.com/documentation/activitykit/alertconfiguration/alertsound/named(_:) )。
/// 拡張子の要否と、ファイルを読めなかった時の鳴り方は文書に無い。標準のアラーム音が鳴ったという報告があるため
/// (https://developer.apple.com/forums/thread/836432 )、聞こえたのが標準の音なら、この音源の結果として扱わない
enum DebugAlarmSound: String, CaseIterable {
    /// 無音の 5 秒
    case silent = "DebugAlarmSilent.caf"
    /// 1 秒ごとに高くなる 5 秒の音
    case fiveSeconds = "DebugAlarmFiveSeconds.caf"

    /// 登録するアラームの id。音ごとに固定し、再実行は同じアラームの登録し直しになる (冪等)
    var alarmID: UUID {
        switch self {
        case .silent: UUID(uuidString: "6D3C2B1A-0F9E-4D8C-B7A6-958473625140")!
        case .fiveSeconds: UUID(uuidString: "6D3C2B1A-0F9E-4D8C-B7A6-958473625141")!
        }
    }

    /// テストアラームと同じ秒数の後に、この音で鳴るアラームを登録する。タイトルは音源のファイル名にし、どちらの確認かをアラーム画面で見分ける
    /// - Parameter makeDependencies: 渡した音で鳴るアラームを登録する依存を作る。ユニットテストはメモリ上の登録先に差し替える
    func schedule(makeDependencies: (AlertConfiguration.AlertSound) -> AlarmSchedulerDependencies = AlarmSchedulerDependencies.live(sound:)) async throws {
        let dependencies = makeDependencies(.named(rawValue))
        try await AlarmKitScheduler.schedule(
            id: alarmID,
            fireDate: dependencies.now().addingTimeInterval(TestAlarm.fireInterval),
            title: rawValue,
            dependencies: dependencies
        )
    }
}
