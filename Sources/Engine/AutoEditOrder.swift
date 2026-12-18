import Foundation

// =====================================================================
// おまかせ編集の「オーダー」: 「30秒のショートに。言い直しはカット」のような文章を AutoEditSettings にする。
//   1. 言葉の手がかり(長さ・スタイル・タイトル・切る / 残すもの)をこの端末だけで読む(いつでも使える)
//   2. Apple Intelligence が使える端末では、端末内 AI にも JSON で読ませて上書きする(ポイントは使わない)
// 読み取れなかった項目は今の設定のまま。読み取った内容は summary で見せる
// =====================================================================

extension AutoEditSettings {
    func forClipCut(hasBGM: Bool) -> Self {
        var s = self
        s.cutNonSpeech = false
        s.cutRetakes = false
        s.cutLookups = false
        s.addTitleCard = false
        s.titleText = ""
        s.addTransitions = false
        s.applyLook = false
        s.wantsMusic = nil
        s.useBGMBeats = hasBGM && useBGMBeats
        s.storyOrder = .chronological
        return s
    }
}

enum AutoEditOrder {

    struct Result {
        var settings: AutoEditSettings
        /// 読み取った内容の短い言葉(「ショート」「30 秒」など)
        var summary: [String]
        /// 文章に書かれた長さを設定に入れたか
        var usesOrderLength = false
    }

    /// 入力欄に入れ替わりで見せる入力例。長さは別の欄で選ぶので、例には入れない。
    /// 中身を見ないとできない頼み(「オチ」など)は、AI カットを選んでいるときだけ見せる
    static func examples(aiCut: Bool) -> [String] {
        let content = aiCut ? [
            String(localized: "失敗した所は切って、オチは必ず残して"),
            String(localized: "商品の使い心地を話している所を多めに"),
        ] : []
        return content + [
            String(localized: "笑顔の場面を中心に、テンポよく"),
            String(localized: "「えー」などの間はカットして、言い直しは最後だけ残して"),
            String(localized: "旅行のVlogに。撮った順のままで"),
            String(localized: "商品レビューを解説動画に。言い直しは最後だけ残して"),
        ]
    }

    /// keepsLength: 長さを画面で選んであるとき true。文章に別の長さが書いてあっても、選んだ長さを変えない
    /// notesLength: 選んだ長さを優先したことを summary に入れるか(長さの直しを別に読んだときは入れない)
    static func interpret(_ text: String, current: AutoEditSettings, keepsLength: Bool = false,
        notesLength: Bool = true, clipHasBGM: Bool? = nil) async -> Result {
        let order = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !order.isEmpty else { return Result(settings: current, summary: []) }
        var settings = current
        var touched = Touched()
        applyKeywords(order, to: &settings, touched: &touched)
        let durationFromWords = settings.targetDuration
        let hadDuration = touched.duration
        let hasOnlySceneTime = hasSceneTime(order)
            && parseDuration(order.precomposedStringWithCompatibilityMapping) == nil
            && !requestsAllFootage(order)

        if SubtitlePolisher.isOnDeviceAvailable, !Task.isCancelled {
            if let raw = try? await ScriptWriter.generate(engine: .onDevice, instructions: instructions,
                                                         prompt: order, apiKey: "", temperature: 0.1) {
                applyAIResponse(raw, to: &settings, touched: &touched)

                // 区間の指定を、端末内AIが動画全体の長さに変えないようにする。
                if hasOnlySceneTime {
                    settings.targetDuration = current.targetDuration
                    touched.duration = false
                } else if hadDuration {
                    settings.targetDuration = durationFromWords
                    touched.duration = true
                }
            }
        }
        if let clipHasBGM {
            settings = settings.forClipCut(hasBGM: clipHasBGM)
            touched = Touched(style: touched.style, duration: touched.duration,
                faces: touched.faces, speech: touched.speech,
                beats: touched.beats && clipHasBGM, pace: touched.pace)
        }
        let readLength = touched.duration
        var note: String? = nil
        if keepsLength, readLength {
            if notesLength, abs(settings.targetDuration - current.targetDuration) >= 0.5 {
                note = current.targetDuration > 0
                    ? String(localized: "長さは、選んだ \(durationText(current.targetDuration)) のまま")
                    : String(localized: "長さは、選んだ「全部使う」のまま")
            }
            settings.targetDuration = current.targetDuration
            touched.duration = false
        }
        return Result(settings: settings, summary: summary(settings, touched: touched) + (note.map { [$0] } ?? []),
                      usesOrderLength: readLength && !keepsLength)
    }

