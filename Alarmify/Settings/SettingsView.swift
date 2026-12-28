import AlarmKit
import AuthenticationServices
import LicenseList
import StoreKit
import SwiftUI
import UserNotifications

/// 設定画面。プランとペイウォールへの導線、権限の状態、アカウント ID とお問い合わせ、法務ドキュメントへのリンク、
/// アプリ内からのアカウント削除 (App Store Review Guideline 5.1.1 (v)) を行う。構成と文言は design_handoff/screens/settings.md
struct SettingsView: View {
    /// 削除フローの進行状態
    private enum DeletionState: Equatable {
        case idle
        case deleting
        case deleted
        case failed(message: String)
    }

    @State private var session = AccountSession.shared
    @State private var deletionState: DeletionState = .idle
    /// 今月の登録数と上限の取得の状態
    @State private var monthlyUsage = MonthlyUsageModel()
    /// App Store の購読の管理のシートを出しているか (アカウントの削除の確認から開く)
    @State private var manageSubscriptionsPresented = false

    /// entitlement 判定のキャッシュ (ProEntitlement.cacheEntitlement が更新する)。
    /// 購入・復元の直後に表示を追従させるため @AppStorage で購読する
    @AppStorage(.proEntitlementActive) private var proEntitlementActive = false
    /// entitlement の失効日時 (請求猶予期間があればその終了日時、epoch 秒)。買い切り・未購入では保存されないため Optional
    @AppStorage(.proEntitlementExpiration) private var proEntitlementExpiration: Double?
    /// 表示中のペイウォールの文脈。nil の間はペイウォールを出さない
    @State private var paywallTrigger: PaywallTrigger?
    /// プラン表示の判定に使う現在時刻。
    /// @AppStorage の値は時計が失効日時を越えても変わらないため、画面を開いたまま失効した時に
    /// body を再評価させる状態としてここに持つ (PR #20 レビュー指摘)
    @State private var now = Date.now
    /// バックグラウンドから戻った時に now と権限の状態を取り直すための scene の状態
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// Sign in with Apple のボタンの配色を背景と逆にするために読む (Apple の Human Interface Guidelines の推奨)
    @Environment(\.colorScheme) private var colorScheme
    /// 削除の確認ダイアログの表示状態
    @State private var deletionConfirmation = false
    /// 削除したアカウントが削除の直前に Pro だったか。削除の後は新しいアカウントでサインインし直し、
    /// `isPro` がそのアカウントの状態に変わるため、削除の完了の案内 (購読の解約の導線) はこの値で出し分ける
    @State private var deletedAccountWasPro = false
    @State private var alarmAuthorization = AlarmKitScheduler.authorizationState
    /// 通知の権限。取得前は nil (行の値を空にする)
    @State private var notificationAuthorization: UNAuthorizationStatus?
    /// 権限の要求に失敗した時のエラー
    @State private var permissionError: String?
    /// 開発者メニューの行を出すか。TestFlight では判定が非同期に終わるため状態として持つ
    @State private var developerMenuAvailable = DeveloperMenu.isAvailable

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ja: プラン
                SectionHeader(Text("Plan"), dense: true)
                planCard

                // ja: 権限
                SectionHeader(Text("Permissions"), dense: true)
                permissionsCard

                // ja: 音
                SectionHeader(Text("Sound"), dense: true)
                NavigationLink {
                    AlarmSoundsView(store: .shared)
                } label: {
                    // ja: アラーム音
                    row(Text("Alarm sound"), chevron: true)
                }
                .buttonStyle(.plain)
                .card()
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .accessibilityIdentifier("settings_alarm_sound")

                // ja: アカウント
                SectionHeader(Text("Account"), dense: true)
                accountCard

                // ja: 法務情報
                SectionHeader(Text("Legal"), dense: true)
                legalCard

                if developerMenuAvailable {
                    NavigationLink {
                        DeveloperMenuView()
                    } label: {
                        // ja: 開発者メニュー
                        row(Text("Developer menu"), chevron: true)
                    }
                    .buttonStyle(.plain)
                    .card()
                    .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                    .padding(.top, 14)
                    .accessibilityIdentifier("debug_menu")
                }

