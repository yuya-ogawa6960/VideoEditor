import AVFoundation
import Foundation
import Speech

// 登録した言葉を先に教えると、店の名前が正しく出るか(実験)。SpeechTranscriber のほかの候補と、DictationTranscriber

@main
struct Names {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let phrases = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            .split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let locale = Locale(identifier: "ja-JP")
        let words = ["喫茶ミナモ", "ミナモ"]
        let wanted = phrases.enumerated().filter { $0.element.contains("ミナモ") || $0.element.contains("パフェ") || $0.offset < 6 }

        // ほかの候補
        do {
            for (i, phrase) in wanted {
                let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.alternativeTranscriptions],
                                                    attributeOptions: [.audioTimeRange])
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                let collector = Task<[String], Error> {
                    var list: [String] = []
                    for try await result in transcriber.results {
                        list.append(String(result.text.characters) + " | " + result.alternatives.map { String($0.characters) }.joined(separator: " / "))
                    }
                    return list
                }
                let file = try AVAudioFile(forReading: folder.appendingPathComponent(String(format: "%03d.aiff", i)))
                if let last = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: last) }
                print("alternatives:", phrase, "→", try await collector.value.joined(separator: " ## "))
            }
        } catch { print("alternatives failed:", error) }

        // DictationTranscriber に言葉を教える
        do {
            for hints in [[], words] {
                for (i, phrase) in wanted {
                    let transcriber = DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation)
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
                    let analyzer = SpeechAnalyzer(modules: [transcriber])
                    if !hints.isEmpty {
                        let context = AnalysisContext()
                        context.contextualStrings[.general] = hints
                        try await analyzer.setContext(context)
                    }
                    let collector = Task<[String], Error> {
                        var list: [String] = []
                        for try await result in transcriber.results { list.append(String(result.text.characters)) }
                        return list
                    }
                    let file = try AVAudioFile(forReading: folder.appendingPathComponent(String(format: "%03d.aiff", i)))
                    if let last = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: last) }
                    print("dictation", hints.isEmpty ? "(no words):" : "(with words):", phrase, "→", try await collector.value.joined(separator: " ## "))
                }
            }
        } catch { print("dictation failed:", error) }

        // 同じ言葉を SpeechTranscriber に教えたら変わるか
        do {
            for hints in [[], words] {
                for (i, phrase) in wanted where phrase.contains("ミナモ") {
                    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
                    let analyzer = SpeechAnalyzer(modules: [transcriber])
                    if !hints.isEmpty {
                        let context = AnalysisContext()
                        context.contextualStrings[.general] = hints
                        try await analyzer.setContext(context)
                    }
                    let collector = Task<[String], Error> {
                        var list: [String] = []
                        for try await result in transcriber.results { list.append(String(result.text.characters)) }
                        return list
                    }
                    let file = try AVAudioFile(forReading: folder.appendingPathComponent(String(format: "%03d.aiff", i)))
                    if let last = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: last) }
                    print("transcriber", hints.isEmpty ? "(no words):" : "(with words):", phrase, "→", try await collector.value.joined(separator: " ## "))
                }
            }
        } catch { print("transcriber with words failed:", error) }
    }
}
