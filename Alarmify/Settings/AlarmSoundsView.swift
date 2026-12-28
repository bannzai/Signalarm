import SwiftUI
import UniformTypeIdentifiers

/// アラーム音の画面。音声ファイルの登録・削除と、アプリの既定のアラーム音の選択を行う (#340)
struct AlarmSoundsView: View {
    /// 登録した音と既定の音の保存先
    let store: AlarmSoundStore

    /// 登録した音の名前
    @State private var names: [String] = []
    /// アプリの既定の音の名前。標準の音なら nil
    @State private var defaultAlarmSoundName: String?
    /// 音声ファイルを選ぶ画面を出しているか
    @State private var fileImporterPresented = false
    /// 変換を終え、名前の入力を待っているファイル。nil の間は名前の入力を出さない
    @State private var pendingFile: PendingAlarmSoundFile?
    /// 変換している、選んだ音声ファイル。nil の間は変換していない
    @State private var sourceURL: URL?
    /// ファイルを読み込めなかった理由
    @State private var importError: AlarmSoundError?
    /// 削除の確認を出している音の名前。nil の間は確認を出さない
    @State private var removingName: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ja: 既定のアラーム音
                SectionHeader(Text("Default alarm sound"), dense: true)
                VStack(spacing: 0) {
                    // ja: 標準の音
                    choice(title: Text("Standard sound"), name: nil)
                        .accessibilityIdentifier("alarm_sound_standard")
                    ForEach(names, id: \.self) { name in
                        HairlineDivider()
                        HStack(spacing: 0) {
                            // 名前は利用者が付けた値のため翻訳しない
                            choice(title: Text(verbatim: name), name: name)
                                .accessibilityIdentifier("alarm_sound_\(name)")
                            Button {
                                removingName = name
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(Color.destructive)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // 削除の確認と、変換の後に出る名前の入力が重なるのを防ぐ
                            .disabled(sourceURL != nil)
                            // ja: %@ を削除
                            .accessibilityLabel(Text("Delete \(name)"))
                            .accessibilityIdentifier("alarm_sound_delete_\(name)")
                            .padding(.trailing, 6)
                        }
                    }
                }
                .card()
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)

                Button {
                    importError = nil
                    fileImporterPresented = true
                } label: {
                    // ja: 音声ファイルを追加
                    Text("Add an audio file")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(sourceURL != nil)
                .accessibilityIdentifier("alarm_sound_add")
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 12)

                if let importError {
                    AlarmSoundErrorText(error: importError)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 12)
                }

                Group {
                    // ja: 30 秒までの音声ファイルを追加できます。ファイルは Signalarm のサーバーには送信されません。
                    Text("Add audio files up to 30 seconds long. They are not sent to Signalarm's servers.")
                    // "my_voice" は、音が 1 つも無い時に書き方だけを見せる例。名前の入力欄・連携レシピ・API の説明と同じ例に揃える
                    // ja: リクエストに %1$@ のように名前を付けると、そのアラームだけ音を変えられます。API トークンごとの音は「%2$@」で選べます。
                    Text("To change the sound of a single alarm, send its name in the request, like \(Text(verbatim: "\"sound\": \"\(names.first ?? "my_voice")\"").font(.footnote.monospaced())). You can also pick a sound for each token in '\(Text("API tokens"))'.")
                }
                .font(.footnote)
                .foregroundStyle(Color.paperTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                .padding(.top, 12)
            }
            .padding(.bottom, 24)
        }
        .screenBackground()
        // ja: アラーム音
        .navigationTitle(Text("Alarm sound"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .fileImporter(isPresented: $fileImporterPresented, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let selectedURL):
                sourceURL = selectedURL
            case .failure:
                importError = .unreadableFile
            }
        }
        .task(id: sourceURL) {
            if let sourceURL { await convert(sourceURL: sourceURL) }
        }
        .sheet(item: $pendingFile, onDismiss: reload) { file in
            AlarmSoundNameView(store: store, file: file)
        }
        .alert(
            // ja: この音を削除しますか？
            Text("Delete this sound?"),
            isPresented: Binding(
                get: { removingName != nil },
                set: { if !$0 { removingName = nil } }
            ),
            presenting: removingName
        ) { name in
            Button(role: .destructive) {
                store.remove(name: name)
                reload()
            } label: {
                // ja: 削除
                Text("Delete")
            }
            .accessibilityIdentifier("alarm_sound_delete_confirm")
            Button(role: .cancel) {
            } label: {
                // ja: キャンセル
                Text("Cancel")
            }
        } message: { name in
            // ja: 「%@」を使うアラームは、ほかに選んだ音か標準の音で鳴ります。
            Text("Alarms that use '\(name)' will ring with your other chosen sound or the standard sound.")
        }
    }

    /// 既定の音の選択肢 1 行。選ぶとすぐに保存する
    /// - Parameters:
    ///   - title: 行に出す音の名前
    ///   - name: 選んだ時に既定にする音の名前。標準の音なら nil
    private func choice(title: Text, name: String?) -> some View {
        Button {
            store.setDefaultAlarmSoundName(name: name)
            reload()
        } label: {
            HStack {
                title
                    .font(.body)
                    .foregroundStyle(Color.paper)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if defaultAlarmSoundName == name {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.signalText)
                }
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(defaultAlarmSoundName == name ? .isSelected : [])
    }

    /// 保存先の値を画面に反映する
    private func reload() {
        names = store.names
        defaultAlarmSoundName = store.defaultAlarmSoundName
    }

    /// 選んだファイルを変換し、名前の入力を出す。失敗したら理由を画面に出す。変換の途中で画面を離れたら何も出さない
    private func convert(sourceURL: URL) async {
        defer { self.sourceURL = nil }
        do {
            pendingFile = try await PendingAlarmSoundFile.converted(sourceURL: sourceURL)
        } catch {
            // 変換が投げるのは AlarmSoundError だけ。ほかのエラーでも、利用者にできるのは別のファイルを選ぶことのため、同じ案内にする
            importError = error as? AlarmSoundError ?? .unreadableFile
        }
    }
}

