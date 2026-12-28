import Foundation
import NaturalLanguage
import Speech

// =====================================================================
// おまかせ編集で、話した言葉を文字にする(言い直し・言いよどみを探すため。見つけるのは SpokenTidy)。
//
//   - 端末の中だけで読む(TranscriptionService.spokenWords)。音声も言葉もどこにも送らず、ポイントも使わない
//   - 前に Apple の文字起こしで読んだ記録が残っていれば、それを使う。クラウド・Whisper の記録は使わない
//     (「えー」や繰り返しを書かないことが多く、言葉の時刻も粗いため)
//   - 音声認識の許可は、話のクリップが見つかり、字幕も無いときだけ求める。断られていれば読まない
//   - 待つ長さには上限がある。間に合わなければ、読めた所までで探す
//   - 読めなくても、動画は音の間だけを見て今までどおり作る(理由は trouble。結果の画面に一言だけ出す)
// =====================================================================

@MainActor
final class SpokenReader {

    /// 言い直しを(全部は)調べられなかった理由
    enum Trouble {
        /// この端末・話す言語では読めない
        case unsupported
        /// 「音声認識」が許可されていない
        case permission
        /// 読むためのデータのダウンロードが間に合わなかった
        case preparing
        /// 読んでいる途中で失敗した
        case failed
        /// 時間内に読み終わらなかった
        case partial
    }

    /// 読んだ言葉(素材 url の lower〜upper 秒)
    private struct Reading {
        var url: URL
        var language: TranscriptionLanguage
        var lower: Double
        var upper: Double
        var words: [TimedToken] = []
        /// 途中に読めなかった所があるか
        var hasHole = false
    }

    private enum Stage {
        case unasked, allowed
        /// もう読まない(許可が無い・時間切れなど。読めた分は使う)
        case stopped
    }

    private enum Outcome {
        case finished, failed
    }

    /// 裏の仕事の結果を、待っている側に渡す入れ物
    @MainActor
    private final class Box<Value> {
        var value: Value?
    }

    /// 1 回のおまかせ編集で、読むのを待つ長さの合計の上限(秒)
    private static let longestRead = 300.0
    /// データのダウンロードを待つ上限(秒)。過ぎても裏で続き、次に作るときに使える
    private static let longestDownload = 90.0
    /// 許可の確認に答えるのを待つ上限(秒)
    private static let longestQuestion = 120.0

    private let originals: [Clip]
    private let options: SpokenTidy.Options
    /// 言語を選んでいないクリップの、話している言語(日本語・英語のどちらでもなさそうなら nil)
    private let language: TranscriptionLanguage?
    private let hasCaptions: Bool
    /// 進み具合の見出しを替える(nil で元に戻す)
    private let setTitle: (String?) -> Void

    private let service = TranscriptionService(seriesLocal: true)
    private var readings: [Reading] = []
    /// いま読んでいる分(読む範囲の番号ごと)
    private var inProgress: [Int: Reading] = [:]
    private var stage = Stage.unasked
    private var ready: [TranscriptionLanguage: Bool] = [:]
    private var secondsRead = 0.0

    private(set) var trouble: Trouble?
    /// どの話を残すかを決める前に見つけた所(元のクリップの ID ごと。plan(in:progress:) で決まる)
    private(set) var planned: [UUID: [SpokenTidy.Drop]] = [:]