                Button {
                    deletionConfirmation = true
                } label: {
                    HStack {
                        // ja: アカウントを削除
                        Text("Delete Account")
                            .font(.body)
                            .foregroundStyle(Color.destructive)
                        if deletionState == .deleting {
                            Spacer()
                            ProgressView()
                        }
                    }
                    .rowPadding()
                }
                .buttonStyle(.plain)
                .card()
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 14)
                .accessibilityIdentifier("settings_delete_account")
                .disabled(session.uid == nil || deletionState == .deleting || session.appleSignInInProgress)

                if case .failed(let message) = deletionState {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 12)
                        .accessibilityIdentifier("settings_delete_error")
                }
                if let permissionError {
                    Text(permissionError)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 12)
                        .accessibilityIdentifier("settings_permission_error")
                }
            }
            .padding(.bottom, 24)
        }
        .screenBackground()
        // ja: 設定
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $paywallTrigger) { trigger in
            PaywallPage(trigger: trigger)
        }
        .task(id: proEntitlementExpiration) {
            await refreshNowAtExpiration()
        }
        .task { await refreshPermissions() }
        .task { await refreshDeveloperMenuAvailability() }
        // アカウントとプランが変わった時 (Pro の購入を含む) に、前の値を今の値として出さないよう取り直す
        .task(id: "\(session.uid ?? "")-\(isPro)") {
            await monthlyUsage.load(client: session.client, signedIn: session.uid != nil)
        }
        .manageSubscriptionsSheet(isPresented: $manageSubscriptionsPresented)
        .accountSwitchConfirmationAlert(session: session)
        .onChange(of: scenePhase) { _, phase in
            // Task.sleep はアプリが停止している間は進まないため、前面に戻った時にも取り直す。
            // OS の設定アプリで権限を変えて戻った時も同じタイミングで読み直す
            if phase == .active {
                now = .now
                Task { await refreshPermissions() }
                Task { await refreshDeveloperMenuAvailability() }
                // 外部サービスからの登録と月の切り替わりで、表示中に変わるため
                Task { await monthlyUsage.load(client: session.client, signedIn: session.uid != nil) }
            }
        }
        // iOS 26 の confirmationDialog はポップオーバーで出てキャンセルのボタンを表示しないため、
        // 「削除する」と「キャンセル」を並べて見せられる alert にしている
        .alert(
            // ja: アカウントを削除しますか?
            Text("Delete your account?"),
            isPresented: $deletionConfirmation
        ) {
            Button(role: .destructive) {
                Task { await deleteAccount() }
            } label: {
                // ja: 削除する
                Text("Delete")
            }
            .accessibilityIdentifier("settings_delete_confirm")
            Button(role: .cancel) {
            } label: {
                // ja: キャンセル
                Text("Cancel")
            }
            if isPro {
                Button {
                    manageSubscriptionsPresented = true
                } label: {
                    // ja: サブスクリプションを管理
                    Text("Manage Subscription")
                }
                .accessibilityIdentifier("settings_delete_manage_subscription")
            }
        } message: {
            if isPro {
                // ja: サーバー上の API トークン・端末情報・アラーム履歴がすべて消え、元に戻せません。この iPhone に登録済みのアラームは取り消されません。Pro のサブスクリプションは自動では解約されず、請求が続きます。止める場合は「サブスクリプションを管理」から解約してください。
                Text("Your API tokens, device information, and alarm history are permanently removed from the server. This cannot be undone. Alarms already scheduled on this iPhone are not cancelled. Your Pro subscription is not cancelled automatically and will keep billing; to stop it, cancel it from Manage Subscription.")
            } else {
                // ja: サーバー上の API トークン・端末情報・アラーム履歴がすべて消え、元に戻せません。この iPhone に登録済みのアラームは取り消されません。
                Text("Your API tokens, device information, and alarm history are permanently removed from the server. This cannot be undone. Alarms already scheduled on this iPhone are not cancelled.")
            }
        }
        .alert(
            // ja: アカウントを削除しました
            Text("Your account has been deleted"),
            isPresented: .init(
                get: { deletionState == .deleted },
                set: { presented in
                    if !presented {
                        deletionState = .idle
                    }
                }
            )
        ) {
            Button {
                deletionState = .idle
            } label: {
                // ja: OK
                Text("OK")
            }
            if deletedAccountWasPro {
                Button {
                    deletionState = .idle
                    manageSubscriptionsPresented = true
                } label: {
                    // ja: サブスクリプションを管理
                    Text("Manage Subscription")
                }
            }
        } message: {
            if deletedAccountWasPro {
                // ja: この iPhone に登録済みのアラームは残っています。不要な場合は「登録済みのアラーム」から取り消してください。Pro のサブスクリプションは解約されていないため、止める場合は「サブスクリプションを管理」から解約してください。
                Text("Alarms already scheduled on this iPhone remain. Cancel them from the alarm list if you no longer need them. Your Pro subscription has not been cancelled; to stop it, cancel it from Manage Subscription.")
            } else {
                // ja: この iPhone に登録済みのアラームは残っています。不要な場合は「登録済みのアラーム」から取り消してください。
                Text("Alarms already scheduled on this iPhone remain. Cancel them from the alarm list if you no longer need them.")
            }
        }
    }

    // MARK: - カード

    /// プランの表示とペイウォールへの導線を 1 枚のカードにまとめる。無料の時はプランの下に主ボタンを置いて Pro への導線を目立たせる (#142。bannzai/Focus の設定画面のプランのセクションに揃える)
    private var planCard: some View {
        VStack(spacing: 12) {
            HStack {
                // ja: プラン
                Text("Plan")
                    .font(.body)
                    .foregroundStyle(Color.paper)
                Spacer()
                planText
                    .font(.body)
                    .foregroundStyle(Color.paperTertiary)
            }
            .accessibilityIdentifier("settings_plan")
            HStack {
                // ja: 今月のアラーム登録数
                Text("Alarms registered this month")
                    .font(.body)
                    .foregroundStyle(Color.paper)
                Spacer()
                if let usage = monthlyUsage.usage {
                    Text(monthlyUsageText(usage: usage))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(usage.limitReached ? Color.destructive : Color.paperTertiary)
                } else if monthlyUsage.errorMessage != nil {
                    // ja: 取得できませんでした
                    Text("Couldn't load")
                        .font(.footnote)
                        .foregroundStyle(Color.paperTertiary)
                } else {
                    ProgressView()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings_monthly_usage")
            if monthlyUsage.usage?.limitReached == true {
                // ja: 今月の上限に達したため、サービスからの新しいアラームは来月まで登録されません。
                Text("You've reached this month's limit, so new alarms from your services won't be registered until next month.")
                    .font(.footnote)
                    .foregroundStyle(Color.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings_monthly_usage_limit_reached")
            }
            if !isPro {
                Button {
                    paywallTrigger = .settings
                } label: {
                    // ja: Pro にアップグレード
                    Text("Upgrade to Pro")
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("settings_upgrade_button")
            }
        }
        .rowPadding()
        .card()
        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
    }

    /// プランの値。Pro は失効日時があれば併記する (買い切り・猶予期間なしでは日時が無い)
    private var planText: Text {
        guard isPro else {
            // ja: 無料
            return Text("Free")
        }
        if let expiration = proEntitlementExpiration.map(Date.init(timeIntervalSince1970:)) {
            // ja: Pro (%@ まで)
            return Text("Pro until \(expiration, format: .dateTime.month(.abbreviated).day())")
        }
        return Text(verbatim: "Pro")
    }

    private var permissionsCard: some View {
        VStack(spacing: 0) {
            Button {
                Task { await handleAlarmPermissionTap() }
            } label: {
                HStack {
                    // ja: アラーム
                    Text("Alarms")
                        .font(.body)
                        .foregroundStyle(Color.paper)
                    Spacer()
                    alarmAuthorizationText
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                }
                .rowPadding()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings_permission_alarms")
            HairlineDivider()
            Button {
                Task { await handleNotificationPermissionTap() }
            } label: {
                HStack {
                    // ja: 通知
                    Text("Notifications")
                        .font(.body)
                        .foregroundStyle(Color.paper)
                    Spacer()
                    if let notificationAuthorization {
                        notificationAuthorizationText(notificationAuthorization)
                            .font(.body)
                            .foregroundStyle(Color.paperTertiary)
                    }
                }
                .rowPadding()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings_permission_notifications")
        }
        .card()
        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
    }

    private var accountCard: some View {
        VStack(spacing: 0) {
            HStack {
                // ja: アカウント ID
                Text("Account ID")
                    .font(.body)
                    .foregroundStyle(Color.paper)
                Spacer()
                if let uid = session.uid {
                    Text(verbatim: uid)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color.paperTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160, alignment: .trailing)
                        .textSelection(.enabled)
                } else {
                    // ja: サインイン中
                    Text("Signing in")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                }
            }
            .rowPadding()
            .accessibilityIdentifier("settings_account_id")
            HairlineDivider()
            appleAccountRow
            HairlineDivider()
            NavigationLink {
                ContactUsView()
            } label: {
                // ja: お問い合わせ
                row(Text("Contact Us"), chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings_contact_us")
        }
        .card()
        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
    }

    /// Sign in with Apple の導線。サインインしなくても従来どおり使え、複数の iPhone で同じアカウントを使う時・機種変更で引き継ぐ時にだけサインインする
    @ViewBuilder
    private var appleAccountRow: some View {
        if session.appleIDLinked {
            HStack {
                // ja: Apple アカウント
                Text("Apple Account")
                    .font(.body)
                    .foregroundStyle(Color.paper)
                Spacer()
                // ja: サインイン済み
                Text("Signed in")
                    .font(.body)
                    .foregroundStyle(Color.paperTertiary)
            }
            .rowPadding()
            .accessibilityIdentifier("settings_apple_account")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                SignInWithAppleButton(.signIn) { request in
                    session.prepare(appleIDRequest: request)
                } onCompletion: { result in
                    Task { await session.completeSignInWithApple(result: result) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                // SignInWithAppleButton は表示した後にスタイルが変わっても描き直さない (simtunnel で外観を切り替えて確認) ため、外観ごとに作り直す
                .id(colorScheme)
                .frame(height: 44)
                .disabled(session.uid == nil || session.appleSignInInProgress || session.accountDeletionInProgress)
                .accessibilityIdentifier("settings_sign_in_with_apple")
                // ja: 複数の iPhone で同じ API トークンを使う時や機種変更で引き継ぐ時にサインインします。無料プランでは、このアカウントに最後に追加した iPhone でのみアラームが鳴ります。
                Text("Sign in to use the same API token on multiple iPhones or to move to a new iPhone. On the free plan, alarms ring only on the iPhone added to this account most recently.")
                    .font(.footnote)
                    .foregroundStyle(Color.paperTertiary)
            }
            .rowPadding()
        }
        if session.appleSignInInProgress {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
        }
        if let appleSignInError = session.appleSignInError {
            Text(appleSignInError)
                .font(.footnote)
                .foregroundStyle(Color.destructive)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                .padding(.bottom, 12)
                .accessibilityIdentifier("settings_apple_sign_in_error")
        }
    }

    private var legalCard: some View {
        VStack(spacing: 0) {
            // ja: 利用規約
            Link(destination: LegalLinks.terms) { row(Text("Terms of Use"), chevron: true) }
            HairlineDivider()
            // ja: プライバシーポリシー
            Link(destination: LegalLinks.privacyPolicy) { row(Text("Privacy Policy"), chevron: true) }
            HairlineDivider()
            // ja: 特定商取引法に基づく表記
            Link(destination: LegalLinks.specifiedCommercialTransactionAct) { row(Text("Legal Notice"), chevron: true) }
            HairlineDivider()
            NavigationLink {
                LicenseListView()
                    .licenseViewStyle(.withRepositoryAnchorLink)
                    // ja: OSS ライセンス
                    .navigationTitle("Open Source Licenses")
            } label: {
                // ja: OSS ライセンス
                row(Text("Open Source Licenses"), chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings_oss_licenses")
        }
        .card()
        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
    }

    /// 遷移する行 (ラベルとシェブロン)
    private func row(_ label: Text, chevron: Bool) -> some View {
        HStack {
            label
                .font(.body)
                .foregroundStyle(Color.paper)
            Spacer()
            if chevron {
                RowChevron()
            }
        }
        .rowPadding()
        .contentShape(Rectangle())
    }

    // MARK: - 権限

    private var alarmAuthorizationText: Text {
        switch alarmAuthorization {
        case .authorized:
            // ja: 許可済み
            return Text("Allowed")
        case .denied:
            // ja: 拒否済み
            return Text("Denied")
        case .notDetermined:
            // ja: 未設定
            return Text("Not determined")
        @unknown default:
            // ja: 不明
            return Text("Unknown")
        }
    }

    private func notificationAuthorizationText(_ status: UNAuthorizationStatus) -> Text {
        switch status {
        case .authorized, .provisional, .ephemeral:
            // ja: 許可済み
            return Text("Allowed")
        case .denied:
            // ja: 拒否済み
            return Text("Denied")
        case .notDetermined:
            // ja: 未設定
            return Text("Not determined")
        @unknown default:
            // ja: 不明
            return Text("Unknown")
        }
    }

    /// 開発者メニューを出してよいかを判定し直して表示に反映する
    private func refreshDeveloperMenuAvailability() async {
        await DeveloperMenu.refreshAvailability()
        developerMenuAvailable = DeveloperMenu.isAvailable
    }

    private func refreshPermissions() async {
        alarmAuthorization = AlarmKitScheduler.authorizationState
        notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// 未確認ならその場で要求し、拒否済みなら OS の設定アプリを開く (再要求はアプリからはできない)
    private func handleAlarmPermissionTap() async {
        switch alarmAuthorization {
        case .notDetermined:
            do {
                alarmAuthorization = try await AlarmKitScheduler.requestAuthorization()
                permissionError = nil
            } catch {
                permissionError = error.localizedDescription
            }
        case .denied:
            openSystemSettings()
        default:
            break
        }
    }

    private func handleNotificationPermissionTap() async {
        switch notificationAuthorization {
        case .notDetermined:
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                permissionError = nil
            } catch {
                permissionError = error.localizedDescription
            }
            UIApplication.shared.registerForRemoteNotifications()
            await refreshPermissions()
        case .denied:
            openSystemSettings()
        default:
            break
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    // MARK: - プラン

    /// キャッシュした entitlement が今この瞬間も有効か
    private var isPro: Bool {
        cachedProActive(
            active: proEntitlementActive,
            expirationDate: proEntitlementExpiration.map(Date.init(timeIntervalSince1970:)),
            now: now
        )
    }

    /// 失効日時まで待ってから now を取り直す。
    /// 失効日時が無い (買い切り・未購入) 場合と、すでに過ぎている場合は待たない。
    /// 何度呼んでも now が現在時刻になるだけで、同じ状態へ収束する (冪等)
    private func refreshNowAtExpiration() async {
        guard let expirationDate = proEntitlementExpiration.map(Date.init(timeIntervalSince1970:)) else { return }
        let interval = expirationDate.timeIntervalSince(.now)
        guard interval > 0 else {
            now = .now
            return
        }
        try? await Task.sleep(for: .seconds(interval))
        now = .now
    }

    private func deleteAccount() async {
        deletedAccountWasPro = isPro
        deletionState = .deleting
        do {
            try await session.deleteAccount()
            deletionState = .deleted
        } catch let error as ASAuthorizationError where error.code == .canceled {
            // Apple のトークンの失効に必要なサインインのシートを閉じた。削除をやめたものとして扱う
            deletionState = .idle
        } catch {
            deletionState = .failed(message: error.localizedDescription)
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
}

extension View {
    /// 既存の Apple アカウントへの切り替えの前の確認 (`AccountSession.accountSwitchConfirmation`) を alert で出す。
    /// Sign in with Apple を始める画面 (設定とペイウォール) に付ける。ペイウォールはシートで出るため、シートを出している間も確認を出せるよう
    /// ペイウォールにも付ける。シートの表示中に設定の alert ではなくペイウォールの alert が出ることは未確認で、実機の購入の確認 (#14) で確かめる
    func accountSwitchConfirmationAlert(session: AccountSession) -> some View {
        alert(
            // ja: Apple アカウントに切り替えますか？
            Text("Switch to your Apple account?"),
            isPresented: Binding(
                get: { session.accountSwitchConfirmation != nil },
                set: { if !$0 { session.answerAccountSwitchConfirmation(proceeds: false) } }
            ),
            presenting: session.accountSwitchConfirmation
        ) { _ in
            Button(role: .destructive) {
                session.answerAccountSwitchConfirmation(proceeds: true)
            } label: {
                // ja: 切り替える
                Text("Switch")
            }
            .accessibilityIdentifier("account_switch_confirm")
            Button(role: .cancel) {
                session.answerAccountSwitchConfirmation(proceeds: false)
            } label: {
                // ja: キャンセル
                Text("Cancel")
            }
            .accessibilityIdentifier("account_switch_cancel")
        } message: { confirmation in
            Text(accountSwitchConfirmationMessage(tokensToBeDeleted: confirmation.tokensToBeDeleted))
        }
    }
}

/// Apple アカウントの切り替えの確認に出す、消えるトークンを示す文を返す。
/// `tokensToBeDeleted` が nil (取得できなかった) の時は 0 件と言わず、すべて消えると示す。純粋関数で、同じ入力に同じ結果を返す (冪等)
func accountSwitchConfirmationMessage(tokensToBeDeleted: [APIToken]?) -> String {
    switch tokensToBeDeleted {
    case let tokens? where !tokens.isEmpty:
        // ja: この Apple アカウントは別の iPhone で使われています。切り替えると、この iPhone のアラーム履歴と、この iPhone で発行した次の API トークンが削除され、元に戻せません: %@
        return String(localized: "This Apple account is already used on another iPhone. Switching deletes the following API tokens issued on this iPhone, and its alarm history. This cannot be undone: \(tokens.map { "\($0.name) (\($0.prefix))" }.formatted(.list(type: .and)))")
    case []?:
        // ja: この Apple アカウントは別の iPhone で使われています。切り替えると、この iPhone のアラーム履歴が削除され、元に戻せません。この iPhone で発行した API トークンはありません。
        return String(localized: "This Apple account is already used on another iPhone. Switching deletes this iPhone's alarm history. This cannot be undone. There are no API tokens issued on this iPhone.")
    default:
        // ja: この Apple アカウントは別の iPhone で使われています。切り替えると、この iPhone で発行した API トークンとアラーム履歴がすべて削除され、元に戻せません。
        return String(localized: "This Apple account is already used on another iPhone. Switching deletes all API tokens issued on this iPhone and its alarm history. This cannot be undone.")
    }
}

/// 設定の画面に出す今月の登録数と上限の取得の状態。アカウントとプランが変わるたび・前面に戻るたびに取り直す
@MainActor
@Observable
final class MonthlyUsageModel {
    /// 今月の登録数と上限。取得前・取得に失敗した時は nil (サーバーが正を持つ値のため、仮の値を出さない)
    private(set) var usage: MonthlyUsage?
    /// 直前の取得に失敗したエラーの説明。成功した時とサインイン前は nil
    private(set) var errorMessage: String?
    /// 取り直した回数。応答が届いた時にこの値が送った時と違えば、後から始めた取得があるので捨てる
    private var generation = 0

    /// 今月の利用数を取り直す。前のアカウントの値を別のアカウントの値として出さないよう、送る前に今の値を消す。
    /// サインイン前 (`signedIn` が false) は取得しない (取得できない状態をエラーと見せないため)
    func load(client: AlarmifyAPIClient, signedIn: Bool) async {
        generation += 1
        let requestGeneration = generation
        usage = nil
        errorMessage = nil
        guard signedIn else { return }
        do {
            let loaded = try await client.monthlyUsage()
            guard requestGeneration == generation else { return }
            usage = loaded
        } catch {
            guard requestGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// 設定の画面に出す、今月の登録数と月の上限の文 (例: 12 / 50)
func monthlyUsageText(usage: MonthlyUsage) -> String {
    // ja: %1$lld / %2$lld 件
    String(localized: "\(usage.scheduledAlarmCount) / \(usage.alarmsPerMonth)")
}
