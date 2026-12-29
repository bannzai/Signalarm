import XCTest
@testable import Alarmify

/// push payload から AlarmRequest を組み立てる境界のテスト
final class AlarmRequestTests: XCTestCase {
    private let id = UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!

    func testScheduleRequestIsParsedFromUserInfo() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["content-available": 1],
            "alarm": ["id": id.uuidString, "action": "schedule", "fire_at": "2026-09-03T07:00:00Z", "title": "Deploy finished"],
        ]

        let request = AlarmRequest(userInfo: userInfo)

        XCTAssertEqual(request?.id, id)
        XCTAssertEqual(request?.action, .schedule)
        XCTAssertEqual(request?.fireDate, Date(timeIntervalSince1970: 1_788_418_800))
        XCTAssertEqual(request?.title, "Deploy finished")
    }

    /// silent は true の時だけ音なし。無い時は音ありとして読み、真偽値でない時は形式不正として弾く
    func testSilentIsReadFromPayloadAndDefaultsToFalse() {
        let payload: [String: Any] = ["id": id.uuidString, "action": "schedule", "fire_at": "2026-09-03T07:00:00Z"]
        XCTAssertEqual(AlarmRequest(payload: payload)?.silent, false)
        XCTAssertEqual(AlarmRequest(payload: payload.merging(["silent": true]) { $1 })?.silent, true)
        XCTAssertEqual(AlarmRequest(payload: payload.merging(["silent": false]) { $1 })?.silent, false)
        XCTAssertNil(AlarmRequest(payload: payload.merging(["silent": "yes"]) { $1 }))
    }

    /// generation はミリ秒まで読む (1 秒以内に続いた指示の新旧を比べるため)。無い時は nil、日時でない時は形式不正として弾く
    func testGenerationIsReadWithMilliseconds() throws {
        let payload: [String: Any] = ["id": id.uuidString, "action": "cancel"]
        let earlier = try XCTUnwrap(AlarmRequest(payload: payload.merging(["generation": "2026-09-03T07:00:00.123Z"]) { $1 })?.generation)

        XCTAssertEqual(earlier.timeIntervalSince1970, 1_788_418_800.123, accuracy: 0.0001)
        XCTAssertLessThan(earlier, try XCTUnwrap(AlarmRequest(payload: payload.merging(["generation": "2026-09-03T07:00:00.124Z"]) { $1 })?.generation))
        XCTAssertNil(try XCTUnwrap(AlarmRequest(payload: payload)).generation)
        XCTAssertNil(AlarmRequest(payload: payload.merging(["generation": "yesterday"]) { $1 }))
        XCTAssertNil(AlarmRequest(payload: payload.merging(["generation": 1_788_418_800]) { $1 }))
    }

    /// 音の名前とトークンの id は、無い指示 (今までの形) では nil、文字列でない時も指示を弾かず nil にする
    func testSoundNameAndTokenIDAreOptional() throws {
        let payload: [String: Any] = ["id": UUID().uuidString, "action": "schedule", "fire_at": "2026-09-03T07:00:00Z"]
        let withoutSound = try XCTUnwrap(AlarmRequest(payload: payload))
        XCTAssertNil(withoutSound.soundName)
        XCTAssertNil(withoutSound.tokenID)
        let withSound = try XCTUnwrap(AlarmRequest(payload: payload.merging(["sound": "my_voice", "token_id": "t1"]) { $1 }))
        XCTAssertEqual(withSound.soundName, "my_voice")
        XCTAssertEqual(withSound.tokenID, "t1")
        XCTAssertNil(try XCTUnwrap(AlarmRequest(payload: payload.merging(["sound": 1]) { $1 })).soundName)
        XCTAssertNil(try XCTUnwrap(AlarmRequest(payload: payload.merging(["token_id": 1]) { $1 })).tokenID)
    }

    func testCancelRequestDoesNotRequireFireDate() {
        let request = AlarmRequest(payload: ["id": id.uuidString, "action": "cancel"])

        XCTAssertEqual(request?.action, .cancel)
        XCTAssertNil(request?.fireDate)
    }

    func testScheduleRequestWithoutFireDateIsRejected() {
        XCTAssertNil(AlarmRequest(payload: ["id": id.uuidString, "action": "schedule"]))
    }

    func testInvalidFireDateIsRejected() {
        XCTAssertNil(AlarmRequest(payload: ["id": id.uuidString, "action": "schedule", "fire_at": "tomorrow"]))
    }

    func testInvalidIDOrActionIsRejected() {
        XCTAssertNil(AlarmRequest(payload: ["id": "not-a-uuid", "action": "schedule", "fire_at": "2026-09-03T07:00:00Z"]))
        XCTAssertNil(AlarmRequest(payload: ["id": id.uuidString, "action": "snooze", "fire_at": "2026-09-03T07:00:00Z"]))
    }

    func testUserInfoWithoutAlarmKeyIsNil() {
        XCTAssertNil(AlarmRequest(userInfo: ["aps": ["alert": "hello"]]))
    }
}
