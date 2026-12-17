import Foundation

// =====================================================================
// おまかせ編集の会話(依頼 → 選んで答える質問(多くても 3 つ)→ まとめ → 作る)の中身。画面は AutoEditTalkViews。
//   - かんたん自動(無料): 長さ・テンポ・並べ方の決まった質問。依頼の文から読み取れたものは聞かない
//   - AI が中身を見る(ポイント): 長さと、AI が場面の一覧を読んで作った質問(サーバーの POST /v1/autoedit/ask。2 つまで)
//   - できあがったあとの「もう少し短く」などの直し(followUp)
// =====================================================================

struct AutoEditTalk: Equatable {
    /// 答えを選ぶと何が変わるか
    enum Effect: Equatable {
        case none
        /// 長さ(秒。0 = 全部使う)
        case length(Double)
        case automaticLength
        case pace(AutoEditPace)
        case storyOrder(AutoEditStoryOrder)
        /// 必ず残す場面
        case keep([AutoEditShotHint])
        /// 使わない場面(AI カットに文で伝える)
        case drop([AutoEditShotHint])
    }

    struct Choice: Identifiable, Equatable {
        var label: String
        var detail: String = ""
        var effect: Effect = .none
        var id: String { label }
    }

    struct Question: Identifiable, Equatable {
        var id: String
        var text: String
        var choices: [Choice]
        /// 絵で見せる場面
        var scene: AutoEditShotHint? = nil
    }

    struct Answer: Equatable {
        var question: Question
        var text: String
        var effect: Effect = .none
    }

    static let lengthID = "length"
    static let paceID = "pace"
    static let orderID = "order"

    /// 依頼の文(できあがったあとの直しのときは、直しの文)
    var request = ""
    /// 直しのとき: 前に作ったときに AI に渡した文
    var previousOrder = ""
    var isFollowUp = false
    var isStarted = false
    /// 書いた文を読み取っている間(終わるまで答え・作るを受け付けない)
    var isReading = false
    /// AI が質問を考えている間
    var isThinking = false
    /// 「あとはおまかせ」を押した
    var isSkipped = false
    var questions: [Question] = []
    var answers: [Answer] = []

    enum Phase: Equatable {
        case request, reading, asking, thinking, summary
    }

    var current: Question? { answers.count < questions.count ? questions[answers.count] : nil }

    var phase: Phase {
        if !isStarted { return .request }
        if isReading { return .reading }
        if isSkipped { return .summary }
        if current != nil { return .asking }
        return isThinking ? .thinking : .summary
    }

    /// 答えで決まった、必ず残す場面
    var keeps: [AutoEditShotHint] {
        answers.flatMap { answer -> [AutoEditShotHint] in
            if case .keep(let shots) = answer.effect { return shots }
            return []
        }
    }

    // MARK: - 決まった質問

    /// 無料でも聞ける質問。依頼の文で決まっているもの(knows…)は聞かない
    static func fixedQuestions(footage: Double, vertical: Bool, clipCount: Int, usesAI: Bool, automaticTarget: Double,
                               knowsLength: Bool, knowsPace: Bool, knowsOrder: Bool) -> [Question] {
        var result: [Question] = []
        if !knowsLength { result.append(lengthQuestion(footage: footage, vertical: vertical, usesAI: usesAI, automaticTarget: automaticTarget)) }
        // AI が中身を見るときは、テンポや並べ方より中身のことを聞く
        guard !usesAI else { return result }
        if !knowsPace {
            result.append(Question(id: paceID, text: String(localized: "どんな雰囲気にしますか?"), choices: [
                Choice(label: String(localized: "テンポよく"), detail: String(localized: "短いカットでどんどん進む"), effect: .pace(.fast)),
                Choice(label: String(localized: "ゆったり"), detail: String(localized: "1 つの場面を長めに見せる"), effect: .pace(.slow)),
                Choice(label: String(localized: "おまかせ"), effect: .pace(.normal)),
            ]))
        }
        if !knowsOrder, clipCount > 1 {
            result.append(Question(id: orderID, text: String(localized: "どの場面から始めますか?"), choices: [
                Choice(label: String(localized: "いちばんの見どころから"), effect: .storyOrder(.hookFirst)),
                Choice(label: String(localized: "撮った順のまま"), effect: .storyOrder(.chronological)),
                Choice(label: String(localized: "おまかせ"), effect: .storyOrder(.auto)),
            ]))
        }
        return result
    }

