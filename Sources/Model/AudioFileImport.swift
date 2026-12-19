import Foundation
import UniformTypeIdentifiers

/// 「ファイル」から選んだものを、音声(WAV・MP3 など)とそれ以外(動画・写真)に分ける。
/// 前は「ファイル」で動画と写真しか選べず、WAV などの音声は灰色になって追加できなかった。
enum AudioFileImport {
    /// 拡張子で音声と決めるもの(種類の情報が取れないファイルでも分けられるように)
    static let extensions: Set<String> = ["wav", "wave", "mp3", "m4a", "aac", "aif", "aiff", "aifc", "caf", "flac"]

    static func isAudio(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audio) && !type.conforms(to: .movie)
    }

    /// 選んだ順のまま、音声とそれ以外に分ける
    static func split(_ urls: [URL]) -> (audio: [URL], other: [URL]) {
        var audio = [URL]()
        var other = [URL]()
        for url in urls {
            if isAudio(url) { audio.append(url) } else { other.append(url) }
        }
        return (audio, other)
    }

    /// 続けて並べるときの開始位置(1 件目は再生位置、2 件目からは前の音声の終わり)
    static func starts(from playhead: Double, durations: [Double]) -> [Double] {
        var next = max(0, playhead)
        var result = [Double]()
        for duration in durations {
            result.append(next)
            next += max(0, duration)
        }
        return result
    }
}
