import SwiftUI
import UniformTypeIdentifiers

/// アラーム音の画面。音声ファイルの登録・削除と、アプリの既定のアラーム音の選択を行う (#340)
struct AlarmSoundsView: View {
    /// 画面の状態と操作
    @State private var model: AlarmSoundsModel
    /// 音声ファイルを選ぶ画面を出しているか
    @State private var fileImporterPresented = false
    /// 削除の確認を出している音の名前。nil の間は確認を出さない
    @State private var removingName: String?

    /// 保存先から画面の状態を作るため、memberwise init ではなく手書きにする
    /// - Parameter store: 登録した音と既定の音の保存先
    init(store: AlarmSoundStore) {
        _model = State(initialValue: AlarmSoundsModel(store: store))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ja: 既定のアラーム音
                SectionHeader(Text("Default alarm sound"), dense: true)
                VStack(spacing: 0) {
                    // ja: 標準の音
                    choice(title: Text("Standard sound"), name: nil)
                        .accessibilityIdentifier("alarm_sound_standard")
                    ForEach(model.names, id: \.self) { name in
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
                            .disabled(model.sourceURL != nil)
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
                    model.importError = nil
                    fileImporterPresented = true
                } label: {
                    // ja: 音声ファイルを追加
                    Text("Add an audio file")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.sourceURL != nil)
                .accessibilityIdentifier("alarm_sound_add")
                .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                .padding(.top, 12)

                if let importError = model.importError {
                    AlarmSoundErrorText(error: importError)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .padding(.top, 12)
                }

                Group {
                    // ja: %lld 秒までの音声ファイルを追加できます。ファイルは Signalarm のサーバーには送信されません。
                    Text("Add audio files up to \(Int(AlarmSoundFile.maximumDuration)) seconds long. They are not sent to Signalarm's servers.")
                    // "my_voice" は、音が 1 つも無い時に書き方だけを見せる例。名前の入力欄・連携レシピ・API の説明と同じ例に揃える
                    // ja: リクエストに %1$@ のように名前を付けると、そのアラームだけ音を変えられます。API トークンごとの音は「%2$@」で選べます。
                    Text("To change the sound of a single alarm, send its name in the request, like \(Text(verbatim: "\"sound\": \"\(model.names.first ?? "my_voice")\"").font(.footnote.monospaced())). You can also pick a sound for each token in '\(Text("API tokens"))'.")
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
        .onAppear { model.reload() }
        .fileImporter(isPresented: $fileImporterPresented, allowedContentTypes: [.audio]) { model.selectFile(result: $0) }
        .task(id: model.sourceURL) { await model.convertSelectedFile() }
        .sheet(item: $model.pendingFile) { file in
            AlarmSoundNameView(model: model, file: file)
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
                model.remove(name: name)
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
            // ja: 「%@」で登録済みのアラームは、標準の音で鳴ります。これから登録するアラームは、ほかに選んだ音か標準の音で鳴ります。
            Text("Alarms already set with '\(name)' will ring with the standard sound. New alarms will use your other chosen sound or the standard sound.")
        }
    }

    /// 既定の音の選択肢 1 行。選ぶとすぐに保存する
    /// - Parameters:
    ///   - title: 行に出す音の名前
    ///   - name: 選んだ時に既定にする音の名前。標準の音なら nil
    private func choice(title: Text, name: String?) -> some View {
        Button {
            model.setDefaultAlarmSoundName(name: name)
        } label: {
            HStack {
                title
                    .font(.body)
                    .foregroundStyle(Color.paper)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if model.defaultAlarmSoundName == name {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.signalText)
                }
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.defaultAlarmSoundName == name ? .isSelected : [])
    }
}

/// 登録する音に名前を付けるシート
struct AlarmSoundNameView: View {
    /// 登録する操作を持つモデル
    let model: AlarmSoundsModel
    /// 登録するファイル
    let file: PendingAlarmSoundFile

    /// シートを閉じる操作
    @Environment(\.dismiss) private var dismiss
    /// 入力中の名前
    @State private var name: String
    /// 登録に失敗した理由
    @State private var error: AlarmSoundError?

    /// 入力欄を `file` の名前の案で始めるため、memberwise init ではなく手書きにする
    init(model: AlarmSoundsModel, file: PendingAlarmSoundFile) {
        self.model = model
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
                    // ja: API のリクエストでこの名前を指定します。半角の英数字・ハイフン・アンダースコアで %lld 文字まで使えます。
                    Text("API requests refer to the sound by this name. Use up to \(AlarmSoundStore.maximumNameLength) letters, digits, hyphens, and underscores.")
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
                        error = model.register(name: name, file: file)
                        if error == nil { dismiss() }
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
        .onDisappear { file.removeConvertedFile() }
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
                // ja: 名前には半角の英数字・ハイフン・アンダースコアだけを、%lld 文字まで使えます
                Text("Use only letters, digits, hyphens, and underscores, up to \(AlarmSoundStore.maximumNameLength) characters")
            case .duplicateName:
                // ja: 同じ名前の音がすでにあります
                Text("You already have a sound with this name")
            case .unreadableFile:
                // ja: このファイルを読み込めませんでした。別の音声ファイルを選んでください
                Text("This file couldn't be read. Choose another audio file")
            case .tooLong:
                // ja: %lld 秒までの音声ファイルを選んでください
                Text("Choose an audio file that is \(Int(AlarmSoundFile.maximumDuration)) seconds or shorter")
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
