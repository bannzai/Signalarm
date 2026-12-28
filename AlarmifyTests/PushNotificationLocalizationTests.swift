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

    /// 単数と複数で文の形が変わる文言 (There is … Delete it? / There are … Delete them?) も、件数に合う文に引けること
    func testEnglishPluralChangesSentenceWithCount() throws {
        let format = try XCTUnwrap(localizationBundle(language: "en")).localizedString(
            forKey: "There are %lld alarms registered with this token that haven't rung yet. Delete them? Requests from services using this token will stop arriving, and revoking cannot be undone.",
            value: nil,
            table: "Localizable"
        )
        XCTAssertEqual(
            String(format: format, locale: Locale(identifier: "en"), 1),
            "There is 1 alarm registered with this token that hasn't rung yet. Delete it? Requests from services using this token will stop arriving, and revoking cannot be undone."
        )
        XCTAssertEqual(
            String(format: format, locale: Locale(identifier: "en"), 2),
            "There are 2 alarms registered with this token that haven't rung yet. Delete them? Requests from services using this token will stop arriving, and revoking cannot be undone."
        )
    }
}

/// 連携レシピの見出しのうち、表示言語ごとに変わる 2 つを、ビルドしたアプリのバンドルが引けることのテスト
final class IntegrationRecipeLocalizationTests: XCTestCase {
    /// 日本語では訳した見出し、英語では原文のままの見出しに引けること
    func testRecipeHeadingsFollowTheDisplayLanguage() throws {
        let japanese = try XCTUnwrap(localizationBundle(language: "ja"))
        let english = try XCTUnwrap(localizationBundle(language: "en"))
        for (key, japaneseHeading) in [
            "Shortcuts": "ショートカット",
            "API token (paste at the prompt)": "API トークン (入力を求められたら貼り付け)",
        ] {
            XCTAssertEqual(japanese.localizedString(forKey: key, value: nil, table: "Localizable"), japaneseHeading)
            XCTAssertEqual(english.localizedString(forKey: key, value: nil, table: "Localizable"), key)
        }
    }
}

/// アプリのバンドルのうち、language の lproj だけを読むバンドル。lproj が無ければ nil
private func localizationBundle(language: String) -> Bundle? {
    Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
}
