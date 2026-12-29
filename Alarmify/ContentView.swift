import AlarmKit
import SwiftUI
import UserNotifications

/// ホーム。次に鳴るアラームのカード、直近の履歴、連携 (API トークン・レシピ) への導線を出す。
/// 構成と文言は design_handoff/screens/home.md。技術検証用の情報 (権限状態・登録済みアラーム・デバイストークン) は開発者メニューにある
struct ContentView: View {
    @State private var session = AccountSession.shared
    @State private var alarms: [Alarm] = []
    @State private var errorMessage: String?
    /// 直近の履歴の取得と、その結果
    @State private var historyModel = HomeHistoryModel()
    /// 発行済みの API トークン。履歴と次のアラームに送信元 (prefix) を出すこと、連携の行の件数、
    /// 連携レシピに埋める平文を keychain から引くのに使う
    @State private var tokens: [APIToken] = []
    /// トークン一覧の取得を始めた回数。取得ごとの番号に使う
    @State private var tokensLoadGeneration = 0
    /// `tokens` に結果を書いた取得の番号。これより前に始めて遅れて返った取得の結果で上書きしないために比べる
    /// (最後に始めた取得と比べると、その取得が取り消された時に、先に始めた取得の結果まで捨てて読み直しが抜ける)
    @State private var tokensAppliedGeneration = 0
    /// 表示中のペイウォールの文脈。履歴の続きを見る導線から開く
    @State private var paywallTrigger: PaywallTrigger?
    /// アラームの権限。ホームの先頭の、鳴らない理由の表示に使う
    @State private var alarmAuthorization = AlarmKitScheduler.authorizationState
    /// 通知の権限。取得前は nil (取得前に「許可が無い」と出さない)
    @State private var notificationAuthorization: UNAuthorizationStatus?
    /// 権限の要求に失敗した時のエラー
    @State private var permissionError: String?
    /// 最後に読んだリリースノートの版。今の版より古い間、新機能のお知らせのカードを出す
    @AppStorage(.latestReadReleaseNoteVersion) private var latestReadReleaseNoteVersion: String?
    /// 新機能の説明の画面を出しているか
    @State private var releaseNotePresented = false
    /// 設定アプリを開く (権限が拒否された時の直す操作)
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(homeAttentions(
                        alarmAuthorization: alarmAuthorization,
                        notificationAuthorization: notificationAuthorization,
                        deviceRegistration: session.deviceRegistration
                    ), id: \.self) { attention in
                        HomeAttentionCard(
                            attention: attention,
                            action: homeAttentionAction(attention: attention, alarmAuthorization: alarmAuthorization, notificationAuthorization: notificationAuthorization),
                            isDisabled: session.deviceRegistration == .registering,
                            perform: handleAttentionAction
                        )
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                        .padding(.bottom, 12)
                    }
                    if let permissionError {
                        Text(permissionError)
                            .font(.footnote)
                            .foregroundStyle(Color.destructive)
                            .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                            .padding(.bottom, 12)
                    }
                    if hasUnreadReleaseNote(releaseNoteVersion: ReleaseNotePage.version, latestReadReleaseNoteVersion: latestReadReleaseNoteVersion) {
                        ReleaseNoteCard { releaseNotePresented = true }
                            .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                            .padding(.bottom, 12)
                    }
                    nextAlarmCard
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                        .padding(.top, 4)
                    scheduledAlarmsRow
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                        .padding(.top, 12)

