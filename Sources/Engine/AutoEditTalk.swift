import Foundation

// =====================================================================
// おまかせ編集の会話(依頼 → 選んで答える質問(多くても 3 つ)→ まとめ → 作る)の中身。画面は AutoEditTalkViews。
//   - かんたん自動(無料): 長さ・テンポ・並べ方の決まった質問。依頼の文から読み取れたものは聞かない
//   - 中身を見て編集: 提案と必要な質問を一度で受け取る。旧形式なら従来どおり質問で進む。
//   - できあがったあとの「もう少し短く」などの直し(followUp)
// =====================================================================

struct AutoEditTalk: Equatable {
    /// 答えを選ぶと何が変わるか
    enum Effect: Equatable {
        case none
        /// 長さ(秒。0 = 全部使う)
        case length(Double)
        case automaticLength
        case purpose(Purpose)
        case chooseScenes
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
    static let purposeID = "purpose"
    static let keepID = "keep"

    enum Purpose: String, CaseIterable, Identifiable, Equatable {
        case speech
        case memories
        case highlights
        case automatic

        var id: String { rawValue }

        var label: String {
            switch self {
                case .speech:
                return String(localized: "話している内容をわかりやすく")
                case .memories:
                return String(localized: "出来事や思い出をひとつの動画に")
                case .highlights:
                return String(localized: "印象的な場面だけを短く")
                case .automatic:
                return String(localized: "おまかせ")
            }
        }

        var instruction: String {
            switch self {
                case .speech:
                return String(localized: "説明・理由・結論がつながるように、話の意味を残してください。")
                case .memories:
                return String(localized: "出来事の順番と場面のつながりを大切にして、思い出をまとめてください。")
                case .highlights:
                return String(localized: "印象的な場面を優先し、重複する場面を減らしてください。")
                case .automatic:
                return ""
            }
        }

        func applying(to settings: AutoEditSettings) -> AutoEditSettings {
            var result = settings

            switch self {
                case .speech:
                if !result.styleIsExplicit {
                    result.style = .howto
                    result.styleIsExplicit = true
                }

                result.preferSpeech = true

                if result.storyOrder == .auto {
                    result.storyOrder = .chronological
                }

                case .memories:
                if !result.styleIsExplicit {
                    result.style = .vlog
                    result.styleIsExplicit = true
                }

                if result.storyOrder == .auto {
                    result.storyOrder = .chronological
                }

                result.preferSpeech = false
                result.cutLookups = false

                case .highlights:
                if !result.styleIsExplicit {
                    result.style = .short
                    result.styleIsExplicit = true
                }

                if result.storyOrder == .auto {
                    result.storyOrder = .hookFirst
                }

                if result.pace == .normal {
                    result.pace = .fast
                }

                result.preferSpeech = false

                case .automatic:
                break
            }

            return result
        }

        static func inferred(from raw: String) -> Purpose? {
            let text = raw.precomposedStringWithCompatibilityMapping
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !text.isEmpty else { return nil }

            let speechWords = [
                "しゃべり動画", "話している内容",
                "トーク動画", "説明をわかりやすく",
                "話をわかりやすく", "インタビュー",
                "解説動画", "プレゼン", "講義",
                "talking head", "interview", "explainer"
            ]

            let memoryWords = [
                "旅行", "思い出", "家族の記録",
                "日常の記録", "旅の記録", "旅行記",
                "運動会", "結婚式", "travel vlog",
                "family memories", "trip video"
            ]

            let highlightWords = [
                "見どころだけ", "印象的な場面だけ",
                "ハイライトだけ", "ダイジェスト",
                "highlights only", "best moments"
            ]

            let negative = [
                "だけにしない", "だけではなく",
                "ではない", "じゃない", "にしないで",
                "not a", "don't make"
            ]

            if negative.contains(where: { text.contains($0) }) {
                return nil
            }

            if highlightWords.contains(where: { text.contains($0) }) {
                return .highlights
            }

            let speech = speechWords.contains { text.contains($0) }
            let memories = memoryWords.contains { text.contains($0) }

            if speech && !memories { return .speech }
            if memories && !speech { return .memories }

            return nil
        }
    }

    var isChoosingMethod = false
    var understood: [String] = []
    var inferredPurpose: Purpose? = nil
    var initialRequest = ""

    var selectedPurpose: Purpose? {
        for answer in answers.reversed() {
            if case .purpose(let purpose) = answer.effect {
                return purpose
            }
        }
        return inferredPurpose
    }

    func skipMethodSelection(aiAvailable: Bool) -> Bool {
        !aiAvailable && !isFollowUp
    }

    static func rebuildNotice(protecting: Bool) -> String {
        protecting
            ? String(localized: "今の編集をもとに、直した字幕・テロップ・カット位置を守ります。削った場面は戻りません。")
            : String(localized: "元の動画から作り直します。手動の編集は消えます。作り直したあとも1回の「元に戻す」で前の版に戻せます。")
    }

