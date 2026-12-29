import Foundation
import Testing

@testable import Alarmify

/// 新機能のお知らせを出すかの判定と、説明の画面を閉じた時の保存のテスト
final class ReleaseNoteTests {
    /// テストごとに作る保存先の名前
    private let suiteName = "ReleaseNoteTests.\(UUID().uuidString)"
    /// テスト専用の保存先
    private let userDefaults: UserDefaults

    init() throws {
        userDefaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    /// テスト専用の保存先から見て、今のリリースノートが未読か
    private func hasUnreadCurrentReleaseNote() -> Bool {
        hasUnreadReleaseNote(releaseNoteVersion: ReleaseNotePage.version, latestReadReleaseNoteVersion: userDefaults.string(forKey: .latestReadReleaseNoteVersion))
    }

    /// リリースノートの版が最後に読んだ版より大きい時と、一度も読んでいない時だけ未読になる
    @Test(arguments: [
        ("1.1", nil, true),
        ("1.1", "1.0", true),
        ("1.1", "1.1", false),
        ("1.1", "1.2", false),
        // 文字の順で比べると逆になる組
        ("1.10", "1.9", true),
        ("1.9", "1.10", false),
        ("2.0", "1.10", true),
    ] as [(String, String?, Bool)])
    func unreadOnlyWhenNewerThanLatestRead(releaseNoteVersion: String, latestReadReleaseNoteVersion: String?, expected: Bool) {
        #expect(hasUnreadReleaseNote(releaseNoteVersion: releaseNoteVersion, latestReadReleaseNoteVersion: latestReadReleaseNoteVersion) == expected)
    }

    /// 閉じると今の版が最後に読んだ版として保存され、次に開いた時に未読にならない。2 回閉じても同じ
    @Test func closingSavesVersionAndHidesAnnouncement() {
        #expect(hasUnreadCurrentReleaseNote())
        for _ in 0..<2 {
            markReleaseNoteRead(userDefaults: userDefaults)
            #expect(userDefaults.string(forKey: .latestReadReleaseNoteVersion) == ReleaseNotePage.version)
            #expect(!hasUnreadCurrentReleaseNote())
        }
    }

    /// 読んだ後に開発者メニューの操作で未読に戻すと、お知らせがもう一度出る。2 回戻しても同じ
    @Test func markingUnreadShowsAnnouncementAgain() {
        markReleaseNoteRead(userDefaults: userDefaults)
        for _ in 0..<2 {
            markReleaseNoteUnread(userDefaults: userDefaults)
            #expect(hasUnreadCurrentReleaseNote())
        }
    }
}