                    // ja: 直近のアラーム
                    SectionHeader(Text("Recent alarms"))
                    historyCard
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)

                    // ja: 連携
                    SectionHeader(Text("Connect"))
                    connectCard
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(Color.destructive)
                            .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                            .padding(.top, 16)
                            .accessibilityIdentifier("home_error")
                    }
                }
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Signalarm")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        // ja: 設定
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("open_settings")
                }
            }
            .refreshable {
                refresh()
                await loadRemote()
            }
            // 起動直後はサインインの完了前に走って履歴を取れないため、uid が決まったらもう一度読む
            .task(id: session.uid) {
                refresh()
                await refreshPermissions()
                await loadRemote()
            }
            .task {
                // push (Notification Service Extension / background push) や開発者メニューで登録・取消されたアラームと、発火による状態の変化を
                // 再読み込みを待たずに反映する。前面中に Extension が登録した時は、この app 本体しか報告を送れず前面復帰も起きないため、
                // ここで Extension が積んだ報告を送り、サーバー側に増えた履歴も読み直す
                for await alarms in AlarmKitScheduler.alarmUpdates {
                    self.alarms = alarms
                    await session.flushAlarmApplyReports()
                    await historyModel.load()
                }
            }
            .onChange(of: session.alarmApplyReportsFlushedAt) {
                // この端末の反映結果がサーバーに届いたので、履歴の状態表示を読み直す
                Task { await historyModel.load() }
            }
            .sheet(item: $paywallTrigger, onDismiss: {
                // Pro を購入・復元して閉じた時に、無料プランの 3 件のままの履歴を読み直す (サーバーのプランは RevenueCat の webhook で変わるため、
                // 反映が遅れていればこの読み直しではまだ 3 件で、次の再読み込みで増える)
                Task { await historyModel.load() }
            }) { trigger in
                PaywallPage(trigger: trigger)
            }
            .fullScreenCover(isPresented: $releaseNotePresented) {
                ReleaseNotePage()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                refresh()
                // 設定アプリで許可を変えて戻った時に、先頭の表示を消す
                Task { await refreshPermissions() }
                // 起動時のサインインが一過性のエラーで失敗していた場合、前面復帰のたびにやり直す。
                // サインインの中で未送信の適用結果も送られるため、その後に履歴を読み直す
                Task {
                    await session.signIn()
                    await loadRemote()
                }
            }
        }
        .tint(Color.signalText)
    }

    // MARK: - 次に鳴るアラーム

    /// 発火時刻を過ぎたアラームを (再読み込みを待たずに) その場でカードから外すため、
    /// 残り時間の表示と同じ 1 秒周期で「次に鳴るアラーム」を判定し直す
    private var nextAlarmCard: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let nextAlarm = nextAlarm(now: context.date), let fireDate = nextAlarm.fixedFireDate {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        // ja: 次に鳴るアラーム
                        Text("Next alarm").eyebrowStyle()
                        Spacer()
                        // ja: %@後に鳴ります
                        Text("Rings in \(Text(fireDate, style: .relative))")
                            .font(.footnote)
                            .foregroundStyle(Color.paperTertiary)
                    }
                    HStack(alignment: .lastTextBaseline, spacing: 12) {
                        // 午前・午後は端末の時刻設定に従う。12 時間表示で省略すると 13:30 が「01:30」になり発火時刻を誤認させる (24 時間表示では表示されない)
                        Text(fireDate, format: .dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
                            .font(.clockDigits)
                            .monospacedDigit()
                            .foregroundStyle(Color.paper)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        nextAlarmDayText(fireDate: fireDate, now: context.date)
                            .font(.body)
                            .foregroundStyle(Color.paperSecondary)
                    }
                    AlarmTitleText(title: AlarmTitleStore.shared.title(id: nextAlarm.id))
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    // 送信元のトークン。サーバーの履歴に同じ id があるものだけ分かる (アプリ内のテストアラームには無い)。
                    // 名前 (`APIToken.name`) は長さが決まらず 1 行の札に収まらないため、ここでは出さず API トークンの画面で出す
                    if let prefix = historyModel.history.first(where: { $0.id == nextAlarm.id.uuidString.lowercased() }).flatMap({ tokens.prefix(tokenID: $0.tokenID) }) {
                        Chip(text: Text(verbatim: prefix))
                    }
                }
                .padding(DesignMetrics.homeCardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(border: .signalLine)
                .accessibilityIdentifier("home_next_alarm")
            } else {
                VStack(spacing: 16) {
                    // ja: 次に鳴るアラームはありません
                    Text("No upcoming alarm")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                        // 識別子はカードではなく文言に付ける (コンテナに付けると中のボタンの識別子を上書きしてしまう)
                        .accessibilityIdentifier("home_next_alarm_empty")
                    Button {
                        Task { await scheduleTestAlarm() }
                    } label: {
                        // ja: 1 分後にテストアラームを鳴らす
                        Text("Ring a test alarm in 1 minute")
                    }
                    .buttonStyle(SecondaryButtonStyle(height: DesignMetrics.homeCardButtonHeight))
                    .accessibilityIdentifier("home_next_alarm_ring_test")
                }
                .padding(DesignMetrics.homeCardPadding)
                .frame(maxWidth: .infinity)
                .card()
            }
        }
    }

    /// 登録済みアラームの一覧 (`ScheduledAlarmsList`) を開く行。件数を添える。
    /// アプリ内から登録済みアラームを取り消せる導線として App Store 版にも残す (アカウント削除後の案内文が指す「登録済みのアラーム」)
    private var scheduledAlarmsRow: some View {
        NavigationLink {
            ScheduledAlarmsList(alarms: alarms, titles: .shared, errorMessage: errorMessage, cancel: cancel)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "alarm")
                    .font(.body)
                    .foregroundStyle(Color.paperTertiary)
                    .frame(width: 24)
                // ja: 登録済みのアラーム
                Text("Scheduled alarms")
                    .font(.body)
                    .foregroundStyle(Color.paper)
                Spacer()
                Text(alarms.count, format: .number)
                    .font(.body)
                    .foregroundStyle(Color.paperTertiary)
                RowChevron()
            }
            .rowPadding()
        }
        .buttonStyle(.plain)
        .card()
        .accessibilityIdentifier("home_scheduled_alarms")
    }

    /// 次に鳴るアラーム。この端末に登録済みの固定日時のアラームのうち、発火時刻が `now` より後の最も早いもの
    private func nextAlarm(now: Date) -> Alarm? {
        alarms
            .filter { ($0.fixedFireDate ?? .distantPast) > now }
            .min { ($0.fixedFireDate ?? .distantFuture) < ($1.fixedFireDate ?? .distantFuture) }
    }

    /// 発火日の表記。今日 / 明日は語で、それ以外は月日で出す
    private func nextAlarmDayText(fireDate: Date, now: Date) -> Text {
        switch nextAlarmDay(fireDate: fireDate, now: now) {
        case .today:
            // ja: 今日
            return Text("Today")
        case .tomorrow:
            // ja: 明日
            return Text("Tomorrow")
        case .later:
            return Text(fireDate, format: .dateTime.month(.abbreviated).day())
        }
    }

    // MARK: - 直近の履歴

    private var historyCard: some View {
        VStack(spacing: 0) {
            if historyModel.loading && historyModel.history.isEmpty {
                ProgressView()
                    .rowPadding()
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let historyError = historyModel.errorMessage {
                Text(historyError)
                    .font(.footnote)
                    .foregroundStyle(Color.destructive)
                    .rowPadding()
                    .accessibilityIdentifier("home_history_error")
            } else if session.uid == nil, let signInError = session.signInError {
                // サインインに失敗したまま、サインインの途中の表示を見せ続けない (前面復帰で再試行する)。App Store 版でも分かるようにここに出す
                Text(signInError)
                    .font(.footnote)
                    .foregroundStyle(Color.destructive)
                    .rowPadding()
                    .accessibilityIdentifier("home_sign_in_error")
            } else if session.uid == nil {
                // 履歴はサインイン後にしか取れない。サインイン中に「履歴なし」と見せない
                HStack(spacing: 12) {
                    ProgressView()
                    // ja: サインインしています…
                    Text("Signing in…")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                }
                .rowPadding()
            } else if historyModel.history.isEmpty {
                // ja: 履歴はまだありません
                Text("No alarms yet")
                    .font(.body)
                    .foregroundStyle(Color.paperTertiary)
                    .rowPadding()
                    .accessibilityIdentifier("home_history_empty")
            }
            ForEach(historyModel.history) { entry in
                AlarmHistoryRow(entry: entry, tokens: tokens)
                HairlineDivider()
            }
            if showsAllHistoryLink(isPro: ProEntitlement.isPro, nextCursor: historyModel.nextCursor) {
                NavigationLink {
                    AlarmHistoryListView(tokens: tokens)
                } label: {
                    HStack {
                        // ja: すべての履歴を見る
                        Text("See all alarms")
                            .font(.subheadline)
                            .foregroundStyle(Color.paper)
                        Spacer()
                        RowChevron()
                    }
                    .rowPadding()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home_history_all")
            }
            if showsHistoryUpgradeLink(isPro: ProEntitlement.isPro, historyCount: historyModel.history.count) {
                Button {
                    paywallTrigger = .alarmHistory
                } label: {
                    HStack {
                        // ja: それより前の履歴は Pro で見られます
                        Text("Older alarms are kept in Pro")
                            .font(.subheadline)
                            .foregroundStyle(Color.paperTertiary)
                        Spacer()
                        RowChevron()
                    }
                    .rowPadding()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home_history_upgrade")
            }
        }
        .card()
    }

    // MARK: - 連携

    private var connectCard: some View {
        VStack(spacing: 0) {
            NavigationLink {
                APITokenView()
                    // 発行・失効した結果を、件数と連携レシピに埋める平文の選択へ戻った時に反映する
                    .onDisappear { Task { await loadTokens() } }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "key.horizontal")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                        .frame(width: 24)
                    // ja: API トークン
                    Text("API tokens")
                        .font(.body)
                        .foregroundStyle(Color.paper)
                    Spacer()
                    Text(tokens.count, format: .number)
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                    RowChevron()
                }
                .rowPadding()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account_api_tokens")
            HairlineDivider()
            NavigationLink {
                // この端末で発行したトークンがあればその平文を埋める。無ければ (別の端末で発行した等) プレースホルダ入りで表示する。
                // 通信をスタブに差し替えている間は keychain の実物を出さない
                RecipesView(apiToken: APITokenSecretStore.selected(stubAPIClient: session.settings.stubAPIClient).firstSecret(tokens: tokens), backend: session.settings.backend)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "powerplug")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                        .frame(width: 24)
                    // ja: 連携レシピ
                    Text("Integration recipes")
                        .font(.body)
                        .foregroundStyle(Color.paper)
                    Spacer()
                    RowChevron()
                }
                .rowPadding()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open_recipes")
        }
        .card()
    }

    // MARK: - 読み込み

    /// バックエンドの履歴とトークン一覧を読み直す
    private func loadRemote() async {
        await historyModel.load()
        await loadTokens()
    }

    /// トークン一覧を読み直す。送信元の表示・件数・連携レシピに埋める平文の選択に使う。
    /// 失敗しても履歴の表示は妨げず、前回の内容を残さない (その間の連携レシピはプレースホルダ入りになる)
    private func loadTokens() async {
        #if DEBUG
        if isSnapshotUITest { return }
        #endif
        tokensLoadGeneration += 1
        let generation = tokensLoadGeneration
        do {
            let loaded = try await session.client.apiTokens()
            guard !Task.isCancelled, generation > tokensAppliedGeneration else { return }
            tokensAppliedGeneration = generation
            tokens = loaded
        } catch {
            guard !Task.isCancelled, generation > tokensAppliedGeneration else { return }
            tokensAppliedGeneration = generation
            tokens = []
        }
    }

    private func refresh() {
        alarms = AlarmKitScheduler.alarms
    }

    /// 登録済みアラームを取り消す。この端末の AlarmKit から消した後、サーバーの取り消しとして記録し、ほかの配送先の端末にも取り消しを届ける
    /// (履歴に取り消し済みと出し、ほかの iPhone でも鳴らないようにする)。
    /// 取り消し失敗のエラーは `ScheduledAlarmsList` と ホームの両方に出す
    private func cancel(alarm: Alarm) async {
        do {
            try AlarmKitScheduler.cancel(id: alarm.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            refresh()
            return
        }
        refresh()
        errorMessage = await recordAppCancel(alarmID: alarm.id, client: session.client)
        await historyModel.load()
    }

    /// 鳴らない理由を直す操作を実行し、権限の状態を読み直す
    private func handleAttentionAction(action: HomeAttentionAction) async {
        await performHomeAttentionAction(
            action: action,
            openURL: { openURL($0) },
            requestAlarmAuthorization: { try await AlarmKitScheduler.requestAuthorization() },
            requestNotificationAuthorization: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
            registerForRemoteNotifications: { UIApplication.shared.registerForRemoteNotifications() },
            retryDeviceRegistration: { await session.retryDeviceRegistration() },
            setPermissionError: { permissionError = $0 }
        )
        await refreshPermissions()
    }

    /// 権限の状態を取り直す
    private func refreshPermissions() async {
        alarmAuthorization = AlarmKitScheduler.authorizationState
        notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func scheduleTestAlarm() async {
        do {
            try await TestAlarm.schedule()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}

/// 履歴 1 件の行。タイトル・発火日時・送信元のトークンと、この iPhone から見た状態を出す (ホームと全件の履歴で共通)
struct AlarmHistoryRow: View {
    /// 表示する履歴
    let entry: AlarmHistoryEntry
    /// 発行済みのトークン。送信元の prefix を引くために使う
    let tokens: [APIToken]

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                AlarmTitleText(title: entry.title)
                    .font(.headline)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.fireAt, format: .dateTime.month().day().hour().minute())
                        .font(.footnote)
                        .foregroundStyle(Color.paperTertiary)
                    if let prefix = tokens.prefix(tokenID: entry.tokenID) {
                        Text(verbatim: prefix)
                            .font(.caption2.monospaced())
                            .foregroundStyle(Color.paperTertiary)
                    }
                }
            }
            Spacer(minLength: 8)
            // 発火時刻を迎えた瞬間に「登録済み」から「鳴りました」へ切り替えるため、次に鳴るアラームのカードと同じ 1 秒周期で判定し直す。
            // `.explicit([entry.fireAt])` は最初の描画から context.date が発火時刻になり、未来の登録が「鳴りました」と出る (simtunnel で確認) ため使わない
            TimelineView(.periodic(from: .now, by: 1)) { context in
                historyStatusText(now: context.date)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.paperTertiary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, DesignMetrics.rowHorizontalPadding)
        .padding(.vertical, 12)
        .accessibilityIdentifier("home_history_\(entry.id)")
    }

    /// この iPhone で取り消しに失敗した時の履歴の文言。アラームが残っていて鳴り得るため、取り消し済み・スキップと言い切らない
    private func cancelFailedText(error: String?) -> Text {
        // ja: この iPhone で取り消しに失敗: %@
        Text("Failed to cancel on this iPhone: \(error ?? "")")
    }

    /// 取り消しの push の配送に失敗した端末がある時の履歴の文言。配送結果は全端末の合計のため、この iPhone に届いたとは言えない
    private var cancelPushMayNotHaveReachedText: Text {
        // ja: 取り消しの通知がこの iPhone に届いていない可能性があります
        Text("Cancel push may not have reached this iPhone")
    }

    /// 履歴 1 件の状態。サーバーの状態と、この端末からの反映結果・配送結果を組み合わせて決める。
    /// 発火したかどうかはサーバーにも端末にも記録が無い (AlarmKit は発火を通知しない) ため、発火時刻の経過で表す。
    /// 失敗系も色は変えず文言で伝える (橙は鳴ることにだけ使う。design_handoff/tokens.md「状態と強調」)
    private func historyStatusText(now: Date) -> Text {
        switch entry.status {
        case .canceled:
            switch entry.cancellation(deviceID: DeviceIdentifier.current) {
            case .cancelFailed(let error):
                // この iPhone にはアラームが残っていて鳴り得るので、取り消し済みと言い切らない
                return cancelFailedText(error: error)
            case .cancelPushMayNotHaveReached:
                return cancelPushMayNotHaveReachedText
            case .waitingForCancel:
                // この iPhone に残り得るまま、取り消しの指示がまだ反映されていない
                // ja: 取り消し済み (この iPhone への反映を待っています)
                return Text("Canceled, waiting for this iPhone")
            case .notOnDevice, nil:
                // ja: 取り消し済み
                return Text("Canceled")
            }
        case .scheduled:
            switch entry.quietHoursSuppression(deviceID: DeviceIdentifier.current) {
            case .cancelFailed(let error):
                return cancelFailedText(error: error)
            case .cancelPushMayNotHaveReached:
                return cancelPushMayNotHaveReachedText
            case .waitingForCancel:
                // 届けていた登録の取り消しを、この iPhone がまだ反映していない
                // ja: この iPhone への反映を待っています
                return Text("Waiting for this iPhone")
            case .notOnDevice:
                // ja: 鳴らさない時間帯のためスキップ
                return Text("Skipped for quiet hours")
            case nil:
                break
            }
            if let report = entry.deviceReport(deviceID: DeviceIdentifier.current) {
                switch (report.action, report.result) {
                case (.schedule, .applied) where entry.fireAt <= now:
                    // ja: 鳴りました
                    return Text("Rang")
                case (.schedule, .applied):
                    // ja: この iPhone に登録済み
                    return Text("Scheduled on this iPhone")
                case (.schedule, .failed):
                    // ja: この iPhone で登録に失敗: %@
                    return Text("Failed on this iPhone: \(report.error ?? "")")
                case (.cancel, _):
                    // サーバーでは登録し直されているが、この端末はまだ取り消しまでしか反映していない
                    // ja: この iPhone への反映を待っています
                    return Text("Waiting for this iPhone")
                }
            }
            if let delivery = entry.delivery, delivery.failureCount > 0, delivery.successCount == 0 {
                // ja: 通知を届けられませんでした
                return Text("Push could not be delivered")
            }
            if entry.fireAt <= now {
                // ja: 設定時刻を過ぎました
                return Text("Alarm time has passed")
            }
            // ja: この iPhone への反映を待っています
            return Text("Waiting for this iPhone")
        }
    }
}

