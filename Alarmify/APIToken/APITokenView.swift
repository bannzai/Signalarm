import SwiftUI

/// API トークンの一覧・発行・失効を行う画面。構成と文言は design_handoff/screens/api-tokens.md。
/// トークンごとの今月の件数はバックエンドの集計が無いため出さず、発行日だけを出す
struct APITokenView: View {
    @State private var session = AccountSession.shared
    @State private var model = APITokenModel()
    /// 失効の確認を出しているトークンと、そのトークンで登録してまだ鳴っていないアラームの数。nil の間は確認を出さない
    @State private var revoking: (token: APIToken, pendingAlarmCount: Int)?
    /// 発行するトークンに付ける名前の入力。空なら名前を送らない
    @State private var newTokenName = ""
    /// 文字サイズの設定。失効のボタンを名前と日付の右に置くか、下の段に置くかの判断に使う
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// トークンカードのチップから開く連携レシピ (design_handoff/screens/api-tokens.md「Recipes」)
    private static let featuredRecipes: [IntegrationRecipe] = [.githubActions, .homeAssistant, .shortcuts]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let issued = model.issued {
                    issuedCard(issued)
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                        .padding(.top, 8)
                }

                if model.showsFirstTokenPrompt {
                    firstTokenPrompt
                } else if !model.tokens.isEmpty {
                    // ja: トークン
                    SectionHeader(Text("Tokens"))
                    VStack(spacing: 12) {
                        ForEach(model.tokens) { token in
                            tokenCard(token)
                        }
                    }
                    .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                } else if model.showsListProgress {
                    ProgressView()
                        .rowPadding()
                        .frame(maxWidth: .infinity)
                }

