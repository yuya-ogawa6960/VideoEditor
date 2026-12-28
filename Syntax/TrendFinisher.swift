import Foundation

// =====================================================================
// 「流行りの作り方」の仕上げ(TrendStyle)。おまかせ編集の組み立てと話の整理が済んだ作品に、
// 字幕の見た目・色・曲の音量・泡の音・最初の文字を入れる。
//   - 自分で付けたもの(色を変えてあるクリップ・自分で選んだ曲の音量・ほかの文字)は変えない
//   - 字幕が無ければ、話した言葉を iPhone の中だけで文字にする(どこにも送らず、ポイントも使わない)。
//     作れなくても動画はそのまま出し、理由を一言だけ伝える
// =====================================================================

enum TrendFinisher {

    struct Finished {
        var snapshot: ProjectSnapshot
        /// 足したもの(作り方を選んでいなければ nil)
        var added: AutoEditReport.Additions? = nil
    }

    /// colors: 色を変えてよいか(「スタイルに合った色味」を切っていたら false)。pickedMusic: いま、曲をアプリが選んで付けたか。
    /// addsBed: 泡の音を足すか(できあがったあとの直しでは、いまの作品のままにする)。
    /// board: スケボー・スノボで、技を並べて作ったときのこと。close: 人が大きく写っているクリップ(BoardFinisher.closeShots)
    static func finish(_ input: ProjectSnapshot, pick: TrendPick, colors: Bool, pickedMusic: Bool, addsBed: Bool = true,
                       board: BoardCut? = nil, close: Set<UUID> = []) -> Finished {
        guard let style = pick.style else { return Finished(snapshot: input) }
        var result = input
        var added = AutoEditReport.Additions(style: style.rawValue)
        if pick.captions, !result.subtitles.isEmpty {
            result.subtitleStyle = style.captionStyle(from: result.subtitleStyle)
            result.canvas.burnInSubtitles = true
        }
        if colors {
            for i in result.clips.indices where result.clips[i].filter.isIdentity {
                result.clips[i].filter.adjustments = style.color
            }
        }
        if pickedMusic, result.audio.bgmURL != nil {
            // 会場の音楽が入っている素材は、撮ったときの音を小さくしてあるので、曲は大きめにする
            result.audio.bgmVolume = board?.isLoud == true ? max(0.8, style.musicVolume) : style.musicVolume
        }
        if let board { BoardFinisher.finish(&result, cut: board, close: close, added: &added) }
        // もう泡の音を流していれば(自分で決めた音量かもしれないので)、そのまま使う
        if addsBed, result.audio.bed == nil, let bed = style.bed {
            result.audio.bed = bed
            added.bed = true
        }
        if var opening = style.openingText(pick.title, total: CompositionBuilder.totalDuration(for: result)) {
            opening.text = TextRenderer.brokenBetweenWords(opening, canvasSize: CompositionBuilder.renderSize(for: result, purpose: .preview))
            result.textClips.append(opening)
            result.textClips.sort { $0.start < $1.start }
            added.opening = opening.id
            added.openingMark = VM4Baseline.mark(opening)
        }
        return Finished(snapshot: result, added: added)
    }

    /// いまの作品から続けて作ったとき(作り方を選んでいない・手直しを守る直し・クリップ 1 つの編集)も、前の回に出した「最初の文字」は
    /// 最初に出す(始まりの場面が切られると消え、場面が動くと途中に出ていた)。自分で直した・動かした文字は、組み立てにまかせる
    static func keepingOpening(_ added: AutoEditReport.Additions?, of old: ProjectSnapshot, in input: ProjectSnapshot) -> ProjectSnapshot {
        guard let opening = added?.untouchedOpening(in: old), abs(opening.start - TrendStyle.openingStart) < 0.05 else { return input }
        var result = input
        result.textClips.removeAll { $0.id == opening.id }
        let room = CompositionBuilder.totalDuration(for: input) - opening.start
        guard room > 0.6 else { return result }
        var item = opening
        item.duration = min(opening.duration, room)
        result.textClips.append(item)
        result.textClips.sort { $0.start < $1.start }
        return result
    }

