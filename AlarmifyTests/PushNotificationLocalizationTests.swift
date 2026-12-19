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
        "An alarm wasn't registered because this month's alarm limit was reached": "今月のアラームの上限に達したため、アラームを登録できませんでした",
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

    /// 表示言語が日本語の端末では、3 つのキーが今まで送っていた日本語の本文に引けること
    func testJapaneseBodyIsLocalized() throws {
        let bundle = try XCTUnwrap(localizationBundle(language: "ja"))
        for (key, japaneseBody) in japaneseBodies {
            XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: "Localizable"), japaneseBody)
        }
    }

    /// アプリのバンドルのうち、language の lproj だけを読むバンドル。lproj が無ければ nil
    private func localizationBundle(language: String) -> Bundle? {
        Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
    }
}