/// 変換を終え、名前を付ければ登録できる音声ファイル
struct PendingAlarmSoundFile: Identifiable {
    /// 変換したファイルの場所
    let url: URL
    /// 名前の入力欄の初期値
    let suggestedName: String

    /// 変換のたびに別の場所へ書き出すため、場所をそのまま識別子に使う
    var id: URL { url }

    /// 選んだファイルを変換し、名前の案と一緒に返す。変換の間に呼び出し元のタスクが取り消されたら、変換したファイルを消して nil を返す。
    /// 変換できない時は `AlarmSoundError` を投げる
    static func converted(sourceURL: URL) async throws -> PendingAlarmSoundFile? {
        // 30 秒分の読み書きで画面を止めないよう、メインスレッドの外で変換する。呼び出し元が取り消されてもこの変換は最後まで走る
        let url = try await Task.detached {
            // ファイルアプリのファイルは、この宣言の間だけ読める。アプリの中のファイルでは false が返るが、そのまま読める
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
            return try AlarmSoundFile.convert(sourceURL: sourceURL)
        }.value
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return PendingAlarmSoundFile(url: url, suggestedName: AlarmSoundFile.suggestedName(sourceURL: sourceURL))
    }
}

/// 登録する音に名前を付けるシート
struct AlarmSoundNameView: View {
    /// 登録先
    let store: AlarmSoundStore
    /// 登録するファイル
    let file: PendingAlarmSoundFile

    /// シートを閉じる操作
    @Environment(\.dismiss) private var dismiss
    /// 入力中の名前
    @State private var name: String
    /// 登録に失敗した理由
    @State private var error: AlarmSoundError?

    /// 入力欄を `file` の名前の案で始めるため、memberwise init ではなく手書きにする
    init(store: AlarmSoundStore, file: PendingAlarmSoundFile) {
        self.store = store
        self.file = file
        _name = State(initialValue: file.suggestedName)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // ja: 名前 (例: my_voice)
                    TextField(text: $name) { Text("Name (e.g. my_voice)") }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .rowPadding()
                        .card()
                        .accessibilityIdentifier("alarm_sound_name")
                    // ja: API のリクエストでこの名前を指定します。半角の英数字・ハイフン・アンダースコアで 64 文字まで使えます。
                    Text("API requests refer to the sound by this name. Use up to 64 letters, digits, hyphens, and underscores.")
                        .font(.footnote)
                        .foregroundStyle(Color.paperTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                    if let error {
                        AlarmSoundErrorText(error: error)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 12)
            }
            .screenBackground()
            // ja: 音に名前を付ける
            .navigationTitle(Text("Name this sound"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        // ja: キャンセル
                        Text("Cancel")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        do {
                            try store.register(name: name, fileURL: file.url)
                            dismiss()
                        } catch {
                            // 置き場へ移せない時 (変換したファイルを OS が消した等) も、利用者にできるのはファイルを選び直すことのため、同じ案内にする
                            self.error = error as? AlarmSoundError ?? .unreadableFile
                        }
                    } label: {
                        // ja: 保存
                        Text("Save")
                    }
                    .disabled(name.isEmpty)
                    .accessibilityIdentifier("alarm_sound_save")
                }
            }
        }
        .presentationDetents([.medium])
        // 保存せずに閉じた時に、変換した利用者の音声を一時ディレクトリに残さない。保存した時は移した後のため何も消えない
        .onDisappear { try? FileManager.default.removeItem(at: file.url) }
    }
}

/// アラーム音の登録に失敗した理由の文
struct AlarmSoundErrorText: View {
    /// 失敗した理由
    let error: AlarmSoundError

    var body: some View {
        Group {
            switch error {
            case .invalidName:
                // ja: 名前には半角の英数字・ハイフン・アンダースコアだけを、64 文字まで使えます
                Text("Use only letters, digits, hyphens, and underscores, up to 64 characters")
            case .duplicateName:
                // ja: 同じ名前の音がすでにあります
                Text("You already have a sound with this name")
            case .unreadableFile:
                // ja: このファイルを読み込めませんでした。別の音声ファイルを選んでください
                Text("This file couldn't be read. Choose another audio file")
            case .tooLong:
                // ja: 30 秒までの音声ファイルを選んでください
                Text("Choose an audio file that is 30 seconds or shorter")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.destructive)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("alarm_sound_error")
    }
}

#Preview {
    NavigationStack {
        AlarmSoundsView(store: .shared)
    }
}
