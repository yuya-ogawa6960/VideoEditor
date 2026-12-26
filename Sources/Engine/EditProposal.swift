import Foundation

// =====================================================================
// おまかせ編集の「編集の提案」。「ラーメン食べるところ」のような短い依頼から、そのまま使える指示文・おすすめの設定・
// 残す場面の候補を返す(画面は EditProposalViews、サーバーは server/src/autoEditAsk.js)。
//   - 提案を作る AI は動画を見ていない。場面の候補には必ず根拠(字幕の言葉か、写っているもの)を付け、ここでも手元の素材と照らし合わせる
//   - 出しただけでは何も変えない。利用者が選んだ分だけを、AI カットに文(note)と必ず残す区間(keeps)で渡す
//   - 端末の中で読んだ言葉から見つけた候補(local)の言葉は、画面に出すだけで、どこにも送らない
// =====================================================================

/// 候補の場面をどうするか
enum ProposalChoice: String, CaseIterable, Identifiable {
    case automatic, keep, shorten, omit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return String(localized: "おまかせ")
        case .keep: return String(localized: "残す")
        case .shorten: return String(localized: "短く")
        case .omit: return String(localized: "外す")
        }
    }
}

extension AutoEditTalk {

    struct Consultation {
        var questions: [Question]
        var proposal: Proposal?
    }

    struct Proposal: Equatable {
        struct Moment: Identifiable, Equatable {
            let id: String
            let hint: AutoEditShotHint
            let clipIndex: Int
            /// ここで話している言葉(写っているものから選んだ候補では空)
            let quote: String
            let shorten: Bool
            /// 端末の中で読んだ言葉から見つけたか
            let local: Bool
        }

        /// 指示文
        var summary: String
        var moments: [Moment] = []
        /// 長さ(秒)
        var seconds: Int? = nil
        var style: AutoEditStyle? = nil
        var pace: AutoEditPace? = nil
        /// BGM・切り替え効果・色味をつけるか
        var music: Bool? = nil
        var transitions: Bool? = nil
        var look: Bool? = nil

        /// 画面に出す候補の数の上限
        static let maxMoments = 6
        /// 指示文の長さの上限(書き換えるときも)
        static let maxCharacters = 400
        /// サーバーに送る言葉の長さ(AutoEditPlanner.send と server の MAX_SPEECH_CHARS)。根拠はこの中から探す
        private static let sentCharacters = 120
    }
}

// MARK: - サーバーの答えを読む

extension AutoEditTalk.Proposal {
    private struct Response: Decodable {
        struct Plan: Decodable {
            struct Item: Decodable {
                let action: String
                let shots: [String]
                let quote: String?
                let seen: String?
            }
            let summary: String
            let scenes: [Item]
            let seconds: Int?
            let style: String?
            let pace: String?
            let music: String?
            let transitions: String?
            let look: String?
        }
        let proposal: Plan
    }

