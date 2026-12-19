import Foundation

// =====================================================================
// 案件チェック: 企業から頼まれた動画(PR・案件)の約束を、書き出す前に確かめる。
//   長さ・言う約束の言葉・使わない言葉・PR の表示 の 4 つ。すべて端末の中だけで調べる(ポイントは使わない)。
//   - 言葉は、字幕と画面の文字(テキスト・テロップ・タイトル)から探す。字幕が無いときは「確かめられない」と出す
//     (話していても字幕に無い言葉はわからないので、「ある」とも「無い」とも言わない)
//   - 法律やサービスの決まりを満たすことを保証するものではない(画面にもそう書く)
// 約束(SponsorBrief)は作品と一緒に保存する。おまかせ編集では、言う約束の言葉がある所を必ず残す(keeps)。
// =====================================================================

struct SponsorBrief: Codable, Equatable {
    /// 企業・商品の名前(メモ)
    var name = ""
    /// 長さの約束(秒)。nil = 決まりなし
    var minSeconds: Double? = nil
    var maxSeconds: Double? = nil
    /// 言う(または画面に出す)約束の言葉
    var mustSay: [String] = []
    enum Delivery: String, Codable, CaseIterable {
        case either, voice, screen
        var label: String {
            switch self {
                case .either: return String(localized: "どちらでもよい")
                case .voice: return String(localized: "声で言う")
                case .screen: return String(localized: "画面に出す")
            }
        }
    }
    var delivery: [String: Delivery]? = nil

    func mode(_ word: String) -> Delivery {
        delivery?[word] ?? .either
    }
    /// 使わない約束の言葉
    var avoid: [String] = []
    /// PR の表示がいるか
    var needsPRLabel = true
    var workNotes: [String]? = nil
    var minMentions: [String:Int]? = nil
    var openingPR: Double? = nil
    var changesMade: [String]? = nil
    /// 修正依頼のうち、自動では反映せずに残した行(書き出し前の再チェックで「目で確認」に出す。RevisionRecheck.swift)
    var pendingRevisions: [String]? = nil

    /// 1 行に 1 つの文章 → 言葉の一覧(「、」「,」でも分ける)
    static func words(from text: String) -> [String] {
        var result: [String] = []
        for part in text.components(separatedBy: CharacterSet(charactersIn: "\n、,，")) {
            let word = String(part.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            if !word.isEmpty, !result.contains(word), result.count < 20 { result.append(word) }
        }
        return result
    }
}

struct SponsorCheckItem: Identifiable, Equatable {
    enum Status: Equatable { case pass, fail, unknown }
    enum Kind: Equatable { case length, mustSay, avoid, label }

    var id: String
    var kind: Kind
    var status: Status
    var title: String
    var detail: String
    /// 見つかった所(出力の秒)。押すとそこへ移る
    var time: Double? = nil
}

enum SponsorCheck {
    /// PR の表示とみなす言葉
    static let labelWords = ["PR", "広告", "プロモーション", "タイアップ", "宣伝", "ad", "sponsored", "paid partnership",
                             "publicidad", "publicidade", "publi", "patrocinado"]
    /// PR の表示が、読めるだけの長さ出ているとみなす秒
    static let labelSeconds = 3.0

