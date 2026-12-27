import Foundation

// =====================================================================
// おまかせ編集で頼んだこと(書いた文・選んだ作り方・前の回の依頼)と、AI に渡す文・直しの長さの読み取り。
// 会話の画面は AutoEditChat / AutoEditChatViews
// =====================================================================

struct AutoEditTalk: Equatable {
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
                "運動会", "結婚式", "誕生日", "卒業", "入学", "発表会", "文化祭", "七五三", "成人式",
                "記念日", "クリスマス", "お正月", "お祭り", "花火", "デート", "キャンプ", "遠足",
                "travel vlog", "family memories", "trip video", "birthday", "wedding", "graduation",
                "cumpleaños", "boda", "aniversário", "casamento"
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

            // 「プレゼント」は「プレゼン」ではない
            let talk = text.replacingOccurrences(of: "プレゼント", with: "")
            let speech = speechWords.contains { talk.contains($0) }
            let memories = memoryWords.contains { text.contains($0) }

            if speech && !memories { return .speech }
            if memories && !speech { return .memories }

            return nil
        }
    }

    var inferredPurpose: Purpose? = nil
    /// 選んだ「流行りの作り方」
    var trend: TrendStyle? = nil
    var initialRequest = ""
    /// 依頼の文(できあがったあとの直しのときは、直しの文)
    var request = ""
    /// 直しのとき: 前に作ったときに AI に渡した文
    var previousOrder = ""
    var isFollowUp = false

    // MARK: - AI に渡す文

    /// AI カットに渡せる文の長さ(サーバーの aiCut.js の MAX_ORDER_CHARS と同じ)
    static let maxOrderCharacters = 1500

    /// 依頼と、選んだ作り方を 1 つの文にする(長さは別に渡すので入れない)
    var orderText: String {
        let complete = completeOrderText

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
    var completeOrderText: String {
        var lines: [String] = []
        let wish = request.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFollowUp {
            if !wish.isEmpty { lines.append(String(localized: "作り直しの希望: \(wish)")) }
        } else {
            if !wish.isEmpty { lines.append(wish) }
            // 直しのときは、前に渡した文(previousOrder)にもう入っている
            if let trend { lines.append(trend.instruction) }
        }
        if let inferredPurpose, !inferredPurpose.instruction.isEmpty {
            lines.append(inferredPurpose.instruction)
        }
        let latest = lines.joined(separator: "\n")

        guard isFollowUp, !previousOrder.isEmpty else {
            return latest
        }

        if latest.isEmpty { return previousOrder }

        return previousOrder + "\n" + latest
    }

    /// 結果の画面に出す前に、AI 向けの場面の番号([remove clip …]。1.12.140 までの依頼の記録に残っている)を消す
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

    /// 「半分にして」「半分くらいの長さに」(「前半分」「音を半分に」「半分に分けて」は別)
    private static func wantsHalf(_ order: String) -> Bool {
        let pattern = #"(?<![前後左右上下])(?<!(画面|映像|音量|音|曲|声|音楽|bgm|明るさ|速さ|大きさ|サイズ)[をのがは])半分(くらい|ぐらい|ほど)?(の長さ)?(に(?!分|割|切)|まで|で|$)"#
            + #"|\bhalf (as long|the length)\b|\bin half\b|\ba la mitad\b|\b(pela|na) metade\b"#
        return order.range(of: pattern, options: .regularExpression) != nil
    }

    /// 最初の頼みの「短めに」「長めに」「半分に」(秒)。automatic: おまかせのときの長さ。footage: 素材の長さ(「半分に」は、素材の半分)
    static func firstLength(_ text: String, automatic: Double, footage: Double) -> Double? {
        let halves = wantsHalf(text.precomposedStringWithCompatibilityMapping.lowercased())
        return followUpLength(text, current: halves ? footage : automatic, footage: footage)
    }

    /// 直しの文から、新しい長さ(秒。0 = 全部使う)を決める。長さのことを言っていなければ nil
    static func followUpLength(_ text: String, current: Double, footage: Double) -> Double? {
        // 「短くしすぎないで」は、短くする頼みではない
        let order = text.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: #"(短く|長く)[^、。]{0,4}(すぎ|過ぎ)ない(で|ように?)"#, with: "", options: .regularExpression)
        func has(_ words: [String]) -> Bool { words.contains { order.contains($0) } }
        // 「カットを短く」はテンポのこと
        let aboutCuts = has(["短めのカット", "短いカット", "カットは短", "カットを短", "長めのカット", "長いカット", "カットは長", "カットを長",
                             "shorter cut", "longer cut"])
        // 「短くしすぎ」は、長くしてほしい
        let tooShort = order.range(of: #"短く(し|なり)?(すぎ|過ぎ)|短(すぎ|過ぎ)"#, options: .regularExpression) != nil
        let tooLong = order.range(of: #"長く(し|なり)?(すぎ|過ぎ)|長(すぎ|過ぎ)"#, options: .regularExpression) != nil
        let shorter = !aboutCuts && !tooShort && (tooLong || has(["短く", "短め", "短か", "shorter", "más corto", "más corta", "mais curto", "mais curta"]))
        let longer = !aboutCuts && !tooLong && (tooShort || has(["長く", "長め", "longer", "más largo", "más larga", "mais longo", "mais longa"]))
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
        // 「半分にして」「半分くらいの長さに」
        if wantsHalf(order) {
            return min(limit, max(5, (current / 2).rounded()))
        }
        if shorter { return Self.shorter(current) }
        if longer { return Self.longer(current, footage: footage) }
        return nil
    }
}