    var understandingText: String {
        let wish = request.trimmingCharacters(in: .whitespacesAndNewlines)

        if wish.isEmpty {
            return String(localized: "希望はまだ指定されていません。いくつか質問して決めます。")
        }

        let items = Array(understood.prefix(4))

        guard !items.isEmpty else {
            return String(localized: "この依頼は、かんたん自動では反映できません。長さや雰囲気を選ぶか、依頼を書き直してください。")
        }

        let description = items.joined(separator: "・")

        return String(localized: "読み取れたのは「\(description)」です。ほかの希望はまだ確認できていません。")
    }

    mutating func appendAIQuestions(_ incoming: [Question]) {
        var known = Set(questions.map(\.id))

        for question in incoming {
            if questions.count >= 3 { break }

            guard !known.contains(question.id),
            !question.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            question.choices.count >= 2 else {
                continue
            }

            known.insert(question.id)
            questions.append(question)
        }
    }

    /// 無料編集に切り替えたとき、AI専用の回答を次の作り直しへ持ち越さない。
    func forFreeEditing() -> AutoEditTalk {
        var copy = self

        copy.answers = answers.filter { answer in
            guard answer.question.id.hasPrefix("ai") else {
                return true
            }

            if case .keep = answer.effect {
                return true
            }

            return false
        }

        return copy
    }

    /// 依頼の文(できあがったあとの直しのときは、直しの文)
    var request = ""
    /// 確認画面で採用した方針と区間指定だけ。端末内で読んだ発話は含めない。
    var proposalNote = ""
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
        case request, reading, choosingMethod, asking, thinking, summary
    }

    var current: Question? { answers.count < questions.count ? questions[answers.count] : nil }

