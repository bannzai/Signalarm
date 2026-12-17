import AlarmKit
import SwiftUI
import UserNotifications

extension String {
    /// オンボーディングを完了 (最後まで進んだ・スキップした) したかを保存する UserDefaults キー。
    /// false の間は起動時にオンボーディングを表示する (AlarmifyApp)
    static let onboardingCompleted = "onboardingCompleted"
}

/// オンボーディングのトークンの画面で、この iPhone から例のリクエストを送る前に要る操作。
/// 権限の画面は「あとで」で飛ばせるため、権限が揃っていないまま送ると、送信は成功するのにアラームが鳴らない
enum UsageExamplePrerequisite: Equatable {
    /// 送ってよい
    case ready
    /// AlarmKit の権限をまだ求めていない。求めるダイアログを出す
    case requestAlarms
    /// AlarmKit の権限を拒否済み。ダイアログは出ないため設定アプリへ誘導する
    case openSettingsForAlarms
    /// 通知の権限をまだ求めていない。求めるダイアログを出す
    case requestNotifications
    /// 通知の権限を拒否済み。ダイアログは出ないため設定アプリへ誘導する
    case openSettingsForNotifications

    /// 権限の状態から、送る前に要る操作を決める。AlarmKit の権限を先に確かめる (アラームの登録に必ず要るため)。
    /// 通知は visible push で届ける経路に要る。Notification Service Extension はアラートを表示するよう設定された通知でだけ動く
    /// ( https://developer.apple.com/documentation/usernotifications/modifying-content-in-newly-delivered-notifications )。
    /// 仮の許可 (provisional / ephemeral) は通知センターへ届くため送ってよいとする
    /// - Parameters:
    ///   - alarm: AlarmKit の権限の状態 (`AlarmKitScheduler.authorizationState`)
    ///   - notification: 通知の権限の状態 (`UNNotificationSettings.authorizationStatus`)
    static func evaluate(alarm: AlarmManager.AuthorizationState, notification: UNAuthorizationStatus) -> UsageExamplePrerequisite {
        switch alarm {
        case .authorized:
            break
        case .denied:
            return .openSettingsForAlarms
        default:
            return .requestAlarms
        }
        switch notification {
        case .denied:
            return .openSettingsForNotifications
        case .notDetermined:
            return .requestNotifications
        default:
            return .ready
        }
    }
}

/// 初回起動のオンボーディング (4 画面)。設計の根拠と確定コピーは design_handoff/onboarding-rationale.md、
/// 画面ごとの構成は design_handoff/screens/onboarding.md。
/// 権限の要求・トークンの発行は通常利用と同じ関数を呼び、専用の経路を作らない。
/// 鳴るのを試す画面は置かず、トークンの画面で curl の例と同じリクエストをこの iPhone から送れるようにしている
/// (owner の指摘 2026-12-15: トークンの画面で試せるなら、端末の中だけで鳴らす別の画面は要らない)
struct OnboardingView: View {
    /// 画面の順序。コンセプトは「Step n of 3」に数えない
    private enum Step: Int, CaseIterable {
        case concept
        case alarms
        case push
        case token
    }

    @AppStorage(.onboardingCompleted) private var onboardingCompleted = false
    /// 権限を拒否済みの時に、OS の設定アプリを開くのに使う
    @Environment(\.openURL) private var openURL
    @State private var step: Step = .concept
    @State private var tokenModel = APITokenModel()
    /// AlarmKit の権限の状態。トークンの画面で、例のリクエストを送る前に確かめる
    @State private var alarmAuthorization = AlarmKitScheduler.authorizationState
    /// 通知の権限の状態。`notificationSettings()` が非同期のため、初期値は未確認として扱い、トークンの画面に入った時に読み直す
    @State private var notificationAuthorization: UNAuthorizationStatus = .notDetermined
    /// この iPhone から送った例のリクエストでアラームが鳴る日時。送った後はカウントダウンのカードを出す
    @State private var usageExampleFireDate: Date?
    /// 例のリクエストの送信が進行中かどうか (連打による重複登録を防ぐ)
    @State private var usageExampleSending = false
    /// 権限の要求・例のリクエストの送信に失敗した時のエラー。文言はそのまま表示する
    @State private var errorMessage: String?
    /// トークンの発行が進行中かどうか。`APITokenModel.loading` は一覧の再取得も含むため、この画面の発行手順全体を 1 つの状態で持つ
    @State private var tokenPreparing = false

