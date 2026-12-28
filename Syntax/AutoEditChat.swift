import Foundation

// =====================================================================
// おまかせ編集の会話の中身(画面は AutoEditChatViews、作る処理は AutoEditSheetView)。
//   - 書いて送ったら、すぐ作る。質問はしない
//   - アプリだけでは聞けない頼みがあるときだけ、「AI で作る(値段)」か「無料で作る」かを選んでもらう
//   - できあがりは会話の中に出る。直したい所を書けば直る。「もう少し短く」「字幕を付けて」「元に戻して」などは、その場で終わる
// 画面の文は短く(1 つの吹き出しに 1 文)。長い説明は「くわしい結果」に置く
// =====================================================================

struct AutoEditChat: Equatable {
    enum Speaker: Equatable {
        case user, app
        /// うまくいかなかったこと
        case trouble
        /// できあがりのカード(いつも 1 つだけ)
        case result
    }

    struct Line: Identifiable, Equatable {
        var id = UUID()
        var speaker: Speaker
        var text: String
    }

    /// うまくいかなかったあとに、いちばん先に出すボタン
    enum Fix: Equatable {
        case retry, points, signIn, none
    }

    /// 会話のいちばん下に出る、いまの様子(いつも 1 つだけ)
    enum Stage: Equatable {
        /// 最初の問いかけ(選ぶだけでも作れる)
        case start
        /// 書いた文を読んでいる
        case reading
        /// AI に頼むか、このまま作るか
        case offer
        case working
        case result
        /// offersFree: 「無料で作る」も出すか(AI に頼んで止まったとき)
        case trouble(Fix, offersFree: Bool)
    }

    var lines: [Line] = []
    var stage = Stage.start