    static func lengthQuestion(footage: Double, vertical: Bool, usesAI: Bool, automaticTarget: Double) -> Question {
        let automatic = usesAI ? String(localized: "中身を見て、ちょうどよい長さに")
                               : String(localized: "約 \(AutoEditOrder.durationText(automaticTarget.rounded()))")
        var choices = [Choice(label: String(localized: "おまかせ"), detail: automatic, effect: .automaticLength)]
        let usual: [Double] = vertical ? [15, 30, 60] : [60, 180, 600]
        for seconds in usual where seconds < footage * 0.9 {
            choices.append(Choice(label: AutoEditOrder.durationText(seconds), effect: .length(seconds)))
        }
        choices.append(Choice(label: String(localized: "全部使う"), detail: String(localized: "間や言い直しだけ詰める"), effect: .length(0)))
        return Question(id: lengthID, text: String(localized: "長さはどれくらいにしますか?"), choices: choices)
    }

    // MARK: - AI に渡す文

    /// AI カットに渡せる文の長さ(サーバーの aiCut.js の MAX_ORDER_CHARS と同じ)
    static let maxOrderCharacters = 1500

    /// 依頼と、質問への答えを 1 つの文にする(長さは別に渡すので入れない)。clipIDs はスナップショットのクリップの順
    func orderText(clipIDs: [UUID]) -> String {
        var lines: [String] = []
        let wish = request.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFollowUp {
            if !wish.isEmpty { lines.append(String(localized: "作り直しの希望: \(wish)")) }
        } else if !wish.isEmpty {
            lines.append(wish)
        }
        for answer in answers where answer.question.id != Self.lengthID {
            // 「おまかせ」は何も決めていないので渡さない
            if answer.effect == .none && answer.text == String(localized: "おまかせ") { continue }
            if answer.effect == .pace(.normal) || answer.effect == .storyOrder(.auto) { continue }
            var line = "\(answer.question.text) → \(answer.text)"
            if case .drop(let shots) = answer.effect {
                let ranges = shots.compactMap { shot -> String? in
                    guard let index = clipIDs.firstIndex(of: shot.clipID) else { return nil }
                    return String(format: "clip %d: %.1f-%.1fs", locale: Locale(identifier: "en_US_POSIX"), index, shot.start, shot.end)
                }
                if !ranges.isEmpty { line += " [remove " + ranges.joined(separator: ", ") + "]" }
            }
            lines.append(line)
        }
        let latest = String(lines.joined(separator: "\n").prefix(Self.maxOrderCharacters))
        // 直しを重ねて長くなったら、新しい希望を残して前の文を削る
        let room = Self.maxOrderCharacters - latest.count - 1
        guard isFollowUp, !previousOrder.isEmpty, room > 0 else { return latest }
        return latest.isEmpty ? String(previousOrder.prefix(room)) : String(previousOrder.prefix(room)) + "\n" + latest
    }