    /// originals: 作る前のクリップ。captions: 作る前の字幕(話している言語を決めるのにも使う)
    init(originals: [Clip], captions: [SubtitleCue], options: SpokenTidy.Options,
         language: TranscriptionLanguage? = nil, setTitle: @escaping (String?) -> Void = { _ in }) {
        self.originals = originals
        self.options = options
        self.language = language ?? Self.likelyLanguage(captions: captions)
        self.setTitle = setTitle
        hasCaptions = captions.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 結果の画面に出す一言(言い直しを調べられなかった・一部しか調べていないとき)。
    /// 字幕があるときは字幕の言葉でも探しているので出さない
    var troubleText: String? {
        guard !hasCaptions, let trouble else { return nil }
        switch trouble {
        case .unsupported:
            return String(localized: "この端末では話した言葉を文字にできないため、言い直しや言いよどみは調べていません")
        case .permission:
            return String(localized: "言い直しや言いよどみは調べていません。設定アプリの Video Mania で「音声認識」をオンにすると、次から調べます")
        case .preparing:
            return String(localized: "音声認識のデータをダウンロードしているため、今回は言い直しや言いよどみを調べていません。終わったあとに作り直すと調べます")
        case .failed:
            return String(localized: "話した言葉を文字にできなかった所があるため、言い直しや言いよどみは一部しか調べていません")
        case .partial:
            return String(localized: "時間内に話を読み終わらなかったため、言い直しや言いよどみは一部しか調べていません")
        }
    }

    // MARK: - 見つける

    /// どの話を残すかを決める前に呼ぶ(AutoEditor.build の readSpoken)。見つけた所を planned に覚えておく
    func plan(in clips: [Clip], progress: @escaping (Double) -> Void) async throws -> [UUID: [SpokenTidy.Drop]] {
        let found = try await drops(in: clips, progress: progress)
        planned = found
        return found
    }

    /// 組み立てたあとに呼ぶ(話の整理 TalkCleanup.plan の spoken)。残す話を決めるときに言い直しを外した切れ端は済んでいるので、
    /// それ以外の、話が中心の切れ端(声が share 以上)を調べる
    func dropsForCleanup(in clips: [Clip], share: Double,
                         progress: @escaping (Double) -> Void) async throws -> [UUID: [SpokenTidy.Drop]] {
        let rest = clips.filter { !AutoEditor.isTalkPlanned($0) && TalkCleanup.isMostlyTalk($0, share: share) }
        return try await drops(in: rest, progress: progress)
    }

    /// clips の話を文字にして、言い直し・言いよどみの所を見つける(クリップの ID → 元素材の秒)。
    /// 読めないときは見つからないだけで、エラーにはしない(投げるのは、途中で中止したときの CancellationError だけ)
    func drops(in clips: [Clip], progress: @escaping (Double) -> Void) async throws -> [UUID: [SpokenTidy.Drop]] {
        guard options.isEnabled else { return [:] }
        let talking = clips.filter {
            $0.hasAudio && !$0.isMuted && !$0.isStill && !$0.isReversed && HighlightAnalyzer.hasVoiceAnalysis(for: $0)
        }
        guard !talking.isEmpty else { return [:] }
        let unread = talking.filter { reading(for: $0) == nil }
        if !unread.isEmpty {
            defer { setTitle(nil) }
            try await read(unread, progress: progress)
        }
        progress(1)
        var result: [UUID: [SpokenTidy.Drop]] = [:]
        for clip in talking {
            guard let known = reading(for: clip) ?? partialReading(for: clip) else { continue }
            let words = known.words
            let quiet = HighlightAnalyzer.quietRuns(for: clip.id)
            let sound = HighlightAnalyzer.soundRuns(for: clip.id)
            let lower = max(clip.startTime, known.lower)
            let upper = min(clip.endTime, known.upper)
            let rules = options
            // 長い話では時間がかかるので、画面の外で探す
            let (found, islands) = await Task.detached(priority: .userInitiated) {
                (SpokenTidy.find(words: words, quiet: quiet, lower: lower, upper: upper, options: rules),
                 SpokenTidy.spokenIslands(words: words, quiet: quiet, sound: sound, lower: lower, upper: upper))
            }.value
            try Task.checkCancellation()
            // 言葉なのに声の区間から漏れていた短い音も、切り落とさないようにする
            HighlightAnalyzer.addSpoken(islands, for: clip.id)
            if !found.isEmpty { result[clip.id] = found }
        }
        return result
    }

    // MARK: - できあがりを聞き直す(SpokenCheck)

    /// 整理で詰める所(cuts)を詰めてつなげて聞いたとき、言い直しの前の回が残って聞こえる所(snapshot の出力の秒)。
    /// もう読んである言葉だけを使い、新しく読むことはしない
    func retakes(in snapshot: ProjectSnapshot, cuts: [(start: Double, end: Double)]) async throws -> [(start: Double, end: Double)] {
        guard options.retakes else { return [] }
        let parts = spokenParts(of: snapshot)
        let level = options.level
        let found = await Task.detached(priority: .userInitiated) {
            SpokenCheck.retakes(parts: parts, cuts: cuts, level: level)
        }.value
        try Task.checkCancellation()
        return found
    }

    /// 切ってよいか決めきれない所(整理まで済んだできあがり snapshot の出力の秒)。結果の画面で選んでもらう
    func doubts(in snapshot: ProjectSnapshot) async throws -> [SpokenCheck.Doubt] {
        guard options.retakes else { return [] }
        let parts = spokenParts(of: snapshot)
        let level = options.level
        let found = await Task.detached(priority: .userInitiated) { SpokenCheck.doubts(parts: parts, level: level) }.value
        try Task.checkCancellation()
        return found
    }

    /// できあがりの切れ端を、読んだ言葉と音のない所を付けて並べる
    private func spokenParts(of snapshot: ProjectSnapshot) -> [SpokenCheck.Part] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        var result: [SpokenCheck.Part] = []
        for (index, clip) in snapshot.clips.enumerated() where index < layout.count {
            let place = layout[index]
            var part = SpokenCheck.Part(start: place.start, end: place.end)
            // つなぎで重なる所の 2 倍までは切られずに残る(removeOutputRanges)
            if index > 0 { part.headRoom = 2 * max(0, layout[index - 1].end - place.start) }
            if index + 1 < layout.count { part.tailRoom = 2 * max(0, place.end - layout[index + 1].start) }
            if clip.hasAudio, !clip.isMuted, !clip.isStill, !clip.isReversed, HighlightAnalyzer.hasVoiceAnalysis(for: clip),
               let known = reading(for: clip) ?? partialReading(for: clip) {
                func moved(_ time: Double) -> Double {
                    place.start + ClipFXTimeline.outputOffset(sourceTime: min(max(time, clip.startTime), clip.endTime), clip: clip)
                }
                for word in known.words {
                    let middle = (word.start + word.end) / 2
                    guard middle >= clip.startTime, middle <= clip.endTime else { continue }
                    part.words.append(TimedToken(text: word.text, start: moved(word.start), end: moved(word.end)))
                }
                for range in HighlightAnalyzer.quietRuns(for: clip.id)
                where range.upperBound > clip.startTime && range.lowerBound < clip.endTime {
                    let start = moved(range.lowerBound)
                    part.quiet.append(start...max(start, moved(range.upperBound)))
                }
            }
            if let last = result.last {
                let previous = snapshot.clips[index - 1]
                result[index - 1].continues = !last.words.isEmpty && !part.words.isEmpty && part.headRoom <= 0.001
                    && ClipOrigin.key(previous) == ClipOrigin.key(clip) && clip.startTime >= previous.endTime - 0.05
            }
            result.append(part)
        }
        return result
    }

