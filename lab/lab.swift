import AVFoundation
import Foundation
import Speech

// 作り話の音声で、切れ端ごとに聞かせたとき・前後の音も付けたとき・まとめて聞かせたときを比べる(実験)

struct Token { var text: String; var start: Double; var end: Double; var confidence: Double? }

let sampleRate = 16_000.0

func loadMono(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let source = file.processingFormat
    let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: input)
    let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    let converter = AVAudioConverter(from: source, to: target)!
    let capacity = AVAudioFrameCount(Double(file.length) * sampleRate / source.sampleRate) + 1024
    let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)!
    var given = false
    var failure: NSError?
    converter.convert(to: output, error: &failure) { _, status in
        if given { status.pointee = .endOfStream; return nil }
        given = true
        status.pointee = .haveData
        return input
    }
    if let failure { throw failure }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

func write(_ samples: ArraySlice<Float>, to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    for (i, value) in samples.enumerated() { buffer.floatChannelData![0][i] = value }
    try file.write(from: buffer)
}

func trimmed(_ samples: [Float]) -> [Float] {
    let limit: Float = 0.006
    guard let first = samples.firstIndex(where: { abs($0) > limit }), let last = samples.lastIndex(where: { abs($0) > limit }) else { return samples }
    let pad = Int(0.03 * sampleRate)
    return Array(samples[max(0, first - pad)...min(samples.count - 1, last + pad)])
}

func recognize(_ url: URL, locale: Locale) async throws -> [Token] {
    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                        attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let file = try AVAudioFile(forReading: url)
    let collector = Task<[Token], Error> {
        var tokens: [Token] = []
        for try await result in transcriber.results {
            for run in result.text.runs {
                let piece = String(result.text[run.range].characters)
                if let range = run.audioTimeRange {
                    tokens.append(Token(text: piece, start: range.start.seconds, end: range.end.seconds,
                                        confidence: run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self].map { Double($0) }))
                } else if !tokens.isEmpty {
                    tokens[tokens.count - 1].text += piece
                }
            }
        }
        return tokens
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}

/// 読み(ローマ字)。漢字・かなの書き方の違いを数えないため
func reading(_ text: String) -> String {
    let ns = text as CFString
    let tokenizer = CFStringTokenizerCreate(nil, ns, CFRangeMake(0, CFStringGetLength(ns)), kCFStringTokenizerUnitWord,
                                            Locale(identifier: "ja_JP") as CFLocale)
    var result = ""
    while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
        if let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String {
            result += latin.lowercased()
        } else {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            result += (CFStringCreateWithSubstring(nil, ns, r) as String).lowercased()
        }
    }
    return result.applyingTransform(.stripDiacritics, reverse: false)?.filter { $0.isLetter || $0.isNumber } ?? result
}

func plain(_ text: String) -> String {
    text.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol }
}

func distance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var previous = Array(0...y.count)
    for i in 1...x.count {
        var current = [i] + [Int](repeating: 0, count: y.count)
        for j in 1...y.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return previous[y.count]
}

struct Noise { var state: UInt64 = 0x1234_5678_9ABC_DEF0
    mutating func next() -> Float {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Float(Double(state % 2_000_001) / 1_000_000 - 1)
    }
}

