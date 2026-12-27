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

    /// 入力欄に入れ替わりで見せる入力例。長さは別に選べるので、例には入れない。
    /// 中身を見ないとできない頼みは、AI で作れるときだけ見せる
    static func examples(aiCut: Bool) -> [String] {
        let content = aiCut ? [String(localized: "笑っている所を多めに")] : []
        return content + [
            String(localized: "旅行のVlogに"),
            String(localized: "テンポよく、明るい曲で"),
            String(localized: "言い直しを切って、字幕も付けて"),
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

    private struct Touched: Equatable {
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

        /// 曲・題名・色・つなぎ・順番のこと(「音楽を消して」を「音楽という場面を切って」と読まない)
        var changesMethod: Bool { title || transitions || look || music || order }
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
        if contains(text, ["話して", "しゃべ", "トーク", "話を中心", "話中心", "会話を中心", "会話中心", "talk", "speech", "hablando", "falando"]) {
            s.preferSpeech = true
            t.speech = true
        }
        if contains(text, ["えー", "あのー", "えっと", "言いよどみ", "間はカット", "間をカット", "間を切", "間は切", "無言", "無音", "沈黙", "間を詰",
                           "話していない", "話してない", "しゃべっていない", "しゃべってない", "silence", "silent", "filler",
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

// MARK: - 書いた頼みを、できることごとに分ける(会話の画面)

extension AutoEditOrder {
    /// 文から分かった、設定に入れるもの以外のこと。
    /// 分からない頼みを黙って飛ばさずに、画面で「AI に頼む」か「このまま作る」かを選んでもらうために使う
    struct Reading: Equatable {
        /// 中身を見ないと選べない場面(「笑っている所」)
        var scenes: [String] = []
        /// 読み取れなかった頼み(「おばあちゃんに見せる用に」)
        var others: [String] = []
        /// この画面ではできない編集(「モザイクをかけて」)。AI に頼んでもできない
        var unsupported: [String] = []
        /// 字幕を付けるか(true)・消すか(false)。言っていなければ nil
        var captions: Bool? = nil

        /// できあがりにかける、見た目と音(「明るくして」「曲を小さく」「縦で」)
        var touches: [AutoEditChat.Touch] = []
        /// 切る時刻(「最初の5秒を切って」)
        var cuts: [AutoEditChat.Cut] = []

        var wantsCaptions: Bool { captions == true }
        var removesCaptions: Bool { captions == false }

        /// AI に頼めば伝わるもの
        var unread: [String] { scenes + others }
    }

    static func reading(_ raw: String) -> Reading {
        var result = Reading()
        for part in parts(raw) {
            let text = part.lowercased()
            var settings = AutoEditSettings()
            var touched = Touched()
            applyKeywords(part, to: &settings, touched: &touched)
            if let touch = AutoEditChat.touch(in: part) {
                result.touches.append(touch)
            } else if let cut = AutoEditChat.cut(in: part) {
                result.cuts.append(cut)
            } else if found(text, notHere) || (!touched.title && found(text, #"」(と|を|って)?(入れ|いれ|書|出し|表示)"#)) {
                result.unsupported.append(shortName(part))
            } else if let wants = captionWish(text) {
                result.captions = wants
            } else if touched.cutSilence || touched.cutRetakes || touched.cutLookups || subject(in: part) != nil {
                continue
            } else if let scene = sceneName(part) {
                result.scenes.append(scene)
            } else if !touched.changesMethod, let scene = cutTarget(part) {
                result.scenes.append(scene)
            } else if touched != Touched() || found(text, knownPlaces) || musicMood(part) != nil || isGeneric(part)
                        || AutoEditTalk.Purpose.inferred(from: part) != nil
                        || AutoEditTalk.followUpLength(part, current: 60, footage: 600) != nil {
                continue
            } else {
                result.others.append(shortName(part))
            }
        }
        return result
    }

    /// 曲と字幕のほかに、作り直しが要ること(長さ・スタイル・テンポなど)も入っているか
    static func wantsRebuild(_ part: String) -> Bool {
        var settings = AutoEditSettings()
        var touched = Touched()
        applyKeywords(part, to: &settings, touched: &touched)
        touched.music = false
        // 「エモい曲に」は、色のことではない
        if found(part.lowercased(), "曲|bgm|音楽|music|song|música|canción") { touched.look = false }
        return touched != Touched() || AutoEditTalk.followUpLength(part, current: 60, footage: 600) != nil
    }

    /// 「、」「。」や改行で分けた頼み(「」や()の中では分けない)
    static func parts(_ raw: String) -> [String] {
        let characters = Array(raw.precomposedStringWithCompatibilityMapping)
        var parts: [String] = []
        var current = ""
        var depth = 0
        for (index, character) in characters.enumerated() {
            if "「『“([".contains(character) { depth += 1 }
            if "」』”)]".contains(character) { depth = max(0, depth - 1) }
            var splits = "、。!?;\n".contains(character)
            // 「,」「.」は、後ろが空白か終わりのときだけ(「1.5 倍」では分けない)
            if character == "," || character == "." {
                splits = index + 1 == characters.count || characters[index + 1].isWhitespace
            }
            if splits, depth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// 優先して選んでほしい、映っているもの(「料理を多めに」「猫を中心に」)。端末の中で見分けられるものだけ
    static func subject(in raw: String) -> AutoEditSubject? {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        guard found(text, #"多め|多く|たくさん|いっぱい|中心|メイン|優先|主役|\b(more|mostly|focus|lots)\b|\bmás\b|sobre todo|\bmais\b|principalmente"#) else {
            return nil
        }
        let words: [(AutoEditSubject, String)] = [
            (.food, #"料理|食べ物|食べもの|ごはん|ご飯|グルメ|スイーツ|\b(food|meals?|dishes|comida|platos|pratos)\b"#),
            (.animal, #"犬|猫|ねこ|ネコ|いぬ|イヌ|ペット|動物|わんこ|にゃんこ|\b(dogs?|cats?|pets?|animals?|perros?|gatos?|mascotas?|animales|cachorros?|animais)\b"#),
            (.scenery, #"景色|風景|絶景|自然|夕日|夕焼け|街並み|町並み|紅葉|(海|山|空|花|桜|川|滝)(?=の|が|を|は|も|や|中心|メイン|多め|$)|\b(scenery|landscapes?|sunsets?|beach|sea|ocean|mountains?|paisajes?|playa|paisagem|paisagens|praia)\b"#),
        ]
        for (subject, pattern) in words {
            let shown = "(" + pattern + #")(の(所|ところ|場面|シーン|映像)|が(映|写)って(い)?る(所|ところ|場面|シーン))?"#
            guard let range = text.range(of: shown, options: .regularExpression) else { continue }
            // 「猫がジャンプする所を多めに」のような、中身を見ないと選べない頼みは別
            let rest = text.replacingCharacters(in: range, with: "")
            return found(rest, sceneNouns) ? nil : subject
        }
        return nil
    }

    /// 曲の雰囲気(「明るい曲で」「元気な感じに」)。言っていなければ nil
    static func musicMood(_ raw: String) -> BGMMood? {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        // 「画面を明るく」は、曲のことではない
        guard !found(text, "画面|映像を|画質|色を|顔を") else { return nil }
        let words: [(BGMMood, String)] = [
            (.cute, #"かわいい|かわいく|可愛い|可愛く|\b(cute|tiern[oa]|fof[oa])\b"#),
            (.stylish, #"おしゃれ|オシャレ|お洒落|スタイリッシュ|かっこいい|かっこよく|カッコいい|カッコよく|\b(stylish|cool|elegante|estilos[oa])\b"#),
            (.emotional, #"感動|エモ|泣ける|切ない|しんみり|\b(emotional|touching|emotiv[oa]|emocionante)\b"#),
            (.energetic, #"元気|ノリノリ|ノリのいい|ノリの良い|テンション|激しい|盛り上がる曲|\b(energetic|upbeat|enérgic[oa]|animad[oa])\b"#),
            (.calm, #"落ち着|静かな|癒|穏やか|おだやか|しっとり|\b(calm|relaxing|tranquil[oa]|calm[oa]|suave)\b"#),
            (.bright, #"明るい|明るく|楽しい|楽しく|楽しげ|楽しそう|ポップ|\b(bright|happy|cheerful|alegre|feliz|divertid[oa])\b"#),
        ]
        return words.first { found(text, $0.1) }?.0
    }

    // MARK: 見分けに使う言葉

    private static func found(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 会話ではできない編集(編集画面でできる)
    private static let notHere = #"モザイク|ぼかし|スローモーション|スローに|早送り|倍速|倍の速さ|逆再生|音量|ボリューム|読み上げ|ナレーション|翻訳|効果音|エフェクト|ズーム|キラキラ|手(ブレ|ぶれ|振れ)|画面分割|切り抜き|合成|グリーンバック|背景を|フォント|正方形|(縦|横)(向き|長)|(縦|横)に(して|する|変)|明るさ|画面を|鮮やかに|白黒|モノクロ|セピア|フィルターを|色を(変え(?!ない)|変更|替え|つけ|付け)|(色|色味)(を|は|が)?(もっと|もう少し|少し|ちょっと)?(鮮やか|濃|薄|明る|暗)"#
        + #"|(音|音楽|曲|bgm|声)(の音)?(を|は|が)?(もっと|もう少し|少し|ちょっと)?(大き|小さ|下げ|上げ|うるさ)|文字を|テキストを|スタンプ|ステッカー|絵文字|サムネ|表紙|カバー(画像|写真|を作)"#
        + #"|(字幕|テロップ|キャプション)[^、。]*(直|修正|間違|ずれ|ズレ|変え|変更|大き|小さ|色|位置|見にく|見づら|読みにく)|(英語|中国語|韓国語|スペイン語|ポルトガル語)(の)?(字幕|テロップ)"#
        + #"|\b(mosaic|blur|slow motion|slow-mo|fast forward|reverse|volume|voice-?over|narration|translate|sound effects?|split screen|green screen|background)\b"#
        + #"|\b(mosaico|desenfo\w+|desfo\w+|cámara lenta|câmera lenta|volumen|voz en off|narración|narração|traduc\w+|traduz\w*|efectos? de sonido|efeitos? sonoros?|pantalla dividida|tela dividida|fondo|fundo)\b"#

    /// 「〜の所」のような、場面を指す言葉
    private static let sceneNouns = #"所|ところ|とこ(?!と)|場面|シーン|部分|瞬間|\b(parts?|scenes?|moments?|shots?|where|when|partes?|escenas?|momentos?|donde|cuando|cenas?|trechos?|onde|quando)\b"#

    /// 場面を指す言葉が入っていても、中身を見なくてもできること
    private static let knownPlaces = #"見どころ|見所|(いい|良い|面白い|おもしろい|楽しい|大事な|大切な|重要な|印象的な|盛り上が(る|った|っている))(所|ところ|場面|シーン|部分)|(笑顔|顔)(の|が(映|写)っている)(所|ところ|場面|シーン)|話している(所|ところ|場面|シーン)|場所"#
        + #"|\b(best|top) (parts?|scenes?|moments?|shots?)\b|\bhighlights?\b|\b(mejores|melhores) (momentos|partes|escenas|cenas)\b"#

    /// 字幕を付けてほしいか。字幕のことを言っていなければ nil
    private static func captionWish(_ text: String) -> Bool? {
        guard found(text, #"字幕|テロップ|キャプション|\b(subtitles?|captions?|subtítulos?|legendas?)\b"#) else { return nil }
        if found(text, #"なし|無し|いらない|要らない|不要|付けない|つけない|消|外し|取って|なくし|オフ|\b(no|without|remove|delete|hide|sin|sem|quita\w*|elimina\w*|tir[ae]\w*|remov\w*)\b"#) { return false }
        if found(text, #"付け|つけ|入れ|いれ|追加|ほしい|欲しい|あり|作っ|\b(add|with|put|con|com|pon|poner|añad\w*|agreg\w*|coloc\w*|adicion\w*)\b"#) { return true }
        return found(text, sceneNouns) ? nil : true
    }

    /// 中身を見ないと選べない場面の名前(「笑っている所を多めに」→「笑っている所」)。場面のことでなければ nil
    private static func sceneName(_ part: String) -> String? {
        let text = part.replacingOccurrences(of: knownPlaces, with: "", options: [.regularExpression, .caseInsensitive])
        guard let range = text.range(of: sceneNouns, options: [.regularExpression, .caseInsensitive]) else { return nil }
        // 日本語は「〜の所」まで。英語などは語順が違うので、頼みをそのまま出す
        return isLatin(part) ? shortName(part) : shortName(String(text[..<range.upperBound]))
    }

    /// 「くしゃみを切って」「転んだのを残して」の、切る・残すもの
    private static func cutTarget(_ part: String) -> String? {
        if isLatin(part) {
            return found(part, #"\b(keep|remove|skip|drop|delete|quita|elimina|corta|conserva|remova|tire|mantenha|corte)\b"#)
                && !isGeneric(part) ? shortName(part) : nil
        }
        guard let range = part.range(of: #"(を|は)(全部|すべて|必ず|絶対(に)?|絶対)?(切|カット|消|削|抜|除|省|残)"#, options: .regularExpression) else { return nil }
        let target = String(part[..<range.lowerBound])
        return isGeneric(target) ? nil : shortName(target)
    }

    private static func isLatin(_ text: String) -> Bool {
        !text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 何を頼んだかを短く見せる(「…」で切る)
    static func shortName(_ part: String) -> String {
        let limit = isLatin(part) ? 34 : 16
        let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count <= limit ? text : String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// 「いい感じにまとめて」のように、特に決まった頼みが無いか
    private static func isGeneric(_ part: String) -> Bool {
        let text = part.lowercased()
        if isLatin(part) {
            let words = text.split { !$0.isLetter }.map(String.init)
            return words.allSatisfy { plainLatinWords.contains($0) }
        }
        var rest = text
        for word in plainWords { rest = rest.replacingOccurrences(of: word, with: "") }
        // 残りが「に」「を」のような助詞だけ
        return rest.filter { !$0.isWhitespace && !$0.isPunctuation }.count <= 2
    }

    /// 長いものから順に消す(「お願いします」より先に「します」を消すと「お願い」が残るため)
    private static let plainWords: [String] = plainWordList.sorted { $0.count > $1.count }
    private static let plainWordList: [String] = [
        "おまかせ", "お任せ", "いい感じ", "良い感じ", "いいかんじ", "よい感じ", "かっこいい", "かっこよく", "カッコいい", "カッコよく", "格好いい", "格好よく", "格好良く",
        "おしゃれ", "オシャレ", "お洒落", "かわいい", "かわいく", "可愛い", "可愛く", "見やすい", "見やすく", "わかりやすい", "わかりやすく", "分かりやすい", "分かりやすく",
        "楽しい", "楽しく", "面白い", "面白く", "おもしろい", "おもしろく", "きれい", "キレイ", "綺麗", "すてき", "素敵", "最高", "センス", "プロ", "今どき", "今っぽく",
        "流行り", "流行", "バズる", "バズり", "シンプル", "自然", "普通", "ふつう", "適当", "自由", "自動", "短く", "短め", "長く", "長め",
        "お願いします", "お願い", "おねがい", "お願いね", "ください", "下さい", "ほしいです", "ほしい", "欲しい", "見どころ", "見所", "いいところ", "いい所", "良いところ", "良い所",
        "ハイライト", "ベスト", "まとめて", "まとめ", "つなげて", "つないで", "仕上げて", "仕上げ", "編集", "カット", "動画", "映像", "ムービー", "ビデオ", "作品", "クリップ", "素材",
        "インスタ", "youtube", "ユーチューブ", "sns", "投稿", "全体的", "全体", "全部", "もう少し", "もっと", "少し", "ちょっと", "とにかく", "なんか", "それっぽく", "っぽく",
        "違う", "ちがう", "いまいち", "イマイチ", "微妙", "だめ", "ダメ", "つまらない",
        "作って", "つくって", "作る", "作り", "やって", "感じ", "かんじ", "雰囲気", "ような", "ように", "いい", "良い", "良く", "よく", "これ", "この", "それ", "して", "する", "した", "します", "です", "ます", "そうな", "だけ", "残して",
    ]

    private static let plainLatinWords: Set<String> = [
        "a", "an", "the", "my", "this", "it", "its", "me", "i", "you", "want", "would", "like", "please", "make", "turn", "create", "do", "just", "and", "or", "of", "to", "for", "with",
        "into", "from", "in", "on", "be", "is", "so", "really", "very", "more", "less", "a", "bit", "little", "edit", "edited", "video", "videos", "clip", "clips", "movie", "film", "footage",
        "nice", "good", "great", "best", "better", "cool", "fun", "funny", "simple", "clean", "pretty", "beautiful", "awesome", "auto", "automatic", "automatically", "look", "short", "shorter",
        "longer", "cut", "trim", "keep", "highlights", "instagram", "youtube", "social", "media", "post", "professional", "viral", "thanks", "ok", "okay",
        "un", "una", "el", "la", "los", "las", "de", "del", "mi", "mis", "por", "favor", "para", "que", "quede", "sea", "con", "y", "o", "en", "haz", "hazlo", "hazme", "haga", "vídeo", "vídeos",
        "edita", "editar", "edítalo", "editalo", "bonito", "bonita", "bien", "bueno", "buena", "divertido", "divertida", "sencillo", "más", "menos", "corto", "corta", "largo", "poco", "gracias",
        "um", "uma", "os", "as", "do", "da", "dos", "das", "meu", "minha", "no", "na", "e", "com", "faça", "faz", "fazer", "fique", "seja", "edite", "bom", "boa", "legal", "simples", "mais",
        "curto", "curta", "longo", "pouco", "obrigado", "obrigada", "quero", "quiero",
    ]
}
