import AVFoundation

/// 利用者が選んだ音声ファイルを、アラーム音に使う形式へ変換する処理
enum AlarmSoundFile {
    /// 受け付ける長さの上限 (秒)。AlarmKit の `named` の文書に上限は書かれていないため、上限が書かれている通知の音に合わせる
    /// (30 秒を超える音は標準の音に替わる。https://developer.apple.com/documentation/usernotifications/unnotificationsound )
    static let maximumDuration: TimeInterval = 30

    /// リクエストに書く `sound` の書き方の例。渡された音の名前で返し、名前が無い時は、公開している API の説明 (`docs/`) の例と同じ名前を使う
    static func requestExample(name: String?) -> String {
        // 公開している API の説明と例を揃え、読み比べた利用者が同じものだと分かるようにするため
        "\"sound\": \"\(name ?? "my_voice")\""
    }

    /// 1 回に読む長さ (フレーム数)。30 秒の音をまとめてメモリに載せないための大きさで、48 kHz で約 1.4 秒分
    private static let chunkFrameCount: AVAudioFrameCount = 65_536

    /// 音声ファイルを 16 bit リニア PCM の CAF にして一時ディレクトリへ書き出し、その場所を返す。
    /// アラームが鳴る時に読めない形式を登録の時点で弾き、曲名などのメタデータも残さない。呼ぶたびに別のファイルを作る
    static func convert(sourceURL: URL) throws -> URL {
        guard let source = try? AVAudioFile(forReading: sourceURL), source.length > 0 else { throw AlarmSoundError.unreadableFile }
        guard Double(source.length) / source.processingFormat.sampleRate <= maximumDuration else { throw AlarmSoundError.tooLong }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: chunkFrameCount) else { throw AlarmSoundError.unreadableFile }
        let destinationURL = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        do {
            let destination = try AVAudioFile(forWriting: destinationURL, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: source.processingFormat.sampleRate,
                AVNumberOfChannelsKey: source.processingFormat.channelCount,
                // 16 bit: 音の文書が受け付けると書くリニア PCM のうち、同梱の SilentAlarm.caf と同じ深さ。simulator でこの形の音を AlarmKit が読み込んだ (2026-12-28)
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
            ])
            while source.framePosition < source.length {
                try source.read(into: buffer)
                guard buffer.frameLength > 0 else { break }
                try destination.write(from: buffer)
            }
            guard destination.length > 0 else { throw AlarmSoundError.unreadableFile }
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw AlarmSoundError.unreadableFile
        }
        return destinationURL
    }

    /// 元のファイル名から作る、音の名前の入力欄の初期値。使えない文字は `_` に置き換えて前後の `_` を除き、
    /// `AlarmSoundStore.maximumNameLength` で切る。使える文字が 1 つも無ければ空文字
    static func suggestedName(sourceURL: URL) -> String {
        String(
            String(sourceURL.deletingPathExtension().lastPathComponent.map { AlarmSoundStore.isValidName(name: String($0)) ? $0 : "_" })
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
                .prefix(AlarmSoundStore.maximumNameLength)
        )
    }
}
