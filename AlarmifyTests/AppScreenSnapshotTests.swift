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
    /// content を simulator の window に height ポイントの高さで出し、ライトとダークのそれぞれで screenName の基準画像と比べる。
    /// 違う時と基準画像が無い時にテストを失敗させる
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
            // 2 秒: 画面を出した時の非同期の読み込み (スタブの応答・権限の状態) と、CI の simulator での描画の反映を待つ見当
            try await Task.sleep(for: .seconds(2))
            let format = UIGraphicsImageRendererFormat()
            // 1: 基準画像のファイルを小さく保つため、1 ポイントを 1 ピクセルで描く
            format.scale = 1
            format.opaque = true
            if let failure = verifySnapshot(
                of: UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                },
                // 0.98: 人の目で見分けられない色の差 (文字の縁のにじみの揺れ) だけを通す値 (swift-snapshot-testing の perceptualPrecision の説明の「98-99% mimics the precision of the human eye」)。
                // precision は既定 (全部のピクセルが一致) のままにし、小さな文字だけの変化も落とす
                as: .image(perceptualPrecision: 0.98, scale: 1),
                named: "\(screenName)-\(appearanceName)",
                snapshotDirectory: URL(filePath: #filePath)
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appending(path: "snapshot-tests/__Snapshots__/app/\(try #require(Bundle.main.preferredLocalizations.first))")
                    .path(percentEncoded: false),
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

    /// サインイン前で、権限をまだ許可していないホームが基準画像と一致する。
    /// サインイン後の履歴は、スタブの日時が今の時刻で変わるため `historyRowsMatchBaseline` で固定の日時を渡して比べる
    @Test func homeMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(sampleUID: nil)
        try await expectMatchesBaseline(content: ContentView(), screenName: "home", height: 1000)
    }

    /// 履歴の行が、鳴った・鳴らさない時間帯で飛ばした・取り消したの 3 つの状態で基準画像と一致する
    @Test func historyRowsMatchBaseline() async throws {
        // 1_780_000_000: 過ぎた時刻なら撮る日で表示が変わらないため、過去の固定の時刻 (2026-05-28) にする
        let fireAt = Date(timeIntervalSince1970: 1_780_000_000)
        let token = APIToken(id: "sample", name: "GitHub Actions", prefix: "alm_9f2c", createdAt: fireAt, lastUsedAt: nil, quietHours: nil)
        try await expectMatchesBaseline(
            content: VStack(spacing: 0) {
                ForEach([
                    AlarmHistoryEntry(
                        id: "rang",
                        status: .scheduled,
                        title: "Deploy finished",
                        fireAt: fireAt,
                        createdAt: fireAt,
                        tokenID: token.id,
                        delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                        deviceReports: [AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .schedule, result: .applied, error: nil, occurredAt: fireAt)],
                        suppressedByQuietHours: false,
                        deliveredToDevices: true
                    ),
                    AlarmHistoryEntry(
                        id: "skipped",
                        status: .scheduled,
                        title: "Nightly backup",
                        fireAt: fireAt,
                        createdAt: fireAt,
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
                        fireAt: fireAt,
                        createdAt: fireAt,
                        tokenID: token.id,
                        delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                        deviceReports: [AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .cancel, result: .applied, error: nil, occurredAt: fireAt)],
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
        AccountSession.shared.showSampleAccount(sampleUID: "sample-account")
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
        AccountSession.shared.showSampleAccount(sampleUID: "sample-account")
        try await expectMatchesBaseline(content: NavigationStack { SettingsView() }, screenName: "settings", height: 1300)
    }

    /// お問い合わせの画面が基準画像と一致する
    @Test func contactUsMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(sampleUID: "sample-account")
        try await expectMatchesBaseline(content: NavigationStack { ContactUsView() }, screenName: "contact-us", height: 1000)
    }

    /// 価格を取得できない時のペイウォールが基準画像と一致する (テストでは RevenueCat を初期化しないため、価格のカードは出ない)
    @Test func paywallMatchesBaseline() async throws {
        AccountSession.shared.showSampleAccount(sampleUID: "sample-account")
        try await expectMatchesBaseline(content: PaywallPage(trigger: .settings), screenName: "paywall", height: 874)
    }
}