    static func run(_ brief: SponsorBrief, snapshot: ProjectSnapshot) -> [SponsorCheckItem] {
        var items: [SponsorCheckItem] = []
        let length = CompositionBuilder.playbackDuration(for: snapshot)
        if brief.minSeconds != nil || brief.maxSeconds != nil {
            let tooShort = brief.minSeconds.map { length < $0 - 0.05 } ?? false
            let tooLong = brief.maxSeconds.map { length > $0 + 0.05 } ?? false
            let now = seconds(length)
            let detail: String
            if tooShort {
                detail = String(localized: "いま \(now)。約束より短いです")
            } else if tooLong {
                detail = String(localized: "いま \(now)。約束より長いです")
            } else {
                detail = String(localized: "いま \(now)")
            }
            items.append(SponsorCheckItem(id: "length", kind: .length, status: tooShort || tooLong ? .fail : .pass,
                                          title: lengthTitle(brief), detail: detail))
        }

        let speech = SearchText(captions(snapshot))
        let signs = screenTexts(snapshot)
        let screen = (signs + visibleCaptions(snapshot)).sorted { $0.start < $1.start }
        let hasCaptions = !speech.isEmpty
        // 音があるのに字幕が 1 つも無い所があると、「無い」とは言い切れない
        let coversAll = hasCaptions && !hasUncaptionedSound(snapshot)
        let partly = String(localized: "見つかりませんが、字幕の無い所は確かめられません")
        for word in brief.mustSay {
            let spoken = speech.firstMatch(of: word)?.time
            let shown = screen.first { SearchText([($0.start, $0.text)]).firstMatch(of: word) != nil }?.start
            let mode = brief.mode(word)
            let title = "「\(word)」 " + mode.label
            let id = "must-" + word
            if mode != .voice, let shown {
                items.append(SponsorCheckItem(id: id, kind: .mustSay, status: .pass, title: title,
                        detail: String(localized: "\(clock(shown)) の画面の文字にあります"), time: shown))
            } else {
                let note: String
                if mode == .screen {
                    note = snapshot.canvas.burnInSubtitles
                        ? String(localized: "画面に出る文字に見つかりません。映像内の文字は目で確認してください")
                        : String(localized: "字幕の書き出しがオフです。ほかの表示も確認してください")
                } else if spoken != nil {
                    note = String(localized: "字幕にあります。実際に声が入っているか再生して確認してください")
                } else {
                    note = String(localized: "発言を確認できません。再生して確認してください")
                }
                items.append(SponsorCheckItem(id: id, kind: .mustSay, status: .unknown,
                        title: title, detail: note, time: spoken))
            }
        }
        for word in brief.avoid {
            let spoken = speech.firstMatch(of: word)?.time
            let shown = screen.first { SearchText([($0.start, $0.text)]).firstMatch(of: word) != nil }?.start
            let title = String(localized: "「\(word)」を使わない")
            if let found = [spoken, shown].compactMap({ $0 }).min() {
                items.append(SponsorCheckItem(id: "avoid-" + word, kind: .avoid, status: .fail, title: title,
                                              detail: String(localized: "\(clock(found)) に見つかりました"), time: found))
            } else {
                items.append(SponsorCheckItem(id: "avoid-" + word, kind: .avoid, status: coversAll ? .pass : .unknown, title: title,
                                              detail: coversAll ? String(localized: "字幕と画面の文字にはありません")
                                                  : hasCaptions ? partly
                                                  : String(localized: "字幕が無いため、話している言葉は確かめられません")))
            }
        }
        if brief.needsPRLabel {
            let labels = signs.filter { item in
                labelWords.contains { SearchText([(item.start, item.text)]).firstMatch(of: $0) != nil }
            }
            let longest = labels.max { $0.end - $0.start < $1.end - $1.start }
            let title = String(localized: "PR の表示を入れる")
            if let longest, longest.end - longest.start >= min(labelSeconds, length * 0.9) {
                // 「広告なし」「広告の作り方」のような文は PR の表示とは限らないので、人に見てもらう
                let clear = labels.first { $0.end - $0.start >= min(labelSeconds, length * 0.9) && isClearLabel($0.text) }
                let shown = clear ?? longest
                let quoted = String(shown.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\n", with: " ").prefix(20))
                items.append(SponsorCheckItem(id: "label", kind: .label, status: clear == nil ? .unknown : .pass, title: title,
                                              detail: clear == nil
                                                  ? String(localized: "「\(quoted)」が PR の表示になっているか、見て確かめてください")
                                                  : String(localized: "「\(quoted)」が \(clock(shown.start)) から \(seconds(shown.end - shown.start)) 出ています"),
                                              time: shown.start))
            } else {
                items.append(SponsorCheckItem(id: "label", kind: .label, status: .fail, title: title,
                                              detail: longest == nil ? String(localized: "画面の文字に「PR」「広告」などがありません")
                                                                     : String(localized: "出ている時間が短すぎます"),
                                              time: longest?.start))
            }
        }
        items += JobRules.extra(brief,snapshot)
        return items
    }

    /// 言う約束の言葉がある所(元素材の区間)。おまかせ編集で必ず残す。言葉ごとに最初の 1 か所
    static func mustSayKeeps(_ brief: SponsorBrief?, snapshot: ProjectSnapshot) -> [AutoEditShotHint] {
        guard let brief, !brief.mustSay.isEmpty else { return [] }
        let cues = snapshot.subtitles.sorted { $0.start < $1.start }
        let speech = SearchText(cues.map { ($0.start, $0.text) })
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        var result: [AutoEditShotHint] = []
        for word in brief.mustSay {
            guard let match = speech.firstMatch(of: word) else { continue }
            let from = cues[match.firstPart].start - 0.15
            let to = cues[match.lastPart].end + 0.15
            for (index, clip) in snapshot.clips.enumerated() where index < layout.count && !clip.isStill {
                let a = max(from, layout[index].start)
                let b = min(to, layout[index].end)
                guard b - a > 0.3 else { continue }
                let from = clip.shownSourceTime(atOutputOffset: a - layout[index].start)
                let to = clip.shownSourceTime(atOutputOffset: b - layout[index].start)
                result.append(AutoEditShotHint(clipID: clip.id, start: min(from, to), end: max(from, to)))
            }
        }
        return AutoEditScenes.merged(result)
    }

    /// 左上に最初から最後まで出す「PR」の文字
    static func prLabel(duration: Double) -> TextClip {
        var style = TextStyle()
        style.sizeRatio = 0.045
        style.backgroundColorHex = "#000000"
        style.backgroundOpacity = 0.6
        var clip = TextClip(text: "PR", start: 0, duration: max(duration, 1))
        clip.style = style
        clip.widthRatio = 0.3
        clip.center = NormalizedPoint(x: 0.1, y: 0.06)
        clip.edgeAnchor = .topLeft
        return clip
    }

    /// 使わない約束の言葉のうち、字幕か画面の文字に入っているもの(言葉と、最初に見つかった出力の秒)。
    /// run の「使わない言葉」と同じ探し方。字幕を作った直後の早めの警告(JobWordWatch)で使う
    static func avoidHits(_ brief: SponsorBrief, snapshot: ProjectSnapshot) -> [(word: String, time: Double)] {
        guard !brief.avoid.isEmpty else { return [] }
        let speech = SearchText(captions(snapshot))
        let screen = (screenTexts(snapshot) + visibleCaptions(snapshot)).sorted { $0.start < $1.start }
        var result: [(word: String, time: Double)] = []
        for word in brief.avoid {
            let spoken = speech.firstMatch(of: word)?.time
            let shown = screen.first { SearchText([($0.start, $0.text)]).firstMatch(of: word) != nil }?.start
            if let found = [spoken, shown].compactMap({ $0 }).min() {
                result.append((word, found))
            }
        }
        return result
    }

    // MARK: - 文字を探す

    private static func captions(_ snapshot: ProjectSnapshot) -> [(time: Double, text: String)] {
        snapshot.subtitles.sorted { $0.start < $1.start }.map { ($0.start, $0.text) }
    }

    private static func visibleCaptions(_ snapshot: ProjectSnapshot) -> [(start: Double, end: Double, text: String)] {
        guard snapshot.canvas.burnInSubtitles else { return [] }
        let end = CompositionBuilder.playbackDuration(for: snapshot)
        return snapshot.subtitles.flatMap { cue -> [(start: Double, end: Double, text: String)] in
            let a = max(0, cue.start), b = min(end, cue.end)
            guard b > a else { return [] }
            let mode = cue.resolvedStyle(snapshot.subtitleStyle).displayMode
            return cue.displayLines(mode: mode).map { (a, b, $0) }
        }
    }

    /// 音が出ているのに、字幕が 1 つも付いていないクリップ・録音があるか
    private static func hasUncaptionedSound(_ snapshot: ProjectSnapshot) -> Bool {
        // 字幕が 1 つも無いか、字幕の無い所が 20 秒以上続いたら、話していても字幕になっていないかもしれない
        let cues = snapshot.subtitles.sorted { $0.start < $1.start }
        func captioned(_ start: Double, _ end: Double) -> Bool {
            var cursor = start
            var found = false
            for cue in cues where cue.end > start + 0.02 && cue.start < end - 0.02 {
                if cue.start - cursor >= 20 { return false }
                cursor = max(cursor, cue.end)
                found = true
            }
            return found && end - cursor < 20
        }
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        for (index, clip) in snapshot.clips.enumerated() where index < layout.count {
            guard clip.hasAudio, !clip.isStill, !clip.isMuted, clip.audio.volume > 0.001 else { continue }
            if !captioned(layout[index].start, layout[index].end) { return true }
        }
        if snapshot.overlays.contains(where: { !$0.isImage && $0.volume > 0.001 && !captioned($0.start, $0.end) }) { return true }
        return snapshot.narration.contains { item in
            !item.isMusic && item.soundRecipeID == nil && item.volume > 0.001 && !captioned(item.start, item.end)
        }
    }

    /// PR の表示だとはっきりわかる短い文字か(「#PR」「PR動画」「広告」など)
    private static func isClearLabel(_ text: String) -> Bool {
        let letters = SearchText.normalized(text).filter { $0.isLetter || $0.isNumber }
        guard letters.count <= 24 else { return false }
        // 普通の文字にならしたあとなので、ひらがなはカタカナになっている
        return !["ナシ", "ナイ", "デハアリマセン", "無シ", "広告ノ", "PRノ", "prノ", "宣伝ノ", "noad", "notsponsored", "sinpublicidad", "sempublicidade"]
            .contains { letters.contains($0) }
    }

    /// 画面に出る文字(テキスト・テロップ・タイトル・透かし)と、出ている時間
    private static func screenTexts(_ snapshot: ProjectSnapshot) -> [(start: Double, end: Double, text: String)] {
        let end = CompositionBuilder.playbackDuration(for: snapshot)
        var result: [(start: Double, end: Double, text: String)] = []
        for item in snapshot.textClips where !item.isMosaic && item.opacity > 0.1 {
            result.append((item.start, min(item.end, end), item.text))
        }
        for item in snapshot.lowerThirds {
            result.append((item.start, min(item.start + item.duration, end), item.primary + " " + item.secondary))
        }
        for item in snapshot.titleCards {
            result.append((item.start, min(item.end, end), item.heading + " " + item.title))
        }
        if snapshot.watermark.isActive, snapshot.watermark.imageURL == nil {
            result.append((0, end, snapshot.watermark.text))
        }
        return result.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
    }

    /// 書き方の違い(全角・半角、大文字・小文字、ひらがな・カタカナ、間の記号や空白)をならして探す。
    /// 字幕が 2 つに分かれた言葉も、つないで探す。英語だけの言葉は単語として探す(「ad」が「read」に当たらない)
    struct SearchText {
        struct Match {
            var time: Double
            var firstPart: Int
            var lastPart: Int
        }

        private var parts: [(time: Double, text: String)]
        /// 記号と空白を除いた文字と、それが何番目の文か
        private var compact: [Character] = []
        private var compactPart: [Int] = []
        /// 記号を 1 つの空白にした文字
        private var spaced: [Character] = []
        private var spacedPart: [Int] = []

        var isEmpty: Bool { compact.isEmpty }

        init(_ list: [(time: Double, text: String)]) {
            parts = list
            for (index, part) in list.enumerated() {
                for character in Self.normalized(part.text) {
                    if Self.isWord(character) {
                        compact.append(character)
                        compactPart.append(index)
                        spaced.append(character)
                        spacedPart.append(index)
                    } else if let last = spaced.last, last != " " {
                        spaced.append(" ")
                        spacedPart.append(index)
                    }
                }
                if let last = spaced.last, last != " " {
                    spaced.append(" ")
                    spacedPart.append(index)
                }
            }
        }

        static func normalized(_ text: String) -> String {
            let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
            return folded.applyingTransform(.hiraganaToKatakana, reverse: false) ?? folded
        }

        private static func isWord(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "ー"
        }

        private static func isASCIIWord(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber)
        }

        func firstMatch(of word: String) -> Match? {
            let folded = Self.normalized(word)
            let letters = folded.filter { Self.isWord($0) }
            guard !letters.isEmpty else {
                // 「★」のように記号だけの言葉は、そのままの形で探す
                let sign = folded.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sign.isEmpty, let index = parts.firstIndex(where: { Self.normalized($0.text).contains(sign) }) else { return nil }
                return Match(time: parts[index].time, firstPart: index, lastPart: index)
            }
            if letters.allSatisfy({ Self.isASCIIWord($0) }) {
                let needle = folded.split(whereSeparator: { !Self.isWord($0) }).joined(separator: " ")
                return search(Array(needle), in: spaced, parts: spacedPart, wholeWords: true)
            }
            return search(Array(letters), in: compact, parts: compactPart, wholeWords: false)
        }

        private func search(_ needle: [Character], in text: [Character], parts owner: [Int], wholeWords: Bool) -> Match? {
            guard !needle.isEmpty, text.count >= needle.count else { return nil }
            for start in 0...(text.count - needle.count) where text[start] == needle[0] {
                let end = start + needle.count
                guard text[start..<end].elementsEqual(needle) else { continue }
                if wholeWords {
                    if start > 0, Self.isASCIIWord(text[start - 1]) { continue }
                    if end < text.count, Self.isASCIIWord(text[end]) { continue }
                }
                return Match(time: parts[owner[start]].time, firstPart: owner[start], lastPart: owner[end - 1])
            }
            return nil
        }
    }

    // MARK: - 表示の言葉

    static func clock(_ time: Double) -> String {
        let total = Int(max(0, time).rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func seconds(_ value: Double) -> String {
        let total = Int(value.rounded())
        if total >= 60 {
            return total % 60 == 0 ? String(localized: "\(total / 60) 分") : String(localized: "\(total / 60) 分 \(total % 60) 秒")
        }
        return String(localized: "\(total) 秒")
    }

    private static func lengthTitle(_ brief: SponsorBrief) -> String {
        switch (brief.minSeconds, brief.maxSeconds) {
        case let (low?, high?): return String(localized: "長さ \(seconds(low))〜\(seconds(high))")
        case let (low?, nil): return String(localized: "長さ \(seconds(low)) 以上")
        case let (nil, high?): return String(localized: "長さ \(seconds(high)) 以内")
        default: return String(localized: "長さ")
        }
    }
}