    // MARK: - 読み取った項目

    private struct Touched {
        var style = false
        var duration = false
        var title = false
        var faces = false
        var speech = false
        var cutSilence = false
        var cutRetakes = false
        var cutLookups = false
        var transitions = false
        var look = false
        var beats = false
        var pace = false
        var music = false
        var order = false
    }

    private static func summary(_ s: AutoEditSettings, touched t: Touched) -> [String] {
        var items: [String] = []
        if t.style { items.append(s.style.displayName) }
        if t.duration {
            items.append(s.targetDuration <= 0 ? String(localized: "全部使う") : durationText(s.targetDuration))
        }
        if t.title, s.addTitleCard {
            items.append(s.titleText.isEmpty ? String(localized: "タイトルあり") : String(localized: "タイトル「\(s.titleText)」"))
        }
        if t.faces, s.preferFaces { items.append(String(localized: "顔が映っている場面を優先")) }
        if t.speech, s.preferSpeech { items.append(String(localized: "話している場面を優先")) }
        if t.cutSilence, s.cutNonSpeech { items.append(String(localized: "話していない所を切る")) }
        if t.cutRetakes, s.cutRetakes { items.append(String(localized: "言い直しは最後だけ残す")) }
        if t.cutLookups, s.cutLookups { items.append(String(localized: "調べ物の場面を切る")) }
        if t.transitions { items.append(s.addTransitions ? String(localized: "トランジションを入れる") : String(localized: "トランジションなし")) }
        if t.look { items.append(s.applyLook ? String(localized: "スタイルに合った色味にする") : String(localized: "色味はそのまま")) }
        if t.beats, s.useBGMBeats { items.append(String(localized: "BGM のビートに合わせて切り替える")) }
        if t.pace {
            switch s.pace {
            case .fast: items.append(String(localized: "短めのカットでテンポよく"))
            case .slow: items.append(String(localized: "長めのカットでゆっくり"))
            case .normal: break
            }
        }
        if t.music, let wants = s.wantsMusic {
            items.append(wants ? String(localized: "BGM をつける") : String(localized: "BGM なし"))
        }
        if t.order {
            switch s.storyOrder {
            case .chronological: items.append(String(localized: "撮った順に並べる"))
            case .hookFirst: items.append(String(localized: "いちばんの見どころから始める"))
            case .auto: break
            }
        }
        return items
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds >= 60, seconds.truncatingRemainder(dividingBy: 60) == 0 {
            return String(localized: "\(Int(seconds / 60)) 分")
        }
        if seconds >= 60 {
            return String(localized: "\(Int(seconds) / 60) 分 \(Int(seconds) % 60) 秒")
        }
        return String(localized: "\(Int(seconds.rounded())) 秒")
    }

    // MARK: - 言葉の手がかり