/// Pro の利用者が、ホームの直近の履歴より前も含めて、すべての履歴を新しい順に読む画面。下端まで読むと続きのページを取得する
struct AlarmHistoryListView: View {
    /// 発行済みのトークン。送信元の prefix を引くために使う
    let tokens: [APIToken]
    /// 履歴の取得に使う API クライアントとプランの持ち主
    @State private var session = AccountSession.shared
    /// 読み込んだページの状態
    @State private var pages = AlarmHistoryPagesModel()

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(pages.entries) { entry in
                    AlarmHistoryRow(entry: entry, tokens: tokens)
                    HairlineDivider()
                }
                if pages.loadedFirstPage, pages.entries.isEmpty {
                    // ja: 履歴はまだありません
                    Text("No alarms yet")
                        .font(.body)
                        .foregroundStyle(Color.paperTertiary)
                        .rowPadding()
                }
                if let errorMessage = pages.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .rowPadding()
                        .accessibilityIdentifier("history_all_error")
                } else if pages.hasMore {
                    // 下端が見えたら続きを読む
                    ProgressView()
                        .rowPadding()
                        .frame(maxWidth: .infinity)
                        .onAppear { Task { await pages.loadNextPage(client: session.client) } }
                }
            }
            .card()
            .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
            .padding(.vertical, 8)
        }
        .screenBackground()
        // ja: すべての履歴
        .navigationTitle(Text("All alarms"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await pages.reload(client: session.client) }
        .accessibilityIdentifier("history_all")
    }
}

