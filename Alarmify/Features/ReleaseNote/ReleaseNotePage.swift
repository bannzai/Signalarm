import SwiftUI

extension String {
    /// 最後に読んだ (説明の画面を閉じた) リリースノートの版を保存する UserDefaults キー。一度も読んでいない間は値が無い
    static let latestReadReleaseNoteVersion = "latestReadReleaseNoteVersion"
}

/// まだ読んでいないリリースノートがあるか。版は「1.10」が「1.9」より大きくなるように数として比べる。純粋関数であり冪等
/// - Parameters:
///   - releaseNoteVersion: 今のリリースノートの版 (`ReleaseNotePage.version`)
///   - latestReadReleaseNoteVersion: 最後に読んだリリースノートの版。一度も読んでいない時は nil で、未読として扱う
func hasUnreadReleaseNote(releaseNoteVersion: String, latestReadReleaseNoteVersion: String?) -> Bool {
    guard let latestReadReleaseNoteVersion else { return true }
    return releaseNoteVersion.compare(latestReadReleaseNoteVersion, options: .numeric) == .orderedDescending
}

/// 今のリリースノートを読んだことを保存する。同じ版を上書きするだけのため冪等
/// - Parameter userDefaults: 保存先。ホームのお知らせのカードが読む保存先と同じものを渡す
func markReleaseNoteRead(userDefaults: UserDefaults) {
    userDefaults.set(ReleaseNotePage.version, forKey: .latestReadReleaseNoteVersion)
}

/// リリースノートを一度も読んでいない状態に戻す (開発者メニュー用)。値を消すだけのため冪等
/// - Parameter userDefaults: 保存先。`markReleaseNoteRead` と同じものを渡す
func markReleaseNoteUnread(userDefaults: UserDefaults) {
    userDefaults.removeObject(forKey: .latestReadReleaseNoteVersion)
}

/// 新機能の説明の画面。ホームのお知らせのカード (`ReleaseNoteCard`) から全画面で開く。
/// 次の新機能を知らせる時は、`ReleaseNotes/` に中身の View を足し、この型の `version`・`title`・`content` が指す View を差し替える
struct ReleaseNotePage: View {
    /// 今のリリースノートの版。最後に読んだ版より大きい間、ホームにお知らせのカードが出る
    static var version: String { ReleaseNoteAlarmSound.version }
    /// 今のリリースノートの題。お知らせのカードと説明の画面の見出しに出す
    static var title: Text { ReleaseNoteAlarmSound.title }
    /// 今のリリースノートの中身
    private var content: some View { ReleaseNoteAlarmSound() }

    /// 説明の画面を閉じてホームへ戻る
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Self.title
                        .font(.title.weight(.bold))
                        .foregroundStyle(Color.paper)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, DesignMetrics.textHorizontalPadding)
                        .accessibilityAddTraits(.isHeader)
                    content
                        .padding(.horizontal, DesignMetrics.screenHorizontalPadding)
                }
                .padding(.vertical, 24)
            }
            .screenBackground()
            // ja: 新機能
            .navigationTitle(Text("New feature"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        markReleaseNoteRead(userDefaults: .standard)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    // ja: 閉じる
                    .accessibilityLabel(Text("Close"))
                    .accessibilityIdentifier("release_note_close")
                }
            }
        }
        .tint(Color.signalText)
    }
}

/// 新機能を知らせるホームのカード。押すと説明の画面を開く
struct ReleaseNoteCard: View {
    /// カードを押した時の処理
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    // ja: 新機能
                    Text("New feature").eyebrowStyle()
                    ReleaseNotePage.title
                        .font(.body)
                        .foregroundStyle(Color.paper)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                RowChevron()
            }
            .rowPadding()
        }
        .buttonStyle(.plain)
        .card()
        .accessibilityIdentifier("home_release_note")
    }
}

#Preview {
    ReleaseNotePage()
}