                // ja: 名前 (任意。例: GitHub Actions)
                TextField(text: $newTokenName) { Text("Name (optional, e.g. GitHub Actions)") }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .rowPadding()
                    .card()
                    .onChange(of: newTokenName) { _, name in
                        if limitedAPITokenName(name: name) != name {
                            newTokenName = limitedAPITokenName(name: name)
                        }
                    }
                    .accessibilityIdentifier("api_token_name")
                    .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                    .padding(.top, 20)
                issueButton
                    .disabled(model.loading)
                    .accessibilityIdentifier("api_token_issue")
                    .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                    .padding(.top, 12)
                if !ProEntitlement.isPro {
                    // ja: 無料プランはトークン 1 つと月 50 件のアラームまで
                    Text("The free plan includes one token and 50 alarms a month")
                        .font(.footnote)
                        .foregroundStyle(Color.paperTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 12)
                }

                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 16)
                        .accessibilityIdentifier("api_token_error")
                }

                if !model.unfinishedAlarmCancelTokenIDs.isEmpty {
                    Button {
                        Task { await model.retryCancellingAlarms() }
                    } label: {
                        // ja: 残ったアラームの取り消しをやり直す
                        Text("Try cancelling the remaining alarms again")
                    }
                    // 失効の応答を待つ間 (アラームを残す失効を含む) にやり直しを重ねない
                    .disabled(model.loading)
                    .padding(.top, 8)
                    .accessibilityIdentifier("api_token_retry_cancel_alarms")
                }
            }
            .padding(.bottom, 24)
        }
        .screenBackground()
        // ja: API トークン
        .navigationTitle(Text("API tokens"))
        .navigationBarTitleDisplayMode(.inline)
        // サインイン完了前に開いた場合や前面復帰でサインインし直した場合に、一覧を読み直す
        .task(id: session.uid) {
            model.forgetPreviousAccountState(accountUID: session.uid)
            await model.load()
        }
        .refreshable { await model.load() }
        // 設定のアラーム音の画面で登録・削除して戻った時にも反映する
        .onAppear { model.reloadSounds() }
        .onChange(of: model.tokens) { model.reloadSounds() }
        // 無料プランの上限で発行を拒否された時のペイウォール。購入後のプランの反映は RevenueCat の webhook がサーバー側で行う
        .sheet(item: $model.paywallTrigger) { trigger in
            PaywallPage(trigger: trigger)
        }
        // 鳴る前のアラームが無いトークンの確認。今までと同じ 2 択
        .confirmationDialog(
            // ja: このトークンを失効させますか？
            Text("Revoke this token?"),
            isPresented: Binding(
                get: { revoking?.pendingAlarmCount == 0 },
                set: { if !$0 { revoking = nil } }
            ),
            titleVisibility: .visible,
            presenting: revoking?.token
        ) { token in
            Button(role: .destructive) {
                Task { await model.revoke(id: token.id, cancelsAlarms: false) }
            } label: {
                // ja: 失効させる
                Text("Revoke")
            }
            .accessibilityIdentifier("api_token_revoke_confirm")
            Button(role: .cancel) {
            } label: {
                // ja: キャンセル
                Text("Cancel")
            }
        } message: { _ in
            // ja: このトークンを使っているサービスからのリクエストは受け付けられなくなります。この操作は元に戻せません。
            Text("Requests from services using this token will stop arriving. This cannot be undone.")
        }
        // 鳴る前のアラームがあるトークンの確認。アラームを削除して失効・残して失効・失効しない、の 3 択。
        // 「失効しない」を、ほかの 2 つと並ぶボタンとして見せたいため alert にする
        .alert(
            // ja: このトークンを失効させますか？
            Text("Revoke this token?"),
            isPresented: Binding(
                get: { (revoking?.pendingAlarmCount ?? 0) > 0 },
                set: { if !$0 { revoking = nil } }
            ),
            presenting: revoking
        ) { revoking in
            Button(role: .destructive) {
                Task { await model.revoke(id: revoking.token.id, cancelsAlarms: true) }
            } label: {
                // ja: 削除
                Text("Delete")
            }
            .accessibilityIdentifier("api_token_revoke_delete_alarms")
            Button {
                Task { await model.revoke(id: revoking.token.id, cancelsAlarms: false) }
            } label: {
                // ja: 残す
                Text("Keep")
            }
            .accessibilityIdentifier("api_token_revoke_keep_alarms")
            Button(role: .cancel) {
            } label: {
                // ja: キャンセル
                Text("Cancel")
            }
        } message: { revoking in
            // ja: このトークンで登録した、まだ鳴っていないアラームが %lld 件あります。削除しますか？このトークンを使っているサービスからのリクエストは受け付けられなくなり、失効は元に戻せません。
            Text("There are \(revoking.pendingAlarmCount) alarms registered with this token that haven't rung yet. Delete them? Requests from services using this token will stop arriving, and revoking cannot be undone.")
        }
    }

    /// トークンが 1 つも無い時の、最初のトークンを作るよう促す見出しと補足。すぐ下に名前の入力欄と発行のボタンが続く
    private var firstTokenPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            // ja: 最初のトークンを作りましょう
            Text("Create your first token")
                .font(.title2.bold())
                .foregroundStyle(Color.paper)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("api_token_empty")
            // ja: 名前は付けなくても発行できます
            Text("You can issue it without a name")
                .font(.subheadline)
                .foregroundStyle(Color.paperSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
        .padding(.top, 20)
    }

    /// 入力中の名前でトークンを発行するボタン。最初のトークンを促している間だけ、次に押す所だと分かる主ボタンにする
    @ViewBuilder
    private var issueButton: some View {
        let button = Button {
            Task {
                let submittedName = newTokenName
                await model.issue(name: submittedName)
                // 発行を待つ間に打ち直した名前は消さない
                if model.errorMessage == nil && newTokenName == submittedName {
                    newTokenName = ""
                }
            }
        } label: {
            // ja: トークンを発行
            Text("Issue a token")
        }
        if model.showsFirstTokenPrompt {
            button.buttonStyle(PrimaryButtonStyle())
        } else {
            button.buttonStyle(SecondaryButtonStyle())
        }
    }

    /// 発行直後だけ出す平文のカード
    private func issuedCard(_ issued: IssuedAPIToken) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                // ja: 新しいトークン
                Text("New token").eyebrowStyle()
                Spacer()
                IssuedSecretSavedNote(saved: model.issuedSecretSaved)
            }
            Text(verbatim: issued.secret)
                .font(.subheadline.monospaced())
                .foregroundStyle(Color.paper)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("api_token_secret")
            HStack(spacing: 10) {
                // ja: トークンをコピー
                CopyButton(title: Text("Copy token"), style: PrimaryButtonStyle(height: DesignMetrics.smallButtonHeight)) {
                    issued.secret
                }
                .accessibilityIdentifier("api_token_copy")
                Button {
                    model.dismissIssued()
                } label: {
                    // ja: 完了
                    Text("Done")
                }
                .buttonStyle(SecondaryButtonStyle(height: DesignMetrics.smallButtonHeight, expands: false))
                .accessibilityIdentifier("api_token_dismiss_issued")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(border: .signalLine)
    }

    /// トークン 1 件のカード。平文はこの端末で発行したトークンにしか無いため、それ以外の curl とレシピはプレースホルダで埋める
    private func tokenCard(_ token: APIToken) -> some View {
        let secret = model.secret(token: token)
        return VStack(alignment: .leading, spacing: 12) {
            (dynamicTypeSize.movesRowButtonBelow
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .top))) {
                VStack(alignment: .leading, spacing: 4) {
                    // 名前は利用者が付けた値のため翻訳しない
                    Text(verbatim: token.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.paper)
                        .accessibilityIdentifier("api_token_name_\(token.id)")
                    Text(verbatim: token.prefix)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(Color.paperSecondary)
                        // 識別子はカードではなく prefix に付ける (コンテナに付けると中のボタンの識別子を上書きしてしまう)
                        .accessibilityIdentifier("api_token_\(token.id)")
                    // ja: %@に発行
                    Text("Created \(token.createdAt, format: .dateTime.month(.abbreviated).day())")
                        .font(.footnote)
                        .foregroundStyle(Color.paperTertiary)
                    Group {
                        if let lastUsedAt = token.lastUsedAt {
                            // ja: 最終利用: %@
                            Text("Last used \(lastUsedAt, format: .dateTime.month(.abbreviated).day().hour().minute())")
                        } else {
                            // ja: まだ使われていません
                            Text("Not used yet")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(Color.paperTertiary)
                    .accessibilityIdentifier("api_token_last_used_\(token.id)")
                }
                Spacer()
                Button {
                    Task {
                        // 数を取れなかった時は確認を出さない (エラーは画面に出る)。0 件と区別できないまま 2 択の確認を出さないため
                        if let pendingAlarmCount = await model.pendingAlarmCount(tokenID: token.id) {
                            revoking = (token, pendingAlarmCount)
                        }
                    }
                } label: {
                    // ja: 失効させる
                    Text("Revoke")
                        .destructiveCapsule()
                }
                .buttonStyle(.plain)
                .disabled(model.loading)
                // 名前が長い時に、ボタンのラベルが縮むのを防ぐ
                .layoutPriority(1)
                .accessibilityIdentifier("api_token_revoke_\(token.id)")
            }
            NavigationLink {
                QuietHoursView(model: model, token: token)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz")
                        .foregroundStyle(Color.paperTertiary)
                    QuietHoursSummary(quietHours: token.quietHours)
                        .font(.subheadline)
                        .foregroundStyle(Color.paper)
                    Spacer(minLength: 8)
                    RowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("api_token_quiet_hours_\(token.id)")
            APITokenSoundRow(soundNames: model.soundNames, tokenID: token.id, selectedName: Binding(
                get: { model.tokenSoundNames[token.id] },
                set: { model.setSoundName(name: $0, tokenID: token.id) }
            ))
            if let copySecret = model.tokenCardCopySecret(token: token) {
                // ja: トークンをコピー
                CopyButton(title: Text("Copy token"), style: SecondaryButtonStyle(height: DesignMetrics.smallButtonHeight)) {
                    copySecret
                }
                .accessibilityIdentifier("api_token_copy_\(token.id)")
            }
            CurlExampleWithFireTime(
                curl: APITokenUsageExample.curl(secret: secret ?? IntegrationRecipe.apiTokenPlaceholder, backend: session.settings.backend),
                hasSecret: secret != nil,
                quietHours: token.quietHours,
                copyIdentifier: "api_token_curl_copy_\(token.id)"
            )
            // チップは幅に収まらない分を次の行へ送る (名前を省略しない)
            FlowLayout(spacing: 8) {
                // ja: レシピ
                Text("Recipes")
                    .font(.subheadline)
                    .foregroundStyle(Color.paperTertiary)
                ForEach(Self.featuredRecipes) { recipe in
                    NavigationLink {
                        RecipeDetailView(recipe: recipe, apiToken: secret, backend: session.settings.backend)
                    } label: {
                        Chip(text: recipe.displayName, filled: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("api_token_recipe_\(recipe.rawValue)")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// トークンのカードに出す、そのトークンのアラーム音を選ぶ行。選べる音が無い時は何も出さない
struct APITokenSoundRow: View {
    /// この iPhone に登録したアラーム音の名前
    let soundNames: [String]
    /// 音を選ぶトークンの id
    let tokenID: String
    /// トークンに割り当てた音の名前。nil はアプリの既定
    @Binding var selectedName: String?

    var body: some View {
        if !soundNames.isEmpty {
            // 大きい文字や長い名前で横に並ばない時は、選んだ音の名前を見出しの下に出す
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    label
                    Spacer(minLength: 8)
                    picker
                }
                VStack(alignment: .leading, spacing: 4) {
                    label
                    picker
                }
            }
        }
    }

    /// 行の見出し
    private var label: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2")
                .foregroundStyle(Color.paperTertiary)
            // ja: アラーム音
            Text("Alarm sound")
                .font(.subheadline)
                .foregroundStyle(Color.paper)
        }
    }

    /// 割り当てる音の選択
    private var picker: some View {
        Picker(selection: $selectedName) {
            // ja: アプリの既定
            Text("App default").tag(String?.none)
            ForEach(soundNames, id: \.self) { name in
                // 名前は利用者が付けた値のため翻訳しない
                Text(verbatim: name).tag(String?.some(name))
            }
        } label: {
            // ja: アラーム音
            Text("Alarm sound")
        }
        .labelsHidden()
        // 値が 2 行に折れて下の枠に重なるのを防ぐ。画面の幅より長い名前は末尾を省く
        .lineLimit(1)
        .accessibilityIdentifier("api_token_sound_\(tokenID)")
    }
}

/// 発行直後のトークンの横に出す、平文がこの端末に保存されたかの注記
struct IssuedSecretSavedNote: View {
    /// 平文がこの端末に保存されているか (`APITokenModel.issuedSecretSaved`)
    let saved: Bool

    var body: some View {
        Group {
            if saved {
                // ja: この iPhone に保存済み
                Text("Saved on this iPhone")
            } else {
                // ja: 今のうちに控えてください
                Text("Copy it now")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.paperTertiary)
    }
}

/// curl の例と、今送るとこの端末の時刻でいつ鳴るかの注記を並べたブロック
struct CurlExampleWithFireTime: View {
    /// 表示とコピーに使う curl の例 (`APITokenUsageExample.curl`)
    let curl: String
    /// 例に平文のトークンが入っているか。false の時はプレースホルダが入っていて、そのままでは実行できないことを注記する
    let hasSecret: Bool
    /// 例を送るトークンの鳴らさない時間帯。nil は未設定 (いつでも鳴らす)
    let quietHours: QuietHours?
    /// コピーボタンの accessibilityIdentifier
    let copyIdentifier: String

    var body: some View {
        VStack(spacing: 8) {
            CodeBlock(code: curl, copyIdentifier: copyIdentifier)
            if !hasSecret {
                // ja: %@ はこのトークンの値に置き換えてください。この iPhone には値が保存されていません。
                Text("Replace \(Text(verbatim: IntegrationRecipe.apiTokenPlaceholder).font(.footnote.monospaced())) with this token's value. It isn't saved on this iPhone.")
                    .font(.footnote)
                    .foregroundStyle(Color.paperTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("curl_example_placeholder_note")
            }
            // 注記が「今送ると鳴る時刻」を秒まで出すため、秒が変わるたびに作り直す
            TimelineView(.periodic(from: .now, by: 1)) { context in
                CurlExampleFireTimeNote(fireDate: context.date.addingTimeInterval(APITokenUsageExample.fireDelay), quietHours: quietHours)
            }
        }
    }
}

/// curl の例を今送ると、この端末のタイムゾーンで何時に鳴るかの注記。
/// 例は fire_in (受信からの秒数) で送るため、いつ鳴るかは送った時刻で決まる。送る前に読んでも分かるよう、今送った時の時刻を出し続ける。
/// その時刻がトークンの鳴らさない時間帯に入る時は、サーバーが受け付けても鳴らない (Issue #224) ため、鳴ると案内しない
struct CurlExampleFireTimeNote: View {
    /// 例を今送った時にアラームが鳴る日時
    let fireDate: Date
    /// 例を送るトークンの鳴らさない時間帯。nil は未設定 (いつでも鳴らす)
    let quietHours: QuietHours?

    /// 鳴る時刻を端末のタイムゾーンで秒まで出す書式
    private static let fireDateFormat = Date.FormatStyle.dateTime.hour().minute(.twoDigits).second(.twoDigits)

    var body: some View {
        noteText
            .font(.footnote)
            .foregroundStyle(Color.paperTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("curl_example_fire_time")
    }

    /// 送ってから鳴るまでの長さ (`APITokenUsageExample.fireDelay`) を端末の表示言語で書いたもの (例: 1 minute・1 分)
    private var fireDelayText: String {
        Duration.seconds(APITokenUsageExample.fireDelay).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }

    /// 時間帯に入るか (`QuietHours.contains(date:)`) で文言を選んだ注記
    private var noteText: Text {
        switch quietHours?.contains(date: fireDate) {
        case true?:
            // ja: このコマンドは %1$@後にアラームを鳴らす依頼ですが、今送ると %2$@ はこのトークンの鳴らさない時間帯に入るため鳴りません。
            Text("This command asks for an alarm \(fireDelayText) after you send it, but sent now, \(fireDate, format: Self.fireDateFormat) falls in this token's quiet hours, so it won't ring.")
        case nil where quietHours != nil:
            // 時間帯のタイムゾーンをこの端末が知らず判定できない時は、鳴ると言い切らない
            // ja: このコマンドを送ると、%1$@後にこの iPhone のアラームが鳴ります。今送ると %2$@ です (このトークンの鳴らさない時間帯に入る時は鳴りません)。
            Text("Send this command and this iPhone's alarm rings \(fireDelayText) later. Sent now, that's \(fireDate, format: Self.fireDateFormat), unless it falls in this token's quiet hours.")
        default:
            // ja: このコマンドを送ると、%1$@後にこの iPhone のアラームが鳴ります。今送ると %2$@ に鳴ります。
            Text("Send this command and this iPhone's alarm rings \(fireDelayText) later. Sent now, it rings at \(fireDate, format: Self.fireDateFormat).")
        }
    }
}

/// トークンカードに出す、鳴らさない時間帯の 1 行の説明
struct QuietHoursSummary: View {
    /// 表示するトークンの時間帯。nil は未設定 (いつでも鳴らす)
    let quietHours: QuietHours?

    /// 時刻の書式 (12 時間制か 24 時間制か) を決める表示の地域
    @Environment(\.locale) private var locale

    var body: some View {
        if let quietHours {
            Text(Self.text(quietHours: quietHours, locale: locale))
        } else {
            // ja: いつでも鳴らす
            Text("Rings any time")
        }
    }
}

extension QuietHoursSummary {
    /// `quietHours` の説明の文 (例: Quiet 23:00–7:00 (Asia/Tokyo))。時刻は `locale` の書式で、保存した壁時計の値のまま出す
    static func text(quietHours: QuietHours, locale: Locale) -> String {
        // ja: %1$@〜%2$@ は鳴らさない (%3$@)
        String(localized: "Quiet \(QuietHoursClock.text(minute: quietHours.startMinute, locale: locale))–\(QuietHoursClock.text(minute: quietHours.endMinute, locale: locale)) (\(quietHours.timeZoneIdentifier))")
    }
}

/// 時間帯の端 (0 時からの経過分) と、DatePicker が扱う時刻との変換。
/// 分は時間帯のタイムゾーンの壁時計の値で、端末のタイムゾーンとは関係が無い。
/// 端末のカレンダーで「今日」の時刻にすると、夏時間の切り替え日に存在しない時刻 (2:30 等) が別の時刻にずれるため、
/// 夏時間の無い GMT の固定日の上で変換し、DatePicker と表示も同じ GMT で扱う
enum QuietHoursClock {
    /// 変換と表示に使うタイムゾーン。夏時間が無く、どの分も 1 つの時刻に対応する
    static let timeZone = TimeZone(secondsFromGMT: 0)!

    /// 変換に使うカレンダー (グレゴリオ暦・GMT)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }()

    /// 時と分だけを表示する書式。GMT の固定日の時刻を、そのまま壁時計の値として出す
    static let format = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timeZone)

    /// 基準日 (1970-01-01 の 0 時 GMT) から `minute` 分後の時刻。表示と DatePicker の値に使う
    static func date(minute: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(minute * 60))
    }

    /// 0 時から `minute` 分後の壁時計の時刻を、`locale` の書式の文字列にする (例: 1380 分は 23:00)。
    /// `Text` の補間に `Date` と GMT の書式を渡していた時は、23:00〜7:00 を保存した時間帯が、日本時間の端末で
    /// 8:00〜16:00 (端末の時差の分のずれ) と表示された (2026-12-24 に iOS 27.1 の simulator で実測)。
    /// 文字列にしてから `Text` に渡すと保存した時刻のまま表示された。SwiftUI が書式のタイムゾーンを環境の値で
    /// 置き換えるためと見ているが、SwiftUI の実装は確かめていない
    static func text(minute: Int, locale: Locale) -> String {
        date(minute: minute).formatted(format.locale(locale))
    }

    /// `date` の GMT の時と分を 0 時からの経過分にする
    static func minute(date: Date) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        // 要求した時と分が欠けた時の値。0 は 0〜1439 分の範囲に収まり、サーバーが受け付ける時間帯の端のまま保てる
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
}

/// トークン 1 件の鳴らさない時間帯を編集する画面。
/// 発火時刻がこの時間帯に入る要求は、サーバーが受け付けても iPhone で鳴らさない (Issue #224)
struct QuietHoursView: View {
    /// 保存に使う API トークン画面の状態
    let model: APITokenModel
    /// 編集するトークン
    let token: APIToken

    /// 保存できたら API トークン画面へ戻るのに使う
    @Environment(\.dismiss) private var dismiss
    /// 時間帯を設けるか。オフで保存すると時間帯を外す
    @State private var enabled: Bool
    /// 時間帯の始まり (時と分だけを使う)
    @State private var start: Date
    /// 時間帯の終わり (時と分だけを使う)
    @State private var end: Date
    /// 判定に使うタイムゾーンの IANA 名
    @State private var timeZoneIdentifier: String
    /// この画面の保存に失敗した時の説明。一覧の画面の `model.errorMessage` とは分けて持つ
    @State private var saveErrorMessage: String?
    /// この画面の保存の応答を待っているか。待つ間は入力と戻る操作を止め、送った値と画面の値をずらさない
    /// (一覧の取得でも立つ `model.loading` とは分けて持つ)
    @State private var saving = false

    /// 初めて設定する時の始まり。Issue #224 の「夜中には鳴らしたくない」に合わせて 23:00 にする
    private static let defaultStartMinute = 23 * 60
    /// 初めて設定する時の終わり。一般的な起床時刻の 07:00 にする
    private static let defaultEndMinute = 7 * 60

    /// `model` で保存する画面を、`token` の今の時間帯 (未設定なら初めて設定する時の値) で始める。
    /// 編集用の `@State` の初期値を `token` から作るため、memberwise init ではなく手書きにする
    init(model: APITokenModel, token: APIToken) {
        self.model = model
        self.token = token
        _enabled = State(initialValue: token.quietHours != nil)
        _start = State(initialValue: QuietHoursClock.date(minute: token.quietHours?.startMinute ?? Self.defaultStartMinute))
        _end = State(initialValue: QuietHoursClock.date(minute: token.quietHours?.endMinute ?? Self.defaultEndMinute))
        // 未設定のトークンは、この iPhone のタイムゾーンで判定するのが利用者の想定に近いため初期値にする
        _timeZoneIdentifier = State(initialValue: token.quietHours?.timeZoneIdentifier ?? TimeZone.current.identifier)
    }

    /// 始まりと終わりが同じ時刻だと長さが決まらず、サーバーも受け付けない
    private var isSameTime: Bool {
        QuietHoursClock.minute(date: start) == QuietHoursClock.minute(date: end)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    Toggle(isOn: $enabled) {
                        // ja: 鳴らさない時間帯を設定する
                        Text("Set quiet hours")
                            .font(.body)
                            .foregroundStyle(Color.paper)
                    }
                    .rowPadding()
                    .accessibilityIdentifier("quiet_hours_toggle")
                    if enabled {
                        HairlineDivider()
                        DatePicker(selection: $start, displayedComponents: .hourAndMinute) {
                            // ja: 開始
                            Text("Starts")
                                .foregroundStyle(Color.paper)
                        }
                        .environment(\.timeZone, QuietHoursClock.timeZone)
                        .rowPadding()
                        .accessibilityIdentifier("quiet_hours_start")
                        HairlineDivider()
                        DatePicker(selection: $end, displayedComponents: .hourAndMinute) {
                            // ja: 終了
                            Text("Ends")
                                .foregroundStyle(Color.paper)
                        }
                        .environment(\.timeZone, QuietHoursClock.timeZone)
                        .rowPadding()
                        .accessibilityIdentifier("quiet_hours_end")
                        HairlineDivider()
                        Picker(selection: $timeZoneIdentifier) {
                            ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { identifier in
                                Text(verbatim: identifier).tag(identifier)
                            }
                        } label: {
                            // ja: タイムゾーン
                            Text("Time zone")
                                .foregroundStyle(Color.paper)
                        }
                        .pickerStyle(.navigationLink)
                        .rowPadding()
                        .accessibilityIdentifier("quiet_hours_time_zone")
                    }
                }
                .card()
                // 送った値と画面の値がずれないよう、保存の応答を待つ間は変えさせない
                .disabled(saving)
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 8)

                // ja: アラームの時刻がこの時間帯に入るリクエストは受け付けますが、この iPhone では鳴らしません。履歴には「鳴らさない時間帯のためスキップ」と残ります。
                Text("Requests whose alarm time falls in this window are accepted but won't ring on your iPhone. History shows them as skipped for quiet hours.")
                    .font(.footnote)
                    .foregroundStyle(Color.paperTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                    .padding(.top, 12)

                if enabled, isSameTime {
                    // ja: 開始と終了には異なる時刻を選んでください
                    Text("Choose different start and end times")
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 8)
                        .accessibilityIdentifier("quiet_hours_same_time")
                }

                Button {
                    saving = true
                    // 前回の失敗を、今回の保存の結果のように出し続けない
                    saveErrorMessage = nil
                    Task {
                        defer { saving = false }
                        do {
                            try await model.updateQuietHours(
                                tokenID: token.id,
                                quietHours: enabled
                                    ? QuietHours(startMinute: QuietHoursClock.minute(date: start), endMinute: QuietHoursClock.minute(date: end), timeZoneIdentifier: timeZoneIdentifier)
                                    : nil
                            )
                            dismiss()
                        } catch {
                            saveErrorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    // ja: 保存
                    Text("Save")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(saving || model.loading || (enabled && isSameTime))
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 20)
                .accessibilityIdentifier("quiet_hours_save")

                if let saveErrorMessage {
                    Text(saveErrorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 16)
                        .accessibilityIdentifier("quiet_hours_error")
                }
            }
            .padding(.bottom, 24)
        }
        .screenBackground()
        // ja: 鳴らさない時間帯
        .navigationTitle(Text("Quiet hours"))
        .navigationBarTitleDisplayMode(.inline)
        // 保存の応答を待つ間に一覧へ戻ると、失敗を出す場所が無くなり、利用者は保存できたと思ったままになる
        .navigationBarBackButtonHidden(saving)
    }
}

/// トークンの名前の入力を、サーバーが受け付ける長さまでに切り詰めて返す。上限以内ならそのまま返す。
/// 上限はサーバーの zod の `max(64)` (firebase/functions/src/schema/request.ts の発行の `name`) で、JavaScript の文字列の長さ (UTF-16 の符号単位) で数える。
/// そのため UTF-16 で数え、書記素 (絵文字など) を途中で割らないよう文字単位で切る。純粋関数で、同じ入力に同じ結果を返す (冪等)
func limitedAPITokenName(name: String) -> String {
    var limited = ""
    for character in name {
        guard limited.utf16.count + character.utf16.count <= 64 else { break }
        limited.append(character)
    }
    return limited
}

#Preview {
    NavigationStack {
        APITokenView()
    }
}
