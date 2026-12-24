import XCTest

/// push 通知の本文のキー (Functions の `alarmPushBodyLocKeys`) を、ビルドしたアプリのバンドルが表示言語の文に引けることのテスト。
/// APNs の loc-key は、端末がアプリのバンドルの Localizable.strings から本文を引く
/// (https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification )。
/// String Catalog がその形でバンドルに入っていることを、テストのホストのアプリ (`Bundle.main`) で確かめる
final class PushNotificationLocalizationTests: XCTestCase {
    /// Functions の `firebase/functions/src/lib/push.ts` の `alarmPushBodyLocKeys` の値と、日本語の本文
    private let japaneseBodies = [
        "Alarm registered": "アラームを登録しました",
        "Alarm canceled": "アラームを取り消しました",
        "An alarm wasn't registered because this month's alarm limit was reached": "今月の上限に達したため、アラームを登録できませんでした",
    ]

    /// 表示言語が English の端末では、3 つのキーが日本語の文字を含まない英語の文 (キーそのもの) に引けること
    func testEnglishBodyHasNoJapaneseCharacters() throws {
        let bundle = try XCTUnwrap(localizationBundle(language: "en"))
        for key in japaneseBodies.keys {
            let body = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            XCTAssertEqual(body, key)
            XCTAssertNil(body.range(of: "[\\p{Hiragana}\\p{Katakana}\\p{Han}]", options: .regularExpression), body)
        }
    }

    /// 表示言語が日本語の端末では、3 つのキーが日本語の本文に引けること
    func testJapaneseBodyIsLocalized() throws {
        let bundle = try XCTUnwrap(localizationBundle(language: "ja"))
        for (key, japaneseBody) in japaneseBodies {
            XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: "Localizable"), japaneseBody)
        }
    }
}

/// 英語の原文 (キー) と違う英語を表示する文言と、件数で言い分ける文言を、ビルドしたアプリのバンドルが英語の文に引けることのテスト。
/// String Catalog の `en` の値は、キーの代わりに英語の表示に使われる
final class EnglishDisplayLocalizationTests: XCTestCase {
    /// `en` の値を持つキーは、英語のバンドルでキーではなくその値に引けること
    func testEnglishValueReplacesKey() throws {
        let bundle = try XCTUnwrap(localizationBundle(language: "en"))
        XCTAssertEqual(bundle.localizedString(forKey: "Switch to your Apple account?", value: nil, table: "Localizable"), "Switch to your Apple Account?")
        XCTAssertEqual(bundle.localizedString(forKey: "No upcoming alarm", value: nil, table: "Localizable"), "No upcoming alarms")
    }

    /// 件数を含む文言は、1 件では単数形、2 件では複数形に引けること
    func testEnglishPluralFollowsCount() throws {
        let format = try XCTUnwrap(localizationBundle(language: "en")).localizedString(
            forKey: "Revoked the token, but couldn't cancel %lld alarms. Please try again.", value: nil, table: "Localizable"
        )
        XCTAssertEqual(
            String(format: format, locale: Locale(identifier: "en"), 1),
            "Revoked the token, but couldn't cancel 1 alarm. Please try again."
        )
        XCTAssertEqual(
            String(format: format, locale: Locale(identifier: "en"), 2),
            "Revoked the token, but couldn't cancel 2 alarms. Please try again."
        )
    }
}

/// アプリのバンドルのうち、language の lproj だけを読むバンドル。lproj が無ければ nil
private func localizationBundle(language: String) -> Bundle? {
    Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
}