    /// labels: 場面ごとの、端末の Vision で見た写っているもの(送ったもの)。
    /// 時刻は手元の素材からだけ引く。根拠を確かめられない候補は出さない
    static func read(_ data: Data, scenes: [AutoEditScene], labels: [[String]] = []) -> Self? {
        guard let plan = try? JSONDecoder().decode(Response.self, from: data).proposal else { return nil }
        let summary = plan.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, summary.count <= maxCharacters else { return nil }
        var moments: [Moment] = []
        for action in ["keep", "shorten"] {
            for item in plan.scenes.prefix(20) where item.action == action && moments.count < 5 {
                guard item.shots.count == 1, let id = item.shots.first,
                      let index = Int(id.dropFirst()), scenes.indices.contains(index),
                      AutoEditPlanner.shotID(forIndex: index) == id else { continue }
                let scene = scenes[index]
                let quote = (item.quote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let isKnown: Bool
                if quote.isEmpty {
                    let seen = (item.seen ?? "").lowercased()
                    isKnown = action == "keep" && !seen.isEmpty && labels.indices.contains(index)
                        && labels[index].contains { $0.lowercased() == seen }
                } else {
                    let text = scene.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    isKnown = (2...60).contains(quote.count) && String(text.prefix(sentCharacters)).contains(quote)
                }
                let shot = AutoEditShotHint(clipID: scene.clipID, start: scene.start, end: scene.end)
                guard isKnown, scene.end > scene.start, !moments.contains(where: { $0.hint.overlaps(shot) }) else { continue }
                moments.append(Moment(id: id, hint: shot, clipIndex: scene.clipIndex, quote: quote,
                                      shorten: action == "shorten", local: false))
            }
        }
        return Self(summary: summary, moments: ordered(moments),
                    seconds: plan.seconds.flatMap { (5...3600).contains($0) ? $0 : nil },
                    style: plan.style.flatMap { AutoEditStyle(rawValue: $0) },
                    pace: plan.pace.flatMap { AutoEditPace(rawValue: $0) },
                    music: choice(plan.music, on: "auto", off: "off"),
                    transitions: choice(plan.transitions, on: "on", off: "off"),
                    look: choice(plan.look, on: "styled", off: "as_is"))
    }

    private static func choice(_ value: String?, on: String, off: String) -> Bool? {
        value == on ? true : value == off ? false : nil
    }

    private static func ordered(_ moments: [Moment]) -> [Moment] {
        moments.sorted { $0.clipIndex != $1.clipIndex ? $0.clipIndex < $1.clipIndex : $0.hint.start < $1.hint.start }
    }

    /// 「流行りの作り方」を選んであるとき。見た目・テンポ・曲は作り方で決まっているので、提案からは文・長さ・場面だけを使う
    func keepingTrend() -> Self {
        var copy = self
        copy.style = nil
        copy.pace = nil
        copy.music = nil
        copy.transitions = nil
        copy.look = nil
        return copy
    }

    /// 端末の中で見つけた候補を足す(同じ所の候補があれば足さない)
    func adding(_ found: [Moment]) -> Self {
        var copy = self
        for moment in found where copy.moments.count < Self.maxMoments {
            if !copy.moments.contains(where: { $0.hint.overlaps(moment.hint) }) { copy.moments.append(moment) }
        }
        copy.moments = Self.ordered(copy.moments)
        return copy
    }
}

private extension AutoEditShotHint {
    func overlaps(_ other: AutoEditShotHint) -> Bool {
        clipID == other.clipID && start < other.end && end > other.start
    }
}

// MARK: - 選んだものを AI カットに渡す

extension AutoEditTalk.Proposal {
    /// 「残す」にした場面(必ず残す)
    func keeps(_ choices: [String: ProposalChoice]) -> [AutoEditShotHint] {
        moments.filter { choices[$0.id] == .keep }.map(\.hint)
    }