    private static func contains(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.range(of: $0, options: [.caseInsensitive, .widthInsensitive]) != nil }
    }

    private static func applyKeywords(_ raw: String, to s: inout AutoEditSettings, touched t: inout Touched) {
        // 全角の英数字は半角に、半角カナは全角にそろえる(「」やカタカナはそのまま)
        let text = raw.precomposedStringWithCompatibilityMapping

        // スタイル: 「ドキュメンタリー」「ショート」のような形式の言葉を、「旅行」「家族」のような題材の言葉より優先する
        // (「家族旅行を10分のドキュメンタリーに」は Vlog ではなくドキュメンタリー)
        let formStyles: [(AutoEditStyle, [String])] = [
            (.short, ["ショート", "short", "tiktok", "リール", "reel", "縦動画"]),
            (.vlog, ["vlog", "ブイログ"]),
            (.documentary, ["ドキュメンタリー", "documentary", "documental", "documentário", "映画", "シネマ", "cinematic"]),
            (.howto, ["解説", "ハウツー", "how to", "howto", "tutorial", "explainer", "explicativo"]),
        ]
        let subjectStyles: [(AutoEditStyle, [String])] = [
            (.vlog, ["旅行", "旅", "trip", "travel", "viaje", "viagem"]),
            (.family, ["家族", "子ども", "子供", "赤ちゃん", "運動会", "family", "kids", "familia", "familiar", "família"]),
            (.howto, ["紹介", "レビュー", "手順", "review", "reseña", "análise"]),
        ]
        // 「shorter」(もっと短く)は、ショート動画のことではない
        let formText = text.replacingOccurrences(of: "shorter", with: "", options: .caseInsensitive)
        if let found = formStyles.first(where: { contains(formText, $0.1) }) ?? subjectStyles.first(where: { contains(text, $0.1) }) {
            s.style = found.0
            s.styleIsExplicit = true
            t.style = true
        }

        // 長さ: 「1分30秒」「3分半」「90秒」「2 min」。「全部」「フル」は全部使う
        if requestsAllFootage(text) {
            s.targetDuration = 0
            t.duration = true
        } else if let seconds = parseDuration(text) {
            s.targetDuration = min(max(seconds, 5), 3600)
            t.duration = true
        }

        // タイトル: 「タイトルは「…」」「タイトル『…』」
        if let title = quotedTitle(text) {
            s.addTitleCard = true
            s.titleText = title
            t.title = true
        } else if contains(text, ["タイトルなし", "タイトルはいらない", "タイトル不要", "no title"]) {
            s.addTitleCard = false
            t.title = true
        } else if contains(text, ["タイトル", "title", "título"]) {
            s.addTitleCard = true
            t.title = true
        }

        // 「顔出しなし」「顔なし」は顔を優先しない(「顔」の言葉に当たって逆に優先していた)
        if contains(text, ["顔出しなし", "顔出し無し", "顔出しng", "顔出しはしない", "顔出しはなし", "顔なし", "顔無し",
                           "顔を出さない", "顔は出さない", "顔を映さない", "顔は映さない", "顔を出したくない",
                           "no face", "without face", "faceless", "sin cara", "sin rostro", "sem rosto"]) {
            s.preferFaces = false
            t.faces = true
        } else if contains(text, ["顔", "笑顔", "笑って", "表情", "face", "smile", "sonrisa", "rostro", "sorriso", "rosto"]) {
            s.preferFaces = true
            t.faces = true
        }
        if contains(text, ["話して", "しゃべ", "トーク", "talk", "speech", "hablando", "falando"]) {
            s.preferSpeech = true
            t.speech = true
        }
        if contains(text, ["えー", "あのー", "間はカット", "間をカット", "無言", "沈黙", "間を詰", "silence", "filler",
                           "\"um", "“um", "\"eh", "“eh", "\"é", "“é", "muletilla", "silencio", "silêncio"]) {
            s.cutNonSpeech = true
            t.cutSilence = true
        }
        if contains(text, ["言い直し", "撮り直し", "噛んだ", "retake", "última toma", "última tomada"]) {
            s.cutRetakes = true
            t.cutRetakes = true
        }
        if contains(text, ["調べ物", "調べて"]) {
            s.cutLookups = true
            t.cutLookups = true
        }
        if contains(text, ["トランジションなし", "トランジションはいらない", "トランジション不要", "切り替え効果なし", "no transition"]) {
            s.addTransitions = false
            t.transitions = true
        } else if contains(text, ["トランジション", "transition"]) {
            s.addTransitions = true
            t.transitions = true
        }
        if contains(text, ["色味はそのまま", "色はそのまま", "色味そのまま", "色は変えない", "色味は変えない", "元の色",
                           "色はいじらない", "色味なし", "フィルターなし", "no color", "keep color", "keep the color",
                           "original color", "natural color", "no filter", "colores originales", "color original",
                           "sin filtro", "cores originais", "cor original", "sem filtro"]) {
            s.applyLook = false
            t.look = true
        } else if contains(text, ["色味", "エモ", "フィルム", "シネマ", "color", "look"]) {
            s.applyLook = true
            t.look = true
        }
        if contains(text, ["ビート", "リズム", "テンポよく", "テンポ良く", "beat", "rhythm", "ritmo"]) {
            s.useBGMBeats = true
            t.beats = true
        }

        // テンポ: 「テンポよく」「サクサク」は 1 カットを短く・つなぎ無しのカットを多めに。「ゆっくり」「じっくり」は長めに
        if contains(text, ["テンポよく", "テンポ良く", "テンポいい", "テンポのいい", "テンポの良い", "テンポ速め", "テンポ早め",
                           "テンポを速", "テンポを早", "サクサク", "さくさく", "短めのカット", "短いカット", "カットは短",
                           "スピーディ", "スピード感", "fast", "snappy", "quick cut", "fast-paced", "rápido", "rapido", "dinámico"]) {
            s.pace = .fast
            t.pace = true
        } else if contains(text, ["ゆっくり", "じっくり", "ゆったり", "長めのカット", "カットは長", "slow", "relaxed", "lento", "devagar"]) {
            s.pace = .slow
            t.pace = true
        }

        // BGM: 「BGMなし」を先に見る(「BGM」の言葉だけで曲をつけないように)。「BGM なし」のような空白は詰めて見る
        let packed = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
        if explicitlyRemovesMusic(raw) {
            s.wantsMusic = false
            t.music = true
        } else if contains(packed, ["BGMつけ", "BGMを付け", "BGMをつけ", "BGM付け", "BGM入れ", "BGMを入れ", "BGMをいれ",
                                  "音楽をつけ", "音楽を付け", "音楽つけ", "音楽付け", "音楽を入れ", "音楽入れ", "音楽をいれ",
                                  "曲を入れ", "曲をいれ", "曲をつけ", "曲を付け", "曲付け", "addmusic", "withmusic",
                                  "addbgm", "conmúsica", "commúsica"]) {
            s.wantsMusic = true
            t.music = true
        }

        // 並べ方: 「時系列」「撮った順」はそのままの順。「盛り上がる所から」「一番いい所から」は見どころを先頭に
        if contains(text, ["時系列", "撮った順", "撮影順", "撮影した順", "順番通り", "順番どおり", "並べた順", "順番はそのまま",
                           "chronological", "cronológico", "cronológica"]) {
            s.storyOrder = .chronological
            t.order = true
        } else if contains(text, ["盛り上がる所から", "盛り上がるところから", "盛り上がりから", "一番いい所から", "一番いいところから",
                                  "いちばんいい所から", "いちばんいいところから", "一番良い所から", "一番良いところから",
                                  "見どころから始", "見どころを最初", "見どころを先頭", "サビから", "結論から", "hook", "start with the best",
                                  "lo mejor primero", "o melhor primeiro"]) {
            s.storyOrder = .hookFirst
            t.order = true
        }
    }

    static func requestsAllFootage(_ raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()

        let negative = [
            #"全部\s*(使|つか)(わない|わず|いません|う必要はない|うのはやめ)"#,
            #"フル尺(にしない|は不要|ではなく)"#,
            #"ノーカット(にしない|ではなく|じゃなく)"#,
            #"\b(don't|do not|never)\s+use\s+(everything|all)"#,
            #"\b(not|no)\s+full length\b"#
        ]

        if negative.contains(where: {
                text.range(of: $0, options: .regularExpression) != nil
            }) {
            return false
        }

        let positive = [
            #"全部\s*(使|つか)(って|う|いたい|い切|え)"#,
            #"フル尺"#,
            #"ノーカット"#,
            #"\bfull length\b"#,
            #"\buse everything\b"#,
            #"\busar todo\b"#,
            #"\busar tudo\b"#
        ]

        return positive.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }

    static func explicitlyRemovesMusic(_ raw: String) -> Bool {
        let words = raw.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "無し", with: "なし")
        let veto = ["なしにしない", "なしではなく", "なしじゃなく", "なしにせず",
            "なしはやめ", "なしにしたくない", "外してほしくない", "消してほしくない"]
        let text: String = veto.reduce(words.filter { !$0.isWhitespace }) {
            $0.replacingOccurrences(of: $1, with: "·")
        }

        let terms = [
            "bgmなし", "bgm無し", "bgmはいらない", "bgmいらない",
            "bgm不要", "bgmは不要", "bgmを外して", "bgmを消して",
            "音楽なし", "音楽無し", "音楽はいらない", "音楽いらない",
            "音楽を外して", "音楽を消して", "曲なし", "曲はいらない",
            "曲を外して", "曲を消して", "bgmはなし", "bgmは無し", "音楽はなし", "音楽は無し"
        ]
        if terms.contains(where: { text.contains($0) }) { return true }
        guard !["don'tremove", "don’tremove", "donotremove", "nomusicchange"]
            .contains(where: { text.contains($0) }) else { return false }
        let pattern = #"(?<![a-z])(?:(?:no|without|remove)\s*(?:music|bgm)|(?:sin|sem)\s*música)(?![a-z])"#
        return words.range(of: pattern, options: .regularExpression) != nil
    }

    static func hasSceneTime(_ raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let pattern = #"(から|開始|冒頭|最初|最後|ラスト|秒目|分目|秒の所|分の所|秒のところ|分のところ|までを|までの場面|までカット|まで削|以内の無言|以上の無言|first\s+\d|last\s+\d)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// 文章の中の長さ(秒)。区間や無言の条件に使われた数値を除く。
    static func parseDuration(_ text: String) -> Double? {
        // 「1-minute」「30-second」のようにハイフンでつないだ書き方と、スペイン語・ポルトガル語の segundo(s) も読む
        // (minuto(s) は min に当たる)
        let pattern = #"(\d+(?:\.\d+)?)\s*[-‐–]?\s*(分半|分|min|minutes?|m(?![a-z])|秒|segundos?|seg(?![a-z])|sec|seconds?|s(?![a-z]))(?:\s*(\d+)\s*(秒|sec|s(?![a-z])))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        let conditions = [
            "以上", "未満", "前後", "ごと", "おき", "くらいの間", "の間",
            "以内の無言", "以下の無言", "以内の沈黙", "以下の沈黙",
            "以内の間", "以下の間", "or more", "or less"
        ]
        // 「最初の 5 秒」「10 秒目」のように、動画の一部を言っている秒は長さとして読まない
        let partHeads = ["最初の", "冒頭の", "冒頭", "はじめの", "初めの", "最後の", "ラスト", "終わりの",
                         "first", "last", "opening", "primeros", "últimos", "primeiros"]
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter { match in
            let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces).lowercased()
            let after = ns.substring(from: match.range.location + match.range.length).trimmingCharacters(in: .whitespaces)
            if partHeads.contains(where: { before.hasSuffix($0) }) {
                return false
            }

            if after.hasPrefix("目") { return false }

            let positionSuffixes = [
                "から", "の所", "のところ", "の位置", "地点",
                "までを", "までの場面", "までカット", "まで削",
                "まで切", "まで消", "以降", "以前"
            ]

            if positionSuffixes.contains(where: { after.hasPrefix($0) }) {
                return false
            }

            if before.hasSuffix("開始から")
                || before.hasSuffix("冒頭から")
                || before.hasSuffix("最初から")
                || before.hasSuffix("終わりから") {
                return false
            }

            let clause = before.components(
                separatedBy: CharacterSet(charactersIn: "、。,.!\n")
            ).last ?? before

            let rangeStart = #"\d+\s*(秒|分|分半)(\s*\d+\s*秒)?\s*(から|〜|～|-)\s*$"#

            if clause.range(of: rangeStart, options: .regularExpression) != nil {
                return false
            }

            if after.hasPrefix("〜")
                || after.hasPrefix("～")
                || after.hasPrefix("-") {
                return false
            }

            return true
        }
        guard let m = matches.first(where: { match in
            let after = ns.substring(from: match.range.location + match.range.length)
                .trimmingCharacters(in: .whitespaces)
            return !conditions.contains(where: { after.hasPrefix($0) })
        }), let value = Double(ns.substring(with: m.range(at: 1))) else { return nil }
        let unit = ns.substring(with: m.range(at: 2)).lowercased()
        var seconds: Double
        switch unit {
        case "分半": seconds = value * 60 + 30
        case "分", "min", "minute", "minutes", "m": seconds = value * 60
        default: seconds = value
        }
        if m.range(at: 3).location != NSNotFound, let extra = Double(ns.substring(with: m.range(at: 3))) {
            seconds += extra
        }
        return seconds > 0 ? seconds : nil
    }

    private static func quotedTitle(_ text: String) -> String? {
        guard let range = text.range(of: "タイトル") ?? text.range(of: "title", options: .caseInsensitive)
                ?? text.range(of: "título", options: .caseInsensitive) else { return nil }
        let after = text[range.upperBound...]
        let pairs: [(Character, Character)] = [("「", "」"), ("『", "』"), ("\"", "\""), ("“", "”")]
        for (open, close) in pairs {
            guard let start = after.firstIndex(of: open) else { continue }
            // タイトルの言葉のすぐ後ろ(10 文字以内)の括弧だけ
            guard after.distance(from: after.startIndex, to: start) <= 10 else { continue }
            let rest = after[after.index(after: start)...]
            guard let end = rest.firstIndex(of: close) else { continue }
            let title = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return String(title.prefix(60)) }
        }
        return nil
    }

    // MARK: - 端末内 AI

    private static let instructions = """
    You turn a video-editing request into settings for an automatic editor. \
    Reply with one JSON object only, no other text. Keys (use null when the request does not say):
    "style": one of "documentary", "vlog", "short", "family", "howto";
    "seconds": target length of the whole finished video in seconds (0 = use all footage; null for lengths of a part such as "the first 5 seconds");
    "title": opening title text, or "" for no title;
    "faces": prefer scenes with faces (true/false);
    "speech": prefer scenes with talking (true/false);
    "cutSilence": cut silent gaps and filler words like "um" (true/false);
    "cutRetakes": keep only the last take of repeated lines (true/false);
    "cutLookups": cut silent scenes of looking things up (true/false);
    "transitions": add transitions (true/false);
    "look": apply a color look for the style (true/false);
    "beats": cut on the music beat (true/false);
    "pace": one of "slow", "normal", "fast" (fast = short snappy cuts);
    "music": add background music (true/false);
    "order": one of "chronological" (keep shooting order) or "hook" (open with the best moment).
    The request may be in any language.
    """

    private static func applyAIResponse(_ raw: String, to s: inout AutoEditSettings, touched t: inout Touched) {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let data = String(raw[start...end]).data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let style = (json["style"] as? String).flatMap({ AutoEditStyle(rawValue: $0.lowercased()) }) {
            s.style = style
            s.styleIsExplicit = true
            t.style = true
        }
        // テンポ・並べ方は言葉の手がかりで読めなかったときだけ。"normal" は指定なしとみなす
        if !t.pace, let pace = (json["pace"] as? String).flatMap({ AutoEditPace(rawValue: $0.lowercased()) }), pace != .normal {
            s.pace = pace
            t.pace = true
        }
        if !t.order, let order = (json["order"] as? String)?.lowercased() {
            if order == "chronological" {
                s.storyOrder = .chronological
                t.order = true
            } else if order == "hook" {
                s.storyOrder = .hookFirst
                t.order = true
            }
        }
        // AI は頼まれていない項目にも false や 0 を返すことがあるので、はっきりした指定(正の秒・空でないタイトル・true)だけ使う。
        // 「全部使う」「〜しない」は言葉の手がかりの方で読む
        if let seconds = ScriptWriter.seconds(from: json["seconds"]), seconds > 0, !t.duration {
            s.targetDuration = min(max(seconds, 5), 3600)
            t.duration = true
        }
        if let title = json["title"] as? String, !t.title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                s.addTitleCard = true
                s.titleText = String(trimmed.prefix(60))
                t.title = true
            }
        }
        func flag(_ key: String, _ apply: (Bool) -> Void) {
            if let value = json[key] as? Bool, value { apply(value) }
        }
        flag("faces") { s.preferFaces = $0; t.faces = true }
        flag("speech") { s.preferSpeech = $0; t.speech = true }
        flag("cutSilence") { s.cutNonSpeech = $0; t.cutSilence = true }
        flag("cutRetakes") { s.cutRetakes = $0; t.cutRetakes = true }
        flag("cutLookups") { s.cutLookups = $0; t.cutLookups = true }
        flag("transitions") { s.addTransitions = $0; t.transitions = true }
        flag("look") { s.applyLook = $0; t.look = true }
        flag("beats") { s.useBGMBeats = $0; t.beats = true }
        // 「BGM なし」は言葉の手がかりの方で読む(AI は頼まれていなくても false を返すことがある)
        if !t.music {
            flag("music") { s.wantsMusic = $0; t.music = true }
        }
    }
}