    var body: some View {
        VStack(spacing: 0) {
            ProgressSegments(total: Step.allCases.count, filled: step.rawValue + 1)
                .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                .frame(height: 44)
            // 見出しとビジュアルの間の余白は画面の高さに応じて伸ばし (ボタンを下に寄せる)、
            // 収まらない高さ (大きな文字サイズ・トークンと curl を同時に出す画面) ではスクロールさせる
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        heading
                            .padding(.horizontal, DesignMetrics.heroHorizontalPadding)
                            .padding(.top, 28)
                        Spacer(minLength: 16)
                        visual
                            .padding(.horizontal, DesignMetrics.heroHorizontalPadding)
                        Spacer(minLength: 16)
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(Color.destructive)
                                .padding(.horizontal, DesignMetrics.heroHorizontalPadding)
                                .padding(.bottom, 12)
                                .accessibilityIdentifier("onboarding_error")
                        }
                        buttons
                            .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                            .padding(.bottom, 8)
                    }
                    .frame(minHeight: proxy.size.height)
                    .id(step)
                    .transition(.opacity)
                }
            }
        }
        .screenBackground()
        .animation(.easeInOut(duration: 0.2), value: step)
        .task(id: step) {
            await refreshAuthorization()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // OS の設定アプリで権限を変えて戻ってきた時に、トークンの画面のボタンを切り替える
            Task { await refreshAuthorization() }
        }
    }

    // MARK: - 見出し

    @ViewBuilder
    private var heading: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch step {
            case .concept:
                // 製品名。翻訳対象ではないため verbatim
                Text(verbatim: "Signalarm").eyebrowStyle()
                // ja: どんな Webhook も本物のアラームに
                Text("Turn any webhook into a real alarm")
                    .font(.largeTitle.bold())
                // ja: サービスから HTTP リクエストを 1 つ送るだけで、この iPhone が鳴ります。通知ではなくアラームなので、サイレントモードや集中モードでも、アプリを閉じていても鳴ります。
                lead(Text("Send one HTTP request from your service and this iPhone rings. Not a notification but an alarm that cuts through Silent mode and Focus even when the app is closed."))
            case .alarms:
                stepEyebrow(1)
                // ja: アラームを許可
                Text("Allow alarms")
                    .font(.largeTitle.bold())
                // ja: Signalarm は標準の時計と同じ AlarmKit で鳴ります。この許可が無いと何も鳴りません。
                lead(Text("Signalarm rings through AlarmKit, the same system as the built-in Clock. Nothing can ring without this permission."))
            case .push:
                stepEyebrow(2)
                // ja: 通知を許可
                Text("Allow notifications")
                    .font(.largeTitle.bold())
                // ja: サービスからの依頼は push でこの iPhone に届きます。アプリを閉じている間もアラームの依頼を受け取れます。
                lead(Text("Your services reach this iPhone through push. That is how an alarm request arrives while the app is closed."))
            case .token:
                stepEyebrow(3)
                // ja: 最初の API トークン
                Text("Your first API token")
                    .font(.largeTitle.bold())
                // ja: 下記の curl コマンドで iPhone のアラームが鳴ります
                lead(Text("Run the curl command below and this iPhone's alarm rings."))
            }
        }
        .foregroundStyle(Color.paper)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 権限・トークンの 3 画面に付ける「Step n of 3」。コンセプトの画面は数えない
    private func stepEyebrow(_ index: Int) -> some View {
        // ja: ステップ %lld / %lld
        Text("Step \(index) of \(Step.allCases.count - 1)").eyebrowStyle()
    }

    private func lead(_ text: Text) -> some View {
        text
            .font(.body)
            .foregroundStyle(Color.paperSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 中央のビジュアル

    @ViewBuilder
    private var visual: some View {
        switch step {
        case .concept:
            conceptFlow
        case .alarms:
            permissionCard(
                systemImage: "bell",
                // ja: アラームにできること
                title: Text("What alarms can do"),
                lines: [
                    // ja: サイレントモードと集中モードでも鳴る
                    Text("Ring in Silent mode and every Focus"),
                    // ja: ロック画面に全画面で表示
                    Text("Show full screen on the Lock Screen"),
                    // ja: 止めるまで鳴り続ける
                    Text("Keep ringing until you stop them"),
                ]
            )
        case .push:
            permissionCard(
                systemImage: "iphone",
                // ja: push の用途
                title: Text("What push is used for"),
                lines: [
                    // ja: サービスからのアラーム依頼を届ける
                    Text("Deliver alarm requests from your services"),
                    // ja: バックグラウンドでアラームを登録する
                    Text("Schedule the alarm in the background"),
                    // ja: 宣伝や無関係なバナーは送らない
                    Text("No marketing and no unrelated banners"),
                ]
            )
        case .token:
            tokenVisual
        }
    }

    /// コンセプト画面の 3 段のフロー。3 段目 (この iPhone が鳴る) だけ枠とアイコンを橙にする
    private var conceptFlow: some View {
        VStack(spacing: 0) {
            flowNode(
                systemImage: "server.rack",
                // ja: あなたのサービス
                title: Text("Your service"),
                // 連携先の名前 (固有名詞) の列挙。翻訳しない
                subtitle: Text(verbatim: "GitHub Actions · Home Assistant · cron"),
                highlighted: false
            )
            flowConnector
            flowNode(
                systemImage: "terminal",
                // 製品名 + API。翻訳しない
                title: Text(verbatim: "Signalarm API"),
                subtitle: Text(verbatim: "POST /v1/alarms"),
                monospacedSubtitle: true,
                highlighted: false
            )
            flowConnector
            flowNode(
                systemImage: "bell",
                // ja: この iPhone が鳴る
                title: Text("This iPhone rings"),
                // ja: ロック画面に AlarmKit のアラーム
                subtitle: Text("AlarmKit alarm on the Lock Screen"),
                highlighted: true
            )
        }
    }

    private var flowConnector: some View {
        Rectangle()
            .fill(Color.signalLine)
            .frame(width: 1, height: 28)
    }

    /// フローの 1 段。`monospacedSubtitle` はエンドポイント (`POST /v1/alarms`) のように等幅で見せる補足に付ける
    private func flowNode(systemImage: String, title: Text, subtitle: Text, monospacedSubtitle: Bool = false, highlighted: Bool) -> some View {
        HStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.title2)
                .frame(width: 32)
                .foregroundStyle(highlighted ? Color.signal : Color.paperSecondary)
            VStack(alignment: .leading, spacing: 3) {
                title
                    .font(.headline)
                    .foregroundStyle(Color.paper)
                subtitle
                    .font(monospacedSubtitle ? .footnote.monospaced() : .footnote)
                    .foregroundStyle(Color.paperTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .card(border: highlighted ? .signalLine : .hairline)
    }

    /// 権限画面のカード。何ができる権限かを 3 行で示す (pre-permission)
    private func permissionCard(systemImage: String, title: Text, lines: [Text]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.signalText)
                    .frame(width: 40, height: 40)
                    .background(Color.signalSoft, in: RoundedRectangle(cornerRadius: DesignMetrics.smallButtonCornerRadius, style: .continuous))
                title
                    .font(.headline)
                    .foregroundStyle(Color.paper)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.signal)
                        line
                            .font(.subheadline)
                            .foregroundStyle(Color.paperSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(cornerRadius: DesignMetrics.featureCardCornerRadius)
    }

    /// トークン画面のカードと curl。発行中はカードの位置に ProgressView、失敗時はエラー文と再試行ボタンを出す
    @ViewBuilder
    private var tokenVisual: some View {
        if let issued = tokenModel.issued {
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    // ja: トークン
                    Text("Token").eyebrowStyle(color: .paperTertiary)
                    Text(verbatim: issued.secret)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(Color.paper)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("onboarding_token_secret")
                    HStack {
                        IssuedSecretSavedNote(saved: tokenModel.issuedSecretSaved)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = issued.secret
                        } label: {
                            // ja: コピー
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(SoftAccentButtonStyle())
                        .accessibilityIdentifier("onboarding_token_copy")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(border: .signalLine)
                CurlExampleWithFireTime(
                    curl: tokenModel.curlExample(issued: issued),
                    hasSecret: true,
                    quietHours: issued.token.quietHours,
                    copyIdentifier: "onboarding_curl_copy"
                )
                if let usageExampleFireDate {
                    usageExampleCard(fireDate: usageExampleFireDate)
                }
            }
        } else if tokenPreparing {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(spacing: 16) {
                if let errorMessage = tokenModel.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("onboarding_token_error")
                }
                Button {
                    Task { await prepareToken() }
                } label: {
                    // ja: もう一度発行する
                    Text("Try issuing again")
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding_token_retry")
            }
            .padding(16)
            .card()
        }
    }

    /// この iPhone から例のリクエストを送った後に出す、鳴るまでのカウントダウンのカード
    private func usageExampleCard(fireDate: Date) -> some View {
        VStack(spacing: 10) {
            // ja: リクエストを送りました
            Text("Request sent").eyebrowStyle(color: .paperTertiary)
            // `Text(_:style: .timer)` は発火日時を過ぎるとカウントアップに転じるため、区間付きのタイマーで 0:00 に止める
            Text(timerInterval: fireDate.addingTimeInterval(-APITokenUsageExample.fireDelay)...fireDate, countsDown: true)
                .font(.clockDigits)
                .monospacedDigit()
                .foregroundStyle(Color.signalText)
                .accessibilityIdentifier("onboarding_usage_example_time")
            // ja: 0:00 になるとこの iPhone のアラームが鳴ります
            Text("this iPhone's alarm rings at 0:00")
                .font(.subheadline)
                .foregroundStyle(Color.paperTertiary)
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .card(cornerRadius: DesignMetrics.featureCardCornerRadius)
    }

    // MARK: - ボタン

    @ViewBuilder
    private var buttons: some View {
        VStack(spacing: 4) {
            switch step {
            case .concept:
                Button {
                    advance(to: .alarms)
                } label: {
                    // ja: はじめる
                    Text("Get started")
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding_get_started")
                // 副ボタンが無い画面でも下の余白 (テキストボタンの高さ) を揃える
                Color.clear.frame(height: DesignMetrics.textButtonHeight)
            case .alarms:
                Button {
                    Task { await requestAlarmAuthorization(then: .push) }
                } label: {
                    // ja: アラームを許可
                    Text("Allow alarms")
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding_allow_alarms")
                notNowButton(next: .push)
            case .push:
                Button {
                    Task { await requestNotificationAuthorization(then: .token) }
                } label: {
                    // ja: 通知を許可
                    Text("Allow notifications")
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding_allow_notifications")
                notNowButton(next: .token)
            case .token:
                if let issued = tokenModel.issued, usageExampleFireDate == nil {
                    usageExampleButton(issued: issued)
                    Button {
                        complete()
                    } label: {
                        // ja: ホームへ
                        Text("Go to home")
                    }
                    .buttonStyle(TextButtonStyle())
                    .accessibilityIdentifier("onboarding_go_home")
                } else {
                    Button {
                        complete()
                    } label: {
                        if tokenModel.issued == nil {
                            // ja: あとで発行する
                            Text("Issue a token later")
                        } else {
                            // ja: ホームへ
                            Text("Go to home")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(tokenPreparing)
                    .accessibilityIdentifier(tokenModel.issued == nil ? "onboarding_issue_later" : "onboarding_go_home")
                    Color.clear.frame(height: DesignMetrics.textButtonHeight)
                }
            }
        }
    }

    /// トークンの画面の主ボタン。権限が揃っていれば例のリクエストを送り、揃っていなければ先に権限を求めるか設定アプリへ誘導する
    @ViewBuilder
    private func usageExampleButton(issued: IssuedAPIToken) -> some View {
        switch UsageExamplePrerequisite.evaluate(alarm: alarmAuthorization, notification: notificationAuthorization) {
        case .ready:
            Button {
                Task { await sendUsageExample(issued: issued) }
            } label: {
                // ja: この iPhone から同じリクエストを送る
                Label("Send the same request from this iPhone", systemImage: "bell.and.waves.left.and.right")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(usageExampleSending)
            .accessibilityIdentifier("onboarding_send_usage_example")
        case .requestAlarms:
            Button {
                Task { await requestAlarmAuthorization(then: nil) }
            } label: {
                // ja: アラームを許可
                Text("Allow alarms")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding_allow_alarms")
        case .openSettingsForAlarms:
            Button {
                openSystemSettings()
            } label: {
                // ja: 設定でアラームを許可
                Text("Allow alarms in Settings")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding_open_settings")
        case .requestNotifications:
            Button {
                Task { await requestNotificationAuthorization(then: nil) }
            } label: {
                // ja: 通知を許可
                Text("Allow notifications")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding_allow_notifications")
        case .openSettingsForNotifications:
            Button {
                openSystemSettings()
            } label: {
                // ja: 設定で通知を許可
                Text("Allow notifications in Settings")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding_open_notification_settings")
        }
    }

    /// 権限の画面の「あとで」ボタン。権限を求めずに `next` の画面へ進む (権限は後から設定 > Permissions で許可できる)
    private func notNowButton(next: Step) -> some View {
        Button {
            advance(to: next)
        } label: {
            // ja: あとで
            Text("Not now")
        }
        .buttonStyle(TextButtonStyle())
        .accessibilityIdentifier("onboarding_not_now")
    }

    // MARK: - 操作

    private func advance(to next: Step) {
        errorMessage = nil
        step = next
        if next == .token {
            Task { await prepareToken() }
        }
    }

    private func complete() {
        onboardingCompleted = true
    }

    /// AlarmKit と通知の権限の状態を読み直す (トークンの画面に入った時と、設定アプリから戻ってきた時)
    private func refreshAuthorization() async {
        alarmAuthorization = AlarmKitScheduler.authorizationState
        notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// OS の設定アプリのこのアプリの画面を開く。拒否済みの権限は requestAuthorization がダイアログを出さないため、ここから許可してもらう
    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    /// AlarmKit の権限を要求する。結果にかかわらず `next` へ進む (拒否時の再要求は設定 > Permissions から)。
    /// `next` が nil (トークンの画面からの要求) なら同じ画面に留まり、権限の状態を読み直して主ボタンを切り替える
    private func requestAlarmAuthorization(then next: Step?) async {
        do {
            _ = try await AlarmKitScheduler.requestAuthorization()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        if let next {
            advance(to: next)
        } else {
            await refreshAuthorization()
        }
    }

    /// 通知の権限を要求し、結果にかかわらず APNs へ登録して `next` へ進む
    /// (許可の有無に関わらずデバイストークンは取得できる。AppDelegate は起動時に登録だけを行い、権限の要求はここと設定に任せる)。
    /// `next` が nil (トークンの画面からの要求) なら同じ画面に留まり、権限の状態を読み直して主ボタンを切り替える
    private func requestNotificationAuthorization(then next: Step?) async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        UIApplication.shared.registerForRemoteNotifications()
        if let next {
            advance(to: next)
        } else {
            await refreshAuthorization()
        }
    }

    /// 最初のトークンを発行する。既にトークンがある (再オンボーディング) 場合は発行せず、この画面を飛ばす。
    /// 一覧の取得に失敗した (未サインイン等) 場合は発行を試みず、エラーと再試行ボタンを出す。
    /// 起動時のサインインが失敗したままなら (オフラインでの初回起動等) ここでやり直す。前面復帰時の再試行はホームにしか無く、
    /// オンボーディング中はこの再試行が唯一の回復経路になるため
    private func prepareToken() async {
        guard !tokenPreparing else { return }
        tokenPreparing = true
        defer { tokenPreparing = false }
        if AccountSession.shared.uid == nil {
            await AccountSession.shared.signIn()
        }
        await tokenModel.load()
        guard tokenModel.errorMessage == nil else { return }
        // 発行済みのトークンがある (同じ端末への入れ直し等) なら、この画面で見せる平文が無いためホームへ進む
        guard tokenModel.tokens.isEmpty else {
            complete()
            return
        }
        await tokenModel.issue()
    }

    /// curl の例と同じリクエストをこの iPhone から送る。await の間に連打されると別 id のアラームが重複登録されるため、送信中はボタンを無効にして再入を防ぐ
    private func sendUsageExample(issued: IssuedAPIToken) async {
        guard !usageExampleSending else { return }
        usageExampleSending = true
        defer { usageExampleSending = false }
        do {
            usageExampleFireDate = try await tokenModel.sendUsageExample(issued: issued)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            // 端末の登録が無い・届けられなかった時は、案内のとおり待って押し直せば通るよう、ここで端末の登録をやり直す
            // (オンボーディングの間は、ホームの前面復帰による登録のやり直しが走らないため)
            switch error {
            case AlarmifyAPIError.server(_, "no_device_registered"?, _), AlarmifyAPIError.notDelivered:
                await AccountSession.shared.retryDeviceRegistration()
            default:
                break
            }
        }
    }
}

#Preview("Concept") {
    OnboardingView()
}