    var phase: Phase {
        if !isStarted { return .request }
        if isReading { return .reading }
        if isChoosingMethod { return .choosingMethod }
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
    static func fixedQuestions(
        footage: Double,
        vertical: Bool,
        usesAI: Bool,
        automaticTarget: Double,
        knowsPurpose: Bool,
        knowsLength: Bool,
        knowsKeeps: Bool
    ) -> [Question] {
        var result: [Question] = []

        if !knowsPurpose {
            let choices = Purpose.allCases.map { purpose in
                Choice(
                    label: purpose.label,
                    effect: .purpose(purpose)
                )
            }

            result.append(Question(
                    id: purposeID,
                    text: String(localized: "どんな動画に仕上げたいですか？"),
                    choices: choices
                ))
        }

        if !knowsLength {
            result.append(lengthQuestion(
                    footage: footage,
                    vertical: vertical,
                    usesAI: usesAI,
                    automaticTarget: automaticTarget
                ))
        }

        if !usesAI && !knowsKeeps {
            result.append(Question(
                    id: keepID,
                    text: String(localized: "必ず残したい場面はありますか？"),
                    choices: [
                        Choice(
                            label: String(localized: "場面を見て選ぶ"),
                            effect: .chooseScenes
                        ),
                        Choice(
                            label: String(localized: "おまかせ"),
                            effect: .none
                        )
                    ]
                ))
        }

        return Array(result.prefix(3))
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
        let complete = completeOrderText(clipIDs: clipIDs)

        guard complete.count > Self.maxOrderCharacters else {
            return complete
        }

        if !isFollowUp {
            return String(complete.prefix(Self.maxOrderCharacters))
        }

        let initial = initialRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        let newest = request.trimmingCharacters(in: .whitespacesAndNewlines)

        if initial.isEmpty {
            return String(complete.suffix(Self.maxOrderCharacters))
        }

        let first = String(initial.prefix(Self.maxOrderCharacters / 2))
        let latest = String(localized: "作り直しの希望: \(newest)")
        let room = max(0, Self.maxOrderCharacters - first.count - 1)

        if latest.count >= room {
            return first + "\n" + String(latest.prefix(room))
        }

        let middleRoom = max(0, room - latest.count - 1)
        let previous = previousOrder.hasPrefix(initial)
            ? String(previousOrder.dropFirst(initial.count))
            : previousOrder

        let middle = String(previous.suffix(middleRoom))

        if middle.isEmpty {
            return first + "\n" + latest
        }

        return String(
            (first + "\n" + middle + "\n" + latest)
                .prefix(Self.maxOrderCharacters)
        )
    }

    /// 保存用の依頼。送信時の文字数制限で保存内容を切らない。
    func completeOrderText(clipIDs: [UUID]) -> String {
        var lines: [String] = []
        let wish = request.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFollowUp {
            if !wish.isEmpty { lines.append(String(localized: "作り直しの希望: \(wish)")) }
        } else if !wish.isEmpty {
            lines.append(wish)
        }
        for answer in answers where answer.question.id != Self.lengthID {
            // 「おまかせ」は何も決めていないので渡さない
            if answer.text == String(localized: "おまかせ") {
                if case .keep = answer.effect { continue }
                if answer.effect == .none { continue }
            }
            if case .purpose(let purpose) = answer.effect {
                if !purpose.instruction.isEmpty {
                    lines.append(purpose.instruction)
                }
                continue
            }

            if case .chooseScenes = answer.effect {
                continue
            }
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
        if let inferredPurpose,
        !inferredPurpose.instruction.isEmpty,
        !answers.contains(where: { $0.question.id == Self.purposeID }) {
            lines.append(inferredPurpose.instruction)
        }

        if !proposalNote.isEmpty { lines.append(proposalNote) }
        let latest = lines.joined(separator: "\n")

        guard isFollowUp, !previousOrder.isEmpty else {
            return latest
        }

        if latest.isEmpty { return previousOrder }

        return previousOrder + "\n" + latest
    }

    /// 結果の画面に出す前に、AI 向けの場面の番号([remove clip …])を消す
    static func withoutClipMarks(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*\[(?:remove clip[^\]]*|clip \d+: \d+\.\d+-\d+\.\d+s)\]?"#, with: "", options: .regularExpression)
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
        var addsFootage: Bool {
            self == .longer || self == .slower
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
        if AutoEditOrder.requestsAllFootage(order) { return 0 }
        if let seconds = AutoEditOrder.parseDuration(order) {
            // 「10 秒短く」は今の長さから引く。「1 分に」「1 分くらいに短く」はその長さ
            let relative = order.range(of: #"(秒|分|半|seconds?|sec|minutes?|min|s)\s*(だけ|ほど|くらい|ぐらい)?\s*(短く|長く|shorter|longer)"#,
                                       options: .regularExpression) != nil
            if relative && shorter { return min(limit, max(5, current - seconds)) }
            if relative && longer { return min(limit, max(5, current + seconds)) }
            // 「1 分 10 秒の所を切って」のような場所の秒は、長さとして読まない
            let absolute = order.range(of: #"(秒|分|半)\s*(くらい|ぐらい|ほど)?\s*(に|で|まで|以内|以下|$)"#, options: .regularExpression) != nil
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

    struct Consultation {
        var questions: [Question]
        var proposal: Proposal?
    }

    struct Proposal {
        struct Moment: Identifiable {
            let id: String
            let hint: AutoEditShotHint
            let clipIndex: Int
            let quote: String
            let shorten: Bool
            let local: Bool
        }
        var summary: String
        var moments: [Moment]
        var seconds: Int?
        var style: AutoEditStyle?
        var pace: AutoEditPace?
        var music: String?

        private struct Response: Decodable {
            struct Plan: Decodable {
                struct Item: Decodable {
                    let action: String
                    let shots: [String]
                    let quote: String
                }
                let summary: String
                let scenes: [Item]
                let seconds: Int?
                let style: String?
                let pace: String?
                let music: String?
            }
            let proposal: Plan
        }

        /// 時刻は手元の素材からのみ引く。根拠を確認できない候補は出さない。
        static func read(_ data: Data, scenes: [AutoEditScene]) -> Self? {
            guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
            let plan = response.proposal
            let summary = plan.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty, summary.count <= 160 else { return nil }
            var moments: [Moment] = []
            for action in ["keep", "shorten"] {
                for item in plan.scenes.prefix(20) where item.action == action && moments.count < 5 {
                    guard item.shots.count == 1, let id = item.shots.first,
                          let index = Int(id.dropFirst()), scenes.indices.contains(index),
                          AutoEditPlanner.shotID(forIndex: index) == id else { continue }
                    let scene = scenes[index]
                    let text = scene.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    let quote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard scene.end > scene.start, (2...60).contains(quote.count),
                          String(text.prefix(120)).contains(quote),
                          !moments.contains(where: {
                              $0.hint.clipID == scene.clipID &&
                              $0.hint.start < scene.end && $0.hint.end > scene.start
                          }) else { continue }
                    let shot = AutoEditShotHint(clipID: scene.clipID, start: scene.start, end: scene.end)
                    moments.append(Moment(id: id, hint: shot, clipIndex: scene.clipIndex,
                                          quote: quote, shorten: action == "shorten", local: false))
                }
            }
            return Self(summary: summary, moments: moments,
                        seconds: plan.seconds.flatMap { (5...3600).contains($0) ? $0 : nil },
                        style: plan.style.flatMap { AutoEditStyle(rawValue: $0) },
                        pace: plan.pace.flatMap { AutoEditPace(rawValue: $0) },
                        music: plan.music.flatMap { ["off", "auto"].contains($0) ? $0 : nil })
        }
    }

    /// 依頼と場面の一覧(写っているものの言葉・話している言葉)を AI に送り、質問を受け取る。動画・画像は送らない
    static func askAI(order: String, snapshot: ProjectSnapshot) async throws -> [Question] {
        let result = try await consult(order: order, snapshot: snapshot, wantsProposal: false)
        return result.questions
    }

    static func consult(order: String, snapshot: ProjectSnapshot, wantsProposal: Bool = true) async throws -> Consultation {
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
        let data = try await AutoEditPlanner.send(
            path: "v1/autoedit/ask",
            order: order,
            shots: shots,
            askAssets: snapshot.clips.map(\.id),
            wantsProposal: wantsProposal
        )
        let questions = try Self.questions(from: data, scenes: scenes)
        let proposal = wantsProposal ? Proposal.read(data, scenes: scenes) : nil
        return Consultation(questions: questions, proposal: proposal)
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