@main
struct Lab {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let phrases = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            .split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let out = URL(fileURLWithPath: CommandLine.arguments[3])
        let locale = Locale(identifier: "ja-JP")
        let supported = await SpeechTranscriber.supportedLocales
        print("SpeechTranscriber locales:", supported.map { $0.identifier(.bcp47) }.sorted().joined(separator: " "))
        let dictation = await DictationTranscriber.supportedLocales
        print("DictationTranscriber locales:", dictation.map { $0.identifier(.bcp47) }.sorted().joined(separator: " "))
        guard supported.contains(where: { $0.identifier(.bcp47) == "ja-JP" }) else { print("Japanese is not supported here"); return }
        let probe = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            print("downloading the model…")
            try await request.downloadAndInstall()
        }
        print("model ready")

        // 1 本の長い音声にする。間は 0.5〜1.2 秒
        var talk = [Float](repeating: 0, count: Int(0.8 * sampleRate))
        var ranges: [(start: Double, end: Double)] = []
        for (i, _) in phrases.enumerated() {
            let voice = trimmed(try loadMono(folder.appendingPathComponent(String(format: "%03d.aiff", i))))
            let start = Double(talk.count) / sampleRate
            talk += voice
            ranges.append((start, Double(talk.count) / sampleRate))
            talk += [Float](repeating: 0, count: Int((0.5 + Double((i * 7) % 8) * 0.1) * sampleRate))
        }
        let total = Double(talk.count) / sampleRate
        print(String(format: "talk %.1f s, %d phrases, average %.2f s", total, phrases.count,
                     ranges.reduce(0) { $0 + $1.end - $1.start } / Double(ranges.count)))
        let rms = sqrt(ranges.reduce(0.0) { sum, r in
            sum + talk[Int(r.start * sampleRate)..<Int(r.end * sampleRate)].reduce(0.0) { $0 + Double($1 * $1) }
        } / ranges.reduce(0.0) { $0 + ($1.end - $1.start) * sampleRate })

        for (name, snr) in [("clean", nil), ("noise 12 dB", 12.0), ("noise 6 dB", 6.0)] as [(String, Double?)] {
            var sound = talk
            if let snr {
                // 風のような低めの雑音
                var noise = Noise()
                var low: Float = 0
                var values = [Float](repeating: 0, count: sound.count)
                var power = 0.0
                for k in values.indices {
                    low = low * 0.92 + noise.next() * 0.08
                    values[k] = low
                    power += Double(low * low)
                }
                let gain = Float(rms / pow(10, snr / 20) / sqrt(power / Double(values.count)))
                for k in sound.indices { sound[k] = max(-1, min(1, sound[k] + values[k] * gain)) }
            }
            func part(_ a: Double, _ b: Double) -> ArraySlice<Float> {
                sound[max(0, Int(a * sampleRate))..<min(sound.count, Int(b * sampleRate))]
            }
            let file = out.appendingPathComponent("part.wav")

            func score(_ title: String, _ texts: [String], _ seconds: Double) {
                var wrong = 0, count = 0, wrongReading = 0, countReading = 0, empty = 0
                var lines: [String] = []
                for (i, phrase) in phrases.enumerated() {
                    let a = plain(phrase), b = plain(texts[i])
                    let d = distance(a, b)
                    let ra = reading(phrase), rb = reading(texts[i])
                    let dr = distance(ra, rb)
                    wrong += d; count += a.count; wrongReading += dr; countReading += ra.count
                    if b.isEmpty { empty += 1 }
                    if dr > 0 { lines.append("   \(phrase)  →  \(texts[i].isEmpty ? "(なし)" : texts[i])") }
                }
                print(String(format: "[%@] %@: characters wrong %.1f%%, sounds wrong %.1f%%, empty %d of %d, took %.1f s", name, title,
                             100 * Double(wrong) / Double(count), 100 * Double(wrongReading) / Double(countReading), empty, phrases.count, seconds))
                lines.prefix(60).forEach { print($0) }
            }

            // 今のやり方: 切れ端(前後 0.12 秒の余裕)を 1 つずつ
            var began = Date()
            var single: [String] = []
            for r in ranges {
                try write(part(r.start - 0.12, r.end + 0.12), to: file)
                single.append(try await recognize(file, locale: locale).map(\.text).joined())
            }
            score("each piece alone", single, Date().timeIntervalSince(began))

            func pick(_ tokens: [Token], _ r: (start: Double, end: Double), offset: Double) -> String {
                tokens.filter { let m = ($0.start + $0.end) / 2 + offset; return m >= r.start - 0.12 && m < r.end + 0.12 }.map(\.text).joined()
            }
            // 前後 1 秒を付けて、切れ端ごと
            for margin in [1.0, 3.0] {
                began = Date()
                var padded: [String] = []
                for r in ranges {
                    let from = max(0, r.start - margin)
                    try write(part(from, r.end + margin), to: file)
                    padded.append(pick(try await recognize(file, locale: locale), r, offset: from))
                }
                score("piece with \(margin) s around", padded, Date().timeIntervalSince(began))
            }
            // まとめて 1 回
            began = Date()
            try write(sound[...], to: file)
            let whole = try await recognize(file, locale: locale)
            score("whole talk at once", ranges.map { pick(whole, $0, offset: 0) }, Date().timeIntervalSince(began))
            if snr == nil {
                print("tokens:", whole.prefix(80).map { String(format: "%@(%.2f-%.2f %.2f)", $0.text, $0.start, $0.end, $0.confidence ?? -1) }.joined(separator: " "))
            }
            // 60 秒ごと
            began = Date()
            var parts: [Token] = []
            var from = 0.0
            while from < total {
                let to = min(total, from + 60)
                try write(part(from, to), to: file)
                parts += try await recognize(file, locale: locale).map { Token(text: $0.text, start: $0.start + from, end: $0.end + from, confidence: $0.confidence) }
                from = to
            }
            score("60 s parts", ranges.map { pick(parts, $0, offset: 0) }, Date().timeIntervalSince(began))
        }
    }
}
