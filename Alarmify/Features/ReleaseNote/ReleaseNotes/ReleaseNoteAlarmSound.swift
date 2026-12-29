import SwiftUI

/// アラーム音を選べるようになったこと (#340) のリリースノートの中身
struct ReleaseNoteAlarmSound: View {
    /// アラーム音の機能が入ったアプリの版
    static let version = "1.1"
    /// リリースノートの題
    static var title: Text {
        // ja: アラーム音を選べるようになりました
        Text("You can now choose the alarm sound")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 0) {
                row(
                    systemImage: "waveform",
                    // ja: 好きな音声ファイルを追加できます
                    title: Text("Add your own audio files"),
                    // ja: 1 つ %lld 秒までです。ファイルはこの iPhone の中だけに保存され、Signalarm のサーバーには送信されません。
                    detail: Text("Up to \(Int(AlarmSoundFile.maximumDuration)) seconds each. The files stay on this iPhone and are not sent to Signalarm's servers.")
                )
                HairlineDivider()
                row(
                    systemImage: "speaker.wave.2",
                    // ja: 既定のアラーム音を選べます
                    title: Text("Set a default alarm sound"),
                    // ja: ほかの音を指定していないアラームは、この音で鳴ります。
                    detail: Text("Alarms ring with this sound unless another one is chosen.")
                )
                HairlineDivider()
                row(
                    systemImage: "key",
                    // ja: API トークンごとに音を変えられます
                    title: Text("Pick a sound for each API token"),
                    // ja: どのサービスからのアラームかを、音で聞き分けられます。音は「%@」で選びます。
                    detail: Text("Tell by ear which service an alarm came from. Choose the sounds in '\(Text("API tokens"))'.")
                )
                HairlineDivider()
                row(
                    systemImage: "curlybraces",
                    // ja: リクエストでも音を指定できます
                    title: Text("Choose a sound in the request"),
                    // "my_voice" はアラーム音の画面・API の説明と同じ例に揃える
                    // ja: %@ のように名前を付けると、そのアラームだけ音が変わります。
                    detail: Text("Send its name, like \(Text(verbatim: "\"sound\": \"my_voice\"").font(.footnote.monospaced())), to change the sound of that alarm only.")
                )
            }
            .card()

            NavigationLink {
                AlarmSoundsView(store: .shared)
            } label: {
                // ja: アラーム音を設定する
                Text("Set up alarm sounds")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("release_note_open_alarm_sounds")
        }
    }

    /// できるようになったこと 1 つの行
    private func row(systemImage: String, title: Text, detail: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(Color.paperTertiary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                title
                    .font(.body)
                    .foregroundStyle(Color.paper)
                detail
                    .font(.footnote)
                    .foregroundStyle(Color.paperSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
    }
}