/// すべての履歴の画面が読んだページの状態。1 ページ目から順に読み、読んだ分を新しい順に並べて持つ。
/// 読み直し (引っ張って更新) の前に送った取得の応答は、読み直した後の一覧に足さずに捨てる
@MainActor
@Observable
final class AlarmHistoryPagesModel {
    /// 読み込んだ履歴 (新しい順)
    private(set) var entries: [AlarmHistoryEntry] = []
    /// 次に読むページ。nil で最後のページまで読み終えた
    private(set) var nextCursor: String?
    /// 1 ページ目を読み終えたか。読み終える前に「履歴なし」を出さない
    private(set) var loadedFirstPage = false
    /// ページを読み込み中か。同じページを二重に取得しない
    private(set) var loading = false
    /// 直前の取得に失敗したエラーの説明。成功したら nil
    private(set) var errorMessage: String?
    /// 読み直した回数。取得の応答が届いた時にこの値が送った時と違えば、読み直す前の取得なので捨てる
    private var generation = 0

    /// 1 ページで取得する件数。サーバーの既定の件数 (firebase/functions/src/schema/request.ts の `alarmHistoryLimitSchema` の default) に合わせる
    static let pageSize = 50

    /// まだ読んでいないページがあるか
    var hasMore: Bool {
        !loadedFirstPage || nextCursor != nil
    }