    mutating func say(_ text: String, as speaker: Speaker = .app) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // 同じ失敗を続けて言わない(「もう一度」を何度か押したとき)
        if let last = lines.last, last.speaker == speaker, speaker != .user, last.text == text { return }
        lines.append(Line(speaker: speaker, text: text))
    }

    /// できあがりのカードを、会話のいちばん下に置く(前のカードは消す)
    mutating func showResult() {
        lines.removeAll { $0.speaker == .result }
        lines.append(Line(speaker: .result, text: ""))
        stage = .result
    }

    /// できあがりが無くなったとき(作る前まで戻した・はじめから作り直す)
    mutating func hideResult() {
        lines.removeAll { $0.speaker == .result }
    }

    /// 話し手が替わった最初の吹き出しか(ロボットの顔は、続けて話すときは最初の 1 つだけに付ける)
    func startsTurn(_ line: Line) -> Bool {
        guard let index = lines.firstIndex(where: { $0.id == line.id }), index > 0 else { return true }
        let before = lines[index - 1].speaker
        return before != .app && before != .trouble
    }

    /// できあがったあとに、入力欄にうすく出す例(どれも、その場で終わる)
    static var fixExamples: [String] {
        [String(localized: "曲を変えて"), String(localized: "最初の5秒を切って"), String(localized: "もっと明るく"),
         String(localized: "BGMを小さく"), String(localized: "字幕を付けて")]
    }

    // MARK: - その場でできること

    /// 作り直さずに、その場で終わる頼み。どれも無料で、「元に戻す」で戻せる
    enum Action: Equatable {
        case undo, export, cuts, restart
        case quick(AutoEditTalk.QuickChange)
        /// 「無言の所を切って」。もう切る設定で作ってあるので、できあがりからもう少し切る(頼みの文)
        case tighten(String)
        case captions, noCaptions
        /// できあがりの、この時刻の所を切る
        case cut(Cut)
        case touch(Touch)
        case title(TitleWish)
        /// 曲を替える(雰囲気を言っていれば、合うもの)
        case song(BGMMood?)
        case noSong
        /// 「さっきの曲に戻して」
        case previousSong
        /// 「ありがとう」「いいね」。何も変えない
        case thanks
    }

    /// タイトル(始まりに出る文字)の頼み
    enum TitleWish: Equatable {
        case set(String), remove
        /// 何と出すかが書いていない
        case unclear
    }

    /// 「最初の5秒を切って」の、切る所(できあがりの秒)
    enum Cut: Equatable {
        case first(Double), last(Double)
        /// 終わりが .infinity なら、最後まで(「1分以降」)
        case between(Double, Double)
        /// 「前半」「後半」。全体のうちの割合(0〜1)
        case share(Double, Double)
        /// 「最初の30秒だけ使って」: そこのほかを、全部切る
        indirect case allBut(Cut)

        /// 切る所を全部。切れなければ空
        func ranges(in total: Double, keeps: Bool = false) -> [(start: Double, end: Double)] {
            guard case .allBut(let kept) = self else { return range(in: total, keeps: keeps).map { [$0] } ?? [] }
            guard let left = kept.range(in: total, keeps: true), left.end - left.start >= 1 else { return [] }
            return [(start: 0, end: left.start), (start: left.end, end: total)].filter { $0.end - $0.start >= 0.1 }
        }

        /// total: いまの長さ。切ると 1 秒も残らないとき・もう無い所なら nil。keeps: 切るのではなく、残す所か
        func range(in total: Double, keeps: Bool = false) -> (start: Double, end: Double)? {
            let range: (start: Double, end: Double)
            switch self {
            case .allBut: return nil
            case .first(let seconds): range = (0, min(seconds, total))
            case .last(let seconds): range = (max(0, total - seconds), total)
            case .between(let start, let end): range = (max(0, start), min(end, total))
            case .share(let start, let end): range = (total * start, total * end)
            }
            let length = range.end - range.start
            return length >= 0.1 && (keeps || total - length >= 1) ? range : nil
        }
    }

    /// 動画を作り直さずに変えられる、見た目と音(最初の頼みに書いてあれば、できあがりにかける)
    enum Touch: Equatable {
        case brighter, darker, vivid, mono
        case quieterMusic, louderMusic, louderVoice
        /// 曲も声も
        case quieter, louder
        /// 動画の音を消す(曲はそのまま)
        case mute
        /// 音をきれいに(nil = 素材ごとに聞き分ける。先に SoundKindFinder.learn)
        case clean(SoundCleanup.Kind?)
        case shape(CanvasAspect)

        /// クリップごとに付くもの。元の動画から作り直すと消えるので、記録しておいて付け直す(AutoEditReport.Recipe.looks)
        static let onClips: [(name: String, touch: Touch)] = [
            ("brighter", .brighter), ("darker", .darker), ("vivid", .vivid), ("mono", .mono),
            ("louderVoice", .louderVoice), ("louder", .louder), ("quieter", .quieter), ("mute", .mute),
            ("clean", .clean(nil)), ("cleanVoice", .clean(.voice)), ("cleanMusic", .clean(.music)),
        ]
        var recordName: String? { Self.onClips.first { $0.touch == self }?.name }

        init?(recorded name: String) {
            guard let touch = Self.onClips.first(where: { $0.name == name })?.touch else { return nil }
            self = touch
        }

        /// onlyClips: 曲は変えない(作り直しで、記録してあるものを付け直すとき。曲の音量は、いまの動画から写してある)
        func apply(to snapshot: ProjectSnapshot, onlyClips: Bool = false) -> ProjectSnapshot {
            var result = snapshot
            switch self {
            case .brighter: result.changeColors { $0.exposure = min(2, $0.exposure + 0.3) }
            case .darker: result.changeColors { $0.exposure = max(-2, $0.exposure - 0.3) }
            case .vivid: result.changeColors { $0.saturation = min(2, $0.saturation + 0.2) }
            case .mono: result.changeColors { $0.saturation = 0 }
            case .quieterMusic: result.scaleMusic(by: 0.6)
            case .louderMusic: result.scaleMusic(by: 1.5)
            case .louderVoice:
                result.scaleVoice(by: 1.4)
                if !onlyClips { result.scaleMusic(by: 0.8) }
            case .louder:
                result.scaleVoice(by: 1.4)
                if !onlyClips { result.scaleMusic(by: 1.4) }
            case .quieter:
                result.scaleVoice(by: 0.7)
                if !onlyClips { result.scaleMusic(by: 0.7) }
            case .mute:
                for index in result.clips.indices where result.clips[index].hasAudio { result.clips[index].isMuted = true }
            case .clean(let kind): result.clips.cleanSounds(kind, noise: kind == .voice ? 0.75 : 0.5, stronger: true)
            case .shape(let aspect):
                result.canvas.aspect = aspect
                result.textClips = MosaicRemap.remapped(result.textClips, from: snapshot, to: result)
            }
            return result
        }

        func done(hasMusic: Bool) -> String {
            switch self {
            case .brighter: return String(localized: "明るくしました。")
            case .darker: return String(localized: "暗くしました。")
            case .vivid: return String(localized: "色を鮮やかにしました。")
            case .mono: return String(localized: "白黒にしました。")
            case .quieterMusic: return String(localized: "曲を小さくしました。")
            case .louderMusic: return String(localized: "曲を大きくしました。")
            case .louderVoice: return String(localized: "声を大きくしました。")
            case .quieter: return String(localized: "音を小さくしました。")
            case .louder: return String(localized: "音を大きくしました。")
            case .mute: return hasMusic ? String(localized: "動画の音を消しました。曲はそのままです。") : String(localized: "動画の音を消しました。")
            case .clean: return String(localized: "音をきれいにしています。少し待つと入ります。")
            case .shape(.portrait9x16): return String(localized: "縦向きにしました。")
            case .shape(.landscape16x9): return String(localized: "横向きにしました。")
            case .shape: return String(localized: "画面の形を変えました。")
            }
        }

        /// 変えても同じだったとき
        func unchanged(hasMusic: Bool) -> String {
            switch self {
            case .quieterMusic where !hasMusic, .louderMusic where !hasMusic: return String(localized: "曲は入っていません。")
            case .shape: return String(localized: "もう、その向きです。")
            case .mute: return String(localized: "動画の音は、もう出ていません。")
            default: return String(localized: "これ以上は変えられません。")
            }
        }
    }

    /// できあがりへの頼みが、全部その場で終わるものなら、その並び。1 つでも読めない・作り直しが要るなら nil
    static func actions(in raw: String) -> [Action]? {
        let found = split(raw)
        return found.rest.isEmpty && !found.actions.isEmpty ? found.actions : nil
    }

    /// できあがりへの頼みを、することで分けたもの
    struct Split: Equatable {
        /// その場で終わる頼み
        var actions: [Action] = []
        /// 作り直しなどが要る残り
        var rest = ""
        /// いまのままでよいこと(「字幕は消さないで」)だけがあったか
        var leaves = false
        /// 切らない所(「最初の5秒は切らないで」。いまの動画の秒)
        var keepTimes: [Cut] = []
    }

    /// tightens: 話していない所を詰める設定が、もう入っているか(入っていれば、作り直さずに、できあがりをもう少し詰める)
    static func split(_ raw: String, tightens: Bool = true) -> Split {
        var split = Split()
        var rest: [String] = []
        var left: [String] = []
        /// 「長くて退屈だから、」のように、わけだけを言った所(次の頼みと合わせて読む)と、それだけのときの直し
        var why = ""
        var fromWhy: Action?
        /// すぐ前の文で決めた直し
        var latest: Action?
        let parts = AutoEditOrder.parts(raw).flatMap(listedTroubles)
        // 「曲はいいけど、退屈」「退屈。直して」も
        let isOnlyBoring = parts.allSatisfy { isBoring(listed($0)) || isPraise($0) || isBareFix($0) }
        for (index, part) in parts.enumerated() {
            let previous = latest
            latest = nil
            // 「曲はいいけど、長い」の「曲はいいけど」は、頼みではない
            if index + 1 < parts.count, groups(praiseBut, in: part.lowercased()) != nil { continue }
            if index + 1 < parts.count, let action = reason(in: part, before: parts[index + 1]) {
                why += part
                fromWhy = action
                continue
            }
            // 「too boring, make it faster」のわけだけの所や、「その3、テンポよく」の番号は、頼みではない
            if parts.count > 1 {
                let stem = listed(part)
                if AutoEditOrder.isNumbered(part) || (isBoring(stem) && !isOnlyBoring) || (withoutReason(part).isEmpty && known(stem, tightens: tightens) == nil) { continue }
            }
            // 「間が長い。詰めて」「長すぎる。いい感じにして」「too long, cut it」: 困っていることは、もう直した。
            // 「長すぎる。最後がつまらない」「長すぎる。音が聞き取れない」は、別の困りごと
            if index > 0, !split.actions.isEmpty, isComplaint(parts[index - 1]), known(part, tightens: tightens) == nil, isVague(part),
               !AutoEditOrder.found(plain(part), "が|" + AutoEditTalk.complaint) { continue }
            // 「暗いから、直して」「曲が合わない。直して」「it's too dark. fix it」: もう直した
            if index > 0, previous != nil, isRemark(parts[index - 1]), groups(justFix, in: plain(part)) != nil { continue }
            // 「暗いから、縦にして」の「暗いから」は、わけ
            if index + 1 < parts.count, AutoEditOrder.found(part, "((?<!て|で)から|ので|んで)$"), touch(in: withoutJoint(part)) != nil, !isBareFix(parts[index + 1]) { continue }
            // 「曲がうるさい。小さくして」は、1 つの頼み
            if index > 0, case .touch(let done)? = previous, touch(in: parts[index - 1] + "から" + part) == done { continue }
            let reading = AutoEditOrder.reading(part, isChange: true)
            if groups("^(この|いまの|今の)まま(で)?(保存|書き出|投稿|シェア|共有).{0,4}$", in: plain(part)) != nil {
                if !split.actions.contains(.export) { split.actions.append(.export) }
            } else if !reading.leaves.isEmpty || !reading.keepTimes.isEmpty {
                left.append(part)
                split.keepTimes += reading.keepTimes
                // 「長くて退屈だから、字幕は残して短くして」のわけは、その次の頼みに。「長いけど、このままでいい」は、何もしない
                if keepsAll(part) {
                    why = ""
                    // 「曲が合わないけど、このままでいい」「it's a bit long but keep it as it is」も
                    if index > 0, let previous, isRemark(parts[index - 1]) { split.actions.removeAll { $0 == previous } }
                }
                continue
            } else if let action = asked(part, why: why, fromWhy, tightens: tightens) ?? action(in: part, reading, tightens: tightens)
                        ?? first(of: part, tightens: tightens) {
                if action == .thanks, index > 0, let previous, AutoEditOrder.found(parts[index - 1], "(けど|けれども?)$") { split.actions.removeAll { $0 == previous } }
                if !split.actions.contains(action) { split.actions.append(action) }
                latest = action
            } else {
                rest.append(why.isEmpty ? part : why + (AutoEditOrder.isLatin(part) ? ", " : "、") + part)
            }
            why = ""
        }
        if !why.isEmpty, let fromWhy, !split.actions.contains(fromWhy) { split.actions.append(fromWhy) }
        // 「長すぎる。元に戻して」は、戻すだけ
        if let undo = split.actions.firstIndex(of: .undo) { split.actions.removeSubrange(..<undo) }
        // 「いいね。もう少し短くして」は、直すだけ
        if split.actions.count + rest.count + left.count > 1 { split.actions.removeAll { $0 == .thanks } }
        // 書き出す・はじめから作り直すのは、直してから自分で押してもらう
        if !rest.isEmpty { split.actions.removeAll { [.export, .cuts, .restart].contains($0) } }
        split.leaves = !left.isEmpty
        // AI に頼むときは、「〜しないで」も伝える
        split.rest = (rest.isEmpty ? [] : rest + left).joined(separator: "\n")
        return split
    }

    /// 「テンポが悪いので、短くして」は、短くする。「間が長いから、もっと短く」は、間のこと。「長いから、直して」は、わけの方を直す
    private static func asked(_ part: String, why: String, _ fromWhy: Action?, tightens: Bool) -> Action? {
        let action = known(part, tightens: tightens)
        guard !why.isEmpty else { return action }
        if case .tighten = fromWhy, action == .quick(.shorter) || isVague(part) { return known(why + part, tightens: tightens) ?? action }
        // 「テンポが悪いけど、もっと明るくして」の、うしろの頼みを落とさない
        return action ?? (isVague(part) ? known(why + part, tightens: tightens) ?? fromWhy : nil)
    }

    /// 「直して」「何とかして」「turn it down」: すぐ前の困りごとの直し方を、はっきり言っていない文
    private static let justFix = "^(もっと|もう少し|ちょっと|少し|ちゃんと|うまく|いい感じに)*(直|なお|何とか|なんとか|どうにか|改善|調整|修正)[^、。0-9]{0,4}$"
        + #"|^(please )?(turn|lower|raise|fix|change|make|reduce|increase) (it|them|that)( (up|down))?( please)?$"#

    /// 「曲を変えてから、」「字幕を消してから、」「もっと短くし、」: 続けてする 2 つの頼みの、先の方
    private static func first(of part: String, tightens: Bool) -> Action? {
        let stem = withoutJoint(part)
        guard stem != part, !stem.isEmpty else { return nil }
        return action(in: stem, AutoEditOrder.reading(stem, isChange: true), tightens: tightens)
    }

    /// 「元に戻して」「書き出して」「ありがとう」だけの文か(いつも、いまのできあがりのこと)
    static func isCommand(_ raw: String) -> Bool {
        let found = split(raw)
        guard !found.actions.isEmpty, found.rest.isEmpty, !found.leaves else { return false }
        return found.actions.allSatisfy { [.undo, .export, .cuts, .restart, .thanks].contains($0) }
    }

    /// 決まった言い方で頼まれた直し
    private static func known(_ part: String, tightens: Bool) -> Action? {
        // 「長い所は切らないで」を、「長い所を切って」と読まない
        guard AutoEditOrder.refusal(in: part) == nil else { return nil }
        let text = plain(part)
        // 話していない所を詰める設定がまだ無いときは、作り直して詰める(「間が長いから詰めて」を、テンポのことにしない)
        if groups(tighter, in: text) != nil { return tightens ? .tighten(AutoEditOrder.shortName(part)) : nil }
        for (action, words) in phrases where words.contains(text) { return action }
        if let found = apart(text) {
            // 「テンポが悪いので短くして」「長くて退屈だから曲を入れて」は、頼みの方を読む
            if let action = known(found.wish, tightens: tightens) { return action }
            // 「長いから直して」「長すぎるから適当にカットして」「遅いから眠くなる」は、わけの方を直す
            return isVague(found.wish) ? known(found.trouble, tightens: tightens) : nil
        }
        for (action, pattern) in patterns where groups(pattern, in: text) != nil { return action }
        return cure(text)
    }

    /// 「この動画は長い」「説明が長い」「退屈」: 困っていることしか言っていない文の、直し方。どう直すか分からなければ nil(「見てて疲れる」)
    private static func cure(_ text: String) -> Action? {
        guard isOnlyTrouble(text), !AutoEditOrder.found(text, "(から|ので|んで|ため)$") else { return nil }
        if AutoEditOrder.found(text, "((?<![時人期瞬])間|無言|無音|沈黙)(が|は|も)?\(bit)(長|多)") { return .quick(.faster) }
        if AutoEditOrder.found(text, #"長|\b(long|larg[oa]s?|long[oa]s?)\b"#) { return .quick(.shorter) }
        if AutoEditOrder.found(text, #"短|\b(short|cort[oa]s?|curt[oa]s?)\b"#) { return .quick(.longer) }
        if AutoEditOrder.found(text, #"速|早|\b(fast|r[áa]pid[oa]s?)\b"#) { return .quick(.slower) }
        let isDull = AutoEditOrder.found(text, "退屈|飽|眠|だれ|つま(ら|ん)|だる|遅|おそ|悪|いまいち|イマイチ|今ひとつ|微妙|くない|間延び|だらだら|ダラダラ|もたもた|モタモタ|ぐだぐだ|グダグダ|冗長|単調"
                                         + #"|\b(boring|dull|tedious|repetitive|sluggish|slow|aburrid[oa]s?|pesad[oa]s?|repetitiv[oa]s?|lent[oa]s?|entediante|mon[óo]ton[oa]s?|chat[oa]s?|tedios[oa]s?)\b"#)
        return isDull ? .quick(.faster) : nil
    }

    /// 「退屈」「見てて疲れる」「boring」: 長さやテンポのことではない、困りごとだけの文か(ほかに頼みがあれば、そのわけ)
    private static func isBoring(_ part: String) -> Bool {
        let text = plain(part)
        return isOnlyTrouble(text) && !AutoEditOrder.found(text, "長|短|間|無言|無音|沈黙|テンポ|展開|スピード|遅|おそ|速|早|だる|だらだら|ダラダラ|もたもた|モタモタ|ぐだぐだ|グダグダ|冗長|単調"
                                                           + #"|\b(long|short|slow|fast|larg[oa]s?|long[oa]s?|cort[oa]s?|curt[oa]s?|lent[oa]s?|r[áa]pid[oa]s?)\b"#)
    }

    /// 「長くて退屈だから」「間が長いから」「テンポが悪いので」: 次の頼み(next)のわけだけの所。
    /// 「長すぎる。10秒短くして」「too long, make it 30 seconds」のように、困っていることと、その直し方を続けて言ったときも
    private static func reason(in part: String, before next: String) -> Action? {
        let stem = withoutJoint(part)
        guard let action = known(stem, tightens: true) else { return nil }
        // 「短くしたいから、無言を切って」は、無言を切るだけ
        if AutoEditOrder.found(part, "(たい|ほしい|欲しい)ん?(から|ので|んで)$") { return action }
        let isLength = action == .quick(.shorter) || action == .quick(.longer)
        // 「間を詰めてから、字幕を入れて」「もっと短くし、テンポよくして」は、わけではなく、先にする頼み
        guard isLength || isTempo(action), isComplaint(stem) else { return nil }
        // 「長いから、曲を変えて」は、曲だけ。「長いし、暗い」は、どちらも直す
        if stem != part, !part.hasSuffix("し") { return action }
        // 「長すぎる。曲も変えて」は、どちらもする
        let then = known(next, tightens: true)
        if isLength { return then == action || AutoEditTalk.followUpLength(next, current: 100, footage: 200) != nil ? action : nil }
        return then.map(isTempo) == true ? action : nil
    }

    /// 頼みではなく、気になることや感想だけの文か(「曲が合わないけど」「暗い」「it's too long」)
    private static func isRemark(_ part: String) -> Bool {
        if AutoEditOrder.isLatin(part) {
            return isComplaint(part) || AutoEditOrder.found(part, #"^((it|this|that|(the|my) (video|movie|picture|music|song|sound|voice))( i|.?)s|too|a bit|a little) "#)
        }
        return !AutoEditOrder.found(part, "(て|で|く|に|を|たい|ほしい|欲しい|お願い|ください|下さい)(んだ|んです|です|だ)?(けど|けれども?)?$")
    }

    /// 「〜から」「〜ので」「〜し」「〜けど」を除いた文
    private static func withoutJoint(_ part: String) -> String {
        part.replacingOccurrences(of: "(だ|です|なん|な)*(から|ので|んで|けど|し|ため)$", with: "", options: .regularExpression)
    }

    /// 「長いし」の「長い」(「長いから」は、次の頼みのわけ)
    private static func listed(_ part: String) -> String { part.hasSuffix("し") ? withoutJoint(part) : part }

    /// 「長いしテンポも悪い」を、「長いし」と「テンポも悪い」に分ける
    private static func listedTroubles(_ part: String) -> [String] {
        var at = part.startIndex
        while let range = part.range(of: "し", range: at..<part.endIndex) {
            let (first, rest) = (String(part[..<range.upperBound]), String(part[range.upperBound...]))
            if !rest.isEmpty, isOnlyTrouble(first), isOnlyTrouble(rest) { return [first] + listedTroubles(rest) }
            at = range.upperBound
        }
        return [part]
    }

    /// 「曲はいいけど」「全体的にいい感じなんだけど」
    private static let praiseBut: String = {
        let good: String = "いい|良い|よい|好き|最高|完璧|面白い|おもしろい|楽しい|かわいい|可愛い|かっこいい|きれい|綺麗|いい感じ|良い感じ|悪くない|大丈夫|気に入った|気に入って(い)?る|問題ない|十分|ちょうどいい|うまい|美味しい|おいしい|すごい|素敵|すてき"
        return "^(この|今の|いまの|全体的に|全体の?)?([^、。をに0-9]{1,8}?(が|は|も))?(すごく|とても|まあまあ|まあ|わりと|割と|けっこう|結構|だいぶ|かなり)?(\(good))(なん|ん)?(だ|です)?(けど|けれども?|が|し)$"
            + "|^これで(いい|良い|よい|ok|大丈夫|十分|完璧|問題ない)(なん|ん)?(だ|です)?(けど|けれども?|が|から|ので|んで)$"
    }()

    /// 「ありがとう」「曲はいいけど」のような、頼みではない感想(ほかの頼みといっしょに書いたとき、読み飛ばす)
    static func isPraise(_ part: String) -> Bool {
        groups(praiseBut, in: part.lowercased()) != nil || known(part, tightens: true) == .thanks
    }

    private static func isTempo(_ action: Action) -> Bool {
        switch action {
        case .quick(.faster), .quick(.slower), .tighten: return true
        default: return false
        }
    }

    /// 「長い」「短すぎる」「テンポが悪い」「too long」: 頼みの言葉が無い、困っていることだけの文か
    private static func isComplaint(_ part: String) -> Bool {
        let text = plain(part)
        return AutoEditOrder.found(text, complaints) || isOnlyTrouble(text)
    }

    private static let complaints = "(長|短|遅|おそ|速|早|悪|多|少な|細か|だる)(い|くて.{1,20})$|(すぎ|過ぎ)(る|た|ます|ました|て(い)?る)?$|足りない$|せわしない$|慌ただしい$|(消え|切れ|詰まっ)(た|て(い)?る|ちゃった)$"
        + #"|\b(too|muy|demasiado|muito) (long|short|slow|fast|larg[oa]s?|long[oa]s?|cort[oa]s?|curt[oa]s?|lent[oa]s?|r[áa]pid[oa]s?)$"#

    /// 何を直すかを言わない、直し方だけの文
    private static let bareFix = "^(もっと|もう少し|もうちょっと|ちょっと|少し|適当に|うまく|上手に|いい感じに|サクッと|さくっと|ざっくり|ばっさり|バッサリ|どんどん|思い切って|ちゃんと)*"
        + "(直|なお|何とか|なんとか|どうにか|改善|調整|詰め|つめ|切(?!り?替)|カット(?![をがはの数])|削|減ら|縮め|まとめ|編集し)[^、。0-9]{0,6}$"
        + "|^(見どころ|見所|ハイライト|(いい|良い|よい|面白い|おもしろい|大事な|大切な|重要な|必要な|おいしい)(所|ところ|とこ|シーン|場面|部分))(だけ|のみ)[^、。0-9]{0,8}$"
        + #"|^(please )?(cut|trim|shorten|tighten|remove|fix|change|reduce) (them|it|this|that|those)( please| down| up| out)?$|^(c[óo]rta|ac[óo]rta|arr[ée]gla|corte|encurte|arrume|corrija)(l[oa]s?|-[oa]s?|-?l[oa]s?)?$"#

    // MARK: わけ(困っていること)

    /// 動画のことで困っている、わけの所(「長くて退屈」「長すぎる」「テンポが悪い」「見ていて飽きる」)。
    /// 決まった言い方だけを読む(「眠ってる赤ちゃん」「疲れた顔」「つまらない所」は、場面のこと。「字幕が読めない」「最後の場面が長い」は、ものや場所のこと)
    private static let trouble: String = {
        let movie: String = "((この|今の|いまの)?(動画|映像|全体(的に)?|これ|内容)(が|は|だと|も)?)"
        let about: String = "(\(movie)|なんか|なんだか|ちょっと|少し|すこし|すごく|とても|かなり|けっこう|結構|やっぱり|やっぱ|途中で|見て(い)?て|見て(い)?ると|正直|たぶん|まだ)*"
        let how: String = "(い|(すぎ|過ぎ)(る|た|て(い)?る|ます)?)"
        let and: String = "く(て|なりすぎて)\(AutoEditTalk.complaint)[ぁ-んー]{0,8}?"
        let length: String = "((尺|長さ|時間|話|しゃべり|喋り|トーク|会話|説明|解説)(が|は|も)?\(bit))?(長|短)(\(how)|\(and))"
        let pace: String = "((テンポ|展開|スピード)(が|は|も)?\(bit)(悪|遅|おそ|速|早)|遅|おそ|速|早|だる)(\(how)|\(and))|(テンポ|展開)(が|は|も)?\(bit)(いまいち|イマイチ|今ひとつ|微妙|(良|よ)くない)"
        let gap: String = "((?<![時人期瞬])間|無言|無音|沈黙)(が|は|も)?\(bit)(長|多)\(how)"
        let drags: String = "(間延び|だらだら|ダラダラ|もたもた|モタモタ|ぐだぐだ|グダグダ)(する|し(て(い)?る|ちゃう|すぎ(る)?)?|感がある)?|冗長|単調"
        return "^\(about)(\(length)|\(pace)|\(gap)|\(drags)|\(boredom))"
    }()
    /// 「退屈」「眠くなる」「見てて飽きる」「見ていられない」
    private static let boredom: String = {
        let sleepy: String = "眠(い|く(なる|なっちゃう|なってくる|なってしまう|なりそう)|たくなる)|だれ(る|ちゃう|て(くる|しまう|(い)?る))|疲れ(る|ちゃう|てくる|てしまう)|しんどい"
        let bored: String = "退屈(する|しちゃう|してくる|しそう)?|飽き(る|た|ちゃう|ちゃった|てくる|てしまう|られる|られちゃう|そう)|(つまら|つまん)(ない|な(さ)?(すぎ|過ぎ)(る)?)"
        let unseen: String = "(最後まで)?(見て(い)?(られない|らんない|もらえない|もらえなさそう)|見られない|見る気(が|に)?(しない|なれない|ならない|失せる|なくなる))"
        return "(\(sleepy)|\(bored)|\(unseen))"
    }()
    /// 「短いのでお願い」「長いのでいい」は、「短いの」「長いの」のこと
    private static let because = "(なの?|な|だ|です|ます)?(から|んで|ので(?!お願い|おねがい|頼|たの[むみ]|ok|大丈夫|(いい|良い|よい)(?!所|ところ|とこ|感じ|かんじ|場面|シーン|部分|曲|動画|映像|風|具合)))、?"
    private static let latinDull = "(boring|dull|tedious|repetitive|tiring|annoying|confusing|messy|sluggish|hard to (watch|follow)|aburrid[oa]s?|pesad[oa]s?|repetitiv[oa]s?|cansad[oa]s?|cansativ[oa]s?|entediante|mon[óo]ton[oa]s?|chat[oa]s?|tedios[oa]s?|(slow|lent[oa]s?)(?! down))"
    private static let latinTrouble: String = {
        let itIs: String = "((it|this|that|(the|this|my) (video|movie|clip|edit))( i|')s|es|est[áa]|é|el v[ií]deo (es|est[áa])|o v[ií]deo (é|est[áa])|ficou|qued[óo])"
        let bit: String = "(way|a bit|a little|just|still|kind of|really|so|un poco|um pouco)"
        let size: String = "(too|muy|demasiado|muito) (long|short|slow|fast|boring|larg[oa]|long[oa]|cort[oa]|curt[oa]|lent[oa]|r[áa]pid[oa]|aburrid[oa]|chat[oa])"
        let sizes: String = "(long|short|slow|fast|larg[oa]|cort[oa]|curt[oa]|lent[oa]|r[áa]pid[oa])"
        return "^((\(itIs) )?(\(bit) )*(\(size)|\(latinDull))|(\(itIs) (\(bit) )*|(\(bit) )+)\(sizes))( (and|y|e) (too |muy |muito )?\(latinDull))?( (for|para) (my |the |mi |meu )?[a-zà-ÿ]{2,14})?"
    }()
    private static let latinSo = ",?( so| así que| por eso| então| por isso)( please| can you)? "

    /// わけだけの文か(「長いから」「長くて退屈」「テンポが悪い」「too long」)
    private static func isOnlyTrouble(_ text: String) -> Bool {
        onlyTroublePatterns.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    /// 「長くて退屈だから最後の5秒を切って」を、わけ(長くて退屈)と、頼み(最後の5秒を切って)に分ける。わけが無ければ nil。
    /// 「長いから退屈だから短くして」のように、わけがいくつ続いても、まとめて除く
    private static func apart(_ text: String) -> (trouble: String, wish: String)? {
        var first: String?
        var rest = text
        while let next = leadingReason(in: rest) {
            first = first ?? next.trouble
            rest = next.wish
        }
        return first.map { ($0, rest) }
    }

    private static func leadingReason(in text: String) -> (trouble: String, wish: String)? {
        for regex in reasonPatterns {
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let whole = Range(match.range, in: text), let trouble = Range(match.range(at: 1), in: text) else { continue }
            let wish = text[whole.upperBound...].trimmingCharacters(in: .whitespaces)
            if !wish.isEmpty { return (String(text[trouble]), wish) }
        }
        return nil
    }

    // 長い決まりを何度も使うので、はじめに一度だけ作る
    private static let reasonPatterns: [NSRegularExpression] = compiled("(\(trouble))\(because)", "(\(latinTrouble))\(latinSo)")
    private static let onlyTroublePatterns: [NSRegularExpression] = {
        let ending: String = "(なの?|な|だ|です|ます)?(から|ので|んで|んだけど|けど|けれど|し|ね|よ|なあ?|かも|気がする|感じ(がする)?|と思う)*[、。]?$"
        return compiled(trouble + ending, latinTrouble + "$")
    }()

    private static func compiled(_ patterns: String...) -> [NSRegularExpression] {
        patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }

    /// わけの所(「長くて退屈だから」「長いから」「too long」)を除いた頼み。わけだけの文なら、空。
    /// (前は、「長いから、30秒にして」の「長いから」を、読み取れない頼みとして数えていた)
    static func withoutReason(_ part: String) -> String {
        let text = part.replacingOccurrences(of: "’", with: "'")
        if let found = apart(text) { return found.wish }
        return isOnlyTrouble(text) ? "" : part
    }

    /// 「(長いから)直して」「(長すぎるので)いい所だけにして」「(遅いから)眠くなる」: 何をしてほしいかを、わけの方でしか言っていないか
    static func isVague(_ wish: String) -> Bool {
        if isBareFix(wish) { return true }
        let text = plain(wish)
        let result = AutoEditTalk.complaint + "[ぁ-んー]{0,8}$"
        if AutoEditOrder.found(text, result), !AutoEditOrder.found(text, "(いら|要ら)な|曲|bgm|音楽|字幕|テロップ|タイトル") { return true }
        return AutoEditTalk.followUpLength(wish, current: 60, footage: 600) == nil
            && AutoEditOrder.reading(wish, isChange: true) == AutoEditOrder.Reading()
    }

    /// 「直して」「詰めて」「うまく切って」「いい所だけにして」
    static func isBareFix(_ wish: String) -> Bool { groups(bareFix, in: plain(wish)) != nil }

    /// 「このままでいい」「変えないで」「切らないで」: 動画ぜんぶを、いまのままにするか
    private static func keepsAll(_ part: String) -> Bool {
        AutoEditOrder.keepsEverything(part)
            || AutoEditOrder.found(plain(part), "^((もう|全部|全体|動画|長さ|尺|これ)(は|を|で|も)*)*((この|その|今の|いまの|元の)まま|(変え|かえ|いじら|触ら|さわら|直さ|編集し|何もし)な)")
    }

    private static func action(in whole: String, _ reading: AutoEditOrder.Reading, tightens: Bool) -> Action? {
        if let action = known(whole, tightens: tightens) { return action }
        // 「無言が長すぎるから短くして」は、無言のこと(まだ詰める設定が無ければ、作り直して詰める)
        if !tightens, groups(tighter, in: plain(whole)) != nil { return nil }
        // 「曲が合わないから直して」は、曲を替える
        if let found = groups("^(.{2,20}?)(なの?|だ|です)?(から|ので|んで)、?(もっと|もう少し|ちょっと|少し|ちゃんと|うまく|いい感じに)*(直|なお|何とか|なんとか|どうにか|改善|調整|修正|選び直|選びなお)[^、。0-9]{0,4}$", in: whole.lowercased()),
           let cause = found[1], let fixed = action(in: cause, AutoEditOrder.reading(cause, isChange: true), tightens: tightens) { return fixed }
        // 「長くて退屈だから最後の5秒を切って」
        let asked = withoutReason(whole)
        let part = asked.isEmpty ? whole : asked
        if part != whole, let action = known(part, tightens: tightens) { return action }
        let text = plain(part)
        if let touch = touch(in: AutoEditOrder.withoutTitle(part)) { return .touch(touch) }
        if let found = groups("^(曲|bgm|音楽|音声?|声|字幕|テロップ|タイトル)(が|は|も)[^、。を]{1,14}(から|ので|んで)、?((全部|すべて)?(消し|外し|なくし|無くし|やめ|いらな|要らな|止め|切っ)[^、。を]{0,4})$", in: part.lowercased()),
           let subject = found[1], let fix = found[4] {
            let wish = subject + "を" + fix
            return action(in: wish, AutoEditOrder.reading(wish, isChange: true), tightens: tightens)
        }
        if let cut = reading.cuts.first { return .cut(cut) }
        if reading.wantsSong { return .song(nil) }
        guard reading.unread.isEmpty, reading.unsupported.isEmpty, reading.unclear.isEmpty, !reading.wantsAI,
              !AutoEditOrder.wantsRebuild(part) else { return nil }
        if let title = reading.title { return .title(title) }
        if AutoEditOrder.explicitlyRemovesMusic(part) { return .noSong }
        if let wants = reading.captions { return wants ? .captions : .noCaptions }
        let mood = AutoEditOrder.musicMood(part)
        if has(text, ["曲", "bgm", "音楽", "music", "song", "música", "canción"]),
           mood != nil || has(text, ["変え", "かえ", "替え", "換え", "変更", "別の", "違う", "ちがう", "ほかの", "他の", "合わない", "合ってない", "合っていない",
                                     "いまいち", "イマイチ", "微妙", "つけ", "付け", "入れ", "足", "加え", "追加", "があると", "があった",
                                     "change", "another", "different", "new", "add", "cambia", "otra", "pon", "troca", "outra", "coloca"]) {
            return .song(mood)
        }
        // 「もっと楽しい感じに」: 曲で雰囲気を変える
        if mood != nil, text.count <= 12, !text.hasSuffix("ない") { return .song(mood) }
        // 「インスタ用に縦で」
        return reading.touches.first.map { .touch($0) }
    }

    /// 「間を詰めて」「無言の所を切って」「2秒より長い無言は切って」「長すぎる間を詰めて」
    private static let tighter: String = {
        let span: String = #"\d+(\.\d+)?秒(くらい|ぐらい|ほど|近く)?(以上|超え?|を?(超|越|こ)え(る|た)|より(も)?長[いく])?"#
        let lasting: String = "(続|つづ|あ[っいる]|空)[^、。を]{0,4}"
        let long: String = "(長い|長すぎる|長過ぎる|長めの|余計な|余分な|無駄な|変な|\(span)(の|も)?(\(lasting))?)?"
        let quiet: String = "(無音|無言|沈黙|空白|((話|会話|しゃべり|喋り|トーク|言葉|セリフ|せりふ|文)(と(話|会話|言葉|セリフ|せりふ|文))?の)?(?<![秒分])間|(誰も|だれも|何も|なにも)?(話して|しゃべって|喋って)(い)?ない|黙って(い)?る|静かな)"
        let place: String = "((が|は|も)?(\(span)(\(lasting))?|長い|長すぎる|長過ぎる|\(lasting)))?(の)?(所|ところ|とこ|部分|場面|シーン|時間)?(を|は|が|も)?"
        /// 「無言が長すぎるから」「間が3秒を超えたら」
        let why: String = "((が|は|も)(長い|長すぎる|長過ぎる|長くて|長すぎて|多い|多すぎる|\(span))(から|ので|んで|し|ら|なら|場合は?|時は?|ときは?)?)?"
        let cut: String = "(もっと|もう少し|全部|すべて)?(詰め|つめ|切|カット|削|消|なくし|減ら|短く)(?!.{0,4}(すぎ|過ぎ|え[てた]|れ[てた]|った|て(い)?る$|ちゃった|てしまった))[^\\d]{0,6}$"
        let english: String = #"^(cut|remove|trim|drop|delete|tighten|shorten)( out| down| up)?( the| all| any)*( (long|longer|longest|awkward))? (silences?|silent parts?|pauses?|gaps?|dead air)( (that|which))?( (are|is|last|lasts))?"#
            + #"( ((longer|more|greater) than|over|above|of|lasting))*( (an?|half a|one|two|three|four|five|\d+(\.\d+)?)[ -]?(s|secs?|seconds?))?( or (more|longer))?$"#
        /// 「make the pauses shorter」「keep pauses under 1 second」
        let tighten: String = #"^(make|keep)( the| all| my)* (pauses|silences|gaps)( (a bit|a little|much|even|\d+(\.\d+)? ?(s|secs?|seconds?)))?( (shorter|tighter|short|tight|under|below|within|up to|max|less|than))+( (an?|half a|one|two|three|\d+(\.\d+)?)[ -]?(s|secs?|seconds?))?$"#
            + #"|^(the |those |these |my )?(pauses|silences|gaps|silent parts|quiet parts) (are|feel|seem) (way |a bit |a little |far |just )?too long$"#
            + #"|^(l[oa]s|[oa]s) (silencios|pausas|silêncios) (son|están|s[ãa]o|est[ãa]o) (muy|demasiado|muito) (larg|long)[oa]s$"#
            + #"|^(haz|deja|fa[cç]a|deixe|deixa)( los| las| os| as)? (silencios|pausas|silêncios) (m[áa]s|mais) (cort|curt)[oa]s( (que|do que) (un|um|\d+) segundos?)?$"#
        let latin: String = #"^(quita|elimina|recorta|acorta|corta|corte|tire|tira|remova|remove|encurta|encurte)( todos| todas)?( los| las| os| as)?( larg[oa]s| long[oa]s)? (silencios|pausas|silêncios)( larg[oa]s| long[oa]s)?"#
            + #"( que dur[ae][nm]| de| mais| m[áa]s| larg[oa]s| long[oa]s| maiores| mayores| do| que| a)*( (un|um|dos|dois|tres|três|\d+([.,]\d+)?) ?(s|segundos?))?( o m[áa]s| ou mais)?$"#
        return "^\(more)\(long)\(quiet)\(place)\(why)\(cut)|\(english)|\(tighten)|\(latin)"
    }()

    /// 曲を替えるだけの頼みか(「曲を変えて」「別の曲がいい」)。「ジャズに変えて」のような、選べない注文は含めない
    static func isSongChange(_ part: String) -> Bool {
        let text = plain(part)
        return songChanges.contains { groups($0, in: text) != nil }
    }

    private static let songChanges: [String] = {
        let other = "(違う|ちがう|別の|べつの|ほかの|他の|新しい|合う|次の)"
        let change = "(切り替え|切替え|取り替え|取り換え|入れ替え|差し替え|変え|替え|換え|かえ)(て|る|たい|て(み|ほしい|欲しい).*)?"
        return [
            "^\(song)(だけ)?(を|が|は|も)?(\(other)(の|もの|やつ|\(song))?(に|を|が)?)?(\(change)|変更|チェンジ|選び直(し|す|して)?|選びなお(し|す|して)?)$",
            "^\(song)(を|が|は|も)?\(other)(の|もの|やつ|\(song))?(に|を|が)?(いい|良い|よい)?$",
            // 「曲が暗いから変えて」「BGMが合わないから別のにして」
            "^\(song)(が|は)[^を、。]{1,14}?\(because)((\(other)(の|もの|やつ|\(song))?(に|を)?)?(\(change)|変更|チェンジ)|\(other)(の|もの|やつ|\(song))?(に|が|を)?(いい|良い|よい)?)$",
            "^((この|今の)?(動画|映像|場面|雰囲気|内容)に)?(もっと|ちゃんと)?(合う|合った|ぴったりの?|ピッタリの?)(感じの)?\(song)(に|を|が|で)?(\(change)|変更|つけて?|付けて?|入れて?|選んで|いい|良い|よい)?$",
            "^(もっと|もうちょっと|ほかに|他に)?(いい|良い|よい|違う|ちがう|別の|ほかの|他の)(感じの)?\(song)(は|が|も)?(ない|無い|ある|あります|ありますか|ないの|ないか|ありませんか?)$",
            "^(もっと|もうちょっと)(いい|良い|よい)(感じの)?\(song)(に|を|が|で)?(\(change)|変更|つけて?|付けて?|入れて?|選んで|いい|良い|よい)?$",
            "^(いい|良い|よい)(感じの)?\(song)(に|を|で)(\(change)|変更|つけて?|付けて?|入れて?|選んで)?$",
            "^i (don.?t|do not|didn.?t) like (the|this|that) (music|song|track)$", "^(other|next) (music|song|track)$",
            "^no me gusta( la| esta)? (música|canción)$", "^(não|nao) (gosto|gostei) d(a|essa|esta) (música|trilha)$",
            "^((動画|映像|場面|雰囲気|内容)(と|に))?\(song)(が|は|と|も)?(\(bit))(合わない|合って(い)?ない|違う|ちがう|いまいち|イマイチ|微妙|好きじゃない|嫌い?|いや)$",
            // 「曲がほしい」(plain で「ほしい」が取れる)「曲がない」
            "^\(song)(が|も)(ない|無い|足りない|必要|いる)?$",
            "^\(other)(感じの|雰囲気の)?\(song)(に|を|が|で)?(\(change)|変更|つけて?|付けて?|入れて?|いい|良い|よい|お?願い)?$",
            "^(change|switch|replace)( the| this| my)? (music|song|track)$", "^(try |use |pick |add |i want )?(another|a different|different|a new|new) (music|song|track)$",
            "^(the )?(music|song) (doesn't|does not) (fit|match)$",
            "^(cambia|cambiar)( la| de)? (música|canción)$", "^(pon |quiero )?otra (música|canción)$",
            "^(troca|trocar|troque|muda|mude|mudar)( a| de)? (música|trilha)$", "^(quero |coloca )?outra (música|trilha)$",
        ]
    }()

    private static func has(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }

    /// 合ったところ(0 番)と、() の中身
    static func groups(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = WordRule.made(pattern, ignoresCase: false),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in Range(match.range(at: index), in: text).map { String(text[$0]) } }
    }

    /// 言い方の違いをそろえる(「動画をもう少し短くしてください。」→「もう少し短く」)
    static func plain(_ raw: String) -> String {
        var text = AutoEditTalk.asStatement(raw.precomposedStringWithCompatibilityMapping.lowercased())
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        var again = true
        while again {
            again = false
            for ending in endings where text.hasSuffix(ending) && text.count > ending.count {
                // 「元に戻して」「書き出して」の「して」は、言葉の一部
                if ending == "して" || ending == "にして", ["戻して", "出して", "消して", "外して"].contains(where: { text.hasSuffix($0) }) { continue }
                // 「短くしたい」は「短く」。「書き出したい」「作り直したい」は、そのまま
                if ending == "したい", !text.hasSuffix("くしたい") { continue }
                text = String(text.dropLast(ending.count))
                again = true
            }
            for opening in openings where text.hasPrefix(opening) && text.count > opening.count {
                text = String(text.dropFirst(opening.count))
                again = true
            }
        }
        // 「hazlo más corto」「deixa mais claro」「ponlo en vertical」は、「más corto」「mais claro」「en vertical」(「deixe as pausas mais curtas」は、そのまま)
        text = text.replacingOccurrences(of: #"^(hazlo|hazla|ponlo|ponla|déjalo|que sea|que quede|deixa|deixe|faça|faz|fica) (?=(más|mais|menos|en|na|un poco|um pouco|muy|muito|bem) )"#, with: "", options: .regularExpression)
        // 「もう少し短いといいな」「短い方がいい」「もうちょっと明るかったら嬉しい」は、「短く」「明るく」
        text = text.replacingOccurrences(of: Self.wouldBeNice, with: "$1く", options: .regularExpression)
        // 「長くない方がいい」は「短く」。「前より長くなった」「暗くなってる」は、長い・暗いということ
        for (from, to) in Self.sameMeaning { text = text.replacingOccurrences(of: from, with: to, options: .regularExpression) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static let wouldBeNice = "(長|短|遅|速|早|明る|暗|大き|小さ|多|少な|濃|薄|細か|見やす|聞きやす|読みやす)(い(と|ほうが|方が)|かったら)(もっと)?(嬉しい|うれしい|助かる|助かります|ありがたい|いい|良い|よい|好き)(んだ|の)?(けど|のに|な|なあ|なぁ)*$"

    private static let sameMeaning: [(String, String)] = [
        ("長くない(方|ほう)が(いい|良い|よい|好き)$", "短く"), ("短くない(方|ほう)が(いい|良い|よい|好き)$", "長く"),
        ("(長|暗|うるさ|遅|見づら|見にく|聞きづら|聞きにく|小さ)くな(った|っちゃった|ってしまった|って(い)?る)$", "$1い"),
    ]

    private static let endings = [
        "お願いします", "おねがいします", "お願い", "ください", "下さい", "ほしいです", "ほしい", "欲しい", "です", "ね", "よ", "して", "にして",
        "もらえますか", "くれますか", "できますか", "なりますか", "もらえる", "くれる", "できる", "できない", "ならない", "なりませんか", "できませんか",
        "かも", "かな", "と思う", "気がする", "なんだけど", "んだけど", "だけど", "けど", "にしたい", "したい", " please", " por favor",
    ]
    private static let openings = [
        "この動画を", "この動画は", "この動画が", "この動画って", "動画を", "動画が", "動画は", "動画って", "全体を", "全体的に", "さっきより", "前より", "さっきよりも", "前よりも", "やっぱり", "やっぱ", "じゃあ", "それと", "それから", "そして", "あと", "次は", "今度は", "なんか", "とりあえず",
        "please ", "can you ", "could you ", "puedes ", "pode ",
    ]
    /// 頼みに添える言葉やつなぎの言葉だけか(「お願いします」「あと」)。読み飛ばす
    static func saysNothing(_ part: String) -> Bool {
        let text = plain(part)
        return courtesies.contains(text) || apologies.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    /// 「長くてすみません」「何度もごめんね」
    private static let apologies: [NSRegularExpression] = compiled(
        "^(長くて|長文で?|長くなって|何度も|たびたび|度々|細かくて|わがまま(ばかり)?(言って)?|しつこくて|注文(が)?多くて|無理(を)?言って|急で|急に|いろいろ(と)?|色々(と)?|お手数(を)?(かけて|おかけして)?)?(本当に|ほんとに|ほんと)?"
            + "(すみません|すいません|ごめん(なさい)?|申し訳(ない|ありません|ございません)|申し訳|失礼(します|しました)?)(でした)?$")

    private static let courtesies: Set<String> = [
        "お願いします", "おねがいします", "お願い", "よろしく", "よろしくお願いします",
        "あと", "それと", "それから", "そして", "じゃあ", "では", "やっぱり", "やっぱ", "やはり", "でも", "だけど", "ただ", "ただし", "できれば", "できたら", "次は", "今度は", "なんか", "とりあえず", "さらに", "ついでに", "はい", "うん", "うーん", "えっと", "正直", "この動画", "動画", "これ", "今の動画",
        "please", "also", "then", "and", "por favor", "también", "además", "também", "além disso",
    ]

    /// 頼みではなく、質問か(「どうやって保存するの?」)。「短くできますか?」は頼みとして読む
    static func isQuestion(_ raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard groups(#"(\?|(ます|です|んです)か。?|のか。?)$"#, in: text) != nil else { return false }
        if groups(#"どう|なぜ|なんで|いつ|どこ|何|なに|いくら|どれ|誰|だれ|\b(how|what|why|where|when|which|who|cómo|qué|dónde|cuándo|cuánto|cuál|como|o que|por que|onde|quando|quanto|qual)\b"#,
                  in: text) != nil { return true }
        // 「〜できますか?」「〜してもらえますか?」は、頼み
        return groups(#"(でき|もらえ|くれ|なり)(ますか|る|ない|ませんか)|(なら|しない)(ない)?|\b(can|could|would) you\b|\b(puedes|podrías|puede|pode|poderia)\b"#, in: text) == nil
    }

    /// 編集の頼みではない文(あいさつ・質問)への、短い返事。頼みなら nil。
    /// isRead: 頼みとして読めた所があるか(「30秒にするには?」は、30 秒で作る)
    static func reply(to raw: String, isRead: Bool = false) -> String? {
        let greetings: Set<String> = ["こんにちは", "こんばんは", "おはよう", "おはようございます", "はじめまして", "テスト", "てすと", "もしもし", "あ", "ああ", "あああ",
                                      "hi", "hello", "hey", "test", "hola", "olá", "oi"]
        if greetings.contains(plain(raw)) { return String(localized: "どんな動画にするか、書いてください。") }
        return !isRead && isQuestion(raw) ? String(localized: "質問には答えられません。したい編集を書いてください。") : nil
    }

    /// 大きな問いかけを 2 行にするときの、日本語の切れ目(「に」「を」などの後ろの、真ん中に近い所。「」の中では切らない)。
    /// 日本語でなければ nil(空白の所で切れるので、任せてよい)
    static func twoLines(_ text: String) -> String? {
        let characters = Array(text)
        var places: [Int] = []
        var depth = 0
        for (index, character) in characters.enumerated() {
            if character == "「" { depth += 1 }
            if character == "」" { depth -= 1 }
            if depth == 0, index > 0, index < characters.count - 1, "をにはので、".contains(character) { places.append(index + 1) }
        }
        let middle = Double(characters.count) / 2
        guard let place = places.min(by: { abs(Double($0) - middle) < abs(Double($1) - middle) }) else { return nil }
        return String(characters[..<place]) + "\n" + String(characters[place...])
    }

    /// 頼みの名前を並べる(「笑っている所」「転んだ所」。英語などでは “…”, “…”)。多くても 3 つ
    static func quoted(_ names: [String]) -> String {
        let shown = names.prefix(3).map { String(localized: "「\($0)」") }
        return shown.joined(separator: shown.first?.hasPrefix("「") == true ? "" : ", ")
    }

    /// この画面ではできない頼みへの一言
    static func outside(_ name: String) -> String {
        AutoEditOrder.found(name, #"画質|解像度|(?<![a-z0-9])4k(?![a-z0-9])|\b(quality|resolution)\b"#) ? String(localized: "画質は、書き出すときに選べます。")
            : String(localized: "「\(name)」は、編集画面でできます。")
    }

    /// どこのことか分からない頼み(「ここを切って」)への一言
    static func unclear(_ name: String) -> String {
        name.contains("残") || AutoEditOrder.refusal(in: name) == .leave ? String(localized: "残したい場面は、＋から選べます。")
            : String(localized: "「\(name)」は、時刻で書いてください。例: 10秒から15秒を切って")
    }

    /// 「もっと明るく」「曲を小さく」「縦にして」
    /// 「曲がうるさいから小さくして」「暗くて見えない」「音が小さいので直して」のように、わけから言ったときも
    static func touch(in part: String) -> Touch? {
        let text = plain(part)
        if let touch = plainTouch(text) { return touch }
        // 「暗くて顔が見えない」「音が小さすぎて聞こえない」「曲がうるさくて声が聞こえない」
        if let found = groups(cannotSee, in: text), let state = found[1], let how = found[2] {
            return plainTouch(state + (how.contains("すぎ") || how.contains("過ぎ") ? "すぎ" : "い"))
        }
        if let found = groups(soFix, in: text), let cause = found[1] { return plainTouch(cause) }
        guard let found = groups(whyTouch, in: text), let cause = found[1], let fix = found[3] else { return nil }
        let subject = groups("^(.{1,8}?)(が|は|も)", in: cause)?[1]
        let isNamed = AutoEditOrder.found(fix, "[をはが]")
        // 「画面が見づらいから明るくして」「うるさいから曲を小さくして」は、うしろの頼みの通りに
        if isNamed || subject.map({ AutoEditOrder.found($0, "^(この|今の|いまの)?(動画|映像|画面|全体|色|顔|夜|室内|外)$") }) != false {
            if let touch = plainTouch(fix) { return touch }
        }
        guard !isNamed, let touch = touch(in: cause) else { return nil }
        // 「曲がうるさいから小さくして」「うるさいから下げて」は、同じ向きのときだけ(「曲がうるさいから変えて」は、曲を替える)
        if [subject, "音"].contains(where: { $0.map { plainTouch($0 + "を" + fix) == touch } ?? false }) { return touch }
        return AutoEditOrder.found(fix, "^(直|なお|何とか|なんとか|どうにか|改善|調整)") ? touch : nil
    }

    private static func plainTouch(_ text: String) -> Touch? {
        touchPhrases.first { $0.1.contains(text) }?.0 ?? touchPatterns.first { groups($0.1, in: text) != nil }?.0
    }

    private static let soFix = "^(.{4,40}?),? (so|así que|então)( please| can you| could you)? (turn|lower|raise|change|fix|make|reduce|increase) (it|them|that)( (up|down))?$"
    private static let cannotSee = "^(.{1,12}?)(くて|すぎて|過ぎて|いから|いので|いんで|すぎるから|すぎるので)(全然|ぜんぜん|よく|あまり|あんまり|ほとんど|ちょっと|少し|何も|なにも|何が(何|なん)だか|(顔|声|曲|話|人|文字|何)(が|も)|何を?(言|い)って(い)?るか)*"
        + "(見え(ない|づらい|にくい)|見(づら|にく)い|見れない|聞こえ(ない|づらい|にくい)|聞き(取れない|取りづらい|取りにくい|づらい|にくい)|聞けない|(わか|分か)らない|耳が痛い|びっくりする)$"
    private static let whyTouch = "^(.{1,30}?(?:い|すぎ|すぎる|過ぎ|過ぎる|だ|です|ない))(なの?|ん)?(?:から|ので|んで)、?(.{1,14})$"

    /// ほかの頼みといっしょに書いた画面の形(「TikTok用に縦で30秒」)と、残りの文。「縦で撮った動画」は、撮り方のこと
    static func shape(in wish: String) -> (touch: Touch, rest: String)? {
        for (touch, pattern) in shapeWords {
            guard let range = wish.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { continue }
            return (touch, wish.replacingCharacters(in: range, with: " ").trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static let shapeWords: [(Touch, String)] = [
        (.shape(.portrait9x16), #"(縦|たて)(向き|長|型|画面|動画)?(で|に(して|する)?)(?!撮|とっ|なっ|並|写|映|走|揺|し|変)|(?<![\d:])9:16(?![\d:])(で|の)?|\bvertical\b|\bportrait (?=video|format|mode)"#),
        (.shape(.landscape16x9), #"(横|よこ)(向き|長|型|画面|動画)(で|に(して|する)?)(?!撮|とっ|なっ|並|写|映|し|変)|(横|よこ)(で(?=\s*\d)|にして)|(?<![\d:])16:9(?![\d:])(で|の)?|\bhorizontal\b|\blandscape (?=video|format|mode)"#),
        (.shape(.square), #"(正方形|スクエア)(で|に(して|する)?)(?!し|変)|(?<![\d:])1:1(?![\d:])(で|の)?|\bsquare (?=video|format)"#),
        (.shape(.portrait4x5), #"(?<![\d:])4:5(?![\d:])(で|の)?"#),
    ]

    /// 選んでもらっているときに、ボタンの代わりに書いた返事
    enum Answer: Equatable {
        case no, yes, free, ai, again
        /// どちらとも取れる(「いいです」)
        case unclear
    }

    static func answer(_ raw: String) -> Answer? {
        let text = plain(raw).replacingOccurrences(of: #"^(はい|うん|ええ|yes|sí|si|sim)[、,!\s]+(?=\S)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .punctuationCharacters)
        return answers.first { groups($0.1, in: text) != nil }?.0
    }

    /// 「やめて」「いらない」「このままでいい」
    static func cancels(_ raw: String) -> Bool { answer(raw) == .no }

    private static let answers: [(Answer, String)] = [
        (.no, "^(もういい(や)?|いいや|(もう)?(やめて?|やめる|やめます|やめとく|やめておく|やめておきます)|取りやめ|取り消し?(て)?|中止|ストップ|止めて?|止まって|キャンセル|なし|いらない)$"
            + "|^(いや|いいえ|いえ|だめ|駄目|違う|ちがう|嫌|いやだ|嫌だ|しない(で)?|しなくていい|作らない(で)?|作らなくていい|作り直さない(で)?|作り直さなくていい)$"
            + "|^((いま|今|この)の?まま|そのまま|元のまま)(で|に|が)?(いい|良い|よい|おk|ok|大丈夫|して(おいて)?)?$"
            + "|^((手で|自分で)?直した)?(所|ところ|とこ|部分|の)?(は|を|も)?(残し?(て)?(おいて)?|消さない(で)?|変えない(で)?|そのまま(で|に)?)$"
            + "|^(no|nope|stop|cancel|never ?mind|forget it|no thanks|leave it|keep it|leave it as it is|cancelar|cancela|para|déjalo|deixa|deixa pra lá|não|nao)$"),
        (.free, "^(無料|タダ|ただ)(で|の(方|ほう)(で)?)?(が)?(いい|良い|作って|作る|作り直して|作り直す|それで)?$|^(make it )?(for )?free$|^gratis$|^grátis$|^de graça$"),
        (.ai, "^ai(で|に|の方|のほう)?(が)?(いい|良い|作って|作る|作り直して|作り直す|頼んで|頼む|任せる|まかせる|まかせて|任せて)?$|^(with|use) (the )?ai$|^con (la )?ia$|^com (a )?ia$"),
        (.again, "^(もう一度|もう一回|もっかい|再度|再試行|リトライ|やり直し?(て)?|やってみて|試して)(やって|試して|作って|頼んで|送って|お願い)?$|^続き(を|から)?(作って|作る|やって|お願い)?$|^(try )?again$|^retry$|^otra vez$|^de novo$|^tentar de novo$|^reintentar$"),
        (.yes, "^(はい|うん|ええ|それで(いい|良い|ok|おk)?|(それ)?お願いします|おねがいします|お願い|いいから(作って|やって)?|構わない|かまわない|構いません|かまいません|問題ない|問題なし|了解|わかった|分かった|わかりました|分かりました"
            + "|作って|作って(いい|良い)|作り直して(いい|良い)?|作り直す|作る|進めて|進める|続けて|続ける|やって|ok|okay|オッケー|オーケー|おk|yes|yeah|yep|sure|go ahead|do it|make it|sí|si|vale|claro|adelante|hazlo|sim|pode|pode fazer|faça)$"),
        (.unclear, "^(いい|良い|よい|大丈夫|よし|うーん|どっちでも(いい)?|どちらでも(いい)?|どうしよう(かな)?)$"),
    ]

    static func cut(in part: String) -> Cut? {
        // 「最初の5秒は使わないで」は、切る頼み
        guard let refusal = AutoEditOrder.refusal(in: part) else {
            // 「just cut the first 5 seconds」の just は、そこだけを残すことではない
            let text = plain(part).replacingOccurrences(of: "^(\(onlyWords)) (?=(\(cutVerbs))\\b)", with: "", options: .regularExpression)
                .replacingOccurrences(of: "^((\(cutVerbs))( out| off)?) (\(onlyWords)) ", with: "$1 ", options: .regularExpression)
            return cutRange(text) ?? onlyTime(text).map { .allBut($0) }
        }
        return refusal == .without ? cutRange(plain(part), verbs: unused) : nil
    }

    private static let onlyWords = "only|just|solo|sólo|solamente|só|somente|apenas"
    private static let cutVerbs = "cut|remove|trim|drop|delete|skip|corta|quita|elimina|recorta|corte|tire|tira|remova"
    /// 「使わないで」「残さなくていい」
    private static let unused = "使わな|つかわな|残さな|見せな|入れな|出さな|流さな"

    /// 「最初の30秒だけ使って」「3分から5分の所だけ残して」「use only the first 30 seconds」の、残す所
    private static func onlyTime(_ text: String) -> Cut? {
        let used = #"(を|に|で)?(使(?!わな|いたくな).{0,6}|つか(?!わな|いたくな).{0,6}|残(?!さな|したくな).{0,6}|切り(取|抜|出).{0,6}|抜き出.{0,4}|見せ.{0,4}|いい|良い|ok|し)?$"#
        if let place = groups(#"^(.+?)(の(間|所|ところ|とこ|部分|場面|シーン))?(だけ|のみ)"# + used, in: text)?[1] { return cutRange(place + "を切って") }
        let latin = #"^(use |keep |leave |usa |deja |conserva |deixe |mantenha )?(only|just|solo|sólo|solamente|só|somente|apenas) (use |keep |usa |deja )?(.+)$"#
        return groups(latin, in: text)?[4].flatMap { cutRange("cut " + $0) }
    }

    /// 「最初の5秒は切らないで」「10秒から15秒は残して」の、切らない所。「最初の5秒だけ残して」は、ほかを切る頼みなので読まない
    static func keepTime(in part: String) -> Cut? {
        let text = plain(AutoEditOrder.plainApostrophes(part))
        let keeps = groups(#"残(?!さな)|キープ|そのまま|\b(keep|leave|conserva|mantén|mantenha|deixe)\b|^deja\b"#, in: text) != nil
        guard keeps || AutoEditOrder.refusal(in: part) == .leave, groups(#"だけ|のみ|\b(only|just|solo|só|apenas)\b"#, in: text) == nil else { return nil }
        let wish = text.replacingOccurrences(of: #"^(don't|dont|do not|never|no|não|nao|nunca) (lo |la |me )?|^(keep|leave|conserva|mantén|mantenha|deixe|deja) "#,
                                             with: "cut ", options: .regularExpression)
        return cutRange(wish, verbs: "切|カット|削|消|けさ|外|省|飛ば|取|抜|変|いじ|弄|触|さわ|残|キープ|そのまま")
    }

    /// 「最初の5秒を切って」「1分10秒から1分20秒を消して」
    private static func cutRange(_ raw: String, verbs: String = "切|カット|削|消|いらない|要らない|不要|飛ば|取って|なくし|\(unused)") -> Cut? {
        // 「1:10」は「1分10秒」。英語などの、打ち消したあとの形(「don't cut」「no cortes」)もそろえる
        let text = raw.replacingOccurrences(of: #"(\d+):(\d\d)"#, with: "$1分$2秒", options: .regularExpression)
            .replacingOccurrences(of: #"(\d+)分半"#, with: "$1分30秒", options: .regularExpression)
            .replacingOccurrences(of: #"\b(first|last) (?=(minute|second)$)"#, with: "$1 1 ", options: .regularExpression)
            // 「from 1 to 2 minutes」の 1 も、分
            .replacingOccurrences(of: #"\b(from|between|de|desde|entre) (\d+) (to|until|and|-|a|al|hasta|y|até|e) (?=\d+ ?(m|mins?|minutes?|minutos?)\b)"#,
                                  with: "$1 $2 minutes $3 ", options: .regularExpression)
            .replacingOccurrences(of: #"\b(el |o )?(primer|primeiro) minuto$"#, with: "primeros 1 minutos", options: .regularExpression)
            .replacingOccurrences(of: #"\b(el |o )?último minuto$"#, with: "últimos 1 minutos", options: .regularExpression)
            .replacingOccurrences(of: #"^cut (cut|remove|trim|drop|delete|skip|touch|change|cortes?|quites?|elimines?|recortes?|borres?|toques?|cambies|tires?|remova|apague)\b"#,
                                  with: "cut", options: .regularExpression)
            .replacingOccurrences(of: #"^(cut|remove|trim|drop|delete|skip|corta|quita|elimina|recorta|corte|tire|remova)( out)? (the|la|a) (part|section|bit|parte) (?=(from|between|de|del|entre) )"#,
                                  with: "$1 ", options: .regularExpression)
        let removes = #"\s*(を|は|が|も)?\s*(全部|絶対に?|必ず)?("# + verbs + ")"
        // 「頭を2秒切って」「終わりを3秒短く」も
        if let found = groups(#"^(最初|冒頭|はじめ|初め|始め|頭|出だし|出始め|最後|ラスト|終わり|おわり|末尾|後ろ|うしろ|お尻|おしり)(?:の|から|を)?\s*約?(?:(\d+)分(半)?)?(?:(\d+(?:\.\d+)?)\s*秒)?(間|くらい|ぐらい|ほど|だけ)?(?:"# + removes + "|(?:短く|縮め|詰め|つめ))", in: text),
           case let seconds = (found[2].flatMap(Double.init) ?? 0) * 60 + (found[3] == nil ? 0 : 30) + (found[4].flatMap(Double.init) ?? 0), seconds > 0 {
            return ["最後", "ラスト", "終わり", "おわり", "末尾", "後ろ", "うしろ", "お尻", "おしり"].contains(found[1] ?? "") ? .last(seconds) : .first(seconds)
        }
        let time = #"(?:(\d+)分)?(?:(\d+(?:\.\d+)?)秒?)?(?:目|くらい|ぐらい)?"#
        /// 分・秒の順に入っている時刻(秒)
        func seconds(_ times: [String?], _ first: Int) -> Double? {
            let minutes = times[first].flatMap(Double.init), rest = times[first + 1].flatMap(Double.init)
            return minutes == nil && rest == nil ? nil : (minutes ?? 0) * 60 + (rest ?? 0)
        }
        /// 分・秒・分・秒の順に入っている、始まりと終わり
        func between(_ times: [String?]) -> Cut? {
            guard let start = seconds(times, 0), let end = seconds(times, 2), end > start else { return nil }
            return .between(start, end)
        }
        /// 分・秒の順に入っている時刻から最後まで・最初からその時刻まで
        func after(_ times: [String?]?) -> Cut? { times.flatMap { seconds($0, 1) }.map { .between($0, .infinity) } }
        func before(_ times: [String?]?) -> Cut? { times.flatMap { seconds($0, 1) }.flatMap { $0 > 0 ? .first($0) : nil } }
        let place = #"(?:の(?:間|所|ところ|とこ|部分|場面|ほう|方))?"#
        if let found = groups("^" + time + #"\s*(?:から|〜|~|-)\s*"# + time + "(?:まで)?" + place + removes, in: text),
           let cut = between(Array(found[1...4])) { return cut }
        // 「1分以降を切って」「1分から最後までいらない」「30秒より後ろをカット」
        let ending = #"\s*(?:(?:から|〜|~|-)\s*(?:最後|ラスト|終わり|おわり|末尾|後ろ|うしろ|後|あと|先)(?:まで)?|以降|以後|より(?:も)?(?:後ろ|うしろ|後|あと|先))"#
        if let cut = after(groups("^" + time + ending + place + "(?:ずっと)?" + removes, in: text)) { return cut }
        // 「開始から30秒までを切って」「30秒より前はいらない」
        let opening = #"^(?:最初|冒頭|はじめ|初め|始め|頭|出だし|出始め|開始|スタート)\s*(?:から|の|〜|~|-)?\s*"#
        if let cut = before(groups(opening + time + #"\s*(?:まで)?"# + place + removes, in: text)) { return cut }
        let untilThen = #"\s*(?:より(?:も)?(?:前|まえ|手前)|以前|まで(?=[をは]|の(?:間|所|ところ|とこ|部分|場面)))"#
        if let cut = before(groups("^" + time + untilThen + place + removes, in: text)) { return cut }
        // 「後半はいらない」「最初の半分を切って」
        if let half = groups(#"^(?:(前半|(?:最初|はじめ|初め|始め|頭)の半分)|後半|(?:最後|ラスト|終わり|おわり|後ろ|うしろ)の半分)"# + place + removes, in: text) {
            return half[1] == nil ? .share(0.5, 1) : .share(0, 0.5)
        }
        // 「cut from 10 to 15 seconds」「corta de 0:10 a 0:15」。「cut 10 to 15 seconds」は、切る長さのことかもしれないので読まない
        let latin = #"(?:(\d+)(?:分| ?(?:m|mins?|minutes?|minutos?)\b)\s*(?:(?:and|y|e) )?)?(?:(\d+(?:\.\d+)?)\s*(?:秒|s|secs?|seconds?|segundos?)?)?"#
        // 「cut everything after 1 minute」「corta de 1:00 hasta el final」「corte do início até 0:30」「cut the second half」
        let verb = #"^(?:cut|remove|trim|drop|delete|skip|corta|quita|elimina|recorta|corte|tire|remova)(?: out| off)?(?: everything| all| todo| tudo)?"#
        if let cut = after(groups(verb + #"(?: (?:lo |o )?que (?:hay|está|viene|vem))? (?:after|past|después de|despues de|depois de|a partir de)(?: the| los| dos| el| o)? "# + latin + "(?: mark)?$", in: text)) { return cut }
        if let cut = after(groups(verb + "(?: from| de| desde)? " + latin + #"\s*(?:(?:to|until|till|through|hasta|até|a|al|ao|-) (?:the |el |o )?(?:very )?(?:end|final|fin|fim)|on|onwards?|forward|en adelante|em diante)$"#, in: text)) { return cut }
        if let cut = before(groups(verb + "(?: before| antes de| antes dos?)(?: the| los)? " + latin + "(?: mark)?$", in: text)) { return cut }
        if let cut = before(groups(verb + #"(?: from| de| desde| do| del)?(?: the| el| o)? (?:start|beginning|inicio|principio|comienzo|início|começo) (?:to|until|till|through|up to|hasta|até|a|al) "# + latin + "$", in: text)) { return cut }
        if let half = groups(verb + #"(?: the| la| a)? (?:(first|1st|primera|primeira)|second|2nd|last|other|segunda|última|otra|outra) (?:half|mitad|metade)$"#, in: text) {
            return half[1] == nil ? .share(0.5, 1) : .share(0, 0.5)
        }
        if let found = groups(#"^(?:cut|remove|trim|drop|delete|skip|corta|quita|elimina|recorta|corte|tire|remova)(?: out)?( from| between| de| desde| entre)?\s+"#
                              + latin + #"\s*(?:to|until|and|-|a|al|hasta|y|até|e)\s*"# + latin + "$", in: text),
           found[1] != nil || (found[2] != nil && found[4] != nil), let cut = between(Array(found[2...5])) { return cut }
        if let found = groups(#"^(?:cut|remove|trim|drop|delete|skip)(?: out| off)?(?: the)? (first|last) (\d+(?:\.\d+)?) ?(?:s|secs?|seconds?|(m|mins?|minutes?))$"#, in: text),
           let time = found[2].flatMap(Double.init), time > 0 {
            let seconds = found[3] == nil ? time : time * 60
            return found[1] == "last" ? .last(seconds) : .first(seconds)
        }
        if let found = groups(#"^(?:cut|trim|remove)(?: out| off)? (\d+(?:\.\d+)?) ?(?:s|secs?|seconds?) (?:from|off|at)(?: of)? the (start|beginning|end)$"#, in: text),
           let seconds = found[1].flatMap(Double.init), seconds > 0 {
            return found[2] == "end" ? .last(seconds) : .first(seconds)
        }
        if let found = groups(#"^(?:cut|corta|quita|elimina|recorta|corte|tire|remova)(?: los| os)? (primeros|últimos|primeiros) (\d+(?:\.\d+)?) (?:segundos|(minutos))$"#, in: text),
           let time = found[2].flatMap(Double.init), time > 0 {
            let seconds = found[3] == nil ? time : time * 60
            return found[1] == "últimos" ? .last(seconds) : .first(seconds)
        }
        return nil
    }

    /// 決まった言い方(plain でそろえたあとの形)
    private static let phrases: [(Action, Set<String>)] = [
        (.thanks, ["良くなった", "よくなった", "だいぶ良くなった", "だいぶよくなった", "かなり良くなった", "かなりよくなった", "ありがとう", "ありがと", "ありがとうございます", "ありがとうございました", "いい", "良い", "いい感じ", "良い感じ", "すごく良い", "すごくいい", "最高", "完璧", "すごい", "ばっちり", "バッチリ",
                   "いいじゃん", "良いじゃん", "いいじゃない", "いいかんじ", "素晴らしい", "すばらしい", "ナイス", "さすが", "気に入った", "気に入りました", "好き", "うまい", "上手",
                   "大丈夫", "問題ない", "十分", "面白い", "おもしろい", "楽しい", "悪くない", "終わり", "おわり", "おしまい", "終了", "that's perfect", "this is perfect", "it's perfect", "i love it", "i like it", "awesome", "good", "very good", "that's good",
                   "that's great", "this is great", "cool", "amazing", "beautiful", "wow", "me encanta", "muy bien", "adorei", "amei", "muito bom", "ficou ótimo",
                   "ok", "okay", "オッケー", "オーケー", "thanks", "thank you", "great", "perfect", "nice", "love it", "looks good",
                   "gracias", "genial", "perfecto", "me gusta", "obrigado", "obrigada", "ótimo", "perfeito", "gostei",
                   "it's good", "it's great", "it's nice", "it's fine", "it's ok", "it's okay", "it looks good", "looks great", "looks nice", "not bad", "i love this", "i like this",
                   "me gusta mucho", "está bien", "está muy bien", "está genial", "es genial", "gostei muito", "está bom", "ficou bom", "ficou muito bom", "ficou legal"]),
        (.undo, ["やめて", "やめる", "取りやめ", "キャンセル", "元に戻す", "元に戻して", "もとに戻して", "戻す", "戻して", "前に戻して", "ひとつ前に戻して", "1つ前に戻して", "さっきのに戻して", "取り消し", "取り消す", "取り消", "取り消して",
                 "cancel", "never mind", "nevermind", "cancelar", "cancela", "undo", "undo it", "go back", "deshacer", "deshazlo", "desfazer", "desfaça"]),
        (.export, ["書き出す", "書き出し", "書き出して", "保存", "保存する", "書き出したい", "保存したい", "これで保存", "これで書き出す", "これで完成", "完成", "これでいい", "これでok", "これで十分", "これで大丈夫", "これで完璧", "これで満足", "これで決まり", "これで決定", "export", "export it", "save", "save it", "exportar", "guardar", "salvar"]),
        (.cuts, ["切った場面", "カットした場面", "切った所", "切ったところ", "カットした所", "切った場面を見せて", "切った場面を見る", "カットした場面を見せて",
                 "cut scenes", "show cut scenes", "escenas cortadas", "cenas cortadas"]),
        (.restart, ["最初から作り直", "最初から作り直す", "はじめから作り直す", "はじめから作り直", "最初からやり直", "はじめからやり直", "最初からやり直す", "やり直す", "作り直す", "作り直",
                    "start over", "empezar de nuevo", "começar de novo"]),
        (.quick(.shorter), ["短く", "もっと短く", "もう少し短く", "もうちょっと短く", "ちょっと短く", "少し短く", "短め", "短めに",
                            "shorter", "make it shorter", "a bit shorter", "make it a bit shorter", "más corto", "un poco más corto", "mais curto", "um pouco mais curto"]),
        (.quick(.longer), ["長く", "もっと長く", "もう少し長く", "もうちょっと長く", "ちょっと長く", "少し長く", "長め", "長めに",
                           "longer", "make it longer", "a bit longer", "make it a bit longer", "más largo", "un poco más largo", "mais longo", "um pouco mais longo"]),
        (.quick(.faster), ["テンポよく", "もっとテンポよく", "テンポ良く", "もっとテンポ良く", "テンポを上げて", "テンポ上げて", "もっとサクサク", "サクサク",
                           "faster", "faster pace", "speed it up", "speed up", "pick up the pace", "snappy", "snappier", "make it faster", "make it snappy", "make it snappier",
                           "más rápido", "mais rápido", "ágil", "más ágil", "mais ágil"]),
        (.quick(.slower), ["ゆったり", "もっとゆったり", "ゆっくり", "もっとゆっくり", "テンポを落として", "テンポを下げて",
                           "slower", "slower pace", "relaxed", "more relaxed", "make it slower", "make it more relaxed", "más lento", "mais lento", "mais devagar",
                           "relajado", "más relajado", "tranquilo", "más tranquilo", "mais tranquilo"]),
        (.quick(.shorter), ["too long", "it's too long", "demasiado largo", "muito longo"]),
        (.quick(.longer), ["too short", "it's too short", "demasiado corto", "muito curto"]),
        (.quick(.faster), ["too slow", "it's too slow", "demasiado lento", "muito lento"]),
        (.quick(.slower), ["too fast", "it's too fast", "demasiado rápido", "muito rápido"]),
    ]

    /// 言い方がいろいろあるもの。「長い」は「長すぎる」の意味で、「もっと長い」は「長くして」の意味で書かれる
    private static let patterns: [(Action, String)] = {
        let time = "\(more)((動画|映像|全体)の)?(尺|時間|長さ)"
        /// 「長くて退屈」「短くて物足りない」。後ろに続くのは、同じ向きの頼みだけ(「長くて退屈だから30秒にして」は、30 秒の方を読む)
        let because = "(から|ので|んで|けど)、?"
        let unwelcome = AutoEditTalk.complaint + "((?!\(because))[^0-9、。]){0,8}"
        let the = "(が|で|ので)?(お?願い|おねがい|頼む)?"
        let fixes = "(直|なお|何とか|なんとか|どうにか).{0,4}"
        let shorter = "^\(bit)(だるい|遅い|(だらだら|もたもた|ダラダラ|モタモタ)[^、。]{0,6})(から|ので)、?\(more)(短く|縮め).{0,4}$|^((話|しゃべり|喋り|トーク|会話|\(time))(が|は|も|を)?)?(\(bit)長くて\(unwelcome)(\(because)(\(more)(短く|縮め(て)?|カット|削).{0,4}|\(fixes))?)?|\(more)(短く|縮め(て)?)|\(bit)長(い|\(over))|\(more)短(い|め)\(better)|(もっと|もう少し|もうちょっと)短い(の|やつ)?\(the)|\(bit)長く(し|なり)?\(over))$"
        let longer = "^(\(time)(が|は|も|を)?)?(\(bit)短くて\(unwelcome)(\(because)(\(more)(長く|伸ばし?(て)?|のばし?(て)?).{0,4}|\(fixes))?)?|\(bit)足りない|\(more)(長く|伸ばし?(て)?|のばし?(て)?)|\(bit)短(い|\(over))|\(more)長(い|め)\(better)|(もっと|もう少し|もうちょっと)長い(の|やつ)?\(the)|\(bit)(短く(し|なり)?|切り|カットし|削り)\(over))$"
        let dull = "^\(more)(" + AutoEditOrder.dullPlaces + ")(を|は|が)?(もっと|全部|すべて)?(切|カット|削|消|省|除|なくし|減ら|短く|詰め|多).{0,8}$"
        /// 「見どころだけにして」「面白い所だけ使って」: できあがりから、いい所だけを残す(短くする)
        let best = "^\(more)(見どころ|見所|ハイライト|(いい|良い|よい|面白い|おもしろい|大事な|大切な|重要な|必要な|おいしい)(所|ところ|とこ|シーン|場面|部分))(だけ|のみ)(を|に|で)?(残(し(て)?|す)?|使(って|う|い)?|つな(いで|げて)|見せ(て)?|集め(て)?|まとめ(て)?|抜き出し(て)?|切り(取|抜)(って|いて))?$"
        let dullLatin = "^(cut|remove|trim|skip|delete|quita|elimina|corta|tira|corte|remova)( out)?( all)?( the| las| as)? (" + AutoEditOrder.dullPlaces + ")$"
        let tempo = "(テンポ|スピード|展開|(場面の)?切り?替え|カット)(が|は|を|も)?"
        /// 「〜すぎて見づらい」「〜から疲れる」のような、わけ
        let glad = "(?!.{0,6}(いい|良い|よい|好き|最高|気に入|見やす|楽し))"
        /// 「テンポが悪いから30秒にして」「速いから曲を変えて」は、うしろの頼みを読む
        let reason = "\(glad)((?![0-9]|半分|倍|最初|最後|冒頭|ラスト|(曲|bgm|音楽|字幕|テロップ|タイトル|題名)[をはにも]).){1,16}"
        let why = "((て|から|ので|し|んで)\(reason))?"
        /// 「間を詰めすぎ」「間が消えてる」
        let gone = "(無音|無言|沈黙|間|静かな(所|ところ|とこ|部分))(を|が|は|も|まで)?\(bit)((詰め|つめ|切り|カットし|削り|消し|なくし|減らし)\(over)|(消え|(な|無)くなっ|切れ|切られ|カットされ|削られ|消され)(て(い)?る|た|ちゃった|てしまった)|詰まりすぎ)"
        let cutCount = "(カット|切り?替え)(の数)?(が|は|を|も)?"
        /// 「1つの場面」「ひとつひとつのカット」「ワンシーン」(「弟の場面」は別)
        let oneCut = "((1|一|ひと)つ((1|一|ひと)つ)?の|(1|一|ワン)|(全部|全体|それぞれ)の)?(カット|場面|シーン)(が|は|を|も)?"
        let gap = "((話|会話|しゃべり|喋り|トーク|言葉|セリフ|せりふ|文)(と(話|会話|言葉|セリフ|せりふ|文))?の)?間"
        let wantsFast = "\(more)(速く|早く|(テンポ|スピード)(だけ)?(を|が|も|は)?(速く|早く|良く|よく|上げて?|アップ))|(テンポ|スピード)(だけ)?(を|が|も|は)?\(more)(速く|早く|上げて?|アップ|2倍(に|で)?|倍(に|で)?)|\(tempo)\(more)(速く|早く|(速|早)め(に|で)?)"
            + "|\(cutCount)(\(more)(増やし?(て)?|多く|多め(に|で)?|短く|短め(に|で)?|細かく)|\(bit)少(ない|な\(over)))"
        let isSlow = "\(tempo)\(bit)(悪い|遅い|おそい|遅\(over))|\(bit)(遅い|おそい|遅\(over)|だるい|もたもたする|モタモタする|だらだら(する|して(い)?る)|ダラダラ(する|して(い)?る)|間延び(する|してる|している)?)"
            + "|\(gap)が\(bit)(長い|長\(over)|多い|多\(over)|空(いて(い)?る|き\(over)|く))|\(oneCut)\(bit)(長(い|\(over)|くて\(reason))|\(more)(短く|短め(に|で)?))|\(tempo)\(bit)(落とし|下げ|遅くし|ゆっくりし)\(over)|\(bit)(ゆっくり|ゆったり)し?\(over)"
            + "|\(cutCount)\(bit)(減らし\(over)|長(い|\(over)))|\(tempo)\(bit)(遅|長|少な|悪)くて\(reason)"
        let wantsSlow = "\(more)(ゆっくり|ゆったり)め?(に|と|で)?|(テンポ|スピード)(だけ)?(を|が|も|は)?\(more)(落と(し(て)?|す)?|下げ(て|る)?|ゆっくり|遅く)|\(tempo)\(more)(ゆっくり(に)?|ゆったり|遅く|長く|長め(に|で)?)|\(cutCount)\(more)(減らし?(て)?|少なく|少なめ(に|で)?)"
            + "|\(oneCut)\(more)(長く|長め(に|で)?)|\(more)(間|余韻)(を|が)\(more)(空け|あけ|開け|取|とっ|入れ|作|残|持たせ|足し|ほしい|足りない).{0,3}"
        let isFast = "(\(bit)|\(tempo)\(bit))((速|早)(い|\(over))|せわしない|慌ただしい|せかせか(し(て(い)?る)?|する)?)|\(tempo)\(bit)(速|早|多|細か|短)くて\(reason)"
            + "|\(oneCut)\(bit)短(い|\(over)|くて\(reason))|\(cutCount)\(bit)(多い|多\(over)|短い|短\(over)|細かい|細か\(over))|詰め\(over)|間が\(bit)(ない|無い|短い|短\(over)|足りない)|\(gone)"
            + "|\(tempo)\(bit)(上げ|速くし|早くし)\(over)|\(bit)(速くし|早くし|(サクサク|さくさく)し?|テンポが?(良|よ))\(over)|\(cutCount)\(bit)(増やし|多くし)\(over)"
        /// 「es muy largo」「está muito lento e chato」
        let is3 = "((el|este|o|esse) v[íi]deo )?((es|está|é|esta|ficou|quedó) (muy |demasiado |muito |un poco |um pouco |algo |bastante |meio |bem )?|(muy|demasiado|muito|un poco|um pouco|algo|bastante|meio) )"
        let itIs = "((it|this|that|(the|this|my) (video|movie|clip|edit))( i|.?)s )?(just |still |kind of |a bit |a little |way |much |far )*"
        /// 「it's long」「a bit long」(「long」だけでは、どちらの意味か分からない)
        let quite = "((it|this|that|(the|this|my) (video|movie|clip|edit))( i|.?)s (just |still )?(a bit |a little |a little bit |kind of |kinda |pretty |really |quite |rather |very |so )?|(just |still )?(a bit|a little|a little bit|kind of|kinda|pretty|quite|rather|very) )"
        let and = "( (and|y|e) (too |a bit |muy |muito )?\(latinDull))?"
        let undo = "^(さっき|前|まえ|元|もと|ひとつ前|一つ前|1つ前)(の|に)?(ほう|方|やつ|まま|動画)?(が|で)?(いい|良い|よい|よかった|良かった|好き|戻す|戻し(て|たい)?)$|^戻し(て|たい)$"
            // 「前の方が短くてよかった」
            + "|^(さっき|前|まえ|元|もと)の?(ほう|方|やつ)が[^、。]{0,10}(よかった|良かった|いい|良い|好き|好きだった|まし(だった)?|マシ(だった)?)$"
        let cutPlace = "(さっき|前に|勝手に)?(切|カットし|削|消し|外し)(った|た|ちゃった)(場面|所|ところ|とこ|部分|シーン|もの|やつ)"
        let cuts = "^(\(cutPlace)(を|は|が)?(全部|すべて|もう一度)?(見せ.{0,2}|見たい|見る|見れる|確認.{0,3}|どこ.{0,3}|教えて|戻.{0,4}|復活.{0,3}|直.{0,2})?"
            + "|(動画|映像|話|最後)?(が|は)?途中で(終わって|切れて)(い)?る"
            + "|.{0,12}(所|ところ|とこ|部分|場面|シーン|話|言葉|セリフ|会話)(が|も|まで)?(途中で|勝手に|全部)?(切れて(い)?る|切れた|切れちゃった|(切ら|カットさ|消さ)れ(て(い)?る|た)|なくなって(い)?る|なくなった|消えて(い)?る|消えた|抜けて(い)?る))$"
        let wasteful = "^\(more)(無駄|ムダ|むだ|いらない(所|ところ|部分|場面)|余計な(所|ところ|部分|場面))(が|を)?\(bit)(多い|多\(over)|省|切|カット|削|なくし|無くし).{0,6}$"
        let cutsLatin = "^(show( me)?|see|bring back|restore|put back)( me)?( what you| what was| the| all the)? (cut|cuts|removed|deleted)( parts?| scenes?| clips?| bits?)?$|^what did you (cut|remove)$"
        let restart = "^((全部|ぜんぶ|全体)(を)?)?(もう一度|もう一回|もっかい|最初から|はじめから|初めから|一から|ゼロから)?(作り直|作りなお|つくりなお|やり直|やりなお)(す|し|したい)?$"
            + "|^(もう一度|もう一回|もっかい|新しく|一から|ゼロから)作(って|る|り)?$"
        /// 「短くて見やすくして」は頼みで、「短くて面白くない」は困っていること
        let praise = "((わかり|分かり|見|観|聞き)やす(い|かった)|助か(る|ります|った|りました)|ちょうど(いい|良い|よい)|(見応え|見ごたえ)(が)?(ある|あった|あり)|感動(する|した|しました|的)"
            + "|(楽し|面白|おもしろ|かわい|可愛)(い|かった)|楽しめ(る|た)|かっこ(いい|良い|よい|よかった|良かった)|最高|好き|気に入(った|りました|って(い)?る)|飽きない|(いい|良い)感じ)(だった|でした|だ)?"
        let happy = "^(すごく|とても|めっちゃ|めちゃくちゃ|本当に|ほんとに|かなり)(いい|良い|よい|最高|完璧|好き|すごい|きれい|綺麗)$|^(この|今の|いまの)(曲|bgm|音楽|字幕|動画|感じ)(が|は|も|で)?(すごく|とても)?(いい|良い|最高|好き|気に入った|気に入りました|完璧)$"
            + "|^(曲|bgm|音楽|字幕|動画)(は|も|が)(最高|好き|気に入った|気に入りました|完璧)$"
            // 「短くてわかりやすい」「長くて見応えがある」
            + "|^((この|今の|いまの)?(曲|bgm|音楽|字幕|動画|テンポ)(が|は|も)?)?((長|短|速|早)くて|テンポが(よ|良)くて|ゆっくりで|ゆったりして(い)?て)(すごく|とても|すごい)?\(praise)$|^\(bit)(長|短|速|早|遅)いけど(すごく|とても|まあ)?(\(praise)|いい|良い|大丈夫|ok|問題ない|十分|気にならない)$"
            + "|^(すごく|とても|めっちゃ|めちゃくちゃ|本当に|ほんとに|ほんと)?(感動し|泣け|泣い|楽しかっ|面白かっ|おもしろかっ|よかっ|良かっ)(た|ました|る)$"
            + "|^(この|今の|いまの)?(演奏|歌声?|声|音声?|音質)(が|は|も)?(すごく|とても|だいぶ|ずいぶん)?((いい|良い|よい|きれい|綺麗|最高|完璧)|(よく|良く|きれいに|綺麗に|聞きやすく)なった|聞きやすい)$"
            + "|^(すごく|とても)?(いい|良い|最高の|素敵な|すてきな)(曲|bgm|音楽|動画|映像|仕上がり)(だ|になった|になりました)?$"
        let backSong = "^(さっき|前|まえ|元|もと|ひとつ前|一つ前|1つ前|最初)の\(song)(に|が|の(方|ほう)が)?(戻し?|戻す|戻して|いい|良い|よい|よかった|良かった|好き)$"
            + "|^(go back to |use |bring back )?(the )?(previous|old|last) (music|song|track)( was better| again)?$|^(vuelve a |pon )?la (música|canción) anterior$|^(volta (a|à|para a) |coloca )?a (música|trilha) anterior$"
        let share = "^(カメラロール|写真(アプリ)?|アルバム|スマホ|iphone|端末)に?(保存|書き出).{0,3}$"
            + "|^(インスタ(グラム)?|tiktok|ティックトック|youtube|ユーチューブ|sns|ライン|line|ストーリーズ?|リール)?(に|へ|で)?(投稿|シェア|共有|アップロード|ダウンロード)(し|する|したい)?$"
            + "|^(share|post|download)( it| this| the video)?$"
        return [
            (.previousSong, backSong), (.thanks, happy), (.export, share), (.cuts, cuts), (.cuts, cutsLatin), (.quick(.shorter), shorter), (.quick(.longer), longer), (.quick(.shorter), dull), (.quick(.shorter), best), (.quick(.shorter), dullLatin), (.quick(.shorter), wasteful),
            // 「もう少しテンポがほしい」「テンポ感が足りない」
            (.quick(.faster), "^\(more)(テンポ|スピード)感?(が|を)(足りない|ない|無い|出し|出す)?$"),
            (.quick(.shorter), "^(\(itIs)too |\(quite))long\(and)$"), (.quick(.longer), "^(\(itIs)too |\(quite))short\(and)$"),
            (.quick(.faster), "^(\(itIs)too |\(quite))slow\(and)$"), (.quick(.slower), "^(\(itIs)too |\(quite))fast\(and)$"),
            (.quick(.shorter), "^\(is3)(larg|long)[oa]\(and)$"), (.quick(.longer), "^\(is3)(cort|curt)[oa]\(and)$"),
            (.quick(.faster), "^\(is3)lent[oa]\(and)$"), (.quick(.slower), "^\(is3)r[áa]pid[oa]\(and)$"),
            (.quick(.slower), "^(\(wantsSlow)|(\(isFast))\(why))$"), (.quick(.faster), "^(\(wantsFast)|(\(isSlow))\(why))$"),
            (.undo, undo), (.restart, restart),
        ]
    }()

    private static let song = "(曲|bgm|音楽)"
    private static let bit = "(ちょっと|少し|すこし|まだ|やや|けっこう|結構|かなり|もう)?"
    private static let more = "(もっと|もう少し|もうちょっと|もうちょい|ちょっと|少し|すこし|まだ|かなり)?"
    private static let over = "(すぎ|過ぎ)(る|ます|た|て(い)?る)?"
    private static let better = "(の|ほう|方|くらい)?(が|で)?(いい|良い|よい|好き|ok|大丈夫)"

    /// 音をきれいにする頼み。「周りの音を消して」は声だけを残し、「雑音を消して」は、その動画に合わせる
    private static let cleanPatterns: [(Touch, String)] = {
        let less = "(を|は|が|も)?\(more)(全部|できるだけ|なるべく)?((消|け)(し|す|して)?|(取|と)(って|る|り除(いて|く))|除(いて|去)|(軽減|低減|カット)(して|する)?"
            + "|減ら(して|す)?|へら(して|す)?|(抑|おさ)えて?|弱(く|めて?)|(な|無)く(して|す)?|(な|無)し(で|に)?|(いら|要ら)ない|不要|小さく|下げて?)$"
        let there = "(が|は|も)?\(bit)(ひどい|多い|大きい|うるさい|気になる|目立つ|邪魔|じゃま|入って(い)?る|残って(い)?る|ある|する|聞こえる)$"
        // 「声がきれい」「声が聞きやすい」は、ほめているだけ
        let clear = "(を|は|が|も)?\(more)(((きれい|綺麗|キレイ|クリア|クリーン)(な(音|音声|声))?|鮮明|いい音|良い音)に|(よ|良)く)(直して?|なおして?)?$"
        let easy = "(を|は|が|も)?\(more)((聞き|聴き)(取り|とり)?|聞こえ)やすく$"
        let hard = "(が|は|も)?\(bit)(聞き|聴き)(づらい|にくい|苦しい)$"
        let tidy = "(を|は|も)?\(more)(整え|ととのえ)て?$"
        let only = "だけ(を|に|が)?(残(して|す)?|聞こえるように)?$"
        let noises = "(の?(雑音|ノイズ))(\(less)|\(there))"
        let others = "以外(の(音|雑音|ノイズ))?\(less)"
        let around = "((周り|まわり|周囲|後ろ|うしろ|背景|外)の(音|騒音|ざわざわ)|背景音|環境音|生活音|騒音|雑踏(の音)?|ざわざわ|(ガヤガヤ|がやがや)|((車|電車|バイク|飛行機|工事)の音))"
        let noise = "((風|かぜ)の音|風切り音|(エアコン|空調|換気扇|冷蔵庫|パソコン|ファン)の音|((周り|まわり|後ろ|背景|風|動画|映像|音|音声|録音|マイク|全体)の?)?(雑音|ノイズ)"
            + "|ホワイトノイズ|「?(サー|ザー|シャー|ブーン|ジー)ー*」?(っていう|という|って)?(音|雑音|ノイズ)?)"
        let recorded = "((録音|録画|撮影)した|撮った)?"
        let playing = "\(recorded)((生)?演奏|歌声?|ライブ|(ピアノ|ギター|バイオリン|ドラム|ベース|サックス|フルート|トランペット|ウクレレ|三味線|琴|吹奏楽|合唱|楽器|バンド)(の(音|演奏))?)(の音)?"
        let voice = "((人|自分|私|僕|俺)の)?(声|話し声|会話|セリフ|ナレーション)"
        return [
            (.clean(.voice), "^\(more)\(around)(\(less)|\(there))"
                + "|^\(more)\(voice)(\(only)|\(others)|\(clear)|\(easy)|\(hard)|\(tidy)|\(noises)|(を|が)?\(more)(くっきり|はっきり(させて|聞こえるように)?|際立たせて|目立たせて)$)"
                + "|^\(more)(話|しゃべり|喋り|トーク)(\(clear)|\(easy)|\(hard))"),
            (.clean(.music), "^\(more)\(playing)(\(only)|\(others)|\(clear)|\(easy)|\(hard)|\(tidy)|\(noises)|(の)?音質(を|は)?\(more)(上げて?|よく|良く)$)"),
            (.clean(nil), "^\(more)\(noise)(\(less)|\(there))|^(ノイズ(キャンセル|キャンセリング|リダクション)|ノイキャン)(を|も)?(して|かけて|入れて)?$"
                + "|^\(more)\(recorded)(動画の)?(音|音声|サウンド|録音)(\(clear)|\(easy)|\(hard)|\(tidy))|^(\(more)(聞き|聴き)やすく|\(bit)(聞き|聴き)(づらい|にくい))$"
                + "|^(動画の)?音質(を|は|が)?(\(more)(上げて?|あげて?|よく|良く|改善|(整|ととの)えて?|きれいに|綺麗に)|\(bit)(悪い|わるい|ひどい))$"
                + "|^(音|音声|声)(が|は)?\(bit)(悪い|わるい|こもって(い)?る|こもる)$"),
        ]
    }()

    private static let touchPatterns: [(Touch, String)] = {
        let picture = "\(more)((画面|映像|全体|色|色味)(を|が|は|も)?)?"
        let size = "(の(音量?|ボリューム|大きさ))?(を|が|は|も)?"
        let music = "\(more)(曲|音楽|bgm)\(size)"
        let voice = "\(more)(声|話し声|話|しゃべり|喋り)\(size)"
        let sound = "\(more)((動画|全体)の)?(音声|音量|音|ボリューム)(を|が|は|も)?"
        let up = "\(more)(大きく|大きめ(に|で)?|上げて?)|\(bit)(小さい|(小さ(くし|くなり)?|下げ)\(over)|聞こえない)"
        let down = "\(more)(小さく|小さめ(に|で)?|下げて?|落として?|控えめ(に|で)?)|\(bit)(大きい|(大き(くし|くなり)?|上げ)\(over)|うるさい|うるさ\(over))"
        let turn = "(向き|長|動画|画面)?(に|で)(変えて?|変更)?$"
        let ratio = "((画面|動画|比率|サイズ|アスペクト比|縦横比)(を|は)?)?"
        // 「it's a bit dark」「the music is too loud」「está oscuro」「la música está muy alta」
        let much = "(way |just |still )*(too |a bit |a little |kind of |very |really |quite |pretty |so )?"
        let english = "(it|this|that|(the|my) (video|movie|picture|image|footage|clip))( i|.?)s \(much)|(too|a bit|a little|way too|kind of|very|really) "
        let latinIs = "(((el|o) v[íi]deo|la imagen|a imagem) )?((est[áa]|es|se ve|é|ficou|quedó) (muy |demasiado |muito |un poco |um pouco |bastante |meio )?|(muy|demasiado|muito|un poco|um pouco) )"
        let latinMusic = "(la música|a música|la canción) (est[áa]|es|é|suena) (muy |demasiado |muito |un poco |um pouco |bastante )?"
        return [
            (.brighter, "^(\(english))dark( to see( anything)?)?$|^\(latinIs)(oscur|escur)[oa]$"), (.darker, "^(\(english))bright$"),
            (.quieterMusic, "^(the |my )?(music|song)( i|.?)s \(much)(loud|noisy)$|^\(latinMusic)(alt[oa]|fuerte)$"),
            (.louderMusic, "^(the |my )?(music|song)( i|.?)s \(much)(quiet|low|soft)$|^\(latinMusic)baj?x?[oa]$"),
            (.brighter, "^\(picture)(\(more)明るく|\(bit)暗(い|く(し|なり)\(over)|\(over)))$|^明るさ(を|は|も)?\(more)(上げ|あげ|強く|足し)(?!すぎ|過ぎ|しすぎ).{0,2}$|^明るさ(を|は|が)?\(bit)(下げ|さげ|落とし|抑え|足りな)(い|\(over))$"),
            (.darker, "^\(picture)(\(more)暗く|\(bit)(明る(く(し|なり))?\(over)|まぶしい|眩しい))$|^明るさ(を|は|も)?\(more)(下げ|さげ|落と(?!しすぎ|し過ぎ)|抑え|控えめ)(?!すぎ|過ぎ).{0,2}$|^明るさ(を|は|が)?\(bit)(上げ|あげ|強(くし)?|足し)\(over)$"),
            (.vivid, "^彩度(を|は|も)?\(more)(上げ|あげ|強く)(?!すぎ|過ぎ|しすぎ).{0,2}$|^\(picture)(\(more)(鮮やかに?|くっきり|カラフルに|濃く)|\(bit)薄い)$"),
            (.mono, "^(白黒|モノクロ)(に|で)?$"),
            // 「何を言ってるか分からない」「i can't hear the voice because of the music」
            (.louderVoice, "^(全然|ぜんぜん|よく|あまり|あんまり)?聞(こえ|き取れ)(ない|づらい|にくい)$|^(何|なに)(を|て|って)?(言|い|しゃべ|喋|話し)って(い)?るか(全然|ぜんぜん|よく|あまり)?(わからない|分からない|聞き取れない|聞こえない)$"),
            (.quieterMusic, "^(i |we |you )?(can.?t|cannot|can not|couldn.?t) (really )?hear .{2,30} (because of|over|with) the (music|song)$"),
            (.louderVoice, "^(i |we |you )?(can.?t|cannot|can not|couldn.?t) (really )?hear (the |my |his |her |their )?(voices?|speech|talking|him|her|them|me|us|anything|it|what (he|she|they|i|we|you)(.?s|.?re| is| are| am)? (say(s|ing)?|said|talk(s|ing)? about))$"),
            (.quieterMusic, "^\(music)(\(down))$"),
            (.louderMusic, "^\(music)(\(up))$"),
            (.louderVoice, "^\(voice)(\(up)|\(bit)(聞こえにくい|聞き取れない|聞き取りにくい|聞き取りづらい|聞こえづらい))$"),
            (.louder, "^\(sound)(\(up)|\(bit)聞こえにくい)$"),
            (.quieter, "^(\(sound)(\(down))|\(bit)うるさい|\(more)静かに)$"),
            (.mute, "^(曲|音楽|bgm)だけ(に|で|が(いい|良い)|(を)?(流|残)(し|す)?(て)?)?$|^((動画|元|もと|映像|撮影)の)?(音|音声|声|話し声)(だけ)?(を|は)?(全部|すべて)?(消(し|す|して)?|ミュート|なし(で|に)?|無し(で|に)?|いらない|要らない|オフに?|なくして?|切って?)$|^(ミュート|無音)(に|で)?$"),
            (.shape(.portrait9x16), "^((画面|動画|向き)を?)?(縦|たて)\(turn)|^(縦|たて)(向き|長)?(の)?(動画|画面)(で|に)?$|^\(ratio)9:16(に|で)?$"),
            (.shape(.landscape16x9), "^((画面|動画|向き)を?)?(横|よこ)\(turn)|^(横|よこ)(向き|長)?(の)?(動画|画面)(で|に)?$|^\(ratio)16:9(に|で)?$"),
            (.shape(.square), "^((画面|動画|形)を?)?(正方形|真四角|四角|スクエア)\(turn)|^\(ratio)1:1(に|で)?$"),
            (.shape(.portrait4x5), "^\(ratio)4:5(に|で)?$"),
        ] + cleanPatterns
    }()

    private static let touchPhrases: [(Touch, Set<String>)] = [
        (.brighter, ["brighter", "make it brighter", "too dark", "it's too dark", "más claro", "más brillante", "mais claro", "mais brilhante"]),
        (.darker, ["darker", "make it darker", "too bright", "it's too bright", "más oscuro", "mais escuro"]),
        (.vivid, ["more vivid", "more colorful", "make it more vivid", "make it more colorful", "más colorido", "mais colorido", "mais vivo"]),
        (.mono, ["black and white", "make it black and white", "blanco y negro", "en blanco y negro", "preto e branco", "em preto e branco"]),
        (.quieterMusic, ["lower the music", "turn down the music", "turn the music down", "quieter music", "music is too loud", "the music is too loud",
                         "baja la música", "música más baja", "abaixa a música", "abaixe a música", "música mais baixa"]),
        (.louderMusic, ["raise the music", "turn up the music", "turn the music up", "louder music", "music is too quiet", "the music is too quiet",
                        "sube la música", "música más alta", "aumenta a música", "aumente a música", "música mais alta"]),
        (.louderVoice, ["louder voice", "louder voices", "make the voice louder", "i can't hear the voice", "sube la voz", "voz más alta", "aumenta a voz", "voz mais alta"]),
        (.louder, ["louder", "make it louder", "turn it up", "more volume", "más volumen", "más fuerte", "mais alto", "mais volume"]),
        (.quieter, ["quieter", "make it quieter", "turn it down", "too loud", "it's too loud", "menos volumen", "más bajo", "mais baixo", "menos volume"]),
        (.mute, ["mute", "mute it", "mute the video", "no sound", "without sound", "sin sonido", "silencia el video", "sem som", "sem áudio"]),
        (.shape(.portrait9x16), ["vertical", "make it vertical", "portrait", "en vertical", "na vertical"]),
        (.shape(.landscape16x9), ["horizontal", "make it horizontal", "landscape", "en horizontal", "na horizontal"]),
        (.shape(.square), ["square", "make it square", "cuadrado", "quadrado"]),
        (.clean(.voice), ["clearer voice", "clear voice", "make the voice clearer", "make the voice clear", "isolate the voice", "only the voice", "keep only the voice",
                          "voice only", "just the voice", "clean up the voice", "clean up my voice", "enhance the voice", "make the voice easier to hear", "make the voice easier to understand",
                          "remove background sounds", "remove the background sounds", "remove the background sound",
                          "voz más clara", "aclara la voz", "haz la voz más clara", "solo la voz", "deja solo la voz", "limpia la voz", "mejora la voz", "quita el sonido de fondo", "quita los sonidos de fondo",
                          "voz mais clara", "deixa a voz mais clara", "deixe a voz mais clara", "só a voz", "deixa só a voz", "deixe só a voz", "limpa a voz", "limpe a voz", "melhora a voz", "melhore a voz",
                          "tira o som de fundo", "tire o som de fundo", "remova o som de fundo"]),
        (.clean(.music), ["clean up the performance", "clean up the singing", "clean up the vocals", "make the singing clearer", "make the vocals clearer", "make the performance clearer",
                          "make the performance sound better", "limpia el canto", "mejora el canto", "limpia la actuación", "mejora el sonido de la actuación",
                          "limpa o canto", "melhora o canto", "limpa a apresentação", "melhora o som da apresentação"]),
        (.clean(nil), ["remove noise", "remove the noise", "remove background noise", "remove the background noise", "reduce noise", "reduce the noise",
                       "reduce background noise", "reduce the background noise", "get rid of the noise", "get rid of the background noise", "noise reduction", "noise cancelling",
                       "noise cancellation", "enhance the audio", "enhance the sound", "less noise", "less background noise", "too noisy", "it's too noisy", "too much noise", "denoise",
                       "clean up the audio", "clean up the sound", "clean the audio", "clean the sound", "better audio", "better sound", "improve the audio", "improve the sound",
                       "remove the wind", "remove wind noise", "remove the wind noise", "remove the hiss", "remove the hum",
                       "quita el ruido", "quitar el ruido", "quita el ruido de fondo", "elimina el ruido", "elimina el ruido de fondo", "reduce el ruido", "reduce el ruido de fondo", "quita los ruidos", "reducción de ruido", "menos ruido",
                       "limpia el audio", "limpia el sonido", "mejora el audio", "mejora el sonido", "quita el viento",
                       "tira o ruído", "tire o ruído", "tira o ruído de fundo", "remove o ruído", "remova o ruído", "remova o ruído de fundo", "reduz o ruído", "reduza o ruído", "reduz o ruído de fundo", "tira os ruídos", "redução de ruído", "menos ruído",
                       "limpa o áudio", "limpe o áudio", "limpa o som", "limpe o som", "melhora o áudio", "melhore o áudio", "melhora o som", "melhore o som", "tira o vento"]),
    ]

    // MARK: - 会話に出す短い文

    /// できあがりの下に出す、頼んだことの結果(多くても 3 つ)。できなかったことを先に出す
    struct Row: Identifiable, Equatable {
        var id: Int
        var text: String
        var result: AutoEditReport.Request.Result
    }

    /// 頼まれたのに、できなかったこと(多くても 2 つ)。できたことは、動画を見れば分かるので並べない(全部は「くわしい結果」)
    static func rows(_ requests: [AutoEditReport.Request]) -> [Row] {
        let order: [AutoEditReport.Request.Result] = [.notDone, .partly, .notMine]
        var rows: [Row] = []
        for result in order {
            for (index, item) in requests.enumerated() where item.result == result {
                let text = item.request.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !rows.contains(where: { $0.text == text }) else { continue }
                rows.append(Row(id: index, text: text, result: result))
            }
        }
        return Array(rows.prefix(2))
    }

    /// 作っている間の一言。title は、言葉を文字にしているなど、いま時間のかかっていることの名前(無ければ nil)
    static func workingText(fraction: Double?, usesAI: Bool, title: String? = nil) -> String {
        if let title { return title }
        let done = fraction ?? 0
        if usesAI {
            if done < 0.22 { return String(localized: "動画を確認しています。") }
            if done < 0.42 { return String(localized: "残す場面を選んでいます。") }
        } else {
            if done < 0.08 { return String(localized: "動画を確認しています。") }
            if done < 0.45 { return String(localized: "見どころを探しています。") }
        }
        return done < 0.8 ? String(localized: "動画をつないでいます。") : String(localized: "仕上げています。")
    }

    /// AI の答えを待っている間は、どこまで進んだか分からないので、進み具合を出さない
    static func shownFraction(_ fraction: Double?, usesAI: Bool) -> Double? {
        guard let fraction, !(usesAI && fraction >= 0.22 && fraction < 0.4) else { return nil }
        return min(1, max(0, fraction))
    }

    static func headline(seconds: Double, original: Double) -> String {
        guard seconds.isFinite, original.isFinite, seconds < original * 0.97 else { return String(localized: "できました。") }
        return fitted(seconds)
    }

    static func fitted(_ seconds: Double) -> String {
        String(localized: "\(AutoEditOrder.durationText(max(1, seconds.rounded())))にまとめました。")
    }

    /// 頼まれた長さに届かなかったときの一言(だいたい届いていれば nil)
    static func shortfall(asked: Double, actual: Double) -> String? {
        guard asked > 0, actual.isFinite, actual < asked - max(2, asked * 0.06) else { return nil }
        return String(localized: "\(AutoEditOrder.durationText(asked))には届かず、\(AutoEditOrder.durationText(max(1, actual.rounded())))です。")
    }

    static func done(_ change: AutoEditTalk.QuickChange) -> String {
        switch change {
        case .shorter: return String(localized: "短くしました。")
        case .longer: return String(localized: "長くしました。")
        case .faster: return String(localized: "テンポを上げました。")
        case .slower: return String(localized: "ゆったりにしました。")
        }
    }

    static func cannot(_ change: AutoEditTalk.QuickChange) -> String {
        switch change {
        case .shorter: return String(localized: "これ以上は短くできません。")
        case .longer: return String(localized: "戻せる場面が、もうありません。")
        case .faster: return String(localized: "これ以上は、間を詰められません。")
        case .slower: return String(localized: "これ以上は、間を足せません。")
        }
    }

    /// 直す前と後で、見て分かる違いが無いか(クリップの印は作り直すたびに変わるので、使っている所と見た目で比べる)
    static func looksSame(_ before: ProjectSnapshot, _ after: ProjectSnapshot) -> Bool {
        guard before.clips.count == after.clips.count else { return false }
        let sameClips = zip(before.clips, after.clips).allSatisfy { old, new in
            ClipOrigin.key(old) == ClipOrigin.key(new)
                && abs(old.startTime - new.startTime) < 0.05 && abs(old.endTime - new.endTime) < 0.05
                && old.filter == new.filter && old.transition == new.transition && old.speed == new.speed
                && old.isMuted == new.isMuted && old.audio == new.audio && old.geometry == new.geometry
        }
        return sameClips && before.audio == after.audio && before.canvas == after.canvas
            && before.subtitles.map(\.text) == after.subtitles.map(\.text) && before.subtitleStyle == after.subtitleStyle
            && before.textClips.map(\.text) == after.textClips.map(\.text) && before.titleCards.map(\.title) == after.titleCards.map(\.title)
            && before.videoEffects.count == after.videoEffects.count && before.narration.count == after.narration.count
    }

    /// タイトルを付ける・替える・消す。settings: 作ったときの設定(題名の出し方は、スタイルに合わせる)。
    /// opening: 「流行りの作り方」で、始まりに出した文字
    static func titled(_ snapshot: ProjectSnapshot, _ wish: TitleWish, settings: AutoEditSettings, opening: UUID?) -> ProjectSnapshot {
        var result = snapshot
        switch wish {
        case .unclear:
            break
        case .remove:
            result.titleCards.removeAll { $0.start < 0.5 }
            result.textClips.removeAll { $0.id == opening }
        case .set(let title):
            if let opening, let index = result.textClips.firstIndex(where: { $0.id == opening }) {
                result.textClips[index].text = title
                result.textClips[index].text = TextRenderer.brokenBetweenWords(
                    result.textClips[index], canvasSize: CompositionBuilder.renderSize(for: result, purpose: .preview))
            } else if let index = result.titleCards.firstIndex(where: { $0.start < 0.5 }) {
                result.titleCards[index].title = title
            } else {
                result.titleCards.insert(AutoEditor.titleCard(title, settings: settings), at: 0)
            }
        }
        return result
    }

    /// タイトルの頼みを、作ったときの決めごとに入れる(元の動画から作り直しても、同じタイトルで作るように)。
    /// replacesOpening: 「流行りの作り方」で始まりに出した文字を、替えたか
    static func remember(_ wish: TitleWish, replacesOpening: Bool, settings: inout AutoEditSettings, trend: inout TrendPick) {
        guard wish != .unclear else { return }
        var title = ""
        if case .set(let text) = wish { title = text }
        settings.titleText = replacesOpening ? "" : title
        settings.addTitleCard = !replacesOpening && wish != .remove
        if replacesOpening || wish == .remove { trend.title = title }
    }

    /// 頼まれた時刻の所が、元の動画のどこか(元素材上の秒)。keeps: 切るのではなく、残す所か
    static func hints(for cuts: [Cut], in snapshot: ProjectSnapshot, keeps: Bool = false) -> [AutoEditShotHint] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        guard !cuts.isEmpty, let total = layout.last?.end else { return [] }
        return cuts.flatMap { $0.ranges(in: total, keeps: keeps) }.flatMap { range in
            zip(snapshot.clips, layout).compactMap { clip, place -> AutoEditShotHint? in
                let start = max(range.start, place.start), end = min(range.end, place.end)
                guard end > start + 0.05 else { return nil }
                let times = [clip.sourceTime(atOutputOffset: start - place.start), clip.sourceTime(atOutputOffset: end - place.start)]
                return AutoEditShotHint(clipID: clip.id, start: times.min() ?? 0, end: times.max() ?? 0)
            }
        }
    }

    // MARK: - 直しのときに AI に見せる、いまの並び

    /// いまの動画のクリップが、元の動画(base)のどこから来たか(元素材上の秒)
    static func presentCut(_ clips: [Clip], in base: [Clip]) -> [AutoEditShotHint] {
        ClipOrigin.assign(clips, to: base).enumerated().compactMap { index, origin in
            guard let origin, base.indices.contains(origin), !clips[index].isStill else { return nil }
            return AutoEditShotHint(clipID: base[origin].id, start: clips[index].startTime, end: clips[index].endTime)
        }
    }
}

private extension ProjectSnapshot {
    mutating func changeColors(_ change: (inout ColorAdjustments) -> Void) {
        for index in clips.indices {
            var color = clips[index].filter.adjustments
            change(&color)
            clips[index].filter.adjustments = color
        }
    }

    mutating func scaleVoice(by factor: Float) {
        for index in clips.indices where clips[index].hasAudio && !clips[index].isMuted {
            clips[index].audio.volume = min(2, clips[index].audio.volume * factor)
        }
    }

    mutating func scaleMusic(by factor: Float) {
        if audio.bgmURL != nil { audio.bgmVolume = min(1, audio.bgmVolume * factor) }
        for index in narration.indices where narration[index].isMusic {
            narration[index].volume = min(1, narration[index].volume * factor)
        }
    }
}

// MARK: - 画面に渡すもの

/// 会話の画面で押したこと
enum AutoEditChatAction: Equatable {
    case send(String)
    /// 「おまかせ」「30 秒で」など、押すだけの頼み
    case suggest(AutoEditChatSuggestion)
    case makeWithAI, makeFree, stop, retry, addPoints
    case pickStyle, pickKeeps, sponsor, details, report, restart
    case removePick(AutoEditChatPick.Kind)
    case quick(AutoEditTalk.QuickChange)
    case undo, cuts, doubts, export
    /// 見どころの行: できあがりの、この秒から再生する
    case play(Double)
    /// 頼むのをやめて、いまのできあがりに戻る
    case forget
}

/// 最初の問いかけの下のボタン(「おまかせ」と、その下に並べる 2 個)。どれも、押すとすぐ作り始める
enum AutoEditChatSuggestion: String, Identifiable {
    case automatic, short, half, snappy
    var id: String { rawValue }

    /// 「おまかせ」の下に並べるもの。forClip: クリップ 1 つのときか
    static func chips(forClip: Bool) -> [AutoEditChatSuggestion] {
        forClip ? [.half, .snappy] : [.short, .snappy]
    }

    var label: String {
        switch self {
        case .automatic: return String(localized: "おまかせ(無料)")
        case .short: return String(localized: "30秒で")
        case .half: return String(localized: "半分に")
        case .snappy: return String(localized: "テンポよく")
        }
    }
}

/// 送る前に選んだもの(入力欄の上に出る。✕ で外せる)
struct AutoEditChatPick: Identifiable, Equatable {
    enum Kind: String { case style, part, keeps, length, settings }
    var kind: Kind
    var text: String
    var id: String { kind.rawValue }
}

struct AutoEditChatWork: Equatable {
    var text: String
    /// nil なら、どこまで進んだか分からない
    var fraction: Double? = nil
    var canStop = true
}

/// 「AI で作る」と「無料で作る」
struct AutoEditChatOffer: Equatable {
    /// ボタンに出すポイント(「130ポイント」「最大 540ポイント」)。nil なら AI には頼めない
    var price: String? = nil
    /// 何を送るか(AI に頼めるとき)
    var note: String? = nil
    /// アプリだけでも作れるか(AI にしかできない頼みだけなら false。押しても何も変わらないボタンを出さない)
    var canMakeFree = true
    /// 無料で作ると、入らない頼み(「「笑っている所」は入りません。」)
    var freeNote: String? = nil
    /// 残す場面を自分で選べるか(AI に頼めないとき)
    var canPickKeeps = false
    /// 頼むのをやめて、いまのできあがりに戻れるか
    var canForget = false
}

/// できあがりに残っている見どころ 1 つ(押すと、そこから再生する)
struct AutoEditShownMoment: Identifiable, Equatable {
    var id: Int
    var text: String
    /// できあがりの秒
    var time: Double
}

struct AutoEditChatResult: Equatable {
    var before: Double
    var after: Double
    /// 頼まれたのに、できなかったこと
    var rows: [AutoEditChat.Row] = []
    /// AI が残した見どころ(多くても 2 つ)
    var moments: [AutoEditShownMoment] = []
    /// 切った場面の数
    var cuts = 0
    /// 切るか迷って残した所の数
    var doubts = 0
    var canUndo = false
    /// 「AI で作り直す」の値段(出さないときは nil)
    var aiPrice: String? = nil
}
