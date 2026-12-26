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

// MARK: - 字幕の無い素材で、依頼に合う発言を探す(編集の提案の候補)

extension SpokenReader {
    /// 「音声認識」がもう許可されているか(許可されていれば、押さなくても探し始める)
    nonisolated static var isAllowed: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }
    /// 「音声認識」が断られているか
    nonisolated static var isRefused: Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        return status == .denied || status == .restricted
    }

    /// 依頼に合う発言を探した結果
    struct Excerpts {
        /// 場面の配列の添字 → 依頼に合う発言
        var quotes: [Int: String] = [:]
        /// 最後まで探せなかった理由
        var trouble: Trouble? = nil

        /// もう一度押すと、続きを探せるか
        var canRetry: Bool { trouble == .permission || trouble == .preparing || trouble == .failed }

        /// 画面に出す一言(伝えることが無ければ nil)
        var notice: String? {
            switch trouble {
            case .permission:
                return String(localized: "設定アプリの Video Mania で「音声認識」をオンにすると、話した言葉から探せます。")
            case .preparing:
                return String(localized: "声を文字にするデータをダウンロードしています。少し待ってから、もう一度押してください。")
            case .failed:
                return String(localized: "声を文字にできない所があり、探しきれませんでした。もう一度探せます。")
            case .partial:
                return String(localized: "時間内に読み終わらなかったため、途中までの言葉から探しました。")
            case .unsupported:
                return String(localized: "この端末では話した言葉を文字にできないため、探せませんでした。残したい場面は、下の「必ず残す場面を選ぶ」から選べます。")
            case nil:
                return quotes.isEmpty
                    ? String(localized: "依頼に合う言葉は見つかりませんでした。残したい場面は、下の「必ず残す場面を選ぶ」から選べます。") : nil
            }
        }
    }

    /// 場面(scenes)の中から、依頼に合う発言を探す。画面に出すだけで、字幕・場面・依頼の文には書き込まない(どこにも送らない)。
    /// downloads: 声を文字にするデータが無ければダウンロードする(利用者が押して始めたときだけ)
    @MainActor
    static func proposalExcerpts(clips: [Clip], scenes: [AutoEditScene], request: String, downloads: Bool) async throws -> Excerpts {
        try Task.checkCancellation()
        let indices = Set(scenes.compactMap { scene -> Int? in
            let i = scene.clipIndex
            guard clips.indices.contains(i), clips[i].id == scene.clipID,
                  clips[i].hasAudio, !clips[i].isMuted, clips[i].audio.volume > 0.01, !clips[i].isStill, !clips[i].isReversed,
                  scene.start < scene.end, scene.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return i
        })
        // 探す言葉が無い依頼(「いい感じにまとめて」など)では、読まない
        guard !indices.isEmpty, !searchTerms(request).isEmpty else { return Excerpts() }
        let reader = SpokenReader(originals: clips, captions: [], options: .init())
        guard indices.contains(where: { reader.spokenLanguage(of: clips[$0]) != nil }) else { return Excerpts(trouble: .unsupported) }
        guard try await reader.askPermission() else { return Excerpts(trouble: .permission) }
        try Task.checkCancellation()
        reader.stage = .allowed

        // 既存の Apple の記録を優先。押されていないのにデータのダウンロードは始めない。
        var unread: [Clip] = []
        for index in indices.sorted() {
            try Task.checkCancellation()
            let clip = clips[index]
            guard reader.reading(for: clip) == nil, let language = reader.spokenLanguage(of: clip) else { continue }
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), !downloads {
                if reader.ready[language] == nil {
                    // 読み取りに使う属性も含めて確認。インストール待ちには進まない。
                    let answer = Box<Bool>()
                    let probe = Task { @MainActor in
                        let transcriber = SpeechTranscriber(locale: language.locale, transcriptionOptions: [],
                            reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
                        if case .installed = await AssetInventory.status(forModules: [transcriber]) {
                            answer.value = true
                        } else {
                            answer.value = false
                        }
                    }
                    defer { probe.cancel() }
                    _ = try await reader.wait(upTo: 5, until: { answer.value != nil })
                    reader.ready[language] = answer.value == true
                }
                guard reader.ready[language] == true else {
                    reader.note(.preparing)
                    continue
                }
            }
            #endif
            unread.append(clip)
        }
        try Task.checkCancellation()
        if !unread.isEmpty { try await reader.read(unread, progress: { _ in }) }

        // キャッシュ照合は場面ごとでなくクリップ単位。重い抽出には時刻と単語だけを渡す。
        var wordsByClip: [Int: [TimedToken]] = [:]
        for index in indices {
            try Task.checkCancellation()
            let clip = clips[index]
            if let found = reader.reading(for: clip) ?? reader.partialReading(for: clip) {
                wordsByClip[index] = found.words
            }
        }
        var ranges: [ProposalRange] = []
        for (i, scene) in scenes.enumerated() where wordsByClip[scene.clipIndex] != nil {
            let clip = clips[scene.clipIndex]
            guard clip.id == scene.clipID, scene.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let start = max(scene.start, clip.startTime)
            let end = min(scene.end, clip.endTime)
            if end > start { ranges.append((i, scene.clipIndex, start, end)) }
        }
        guard !ranges.isEmpty else { return Excerpts(trouble: reader.trouble) }
        let job = Task.detached(priority: .userInitiated) { [wordsByClip, ranges, count = scenes.count] in
            try Self.rankExcerpts(wordsByClip, ranges: ranges, count: count, request: request)
        }
        let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
        try Task.checkCancellation()
        return Excerpts(quotes: result, trouble: reader.trouble)
    }

    private typealias ProposalRange = (index: Int, clip: Int, start: Double, end: Double)

    nonisolated private static func rankExcerpts(_ wordsByClip: [Int: [TimedToken]], ranges: [ProposalRange],
                                                 count: Int, request: String) throws -> [Int: String] {
        try Task.checkCancellation()
        let terms = searchTerms(request)
        guard !terms.isEmpty else { return [:] }

        var candidates: [(index: Int, quote: String, key: String, hits: Int)] = []
        for (i, clip, start, end) in ranges {
            try Task.checkCancellation()
            guard let found = wordsByClip[clip] else { continue }
            // 境目を跨った単語や長い間をつないで別の発言にしない。
            let words = found.filter { $0.start >= start && $0.end <= end && $0.end > $0.start }
                .sorted { $0.start < $1.start }
            var quote = ""
            var previous = start
            func record() {
                let key = SpokenTidy.normalized(quote)
                guard key.count >= 2, !["えー", "えっと", "あのー", "うーん", "um", "uh"].contains(key) else { return }
                let hits = terms.filter { key.contains($0) }.count
                if hits > 0 { candidates.append((i, quote, key, hits)) }
            }
            for word in words {
                let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let joined = SpokenTidy.joined([quote, text])
                if word.start - previous > 0.8 || joined.count > 50 {
                    record()
                    quote = String(text.prefix(50))
                } else {
                    quote = joined
                }
                previous = word.end
            }
            record()
        }

        // よく合うものから。素材全体を 5 つに分けて、まず 1 つずつ。同じ発言は 1 回だけ
        let ranked = candidates.sorted {
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            let left = min(24, $0.key.count), right = min(24, $1.key.count)
            return left != right ? left > right : $0.index < $1.index
        }
        var selected: [Int: String] = [:]
        var keys = Set<String>()
        var sections = Set<Int>()
        for spread in [true, false] {
            for item in ranked {
                let section = item.index * 5 / count
                guard selected[item.index] == nil, !keys.contains(item.key),
                      !spread || !sections.contains(section) else { continue }
                selected[item.index] = item.quote
                keys.insert(item.key)
                sections.insert(section)
                if selected.count == 5 { return selected }
            }
        }
        return selected
    }

    /// 依頼の文から、発言の中で探す言葉を取り出す。「ラーメン食べるところ」→「ラーメン」「食」
    /// (「食べる」「食べて」「食べた」のどれでも見つかるよう、動きを表す言葉は送りがなを外す)
    nonisolated static func searchTerms(_ request: String) -> Set<String> {
        let order = String(request.prefix(500))
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = order
        var terms = Set<String>()
        for range in tokenizer.tokens(for: order.startIndex..<order.endIndex) {
            let word = SpokenTidy.normalized(String(order[range]))
            guard !unhelpful.contains(word) else { continue }
            let stem = String(word.prefix { $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } })
            if !stem.isEmpty, stem.count < word.count, !vagueKanji.contains(stem) {
                terms.insert(stem)
            } else if word.count >= 2 {
                terms.insert(word)
            }
        }
        return terms
    }

    /// 依頼によく出るが、場面を選ぶ手がかりにならない言葉
    nonisolated private static let unhelpful: Set<String> = [
        "やつ", "ところ", "とこ", "場面", "シーン", "動画", "映像", "編集", "お願い", "して", "した", "する", "です", "ます", "ください",
        "残し", "残す", "残して", "切って", "切る", "短く", "長く", "まとめ", "まとめて", "まとめる", "見どころ", "見やすく", "いい", "感じ",
        "全部", "だけ", "から", "まで", "こと", "もの", "それ", "これ", "あの", "その", "この", "って", "という", "ような", "みたいな", "ほしい",
        "the", "this", "that", "video", "clip", "please", "edit", "keep", "make", "with", "from", "and", "for", "my", "of", "to", "in", "on", "it",
        "is", "a", "an", "me", "part", "parts", "scene", "scenes", "short", "best"
    ]
    /// 1 文字だけでは何にでも当てはまる漢字
    nonisolated private static let vagueKanji: Set<String> = [
        "見", "行", "来", "出", "入", "言", "思", "切", "残", "使", "作", "撮", "良", "大", "小", "多", "少", "長", "短", "早", "速", "明", "暗",
        "上", "下", "中", "前", "後", "今", "何", "人", "日", "時", "分", "間", "開", "始", "終", "続", "変", "直", "選", "付", "取", "合", "新"
    ]
}