    /// 始まりに出すタイトルは、始まりの場面を切っても、始まりに出す(場面と一緒に消えたり、短くなったりしていた)
    static func keepingOpeningCards(of old: ProjectSnapshot, in input: ProjectSnapshot) -> ProjectSnapshot {
        let cards = old.titleCards.filter { $0.start < 0.05 }
        let total = CompositionBuilder.totalDuration(for: input)
        guard !cards.isEmpty, total > 0.6 else { return input }
        var result = input
        let ids = Set(cards.map(\.id))
        result.titleCards.removeAll { ids.contains($0.id) }
        result.titleCards = cards.map { card in
            var shown = card
            shown.start = 0
            shown.duration = min(card.duration, total)
            return shown
        } + result.titleCards
        return result
    }

    // MARK: - 前に作った作品から、別の作り方で作り直す

    /// いま付いている曲が、アプリが選んだもの 1 曲だけか
    private static func hasOnlyPickedSong(_ snapshot: ProjectSnapshot, _ added: AutoEditReport.Additions?) -> Bool {
        guard let song = snapshot.audio.bgmURL?.lastPathComponent, song == added?.song else { return false }
        return !snapshot.narration.contains { $0.isMusic }
    }

    /// 前の回に足したもの(最初の文字・選んだ曲・泡の音・色・曲の下で小さくした音)だけを外す。手で付けたものは残す。
    /// next: このあと仕上げる作り方(次も泡の音を流すなら、自分で決めた音量のまま使う)。
    /// keepsEditedOpening: 自分で直した「最初の文字」を残すか
    static func removing(_ added: AutoEditReport.Additions?, from input: ProjectSnapshot,
                         next: TrendStyle? = nil, keepsEditedOpening: Bool = false) -> ProjectSnapshot {
        guard let added else { return input }
        var result = input
        if let opening = added.opening, !keepsEditedOpening || added.untouchedOpening(in: input) != nil {
            result.textClips.removeAll { $0.id == opening }
        }
        if hasOnlyPickedSong(input, added) {
            result.audio.bgmURL = nil
            result.audio.bgmName = nil
            result.audio.bgmSourceStart = 0
            result.audio.bgmVolume = AudioSettings().bgmVolume
            result.markers.removeAll { $0.fromBGM }
        }
        let last = TrendStyle(stored: added.style)
        if added.bed == true, next?.bed == nil || result.audio.bed == last?.bed { result.audio.bed = nil }
        if let effects = added.effects { result.videoEffects.removeAll { effects.contains($0.id) } }
        if let grain = added.grain, result.documentary.filmGrain == grain { result.documentary.filmGrain = 0 }
        if let vignette = added.vignette, result.documentary.vignette == vignette { result.documentary.vignette = 0 }
        for i in result.clips.indices {
            result.clips[i].audio.undoLowering()
            result.clips[i].audio.leadsMusic = false
            if added.cleaned == true, result.clips[i].audio.effects.cleanup == BoardFinisher.wind { result.clips[i].audio.effects.clean(nil) }
            guard let color = last?.color, result.clips[i].filter.adjustments == color else { continue }
            var plain = result.clips[i].filter
            plain.adjustments = ColorAdjustments()
            // ほかの加工(フィルター・LUT など)を自分で足してあれば、色も自分で決めたものとして残す
            if plain.isIdentity { result.clips[i].filter = plain }
        }
        return result
    }

    /// いまのクリップが全部、前に作る前の作品の素材から来ているか(あとから足した素材があれば、元の作品には戻さない)
    static func canRestart(from original: ProjectSnapshot, present: [Clip]) -> Bool {
        let known = Set(original.clips.map { ClipOrigin.key($0) })
        return !original.clips.isEmpty && present.allSatisfy { known.contains(ClipOrigin.key($0)) }
    }

    /// 作り直す元の作品。画面の形・案件の約束と、音(自分で選んだ曲・自分で足した泡の音・自分で決めた音量)はいまのものを使う。
    /// 元の作品の音には戻さない(自分で外した曲が、また付いてしまう)。前の回に足したもの(added)は外して、曲も次の作り方(next)に合わせて選び直す
    static func restart(from original: ProjectSnapshot, present: ProjectSnapshot, added: AutoEditReport.Additions?,
                        next: TrendStyle? = nil) -> ProjectSnapshot {
        var base = removing(added, from: EditMusic.copyTracks(from: present, into: original), next: next)
        base.canvas = present.canvas
        base.sponsorBrief = present.sponsorBrief
        // 手で変えた字幕の見た目は残す(前の作り方が付けたままの見た目は、元に戻す)
        if TrendStyle(stored: added?.style)?.captionStyle(from: present.subtitleStyle) != present.subtitleStyle {
            base.subtitleStyle = present.subtitleStyle
        }
        base.autoEditReport = nil
        return base
    }