    /// 読んだページを捨てて、1 ページ目から読み直す。読み込み中の取得の応答は捨てる
    func reload(client: AlarmifyAPIClient) async {
        generation += 1
        entries = []
        nextCursor = nil
        loadedFirstPage = false
        loading = false
        errorMessage = nil
        await loadNextPage(client: client)
    }

    /// 続きのページを読み、`entries` の後ろに足す。読み終えている・読み込み中なら何もしない
    func loadNextPage(client: AlarmifyAPIClient) async {
        guard !loading, hasMore else { return }
        let requestGeneration = generation
        loading = true
        do {
            let page = try await client.alarmHistory(limit: Self.pageSize, cursor: loadedFirstPage ? nextCursor : nil)
            guard requestGeneration == generation else { return }
            entries += page.alarms
            nextCursor = page.nextCursor
            loadedFirstPage = true
            errorMessage = nil
        } catch {
            guard requestGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}

/// アプリで取り消したアラームを、サーバーの取り消しとして記録する (サーバーはこの端末以外の登録済みの全端末へ取り消しを届ける)。
/// 記録できたら、遅れて届いた古い登録をこの端末が捨てられるよう、取り消しの世代を覚える。
/// - Parameter dependencies: 既定は AlarmKit と App Group の実体。差し替えるのはテストだけ
/// - Returns: 画面に出すエラーの文。記録できた時と、サーバーが知らないアラーム (テストアラームなど、サーバーを通さずに登録したアラーム) では nil
func recordAppCancel(alarmID: UUID, client: AlarmifyAPIClient, dependencies: AlarmSchedulerDependencies = .live) async -> String? {
    do {
        if let generation = try await client.cancelAlarm(id: alarmID) {
            await AlarmKitScheduler.confirmAppCancel(id: alarmID, generation: generation, dependencies: dependencies)
        }
        return nil
    } catch let error as AlarmifyAPIError where error.isAlarmNotFound {
        return nil
    } catch {
        // ja: この iPhone からは取り消しましたが、サーバーに記録できませんでした: %@
        return String(localized: "Canceled on this iPhone, but couldn't record it on the server: \(error.localizedDescription)")
    }
}

/// 登録済みアラームの確認と取り消しの画面。行ごとの発火日時・タイトルと「取り消す」ボタン (取り消し失敗のエラーは一覧の下に出す)。
/// AlarmKit の `Alarm` は外部から生成できないため、一覧の要素は `RegisteredAlarm` で受け取る
struct ScheduledAlarmsList<ListedAlarm: RegisteredAlarm>: View {
    /// 一覧に出すアラーム。渡した順に並べる
    let alarms: [ListedAlarm]
    /// 行に出すタイトルの読み取り元
    let titles: AlarmTitleStore
    /// 直前の取り消しの失敗。無ければ nil
    let errorMessage: String?
    /// 行の「取り消す」ボタンで呼ぶ、アラーム 1 件の取り消し
    let cancel: @MainActor (ListedAlarm) async -> Void
    /// 利用者が設定した文字の大きさ。取り消しのボタンを日時とタイトルの右に置くか、下の段に置くかの判断に使う
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    if alarms.isEmpty {
                        // ja: 登録済みのアラームはありません
                        Text("No alarms scheduled")
                            .font(.body)
                            .foregroundStyle(Color.paperTertiary)
                            .rowPadding()
                            .accessibilityIdentifier("scheduled_alarms_empty")
                    }
                    ForEach(Array(alarms.enumerated()), id: \.element.id) { index, alarm in
                        if index > 0 {
                            HairlineDivider()
                        }
                        (dynamicTypeSize.movesRowButtonBelow
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))) {
                            VStack(alignment: .leading, spacing: 3) {
                                if let fireDate = alarm.fixedFireDate {
                                    Text(fireDate, format: .dateTime.month(.abbreviated).day().hour().minute())
                                        .font(.headline)
                                        .foregroundStyle(Color.paper)
                                }
                                AlarmTitleText(title: titles.title(id: alarm.id))
                                    .font(.footnote)
                                    .lineLimit(2)
                            }
                            .accessibilityIdentifier("scheduled_alarm_\(alarm.id.uuidString)")
                            Spacer(minLength: 8)
                            Button {
                                Task { await cancel(alarm) }
                            } label: {
                                // ja: アラームを取り消す
                                Text("Cancel alarm")
                                    .destructiveCapsule()
                            }
                            .buttonStyle(.plain)
                            // 幅の狭い端末で、横に空きがあるのにラベルが縮むのを防ぐ
                            .layoutPriority(1)
                            .accessibilityIdentifier("scheduled_alarm_cancel_\(alarm.id.uuidString)")
                        }
                        .rowPadding()
                    }
                }
                .card()
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 8)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 16)
                        .accessibilityIdentifier("scheduled_alarms_error")
                }
            }
            .padding(.bottom, 24)
        }
        .screenBackground()
        // ja: 登録済みのアラーム
        .navigationTitle(Text("Scheduled alarms"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// アラームのタイトルの表示。外部サービスが送ったタイトルはそのまま出し、無ければ「タイトルなし」を出す。
/// 次に鳴るアラーム・登録済みの一覧・履歴で同じ表示にするため、3 つの画面はこの View だけでタイトルを出す
struct AlarmTitleText: View {
    /// 外部サービスが送ったタイトル。端末は `AlarmTitleStore`、履歴はサーバーの `title` から渡す
    let title: String?

    var body: some View {
        if let title {
            // 外部サービスから送られたタイトルはユーザー入力値として扱い、翻訳しない
            Text(verbatim: title)
                .foregroundStyle(Color.paper)
        } else {
            // ja: タイトルなし
            Text("Untitled alarm")
                .foregroundStyle(Color.paperTertiary)
        }
    }
}

/// ホームの先頭に出す、アラームが鳴らない理由
enum HomeAttention: Hashable {
    /// アラームの権限が無い (未確認か拒否)
    case alarmPermissionMissing
    /// 通知の権限が無い (未確認か拒否)
    case notificationPermissionMissing
    /// この iPhone を配送先に登録できなかった。失敗したエラーの説明を持つ
    case deviceRegistrationFailed(String)

    /// accessibilityIdentifier に使う、理由ごとの名前
    var identifier: String {
        switch self {
        case .alarmPermissionMissing: "alarm_permission"
        case .notificationPermissionMissing: "notification_permission"
        case .deviceRegistrationFailed: "device_registration"
        }
    }
}

/// 鳴らない理由を直す操作
enum HomeAttentionAction: Equatable {
    /// まだ聞いていないアラームの権限をその場で求める
    case requestAlarmPermission
    /// まだ聞いていない通知の権限をその場で求める
    case requestNotificationPermission
    /// 拒否済みの権限を変えるため、OS の設定アプリを開く
    case openSettings
    /// 配送先の登録をやり直す
    case retryDeviceRegistration

    /// 権限をその場で求める操作か
    var requestsPermission: Bool {
        switch self {
        case .requestAlarmPermission, .requestNotificationPermission: true
        case .openSettings, .retryDeviceRegistration: false
        }
    }

    /// 直すボタンの文言
    var title: LocalizedStringResource {
        switch self {
        case .requestAlarmPermission:
            // ja: アラームを許可する
            "Allow alarms on Home"
        case .requestNotificationPermission:
            // ja: 通知を許可する
            "Allow notifications on Home"
        case .openSettings:
            // ja: 設定を開く
            "Open Settings"
        case .retryDeviceRegistration:
            // ja: もう一度試す
            "Try again"
        }
    }
}

/// 鳴らない理由 1 件のカード。警告のアイコンと理由、直す操作 (許可を求める・設定を開く・登録し直す) を出す
struct HomeAttentionCard: View {
    /// カードに出す、鳴らない理由
    let attention: HomeAttention
    /// ボタンで行う、理由を直す操作
    let action: HomeAttentionAction
    /// ボタンを押せなくするか
    let isDisabled: Bool
    /// ボタンで呼ぶ、`action` の実行
    let perform: @MainActor (HomeAttentionAction) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.signalText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    switch attention {
                    case .alarmPermissionMissing:
                        // ja: アラームが許可されていないため、サービスからのアラームが鳴りません
                        Text("Alarms aren't allowed, so alarms from your services won't ring")
                    case .notificationPermissionMissing:
                        // ja: 通知が許可されていないため、サービスからのアラームが鳴りません
                        Text("Notifications aren't allowed, so alarms from your services won't ring")
                        // ja: サービスからのアラームの依頼は、通知としてこの iPhone に届きます
                        Text("Alarm requests from your services reach this iPhone as notifications")
                            .font(.footnote)
                            .foregroundStyle(Color.paperSecondary)
                    case .deviceRegistrationFailed(let error):
                        // ja: この iPhone をアラームの受信先として登録できませんでした: %@
                        Text("This iPhone couldn't be registered to receive alarms: \(error)")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.paper)
                .fixedSize(horizontal: false, vertical: true)
            }
            actionButton
                .disabled(isDisabled)
                .accessibilityIdentifier("home_attention_action_\(attention.identifier)")
        }
        .padding(DesignMetrics.homeCardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(border: .signalLine)
        .accessibilityIdentifier("home_attention_\(attention.identifier)")
    }

    /// 鳴らない理由を直すボタン。権限をその場で求める時だけ塗りの主ボタンにし、ほかは枠線の副ボタンにする
    @ViewBuilder
    private var actionButton: some View {
        let button = Button {
            Task { await perform(action) }
        } label: {
            Text(action.title)
        }
        if action.requestsPermission {
            button.buttonStyle(PrimaryButtonStyle(height: DesignMetrics.homeCardButtonHeight))
        } else {
            button.buttonStyle(SecondaryButtonStyle(height: DesignMetrics.homeCardButtonHeight))
        }
    }
}

