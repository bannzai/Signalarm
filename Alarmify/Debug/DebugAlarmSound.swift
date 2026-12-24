import Foundation

/// 音のファイルを指定したアラームを AlarmKit がどう鳴らすか (無音になるか、短い音を繰り返すか) を実機で確かめる検証操作 (#288)。
/// rawValue はアプリのバンドルに入れた音源のファイル名 (生成: `scripts/generate_debug_alarm_sounds.py`)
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
    func schedule() async throws {
        try await AlarmKitScheduler.schedule(
            id: alarmID,
            fireDate: .now.addingTimeInterval(TestAlarm.fireInterval),
            title: rawValue,
            dependencies: .live(sound: .named(rawValue))
        )
    }
}
