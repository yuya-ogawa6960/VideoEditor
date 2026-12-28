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
            let text = AutoEditOrder.asked(raw).precomposedStringWithCompatibilityMapping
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
                "ハイライトだけ", "ダイジェスト", "要約", "総集編", "名場面",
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

    static func shorter(_ current: Double) -> Double { max(5, (current * 0.7).rounded()) }
    static func longer(_ current: Double, footage: Double) -> Double { min(max(5, footage), (current * 1.4).rounded()) }

    /// その場では直せなかったときに、残す所を選び直して作る長さ。変えようが無いほど短い(もう全部使っている)なら nil。
    /// footage: 元の動画の長さ
    static func remakeLength(_ change: QuickChange, current: Double, footage: Double) -> Double? {
        let length: Double
        switch change {
        case .shorter: length = shorter(current)
        case .faster: length = max(5, (current * 0.88).rounded())
        case .longer: length = longer(current, footage: footage)
        case .slower: return nil
        }
        return abs(length - current) > 0.9 && (length > current) == change.addsFootage ? length : nil
    }

    /// 「半分にして」「このクリップを半分に」「3分の1に」なら、その割合(「前半分」「音を半分に」「最後の場面を半分に」「半分に分けて」は別)
    private static func share(_ order: String) -> Double? {
        let others = "画面|映像|音量|音|曲|声|音楽|bgm|明るさ|速さ|大きさ|サイズ|場面|シーン|所|ところ|とこ|部分|(?<!この|その|今の|いまの)クリップ|カット|冒頭|前半|後半"
            + "|字幕|テロップ|タイトル|文字|写真|無言|無音|沈黙|エフェクト|効果|(?<![時人期瞬])間"
        let head = "(?<![前後左右上下])(?<!(?:\(others))[をのがは])"
        let tail = "(?:くらい|ぐらい|ほど)?(?:の長さ)?(?:に(?!分|割|切)|まで|で|$)"
        let latin = #"\bhalf (as long|the length)\b|\bin half\b|\ba la mitad\b|\b(pela|na) metade\b"#
        if AutoEditOrder.found(order, "\(head)半分\(tail)|\(head)半分(?:くらい|ぐらい|ほど)?(?:に)?(?:短く|縮め|カット|削|減ら)|\(latin)") { return 0.5 }
        guard let regex = try? NSRegularExpression(pattern: "\(head)([2-9]|10)分の([1-9])\(tail)"),
              let match = regex.firstMatch(in: order, range: NSRange(order.startIndex..., in: order)),
              let below = Range(match.range(at: 1), in: order), let above = Range(match.range(at: 2), in: order),
              let whole = Double(order[below]), let part = Double(order[above]), part < whole else { return nil }
        return part / whole
    }

    /// 最初の頼みの「短めに」「長めに」「半分に」「10秒短く」「切らないで」(秒。0 = 全部使う)。
    /// automatic: おまかせのときの長さ。footage: 素材の長さ(「半分に」「10秒短く」は、素材から決める)。
    /// made: できあがりがあって、作り方を替えて作り直すときの、いまの長さ(どれも、ここから決める)
    static func firstLength(_ text: String, automatic: Double, footage: Double, made: Double? = nil) -> Double? {
        if let made {
            if let length = followUpLength(text, current: made, footage: footage) { return length }
            // 「短くしないで」「長くしないで」は、いまの長さのまま。「どこも切らないで」は、全部使う
            let isAboutLength = AutoEditOrder.found(text, #"短|縮|\bshort|\bcort[oa]s?\b|\bcurt[oa]s?\b"#)
            return AutoEditOrder.refusedLength(in: text).map { $0 == .all && !isAboutLength ? 0 : made }
        }
        let order = AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased()
        let fromFootage = share(order) != nil || changesLength(by: order) != nil
        if let length = followUpLength(text, current: fromFootage ? footage : automatic, footage: footage) { return length }
        switch AutoEditOrder.refusedLength(in: text) {
        case .all: return 0
        case .longer: return longer(automatic, footage: footage)
        case .shorter: return shorter(automatic)
        case nil: return nil
        }
    }

    private static let units = "(?:seconds?|secs?|minutes?|mins?|segundos?|minutos?|s)"
    /// 「10秒短く」「10秒切って」「10秒長い」「cut 10 seconds」
    private static let lessWords = #"(秒|分|半)間?\s*(だけ|ほど|くらい|ぐらい|程度)?\s*(もっと|さらに)?(短(?!い|すぎ|過ぎ|か)|長(い|すぎ|過ぎ)|縮|切(?!り替)|カット|削|減ら|詰め|オーバー(?!しない|しても|しちゃ)|超過|はみ出)"#
        + #"|\d\s*\#(units)\s+(shorter|less|menos|más cort[oa]|mais curt[oa])\b"#
        + #"|\b(cut|trim|remove|shave|quita|recorta|corta|tira|tire|corte)\s+((off|out|about|another|unos|uns|at least|al menos|pelo menos)\s+)*[\d.]+\s*\#(units)(\s+(off|más|mais))?\s*$"#
    /// 「10秒長く」「10秒足して」「10秒短い」「add 10 seconds」
    private static let moreWords = #"(もう|あと)\s*[\d.]+\s*(秒|分|分半)\s*(だけ|ほど|くらい|ぐらい)?\s*(ほし|欲し|追加|プラス)|"# + #"(秒|分|半)間?\s*(だけ|ほど|くらい|ぐらい|程度)?\s*(もっと|さらに)?(長(?!い|すぎ|過ぎ|か)|短(い|すぎ|過ぎ)|伸ば|延ば|のば|足|増や|戻)"#
        + #"|\d\s*\#(units)\s+(longer|more|más|mais)\b(?! (cort|curt))"#
        + #"|\b(add|añade|agrega|adicione|acrescente)\s+((about|another|unos|uns|at least|al menos|pelo menos)\s+)*[\d.]+\s*\#(units)\s*$"#

    /// 「10秒短く」(-10)「20秒長くして」(+20)のような、いまの長さからの変え方。「1分くらいに短く」は、その長さにすることなので nil
    static func changesLength(by order: String) -> Double? {
        let text = order.precomposedStringWithCompatibilityMapping.lowercased()
        guard let seconds = AutoEditOrder.parseDuration(text) else { return nil }
        if AutoEditOrder.found(text, lessWords) { return -seconds }
        return AutoEditOrder.found(text, moreWords) ? seconds : nil
    }

    /// できあがりの長さとして書いてあるか(「1 分 10 秒の所を切って」のような場所の秒は、長さとして読まない)
    private static let wholeLength = #"(秒|分|半)\s*(くらい|ぐらい|ほど|程度|前後|ちょうど|ちょっと|ちょい|弱|強|あたり|辺り|ぴったり|以上|以内|以下|未満|マックス|max|間(?=の(動画|映像|ビデオ|ムービー|ショート|リール|長さ|尺)|[がにでは]|くらい|ぐらい|ほど|$))*\s*(に|で(?!切り?替)|まで|が(ちょうど|一番|いちばん)?(いい|良い|よい|理想|ベスト)|の?(動画|映像|ビデオ|ムービー|ショート|リール|vlog|バージョン|版|長さ|尺)|の(ループ|縦|横|縦長|[^\s、。0-9]{1,8}(い|な))の?(動画|映像|ムービー|ビデオ|ショート|リール|vlog)|を(超え|越え|こえ)|(は|も)?(超え|越え|こえ|オーバーし)(ない|ず)|を?オーバーし|の間(くらい|ぐらい)?(で|に|が|$)|だけ(残し|使っ)|は?(ほし|欲し|必要)|(は|を)?(超え|越え|こえ)(たい|てほし|て欲し)|[がを](上限|限度|限界)|希望|です|お願い|ね|よ|$|[\n、。])"#
        + #"|\b(to|into|in|under|within|about|around|and|or|be|it|lasts?|than|que|least|most|max|maximum|máximo|menos|a|para|em|en|con|com|de|dure|hasta|até|unos|uns|entre|between|y|e|o|ou)\s+\d"#
        // 「make this clip 15 seconds」「I want 30 seconds」
        + #"|\bmake (this|the|my)( (whole|entire|full))?( (video|movie|clip|reel|film|thing|edit))?\s+\d|^(i )?(want|need|quiero|quero|necesito|preciso)( only| just| s[oó]lo| só)?\s+\d"#
        + #"|(^|[\n,.])\s*\d+(\.\d+)?\s*\#(units)(\s+(please|por favor|max|maximum|long|total|is fine|tops|at most|or (less|under|shorter)|[ou] menos|(como |no )?m[áa]ximo))*\s*($|[\n,.!])"#

    /// 数字で書いてある、できあがりの長さ(秒)。「短めに」のように数字で言っていないもの・「1分以内」のように短くてもよいものは nil
    static func statedLength(_ text: String) -> Double? {
        let order = AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased()
        guard !AutoEditOrder.requestsAllFootage(order), !saysLimit(order), changesLength(by: order) == nil,
              AutoEditOrder.found(order, wholeLength) else { return nil }
        // 「1分以上」「30秒から1分」は、短い方に届いていればよい
        return AutoEditOrder.parseRange(order)?.least
    }

    /// 「1分以内」「最長1分」「under 1 minute」のような、上限だけの長さか
    static func saysLimit(_ text: String) -> Bool {
        if hasCeiling(text) { return true }
        let order = AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased()
        return AutoEditOrder.found(order, #"以内|以下|未満|最大|最長|(秒|分|半)まで|\b(under|within|max|maximum|at most|less than|up to|no more than|máximo|menos de|hasta|até)\b"#)
    }

    /// 「1分以内」「5分に収めて」のように、できあがりがその長さを超えてはいけない頼みか
    static func hasCeiling(_ text: String) -> Bool { ceiling(in: text) != nil }

    /// できあがりが超えてはいけない長さ(秒)。「1分以内に」「長くても1分で」「1分を超えないで」「under 1 minute」。
    /// 場面の時刻(「最初の30秒まで使って」)や、間の長さ(「2秒以内の無言」)は別。
    /// 前は、文のどこかに「から」「最初」「最後」があるだけで(「インスタに上げるから30秒以内で」)、上限ではないことになっていた
    static func ceiling(in text: String) -> Double? {
        let order = AutoEditOrder.plainApostrophes(AutoEditOrder.clockAsWords(
            AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased()))
        guard !AutoEditOrder.requestsAllFootage(order), changesLength(by: order) == nil,
              let length = AutoEditOrder.parseDuration(order) else { return nil }
        let whole = order as NSString
        for pattern in limits {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: order, range: NSRange(location: 0, length: whole.length)) {
                let clause = whole.substring(to: match.range.location).components(separatedBy: CharacterSet(charactersIn: "、。,.;!\n")).last ?? ""
                // 「from 10 seconds up to 20 seconds」は、動画の中の区間
                if AutoEditOrder.found(clause, #"\b(from|between|desde|entre|de)\s+\d"#) { continue }
                // ほかの長さ(「1分にして、無言は2秒以内に」)ではなく、できあがりの長さに付いているとき
                if AutoEditOrder.parseDuration(whole.substring(with: match.range(at: 1))) == length { return length }
            }
        }
        return nil
    }

    /// 上限の言い方。1 つ目の ( ) が、その長さ
    private static let limits: [String] = {
        let second = #"(?:秒|(?:seconds?|segundos?|secs?|seg|s)(?![a-z]))"#
        let unit = #"(?:分半|分|秒|(?:minutes?|minutos?|mins?|m|seconds?|segundos?|secs?|seg|s)(?![a-z]))"#
        let length = #"(?<![\d.分])(?<!\d:)(\d+(?:\.\d+)?\s*[-‐–]?\s*"# + unit + #"(?:\s*(?:(?:and|y|e)\s+)?\d+\s*"# + second + ")?)"
        // 「最初の30秒まで」「開始から30秒まで」「1分から2分以内」
        let inside = #"(?<!(?:最初|冒頭|はじめ|初め|始め|最後|ラスト|終わり|頭)の?\s?)"#
            + #"(?<!(?:秒|分|半|\d|最初|冒頭|はじめ|初め|始め|開始|頭|途中|ここ|そこ)\s?(?:から|〜|~|-|–)\s?)"#
        let over = #"(?:超え|越え|こえ|オーバーし)(?:ない|ず|たくない|ちゃ|ては?(?:だめ|ダメ|駄目|いけ)|る(?:の|動画|映像)?は(?:だめ|ダメ|駄目|なし|無し|ng|嫌|いや|困)"#
            // 「1分を超えてるから短くして」
            + #"|(?:て(?:い)?る|ちゃ(?:う|った)|た)(?:から|ので|ん|し))"#
        /// 「30秒より短く」「30秒より短い動画に」(「1秒より短い場面」は別)
        let below = "より(?:も)?短(?:く|め|い(?!無言|無音|沈黙|間|場面|シーン|カット|クリップ|ショット|写真|所|ところ|とこ|部分))"
        let japanese = inside + length + #"\s*(?:以内|以下|未満|"# + below + #"|まで(?!の|を|切|カ|消|削|使|残|飛|とば|スキ|早|そのまま)|に[^、。\n]{0,6}?(?:収|おさ|納)(?!まらなく(?:て|とも))"#
            + #"|(?:を|は|も)?\s*"# + over + #"|マックス|max(?![a-z])|[がを](?:上限|限度|限界))"#
        let words = #"(?:under|within|at most|less than|shorter than|up to|no more than|no longer than|max(?:imum)?(?: of| length)*"#
            + #"|fit(?: (?:it|this|that|everything|all|the video|the movie))*(?: (?:in|into|within|under|to))?"#
            + #"|(?:m[áa]s cort|mais curt)[oa] (?:do que|que|de)|m[áa]ximo(?: de)?|menos de|hasta|até|(?:not|never|no|não|nao|dont|\w+n't)\b[^,.;\n]{0,30}?"#
            + #"\b(?:longer than|more than|over|past|beyond|exceed|más de|más larg[oa] (?:de|que)|mais de|mais (?:long[oa] )?(?:do )?que|pas[ea]r? de|pass[ea]r? de|exced\w+))"#
        let after = #"\s*(?:or (?:less|under|shorter)|max(?:imum)?|tops|at (?:the )?(?:most|longest)|[ou] menos|(?:(?:como|no|de) )?m[áa]ximo)(?![a-z])"#
        return [
            japanese,
            #"(?:最大|最長|マックス|(?<![a-z])max|上限|限度|長くても|多くても|せいぜい)\s*(?:でも|で|は|が|を|も|:)?\s*"# + length,
            #"\b"# + words + #"(?: (?:about|around|unos|uns))?\s+"# + length,
            length + after,
        ]
    }()

    /// 「2分まで長くして」のように、長くしてほしいか(「長くても2分で」は別)
    static func wantsLonger(_ text: String) -> Bool {
        let order = aboutMovie(AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased())
        return AutoEditOrder.found(order, #"長く(?!ても|て(?!いい|良い|よい|ok)|な|し(ない|すぎ|たくな))|長め|のば|伸ば|延ば|増や|足し|\b(longer(?! than)|lengthen|extend|alarg\w*|along\w*|(más|mais) (larg|long)[oa](?! (de|que|do)\b))\b"#)
    }

    /// 続けて書いた直しの、長さのこと
    struct AskedLength: Equatable {
        /// 新しい長さ(秒。0 = 全部使う)。言っていなければ nil
        var length: Double?
        /// 数字で言っていれば、その長さ
        var stated: Double?
        /// 「1分以内に」の長さ
        var most: Double?

        /// 「1分以内に」だけで決まった長さか(「30秒で」とは言っていない)
        var isLimitOnly: Bool { length != nil && stated == nil && length == most }

        /// 「20秒で」のあとの「30秒以内で」のように、もう収まっているか(20 秒のまま、上限だけを覚える。前は、30 秒にしていた)
        func fits(under limit: Double, _ text: String) -> Bool {
            guard let length, length > 0, !isLimitOnly else { return false }
            return length <= limit + 0.04 && !AutoEditTalk.wantsLonger(text)
        }
    }

    /// 1 行ずつ読んで、あとに書いた方にする。「30秒にして」のあとの「5秒短くして」は 25 秒
    /// (前は、全部を 1 つの文として読んだので、30 秒短くしていた)。
    /// after: 先に頼まれていた長さ。first: まだ長さを言っていないときの読み方(新しく作る頼みは firstLength で読む)
    static func askedLength(in text: String, current: Double, footage: Double, after earlier: AskedLength = AskedLength(),
                            first: ((String) -> Double?)? = nil) -> AskedLength {
        var asked = earlier
        for line in lines(of: text) {
            let from = asked.length.map { $0 > 0 ? $0 : footage } ?? current
            var next = followUpLength(line, current: from, footage: footage)
            if asked.length == nil, let first { next = first(line) }
            let limit = ceiling(in: line)
            guard next != nil || limit != nil else { continue }
            if let limit, asked.fits(under: limit, line) {
                asked.most = limit
                continue
            }
            // 「1分以内で」のあとの「もっと短く」でも、1 分は超えない
            let kept = asked.most.flatMap { most in next.map { $0 > 0 && $0 <= most + 0.04 } == true ? most : nil }
            asked = AskedLength(length: next, stated: statedLength(line), most: limit ?? kept)
        }
        return asked
    }

    /// 続けて送った頼みは、改行でつないである
    static func lines(of text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 「長くて(退屈)」「短くて(物足りない)」「速くて(目が回る)」: 困っていること。
    /// 「長くてもいい」「短くてわかりやすい」「長くて見応えがある」「長くて飽きない」は別(前は、ほめ言葉でも直していた)
    static let complaint: String = {
        let fine: String = "(飽き|疲れ|つかれ|眠く(は)?なら|退屈(し|じゃ|では|で)?|悪く(は)?|問題(は|が)?|嫌(じゃ|では)?|気に(は)?なら|無駄(が|は|の)?|違和感(が|は|の)?|文句(は|が)?|目が離せ|見逃せ|たまら|構わ|かまわ|差し支え|仕方(が)?|しかた(が)?|しょうが)(ない|なく|ず)|すみませ|ごめん|申し訳"
        let words: String = "退屈|飽き|あき(る|た|ちゃ)|眠|だれ(る|て|ち)|つま(ら|ん)|疲|つかれ|しんど|だる|きつ|つら|辛|見て(い)?られ|見る気|最後まで見|聞き取"
            + "|わから|分から|伝わら|足りな|物足|もの足|忙し|慌ただ|せわし|落ち着か|目が回|酔|不安|心配|困|嫌|いや(だ|で|な|$)|やだ|だめ|ダメ|駄目|微妙|いまいち|イマイチ"
            + "|もったいな|寂し|さみし|あっけな|しつこ|くど|間延び|もたつ|重(い|た|すぎ)|変(だ|な|で|$)|イライラ|いらいら|無理|無駄|づら|にく"
            + "|だらだら|ダラダラ|だらけ|もたもた|モタモタ|ぐだぐだ|グダグダ|冗長|単調|テンポが(悪|遅)|余計|残念|中途半端|説明不足|がっかり|ガッカリ|うんざり|苦痛"
            + "|(内容|中身)が(薄|無)|薄(い|っぺら)|すぐ(に)?終わ|雑(だ|な|で|に|$)"
        return "(?!も(?!の足|ったい|た)|[^、。\\n]{0,10}\(fine))[^0-9、。\\n]{0,12}?(\(words)|ない|なくて|なかった|ません)"
    }()

    /// 「短い動画にして」「長いのがいい」(「長い動画を短く」「短い動画に合う曲」は別)
    private static let movieItself = "((動画|映像|ムービー|ビデオ|やつ|バージョン)(に(し|まと|縮|編集|な(?!い)|$)|で(?!す|も|は)|が(いい|良い|よい|ほし|欲し)|$)|の(にし|で(お?願|おね|頼|たの[むみ]|いい|良い|よい|ok|大丈夫)|が(いい|良い|よい|ほし|欲し)))"

    /// 「短く」「短くていい」「短くてかっこいい動画に」(「短くてわかりやすい」は、ほめているだけ)
    private static func wish(_ word: String) -> String {
        "\(word)(?!て|ない|なかった|なくて)|\(word)ても?(いい(?!ね)|良い(?!ね)|よい|ok|大丈夫|構わ|かまわ|問題)"
            + "|\(word)て[^、。\\n]{1,16}(動画|映像|ムービー|ビデオ|ショート|リール|感じ|やつ|もの|バージョン)"
            // 「短くて見やすくして」「短くてかっこよく」
            + "|\(word)て(?!も)[^、。\\n]{1,12}(く|に)(し(て|たい|た方)|お?願い|おねがい|頼|まと|仕上|編集|作|$|[、。\\n])"
    }

    /// 「長くて退屈だから最後の5秒を切って」「長すぎるから、弟の所だけ使って」: 長さは、ほかの頼みのわけ。その頼みだけを読む。
    /// 「長くて退屈だから直して」「長すぎるから適当にカットして」「長いので見やすくして」は、長さの頼み
    private static func withoutReason(_ order: String) -> String {
        // 「、」「。」や改行も、そのまま残す
        var pieces: [String] = [""]
        for character in order {
            if "、。\n".contains(character) {
                pieces += [String(character), ""]
            } else {
                pieces[pieces.count - 1].append(character)
            }
        }
        for index in stride(from: 0, to: pieces.count, by: 2) where AutoEditOrder.found(pieces[index], "長|短") {
            let piece = pieces[index]
            let wish = AutoEditChat.withoutReason(piece)
            guard wish != piece else { continue }
            if !wish.isEmpty {
                if !AutoEditChat.isVague(wish) { pieces[index] = wish }
            } else if AutoEditOrder.found(piece, "(から|ので|んで|ため)$") {
                // 「長すぎる。曲も変えて」は、どちらもする
                let next = stride(from: index + 2, to: pieces.count, by: 2).map { pieces[$0] }.filter { !$0.isEmpty }
                if next.contains(where: { !AutoEditChat.isVague($0) }) { pieces[index] = "" }
            }
        }
        return pieces.joined()
    }

    /// 「長くない?」「暗くないですか」は、長い・暗いということ(「そんなに長くない」は別)
    static func asStatement(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?<!そんなに|あまり|あんまり|そこまで|別に|べつに|全然|ぜんぜん|決して)(長|短|遅|速|早|暗|うるさ|小さ|大き|多|少な|だる|眠|見づら|見にく|聞きづら|聞きにく|読みづら|読みにく)くない(です|っす)?(か|よね|よ|ね)?(な|ね)?(?=\s*([?!、。\n]|$))"#,
                                  with: "$1い", options: .regularExpression)
            .replacingOccurrences(of: #"(退屈|単調|冗長|微妙|だめ|ダメ)じゃない(です)?(か)?(な|ね)?(?=\s*\?)"#, with: "$1", options: .regularExpression)
    }

    /// 長さの言葉のうち、動画の長さのことではない所を除いた文
    private static func aboutMovie(_ order: String) -> String {
        partLengths.reduce(order) { $0.replacingOccurrences(of: $1, with: "", options: .regularExpression) }
    }

    private static let partLengths: [String] = {
        let gap: String = "(?<![時人期瞬秒分])間|無言(の時間)?|無音(の時間)?|沈黙(の時間)?|(話して|しゃべって|喋って)(い)?ない(時間|所|ところ|とこ|部分)"
        let place: String = "場面|所|ところ|とこ|シーン|部分"
        let other: String = "クリップ|(1|一)(行|文|言)|冒頭|最初|最後|前半|後半|の方|のほう|の辺り?|のあたり|始まり|終わり|締め|オープニング|エンディング|イントロ|アウトロ|出だし|前置き|前フリ|前ふり|前振り"
            + "|字幕|テロップ|タイトル|題名|文字|写真|画像|曲|音楽|bgm|トランジション|スロー(モーション)?|リプレイ|アップ|景色|風景"
            + "|着地|助走|技|トリック|ジャンプ|踏み切り|回転|失敗|転倒|(の|た|る)(あと|後|前)"
        let measure: String = "(の(長さ|表示(時間)?|時間))?"
        let bit: String = "(もっと|もう少し|もうちょっと|もうちょい|もう|少し|ちょっと|さらに|あと)?"
        let span: String = #"\d+(\.\d+)?秒(くらい|ぐらい|ほど|近く)?"#
        /// 「(5秒より長い場面)は短くして」「(間が長すぎる)ので短くして」
        let then: String = "((を|は|が|も)\(bit)(短く|短め|長く|長め))?"
        let why: String = "((る|た|て)?(ので|から|し|ため|んで)、?\(bit)(短く|短め|長く|長め))?"
        // 「短くしすぎないで」「これ以上短くしないで」は、短くする頼みではない
        let refusal: String = "(短く|長く)[^、。]{0,4}(すぎ|過ぎ)ない(で|ように?)"
        // 「2秒より長い無言」「2秒より長く続く」「長すぎる間を詰めて」
        let named: String = "\(span)より(も)?(長|短)(い(\(gap)|\(place))\(then)|く(続|つづ|映|写|話|しゃべ|黙))|(長|短)(い|めの|(すぎ|過ぎ)る)(\(gap)|\(place))\(then)"
            // 「長く回してる所」「長くしゃべってる所」
            + "|(長|短)く(続|つづ|映|写|話|しゃべ|喋|黙|回し|回って|撮っ|撮れ|止ま|座|立っ|歩|走|見え|残っ)[^、。\\n]{0,8}(所|ところ|とこ|場面|シーン|部分|動画|クリップ|やつ|もの)"
        // 「最後の場面をもう少し長く」「字幕を長く」「1場面は3秒より短く」
        let wished: String = "(\(gap)|\(place)|\(other))\(measure)(を|は|が|も|だけ)\(bit)(\(span)(より(も)?)?)?(短|長)(く|め|い|すぎ|過ぎ)\(why)|(カット|1枚)(を|は|が|も)?\(span)(より(も)?)?(短|長)(く|め)"
        // 「字幕が読めないから長くして」「写真が早くて見えないから長くして」
        let reasoned: String = "(字幕|テロップ|タイトル|題名|文字|写真|画像|曲|音楽|bgm|トランジション|リプレイ|着地|技)(が|は|も)[^、。\\n]{0,10}?(読め|読みづら|読みにく|見え(ない|なく)|見づら|見にく|見れ|早|速|短|一瞬|消え|終わ|間に合わ)"
            + "[^、。\\n]{0,6}?(から|ので|んで|ため)、?\(bit)(短|長)(く|め)"
            // 「後半が退屈だから短くして」
            + "|(冒頭|最初|最後|前半|後半|途中|真ん中|中盤|終盤|序盤|始まり|終わり|出だし|前置き)(の(方|ほう|部分|所|ところ|場面|シーン))?(が|は|も)[^、。\\n]{0,12}?(から|ので|んで|ため)、?\(bit)(短|長)(く|め)"
        let part: String = "pauses?|silences?|gaps?|breaks?|scenes?|parts?|shots?|bits|sections?|captions?|subtitles?|titles?|intro|outro|ending|opening|transitions?|songs?|music"
            + "|landings?|tricks?|jumps?|falls?|fails?|run-?ups?|replays?"
            + "|pausas?|silencios?|sil[eê]ncios?|escenas?|cenas?|partes?|introducci[oó]n|introdução|t[ií]tulos?|subt[ií]tulos?|legendas?|m[úu]sica"
        let link: String = #"that|which|are|is|be|should|must|could|need to|last|lasts|lasting|a bit|a little|much|even|\d+(\.\d+)? ?(s|secs?|seconds?|segundos?)|un poco|um pouco|mucho|muito"#
        // 「make the pauses 1 second shorter」「silences longer than 2 seconds」「haz las pausas más cortas」「cut the longest pause」
        let latin: String = #"\b(\#(part))( (\#(link)))* (shorter|longer|tighter|m[aá]s (cort|larg)[oa]s?|mais (curt|long)[oa]s?)\b"#
            + #"( (than|que|do que|de) (an?|half a|one|two|three|un|una|um|uma|\d+(\.\d+)?))?|\b(longer|longest|shorter|shortest) (\#(part))\b"#
        return [refusal, named, wished, reasoned, latin]
    }()

    /// 直しの文から、新しい長さ(秒。0 = 全部使う)を決める。長さのことを言っていなければ nil
    static func followUpLength(_ text: String, current: Double, footage: Double) -> Double? {
        let order = withoutReason(aboutMovie(asStatement(AutoEditOrder.asked(text).precomposedStringWithCompatibilityMapping.lowercased())))
        // 「longer than 2 seconds」だけでは、長くする頼みではない
        let plain = order.replacingOccurrences(of: #"\b(longer|shorter) than (an?|one|two|three|five|ten|\d)"#, with: "", options: .regularExpression)
        func has(_ words: [String]) -> Bool { words.contains { plain.contains($0) } }
        // 「カットを短く」はテンポのこと
        let aboutCuts = AutoEditOrder.found(plain, "カット(を|は|が|も)(もっと|もう少し|もうちょっと|もうちょい|少し|ちょっと|全部|全体的に)?(短|長)|(短|長)(め|い)の?カット|(shorter|longer) cut")
        // 「短くしすぎ」「短くて物足りない」は、長くしてほしい。「長くて退屈」は、その反対
        // 「長いので見やすくして」「長いから直して」(「長いから曲を変えて」の「長いから」は、もう除いてある)
        let since: String = "いん?(です)?(から|んで|ので(?!お?願|おね|頼|たの[むみ]|いい|良い|よい|ok|大丈夫))"
        let tooShort = AutoEditOrder.found(order, #"短く(し|なり)?(すぎ|過ぎ)|短(すぎ|過ぎ)|短\#(since)|短くて"# + complaint)
        let tooLong = AutoEditOrder.found(order, #"長く(し|なり)?(すぎ|過ぎ)|長(すぎ|過ぎ)|長\#(since)|長くて"# + complaint)
        let isShorter = AutoEditOrder.found(plain, wish("短く")) || has(["短め", "短か", "shorter"]) || AutoEditOrder.found(plain, "短い" + movieItself + "|長くない(方|ほう)が") || AutoEditOrder.found(plain, #"\b(m[aá]s cort|mais curt)[oa]\b"#)
        let isLonger = AutoEditOrder.found(plain, wish("長く")) || has(["長め", "longer"]) || AutoEditOrder.found(plain, "長い" + movieItself + "|短くない(方|ほう)が") || AutoEditOrder.found(plain, #"\b(m[aá]s larg|mais long)[oa]\b"#)
        let shorter = !aboutCuts && !tooShort && (tooLong || isShorter)
        let longer = !aboutCuts && !tooLong && (tooShort || isLonger)
        let limit = max(5, footage)
        if AutoEditOrder.requestsAllFootage(order) { return 0 }
        if !aboutCuts, let change = changesLength(by: order) { return min(limit, max(5, current + change)) }
        if let asked = AutoEditOrder.parseRange(order), AutoEditOrder.found(order, wholeLength) {
            // 「1分以上にして」「30秒から1分で」と言われて、もうその中なら、いまの長さのまま
            if asked.isWide, current >= asked.least - 0.04, current <= asked.most + 0.04 { return current }
            return min(limit, max(5, asked.aim))
        }
        // 「半分にして」「3分の2くらいの長さに」
        if let rate = share(order) { return min(limit, max(5, (current * rate).rounded())) }
        // 「倍の長さに」「2倍にして」(「3倍に」「2倍速」「スピードを2倍に」「音を倍に」は別)
        if AutoEditOrder.found(order, #"(^|[、。\n])\s*(もっと|いまの|今の|(この|今の)?(動画|映像|全体)(の(長さ|尺|時間))?[をはの]?|(長さ|尺|時間)[をは]?)*\s*(約)?(2|二)?倍(くらい|ぐらい|ほど)?(の(長さ|尺|時間))?(に(?!速|早)|で|$)|(?<![\d.])(2|二)?倍(くらい|ぐらい|ほど)?の(長さ|尺|時間)|\b(twice as long|double (the |its )?length|el doble de larg[oa]|o dobro)\b"#) { return min(limit, current * 2) }
        if shorter { return Self.shorter(current) }
        if longer { return Self.longer(current, footage: footage) }
        return nil
    }
}