/// ホームの先頭に出す理由を、表示する順に返す。どれにも当たらなければ空。
/// 通知の権限は取得前 (nil) なら出さない (取得前に「許可が無い」と見せないため)。
/// 純粋関数で、同じ入力に同じ結果を返す (冪等)
func homeAttentions(
    alarmAuthorization: AlarmManager.AuthorizationState,
    notificationAuthorization: UNAuthorizationStatus?,
    deviceRegistration: DeviceRegistrationState
) -> [HomeAttention] {
    var attentions: [HomeAttention] = []
    if alarmAuthorization != .authorized {
        attentions.append(.alarmPermissionMissing)
    }
    if notificationAuthorization == .notDetermined || notificationAuthorization == .denied {
        attentions.append(.notificationPermissionMissing)
    }
    if case .failed(let error) = deviceRegistration {
        attentions.append(.deviceRegistrationFailed(error))
    }
    return attentions
}

/// 鳴らない理由を直す操作を返す。まだ聞いていない権限はその場で求め、拒否済みの権限は OS の設定アプリでしか変えられないため設定を開く。
/// 純粋関数で、同じ入力に同じ結果を返す (冪等)
func homeAttentionAction(
    attention: HomeAttention,
    alarmAuthorization: AlarmManager.AuthorizationState,
    notificationAuthorization: UNAuthorizationStatus?
) -> HomeAttentionAction {
    switch attention {
    case .alarmPermissionMissing:
        return alarmAuthorization == .notDetermined ? .requestAlarmPermission : .openSettings
    case .notificationPermissionMissing:
        return notificationAuthorization == .notDetermined ? .requestNotificationPermission : .openSettings
    case .deviceRegistrationFailed:
        return .retryDeviceRegistration
    }
}