    // MARK: - AI に見せる言葉

    /// 字幕の無い素材で話している言葉を、行に分けて返す(クリップの id ごと。元素材上の秒)。読めなかったクリップは入らない。
    /// 利用者が「AI で作る」を押し、言葉の文字を送ることに同意したあとにだけ使う。
    /// 投げるのは、途中で中止したときの CancellationError だけ
    func lines(in snapshot: ProjectSnapshot, progress: @escaping (Double) -> Void) async throws -> [UUID: [SpokenLine]] {
        guard !hasCaptions else { return [:] }
        try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot, progress: nil)
        let ids = TrendFinisher.talkingClips(in: snapshot, voice: SpeechGuard(snapshot: snapshot, pad: 0))
        let talking = snapshot.clips.filter { ids.contains($0.id) }
        guard !talking.isEmpty else { return [:] }
        let unread = talking.filter { reading(for: $0) == nil }
        if !unread.isEmpty {
            defer { setTitle(nil) }
            try await read(unread, progress: progress)
        }
        progress(1)
        var result: [UUID: [SpokenLine]] = [:]
        for clip in talking {
            guard let known = reading(for: clip) ?? partialReading(for: clip) else { continue }
            let lines = Self.lines(from: known.words.filter {
                let middle = ($0.start + $0.end) / 2
                return middle >= clip.startTime && middle <= clip.endTime
            })
            if !lines.isEmpty { result[clip.id] = lines }
        }
        return result
    }

    /// 言葉を、間(0.7 秒)や文の終わりで区切って行にする(1 行は 40 文字ほどまで)
    nonisolated static func lines(from words: [TimedToken]) -> [SpokenLine] {
        var result: [SpokenLine] = []
        for word in words.sorted(by: { $0.start < $1.start }) {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.end >= word.start else { continue }
            if let last = result.last, word.start - last.end <= 0.7, last.text.count < 40,
               !"。.!?！？".contains(last.text.last ?? " ") {
                result[result.count - 1].text = SpokenTidy.joined([last.text, text])
                result[result.count - 1].end = max(last.end, word.end)
            } else {
                result.append(SpokenLine(start: word.start, end: word.end, text: text))
            }
        }
        return result
    }

    // MARK: - 話している言語

    private func spokenLanguage(of clip: Clip) -> TranscriptionLanguage? {
        clip.captionLanguage?.spoken ?? language
    }

    /// 話している言語の見当: 今ある字幕の言語 → 前に字幕を作ったときの言語 → 端末の言語
    /// (字幕の画面の最初の選び方と同じ。日本語・英語のどちらでもない端末では、当てずっぽうで読まない)
    static func likelyLanguage(captions: [SubtitleCue]) -> TranscriptionLanguage? {
        let texts = captions.map { $0.text }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !texts.isEmpty {
            let japanese = texts.filter { SubtitleRenderer.containsJapanese($0) }.count
            return japanese * 2 >= texts.count ? .japanese : .english
        }
        if let last = CaptionLanguage(rawValue: UserDefaults.standard.string(forKey: "captionEditor.lastCaptionLanguage") ?? "") {
            return last.spoken
        }
        let code = Locale.preferredLanguages.first ?? "ja"
        if code.hasPrefix("ja") { return .japanese }
        return code.hasPrefix("en") ? .english : nil
    }

    /// 付いている字幕の言語。日本語でも英語でもなさそうなら nil(ほかの言語の話を、日本語や英語として読まない)
    static func language(of captions: [SubtitleCue]) -> TranscriptionLanguage? {
        let texts = captions.map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !texts.isEmpty else { return nil }
        if texts.filter({ SubtitleRenderer.containsJapanese($0) }).count * 2 >= texts.count { return .japanese }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(texts.prefix(200).joined(separator: "\n"))
        return (recognizer.languageHypotheses(withMaximum: 3)[.english] ?? 0) >= 0.3 ? .english : nil
    }

    // MARK: - 読んだ言葉

    /// このクリップの範囲を全部読んである記録(この回に読んだもの → 前の文字起こしの記録)
    private func reading(for clip: Clip) -> Reading? {
        guard let language = spokenLanguage(of: clip) else { return nil }
        if let known = readings.first(where: {
            $0.url == clip.url && $0.language == language
                && $0.lower <= clip.startTime + 0.05 && $0.upper >= clip.endTime - 0.05
        }) { return known }
        // 前の記録は、読んだときの範囲ごとに残っている。クリップそのものと、切る前のクリップの範囲で探す
        let wider = originals.filter {
            $0.url == clip.url && $0.startTime <= clip.startTime + 0.05 && $0.endTime >= clip.endTime - 0.05
        }
        for candidate in [clip] + wider {
            for variant in Self.usableVariants {
                let key = TranscriptCache.key(engine: TranscriptionEngine.apple.rawValue, variant: variant,
                                              language: language, clip: candidate)
                guard let words = TranscriptCache.shared.tokens(for: key), !words.isEmpty else { continue }
                let reading = Reading(url: clip.url, language: language, lower: candidate.startTime,
                                      upper: candidate.endTime, words: words)
                readings.append(reading)
                return reading
            }
        }
        return nil
    }

    /// 使ってよい前の記録(先頭が、読んだものを残す名前)。iOS 25 までの字幕の読み取りは、間の前の言葉が抜けたり
    /// 時刻がずれたりすることがあるので、そうでないと確かめたものだけを使う
    private static var usableVariants: [String] {
        if #available(iOS 26.0, *) { return ["series-device", "apple"] + TranscriptionService.aroundVariants }
        return [TranscriptionService.sureVariant]
    }

    /// 途中まで読んだ記録のうち、このクリップといちばん長く重なるもの(1 秒以上)
    private func partialReading(for clip: Clip) -> Reading? {
        guard let language = spokenLanguage(of: clip) else { return nil }
        var best: Reading? = nil
        var longest = 1.0
        for reading in readings where reading.url == clip.url && reading.language == language {
            let shared = min(reading.upper, clip.endTime) - max(reading.lower, clip.startTime)
            if shared >= longest {
                best = reading
                longest = shared
            }
        }
        return best
    }

    // MARK: - 読む

    private func read(_ clips: [Clip], progress: @escaping (Double) -> Void) async throws {
        guard stage != .stopped else { return }
        let wanted = requests(for: clips)
        guard !wanted.isEmpty else {
            note(.unsupported)
            return
        }
        if stage == .unasked {
            let isAllowed = try await askPermission()
            stage = isAllowed ? .allowed : .stopped
            guard isAllowed else { return }
        }
        var usable: [TranscriptionService.SpokenRequest] = []
        for request in wanted {
            if try await isReady(request.language) { usable.append(request) }
            guard stage != .stopped else { return }
        }
        let batch = usable
        guard !batch.isEmpty else { return }

        var length = 0.0
        for request in batch { length += request.clip.trimmedDuration }
        let limit = min(Self.longestRead - secondsRead, 45 + length * 0.5)
        guard limit >= 10 else {
            stage = .stopped
            note(.partial)
            return
        }
        setTitle(String(localized: "話した言葉を文字にしています"))
        inProgress = [:]
        let speech = service
        let outcome = Box<Outcome>()
        let work = Task { @MainActor [weak self] in
            do {
                try await speech.spokenWords(in: batch) { index, words, upTo in
                    await self?.add(words, from: batch[index], index: index, upTo: upTo)
                }
                outcome.value = .finished
            } catch {
                outcome.value = .failed
            }
        }
        do {
            let isDone = try await wait(upTo: limit, until: { outcome.value != nil }, tick: { step in
                secondsRead += step
                progress(speech.progress)
            })
            if !isDone {
                speech.cancel()
                work.cancel()
                stage = .stopped
                note(.partial)
            } else if outcome.value == .failed {
                note(.failed)
            }
        } catch {
            // 作るのをやめた: 読むのも止める
            speech.cancel()
            work.cancel()
            stage = .stopped
            throw error
        }
        finishReading(batch)
    }

    /// 読む範囲。同じ素材の近い切れ端(間が 5 秒まで)は、まとめて 1 回で読む
    private func requests(for clips: [Clip]) -> [TranscriptionService.SpokenRequest] {
        var result: [TranscriptionService.SpokenRequest] = []
        for clip in clips {
            guard let language = spokenLanguage(of: clip) else { continue }
            let quiet = HighlightAnalyzer.quietRuns(for: clip.id)
            if let near = result.firstIndex(where: {
                $0.clip.url == clip.url && $0.language == language
                    && clip.startTime <= $0.clip.endTime + 5 && clip.endTime >= $0.clip.startTime - 5
            }) {
                result[near].clip.startTime = min(result[near].clip.startTime, clip.startTime)
                result[near].clip.endTime = max(result[near].clip.endTime, clip.endTime)
                result[near].quiet += quiet
            } else {
                result.append(TranscriptionService.SpokenRequest(clip: clip, language: language, quiet: quiet))
            }
        }
        return result
    }

    /// 1 つの部分を読み終えた
    private func add(_ words: [TimedToken]?, from request: TranscriptionService.SpokenRequest, index: Int, upTo: Double) {
        var known = inProgress[index] ?? Reading(url: request.clip.url, language: request.language,
                                                 lower: request.clip.startTime, upper: request.clip.startTime)
        known.upper = upTo
        if let words { known.words += words } else { known.hasHole = true }
        inProgress[index] = known
    }

    /// 読めた分を覚える。全部読めたものは、次に作り直すとき・字幕を作るときに読み直さないよう記録に残す
    private func finishReading(_ requests: [TranscriptionService.SpokenRequest]) {
        for (index, request) in requests.enumerated() {
            guard var known = inProgress[index] else { continue }
            // 0.3 秒に満たない残りは読まない(SpokenTidy.parts)ので、そこまでなら全部読めたとみなす
            let isWhole = known.upper >= request.clip.endTime - 0.31
            if isWhole { known.upper = request.clip.endTime }
            if known.hasHole {
                note(.failed)
            } else if isWhole, !known.words.isEmpty {
                let key = TranscriptCache.key(engine: TranscriptionEngine.apple.rawValue, variant: Self.usableVariants[0],
                                              language: request.language, clip: request.clip)
                TranscriptCache.shared.store(known.words, for: key)
            }
            readings.append(known)
        }
        inProgress = [:]
    }

    /// 音声認識の許可。まだ聞いていなければ聞く(字幕があるときは聞かない。字幕の言葉で探せるため)
    private func askPermission() async throws -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            break
        default:
            note(.permission)
            return false
        }
        guard !hasCaptions else { return false }
        setTitle(String(localized: "音声認識の許可を確かめています"))
        let speech = service
        let answer = Box<Bool>()
        Task { @MainActor in answer.value = await speech.requestAuthorization() }
        // 確認を出したまま置いてあっても、いつまでも待たない
        _ = try await wait(upTo: Self.longestQuestion, until: { answer.value != nil })
        if answer.value == true { return true }
        note(.permission)
        return false
    }

    /// 字幕を作る前に、話している言語を決め、許可を確かめて、読むためのデータを用意する。
    /// 読めなければ nil(理由は trouble)
    func languageForCaptions() async throws -> TranscriptionLanguage? {
        defer { setTitle(nil) }
        guard let language else {
            note(.unsupported)
            return nil
        }
        // ダウンロードが間に合わなかった・許可の確認に答えが無かったあとに、もう一度同じだけ待たせない
        if trouble == .preparing || trouble == .permission { return nil }
        guard try await askPermission(), try await isReady(language) else { return nil }
        return language
    }

    /// この言語を端末の中で読めるか(必要なら、読むためのデータをダウンロードする)
    private func isReady(_ language: TranscriptionLanguage) async throws -> Bool {
        if let known = ready[language] { return known }
        setTitle(String(localized: "話した言葉を文字にする準備をしています(初回は時間がかかります)"))
        let speech = service
        let answer = Box<Bool>()
        Task { @MainActor in answer.value = await speech.prepareSpokenWords(language: language) }
        guard try await wait(upTo: Self.longestDownload, until: { answer.value != nil }) else {
            stage = .stopped
            note(.preparing)
            return false
        }
        let isReady = answer.value == true
        ready[language] = isReady
        if !isReady { note(.unsupported) }
        return isReady
    }

    /// isDone になるまで待つ。limit 秒を過ぎたら、待つのをやめて false。
    /// 画面ロックなどでアプリが止まっている間は数えない(時計ではなく、動いている間の刻みで数える)
    private func wait(upTo limit: Double, until isDone: () -> Bool, tick: (Double) -> Void = { _ in }) async throws -> Bool {
        let step = 0.2
        var waited = 0.0
        while !isDone() {
            if waited >= limit { return false }
            try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            waited += step
            tick(step)
        }
        return true
    }

    private func note(_ new: Trouble) {
        if trouble == nil { trouble = new }
    }
}