    // MARK: - 字幕

    /// 作り方の「字幕」で何をするか
    enum CaptionWork {
        /// 話した言葉から作る
        case make
        /// もう付いている字幕の見た目をそろえる
        case align
        /// できない(声の入った素材が無い・日本語でも英語でもない)ので、選ばせない
        case hidden

        @MainActor
        init(_ snapshot: ProjectSnapshot) {
            let hasVoice = snapshot.clips.contains { $0.hasAudio && !$0.isMuted && !$0.isStill } || TrendFinisher.hasNarration(snapshot)
            if !snapshot.subtitles.isEmpty {
                self = .align
            } else {
                self = hasVoice && SpokenReader.likelyLanguage(captions: []) != nil ? .make : .hidden
            }
        }
    }

    /// 録音した声・読み上げが入っているか(効果音と曲は数えない)
    private static func hasNarration(_ snapshot: ProjectSnapshot) -> Bool {
        snapshot.narration.contains {
            !$0.isMusic && $0.soundRecipeID == nil && !SoundEffectLibrary.isGenerated($0.url) && $0.volume > 0.01 && $0.duration >= 1
        }
    }

    /// 字幕を作れなかった理由
    enum CaptionTrouble: Equatable {
        /// 話し声が無い
        case silent
        /// 「音声認識」が許可されていない
        case permission
        /// この端末・話す言語では読めない
        case unsupported
        /// 読むためのデータのダウンロードが間に合わなかった
        case preparing
        /// 読めなかった
        case failed
        /// 一部だけ読めた
        case partial

        /// 端末が言葉を読めない状態だったか(言い直しを調べられなかったのと同じ理由)
        var isAboutReading: Bool { self == .permission || self == .unsupported || self == .preparing }

        var text: String {
            switch self {
            case .silent: return String(localized: "話し声が見つからなかったので、字幕は付けていません")
            case .permission:
                return String(localized: "音声認識が許可されていないため、字幕を付けていません。設定アプリの Video Mania で「音声認識」をオンにすると、次から付けられます")
            case .unsupported: return String(localized: "この端末では話した言葉を文字にできないため、字幕は付けていません")
            case .preparing:
                return String(localized: "音声認識のデータをダウンロードしているため、今回は字幕を付けていません。終わったあとに作り直すと付けられます")
            case .failed: return String(localized: "話した言葉を文字にできなかったため、字幕は付けていません。「字幕」から作り直せます")
            case .partial: return String(localized: "文字にできなかった所があります。字幕を確かめてください")
            }
        }

        /// 会話に出す短い文
        var shortText: String {
            switch self {
            case .silent: return String(localized: "話し声がないので、字幕は付けていません。")
            case .permission: return String(localized: "音声認識がオフなので、字幕は付けていません。")
            case .unsupported: return String(localized: "この端末では、字幕を付けられません。")
            case .preparing: return String(localized: "音声認識の準備中です。あとでもう一度頼んでください。")
            case .failed: return String(localized: "話を聞き取れませんでした。")
            case .partial: return String(localized: "聞き取れない所がありました。字幕を確かめてください。")
            }
        }
    }

    struct Captions {
        var cues: [SubtitleCue] = []
        var trouble: CaptionTrouble? = nil
    }

    /// できあがりで人が話しているクリップ(話し声の合計が minimum 秒に満たなければ空)
    static func talkingClips(in snapshot: ProjectSnapshot, voice: SpeechGuard, minimum: Double = 1) -> Set<UUID> {
        var result = Set<UUID>()
        var seconds = 0.0
        for (index, clip) in snapshot.clips.enumerated()
        where clip.hasAudio && !clip.isMuted && !clip.isStill && !clip.isReversed && clip.audio.volume > 0.01 {
            let length = clip.trimmedDuration
            let spoken = voice.speechCoverage(start: clip.startTime, end: clip.endTime, clip: index) * length
            guard spoken >= 0.4, spoken >= length * 0.2 else { continue }
            seconds += spoken
            result.insert(clip.id)
        }
        return seconds >= minimum ? result : []
    }