/// 鳴らない理由を直す操作 1 つを実行し、終わるまで待つ。
/// 権限の要求の結果は `setPermissionError` に渡す (失敗ならその理由、成功なら nil)。通知の権限は、結果にかかわらず APNs へ登録する。
/// OS の処理は型がすべて違う引数で受け取り、渡し間違いをコンパイルで止める
@MainActor
func performHomeAttentionAction(
    action: HomeAttentionAction,
    openURL: @MainActor (URL) -> Void,
    requestAlarmAuthorization: @MainActor () async throws -> AlarmManager.AuthorizationState,
    requestNotificationAuthorization: @MainActor () async throws -> Bool,
    registerForRemoteNotifications: @MainActor () -> Void,
    retryDeviceRegistration: @MainActor () async -> Void,
    setPermissionError: @MainActor (String?) -> Void
) async {
    switch action {
    case .openSettings:
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    case .requestAlarmPermission:
        do {
            _ = try await requestAlarmAuthorization()
            setPermissionError(nil)
        } catch {
            setPermissionError(error.localizedDescription)
        }
    case .requestNotificationPermission:
        do {
            _ = try await requestNotificationAuthorization()
            setPermissionError(nil)
        } catch {
            setPermissionError(error.localizedDescription)
        }
        registerForRemoteNotifications()
    case .retryDeviceRegistration:
        await retryDeviceRegistration()
    }
}

/// ホームの履歴に「すべての履歴を見る」の導線を出すか。続きを読めるのは Pro だけで、続きがある (next cursor がある) 時だけ出す。
/// 失効の直後のように Pro でないのに古い cursor が残っている時は出さない。純粋関数で、同じ入力に同じ結果を返す (冪等)
func showsAllHistoryLink(isPro: Bool, nextCursor: String?) -> Bool {
    isPro && nextCursor != nil
}

/// ホームの履歴の末尾に、Pro の案内の行 (それより前の履歴は Pro で見られます) を出すか。「それ」が上に並ぶ履歴の行を指すため、
/// Pro でなく、履歴の行が 1 件以上ある時だけ出す。純粋関数で、同じ入力に同じ結果を返す (冪等)
func showsHistoryUpgradeLink(isPro: Bool, historyCount: Int) -> Bool {
    !isPro && historyCount > 0
}

