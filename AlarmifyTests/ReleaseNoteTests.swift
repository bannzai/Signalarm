import Foundation
import Testing

@testable import Alarmify

/// 新機能のお知らせを出すかの判定と、説明の画面を閉じた時の保存のテスト
struct ReleaseNoteTests {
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
    @Test func closingSavesVersionAndHidesAnnouncement() throws {
        let suiteName = "ReleaseNoteTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        #expect(hasUnreadReleaseNote(releaseNoteVersion: ReleaseNotePage.version, latestReadReleaseNoteVersion: userDefaults.string(forKey: .latestReadReleaseNoteVersion)))
        for _ in 0..<2 {
            markReleaseNoteRead(userDefaults: userDefaults)
            #expect(userDefaults.string(forKey: .latestReadReleaseNoteVersion) == ReleaseNotePage.version)
            #expect(!hasUnreadReleaseNote(releaseNoteVersion: ReleaseNotePage.version, latestReadReleaseNoteVersion: userDefaults.string(forKey: .latestReadReleaseNoteVersion)))
        }
    }

    /// 読んだ後に開発者メニューの操作で未読に戻すと、お知らせがもう一度出る。2 回戻しても同じ
    @Test func markingUnreadShowsAnnouncementAgain() throws {
        let suiteName = "ReleaseNoteTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        markReleaseNoteRead(userDefaults: userDefaults)
        for _ in 0..<2 {
            markReleaseNoteUnread(userDefaults: userDefaults)
            #expect(hasUnreadReleaseNote(releaseNoteVersion: ReleaseNotePage.version, latestReadReleaseNoteVersion: userDefaults.string(forKey: .latestReadReleaseNoteVersion)))
        }
    }
}