    /// 字幕の付いた動画の、まだ字幕の無い場面(before があれば、そのあとに足した場面だけ)。字幕の無い動画なら空
    static func uncaptioned(in snapshot: ProjectSnapshot, since before: ProjectSnapshot? = nil) -> Set<UUID> {
        guard !(before ?? snapshot).subtitles.isEmpty else { return [] }
        let known = Set(before?.clips.map(\.id) ?? [])
        var result = Set<UUID>()
        for (clip, place) in zip(snapshot.clips, CompositionBuilder.timelineLayout(for: snapshot)) where !known.contains(clip.id) {
            if !hasCaption(snapshot, from: place.start, to: place.end) { result.insert(clip.id) }
        }
        return result
    }

    private static func hasCaption(_ snapshot: ProjectSnapshot, from: Double, to: Double) -> Bool {
        snapshot.subtitles.contains { $0.start < to - 0.1 && $0.end > from + 0.1 }
    }

    /// 話している場面の、だいたい全部に字幕が付いているか。自分で 1〜2 行だけ書いた字幕なら false
    static func isCaptioned(_ snapshot: ProjectSnapshot, talking: Set<UUID>) -> Bool {
        let places = zip(snapshot.clips, CompositionBuilder.timelineLayout(for: snapshot)).filter { talking.contains($0.0.id) }
        let captioned = places.filter { hasCaption(snapshot, from: $0.1.start, to: $0.1.end) }
        return !places.isEmpty && Double(captioned.count) >= Double(places.count) * 0.6
    }

    /// 話した言葉を iPhone の中で文字にして、できあがりの時刻の字幕にする。投げるのは、途中で中止したときの CancellationError だけ。
    /// only: この場面だけ(followsRest なら、ほかの話している場面に字幕が付いているときだけ作る)。
    /// canRead: 話している言語を読めるか(読めなければ、話している場面があったときだけ、そう返す)。started: 準備が済んで、文字にし始めるとき
    @MainActor
    static func captions(for snapshot: ProjectSnapshot, reader: SpokenReader, scopes: CaptionScopes,
                         only: Set<UUID>? = nil, followsRest: Bool = false, canRead: Bool = true,
                         started: () -> Void, progress: @escaping (Double) -> Void) async throws -> Captions {
        var talking: Set<UUID>
        if let only {
            // 長い動画では時間がかかるので、その場面だけを調べる
            var part = snapshot
            part.clips = snapshot.clips.filter { only.contains($0.id) }
            part.subtitles = []
            try await HighlightAnalyzer.ensureVoiceRuns(snapshot: part, progress: nil)
            talking = talkingClips(in: part, voice: SpeechGuard(snapshot: part, pad: 0), minimum: 0)
            guard !talking.isEmpty else { return Captions(trouble: .silent) }
            // ほとんどの場面に字幕があれば、それで十分。無ければ、話している場面だけで見る
            let rest = Set(snapshot.clips.map(\.id)).subtracting(only)
            if followsRest, !isCaptioned(snapshot, talking: rest) {
                try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot, progress: nil)
                let spoken = talkingClips(in: snapshot, voice: SpeechGuard(snapshot: snapshot, pad: 0))
                guard isCaptioned(snapshot, talking: spoken.subtracting(only)) else { return Captions(trouble: .silent) }
            }
        } else {
            try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot, progress: nil)
            talking = talkingClips(in: snapshot, voice: SpeechGuard(snapshot: snapshot, pad: 0))
        }
        let readsNarration = only == nil && hasNarration(snapshot)
        guard !talking.isEmpty || readsNarration else { return Captions(trouble: .silent) }
        guard canRead else { return Captions(trouble: .unsupported) }
        guard let language = try await reader.languageForCaptions() else {
            switch reader.trouble {
            case .permission: return Captions(trouble: .permission)
            case .preparing: return Captions(trouble: .preparing)
            default: return Captions(trouble: .unsupported)
            }
        }
        started()
        let service = TranscriptionService(seriesLocal: true)
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                progress(service.progress)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { ticker.cancel() }
        do {
            // ナレーションがあれば全体から、無ければ話しているクリップだけから作る(話していない所の雑音を文字にしない)
            let cues = try await service.transcribe(snapshot: snapshot, language: language, scopes: scopes,
                                                    clipIDs: readsNarration ? nil : talking)
            try Task.checkCancellation()
            let ready = SubtitleWordTiming.fillingMissing(VM2LineMemory.apply(cues))
            guard !ready.isEmpty else { return Captions(trouble: service.lastUnfinishedRanges.isEmpty ? .silent : .failed) }
            return Captions(cues: ready, trouble: service.lastUnfinishedRanges.isEmpty ? nil : .partial)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return Captions(trouble: .failed)
        }
    }
}