/// 次に鳴るアラームの発火日を今日 / 明日 / それ以外に分ける
enum NextAlarmDay: Equatable {
    case today
    case tomorrow
    case later
}

/// `fireDate` が `now` の暦日で見て今日か明日か、それより後か。純粋関数で、同じ入力に同じ結果を返す (冪等)
func nextAlarmDay(fireDate: Date, now: Date, calendar: Calendar = .current) -> NextAlarmDay {
    if calendar.isDate(fireDate, inSameDayAs: now) {
        return .today
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(fireDate, inSameDayAs: tomorrow) {
        return .tomorrow
    }
    return .later
}

/// ホームの直近の履歴。バックエンドの履歴の取得と、その結果 (履歴・続きのページの cursor・エラー・読み込み中) を持つ
@MainActor
@Observable
final class HomeHistoryModel {
    /// 履歴の取得件数。無料プランはサーバー側で直近数件に切り詰められ、Pro はこの件数まで返る (ホームに収まる量)
    private static let historyLimit = 20

    /// サインイン中のアカウントの状態。履歴の取得に使う呼び出し口 (`client`) を持つ
    private let session: AccountSession
    /// 履歴の取得に使う呼び出し口の差し替え。nil の間は `session.client` を使う
    /// (開発者メニューで差し替わるため、保持せず毎回読む)。テストは応答の順序を制御できる実装を渡す
    private let clientOverride: AlarmifyAPIClient?

    /// バックエンドの履歴 (新しい順)。件数の上限はサーバーがプランで決める
    private(set) var history: [AlarmHistoryEntry] = []
    /// ホームに出した履歴の続きのページ。Pro で続きがある時だけ値があり、すべての履歴の画面への導線を出す
    private(set) var nextCursor: String?
    /// 履歴の取得に失敗したエラーの説明。成功したら nil
    private(set) var errorMessage: String?
    /// 実行中の履歴の取得の数。
    /// 取得ごとに数え、先に終わった取得が、まだ実行中の別の取得を終わったことにしないようにする
    private var runningLoadCount = 0
    /// 始めた履歴の取得の数。取得ごとの番号に使う
    private var startedLoadCount = 0
    /// 反映した取得のうち最も後に始めた取得の番号。これより前に始めた取得の応答は反映せず、
    /// 先に始めた取得の古い応答 (取り消しの前に読んだ履歴等) が、後から始めた取得の結果を上書きしないようにする。
    /// 後から始めた取得が取り消されて反映されなかった時は、先に始めた取得の応答を反映する
    private var appliedLoadNumber = 0

    /// 既定は共有のアカウント状態。テストは専用のインスタンスを渡す
    /// (既定値に `.shared` を直接書くと、既定値が nonisolated な文脈で評価されて main actor 隔離の警告になる)。
    /// `clientOverride` の既定の nil は、画面が使う本来の呼び出し口 (`session.client`) を選ぶ値
    init(session: AccountSession? = nil, clientOverride: AlarmifyAPIClient? = nil) {
        self.session = session ?? .shared
        self.clientOverride = clientOverride
    }

    /// 履歴を読み込み中かどうか。初回の空表示と「履歴なし」を区別する
    var loading: Bool {
        runningLoadCount > 0
    }

    /// API の呼び出し口。`clientOverride` が無ければ今の `session.client`
    private var client: AlarmifyAPIClient {
        clientOverride ?? session.client
    }

    /// バックエンドの履歴を読み直す。失敗はエラーとして表示し、前回の内容は残さない (古い履歴を最新として見せない)。
    /// 未サインインは起動直後に通る正常な経路のためエラーにせず、サインイン後の読み直しに任せる
    func load() async {
        #if DEBUG
        // 多言語スクリーンショット撮影はサインインしないが、keychain に残った匿名アカウントで本番の履歴を読んでしまうと
        // 撮影結果がネットワークと keychain の状態に依存する (AlarmifyApp の方針) ため、履歴は読まず空のまま撮る
        if isSnapshotUITest { return }
        #endif
        runningLoadCount += 1
        defer { runningLoadCount -= 1 }
        startedLoadCount += 1
        let loadNumber = startedLoadCount
        do {
            let page = try await client.alarmHistory(limit: Self.historyLimit, cursor: nil)
            guard !Task.isCancelled, loadNumber > appliedLoadNumber else { return }
            appliedLoadNumber = loadNumber
            history = page.alarms
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch AlarmifyAPIError.notSignedIn {
            guard loadNumber > appliedLoadNumber else { return }
            appliedLoadNumber = loadNumber
            history = []
            nextCursor = nil
            errorMessage = nil
        } catch {
            // サインインの完了で `.task(id:)` が読み直す時、進行中の取得は取り消される。取り消しはエラーではなく、後続の取得結果に任せる
            guard !Task.isCancelled, loadNumber > appliedLoadNumber else { return }
            appliedLoadNumber = loadNumber
            history = []
            nextCursor = nil
            errorMessage = error.localizedDescription
        }
    }
}

extension [APIToken] {
    /// 履歴の `tokenID` に対応するトークンの prefix。失効済み等で一覧に無ければ nil
    func prefix(tokenID: String) -> String? {
        first { $0.id == tokenID }?.prefix
    }
}

/// ContentView の Preview。多言語スクリーンショット撮影 (AlarmifySnapshotUITests) が
/// SnapshotUITestPage 経由で参照するため、#Preview マクロではなく型名を持つ PreviewProvider で定義する
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