    /// 結果の画面に出す前に、AI 向けの場面の番号([remove clip …])を消す
    static func withoutClipMarks(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*\[remove clip[^\]]*\]?"#, with: "", options: .regularExpression)
    }

    // MARK: - できあがったあとの直し

    /// 押すだけで頼める直し(言葉を読み直さないので、どの言語でも同じに効く)
    enum QuickChange: String, CaseIterable, Identifiable {
        case shorter, longer, faster, slower
        var id: String { rawValue }
        var label: String {
            switch self {
            case .shorter: return String(localized: "もう少し短く")
            case .longer: return String(localized: "もう少し長く")
            case .faster: return String(localized: "テンポよく")
            case .slower: return String(localized: "ゆったり")
            }
        }
        var pace: AutoEditPace? {
            switch self {
            case .faster: return .fast
            case .slower: return .slow
            case .shorter, .longer: return nil
            }
        }
        func length(current: Double, footage: Double) -> Double? {
            switch self {
            case .shorter: return AutoEditTalk.shorter(current)
            case .longer: return AutoEditTalk.longer(current, footage: footage)
            case .faster, .slower: return nil
            }
        }
    }

    private static func shorter(_ current: Double) -> Double { max(5, (current * 0.7).rounded()) }
    private static func longer(_ current: Double, footage: Double) -> Double { min(max(5, footage), (current * 1.4).rounded()) }

    /// 直しの文から、新しい長さ(秒。0 = 全部使う)を決める。長さのことを言っていなければ nil
    static func followUpLength(_ text: String, current: Double, footage: Double) -> Double? {
        let order = text.precomposedStringWithCompatibilityMapping.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { order.contains($0) } }
        // 「カットを短く」はテンポのこと
        let aboutCuts = has(["短めのカット", "短いカット", "カットは短", "カットを短", "長めのカット", "長いカット", "カットは長", "カットを長",
                             "shorter cut", "longer cut"])
        let shorter = !aboutCuts && has(["短く", "短め", "短か", "shorter", "más corto", "más corta", "mais curto", "mais curta"])
        let longer = !aboutCuts && has(["長く", "長め", "longer", "más largo", "más larga", "mais longo", "mais longa"])
        let limit = max(5, footage)
        if has(["全部使", "全部つか", "フル尺", "ノーカット", "full length", "use everything", "usar todo", "usar tudo"]) { return 0 }
        if let seconds = AutoEditOrder.parseDuration(order) {
            // 「10 秒短く」は今の長さから引く。「1 分に」「1 分くらいに短く」はその長さ
            let relative = order.range(of: #"(秒|分|半|seconds?|sec|minutes?|min|s)\s*(だけ|ほど|くらい|ぐらい)?\s*(短く|長く|shorter|longer)"#,
                                       options: .regularExpression) != nil
            if relative && shorter { return min(limit, max(5, current - seconds)) }
            if relative && longer { return min(limit, max(5, current + seconds)) }
            // 「1 分 10 秒の所を切って」のような場所の秒は、長さとして読まない
            let absolute = order.range(of: #"(秒|分|半)\s*(くらい|ぐらい|ほど|以内)?\s*(に|で|まで|$)"#, options: .regularExpression) != nil
                || order.range(of: #"\b(to|under|a|para|em)\s+\d"#, options: .regularExpression) != nil
            if absolute { return min(limit, max(5, seconds)) }
        }
        if shorter { return Self.shorter(current) }
        if longer { return Self.longer(current, footage: footage) }
        return nil
    }

    // MARK: - AI の質問

    private struct AskedQuestions: Decodable {
        struct Item: Decodable {
            struct Choice: Decodable {
                var label: String
                var shots: [String]
                var effect: String
            }
            var question: String
            var shot: String?
            var choices: [Choice]
        }
        var questions: [Item]
    }

    /// 依頼と場面の一覧(写っているものの言葉・話している言葉)を AI に送り、質問を受け取る。動画・画像は送らない
    static func askAI(order: String, snapshot: ProjectSnapshot) async throws -> [Question] {
        let scenes = Array(AutoEditScenes.scenes(in: snapshot, maxCount: 60).prefix(150))
        let sources = scenes.enumerated().map { index, scene -> AutoEditPlanner.ShotSource in
            let clip = snapshot.clips[scene.clipIndex]
            return AutoEditPlanner.ShotSource(id: AutoEditPlanner.shotID(forIndex: index), clipIndex: scene.clipIndex,
                                              url: clip.stillImageURL ?? clip.url, isStill: clip.isStill,
                                              start: scene.start, end: scene.end, score: 0.5,
                                              speech: scene.text.isEmpty ? nil : scene.text)
        }
        let shots = try await AutoEditPlanner.describeShots(sources)
        try Task.checkCancellation()
        let data = try await AutoEditPlanner.send(path: "v1/autoedit/ask", order: order, shots: shots)
        return try questions(from: data, scenes: scenes)
    }

    static func questions(from data: Data, scenes: [AutoEditScene]) throws -> [Question] {
        guard let asked = try? JSONDecoder().decode(AskedQuestions.self, from: data) else { throw ScriptWriterError.invalidResponse }
        func hint(_ id: String) -> AutoEditShotHint? {
            guard id.hasPrefix("s"), let index = Int(id.dropFirst()), scenes.indices.contains(index) else { return nil }
            return AutoEditShotHint(clipID: scenes[index].clipID, start: scenes[index].start, end: scenes[index].end)
        }
        let leave = String(localized: "おまかせ")
        return asked.questions.prefix(2).enumerated().map { index, item in
            var choices: [Choice] = item.choices.filter { $0.label != leave }.map { choice in
                let shots = AutoEditScenes.merged(choice.shots.compactMap(hint))
                var effect = Effect.none
                if !shots.isEmpty, choice.effect == "keep" { effect = .keep(shots) }
                if !shots.isEmpty, choice.effect == "drop" { effect = .drop(shots) }
                return Choice(label: choice.label, effect: effect)
            }
            choices.append(Choice(label: leave))
            return Question(id: "ai\(index)", text: item.question, choices: choices, scene: item.shot.flatMap(hint))
        }
    }
}