    /// AI カットに渡す文。text: 画面で直したあとの指示文。protected: 必ず残す場面(重なる候補には、短く・外すと言わない)。
    /// video: 動画で見せるか(動画はトリム後のファイルの頭、静止画は元素材の頭が 0 秒。aiCut.js と同じ)。
    /// forDisplay: 画面で見せるとき(場面の番号の代わりに、候補の行と同じ時刻で書く)
    func note(text: String, choices: [String: ProposalChoice], protected: [AutoEditShotHint],
              clips: [Clip], video: Bool, forDisplay: Bool = false) -> String {
        func marks(_ wanted: (Moment) -> Bool) -> String? {
            let list = moments.compactMap { moment -> String? in
                guard wanted(moment), !protected.contains(where: { $0.overlaps(moment.hint) }),
                      clips.indices.contains(moment.clipIndex) else { return nil }
                let clip = clips[moment.clipIndex]
                guard clip.id == moment.hint.clipID else { return nil }
                if forDisplay {
                    let range = SponsorCheck.clock(moment.hint.start) + "–" + SponsorCheck.clock(moment.hint.end)
                    return clips.count > 1 ? "\(moment.clipIndex + 1). " + range : range
                }
                let base = video && !clip.isStill ? clip.startTime : 0
                return String(format: "[clip %d: %.1f-%.1fs]", locale: Locale(identifier: "en_US_POSIX"),
                              moment.clipIndex, moment.hint.start - base, moment.hint.end - base)
            }
            return list.isEmpty ? nil : list.joined(separator: forDisplay ? " / " : " ")
        }
        var lines: [String] = []
        let wish = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wish.isEmpty { lines.append(String(localized: "編集方針の希望（元の依頼・回答を優先） \(wish)")) }
        // 「おまかせ」のままの候補は、見て決めてもらう(端末の中で読んだ言葉から見つけたものは、選ばれるまで伝えない)
        if let list = marks({ !$0.shorten && !$0.local && (choices[$0.id] ?? .automatic) == .automatic }) {
            lines.append(String(localized: "残す場面の候補（中身を見て決めてください） \(list)"))
        }
        if let list = marks({ choices[$0.id] == .shorten }) {
            lines.append(String(localized: "発言や動作が途中で切れなければ短くする \(list)"))
        }
        if let list = marks({ choices[$0.id] == .omit }) {
            lines.append(String(localized: "可能なら外す \(list)"))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - おすすめの設定

extension AutoEditTalk.Proposal {
    /// まとめて使える設定(長さは、AI が中身を見て決めるほうがよいので別に出す)
    enum Advice: Equatable, Identifiable {
        case style(AutoEditStyle)
        case pace(AutoEditPace)
        case music(Bool)
        case transitions(Bool)
        case look(Bool)

        var id: String {
            switch self {
            case .style: return "style"
            case .pace: return "pace"
            case .music: return "music"
            case .transitions: return "transitions"
            case .look: return "look"
            }
        }

        var label: String {
            switch self {
            case .style(let style): return style.displayName
            case .pace(.slow): return String(localized: "ゆったりしたテンポ")
            case .pace(.normal): return String(localized: "自然なテンポ")
            case .pace(.fast): return String(localized: "速いテンポ")
            case .music(let isOn): return isOn ? String(localized: "BGM は自動で選ぶ") : String(localized: "BGM なし")
            case .transitions(let isOn): return isOn ? String(localized: "切り替え効果あり") : String(localized: "切り替え効果なし")
            case .look(let isOn): return isOn ? String(localized: "スタイルに合った色味") : String(localized: "色味はそのまま")
            }
        }

        func isApplied(_ settings: AutoEditSettings) -> Bool {
            switch self {
            case .style(let style): return settings.styleIsExplicit && settings.style == style
            case .pace(let pace): return settings.pace == pace
            case .music(let isOn): return (settings.wantsMusic != false) == isOn
            case .transitions(let isOn): return settings.addTransitions == isOn
            case .look(let isOn): return settings.applyLook == isOn
            }
        }

        func apply(to settings: inout AutoEditSettings) {
            guard !isApplied(settings) else { return }
            switch self {
            case .style(let style):
                settings.style = style
                settings.styleIsExplicit = true
            case .pace(let pace): settings.pace = pace
            case .music(let isOn): settings.wantsMusic = isOn ? nil : false
            case .transitions(let isOn): settings.addTransitions = isOn
            case .look(let isOn): settings.applyLook = isOn
            }
        }

        /// この項目だけを old の値に戻す
        func restore(from old: AutoEditSettings, in settings: inout AutoEditSettings) {
            switch self {
            case .style:
                settings.style = old.style
                settings.styleIsExplicit = old.styleIsExplicit
            case .pace: settings.pace = old.pace
            case .music: settings.wantsMusic = old.wantsMusic
            case .transitions: settings.addTransitions = old.addTransitions
            case .look: settings.applyLook = old.applyLook
            }
        }
    }

    /// allowsMusic: 曲を選べるか(もう曲がある・「BGM なし」と頼まれているときは出さない)
    func advice(allowsMusic: Bool) -> [Advice] {
        var list: [Advice] = []
        if let style { list.append(.style(style)) }
        if let pace { list.append(.pace(pace)) }
        if allowsMusic, let music { list.append(.music(music)) }
        if let transitions { list.append(.transitions(transitions)) }
        if let look { list.append(.look(look)) }
        return list
    }
}
