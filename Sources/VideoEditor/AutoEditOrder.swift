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

    /// 入力欄にうすく出す、頼み方の例。中身を見ないとできない頼みは、AI で作れるときだけ、最後に見せる
    static func examples(aiCut: Bool) -> [String] {
        [
            String(localized: "旅行の思い出を1分で"),
            String(localized: "テンポよく、明るい曲で"),
            String(localized: "言い直しを切って、字幕も付けて"),
        ] + (aiCut ? [String(localized: "笑っている所を多めに")] : [])
    }

    /// クリップ 1 つのときの例。どのクリップでもできることだけ
    static var clipExamples: [String] {
        [String(localized: "話している所を多めに"), String(localized: "10秒にして"), String(localized: "顔が映っている所を中心に")]
    }

    /// keepsLength: 長さを画面で選んであるとき true。文章に別の長さが書いてあっても、選んだ長さを変えない
    /// notesLength: 選んだ長さを優先したことを summary に入れるか(長さの直しを別に読んだときは入れない)
    static func interpret(_ text: String, current: AutoEditSettings, keepsLength: Bool = false,
        notesLength: Bool = true, clipHasBGM: Bool? = nil) async -> Result {
        let order = withoutPartWishes(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !order.isEmpty else { return Result(settings: current, summary: []) }
        var settings = current
        var touched = Touched()
        applyKeywords(order, to: &settings, touched: &touched)
        let fromWords = settings
        let hadDuration = touched.duration
        // 「最初の5秒を切って」や「10秒短くして」の秒は、動画全体の長さではない
        let hasOnlySceneTime = (hasSceneTime(order)
            && parseDuration(order.precomposedStringWithCompatibilityMapping) == nil
            && !requestsAllFootage(order))
            || (!touched.duration && AutoEditTalk.changesLength(by: asked(order)) != nil)

        if SubtitlePolisher.isOnDeviceAvailable, !Task.isCancelled {
            if let raw = try? await ScriptWriter.generate(engine: .onDevice, instructions: instructions,
                                                         prompt: order, apiKey: "", temperature: 0.1) {
                applyAIResponse(raw, to: &settings, touched: &touched)

                // 区間の指定を、端末内AIが動画全体の長さに変えないようにする。
                if hasOnlySceneTime {
                    settings = settings.withLength(of: current)
                    touched.duration = false
                } else if hadDuration {
                    settings = settings.withLength(of: fromWords)
                    touched.duration = true
                }
            }
        }
        if let clipHasBGM {
            // 1 つのクリップなら、5 秒より短くもできる
            if touched.duration, let seconds = parseDuration(order.precomposedStringWithCompatibilityMapping), seconds < 5 {
                settings.targetDuration = max(1, seconds)
                if settings.most != nil { settings.limit(to: settings.targetDuration) }
            }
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
            settings = settings.withLength(of: current)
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

    private static let silenceWords = ["えー", "あのー", "えっと", "言いよどみ", "間はカット", "間をカット", "間を切", "間は切", "無言", "無音", "沈黙", "黙って", "間を詰",
                                       "話していない", "話してない", "しゃべっていない", "しゃべってない", "silence", "silent", "filler",
                                       "\"um", "“um", "\"eh", "“eh", "\"é", "“é", "muletilla", "silencio", "silêncio"]

    /// 「無音の所だけ使って」
    private static let onlyQuiet = "(無音|無言|沈黙|(話して|しゃべって)(い)?ない|静か)(な|の)?(所|ところ|とこ|部分|場面|シーン)(だけ|のみ)(を|に)?(使|残|集|し[てた])"

    /// 「静かな所を切って」「remove ums and uhs」
    private static let quietPlaces = #"(静かな|音の(ない|無い)|音が(ない|無い))(所|ところ|とこ|部分|場面|シーン)(を|は|も)?(全部|すべて)?(切|カット|削|消|飛ば|なくし|いらな|要らな)"#
        + #"|\b(cut|remove|trim|drop|delete|tighten|shorten|no|without|fewer)( out| down)?( the| all| any| my| long| longer| awkward)* (pauses?|gaps|dead air)\b"#
        + #"|\b(quita\w*|elimina\w*|recorta\w*|acorta\w*|cort[ae]|tir[ae]|remov\w*|encurt\w*|sin|sem)( todos| todas)?( los| las| os| as)?( larg[oa]s| long[oa]s)? pausas?\b"#
        + #"|(?<![時人期瞬仲手昼夜週年空世中山民居客秒分])間(が|は|を|も)[^、。\n]{0,8}?(詰め|つめ|切(?!り替)|縮め|短く|カット|削|減ら|なくし)(?!.{0,3}(すぎ|過ぎ|ない|な(い|く)で))|空白(の(所|ところ|とこ|部分|時間))?(を|は|も)"#
        + #"|間延び[^、。\n]{0,8}(詰め|つめ|切|縮め|短く|カット|削|減ら|なくし|直)"#
        + #"|\b(make|keep)( the| all| my)* (pauses|silences|gaps)( (a bit|a little|much|even))*( (shorter|tighter|short|tight|under|below|within))\b"#
        + #"|\b(haz|deja|fa[cç]a|deixe|deixa)( los| las| os| as)? (silencios|pausas|silêncios) (m[áa]s|mais) (cort|curt)[oa]s\b"#
        + #"|\b(u+mm+s?|ums|u+hm?s?|erm+s?)\b|\b(every|all the|the|my|those|these|saying) um\b"#

    /// 「切り替えを速く」「展開が早い動画に」「カット多めで」と、その反対
    private static let fastCuts = #"(切り?替え|展開|カット|場面転換)(を|が|は|も)?(もっと|もう少し|少し)?(速|早)(く|め|い)|カット(を|は|も)(もっと|もう少し|少し)?(短く|短め|細かく)|カット(の数)?(を|は|が)?(もっと|もう少し|少し)?(多め|多く|増や)"#
        + #"|テンポ(が|の)?(いい|良い|よい|よくて|良くて)[^、。\n]{0,10}(動画|映像|感じ|やつ|編集)(に|で|を|が)"#
        + #"|(テンポ|スピード)(だけ)?(を|が|も|は)?(もっと|もう少し|少し|ちょっと)?((速|早)く(?!て)|(良|よ)く|上げ(?!すぎ|過ぎ|ない)|アップ)"#
    private static let slowCuts = #"(切り?替え|展開|カット|場面転換)(を|が|は|も)?(もっと|もう少し|少し)?(遅く|長め|長く)|カット(の数)?(を|は|が)?(もっと|もう少し|少し)?(少な|減ら)|余韻"#
        + #"|(テンポ|スピード)(だけ)?(を|が|も|は)?(もっと|もう少し|少し|ちょっと)?((遅|おそ)く|落と(?!しすぎ|し過ぎ|さない)|下げ(?!すぎ|過ぎ|ない)|ダウン)"#
    /// 「展開が早いから」「切り替えが速くて見づらい」「カットを増やしすぎ」: 速くて困っている(ゆっくりにする)。tooSlow は、その反対
    private static let tooFast = #"(短い|細かい|細切れの)カット(は|を|が)?(もう)?(なし|無し|減ら|嫌|いや|やめ|苦手|だめ|ダメ|入れな|使わな)|"# + cutsAre + #"((速|早|多|短|細か)く?し?(すぎ|過ぎ)|(増やし|上げ)(すぎ|過ぎ)|(速|早|多|短|細か)い(から|ので|し|けど|んで|んだ)|(速|早|多|短|細か)(くて|いと|い(の|ん)[はがで])[^、。\n]{0,12}"#
        + #"(づら|にく|疲|つかれ|目が回|酔|落ち着か|忙し|せわし|しんど|きつ|ついて(い)?け|苦手|嫌|いや|だめ|ダメ|わからな|分からな|頭に入))|(サクサク|さくさく|テンポが?(良|よ))し?(すぎ|過ぎ)"#
    private static let tooSlow = #"(長い|(以上|超える|超え|超)の?)カット(は|を|が)?(もう)?(なし|無し|減ら|嫌|いや|やめ|苦手|だめ|ダメ|短く|入れな|使わな|避け)|"# + cutsAre + #"((遅|おそ|長|少な)く?し?(すぎ|過ぎ)|(減らし|落とし|下げ)(すぎ|過ぎ)|(遅|おそ|長|少な)い(から|ので|し|けど|んで|んだ)|(遅|おそ|長|少な)(くて|いと|い(の|ん)[はがで])[^、。\n]{0,12}"#
        + #"(退屈|眠|飽き|だる|つまら|疲|間延び|見てられ|もたつ|イライラ|いらいら|苦手|嫌|いや|だめ|ダメ))|(ゆっくり|ゆったり|じっくり)し?(すぎ|過ぎ)"#
    private static let cutsAre = #"(切り?替え|展開|カット|場面転換|テンポ|スピード)(の数)?(を|が|は|も)?(ちょっと|少し|すこし|かなり|けっこう|結構|もう)?"#
    /// 「間を詰めすぎて聞きづらい」「間が消えてる」: 間を残してほしい
    private static let tooTight = #"(無音|無言|沈黙|(?<![時人期瞬])間|静かな(所|ところ|とこ|部分))[^、。\n]{0,4}((詰め|つめ|切り|カットし|削り|消し|なくし|減らし)(すぎ|過ぎ)|(消え|(な|無)くなっ|切られ|カットされ|削られ|消され|詰まりすぎ))"#

    /// 「it's too slow」「es demasiado lento」: 困っていること(「make it very slow」「very fast」は、頼み)
    private static func latinPace(_ english: String, _ romance: String) -> String {
        let much: String = "(?:(?:way too|too|so|very|really|pretty|quite|a bit|a little|kind of) )?"
        return #"\b(?:way )?too \#(english)\b|\bdemasiado \#(romance)\b|\b\#(romance) demais\b"#
            + #"|\b(?:it|this|that|video|movie)(?:'s|’s| is| feels| seems| looks) \#(much)\#(english)\b"#
            + #"|\b(?:es|est[áa]|queda|qued[óo]|é|t[áa]|ficou) (?:muy |demasiado |muito |un poco |um pouco |bem )?\#(romance)\b"#
    }
    private static let latinTooSlow: String = latinPace("slow", "lent[oa]s?")
    private static let latinTooFast: String = latinPace("fast", "r[áa]pid[oa]s?")

    /// 場面のつなぎ方(「場面の切り替えを速く」は、テンポのこと)
    private static let joinWords = #"トランジション|\btransitions?\b|\btransici[oó]n(es)?\b|\btransiç(ão|ões)\b"#
        + #"|切り?替え(?!て|る|た|ない|(を|が|は)?(もっと|もう少し|ちょっと)?(速|早|遅|おそ|ゆっ|テンポ))"#
    private static let fewerJoins = #"(トランジション|切り?替え)((?!付け(?!ない)|つけ(?!ない)|付き|つき|入れ(?!ない)|いれ(?!ない)|入り|あり|有り|字幕|テロップ|曲|bgm|音楽|タイトル|題名|文字|効果音)[^、。\n]){0,10}"#
        + #"(なし|無し|いらな|要らな|不要|減ら|少な|控えめ|多い|多すぎ|多過ぎ|派手(すぎ|過ぎ|じゃな)|うるさ|邪魔|しつこ|やめ|外し|消し|なくし|シンプル|地味)"#
        + #"|(少ない|控えめな|シンプルな|地味な)(トランジション|切り?替え)"#
        + #"|\b(no|without|remove|delete|drop|skip|fewer|less|sin|sem|quita\w*|elimina\w*|tir[ae]\w*|menos)( more| the| any| all| so many| las| los| as| os)* (transitions?|transici\w+|transiç\w+)\b|\btransitions?( are| is)? too (much|many)\b"#

    /// 顔を見せたくない頼み(「顔を隠して」「顔が分からないように」「blur the faces」)
    private static let hiddenFaces = #"顔[^、。\n]{0,8}(隠(?!れて)|ぼか|モザイク|スタンプ|伏せ|塗|(見え|写ら|映ら|(わか|分か|判)ら)な(いよう|い形|い感じ|く)|ばれ|バレ)|(隠(?!れて)|ぼか|モザイク)[^、。\n]{0,6}顔"#
        + #"|\b(blur|hide|cover|censor|pixelate|desenfoca\w*|oculta\w*|tapa\w*|desfoca\w*|esconde\w*)\b.{0,20}\b(faces?|caras?|rostros?|rostos?)\b"#

    private static func namesRetakes(_ text: String) -> Bool {
        contains(text, ["言い直し", "撮り直し", "噛んだ", "retake", "última toma", "última tomada"])
            || found(text, #"(?<!顔出し)(?<![a-z])ng(シーン|カット|テイク|の(所|ところ|部分|場面))?(を|は)"#)
    }

    /// 「〜しないで」と言われた設定(「言い直しは切らないで」「トランジションは入れないで」)
    private static func applyRefusal(_ part: String, _ refusal: Refusal, to s: inout AutoEditSettings, touched t: inout Touched) {
        let text = withoutTitle(part)
        let leaves = refusal == .leave
        // 「無言の所は使わないで」は、切る頼み
        let all = keepsEverything(part)
        if all || contains(text, silenceWords) || found(text, #"^間(は|を|も)|\bpausas?\b|\bpauses?\b"#) {
            s.cutNonSpeech = !leaves
            t.cutSilence = true
        }
        if all || namesRetakes(text) {
            s.cutRetakes = !leaves
            t.cutRetakes = true
        }
        if all || contains(text, ["調べ物", "調べて"]) {
            s.cutLookups = !leaves
            t.cutLookups = true
        }
        if found(text, #"(?<!背景の|文字の|字幕の)色|フィルター|\b(colou?rs?|filters?|colores|cores|filtros?)\b"#) {
            s.applyLook = false
            t.look = true
        }
        if leaves {
            if found(text, #"順番|並び|\b(order|orden|ordem)\b"#) {
                s.storyOrder = .chronological
                t.order = true
            }
            if found(text, #"話し|話を|話は|声|言葉|会話|セリフ|しゃべ|喋|トーク|\b(talking|speech|voices?)\b"#), !t.cutSilence, !t.cutRetakes {
                s.preferSpeech = true
                t.speech = true
            }
            if found(text, #"顔|\bfaces?\b"#) {
                s.preferFaces = true
                t.faces = true
            }
        } else {
            if found(text, #"トランジション|切り替え(効果|の効果|のエフェクト)|\btransitions?\b|\btransicion(es)?\b|\btransiç(ão|ões)\b"#) {
                s.addTransitions = false
                t.transitions = true
            }
            if found(text, #"顔|\b(faces?|caras?|rostros?|rostos?)\b"#) {
                s.preferFaces = false
                t.faces = true
            }
        }
    }

    /// 「一番いいシーンを最初に」(「曲をサビから」は、曲のこと)
    private static let bestFirst = #"((一番|いちばん|1番|最高に?)?(いい|良い|よい|面白い|おもしろい|盛り上がる|きれいな|綺麗な)|一番の|最高の)(所|ところ|場面|シーン|部分|瞬間)(を|は)?(最初|先頭|冒頭|はじめ|初め|頭)"#
        + #"|(?<!曲を|曲は|曲の|曲も|bgmを|bgmは|bgmの|音楽を|音楽は|音楽の)サビから"#

    private static func applyKeywords(_ raw: String, to s: inout AutoEditSettings, touched t: inout Touched) {
        // 「〜しないで」は、言葉だけを拾うと反対になるので、別に読む
        defer {
            for part in parts(raw) {
                if let refusal = refusal(in: part) { applyRefusal(part, refusal, to: &s, touched: &t) }
            }
        }
        // 全角の英数字は半角に、半角カナは全角にそろえる(「」やカタカナはそのまま)。
        // 題名の中の言葉は読まない(「タイトルは「3分クッキング」」は、3 分の動画のことではない)
        let text = withoutTitle(asked(raw))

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
        let formText = text.replacingOccurrences(of: #"\bshort(er|est|en(ed|s|ing)?)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
        if let found = formStyles.first(where: { contains(formText, $0.1) }) ?? subjectStyles.first(where: { contains(text, $0.1) }) {
            s.style = found.0
            s.styleIsExplicit = true
            t.style = true
        }

        // 長さ: 「1分30秒」「3分半」「90秒」「2 min」。「全部」「フル」は全部使う
        if requestsAllFootage(text) {
            s.targetDuration = 0
            t.duration = true
        } else if AutoEditTalk.changesLength(by: text) == nil, let seconds = parseDuration(text) {
            s.targetDuration = min(max(seconds, 5), 3600)
            s.limit(to: AutoEditTalk.hasCeiling(raw) ? s.targetDuration : nil)
            t.duration = true
        }

        // タイトル: 「タイトルは「…」」「タイトル『…』」
        if let title = titleWish(raw) {
            s.addTitleCard = title != .remove
            if case .set(let name) = title { s.titleText = name }
            t.title = true
        }

        // 「顔を隠して」「顔にモザイク」は、顔を優先する頼みではない(この画面ではできないので、設定は変えない)。
        // 「顔出しなし」「顔なし」は顔を優先しない(「顔」の言葉に当たって逆に優先していた)
        if found(text, hiddenFaces) {
        } else if contains(text, ["顔出しなし", "顔出し無し", "顔出しng", "顔出しはしない", "顔出しはなし", "顔なし", "顔無し",
                           "顔を出さない", "顔は出さない", "顔を映さない", "顔は映さない", "顔を出したくない",
                           "no face", "without face", "faceless", "sin cara", "sin rostro", "sem rosto"]) {
            s.preferFaces = false
            t.faces = true
        } else if contains(text, ["顔", "笑顔", "笑って", "表情", "face", "smile", "sonrisa", "rostro", "sorriso", "rosto"]) {
            s.preferFaces = true
            t.faces = true
        }
        if contains(text, ["話して", "しゃべ", "喋", "トーク", "話を中心", "話中心", "会話を中心", "会話中心", "talk", "speech", "hablando", "falando"]) {
            s.preferSpeech = true
            t.speech = true
        }
        if found(text, tooTight) || found(text, onlyQuiet) {
            s.cutNonSpeech = false
            t.cutSilence = true
        } else if contains(text, silenceWords) || found(text, quietPlaces) {
            s.cutNonSpeech = true
            t.cutSilence = true
        }
        if namesRetakes(text) {
            s.cutRetakes = true
            t.cutRetakes = true
        }
        if contains(text, ["調べ物", "調べて"]) {
            s.cutLookups = true
            t.cutLookups = true
        }
        // 「トランジションを減らして」「切り替えを派手に」。減らす言葉は、同じ頼みの中だけで見る
        for part in parts(text) where found(part, joinWords) {
            s.addTransitions = !found(part, fewerJoins)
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
        if contains(text, ["ビート", "リズム", "テンポよく", "テンポ良く", "音ハメ", "音はめ", "曲に合わせ", "音楽に合わせ", "BGMに合わせ", "拍に合わせ", "beat", "rhythm", "ritmo"]) {
            s.useBGMBeats = true
            t.beats = true
        }

        // テンポ: 「テンポよく」「サクサク」は 1 カットを短く・つなぎ無しのカットを多めに。「ゆっくり」「じっくり」は長めに。
        // 「曲のテンポを上げて」は、曲のこと
        let paceText = text.replacingOccurrences(of: #"(曲|bgm|音楽)のテンポ[^、。\n]{0,10}"#, with: "", options: [.regularExpression, .caseInsensitive])
        // 「it's too slow」は、ゆっくりにする頼みではなく、速くする頼み
        let latinSlow = found(paceText, Self.latinTooSlow)
        let latinFast = !latinSlow && found(paceText, Self.latinTooFast)
        let pace = paceText.replacingOccurrences(of: Self.latinTooSlow + "|" + Self.latinTooFast, with: "", options: [.regularExpression, .caseInsensitive])
        let isTooFast = found(pace, tooFast) || latinFast
        if !isTooFast, found(pace, tooSlow) || latinSlow || contains(pace, ["テンポよく", "テンポ良く", "テンポいい", "テンポのいい", "テンポの良い", "テンポ速め", "テンポ早め",
                           "テンポを速", "テンポを早", "サクサク", "さくさく", "短めのカット", "短いカット", "カットは短",
                           "スピーディ", "スピード感", "fast", "speed it up", "speed up", "pick up the pace", "snappy", "quick cut", "fast-paced", "rápido", "rapido", "dinámico", "dinâmico", "ágil"]) || found(pace, fastCuts) {
            s.pace = .fast
            t.pace = true
        } else if isTooFast || contains(pace, ["ゆっくり", "じっくり", "ゆったり", "長めのカット", "カットは長", "slow", "relaxed", "lento", "devagar"]) || found(pace, slowCuts) {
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
                                  "addbgm", "conmúsica", "commúsica", "ponmúsica", "ponlemúsica", "añademúsica", "agregamúsica", "colocamúsica", "ponhamúsica",
                                  "põemúsica", "adicionamúsica", "adicionemúsica", "coloquemúsica"])
                    || found(packed, #"(bgm|音楽|曲)((は|も)?(あり|有り)(?!が)|(を|も|は|が)?((入れ|いれ)(?!替|換|かえ)|つけ|付け|足し|足す|加え|追加|ほし|欲し)(?!な|ず|く(は|も)?な|る?の(は|を)?(やめ|なし|無し|いや|嫌|だめ|ダメ|禁止)))"#) {
            s.wantsMusic = true
            t.music = true
        }

        // 並べ方: 「時系列」「撮った順」はそのままの順。「盛り上がる所から」「一番いい所から」は見どころを先頭に
        if contains(text, ["時系列", "撮った順", "撮影順", "撮影した順", "順番通り", "順番どおり", "並べた順", "順番はそのまま", "元の順", "順番を元", "順番を戻", "順番戻",
                           "chronological", "cronológico", "cronológica"]) {
            s.storyOrder = .chronological
            t.order = true
        } else if contains(text, ["盛り上がる所から", "盛り上がるところから", "盛り上がりから", "一番いい所から", "一番いいところから",
                                  "いちばんいい所から", "いちばんいいところから", "一番良い所から", "一番良いところから",
                                  "見どころから始", "見どころを最初", "見どころを先頭", "結論から", "hook", "start with the best",
                                  "lo mejor primero", "o melhor primeiro"]) || found(text, bestFirst) {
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
            #"^(動画|映像|場面)?(は|を)?全部\s*(残し|のこし|見せて|みせて)"#,
            #"フル尺"#,
            // 「10秒を超えるカットはなしで」「長いカットはなし」は、全部使う頼みではない
            #"ノーカット|(?<!ジャンプ|い|る|な|(以上|以下|以内|未満|超|超え|秒)の)カット(は)?(なし|無し)"#,
            #"\bfull length\b"#,
            #"\b(use|keep) everything\b"#,
            #"\busar todo\b"#,
            #"\busar tudo\b"#
        ]

        return positive.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }

    static func explicitlyRemovesMusic(_ raw: String) -> Bool {
        let words = withoutPartWishes(raw).precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "無し", with: "なし")
        let veto = ["なしにしない", "なしではなく", "なしじゃなく", "なしにせず",
            "なしはやめ", "なしにしたくない", "外してほしくない", "消してほしくない"]
        let text: String = veto.reduce(words.filter { !$0.isWhitespace }) {
            $0.replacingOccurrences(of: $1, with: "·")
        }

        let terms = [
            "bgmなし", "bgm無し", "bgmはいらない", "bgmいらない",
            "bgm不要", "bgmは不要", "bgmを外して", "bgmを消して", "bgmを切って", "bgmを止めて", "bgmをなくして", "bgmを取って",
            "音楽なし", "音楽無し", "音楽はいらない", "音楽いらない",
            "音楽を外して", "音楽を消して", "曲なし", "曲はいらない",
            "音楽を切って", "音楽を止めて", "音楽をなくして", "音楽を取って",
            "曲を切って", "曲を止めて", "曲をなくして", "曲を取って", "曲いらない", "曲はなし",
            "曲を外して", "曲を消して", "bgmはなし", "bgmは無し", "音楽はなし", "音楽は無し"
        ]
        if terms.contains(where: { text.contains($0) }) { return true }
        // 「BGMは入れないで」「曲は使わなくていい」
        let refused = #"(?<!同じ|作|編)(?:bgm|音楽|曲)(?:は|を|も|とか|なんか)?(?:絶対に?|もう|特に)?"#
            + #"(?:(?:付け|つけ|入れ|いれ|かけ|流さ|使わ|鳴らさ)(?:ない(?:で|よう|方|ほう|こと)|なくて|ず)|(?:付け|つけ|入れ|いれ|かけ|流し|使い|鳴らし)たくない"#
            + #"|(?:ほし|欲し)く(?:は|も)?な|(?:付ける|つける|入れる|いれる|かける|流す|使う|鳴らす)の(?:は|を|も)?(?:やめ|なし|無し|いや|嫌|だめ|ダメ|禁止))"#
        if found(text, refused) { return true }
        // 「曲なくして」「音楽消して」「BGM止めて」
        let stopped = #"(?<!同じ|作|編)(?:bgm|音楽|曲)(?:を|は|も)?(?:全部|すべて)?"#
            + #"(?:消(?:して|す(?!な)|し$)|けして|外(?:して|す(?!な))|[な無]く(?:して|す(?!な))|切(?:って|る$)|止め(?:て|る(?!な)|$)|とめて|取(?:って|り除いて)|抜いて|オフ)"#
        if found(text, stopped) { return true }
        guard !["don'tremove", "don’tremove", "donotremove", "nomusicchange"]
            .contains(where: { text.contains($0) }) else { return false }
        let pattern = #"(?<![a-z])(?:(?:no|without|remove)\s*(?:music|bgm)|(?:sin|sem)\s*música)(?![a-z])"#
            + #"|\b(?:no|without|remove|delete|drop)\s+(?:any\s+|the\s+|background\s+)+(?:music|bgm|songs?|soundtrack)\b"#
            + #"|\b(?:don't|don’t|dont|do not|never) (?:add|use|put|play|include|want|need)(?: in)?(?: any| the| a| background)* (?:music|bgm|songs?|soundtrack)\b"#
            + #"|\b(?:quita|quite|saca|elimina|borra|tira|tire|remove|remova|retira|apaga)(?: toda)? (?:la|a) (?:música|musica|canci[oó]n|trilha)(?: de fondo| de fundo)?\b"#
            + #"|\bno (?:añadas|agregues|pongas|uses|quiero|necesito)(?: la| ninguna)? música\b|\bnão (?:adicione|coloque|ponha|use|quero|preciso de)(?: a| nenhuma)? música\b"#
        return words.range(of: pattern, options: .regularExpression) != nil
    }

    static func hasSceneTime(_ raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let pattern = #"(から|開始|冒頭|最初|最後|ラスト|秒目|分目|秒の所|分の所|秒のところ|分のところ|までを|までの場面|までカット|まで削|以内の無言|以上の無言|first\s+\d|last\s+\d|\b(from|between|desde|entre)\s+\d|\bde\s+[\d:.]+\s*(s|segundos?)?\s*(a|al|até)\s+\d)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// 文章の中の長さ(秒)。区間や無言の条件に使われた数値を除く。
    /// 長さが 2 つ書いてあれば、できあがりの方(「10分の動画を3分に」は 3 分。「10分の動画を短く」には、できあがりの長さは無い)
    /// 「1:30で」は 1 分 30 秒(「1:10から1:20」は時刻、「9:16」は画面の形)
    /// 「一分」「三十秒」「a minute」「half a minute」も、数字にそろえる
    static func clockAsWords(_ text: String) -> String {
        let clock = text.replacingOccurrences(of: #"(?<![\d:])(?!9:16)(\d{1,2}):([0-5]\d)(?![\d:])(?=\s*(くらい|ぐらい|ほど|以内|以下|未満|を?(超え|越え|こえ|オーバーし)(ない|ず)|(より|以上)も?(長く|に)?(し|なら)(すぎ)?ない|で|に(?!1回)|まで(?!の|を|切|カ|消|削)|$))"#,
                                              with: "$1分$2秒", options: .regularExpression)
            // 「1分30で」
            .replacingOccurrences(of: #"(\d{1,2})分([1-5]\d)(?=(で|に|くらい|ぐらい|ほど|以内|以下|まで)|$)"#, with: "$1分$2秒", options: .regularExpression)
        return numberWords.reduce(clock) { $0.replacingOccurrences(of: $1.words, with: $1.number, options: [.regularExpression, .caseInsensitive]) }
    }

    /// 「十分」(じゅうぶん)は、長さとして読まない
    private static let numberWords: [(words: String, number: String)] = {
        let digits = ["一", "二", "三", "四", "五", "六", "七", "八", "九"].enumerated().map {
            (words: "(?<![一二三四五六七八九十数第])" + $0.element + "(?=分(?!の[一二三1-9]|[一二三]秒))", number: "\($0.offset + 1)")
        }
        let seconds = [("四十五", "45"), ("三十", "30"), ("十五", "15"), ("二十", "20"), ("六十", "60"), ("九十", "90"), ("十", "10"), ("五", "5"), ("三", "3")].map {
            (words: "(?<![一二三四五六七八九十数])" + $0.0 + "(?=秒)", number: $0.1)
        }
        let latin = [
            (#"\bhalf a minute\b"#, "30 seconds"), (#"\bmedio minuto\b|\bmeio minuto\b"#, "30 segundos"),
            (#"\b(a|one|un|um)(?= (minute|minuto)\b)"#, "1"), (#"\b(two|dos|dois)(?= (minutes|minutos)\b)"#, "2"),
            (#"\b(three|tres|três)(?= (minutes|minutos)\b)"#, "3"), (#"\b(five|cinco)(?= (minutes|minutos)\b)"#, "5"),
            (#"\b(ten|diez|dez)(?= (minutes|minutos|seconds|segundos)\b)"#, "10"), (#"\b(fifteen|quince|quinze)(?= (seconds|segundos)\b)"#, "15"),
            (#"\b(thirty|treinta|trinta)(?= (seconds|segundos)\b)"#, "30"), (#"\b(sixty|sesenta|sessenta)(?= (seconds|segundos)\b)"#, "60"),
        ].map { (words: $0.0, number: $0.1) }
        return digits + seconds + latin
    }()

    /// 頼まれた長さ(秒)。「1〜2分で」「1分以上に」なら、aim = 作るときの長さ、least = 届けばよい長さ、most = 超えない長さ
    struct AskedRange: Equatable {
        var aim: Double
        var least: Double
        var most: Double
        /// 幅のある言い方か
        var isWide: Bool { least < most }

        init(_ seconds: Double) { (aim, least, most) = (seconds, seconds, seconds) }
        init(aim: Double, least: Double, most: Double) { (self.aim, self.least, self.most) = (aim, least, most) }
    }

    static func parseDuration(_ raw: String) -> Double? { parseRange(raw)?.aim }

    static func parseRange(_ raw: String) -> AskedRange? {
        /// 「(2秒)より長い」「(3秒)を超える」「longer than」のような、くらべ方
        let than: String = "(以上|以下|以内|未満|超え?|を?(超|越|こ)える|より(も)?(長い|短い|長く|短く))"
        let latinThan: String = #"(no )?(longer|more|greater) than|(shorter|less) than|over|above|under|below|within|max|m[áa]s (de|(larg|cort)[oa]s? (que|de))"#
            + #"|mais (de|(long|curt)[oa]s? (do que|que|de))|mayores (a|de|que)|maiores (do que|que|de)|superiores a"#
        /// 「any pause that lasts」「las pausas que duran」(「a video without pauses that lasts」は、動画のこと)
        let latinGap: String = #"\b((pause|silence|gap)( (that|which))?( (lasts|lasting|is|goes on|runs))?|(pauses|silences|gaps)( (that|which))?( (last|lasting|are|go on|run))?"#
            + #"|(pausas?|silencios?|silêncios?)( que (dur[ae]n|dur[ae]m|durarem))?)( for)?"#
        let quiet: String = "無言|無音|沈黙|(静かな|話して(い)?ない|しゃべって(い)?ない|黙って(い)?る)(所|ところ|とこ|部分|時間)"
        let around: String = "間?(くらい|ぐらい|ほど|近く|前後)?"
        let gapBefore: String = "(\(quiet)|(?<![時期人瞬昼夜手仲空年週区民日月分秒合])(?<!(この|[夏冬春秋旅休]の|休みの|旅行の|滞在の|留守の))間)(の(所|ところ|とこ|部分|長さ|時間))?(は|を|が|も|に)?$"
            + "|\(latinGap)( (to|at|of|should|must|can|be|are|is|a|de|en|em|\(latinThan)))*$"
        // 10 秒より長くても、間そのものの長さ(「無言が30秒続く」「間は15秒以内に」「a pause of 20 seconds」)
        let gapOwnBefore: String = #"(が|も|は)$|(^|[、。\n\s])((話|会話|場面|シーン|カット)の)?間を$|\b(last|lasting|lasts|goes on|go on|runs?|dur[ae]n|dur[ae]m|durarem)( for)?( (\#(latinThan)))?$"#
            + "|\(latinGap)( (of|de|are|is|be|should|must|can|\(latinThan)))+$"
        /// 「20秒くらいの無言」「2秒より長い間を」「the 20 second pause」
        let gapNext: String = "^\(around)\(than)?(の|も)?(続く|続いた|続いてる|ある|あいた|空く|空いた)?(無言|無音|沈黙|間が(?!(ちょうど|一番|いちばん)?(いい|良い|よい|理想|ベスト|ほし|欲し|希望|限界|限度|上限))"
            + "|(誰も|だれも|何も|なにも)?(話して|しゃべって)(い)?ない|黙って|静かな(所|ところ|とこ|部分|時間|場面|シーン))"
            + #"|^\#(around)\#(than)(の)?間(を|は|も|の(所|ところ|とこ))|^ ?(long |of |de )?(pauses?|silences?|gaps?(?! year)|pausas?|silencios?|silêncios?)\b(?!-)"#
        /// 「1秒以下の場面」「5秒より長いカット」
        let partNext: String = "^\(around)\(than)(の)?(場面|シーン|カット|クリップ(?!(を|が)(作|つく|いい|良い|よい|ほし|欲し))|ショット|写真|所|ところ|とこ|部分)(を|は|が|も|だけ|しか|とか|なし|無し|[、。]|$)"
        let gapOwnAfter: String = #"^(くらい|ぐらい|ほど|近く)?(も|が)?(ある|あっ|あり|続|つづ|空[いくけ]|あい|入っ|入る|カット|切|消|削|詰|以内|以下|未満|まで|long\b)"#
        /// 「videos sin silencios de 30 segundos」は、動画の長さ
        let withoutGap: String = #"\b(no|without|sin|sem|zero)( [a-zà-ÿ]+)? (pauses?|silences?|gaps?|pausas?|silencios?|silêncios?) (of|de|lasting|that lasts|which lasts)$"#
        let text = clockAsWords(raw)
        // 「1-minute」「30-second」のようにハイフンでつないだ書き方と、スペイン語・ポルトガル語の segundo(s)・minuto(s) も読む
        let second = "秒|segundos?|seg(?![a-z])|seconds?|secs?(?![a-z])|s(?![a-z])"
        let pattern = #"(\d+(?:\.\d+)?)\s*[-‐–]?\s*(分半|分|minutes?|minutos?|mins?(?![a-z])|m(?![a-z])|"# + second
            + #")(?:\s*(?:(?:and|y|e)\s+)?(\d+)\s*("# + second + "))?"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        let conditions = [
            "以上", "ごと", "おき", "ずつ", "間隔", "くらいの間", "の間", "で切り替", "で切替", "でフェード", "の無音", "の無言", "の沈黙",
            "以内の無言", "以下の無言", "以内の沈黙", "以下の沈黙",
            "以内の間", "以下の間", "or more"
        ]
        // 「最初の 5 秒」「10 秒目」のように、動画の一部を言っている秒は長さとして読まない
        let partHeads = "(最初|冒頭|はじめ|初め|始め|始まり|出だし|頭|最後|ラスト|終わり|おわり|末尾|後ろ|うしろ|お尻|おしり|真ん中|途中|中盤|直前|直後)の?(約|だいたい)?$"
            + "|(first|last|opening|primeros|últimos|primeiros)$"
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter { match in
            let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces).lowercased()
            let after = ns.substring(from: match.range.location + match.range.length).trimmingCharacters(in: .whitespaces)
            // 「make it last 30 seconds」は、できあがりの長さ
            if found(before, partHeads), !found(before, #"\b(it|this|should|must|to|will|video|movie|clip|reel) last$"#) {
                return false
            }

            if after.hasPrefix("目") { return false }
            // 「3分の1にして」は、割合。「30秒の前後を切って」は、動画の一部
            if found(after, #"^(の\s*\d(?!\s*(カット|場面|シーン|本|つ|枚))|の?前後(を|の(所|ところ|とこ|場面|シーン|部分)))"#) { return false }

            // 「45秒に変な音がする」「remove the cough at 0:45」は、動画の中の一点
            if found(after, momentAfter) || found(before, #"\b(at|after|before|since|until|near|from)$"#) || found(after, #"^in\s*($|[,.!?\n])"#) { return false }
            // 「en 0:45」「around 0:45」(clockAsWords で「分」「秒」になっている)は、短くする言葉があるときだけ長さ
            if found(before, #"\b(en|em|on|by|around|about|no|na|a las?|às?|del?|do)$"#), found(ns.substring(with: match.range), "分"), !found(before, shortens) { return false }

            // 「cut from 10 to 15 seconds」「corta de 10 a 15 segundos」「the part between 10 and 20 seconds」は、動画の一部のこと
            // (「between 30 and 60 seconds」だけなら長さ)。
            if found(before, #"\b(cut|remove|trim|drop|delete|skip|keep|corta|quita|elimina|recorta|deja|conserva|corte|tire|remova|deixe|mantenha"#
                     + #"|parts?|bits?|scenes?|sections?|moments?|shots?|partes?|trozos?|escenas?|momentos?|cenas?|trechos?)\b"#),
               found(before, #"\b(from|between|de|desde|entre)\s+[\d:.]+\s*(s|secs?|seconds?|segundos?)?\s*(to|until|and|a|al|hasta|y|até|e|-)$"#)
                || (found(before, #"\b(from|between|de|desde|entre)$"#) && found(after, #"^(to|until|and|a|al|hasta|y|até|e|-)\s*\d"#)) {
                return false
            }

            let positionSuffixes = [
                "から", "の所", "のところ", "の位置", "地点",
                "までを", "までの場面", "までカット", "まで削",
                "まで切", "まで消", "以降", "以前"
            ]

            // 「1分まで切り詰めて」は、できあがりの長さ
            if positionSuffixes.contains(where: { after.hasPrefix($0) }), !found(after, #"^まで切り?詰"#) {
                return false
            }

            // 「30秒より前を切って」「1分までは消して」「cut from the start to 0:30」「corta de 1 minuto hasta el final」も、動画の一部
            if found(after, partAfter) || found(before, partBefore) { return false }

            let clause = before.components(
                separatedBy: CharacterSet(charactersIn: "、。,.!\n")
            ).last ?? before

            let rangeStart = #"\d+\s*(秒|分|分半)(\s*\d+\s*秒)?\s*(から|〜|～|-)\s*$"#

            // 「30秒から1分くらいで」は、できあがりの長さ(「10秒から15秒を消して」は、動画の一部)
            let isOnlyRange = after.isEmpty && found(before, #"^((動画|映像|全体)?の?(長さ|尺|時間)(は|を|が)?)?(だいたい|約)?\d+(秒|分|分半)?(から|〜|~|-)$"#)
            if clause.range(of: rangeStart, options: .regularExpression) != nil, !isOnlyRange, !found(after, rangeOfLength) {
                return false
            }

            // 「30秒→15秒」は、15 秒にすること
            if after.hasPrefix("〜")
                || after.hasPrefix("～")
                || after.hasPrefix("-") || found(after, "^(→|⇒|➡|=>)") {
                return false
            }

            return true
        }
        func length(of match: NSTextCheckingResult) -> Double {
            let value = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let unit = ns.substring(with: match.range(at: 2)).lowercased()
            let extra = match.range(at: 3).location == NSNotFound ? 0 : Double(ns.substring(with: match.range(at: 3))) ?? 0
            if unit == "分半" { return value * 60 + 30 + extra }
            return (unit.hasPrefix("分") || unit.hasPrefix("m") ? value * 60 : value) + extra
        }

        let lengths = matches.compactMap { match -> (match: NSTextCheckingResult, rank: Int, asked: AskedRange)? in
            let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces).lowercased()
            let after = ns.substring(from: match.range.location + match.range.length).trimmingCharacters(in: .whitespaces).lowercased()
            let isAtLeast = length(of: match) >= 10 && (found(after, atLeast) || found(before, leastBefore))
            // 「30秒から1分の間で」は、できあがりの長さ
            let isBetween = (found(after, between) && found(before, rangeBefore)) || found(after, #"^の間に[^、。\n]{0,10}(まと|収め|おさめ|詰め込)"#)
            guard isAtLeast || isBetween || !conditions.contains(where: { after.hasPrefix($0) }) else { return nil }
            // 「2秒未満の無言」「pauses of 2 seconds or less」は、間の長さ。「1分未満で」「make it 30 seconds or less」は、できあがりの長さ
            if after.hasPrefix("未満"), !found(after, underAfter) { return nil }
            if found(after, #"^or (less|under|shorter)\b"#), !found(before, #"(^|[,.!?]|\b(it|this|be|last|to|in|into|under|video|movie|clip|reel|short))$"#) { return nil }
            // 「1カット3秒以内で」「場面は3秒くらいで」は、1 つの場面の長さ
            if found(before, #"((1|一|ワン|ひと|各|どの|それぞれの)(カット|場面|シーン|クリップ|ショット)(は|を|が|も|につき|あたり|の長さ(は|を)?)?|(?<!この|その|今の|いまの)(カット|場面|シーン|クリップ|ショット)(は|の長さ(は|を)))(全部|だいたい|なるべく|約)?$"#) { return nil }
            // 「タイトルは3秒で」「写真1枚3秒で」「最後の場面を5秒に」は、その所の長さ(前は、5 秒の動画になった)
            if found(before, ownPart) || found(after, perPart) { return nil }
            if length(of: match) <= 10, found(after, shortItem) || (found(before, shortPart) && !found(after, gathered)) { return nil }
            // 「着地は3秒くらい見せて」「転んだ所は2秒で」「技のあと1秒残して」も
            if length(of: match) < 10 {
                let isAboutPart = found(before, topic) && !found(before, movieTopic) && !found(after, gathered)
                if isAboutPart || found(before, perOne) || found(after, shownFor) || found(after, switches) { return nil }
            }
            // 「無言は2秒以内に」「keep pauses under 2 seconds」は、間の長さ(前は、5 秒の動画になった)。
            // 10 秒より長ければ、「長い間を1分に」「cut the silences to 30 seconds」のように、動画の長さのことが多い
            // 「30秒 無言カット」は、30 秒の動画で、無言を切る
            let isApart = length(of: match) >= 10 && found(after, "^間?(くらい|ぐらい|ほど)?(で)?(無言|無音|沈黙|間)(は|を|も)?(カット|なし|無し|抜き|ぬき)")
            if !isApart, found(after, gapNext) || found(after, partNext) { return nil }
            if found(before, gapBefore) {
                let isOwn = found(after, gapOwnAfter) || (found(before, gapOwnBefore) && !found(before, withoutGap))
                if isOwn || length(of: match) <= 10 { return nil }
            }
            if found(after, footageAfter) || (found(before, footageBefore) && found(after, #"^(long )?(videos?|clips?|footage|recordings?|movies?|films?)\b"#))
                || (found(before, #"\b(video|vídeo|clip|película|filme|grabación|gravação) (de|con|com)( unos| uns)?$"#)
                    && (found(after, #"\b(en|a|em|para) \d"#) || found(before, footageBefore))) { return nil }
            // 「1分以上で」は、少し長めに。「1〜2分で」は、2 分を超えないように(できあがりは、拍に合わせて少し前後する)
            let size = length(of: match)
            var asked = AskedRange(size)
            if isAtLeast {
                asked = AskedRange(aim: (size * 1.09).rounded(), least: size, most: .infinity)
            } else if let low = lowEnd(before, after, high: size, unit: ns.substring(with: match.range(at: 2)).lowercased()) {
                asked = AskedRange(aim: (size * 0.92).rounded(), least: low, most: size)
            }
            return (match, found(after, wantedAfter) || found(before, wantedBefore) ? 1 : 0, asked)
        }
        guard let chosen = lengths.first(where: { $0.rank == 1 }) ?? lengths.first else { return nil }
        return chosen.asked.aim > 0 ? chosen.asked : nil
    }

    /// 「1〜(2分)」「30秒から(1分)」「2、(3分)」「between 30 and (60 seconds)」の、短い方の長さ(秒)。
    /// 「旅行2026、(30秒)」「2分から(30秒)に」「30秒から(1分)に伸ばして」は、幅ではない(前は、28 秒や 55 秒にしていた)
    private static func lowEnd(_ before: String, _ after: String, high: Double, unit: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: rangeBefore), !found(before, changesFrom),
              let match = regex.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: before).map { String(before[$0]) } ?? "" }
        let own = group(4)
        let joint = group(5)
        let kind = own.isEmpty ? unit : own
        guard let value = Double(group(3)) else { return nil }
        // 「1分30秒〜(2分)」
        let minutes = (Double(group(2)) ?? 0) * 60
        let low = minutes + (kind == "分半" ? value * 60 + 30 : (kind.hasPrefix("分") || kind.hasPrefix("m") ? value * 60 : value))
        guard low > 0, low < high else { return nil }
        // 「2、3分」「20, 30 seconds」は、近い数のときだけ(「top 10, 15 seconds」「part 2 - 30 seconds」は、番号と長さ)
        let start = Range(match.range, in: before).map { before[..<$0.lowerBound].trimmingCharacters(in: .whitespaces) } ?? ""
        if joint == "、" || joint == "," { return own.isEmpty && low >= high * 0.5 && !found(start, "[a-zà-ÿ]$") ? low : nil }
        if own.isEmpty, ["-", "–", "~", "〜", "～"].contains(joint), low < high * 0.15 { return nil }
        // 「30秒か1分」は、どちらか
        if ["か", "or", "o", "ou"].contains(joint) { return own.isEmpty ? low : nil }
        if ["and", "y", "e"].contains(joint) { return group(1).isEmpty ? nil : low }
        if joint == "から", found(after, "^に(し|変|かえ|伸|延|のば|短|縮)") { return nil }
        return low
    }

    /// 「(1分)以上にして」「(1分)以上の動画に」(「10秒以上の場面」「2秒以上の無言」は、動画の長さではない)
    private static let atLeast = #"^以上(に(し|す|な|まと)|で(?!切|カ|消|削)|の(長さ|尺|(動画|映像|ムービー|ビデオ|ショート|リール)(に|で|が(いい|良い|よい|ほし|欲し)|$))|は?(ほし|欲し|必要)|が(いい|良い|よい)|$|[、。])|^(は|を)?(超え|越え|こえ)(たい|てほし|て欲し)"#
    /// 「最低でも(1分)」「at least (1 minute)」
    private static let leastBefore = #"(最低(でも|限)?|少なくとも|せめて|\b(at least|al menos|por lo menos|pelo menos|no m[íi]nimo|m[íi]nimo))、?$"#
    /// 「30秒から(1分)の間で」(「10秒から20秒の間を切って」は、動画の一部)
    private static let between = "^の間(くらい|ぐらい)?(で(?!切|カ|消|削)|に(し(?!ゃ)|まと|収|おさ|なる|編集|縮|短)|が(いい|良い|よい)|$)"
    /// 「30秒から(1分)くらいで」
    private static let rangeOfLength = between + #"|^((くらい|ぐらい|ほど|程度)($|[、。])|(くらい|ぐらい|ほど|程度|以内)*(で(?!切|カ|消|削)|に(し|まと|収|おさ|な|編集|伸|延|のば|短|縮|変)|の(長さ|尺|(動画|映像|ムービー|ビデオ|ショート|リール|vlog)(に|で|が(いい|良い|よい)|$))|が(いい|良い|よい|理想)))"#
    /// 1 = between、2 = 分(「1分30秒」のとき)、3 = 数、4 = 単位、5 = つなぎの言葉
    private static let rangeBefore: String = {
        let unit = "(分半|分|秒|seconds?|secs?|s|minutes?|mins?|segundos?|minutos?)?"
        return #"(\b(?:between|entre) )?(?<![0-9a-z第./:月-])(?:(\d+)分)?(\d+(?:\.\d+)?)\s*\#(unit)\s*(から|〜|～|~|-|–|か|、|,|\b(?:to|or|a|o|ou|até|hasta|and|y|e)\b)\s*$"#
    }()
    /// 「shorten it from 2 minutes to (30 seconds)」「cut 10 to (15 seconds)」は、幅ではない
    private static let changesFrom = #"\b(cut|remove|trim|drop|delete|skip|shorten|reduce|bring|take|go|extend|lengthen|stretch|expand|change|increase|corta|quita|elimina|recorta|corte|tire|remova|reduc\w*|reduz\w*|acort\w*|encurt\w*|alarg\w*|extiend\w*|estend\w*|aument\w*|pasa\w*|cambia\w*|mud[ae]\w*)\b"#

    /// 時刻のすぐ後ろが、動画の中の一点を言っているか(「45秒に変な音がする」「0:45で字幕がずれてる」)。「45秒にまとめて」「45秒でテンポよく」は長さ
    static let momentAfter: String = {
        let made = "ぴった|ピッタ|ちょうど|丁度|きっちり|きっかり|うまく|上手|いい感じ|良い感じ|いいかんじ|ぎゅっ|ギュッ|さくっ|サクッ|なるべく|できるだけ|だいたい|大体|なんとか|もっと|さらに|全部|全体|テンポ|見どころ|見所|ハイライト|要点"
            + "|(?:この|その)?(?:動画|映像|ムービー|ビデオ|長さ|尺|時間|話|内容)(?:を|全体|全部)|これを"
            + "|し[てたろよとなま]|する|しゅ|まと|まで|縮|ちぢ|短[くめ縮]|長[くめさ]|収|おさ|納|抑|切(?!り?替|れ|ら)|カット(?!され)|編集|仕上|調整|調節|合わせ|あわせ|揃|そろ|お?願|おね|おま|作|つく|伸|延|のば|詰|つめ|変[えわ更]"
            + "|要約|ダイジェスト|圧縮|減ら|削|凝縮|戻し|でき|出来[たなま]|な[らり]|なる(?!と)|近づ|統一|設定|指定|制限|限定|トリミング|よろ|は|も(?=でき|し|なる)|ね|よ(?=$|[、。\\s])|[、。,.!?\\s]|$"
        let into = "に(?!\\s*(?:\(made)))(?![^がを、。\\n]{0,10}(?:まとめ|縮め|収め|おさめ|編集|仕上げ|カット(?!され)|作って|作り|要約|[くに]して|短く|詰め))"
        let trouble = "ずれ|ズレ|消え|切れ|途切|おかし|変(?![えわ更])|止ま|飛ん|飛び|乱れ|聞こえ|きこえ|抜け|フリーズ|固ま|真っ暗|ブレ|ぶれ|揺れ|入って|映って|写って|うるさ|鳴|出な|出て(?:い)?な"
        let place = "で(?=(?:[^、。\\n]{1,16}?[がはも][^、。\\n]{0,10}|(?:急に|いきなり|突然|なぜか)?)(?:\(trouble)))(?![^、。\\n]{0,8}(?:所|ところ|とこ|場面|シーン|部分|動画|映像|の[をが]))|で(?:分割|分け|区切)"
        return "^(?:くらい|ぐらい|ほど|前後|あたり|辺り|付近|頃|ごろ|ころ)*(?:\(into)|\(place))"
    }()
    private static let shortens = #"\b(resum|res[uú]m|acort|ac[oó]rt|reduc|reduz|encurt|shorten|condens|trim (it|this|the video)|cut (it|this|the video)|make|hazlo|haz|faça|deja(lo)?|v[ií]deos?|clips?)"#

    private static let partAfter = #"^(以後|より(も)?(前|まえ|手前|後|あと|うしろ|先)|まで(は|の(間|所|ところ|とこ|部分))\s*(全部|ぜんぶ)?(切|カット|削|消|いらない|要らない|不要|飛ば))"#
        + #"|^((to|until|till|through|hasta|até|al?|ao|-) (the |el |o )?(very )?(end|final|fin|fim)|onwards?|en adelante|em diante)\b"#
    private static let partBefore = #"(開始|スタート|冒頭|最初|はじめ|初め|始め|頭|終わり)(から|〜|~)$"#
        + #"|\b(start|beginning|inicio|principio|comienzo|início|começo) (to|until|till|through|up to|hasta|até|al?)$|\b(después|despues|depois|antes|a partir) (de|do|dos)$"#

    /// 動画の中の、決まった所に付くことば(「タイトルは(3秒)」「1枚(3秒)」「each photo for (3 seconds)」)
    private static let ownEnglish = "titles?|captions?|subtitles?|intro|outro|opening|ending|transitions?|logo|slow ?mo(tion)?|(each|every|per|first|second|third|last|final|next) (photo|picture|image|slide|clip|scene|shot)"
    private static let ownLatin = "t[ií]tulos?|introducci[oó]n|introdução|abertura|transici[oó]n(es)?|transiç(ão|ões)|cada (foto|imagen|imagem|clipe?|escena|cena|toma)"
    private static let ownPart: String = {
        let place = "(最初|最後|冒頭|はじめ|初め|始め|ラスト|次|1つ|ひとつ|一つ|[1-9一二三四五][つ番]目)の?(場面|シーン|カット|クリップ|ショット|所|ところ|とこ|部分|写真)"
        let item = "タイトル|題名|字幕|テロップ|文字|テキスト|キャプション|ロゴ|スタンプ|ステッカー|曲|音楽|bgm|効果音|ナレーション|トランジション|切り?替え|フェード(イン|アウト)?|スロー(モーション)?"
        let end = "オープニング|エンディング|イントロ|アウトロ|出だし|つかみ|前半|後半"
        let when = "((最初|最後|頭|冒頭|途中|真ん中)(に|で|の))?"
        return "(\(item)|\(end)|\(place))(の(長さ|表示(時間)?|時間))?(を|は|が|も|だけ)\(when)\(each)$|(1|一)枚(を|は|が|も|につき|あたり|ごとに?)?$"
            // 「no captions 30 seconds」は、30 秒の動画(つなぎの言葉が無い)
            + #"|\b(\#(ownEnglish))( (card|scene|shot|text))?( (should|must|to|be|is|are|for|last|at|about|around|only|just|stay|under|within|below|max|up to|(no )?(less|more|longer|shorter) than))+$"#
            + #"|\b(\#(ownLatin))( (debe|deben|que|dur[ae][nm]?|durar|sea|sean|ser|seja|por|durante|a|unos|uns|em|en))+$"#
    }()
    /// 10 秒までなら、その所の長さ(「写真は(3秒)」「場面を(5秒)」。「写真を30秒に」は、動画の長さ)
    private static let shortPart = "(?<!この|その|今の|いまの)((場面|シーン|カット|ショット)(を|が|も)|(写真|画像|スライド|静止画|最初|最後|冒頭|ラスト|締め|終わり|タイトル|オープニング|エンディング|イントロ)(を|は|が|も)?)\(each)$"
        + #"|\b(photos|pictures|images|slides|fotos|im[aá]genes|imagens)( (should|must|to|be|are|for|last|at|about|around|duren|durem|por|durante|a))*$"#
        + #"|\b(t[ií]tulo|introducci[oó]n|introdução|abertura|transici[oó]n|transição) (de|con|com)$|\b(\#(ownEnglish))( (card|scene|shot|text))?$|\b(\#(ownLatin))$"#
    /// 「着地は(3秒)」「技のあと(1秒)」「hold the landing for (3 seconds)」(「動画は(8秒)」「これを(8秒)」は、動画の長さ)
    private static let topic = "((?<!じゃ|で)(を|は|が|も)|(の|た|る)(あと|後|前)(に|で)?)(、)?(少し|ちょっと)?\(each)$"
        + #"|\b(show|hold|keep|leave|muestra|mostra|mostre|mant[eé]n|mantenha) (?!(it|this|that|everything|the (whole|entire|video|movie|clip|reel))\b)[a-zà-ÿ' ]{2,30}?( (for|at|por|durante))?$"#
    /// 「技ごとに(3秒)」「1つ(3秒)くらいでつないで」
    private static let perOne = "((ごと|毎|につき|あたり)(に|で)?|(1|一|ひと)(つ|人|本|個|回|行|文))(、)?\(each)$"
    private static let movieTopic = "(動画|映像|ビデオ|ムービー|作品|全体|全部|ぜんぶ|合計|トータル|長さ|尺|時間|ショート|リール|ストーリーズ?|vlog|ダイジェスト|広告|(?<![a-z])(cm|gif|pv|mv)|予告(編)?|ティザー|ループ|編集|これ|それ|今の|いまの|さっきの)(を|は|が|も)(、)?(少し|ちょっと)?\(each)$"
    /// 「(3秒)くらい見せて」「(1秒)残して」(「(5秒)だけ残して」は、動画の長さ)
    private static let shownFor = "^(くらい|ぐらい|ほど|間)?(は)?(、)?(残し|のこし|見せ|みせ|映し|写し|止め|止ま|待っ|待ち|表示|出し|流し|あけ|空け|開け|キープ)"
    /// 「(0.5秒)でパッパッと切り替えて」
    private static let switches = "^(くらい|ぐらい|ほど)?((に|で)[^、。0-9]{0,10}(切り?替|入れ替|変わ)|で(1|一|ワン)(場面|カット|シーン))"
    private static let each = "(全部|それぞれ|だいたい|大体|なるべく|約|(1|一)枚(ずつ|につき|あたり|ごとに?)?)?"
    private static let perPart = #"^((に(1|一)(枚|場面|カット|シーン)|で(1|一)枚)|(per|each|for each|for every|every|por|cada|para cada|em cada) (photo|picture|image|slide|clip|scene|shot|foto|imagen|imagem|clipe|escena|cena|toma)\b)"#
    /// 「a (5 second) intro」(「a 5 second intro video」は、動画の長さ)
    private static let shortItem = #"^[ -]?(long )?(titles?|captions?|subtitles?|intro|outro|opening|ending|transitions?|logo|fades?( ?(in|out))?)\b(?! (video|movie|film|reel|clip|short))"#
    private static let gathered = "^(くらい|ぐらい|ほど)?((に|で)(まとめ|つな|編集|仕上|縮め|収め|切り?詰め)|の(動画|映像|ムービー|ビデオ|ショート|リール|vlog|スライドショー))"

    /// できあがりの長さに付くことば(「3分に」「30秒くらいがいい」「全体は45秒」「into 3 minutes」)
    private static let underAfter = #"^未満\s*(に|で(?!切り?替)|が(いい|良い|よい)|の(動画|映像|ムービー|ビデオ|ショート|リール|vlog|長さ|尺)|[、。,.!?\s]|$)"#
    private static let wantedAfter = #"^(くらい|ぐらい|ほど|程度|ちょうど)?(に(?!1回)|で|まで|以内|以下|未満|が(いい|良い|よい)|の(長さ|尺|ショート|リール|vlog))"#
    private static let wantedBefore = #"(全体(は|を|で|の長さは)?|合計(で)?|トータル(で)?)$|\b(to|into|in|under|within|be|last|lasts|total|en|em|para|hasta|até|dure)$"#
    /// いまの動画の長さに付くことば(「10分の動画を短く」「shorten this 10-minute video」)
    private static let footageAfter = #"^(くらい|ぐらい|ほど|程度|以上)?(も)?(ある|あった|撮った|とった)(ん)?(だ|です)?(けど|けれど|けれども|が|ので|のを|から)"#
        + #"|^(くらい|ぐらい|ほど|程度|以上)?(の|ある|もある)(長い|元の)?(動画|映像|素材|ビデオ|クリップ|ムービー|録画|データ|ファイル)?(から|が(?!いい|良い|よい|ほし|欲し)|だけど|なんだけど|なので|だから)"#
        + #"|^(くらい|ぐらい|ほど|程度|以上)?(の|ある|もある)(長い|元の)?(動画|映像|素材|ビデオ|クリップ|ムービー|録画)(を|、)?\s*(もっと|もう少し|少し|ちょっと|ぎゅっと|うまく|いい感じに)?(短|縮|まと|編集|カット|切|詰|\d|ダイジェスト|要約|半分|コンパクト|見どころ|見やす|テンポ)"#
        + #"|^(long )?(videos?|clips?|footage|recordings?|movies?|films?)\b.*\b(to|into|down|in|under|shorter)\b"#
    private static let footageBefore = #"\b(shorten|trim|condense|summari[sz]e|edit|cut|turn|convert|acorta|resume|recorta|edita|encurte|resuma|edite)\b[^.,]*$"#

    /// タイトル(始まりに出る文字)のことを頼んでいれば、その中身。字幕(subtitles・subtítulos)とは分ける
    static func titleWish(_ raw: String) -> AutoEditChat.TitleWish? {
        let text = raw.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"サブタイトル|sub-?titles?|subt[ií]tulos?"#, with: "", options: [.regularExpression, .caseInsensitive])
        if let title = titleQuote(in: text)?.title, !title.isEmpty { return .set(title) }
        // 「タイトルは消さないで」は、することが無い
        let asked = parts(text).filter { found($0, #"タイトル|題名|\btitles?\b|\bt[ií]tulos?\b"#) && refusal(in: $0) != .leave }
        guard !asked.isEmpty else { return nil }
        let removes = #"(タイトル|題名)(カード|の文字)?(を|は|も|が)?(なし|無し|いらない|要らない|不要|消|外|取|なくし|邪魔)"#
            + #"|\b(no|without|remove|delete|sin|sem|quita\w*|elimina\w*|tir[ae]\w*|remov\w*)( the| a| el| un| o| um)? t(itle|[ií]tulo)s?\b"#
        return asked.contains { refusal(in: $0) == .without || found($0, removes) } ? .remove : .unclear
    }

    /// 「」で書いた題名を除いた文
    static func withoutTitle(_ raw: String) -> String {
        var text = raw.precomposedStringWithCompatibilityMapping
        while let quote = titleQuote(in: text) { text.removeSubrange(quote.range) }
        return text
    }

    /// 題名を書いた括弧(範囲は括弧ごと): 「タイトルは「…」」「「…」というタイトル」「called “…”」
    private static func titleQuote(in text: String) -> (range: Range<String.Index>, title: String)? {
        for pattern in titlePatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let title = text[range].dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            // 「最初に「夏休み」ってテロップを出して」は、全部が題名の頼み(字幕のことではない)
            let isWhole = pattern == openingWords
            return (isWhole ? Range(match.range, in: text) ?? range : range, String(title.prefix(60)))
        }
        return nil
    }

    private static let titlePatterns: [String] = {
        let quote = #"(「[^」]*」|『[^』]*』|"[^"]*"|“[^”]*”)"#
        return [
            // タイトルの言葉のすぐ後ろ(10 文字以内)の括弧だけ
            #"(?:タイトル|題名|title|t[ií]tulo)[^「『"“]{0,10}"# + quote,
            quote + #"\s*(?:(?:って|と)(?:いう|言う|ゆう)?|の)?\s*(?:タイトル|題名)"#,
            #"\b(?:called|named|titulad[oa]|llamad[oa]|chamad[oa]|intitulad[oa])\s+"# + quote,
            openingWords,
        ]
    }()

    /// 「最初に「夏休み」って出して」「start with "Summer"」
    private static let openingWords: String = {
        let quote = #"(「[^」]*」|『[^』]*』|"[^"]*"|“[^”]*”)"#
        let place = #"(?:(?:最初|冒頭|はじめ|初め|始め|始まり|オープニング)(?:の画面|の所|のところ)?(?:に|で|は)|\b(?:start|open|begin|empieza|comienza|abre|comece|começa) (?:with|con|com)(?: the (?:words?|text)| el texto| o texto)?)\s*"#
        let shown = #"\s*(?:(?:って|と|を|の)?(?:いう|言う|ゆう)?(?:文字|テロップ|字幕|言葉|テキスト)?(?:を|って|と)?\s*(?:出|入れ|いれ|表示|書|載|のせ)(?:し|い|せ)?(?:て|たい|る)?|(?=$|[、。,.\n]))"#
        return place + quote + shown
    }()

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
        // 言葉の手がかりで読めた項目(「言い直しは切らないで」など)は変えない
        if !t.faces { flag("faces") { s.preferFaces = $0; t.faces = true } }
        if !t.speech { flag("speech") { s.preferSpeech = $0; t.speech = true } }
        if !t.cutSilence { flag("cutSilence") { s.cutNonSpeech = $0; t.cutSilence = true } }
        if !t.cutRetakes { flag("cutRetakes") { s.cutRetakes = $0; t.cutRetakes = true } }
        if !t.cutLookups { flag("cutLookups") { s.cutLookups = $0; t.cutLookups = true } }
        if !t.transitions { flag("transitions") { s.addTransitions = $0; t.transitions = true } }
        if !t.look { flag("look") { s.applyLook = $0; t.look = true } }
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
        /// どこのことか分からない頼み(「ここを切って」)。時刻で書いてもらう
        var unclear: [String] = []
        /// AI に作ってほしいと書いてあるか(「AIで作って」)
        var wantsAI = false
        /// 曲を替えるか
        var wantsSong = false
        /// タイトルの頼み
        var title: AutoEditChat.TitleWish? = nil
        /// 字幕を付けるか(true)・消すか(false)。言っていなければ nil
        var captions: Bool? = nil

        /// できあがりにかける、見た目と音(「明るくして」「曲を小さく」「縦で」)
        var touches: [AutoEditChat.Touch] = []
        /// 切る時刻(「最初の5秒を切って」)
        var cuts: [AutoEditChat.Cut] = []
        /// 切らない時刻(「最初の5秒は切らないで」)
        var keepTimes: [AutoEditChat.Cut] = []
        /// いまのままでよいこと(「字幕は消さないで」)。することは無い
        var leaves: [String] = []

        var wantsCaptions: Bool { captions == true }
        var removesCaptions: Bool { captions == false }

        /// 読めた所に、長さ・スタイル・雰囲気など、作り方を変えることが入っているか
        var changesSettings = false
        /// 読めた所に、長さのほかにも、作り方を変えることが入っているか(「テンポよく15秒で」)
        var changesMore = false

        /// AI に頼めば伝わるもの
        var unread: [String] { scenes + others }
        fileprivate var missed: Int { unread.count + unsupported.count + unclear.count }

        /// 続けて読んだ頼みの、分からなかったことも合わせる
        mutating func addMissed(_ next: Reading) {
            scenes += next.scenes
            others += next.others
            unsupported += next.unsupported
            unclear += next.unclear
        }
    }

    /// isChange: できあがったあとの直しか。inClip: クリップ 1 つの編集か(長さ・テンポ・残す所だけを変えられる)。
    /// onBoard: 作り方「スケボー」「スノボ」で作るか(技を探してつなぐことは、頼まれなくてもする)。leftBoard: その作り方を外したところか
    static func reading(_ raw: String, isChange: Bool = false, inClip: Bool = false, onBoard: Bool = false, leftBoard: Bool = false) -> Reading {
        var result = Reading()
        let all = parts(raw)
        for whole in all {
            var part = whole
            // 「AIで作って」「AIで笑っている所を多めに」
            if let range = part.range(of: aiWords, options: [.regularExpression, .caseInsensitive]) {
                result.wantsAI = true
                part = part.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespaces)
            }
            guard !part.isEmpty, !isNumbered(part), all.count == 1 || !AutoEditChat.isPraise(part) else { continue }
            let said = withoutTitle(part)
            var settings = AutoEditSettings()
            var touched = Touched()
            applyKeywords(part, to: &settings, touched: &touched)
            // 直しで、長さとして使えない秒(「5秒の無音を入れて」)を、分かったことにしない
            if isChange, touched.duration, AutoEditTalk.followUpLength(said, current: 60, footage: 600) == nil { touched.duration = false }
            // 「長いから、30秒にして」「長くて退屈だから最後の5秒を切って」: わけの所は、頼みではない
            let asked = AutoEditChat.withoutReason(part)
            if !asked.isEmpty {
                if AutoEditChat.isBareFix(asked), asked != part || all.contains(where: { AutoEditChat.withoutReason($0).isEmpty }) { continue }
                part = asked
            } else if all.count > 1, touched == Touched() {
                continue
            }
            var wish = withoutTitle(part)
            var text = wish.lowercased()
            let keepsPlace = found(text, #"残|多め|中心|\b(keep|more|mostly)\b"#)
            // 「スケボー風にしないで」「スケボーじゃなくて普通にして」: 作り方は、画面の方で外してある。
            // 旅行の動画などの「スノボの動画はなしで」は、場面のことなので、下で読む
            if !inClip, leavesBoard(part), onBoard || leftBoard || refusesBoardStyle(part) { continue }
            if isForPart(part) {
                // 「後半はテンポよく」は、場面を選び直せばできる(AI)。字幕・曲・音は、編集画面で
                // 「着地をゆっくり」は、スローのこと。作り方「スケボー」「スノボ」では、いちばんの技をスローでも見せる
                let isEditor = inClip || !isPaceOfPart(part) || found(text, slowTrick)
                if isEditor { result.unsupported.append(shortName(part)) } else { result.others.append(shortName(part)) }
                continue
            }
            if let refusal = refusal(in: part) {
                readRefusal(part, refusal, touched, isChange: isChange, inClip: inClip, onBoard: onBoard, into: &result)
                continue
            }
            if let time = AutoEditChat.keepTime(in: wish) {
                result.keepTimes.append(time)
                continue
            }
            if inClip, needsEditor(part, wish, touched) {
                result.unsupported.append(shortName(part))
                continue
            }
            let missed = result.missed
            defer {
                if result.missed == missed {
                    if changesSettings(wish, touched) { result.changesSettings = true }
                    if changesMore(wish, touched) { result.changesMore = true }
                }
            }
            if let title = titleWish(part) { result.title = title }
            // 「TikTok用に縦で30秒」: 画面の形を先に読んで、残りを読む
            if !inClip, AutoEditChat.touch(in: wish) == nil, let shape = AutoEditChat.shape(in: wish) {
                if !result.touches.contains(shape.touch) { result.touches.append(shape.touch) }
                wish = shape.rest
                text = wish.lowercased()
                if wish.isEmpty || AutoEditChat.saysNothing(wish) { continue }
            }
            if let touch = AutoEditChat.touch(in: wish) {
                if !result.touches.contains(touch) { result.touches.append(touch) }
            } else if let cut = AutoEditChat.cut(in: wish) {
                result.cuts.append(cut)
            } else if AutoEditChat.isSongChange(wish) {
                result.wantsSong = true
            } else if found(text, somewhere) {
                result.unclear.append(shortName(part))
            } else if namesMoment(text) {
                // 「0:45に咳が入ってる」は、切る時刻を書いてもらう。「0:45にテロップを出して」は、編集画面でする
                if found(text, notHere) || found(text, captionWords) || found(text, #"文字|テキスト|音を|画像|写真|」"#) {
                    result.unsupported.append(shortName(part))
                } else {
                    result.unclear.append(shortName(part))
                }
            } else if !keepsPlace, found(text, shakyPlaces), !found(text, "(明る|暗)く") {
                // 最初に作るときは、いつも避けて選んでいる
                if isChange { result.scenes.append(sceneName(wish) ?? shortName(part)) }
            } else if !keepsPlace, found(text, dullPlaces) {
                continue
            } else if !inClip, (onBoard && isBoardWork(wish)) || onlyAsksBoard(wish) {
                // 「スラッシャーマガジンでよく見るようなエフェクトをかけたい」も、作り方の仕事。「スケボー風に」は、画面の方で選んである
                continue
            } else if found(text, notHere) || found(text, pointer) || (!touched.title && found(text, #"」(と|を|って)?(入れ|いれ|書|出し|表示)"#)) {
                result.unsupported.append(shortName(part))
            } else if let wants = captionWish(text) {
                result.captions = wants
            } else if touched.cutSilence || touched.cutRetakes || touched.cutLookups || subject(in: wish) != nil {
                continue
            } else if let scene = sceneName(wish) {
                result.scenes.append(scene)
            } else if !touched.changesMethod, let scene = cutTarget(wish) {
                result.scenes.append(scene)
            } else if touched.music || touched.beats || musicMood(wish) != nil {
                continue
            } else if found(text, songRequest) {
                // 選べない曲(「クリスマスっぽい曲に」)。曲を選ぶのは AI ではない
                result.unsupported.append(shortName(part))
            } else if touched != Touched() || found(text, knownPlaces) || isGeneric(wish) || isDescription(wish) || isTopic(wish)
                        || AutoEditTalk.Purpose.inferred(from: wish) != nil
                        || AutoEditTalk.followUpLength(said, current: 60, footage: 600) != nil {
                continue
            } else {
                result.others.append(shortName(part))
            }
        }
        return result
    }

    /// 「パート2」「第3回」「2日目」「summer 2026」: 何本目か・いつのものかを言っているだけの所
    static func isNumbered(_ part: String) -> Bool {
        found(AutoEditChat.plain(part), #"^(パート|その|第|part|parte|vol\.?|volume|episode|ep\.?|epis[oó]dio|day|d[ií]a|chapter|cap[ií]tulo|#)\s*([0-9]{1,3}|[一二三四五六七八九十]{1,3})(回|話|弾|章|日目|編|部)?$"#
            + #"|^[0-9]{1,3}(日目|回目|本目|話目)$|^(?!(make|add|show|use|only|just|from|in|remove|cut|keep|with|no|not|put|call|name|titled?|t[ií]tulo|pon|usa|use|quita|solo|só) )([a-zà-ÿ']+ ){1,2}(19|20)[0-9]{2}$"#)
    }

    /// 「〜しないで」を読む。言葉だけを拾って、反対のことをしない
    private static func readRefusal(_ part: String, _ refusal: Refusal, _ touched: Touched, isChange: Bool, inClip: Bool, onBoard: Bool,
                                    into result: inout Reading) {
        let wish = withoutTitle(part)
        let text = wish.lowercased()
        let changesCuts = touched.cutSilence || touched.cutRetakes || touched.cutLookups
        switch refusal {
        case .without:
            if let cut = AutoEditChat.cut(in: wish) {
                if inClip { result.unsupported.append(shortName(part)) } else { result.cuts.append(cut) }
            } else if titleWish(part) != nil {
                if !inClip { result.title = .remove }
            } else if found(text, captionWords) {
                if !inClip { result.captions = false }
            } else if touched != Touched() {
                if !inClip || touched.faces {
                    result.changesSettings = true
                    result.changesMore = true
                }
            } else if found(text, #"全部|すべて|\b(everything|all of it|todo|tudo)\b"#) || found(text, dullPlaces) {
                break
            } else if found(text, shakyPlaces) {
                if isChange { result.scenes.append(sceneName(wish) ?? shortName(part)) }
            } else if found(text, notHere) || found(text, #"文字|テキスト|音|\b(text|sound|effects?)\b"#) {
                // 自分からは付けないもの。できあがりに付いているなら、編集画面で外してもらう。
                // 作り方「スケボー」では、はじめから効果を付けるので、「エフェクトは付けないで」を黙って落とさない
                let isEffect = found(text, #"エフェクト|(?<![a-z])(effects?|efectos?|efeitos?)(?![a-z])"#)
                if isChange || (onBoard && isEffect) { result.unsupported.append(shortName(part)) }
            } else if let scene = sceneName(wish) {
                result.scenes.append(scene)
            } else {
                result.others.append(shortName(part))
            }
        case .leave:
            if let time = AutoEditChat.keepTime(in: wish) {
                result.keepTimes.append(time)
            } else if found(text, somewhere) || found(text, pointer) {
                result.unclear.append(shortName(part))
            } else if changesCuts, !isChange || !keepsEverything(part) {
                if !inClip {
                    result.changesSettings = true
                    result.changesMore = true
                }
            } else if isChange, found(text, mannerWords) {
                result.others.append(shortName(part))
            } else if let scene = keptScene(wish) {
                result.scenes.append(scene)
            } else if isLatin(wish) || found(text, leaveThings) {
                result.leaves.append(shortName(part))
            } else {
                // 「寂しくならないように」
                result.others.append(shortName(part))
            }
        }
    }

    /// 「くしゃみは切らないで」の、残してほしい場面。作り方のこと(字幕・色・順番など)や、切り方のことなら nil
    private static func keptScene(_ wish: String) -> String? {
        if isLatin(wish) {
            let text = plainApostrophes(wish)
            return found(text, latinMethodWords) || found(text, knownPlaces) || found(text, #"\b(shorter|longer|faster|slower)\b"#) || keepsEverything(wish)
                || isGeneric(wish) ? nil : shortName(wish)
        }
        guard let object = keptObject(wish), !found(object, methodWords + "|^声$|^話$|言葉|セリフ|会話$|^(動画|映像|全体|全部|何|なに|どこ|一つ|勝手)"),
              !found(object, mannerWords), !found(object, knownPlaces), !isGeneric(object) else { return nil }
        return sceneName(object) ?? shortName(object)
    }

    /// クリップ 1 つの編集ではできない頼みか(字幕・曲・題名・色・切る時刻・話の整理など。編集画面でする)
    private static func needsEditor(_ part: String, _ wish: String, _ touched: Touched) -> Bool {
        let text = wish.lowercased()
        return titleWish(part) != nil || AutoEditChat.touch(in: wish) != nil || AutoEditChat.cut(in: wish) != nil
            || AutoEditChat.isSongChange(wish) || captionWish(text) != nil
            || found(text, somewhere) || found(text, notHere) || found(text, songRequest)
            || touched.changesMethod || touched.cutSilence || touched.cutRetakes || touched.cutLookups
    }

    private static func changesSettings(_ wish: String, _ touched: Touched) -> Bool {
        touched.duration || changesMore(wish, touched) || AutoEditTalk.followUpLength(wish, current: 60, footage: 600) != nil
    }

    private static func changesMore(_ wish: String, _ touched: Touched) -> Bool {
        var rest = touched
        rest.duration = false
        return rest != Touched() || subject(in: wish) != nil || musicMood(wish) != nil || AutoEditTalk.Purpose.inferred(from: wish) != nil
    }

    /// 長さだけの頼みか(「15秒にして」)
    static func onlyLength(_ part: String) -> Bool {
        let wish = withoutTitle(part)
        var settings = AutoEditSettings()
        var touched = Touched()
        applyKeywords(wish, to: &settings, touched: &touched)
        return AutoEditTalk.followUpLength(wish, current: 60, footage: 600) != nil && !changesMore(wish, touched)
    }

    /// 曲・字幕・タイトルのほかに、作り直しが要ること(長さ・スタイル・テンポなど)も入っているか
    static func wantsRebuild(_ part: String) -> Bool {
        let wish = withoutTitle(part)
        var settings = AutoEditSettings()
        var touched = Touched()
        applyKeywords(wish, to: &settings, touched: &touched)
        touched.music = false
        touched.title = false
        touched.duration = false
        // 「エモい曲に」は、色のことではない
        if found(wish.lowercased(), songWords) { touched.look = false }
        return touched != Touched() || AutoEditTalk.followUpLength(wish, current: 60, footage: 600) != nil
    }

    /// 話の整理(無言・言いよどみ・言い直し・調べ物)の頼みか
    static func cutsTalk(_ part: String) -> Bool {
        var settings = AutoEditSettings()
        var touched = Touched()
        applyKeywords(part, to: &settings, touched: &touched)
        return touched.cutSilence || touched.cutRetakes || touched.cutLookups
    }

    /// 設定を変えるだけの頼みか(もうその設定なら、作り直しても同じ動画になる)。映っているものや曲の雰囲気は、設定に入らない
    static func onlySettings(_ part: String) -> Bool {
        let wish = withoutTitle(part)
        return wantsRebuild(part) && subject(in: wish) == nil && musicMood(wish) == nil && AutoEditTalk.Purpose.inferred(from: wish) == nil
    }

    /// 「、」「。」や改行、「〜して」の切れ目で分けた頼み(「」や()の中では分けない)。「お願いします」「あと」だけの所は除く
    static func parts(_ raw: String) -> [String] { pieces(raw).parts }

    /// isWhole: わけだけの所を除いたり、つないだりしていないか
    static func pieces(_ raw: String) -> (parts: [String], isWhole: Bool) {
        // 「退屈じゃない?」は、退屈だということ(「?」は、分けたあとに残らない)
        let characters = Array(raw.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"(退屈|単調|冗長|微妙|だめ|ダメ)じゃない(です)?(か)?(な|ね)?\s*\?"#, with: "$1。", options: .regularExpression))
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
        parts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap(splitAfterVerbs).map {
            // 「でも、やっぱり弟は残して」のように、2 つ続くこともある
            (0..<2).reduce($0) { text, _ in
                text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: opening, with: "", options: [.regularExpression, .caseInsensitive])
            }
        }
        parts = parts.filter { !$0.isEmpty && !AutoEditChat.saysNothing($0) }
        let joined = withReasons(parts)
        return (joined, joined.count == parts.count)
    }

    /// 「でも弟は残して」「あと弟は残して」の「でも」「あと」(「あと10秒長くして」「あとは残して」は、そのまま)
    private static let opening: String = "^(?:(?:でも|ただし|だけど|けれど|けど|それと|それから|そして|さらに|ついでに|やっぱり|やっぱ|やはり|じゃあ|できれば|できたら)(?=[^\\s]{2})"
        + "|あと(?=[^\\s]{3})(?!は|で|に|を|が|の|から|[0-9]|[一二三四五六七八九十数半何]|少し|すこし|もう|ちょ|ほんの|味|片|ろ)"
        + "|あとは(?=[^、。]{1,10}(?:を|は|が|も|だけ))(?!全部|ぜんぶ|すべて|残り|そのまま)"
        + "|(?:but|pero|although|also|and|then) (?=\\S+ \\S)|mas (?=\\S+ \\S)(?!cort|larg|long|clar|oscur|escur|r[aá]pid|lent|alt|baj|baix))"

    /// 「曲がうるさいから、小さくして」は、1 つの頼みにする。「字幕があるから、曲は小さくして」の「字幕があるから」と、
    /// 「短くしたけど、まだ長い」の「短くしたけど」は、頼みではないので除く
    private static func withReasons(_ parts: [String]) -> [String] {
        var result: [String] = []
        for part in parts {
            if let last = result.last, matches(last, aboutThings) {
                result[result.count - 1] = found(last, "(から|ので|んで)$") && isBare(part, after: last) ? last + part : part
            } else if let last = result.last, matches(last, badThings), isBare(part, after: last) {
                // 「曲が合わない。変えて」「字幕が邪魔。消して」
                result[result.count - 1] = last + (found(last, "[いるたうくす]$") ? "から" : "だから") + part
            } else {
                result.append(part)
            }
        }
        return result
    }

    /// 「(曲がうるさいから、)小さくして」の「小さくして」: 何を、と言わずに、そのわけの直し方だけを言っているか。
    /// 「(曲がうるさいから、)もっと明るくして」の「明るく」は、わけとつながらないので、画面のこと
    private static func isBare(_ wish: String, after state: String) -> Bool {
        guard matches(wish, bareWish), !found(wish, "[をはが]|" + things), refusal(in: wish) == nil else { return false }
        // どんな様子か分からないわけ(「写真がぶれてるから長くして」)は、そのもののこととして、まとめて読む
        guard found(state, knownTroubles) else { return true }
        return cures.allSatisfy { !found(wish, $0.wish) || found(state, $0.trouble) }
    }
    private static let cures: [(wish: String, trouble: String)] = [
        ("短[くめ]", "長|だらだら|間延び|くど|しつこ"), ("長[くめ]", "短|早|速|読め|読み|見え|消え|足りな|終わ|切れ|途切|止ま|変わ|すぐ|一瞬"),
        ("明る[くめ]", "暗|見え|見づら|見にく|寂し|さみし|悲し|重|地味|静か|怖|黒"), ("暗[くめ]", "明る|まぶし|眩し|白|派手"),
        ("ゆっくり", "早|速|急|読め|見え|せわし|追え|変わ|すぐ|一瞬"), ("小さく", "大き|うるさ|邪魔|じゃま|目立|聞こえ|聞き|強|でか|かぶ|被|隠"),
        ("大きく", "小さ|聞こえ|聞き|読め|読み|見え|見づら|見にく|弱|細か"),
    ]
    private static let knownTroubles: String = "暗|明る|まぶし|眩し|うるさ|聞こえ|聞き|静か|小さ|大き|読め|読み|見え|見づら|見にく|長|短|すぐ|一瞬|終わ|切れ|消え|変わ|早|速|遅|合わな|合って|邪魔|じゃま"
        + "|いまいち|イマイチ|微妙|嫌|いや|好きじゃ|寂し|さみし|悲し|地味|派手|怖|重|多|少な"

    /// 曲・字幕・画面などの、いまの様子を言っているだけの文
    private static let things: String = "字幕|テロップ|キャプション|タイトル|題名|文字|テキスト|曲|bgm|音楽|歌|効果音|音声|音量|音|声|色味|色|画面|画質|明るさ|写真|画像|トランジション|切り?替え|エフェクト|スロー|リプレイ"
        + "|(?<![時人期瞬])間|無言|無音|沈黙|フォント|スタンプ|ロゴ"
    private static let aboutThings: NSRegularExpression? = {
        let done: String = "短く|長く|明るく|暗く|大きく|小さく|テンポ|カット"
        let reason: String = "^(?:この|その|今の|いまの|後ろの|うしろの|最後の|最初の)?(?:\(things))(?:の[^、。がはもを]{1,6})?(?:が|は|も)[^、。を]{1,16}(?<!たい|ほしい|欲しい)(?:(?<=[いただるんうくす])から|ので|(?<=[いなるた])んで)$"
        let past: String = "^[^、。]{0,6}(?:\(things)|\(done))[^、。]{0,10}(?<!かっ)た(?:んだ|んです|の)?(?:けど|けれども?|のに)$"
        return pattern(reason + "|" + past + "|^(?:\(bareTrouble))(?:なの?|んだ|です)?(?:から|ので|んで)$")
    }()
    /// 「暗い」「うるさい」: 何が、と言わずに、困っていること(長さとテンポは、AutoEditChat で読む)
    private static let bareTrouble: String = "暗い|暗すぎる|明るすぎる|うるさい|うるさすぎる|まぶしい|眩しい|見づらい|見にくい|聞こえない|聞こえにくい|聞こえづらい|聞き取れない|聞きづらい|聞きにくい|寂しい|物足りない|小さい|大きい|合わない"
    /// 「曲が合わない」「字幕が邪魔」: ものの、困っている様子だけの文
    private static let badThings: NSRegularExpression? = pattern("^(?:この|今の|いまの)?(?:\(things))(?:が|は|も)[^、。を]{0,6}(?:邪魔|じゃま|うるさ|合わな|合って(?:い)?な|暗|明る|まぶし|眩し|小さ|大き|長|短|早|速|遅|多|少な|見づら|見にく|読め|読みづら|読みにく|見え|聞こえ|聞き取|聞きづら|聞きにく"
        + "|いまいち|イマイチ|微妙|いや|嫌|好きじゃ|ずれ|ズレ|おかし|変(?![えわ更])|間違|悪|ひど|気にな)[^、。をがはも]{0,6}(?<!けど|から|ので|んで|し|たい|ほしい|欲しい)$")
    /// 「(曲がうるさいから、)小さくして」: 何を、と言っていない頼み
    private static let bareWish: NSRegularExpression? = pattern("^(?:もっと|もう少し|もうちょっと|ちょっと|少し|全部|全体的に|早く)*(?:変え|替え|かえ|換え|変更|小さ|大き|下げ|さげ|上げ|あげ|消し|けし|外し|なくし|無くし|直し|なおし|何とか|なんとか|どうにか|調整|短[くめ]|長[くめ]|いらな|要らな|やめ|控えめ|ひかえめ|抑え|おさえ|弱[くめ]|選び直|選びなお"
        + "|明る[くめ]|暗[くめ]|静かに|ゆっくり|合うの|違うの|ちがうの|別の|べつの|他の|ほかの|詰め|つめ|切って|カットして|減らし|へらし|増やし|ふやし|きれいに|綺麗に|見やすく|読みやすく|聞きやすく|聞こえるように|見えるように"
        + "|入れ|いれ|付け|つけ|足し|たし|載せ|のせ|出し|だし|なし|無し|不要|オフ|ミュート).{0,10}$")

    /// 「字幕をつけて笑っている所を多めに」を、「字幕をつけて」と「笑っている所を多めに」に分ける。
    /// 「タイトルを「夏」にして曲を変えて」の「夏」のような、「」や()の中は、1 文字に置きかえておいて、中では分けない
    private static func splitAfterVerbs(_ raw: String) -> [String] {
        var part = raw
        var quotes: [(mark: String, text: String)] = []
        while quotes.count < 30, let range = part.range(of: quoted, options: .regularExpression), let scalar = UnicodeScalar(UInt32(0xE000 + quotes.count)) {
            let mark = String(Character(scalar))
            quotes.append((mark, String(part[range])))
            part.replaceSubrange(range, with: mark)
        }
        guard !part.contains(where: { "「『“\"([".contains($0) }) else { return [raw] }
        let pieces = isLatin(part) ? latinPieces(part) : japanesePieces(part)
        return pieces.map { piece in quotes.reversed().reduce(piece) { $0.replacingOccurrences(of: $1.mark, with: $1.text) } }
    }
    private static let quoted = #"「[^「」]*」|『[^『』]*』|“[^“”]*”|"[^"]*"|\([^()]*\)|\[[^\[\]]*\]"#

    private static func japanesePieces(_ part: String) -> [String] {
        // 「画面が暗いからもっと短くして」
        if let at = afterReason(part) { return [String(part[..<at])] + japanesePieces(String(part[at...])) }
        // 「このまま曲だけ変えて」「長いけど全部見せて」「曲はいいけどテンポが悪い」
        if let match = joints?.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)), let range = Range(match.range, in: part), range.upperBound < part.endIndex {
            return [String(part[..<range.upperBound])] + japanesePieces(String(part[range.upperBound...]))
        }
        guard let regex = verbEnds else { return [part] }
        var result: [String] = []
        var from = part.startIndex
        for match in regex.matches(in: part, range: NSRange(part.startIndex..., in: part)) {
            guard let range = Range(match.range, in: part) else { continue }
            result.append(String(part[from..<range.upperBound]))
            from = range.upperBound
        }
        return result + [String(part[from...])]
    }

    /// 「画面が暗いから(もっと短くして)」「うるさいので(縦にして)」: わけと、そのあとの頼みの切れ目。
    /// 「曲がうるさいから小さくして」「字幕が小さいから読めない」は、1 つの文のまま
    private static func afterReason(_ part: String) -> String.Index? {
        guard let match = reasonJoint?.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)), let range = Range(match.range, in: part) else { return nil }
        let next = String(part[range.upperBound...])
        guard next.count > 1, !isBare(next, after: String(part[..<range.upperBound])) else { return nil }
        let isState = found(next, "(?:い|だ|です|疲れる|飽きる|困る|くなる|になる|見える|聞こえる)(?:よ|ね|な|なあ)*$") && !found(next, "(?:たい|ほしい|欲しい|いい|良い|よい|お願い|いらない|要らない)(?:です|んだ)?(?:よ|ね|な|なあ)*$")
        return isState ? nil : range.upperBound
    }
    private static let reasonJoint: NSRegularExpression? = pattern("^(?:\(bareTrouble))(?:なの?|んだ|です)?(?:から|ので|んで)"
        + "|^(?:この|今の|いまの)?(?:\(things))(?:が|は|も)[^、。を]{1,10}?(?:(?<=[いただるんうくす])から|ので|(?<=[いなるた])んで)")

    /// 「add captions and make it shorter」「ponle subtítulos y hazlo más corto」: 続けて書いた頼みを分ける(うしろが、直し方の言葉で始まるときだけ)
    private static func latinPieces(_ part: String) -> [String] {
        if let found = AutoEditChat.groups(latinTwoThings, in: part.lowercased()), let verb = found[1], let first = found[2], let second = found[3] {
            return [verb + " " + first, verb + " " + second]
        }
        // 「don't remove the captions but make it shorter」
        if refusal(in: part) != nil || found(part, #"\b(too|muy|demasiado|muito) [a-zà-ÿ]+ (and|y|e) "#) || found(part, latinPraise) {
            return part.replacingOccurrences(of: latinJoint, with: "\n", options: [.regularExpression, .caseInsensitive]).components(separatedBy: "\n")
        }
        guard let regex = latinThen else { return [part] }
        var pieces: [String] = []
        var from = part.startIndex
        for match in regex.matches(in: part, range: NSRange(part.startIndex..., in: part)) {
            guard let range = Range(match.range, in: part), let joint = Range(match.range(at: 1), in: part), range.lowerBound > from else { continue }
            let (before, after) = (String(part[from..<range.lowerBound]), String(part[range.upperBound...]))
            // 「the part where we sing and cut the cake」は、場面のこと
            if found(before, latinPlace), !found(after, "^" + latinPolite + latinMethod) { continue }
            if found(String(part[joint]), "^(so|así que|por eso|então|por isso)$") {
                // 「it's too long so change the music」は、AutoEditChat で分ける。「the music is too loud so turn it down」は、1 つの頼み
                if AutoEditChat.withoutReason(before).isEmpty || found(after, latinFix) { continue }
                // 「it's too dark so make it vertical」の「it's too dark」は、わけ
                if !found(before, latinTrouble) { pieces.append(before) }
            } else {
                pieces.append(before)
            }
            from = range.upperBound
        }
        return pieces + [String(part[from...])]
    }

    private static let latinTwoThings: String = {
        let thing: String = "(?:(?:the|my|all the|any|la|el|los|las|a|o|as|os) )?(?:music|song|captions|subtitles|title|sound|audio|m[úu]sica|subt[íi]tulos|t[íi]tulo|sonido|legendas|som)"
        return "^(remove|delete|drop|no|without|quita|elimina|sin|tir[ae]|remov[ae]|sem) (\(thing)) (?:and|or|y|e|ni|nem) (?:no |sin |sem )?(\(thing))$"
    }()
    private static let latinPolite: String = "(?:(?:please|also|just|then|can you|could you|también|además|também|por favor) )*"
    private static let latinPlace: String = #"\b(where|when|while|who|whose|donde|cuando|mientras|quien|onde|quando|enquanto|(partes?|escenas?|cenas?|momentos?) (en |em )?que)\b"#
    private static let latinTrouble: String = #"\b(too|very|really|so|a bit|a little|kind of|muy|demasiado|muito|un poco|um pouco) [a-zà-ÿ]+$|\b(dark|loud|quiet|bright|low|noisy|bad|oscur[oa]|escur[oa]|alt[oa]|baj[oa]|baix[oa])$|\b(doesn't|don't|does not|do not|no|não) (fit|match|work|like|pega|combina|queda)\b"#
    /// 「turn it down」「fix it」: 何を、と言っていない頼み
    private static let latinFix: String = "^" + latinPolite + "(turn|lower|raise|change|fix|remove|reduce|increase|make|cut|trim|shorten) (it|them|that)( (up|down|off|out))?( please)?$"
    /// 直し方だとはっきり分かる言い方
    private static let latinMethod: String = {
        let thing: String = #"(?:music|songs?|captions?|subtitles?|titles?|text|sound|audio|volume|silences?|pauses?|videos?|movie|colou?rs?|voices?|transitions?|filters?|first|last|beginning|end|ending|intro|outro|m[úu]sica|canci[óo]n|sonido|subt[íi]tulos?|legendas?|t[íi]tulo|silencios|silêncios|pausas|som|[áa]udio|voz|v[íi]deo|[úu]ltim[oa]s?|primer[oa]s?|primeir[oa]s?)\b"#
        let any: String = #"(?:(?:the|some|a|an|all|any|my|another|different|new|no|out|off|up|down|la|el|los|las|o|os|as|una?|uma?|otra|outra|más|mais|de) )*"#
        let verb: String = "(?:add|use|put|insert|include|remove|delete|cut|trim|mute|lower|raise|increase|decrease|reduce|change|switch|replace|turn|añade|agrega|pon|ponle|quita|elimina|corta|recorta|cambia|sube|baja|adicion[ae]|coloqu?[ae]|põe|ponha|tir[ae]|remov[ae]|cort[ae]|mud[ae]|troqu?[ae]|troca|coloca|aument[ae]|abaix[ae]|diminu[aí])"
        let whole: String = #"(?:make|keep|turn|leave) (?:it|this|the video|everything)\b|speed (?:it |this )?up\b|slow (?:it |this )?down\b|hazlo\b|haz que\b|ponlo\b|que (?:dure|sea)\b|(?:faça|faz|deix[ae]) (?:o v[íi]deo |com |ele )?(?:mais|ter|durar|em|na|no)\b"#
        return "(?:\(verb) \(any)\(thing)|\(whole)|\(latinSize))"
    }()
    /// 「(make it faster and) brighter」「(hazlo más corto y) más claro」
    private static let latinSize: String = #"(?:(?:a bit |a little |much )?(?:shorter|longer|faster|slower|brighter|darker|louder|quieter)\b|(?:vertical|horizontal)\b(?! (?:video|format))|with(?:out)? (?:captions?|subtitles?|music|sound|a title)\b|no (?:captions?|subtitles?|music|sound)\b"#
        + #"|(?:un poco |um pouco )?(?:m[áa]s|mais) (?:cort|curt|larg|long|r[áa]pid|lent|clar|oscur|escur)[oa]\b|(?:con|sin|com|sem) (?:subt[íi]tulos|legendas|m[úu]sica|sonido|som)\b|(?:en|na) vertical\b"#
        + #"|(?:con|com) \d+ ?(?:seg|segundos?|min|minutos?)\b|(?:menos de|m[áa]ximo|no m[áa]ximo|como m[áa]ximo|hasta|at[ée]) \d)"#
    private static let latinThen: NSRegularExpression? = {
        let joint: String = "(and then|and|then|but|so|y luego|y|e depois|e|luego|depois|pero|mas|así que|por eso|então|por isso)"
        let english: String = #"(?:make|keep|turn|leave|add|use|put|insert|include|remove|delete|cut(?! to\b)|trim|drop|mute|lower|raise|increase|decrease|reduce|change|switch|replace|brighten|darken|shorten|lengthen|export|save|undo|fix|crop|speed|slow|show (?:more|less|only)|focus on)\b|(?:more|less|fewer) (?:of )?(?:the|my|our|his|her|their)\b|only (?:the|my|our)\b"#
            + #"|(?:under|within|at most|up to|less than|no more than|no longer than) (?:\d|a |an |one |two |half )"#
        let spanish: String = #"(?:haz(?:lo|la)?|pon(?:lo|la|le|me)?|añad[ea](?:le)?|agrega(?:le)?|agréga(?:le)|quita(?:le)?|quíta(?:le)|elimina|corta|córta(?:lo|le)|acorta|acórta(?:lo)|recorta|cambia(?:le)?|cámbia(?:le)|sube(?:le)?|súbe(?:le)|baja(?:le)?|bája(?:le)|usa|deja|guarda|exporta|aclara|oscurece|acelera|ralentiza|que (?:dure|sea))\b"#
        let portuguese: String = #"(?:faça|faz|deix[ae]|coloqu?e|coloca|põe|ponha|bota|adicion[ae]|tir[ae]|remov[ae]|cort[ae]|encurt[ae]|mud[ae]|troque|troca|aument[ae]|abaix[ae]|diminu[aí]|use|salv[ae]|export[ae]|clarei[ae]|escureç[ae]|escurece|aceler[ae])\b"#
        let commands: String = [english, spanish, portuguese, latinSize].joined(separator: "|")
        return pattern("\\s+\(joint)\\s+(?=\(latinPolite)(?:\(commands)))")
    }()

    private static let joints: NSRegularExpression? = pattern(asItIs + "|" + butJoint)
    private static let verbEnds: NSRegularExpression? = try? NSRegularExpression(pattern: verbEnd + "|" + haveOrNot + "|" + refusalEnd)

    private static func pattern(_ text: String) -> NSRegularExpression? { WordRule.made(text, ignoresCase: true) }
    private static func matches(_ text: String, _ regex: NSRegularExpression?) -> Bool {
        regex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 「i like it but it's too long」「me gusta pero es muy largo」
    private static let latinPraise = #"^((i|we) (really )?(like|love) (it|this)|(it|this|that)( i|.?)s (really |pretty |very |so )?(good|nice|great|ok|okay|fine|cool|perfect)|(it |this )?looks (good|great|nice)|good|nice|great|perfect"#
        + #"|me (gusta|encanta)( mucho)?|est[áa] (muy |muito )?(bien|bom|genial)|es genial|gostei( muito)?|adorei|ficou (muito )?(bom|legal))[^,.]{0,12}? (but|pero|mas) "#

    /// 「このまま(曲だけ変えて)」「今のままでいいから(字幕だけ足して)」
    private static let asItIs: String = "^(?:この|その|今の|いまの|元の)まま(?:の(?:長さ|尺|感じ|テンポ|雰囲気))?(?:で)?(?:いい|良い|よい|ok|大丈夫)?(?:なの?|です|だ)?(?:から|ので|けど)?"
        + "(?=(?:bgm|曲|音楽|字幕|テロップ|タイトル|題名|文字|色|画面|テンポ)(?:だけ|を|は|も|に|の)|[0-9]+(?:秒|分)|もっと|もう少し|もうちょっと|(?:明るく|暗く|短く|長く|縦に|横に)(?:し|な)"
        + "|(?:音|声)(?:だけ)?(?:を|は|も)?(?:もっと|もう少し|少し)?(?:大きく|小さく|下げ|上げ|消し|きれいに|綺麗に))"
        // 「これでいいから(書き出して)」
        + "|^これで(?:いい|良い|よい|ok|大丈夫|十分|完璧|問題ない)(?:です)?(?:から|ので)(?=[^\\s、。]{2})"
        // 「字幕を入れてから(明るくして)」
        + "|^(?:[^、。]{1,10}(?:を|も|は|だけ)(?:入れ|いれ|付け|つけ|消し|変え|かえ|替え|切っ|外し|詰め|下げ|上げ|大きくし|小さくし)|[^、。]{0,10}(?:短|長|明る|暗|大き|小さ)くし)てから(?=[^\\s、。]{2})"

    /// 「長いけど(全部見せて)」「曲はいいけど(テンポが悪い)」「短くしたいけど(弟は残して)」。「転んだけど笑ってる所」のような、場面のことは分けない
    private static let butJoint: String = {
        let state: String = "たい|ほしい|欲しい|いい|良い|よい|好き|最高|完璧|感じ|大丈夫|気に入った|気に入って(?:い)?る|悪くない|長い|短い|遅い|速い|早い|悪い|退屈|つまらない|暗い|明るい|うるさい|合わない|(?:長|短|遅|速|早)すぎる|(?:だらだら|ダラダラ|もたもた|モタモタ|間延び)(?:する|し(?:て(?:い)?る|すぎ))"
        let done: String = "短く|長く|明るく|暗く|大きく|小さく|テンポ|カット|\(things)"
        return "^(?:[^、。0-9]{0,12}(?:\(state))|(?:この|今の|いまの)?(?:\(things))(?:が|は|も)[^、。0-9]{1,10}|[^、。]{0,6}(?:\(done))[^、。]{0,8}た)"
            + "(?:なん|ん)?(?:だ|です)?(?:けど|けれども?)(?=[^\\s、。]{2})"
    }()

    private static let verbEnd = #"((?<=[間言音黙][をはも])(詰め|つめ)(?!て(もっと|もう少し|ちょっと|少し|全体(を|的に)?)?短)|付け|つけ|入れ|いれ|切っ|消し|けし|削っ|外し|残し|変え|かえ|替え|減らし|増やし|まとめ|カットし|載せ|のせ|なくし|上げ|下げ|(?<=(テンポ|スピード|ペース|音量|ボリューム|音|声|曲|bgm|BGM|明るさ|彩度)[をはも])落とし|(?<!どう)[にくを]し"#
        // 「転んだ所は使って字幕をつけて」(「写真を使って作って」は、分けない)
        + #"|使っ(?=て(?:(?:字幕|テロップ|タイトル|曲|bgm|BGM|音楽|音|声|画面|色)(?:を|は|も|だけ|なし|あり|に|の)|(?:もっと|もう少し)?(?:明る|暗|短|長|大き|小さ)く|縦に|横に|[0-9]|テンポ|最後の|最初の|冒頭|無言|スケボ|スノボ|ゆっくり|ゆったり)))て"#
        // 「〜してください」「〜していた」「〜してみて」などは、続きの言葉
        + #"(?=[^\s!?]{2})(?!くださ|下さ|ほし|欲し|もら|くれ|いただ|頂|み[てたよる]|見て|見せ|みせ|おい|おく|おき|い[るたまなくきっ]|ある|あげ|や[っる]|き[たてま]|く[るだ]|から|しま|しょ"#
        + #"|お願|おね|けど|は(?!じめ)|も(?!う|っと)|の(?!んび)|た(?!くさん)|ね(?!こ)|よ(?!く)|る)"#
        // 「間を残しつつ1分に」
        + #"|((?<=[しきちみりえけげせてねべめれ])つつも?(?!じ|ま|み|む|く|き|が)|(?<=残し|のこし)ながら)(?=[^\s!?]{2})"#

    /// 「BGMなしで字幕あり」の切れ目(「BGMなしで作って」「BGMなしでお願い」は分けない)
    private static let haveOrNot = #"(なし|無し|あり|有り)で(?=[^\s!?]{2})(?!お願|おね|いい|良い|よい|よろ|作|つく|編集|まとめ|大丈夫|す|き|け|も|は|の)"#

    // MARK: 板に乗って滑る動画

    private static let skateNames: String = "スケボー?|スケートボード|ストリートスケート|スケートパーク|(?<!ホラー|ホラーの)スラッシャー(マガジン)?(?!映画|ムービー|ホラー"
        + "|系|マガ)|skate ?board(ing|ers?|s)?|thrasher( mag(azine)?)?|monopat[ií]n(es)?|patineta"
    private static let snowNames: String = "スノボー?|スノーボード|グラトリ|snow ?board(ing|ers?|s)?"
    /// 「スケート」だけの言い方。氷の上のスケートのこともあるので、続く言葉も見る
    private static let plainSkate: String = "(スケート|(?<![a-z])skate)(?=の?(動画|ビデオ|映像|編集|クリップ)|風|っぽ|みたい)|(?<![a-z])skate(?=[ -](video|edit|clip"
        + "|part|park|style|movie|look|vibe))|(?<=(v[ií]deo|clip|estilo|edici[oó]n|edi[cç][aã]o) (de |do )?)skate(?![a-z])|(?<=(?<![a-z])(de"
        + "|en|em) )skate(?![a-z])"
    private static let anySkate: String = #"(\#(skateNames)|\#(plainSkate)|スケート)"#
    private static let boardNames: String = #"(\#(skateNames)|\#(plainSkate)|スケート|\#(snowNames))"#
    /// 氷やローラーの上のスケート
    private static let iceWords: String = "フィギュア|アイス|リンク|スピードスケート|ローラー|氷|家族|子ども|子供|こども|娘|息子|孫|デート|(?<![a-z])(ice|figure|roller"
        + "|rink)(?![a-z])"
    /// 話や旅行が中心の動画・ほかのことも入る 1 日の動画は、技を並べる作り方にしない
    private static let otherTopics: String = "旅行|vlog|ブイログ|話|トーク|解説|説明|紹介|レビュー|しゃべ|喋|インタビュー|講座|ハウツー|選び方|教え|カフェ|ごはん|ご飯"
        + #"|ランチ|温泉|ピクニック|買った(?!ばかり|[^\s、。]{0,6}?で(乗|練習|滑|すべ))|買い物|ショップ|お店|開封|(?<![にをでと、。\s])組み立て(?!て)"#
        + "|(板|ボード|デッキ|トラック|ウィール|スケボー?)(を|の)組み立て|メンテ|(?<!拍)手入れ|犬|猫|ペット|観戦|見に行|(?<![a-z])(travel"
        + "|trips?|talks?|talking|interviews?|reviews?|tutorials?|how to|explain(s|ed|ing)?|cafe|lunch|dinner|dogs?|cats?|unboxing"
        + "|(?<!(in|with|wearing|on) (my|the|his|her) )(?<!(in|with|wearing|on) (my|the|his|her) (new|old) )(?<!(in|with|wearing|on) (new"
        + "|old) )shoes|shopping|(?<!(outside|near|by|behind|beside|at|around|to|from) (the|a|my|our|this) )(?<!front of (the|a|my"
        + "|our|this) )(shops?|stores?)|viajes?|viage(m|ns)|entrevistas?|rese[nñ]as?|hablar|falar|charlas?|conversas?|conversaci[oó]n(es)?"
        + "|(?<!con (mis|las) )(?<!con (mis|las) nuevas )(?<!con mis viejas )zapatillas|(?<!com (o|meu|meus) )(?<!com (o|meu) novo )t[eê]nis"
        + "|(?<!(frente a|cerca de|fuera de|delante de|detr[aá]s de|al lado de) (la|una|mi) )tiendas?|(?<!(frente|perto|fora|atr[aá]s"
        + "|porta|lado) (da|de uma) )(?<!frente [aà] )lojas?)(?![a-zà-ÿ])"
    /// 動画全体を指す言葉
    private static let boardKind: String = "(動画|ビデオ|映像|ムービー|編集|作り方|つくりかた|スタイル|感じ|かんじ|雰囲気|ノリ|やつ|モード|バージョン|作品|仕上がり)"
    /// 「スケボーの場面」「スノボも入れて」のように、動画の一部としての言い方
    private static let boardScenes: String = #"\#(boardNames)(を?(して(い)?る|した|やって(い)?る|やった)|(で|を)?滑(って(い)?る|った))?の?(場面|シーン|所|ところ|とこ(?!ろ)"#
        + #"|部分|カット(?!で|し))|\#(boardNames)(の[^\s、。]{1,8})?も(少し|ちょっと)?(入れ|いれ|混ぜ|まぜ|加え|足し|使[いっ]|見せ|出し)"#
        + #"|\#(boardNames)[ -](parts?|scenes?|shots?|bits?|sections?|clips?)(?![a-z])|(?<![a-z])(escenas?|partes?|cenas?|clips?) (de "#
        + #"|do )?\#(boardNames)"#
    /// 滑っている動画の中身(「スケボーの技も入れて」は、ほかのことの動画とはかぎらない)
    private static let boardDeeds: String = "(技|トリック|失敗|成功|転|こけ|コケ|ミス|ジャンプ|オーリー|グラインド|着地|練習|メイク|滑|すべ|スロー|決ま|いい|良い|かっこ)"
    /// その場面も入れる・最後に入れる・減らすという言い方(ほかのことの動画の、一部として)
    private static let sideScenes: String = #"(\#(boardScenes))(?!を(切って|切り|カットして)\s?((全部|ぜんぶ|合計)で?)?(つな|繋|まとめ|[0-9]+(秒|分)))(も|(は|を|が)?(全部"#
        + "|ぜんぶ|なるべく|できるだけ|もう少し|もっと|ちょっと|少し)?(少な|減ら|控え|短(?!く(つな|繋|まとめ|カット|編集|切))|いらな"
        + "|要らな|不要|カット(?!で)|切(っ|り(?!抜|取|出)|る)|消|外[しすせ]|抜(い|き(?!出|取)|く)|なし|無し|飛ば|使わな|少しだけ|ちょっとだけ)"
        + "|(を|は|が)?(動画の|いちばん|一番)?(最後|最初|冒頭|終わり|途中|真ん中)(の方|あたり)?(に|で|へ))"
    private static let sidePlace: String = #"(最後|最初|冒頭|終わり|途中|真ん中)(の方|あたり)?(に|で)(は|も)?(\#(boardScenes))"#
    private static let sideToo: String = #"\#(boardNames)(の(?!\#(boardDeeds))[^\s、。]{1,8})?も(少し|ちょっと)?(入れ|いれ|混ぜ|まぜ|加え|足し|使[いっ]|見せ|出し)"#
    private static let sideAlso: String = #"(?<![a-z])(also|and) (add|include|keep|put|show|use|have) ([a-z]+ ){0,3}\#(boardNames)"#
    private static let sideSome: String = "(?<![a-z])((add|include|(put|throw|mix|sprinkle) in)( in)? (some|a few)|a bit of|a little (bit )?of|fewer|less|not too (many"
        + #"|much))( of)?( the| my| our)? \#(boardNames)[ -](parts?|scenes?|shots?|bits?|sections?|clips?)"#
    private static let sideAtTheEnd: String = #"\#(boardNames)[ -](parts?|scenes?|shots?|bits?|sections?|clips?)( coming| right| all)? ((at|in|near|towards) the (very )?(end"#
        + "|start|beginning|middle)|too|as well)(?![a-z])"
    private static let sideEndWith: String = #"(?<![a-z])(end|start|finish|open|begin|close)(ing)?( it| up| off)? with ([a-z]+ ){0,3}\#(boardNames)[ -](parts?|scenes?"#
        + "|shots?|bits?|sections?|clips?)"
    private static let sideInLatin: String = "(?<![a-z])(tambi[eé]n|tamb[eé]m|(a[nñ]ade|agrega|incluye|pon|adicione|inclua|coloque) (algunas?|algumas?)|pocas?|poucas?"
        + #"|menos)( de)?( las| los| as| os)? (escenas?|partes?|cenas?|clips?) (de |do )?\#(boardNames)"#
    private static let sideInLatinToo: String = #"(escenas?|partes?|cenas?|clips?) (de |do )?\#(boardNames) (tambi[eé]n|tamb[eé]m|al final|al principio|no final|no fim|no come[cç]o"#
        + "|no in[ií]cio)"
    private static let boardOnTheSide = [sideScenes, sidePlace, sideToo, sideAlso, sideSome, sideAtTheEnd, sideEndWith, sideInLatin, sideInLatinToo]
    /// お祝いの会や行事
    private static let occasions: String = "結婚|披露宴|運動会|誕生日|バースデー|卒業|入学|卒園|入園|文化祭|学園祭|体育祭|発表会|七五三|成人式|同窓会|忘年会|送別会"
        + "|(?<![a-z])(weddings?|birthdays?|graduation|part(y|ies)|concerts?|boda|cumplea[nñ]os|graduaci[oó]n|casamento|anivers[aá]rio"
        + "|formatura)(?![a-z])"
    /// ほかのことが中心の動画
    private static let events: String = #"\#(occasions)|(夏|冬|春)休み|正月|クリスマス|ハロウィン|キャンプ|バーベキュー|思い出|記念|(一|1)年|日常|フェス|(?<![a-z])(holidays?"#
        + "|vacation|christmas|memories|festivals?|vacaciones|recuerdos|f[eé]rias|lembran[cç]as)(?![a-z])"
    /// 「夏休みのスケボー」「キャンプで撮ったスノボ」: いつ・どこで撮ったかを言っているだけの所
    private static let boardWhen: String = #"(\#(events))((?!\#(boardKind)|思い出|アルバム)[^\s、。]){0,16}?(の|撮った|撮影した|録った|やった|した)(?=\#(boardNames))"#
    private static let boardFrom: String = #"(\#(boardNames)[ -](parts?|scenes?|shots?|bits?|sections?|clips?) (from|of|at|in|during)( (the|my|our|last|this|summer|winter"#
        + #"|spring))*)( (\#(events)))+"#
    /// 「スケボーの場面だけで」
    private static let boardOnly: String = #"(\#(boardScenes))(だけ|のみ|ばかり)(?!(は|を|が)?(少な|減ら|切|消|外|カット|いらな|要らな|抜|なし|無し|飛ば))|(?<![a-z])(only"#
        + #"|just)( the| my| our)? \#(boardNames)|\#(boardNames)[ -](parts?|scenes?|shots?|bits?|sections?|clips?) only(?![a-z])"#
    /// だれか・何かの動画(「家族の動画」「学校の動画」)
    private static let otherVideo: String = "(家族|子ども|子供|こども|キッズ|赤ちゃん|娘|息子|孫|彼女|彼氏|妻|夫|嫁|旦那|両親|父|母|パパ|ママ|お父さん|お母さん|おじいちゃん"
        + "|おばあちゃん|祖父|祖母|夫婦|カップル|学校|部活|サークル|クラス|職場|会社|仕事|成長|暮らし|生活|毎日|日々|(一|1)日|地元"
        + #"|お祭り|花火|料理|ドライブ|登山|釣り|サッカー|野球|バスケ|ダンス|サーフィン|スキー)(との|の|な)?(ふだんの|普段の|休日の)?\#(boardKind)"#
        + "|(?<![a-z])(videos?|movies?|films?|clips?|vlogs?|reels?) (of|about|for|with) ((my|our|the|a|his|her|their) )?(famil(y|ies)"
        + "|kids?|child(ren)?|sons?|daughters?|bab(y|ies)|wife|husband|girlfriend|boyfriend|parents?|mum|mom|dad|grand[a-z]+|school"
        + "|life|year|wedding)(?![a-z])|(?<![a-z])(family|school|kids'?|daily life) (video|movie|film|clip|vlog)|(?<![a-z])(v[ií]deos?"
        + "|pel[ií]cula|filme) (de|da|do|con|com) (((la|el|mi|mis|a|o|minha|meu|meus|minhas) ))?(familia|fam[ií]lia|hij[oa]s?|filh[oa]s?"
        + "|ni[nñ][oa]s?|crian[cç]as?|novi[oa]|namorad[oa]|espos[oa]|escuela|escola)(?![a-z])"
    /// 動画全体が、滑っている動画だという言い方
    private static let boardWhole: String = #"\#(boardNames)(を?(して(い)?る|した|やって(い)?る|やった))?の?\#(boardKind)|(\#(boardScenes))(だけ)?を?(全部|ぜんぶ)?(まとめ"#
        + #"|つな|繋|集め)|\#(boardNames)[ -](videos?|edits?|movies?|films?|montages?)(?![a-z])|(?<![a-z])(v[ií]deos?|movies?|films?"#
        + #"|edits?|edici[oó]n|edi[cç][aã]o) (of|de|do) ([a-zà-ÿ]+ ){0,3}\#(boardNames)"#
    /// ほかのことの動画の話のあとで、「最後にスケボー」「スノボも」のように言う所
    private static let boardAsPart: String = #"\#(boardNames)(の(?!\#(boardDeeds))[^\s、。に]{1,8}?)?(して(い)?る[^\s、。]{1,6}?)?(は|を|も|が)?((ほんの)?(少し|すこし"#
        + "|ちょっと|ちょこっと)(?=だけ|入れ|いれ|混ぜ|まぜ|足し|加え|使|見せ|出|映|写|$)|少なめ|控えめ|おまけ|(最後|最初|冒頭|途中)(?=に"
        + #"|で|へ|だけ|$)|入れ|いれ|混ぜ|まぜ|足し|加え)|\#(boardNames)(の(?!\#(boardDeeds))[^\s、。]{1,8}?)?も|(最後|最初|冒頭|途中"#
        + #"|終わり)(の方|あたり)?(に|で)(は|も)?[^\s、。]{0,8}?\#(boardNames)(?!ー|の?(大|神|いちばんの|一番の)?\#(boardDeeds))|\#(boardNames)(と"#
        + #"|や)(?!\#(boardNames)|\#(boardDeeds)|音楽|曲|仲間|友達|友だち|ともだち|家族|みんな|息子|娘|弟|兄|姉|妹|彼|僕|俺|私|青春"#
        + #"|雪|風|街|海|夏|冬)[^\s、。]{2,12}$|(?<![a-z])(a (little|bit)( bit)? of|include|add|also|(end|start|finish|open|begin|close)s? with)( (?!to )[a-z']+){0,3} \#(boardNames)(?![a-z]"#
        + #"| (tricks?|runs?|lines?|jumps?)(?![a-z]))|(?<![a-z])((with|and) some( [a-z']+){0,2}|some( [a-z']+){1,3}) \#(boardNames)(?![a-z]"#
        + #"|[ -](clips?|footage|videos?|edits?)(?![a-z]))|\#(boardNames)[^\n]{0,16}? (at|in|near|towards) the (very )?(end|start|beginning"#
        + #"|middle)(?![a-z])|(?<![a-z])((con|com|y|e) (algo|un poco|um pouco)|a[nñ]ade|agrega|incluye|adicione|inclua)( [a-zà-ÿ]+){0,3} \#(boardNames)"#
        + #"|\#(boardNames)[^\n]{0,16}? (al (final|principio)|no (final|fim|come[cç]o|in[ií]cio))(?![a-z])"#
    private static let boardAsGift: String = #"(プレゼント|贈り物|ギフト|お祝い)[^\n]{0,8}?\#(boardNames)(?!ー|で、?(初めて|はじめて|さっそく|早速|もう|公園で|家の前で)*(滑"#
        + #"|すべ|乗|練習|技|デビュー|オーリー))|\#(boardNames)[^\n]{0,8}?(プレゼント|贈り物|ギフト|もらった|もらって|買っ|開け)|(?<![a-z])(gets?"#
        + #"|got|gift|present|new|opens?|buys?|bought|regalo|presente|nuev[oa]|nov[oa])( [a-zà-ÿ']+){0,3} \#(boardNames)"#
    /// 「運動会とスケボーの動画」
    private static let boardAndOccasion: String = #"(\#(occasions)|キャンプ|バーベキュー|フェス|ハロウィン|クリスマス)(会|式|パーティー)?(と|や|、)(\#(boardNames))(の\#(boardKind))?"#
        + #"|(\#(boardNames))(と|や)(\#(occasions)|キャンプ|バーベキュー|フェス|ハロウィン|クリスマス)"#
    private static let otherSeason: String = #"\#(events)|成長|(?<![a-z])(summer|winter|spring|autumn|year)(?![a-z])"#
    /// スケボーやスノボの動画ではないと分かる会
    private static let ceremony: String = "結婚(?!記念)|披露宴|運動会|(卒業|入学|卒園|入園)式|文化祭|学園祭|体育祭|発表会|七五三|成人式|同窓会|忘年会|送別会|(誕生日"
        + "|バースデー|卒業|お祝い)(会|パーティー?)|(?<![a-z])(weddings?(?! anniversar)|(birthday|graduation) (part(y|ies)|ceremony)"
        + "|concerts?|boda|casamento|formatura)(?![a-z])"
    /// 贈り物をもらう日
    private static let giftDays: String = #"\#(occasions)|正月|クリスマス|(?<![a-z])(christmas|xmas)(?![a-z])"#
    /// 「誕生日の動画」「卒業のアルバム」
    private static let occasionFilm: String = #"(\#(occasions))[^\s、。]{0,6}?(\#(boardKind)|アルバム|vlog)|(?<![a-z])(\#(occasions))( [a-z']+)? (video|movie|film|clip"#
        + "|vlog|reel)s?(?![a-z])|(?<![a-z])(videos?|movies?|films?|clips?|vlogs?|reels?|v[ií]deos?|pel[ií]cula|filme) (of|about|for"
        + #"|from|de|da|do|das|dos)( (my|our|the|a|his|her|their|last|this|la|las|los|el|mis?|as|os|o|minhas?|meus?|[a-z]+'s))* (\#(occasions))(?![a-z])"#
    /// 「夏休みの動画」「my summer video」
    private static let eventFilm: String = #"(\#(otherSeason))[^\s、。]{0,6}?(\#(boardKind)|アルバム|vlog)|(?<![a-z])(\#(otherSeason))( [a-z']+)? (video|movie|film|clip"#
        + "|vlog|reel)s?(?![a-z])|(?<![a-z])(videos?|movies?|films?|clips?|vlogs?|reels?|v[ií]deos?|pel[ií]cula|filme) (of|about|for"
        + #"|from|de|da|do|das|dos)( (my|our|the|a|his|her|their|last|this|la|las|los|el|mis?|as|os|o|minhas?|meus?|[a-z]+'s))* (\#(otherSeason))(?![a-z])"#
    /// 「(夏休み。)スケボーの動画も入れて」
    private static let boardFilmAsPart: String = #"\#(boardNames)の?\#(boardKind)(を|は|も)((ほんの)?(少し|すこし|ちょっと)(だけ)?|(最後|最初|冒頭|途中)(に|で)?)*(も)?(入れ"#
        + "|いれ|混ぜ|まぜ|足し|加え|使|$)"
    /// 「話してる所は切って」は、話が中心の動画だという意味ではない
    private static let noTalk: String = "(?<!(スケボー?|スケートボード|スケート|スノボー?|スノーボード|グラトリ|選手|プロ|スケーター|ボーダー)の)(話(?!題)|トーク"
        + "|しゃべ|喋|会話|雑談|おしゃべり|インタビュー|解説|説明)((や|と|・)(話(?!題)|トーク|しゃべ|喋|会話|雑談|おしゃべり|インタビュー"
        + "|解説|説明))*(して|って|し|り|す)?い?[るた]?(だけ)?((の)?(人|友達|友だち|誰か|みんな|家族)(の)?(?=声|(所|ところ|とこ(?!ろ)"
        + "|部分|場面|シーン|クリップ)))?(時間|時|とき|間)?(の(?=(所|ところ|とこ(?!ろ)|部分|場面|シーン|クリップ)|声|は|が|を|も))?((所"
        + "|ところ|とこ(?!ろ)|部分|場面|シーン|クリップ)|声)?(とか|など)?(は|を|が|も)?(全部|ぜんぶ|できるだけ|なるべく|もう)?(なし"
        + "|無し|抜き|ぬき|いらな|要らな|不要|切っ|切り(?!抜|取|出)|切る|カット(?!編集)|消し|消す|省い|省く|はぶ|外し|外す|飛ばし|飛ばす"
        + "|除い|使わな|入れな)|(話(?!題)|トーク|しゃべ|喋|会話|雑談|おしゃべり|インタビュー|解説|説明)(して|って|し|り|す)?い?[るた]?(だけ)?の?(所"
        + "|ところ|とこ(?!ろ)|部分|場面|シーン|クリップ)(とか|など)?は(全部|ぜんぶ|できるだけ|なるべく|もう)?(なし|無し|抜き|ぬき|いらな"
        + "|要らな|不要|切っ|切り(?!抜|取|出)|切る|カット(?!編集)|消し|消す|省い|省く|はぶ|外し|外す|飛ばし|飛ばす|除い|使わな|入れな)"
        + #"|(?<![^\s、。])[^\s、。]{1,12}?(の|な|た|る)(所|ところ|とこ(?!ろ)|部分|場面|シーン|クリップ)(とか|など)?(は|を|も)?(全部"#
        + "|ぜんぶ|できるだけ|なるべく|もう)?(なし|無し|抜き|ぬき|いらな|要らな|不要|切っ|切り(?!抜|取|出)|切る|カット(?!編集)|消し"
        + "|消す|省い|省く|はぶ|外し|外す|飛ばし|飛ばす|除い|使わな|入れな)|(?<![a-z])(no|without|cut|remove|skip|drop|delete|less"
        + "|lose|mute)( out)?( all| any| the| of| my| our)* (talk(ing|s)?|speech|speaking|interviews?)(?![a-z])(?! (with|about|on|into"
        + "|down|video|to (me|you|him|her|them|us|my|the|a|his|their|our|your|each|people|friends|camera)(?![a-z])))|(?<![a-zà-ÿ])(sin"
        + "|sem|quita|quitar|corta|cortar|corte|elimina|tira|tire|remova)( (las|los|as|os|la|el|a|o|todas?|todos?|partes?|donde|onde"
        + "|que|se|de))* (hablar?|falar?|entrevistas?|charlas?|conversas?|conversaci[oó]n(es)?)(?![a-zà-ÿ])(?! (de|del|do|da|con|com"
        + "|sobre) )"
    /// 「(スケボー)じゃなくて」「(スケボー)風にしたくない」「(スケボー)っぽくなってしまった」の、名前のあと
    private static let boardRefusal: String = #"(風|ふう|っぽ[くいさ]?|みたい|らし[くい]|系)?[のな]?\#(boardKind)?(には|では|とかは|とか|に|は|を|で|が|も|の)?(し|なら"#
        + "|なり|変え|かえ|作ら|作り|編集し|する|なる|使わ|使い|見え|なって|なっ)?(の(は|が|を|も)?)?(じゃな[いく]|じゃありません|ではな[いく]"
        + "|ではありません|でな[いく]|たくな[いく]|たくありません|な[いくし]|ません|ずに|やめ|やだ|いや(?!らし)|嫌|だめ|ダメ|駄目|違う"
        + "|ちがう|以外|いらな[いく]|いりません|要らな[いく]|要りません|不要|しまった|しまって(い)?る|ちゃった|ちゃって(い)?る)(で"
        + "|て|よう|に|けど|から|ので|です|の|ほしい|欲しい|ください|下さい)*"
    private static let noBoard: String = #"\#(boardNames)\#(boardRefusal)"#
    private static let noBoardInEnglish: String = "(?<![a-z])(don't|do not|doesn't|didn't|never|stop|not|(?<=^|(?<![a-z])(with|and|but|or|so|be|is|has|want|please|there's"
        + "|there is) )no(?! skate ?park)|without|instead of|rather than)( (want|need|like|make|making|edit|editing|turn|do|use|using"
        + "|have|be))*( it| this| that| the (video|movie|clip))?( to be| to look| look| looking| into| in| like| as| with| any| more"
        + #"| so| too)*( a| an| the)? \#(boardNames)([ -]?(like|ish|style|look|mode|version|edits?|videos?|movies?|clips?|vibe)(?![a-z]))*"#
    private static let boardOffInEnglish: String = #"(?<![a-z])(remove|undo|lose|drop|get rid of|take off|turn off)( the| that| this)? \#(boardNames)[ -](style|look|mode|version"#
        + "|effects?|edit|vibe)(?![a-z])"
    private static let noBoardInLatin: String = "(?<![a-zà-ÿ])(no(?= (quiero|me gusta|que|sea|quede|parezca|se vea|hagas|lo hagas|haga|es) )|(?<=^|(?<![a-z])(pero|y|mas"
        + "|e) )no(?! (v[ií]deo|skate ?park))|sin|nunca|n[aã]o|sem|en vez de|em vez de)( (quiero|quero|me gusta|gosto de))?( que)?( (sea"
        + "|quede|parezca|se vea|fique|seja|pare[cç]a|hagas|lo hagas|haga|fa[cç]a|es|é))*( (como|en|em|con|com|de|do|el|la|o|a|un|una"
        + #"|um|uma|estilo|tipo|v[ií]deo))* \#(boardNames)"#
    private static let boardOffInLatin: String = #"(?<![a-zà-ÿ])(quita|quite|elimina|saca|tira|tire|remova|remove)( el| o)? (estilo|modo|look) (de |do )?\#(boardNames)"#
    private static let boardRefusals = [noBoard, noBoardInEnglish, boardOffInEnglish, noBoardInLatin, boardOffInLatin]

    private static func names(of sport: BoardSport) -> String { sport == .skate ? anySkate : "(" + snowNames + ")" }

    /// text に出てくる種目。両方・どちらも無いときは nil。氷の上のスケートは数えない
    private static func namedBoard(_ text: String) -> BoardSport? {
        let isSkate = found(text, skateNames) || (found(text, plainSkate) && !found(text, iceWords))
        guard isSkate != found(text, snowNames) else { return nil }
        return isSkate ? .skate : .snow
    }

    private static func withoutBoardRefusals(_ text: String) -> String {
        boardRefusals.reduce(text) { $0.replacingOccurrences(of: $1, with: " ", options: .regularExpression) }
    }

    /// 「スケボー風に」「スノボの動画にして」のように、文で頼まれた作り方。
    /// isChange: できあがりがあるとき。はっきり「変えて」と頼まれたときだけにする
    /// (「スノボの風の音を小さくして」「スケボーの動画がいい感じ」で、全部を作り直さない)
    static func board(in raw: String, isChange: Bool) -> BoardSport? {
        let all = parts(raw).map(boardText)
        var asked: BoardSport?
        var refused: Set<BoardSport> = []
        for (index, part) in all.enumerated() {
            // 「スケボー風にはしたくないけど」「スケボー風じゃなくてスノボ風に」
            let rest = withoutBoardRefusals(part)
            if rest != part {
                for sport in [BoardSport.skate, .snow] where found(part, names(of: sport)) && !found(rest, names(of: sport)) {
                    refused.insert(sport)
                    if asked == sport { asked = nil }
                }
            }
            if let sport = namedBoard(rest), asksBoard(rest, sport, isLast: index == all.count - 1, isAlone: isChange && all.count == 1) {
                asked = sport
                refused.remove(sport)
            }
        }
        if let asked { return asked }
        // はじめて頼むときは、何の動画かでも決める
        let text = all.map(withoutBoardRefusals).joined(separator: "\n")
        let topics = text.replacingOccurrences(of: noTalk, with: " ", options: .regularExpression)
        guard !isChange, let sport = namedBoard(text), !refused.contains(sport), !found(topics, otherTopics),
              !isOtherMovie(text), !isSideBoard(text) else { return nil }
        return sport
    }

    /// ほかのことの動画だと言っていて、板はその一部か(「誕生日の動画。プレゼントはスケボー」「家族の動画。最後にスケボー」)。
    /// 「冬休み、家族でスノボ」「スノボの動画を少し明るく。正月に撮った」は、いつ・だれと滑ったかを言っているだけ
    private static func isOtherMovie(_ text: String) -> Bool {
        if found(text, boardOnly) { return false }
        if found(text, boardAndOccasion) { return true }
        let lines = text.components(separatedBy: "\n")
        let own = lines.filter { found($0, boardNames) }
        let others = lines.filter { !found($0, boardNames) }.joined(separator: "\n")
        let isWhole = own.contains { found($0, boardWhole) && !found($0, boardFilmAsPart) }
        let parts = own.filter { found($0, boardAsPart) }
        let gifts = isWhole ? [] : own.filter { found($0, boardAsGift) }
        // 「誕生日、友達とスケボー」は、いつ滑ったか。「誕生日の動画。友達とスケボー」「結婚式。二人はスノボで出会った」は、ほかの動画
        if parts.isEmpty, gifts.isEmpty { return !isWhole && (found(others, ceremony) || found(others, occasionFilm)) }
        if found(others, otherVideo) || found(others, eventFilm) { return true }
        // 「スケボーの動画に曲を入れて。夏休みに撮った」
        if isWhole { return false }
        if !parts.isEmpty, found(others, otherSeason) { return true }
        if !gifts.isEmpty, found(others, giftDays) { return true }
        return (parts + gifts).contains { found($0, otherVideo) || found($0, occasions) || found($0, eventFilm) }
    }

    /// ほかの動画の一部としてだけ出てくるか(「結婚式の動画。スケボーの場面も入れて」「スノボの場面は少なめに」)
    private static func isSideBoard(_ text: String) -> Bool {
        let whole = text.replacingOccurrences(of: boardWhen, with: "", options: .regularExpression)
            .replacingOccurrences(of: boardFrom, with: "$1", options: .regularExpression)
        let rest = whole.replacingOccurrences(of: boardScenes, with: " ", options: .regularExpression)
        guard rest != whole, namedBoard(rest) == nil, !found(whole, boardOnly) else { return false }
        if found(rest, occasions) || found(rest, otherVideo) { return true }
        if found(rest, events), !found(whole, boardWhole) { return true }
        return boardOnTheSide.contains { found(whole, $0) }
    }

    /// タイトルに出す文字(「タイトルは「スケボー編集」にして」)は、作り方の話ではない。大文字と小文字は区別しない
    private static func boardText(_ raw: String) -> String {
        plainApostrophes(raw.precomposedStringWithCompatibilityMapping.lowercased())
            .replacingOccurrences(of: #"(タイトル|題|見出し|文字|テロップ|字幕|テキスト|title|caption|text|t[ií]tulo|legenda)[^「『“"]{0,8}[「『“"][^」』”"]*[」』”"]"#,
                                  with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[「」『』“”"]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 「スケボー風にしないで」「スケボーじゃなくて普通にして」だけの文か(作り方を外す)。sport: その種目のことを断っているときだけ
    static func leavesBoard(_ part: String, _ sport: BoardSport? = nil) -> Bool {
        let whole = boardText(part)
        var text = withoutBoardRefusals(whole)
        guard text != whole, sport.map({ found(whole, names(of: $0)) }) ?? true else { return false }
        let filler: String = "もう|やっぱり?|普通|ふつう|いつも|おまかせ|もと|元|通り|どおり|とおり|前|編集|作り方|スタイル|動画|感じ|やり直|作り直|作っ"
            + #"|戻|変え|お願い|ください|下さい|ほしい|欲しい|方がいい|ほうがいい|さっき|して|した|する|って|[のをにがはもでとやてだけなしよう、。・…~!?\s]"#
        text = text.replacingOccurrences(of: filler, with: " ", options: .regularExpression)
        let known: Set<String> = ["make", "it", "normal", "regular", "again", "please", "just", "style", "video", "edit", "normally", "back",
                                  "to", "the", "i", "want", "anymore", "go", "a", "like", "before", "was", "hazlo", "haz", "por", "favor",
                                  "faça", "estilo", "de", "vídeo", "que", "quiero", "quero", "vuelve", "volta", "al", "ao", "o", "el", "como",
                                  "antes"]
        return text.split { !$0.isLetter && $0 != "'" }.allSatisfy { known.contains(String($0)) }
    }

    /// 断っているのが、作り方のことか(「スケボー風は」「スケボーじゃなくて」)。
    /// 「スノボの動画はなしで」「no skateboarding」は、その場面を使わないでほしいのかもしれない
    static func refusesBoardStyle(_ part: String) -> Bool {
        let style: String = #"\#(boardNames)(風|ふう|っぽ|みたい|らし|系|の?(編集|作り方|つくりかた|スタイル|感じ|雰囲気|ノリ)|(の?(動画|ビデオ|映像|ムービー"#
            + "|やつ))?(じゃな|じゃあ?り|ではな|ではあ|でな))|(?<![a-z])(style|look|like|mode|edit|make|not (a|an)|instead of|rather than"
            + "|estilo|tipo|como|hagas|fa[cç]a|en vez|em vez)(?![a-z])"
        return found(boardText(part), style)
    }

    /// 作り方を選ぶだけの文か(「スケボー風にして」「作り方をスケボーに」)。作り方は、画面の方で選んである
    static func onlyAsksBoard(_ part: String) -> Bool {
        let text = withoutBoardRefusals(boardText(part))
        guard let sport = namedBoard(text) else { return false }
        return asksBoard(text, sport, isLast: true, isAlone: true, wholly: true)
            || (asksBoard(text, sport, isLast: true, isAlone: true) && isBoardWork(part))
    }

    /// 作り方を sport に変えてほしいと、はっきり分かる言い方か。part: 切れ目で分けた 1 つの頼み。
    /// 分かる言葉だけでできているときにかぎる(「サムネをスケボーにして」「スケボーの動画がいい感じ」は、作り方の頼みではない)。
    /// isLast: 最後の頼みか。isAlone: 「スケボーの動画」とだけ書いても、頼んだことにするか。wholly: ほかの頼みが、後ろに続いていないか
    private static func asksBoard(_ part: String, _ sport: BoardSport, isLast: Bool, isAlone: Bool, wholly: Bool = false) -> Bool {
        let text = part.replacingOccurrences(of: #"[\s、。,.!?~・…]+$"#, with: "", options: .regularExpression)
        return (sport == .skate ? skateAsks : snowAsks).contains { ask in
            switch ask.when {
            case .always: break
            case .last: guard isLast else { return false }
            case .alone: guard isAlone else { return false }
            case .followed: guard !wholly else { return false }
            }
            return found(text, ask.pattern)
        }
    }

    /// 作り方を頼む言い方の決まり
    private struct BoardAsk {
        enum When {
            case always
            /// 最後の頼みのときだけ
            case last
            /// それだけを書いたときだけ
            case alone
            /// 後ろに、ほかの頼みが続いてもよい(英語)
            case followed
        }
        var when: When
        var pattern: String
    }

    private static let skateAsks = boardAsks(anySkate)
    private static let snowAsks = boardAsks("(" + snowNames + ")")

    /// name: 種目の名前
    private static func boardAsks(_ name: String) -> [BoardAsk] {
        // 日本語
        let long: String = "[0-9.]+(秒|分)半?(くらい|ぐらい|ほど|以内|間)*"
        let app: String = "(tiktok|ティックトック|インスタ|instagram|リール|ショート|youtube|ユーチューブ)(用|向け)?"
        let nice: String = "(かっこいい|カッコいい|カッコイイ|かっこ良い|格好いい|格好良い|いい|良い|おしゃれな|オシャレな|本格的な|迫力のある|勢いのある"
            + #"|激しい|短い|短めの|長めの|1本の|一本の|(テンポ|リズム|ノリ)の?(いい|良い|よい)|(スピード|疾走|ストリート)感の?ある|\#(long)の"#
            + #"|(縦|横)(長|向き)?の|\#(app)の)"#
        let manner: String = "(もっと|もう少し|もうちょっと|ちょっと|少し|やっぱり?|やはり|次は|今度は|じゃあ|では|あと|それと|できれば|なるべく|ぜひ"
            + "|完全に|全体的に|普通に|(テンポ|リズム|ノリ|かっこ|カッコ|格好)(よく|良く)|おしゃれに|オシャレに|激しく|短く|短めに|長く"
            + #"|長めに|いい感じに|\#(long)(で|に)?|(縦|横)(長|向き)?(で|に)|\#(app)(に|で)|\s)"#
        let part: String = "(最初|最後|冒頭|前半|後半|本目|つ目|番目|個目|タイトル|題名|見出し|文字|テロップ|字幕|曲|音楽|bgm|歌|音|声|サムネ|表紙|カバー"
            + "|色|フォント|場面|シーン|所|ところ|部分|だけ|のみ|以外)"
        /// 動画全体のこと(「犬の動画を」「作り方を」)。その一部(「最初の場面を」)や、曲・字幕のことではない
        let whole: String = #"((?!.{0,24}\#(part).{0,24}\#(name))[^、。]{0,20}?(\#(boardKind)|全体|全部|ぜんぶ|これ|それ|クリップ|素材)(を|は|も|って)?)"#
        let head: String = #"^(\#(manner)|\#(nice))*\#(whole)?(\#(manner)|\#(nice))*"#
        let please: String = "(お願い|おねがい|頼む|頼みます|たのむ|たのみます)(します|したい|しま)?"
        let hope: String = "(て|たい|よう|ましょう|ます|てほしい|て欲しい|てください|て下さい|てくれる|てくれない|てくれ|てくれますか|てもらえる|てもらえますか"
            + "|てもらいたい|てみて|てみたい|てみてください|ておいて|といて|てちょうだい|て(いただけ|頂け)ますか|て(いただき|頂き)たい)(です"
            + "|んです|んだ|の|ん)?(けど|けれど|が|な|なあ|なぁ|ね|よ|と思う|と思います|か)*"
        let make: String = "(作っ|つくっ|作り|つくり|作ろ)"
        let verb: String = #"(し|変え|かえ|変更し|作り直し|作りなおし|作り変え|作りかえ|\#(make)|直し|なおし|編集し|編集し直し|仕上げ|しあげ|まとめ|やり直し"#
            + "|やりなおし|切り替え|切りかえ|寄せ|近づけ|近付け)"
        let doing: String = #"(\#(manner)*(\#(verb)\#(hope)|\#(verb)|\#(please)|(でき|出来)(る|ます|ない|ません)の?か?な?))"#
        let thing: String = #"\#(name)(風|ふう|っぽい|みたい|らしい|系|用)?(な|の)?\#(nice)*\#(boardKind)"#
        // 英語
        let cool: String = "(((really|very|super|more|proper) )*(cool|nice|sick|epic|rad|fast|short|quick|fun|awesome|great|good|proper|real|punchy"
            + "|gritty|raw|classic|simple|little|long|vertical|square|[0-9]+[ -]?(second|sec|s|minute|min)s?([ -]long)?|one[ -]minute) )*"
        let change: String = "(can you |could you |please |now |just |i want to |let's |i'd like to )*(make|turn|change|switch|convert|redo|remake|re-?edit"
            + "|edit|do) (it|this|that|everything|((the|my|this|these|all|our) )?([a-z']+ ){0,3}(video|movie|clip|edit|footage|vlog|film)s?)( all)?( again"
            + "| over)?( look)?( more)?"
        let noun: String = "([ -](video|edit|clip|movie|montage|style|look|film|vibe|version|mode|part)s?)*"
        let close: String = "(,? ?(of |for |in |under |at )*[0-9]+ ?(seconds?|secs?|s|minutes?|mins?)( long)?)?( please| now| again| instead)*$"
        // スペイン語・ポルトガル語
        let skate: String = #"(skate|\#(name))"#
        let fin: String = "( (de|en|em|con|com) [0-9]+ (segundos?|minutos?))?( por favor)?$"
        var asks: [BoardAsk] = []
        func add(_ pattern: String, _ when: BoardAsk.When = .always) { asks.append(BoardAsk(when: when, pattern: pattern)) }
        // 日本語
        add(#"\#(head)\#(name)(風|ふう|みたい|系)(に|で)?(\#(doing)|\#(manner)*)$"#)
        add(#"\#(head)\#(name)(っぽく|らしく|っぽい感じ(に|で)?)(\#(doing)|\#(manner)*)$"#)
        add(#"\#(head)\#(name)(風|ふう|っぽい|みたいな|らしい)(の|な)?\#(nice)*\#(boardKind)(に|で)(\#(doing)|\#(manner)*)$"#)
        add(#"\#(head)\#(thing)(みたい)?(に|で)\#(doing)$"#)
        add(#"\#(head)\#(thing)[をが](\#(manner)*\#(make)\#(hope)|し\#(hope)|\#(please))$"#)
        add(#"\#(head)\#(name)(に|で)\#(doing)$"#)
        add(#"\#(head)(\#(thing)|\#(name)(風|っぽいの|っぽい方|っぽいほう)?)((の?(方|ほう))?が(いい|良い|よい|ほしい|欲しい)|(の?(方"#
            + "|ほう))が(よかった|良かった))(です|な|なあ|なぁ|かな|かも|と思う|と思います)*$")
        add(#"^\#(manner)*(作り方|つくりかた|スタイル|雰囲気|編集|モード)(を|は)\#(name)(風|っぽいの)?(に|で)?$"#)
        add(#"\#(head)\#(name)(で|に)?(よく)?(見る|みる|ある|出てくる|使われる|使われてる|載ってる)?(ような|みたいな|風の|っぽい"#
            + #"|の)(エフェクト|効果|加工)(を|に|で)?(かけ|つけ|付け|入れ|し)\#(hope)$"#)
        add(#"\#(head)\#(thing)(に|で)$"#, .last)
        add(#"\#(head)(\#(thing)|\#(name)風?)を?(\#(please))?$"#, .alone)
        // 英語
        add(#"^\#(change)( (like|into|in|to|as|with))? (a|an) \#(cool)\#(name)(?!\#(noun) (parts?|scenes?|sounds?))"#, .followed)
        add(#"^\#(change) (like|into|in|to|as) \#(cool)\#(name)(?!\#(noun) (parts?|scenes?|sounds?))"#, .followed)
        add(#"^\#(change) \#(cool)\#(name)([ -]?(like|ish)|[ -](style|version|mode|look|vibe))(?![a-z])"#, .followed)
        add("^(please |now |just |i'd like |i want |i would like |give me |can you |could you )*(make |create |do |want |cut |edit )?(me )?(a"
            + #"|an) \#(cool)\#(name)\#(noun)\#(close)"#)
        add("^(please |now |just |actually |maybe )*((use|try|apply|go with|go for|switch to|change to|give it|put it in|do|want"
            + #"|i want|in|with|like) )*((a|an|the|more) )?\#(cool)\#(name)[ -]?(style|like|ish|version|mode|look|vibe)( edit| video"#
            + #"| editing)?\#(close)"#)
        add(#"^(more )?like ((a|an|the) )?\#(cool)\#(name)\#(noun)\#(close)"#)
        add(#"^((a|an|the) )?\#(cool)\#(name)\#(noun)\#(close)"#, .alone)
        // スペイン語・ポルトガル語
        add(#"^((m[aá]s|mais|con|com|en|em|usa|use|quiero|quero|al|ao|cambia al|muda para|el|o|un|um) )*(estilo|tipo) (de )?\#(skate)\#(fin)"#)
        add("^(hazlo|convi[eé]rtelo|c[aá]mbialo|ed[ií]talo|transf[oó]rmalo|ponlo|d[eé]jalo|haz que sea|(faz|fa[cç]a|deixe?|transforme?"
            + "|edite?|mude?) (ele|isso|o v[ií]deo))( m[aá]s| mais)?( como| en| em| a| al| para| con| com)?( un| una| um| uma| el"
            + #"| o)?( v[ií]deo| clip| edit| estilo)?( de| do)? \#(skate)\#(fin)"#)
        add("^(haz|hazme|crea|quiero|faz|fa[cç]a|cria|crie|quero) (un|una|um|uma) (v[ií]deo|clip|edit|edici[oó]n|edi[cç][aã]o) (de "
            + #"|do |tipo |estilo )?\#(skate)\#(fin)"#)
        return asks
    }

    /// 作り方と反対のこと(「失敗はカットして」「転んだ所はなしで」「エフェクトなしで」)か
    private static func refusesBoardWork(_ text: String) -> Bool {
        let off: String = "(なし|無し|抜き|ぬき|以外|いらな|要らな|不要|やめ|除|省|はぶ|外[しすせ]|消[しすせ]|けし|減ら|カット(?!で)|切っ|切り|切る"
            + "|使わな|入れな|出さな|見せな|付けな|つけな|かけな)"
        let spot: String = "(した|して(い)?る|する)?(の|所|ところ|とこ|場面|シーン|部分|映像|やつ)*"
        let japanese: String = #"(失敗|転んだ|転んで(い)?る|転ぶ|転び|転倒|こけた|こける|こけて(い)?る|ミス|エフェクト|効果|加工)\#(spot)(は|を|が|も)?(全部"#
            + #"|ぜんぶ|なるべく|できるだけ|もう)?\#(off)"#
        let deeds: String = #"(技|トリック|ジャンプ|オーリー|グラインド|滑り|滑る|滑って(い)?る|すべり|すべる|すべって(い)?る|練習)\#(spot)(は|も)(全部"#
            + #"|ぜんぶ|なるべく|できるだけ|もう)?\#(off)"#
        let english: String = "(?<![a-z])(cut|remove|delete|skip|drop|lose|without|no|not|less|fewer|hide|leave out|take out)( out)?( all| any)?( the| my"
            + "| of| those| these)* (falls?|bails?|fails?|slams?|crash(es)?|miss(es)?|missed|failed|failures?|effects?)(?![a-z])"
        let latin: String = "(?<![a-zà-ÿ])(sin|sem|quita|quitar|corta|corte|elimina|tira|tire|remova|no pongas|no muestres|n[aã]o mostre|n[aã]o coloque)( (las"
            + "|los|as|os|todas|todos|el|la))* (ca[ií]das?|tombos?|fallos?|falhas?|efectos?|efeitos?)(?![a-zà-ÿ])"
        return [japanese, deeds, english, latin].contains { found(text, $0) }
    }

    /// 作り方「スケボー」「スノボ」が、頼まれなくてもすることだけの文か(「技をつないで」「失敗も入れて」「もっとスケボーっぽく」)。
    /// 分かる言葉を外して何か残れば(「友達が滑っている所だけ」「最初にジャンプを見せて」)、自動ではかなえられない。黙って無視しない
    static func isBoardWork(_ part: String) -> Bool {
        let names = skateNames + "|" + snowNames + "|スケート"
        let deeds = "技|トリック|ジャンプ|オーリー|グラインド|ランプ|滑(り|る|って|走)|すべ(り|る|って)|失敗|転ん[だで]|転[ぶび]|転倒|こけ[たてる]|練習|挑戦|チャレンジ|トライ"
        var rest = boardText(part)
        guard found(rest, names + "|" + deeds + #"|(?<![a-z])(skate|tricks?|jumps?|bails?|falls?|landings?|ride|riding|trucos?|saltos?|manobras?|tombos?|ca[ií]das?)(?![a-z])"#)
        else { return false }
        // 「失敗はカットして」「エフェクトなしで」: 作り方と反対のことを、分かったことにしない
        guard !refusesBoardWork(rest) else { return false }
        // 「練習の所は短く」: 場面ごとの長さは決められない
        guard !found(rest, "(" + deeds + ")[^、。]{0,6}[はをも][^、。]{0,4}(短|長|早|速)[くめ](?!つな|繋|まとめ|カット|編集|切)") else { return false }
        // いちばんの技は、いつも最後に見せる
        let gathered = "(技|トリック|ジャンプ)(だけ|集(?!め))|(?<![a-z])best (tricks?|jumps?)( (at the end|to the end|last|for last))?(?![a-z])"
        let best = "((いちばん|一番|最高|ベスト)[のな]?(技|トリック|ジャンプ)|(技|トリック|ジャンプ)が?(決ま|きま|成功し)った?た?(所|ところ|場面|シーン|瞬間)?)"
        let last = "(最後|ラスト|締め)"
        let filler = #"もっと(?=\s*(っぽ|風|みたい|らし))|(?<![a-z])more (like|of)(?![a-z])|(m[aá]s|mais) (como|estilo|tipo)|っぽ[くい]|風(?!景)|みたい|ような|ように|らし[くい]"#
            + #"|(テンポ|リズム|ノリ)(よく|良く|のいい|の良い|を?(早|速|はや)く)?|(スピード|疾走|ストリート)感?(のある|を?出して)?|勢い(よく|のある)?|激し[いくめ]+"#
            + "|(さくさく|サクサク|どんどん|次々|ゆったり|ゆっくり|よく)と?"
            + "|(短|長|早|速)(め|く)|(曲|音楽|ビート|リズム|bgm)に(合わ|あわ)せ|[0-9.]+(秒|分)(半|間)?(くらい|ぐらい|ほど|以内)?"
            + "|(かっこ|カッコ|格好)(よく|良く|いい|良い|よい)|(いい|良い)感じ|おしゃれ|オシャレ|迫力(のある|を?出して)?|(エフェクト|効果|加工)(?!音)"
            + "|動画|映像|ビデオ|ムービー|作品|クリップ|素材|場面|シーン|ところ|とこ|所|瞬間|様子|風景|姿|感じ|雰囲気|スタイル|作り方|編集|1日|一日|今日|昨日|日"
            + "|全部|ぜんぶ|すべて|全て|たくさん|いっぱい|いろいろ|色々|続けて|連続|など|とか"
            + "|カット|まとめ|つな[いげぎぐ]|繋[いげぎぐ]|集め|あつめ|並べ|ならべ|入れ|いれ|見せ|みせ|見る|みる|出し|使[っい]|つかっ|作[っりる]|つく[っりる]|仕上げ|撮[っり]|かけ"
            + "|(友だち|友達|仲間|みんな)と|(公園|パーク|広場|街|ゲレンデ|雪山|山)で"
            + "|お願い|おねがい|ください|下さい|ほしい|欲しい|したい|した|して|する|い[るた]|たい|ます|です|って|から|まで"
            + #"|[のをにがはもでとやへなよねさかただてし、。・…~!?\s]"#
        for pattern in [gathered, best + "[をはが]?" + last + "[にで]?|" + last + "[には]*" + best, names, deeds, filler] {
            rest = rest.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return rest.split { !$0.isLetter && $0 != "'" }.allSatisfy { boardFiller.contains(String($0)) }
    }

    /// 英語・スペイン語・ポルトガル語の、分かる言葉
    private static let boardFiller = Set((
        "skate skater skaters skating trick tricks jump jumps bail bails fall falls fail fails attempt attempts land landing landings ride rides riding run runs"
        + " session practice practicing style like look a an the my our all of and with to in on for from it this that these me us i we want make turn cut put keep"
        + " show use add include join string link stitch together edit video videos clip clips movie film montage short fast fastpaced quick cool nice good tight snappy"
        + " punchy upbeat music beat second seconds sec minute minutes min long please day today one after another lots into as effect effects street"
        + " truco trucos salto saltos caída caídas caida caidas manobra manobras tombo tombos el la los las o os as un una um uma y e de del do da dos das mi mis meu"
        + " minha meus minhas todo todos toda todas con com en em por para que quiero quero haz faz hazme faça une junta muestra mostra usa incluye inclui vídeo"
        + " montaje montagem estilo como tipo rápido rapido ritmo corto curto segundos minuto minutos favor").split(separator: " ").map(String.init))

    /// 優先して選んでほしい、映っているもの(「料理を多めに」「猫を中心に」)。端末の中で見分けられるものだけ
    static func subject(in raw: String) -> AutoEditSubject? {
        let text = asked(raw).precomposedStringWithCompatibilityMapping.lowercased()
        guard found(text, #"多め|多く|たくさん|いっぱい|中心|メイン|優先|主役|もっと.{0,14}(出し|入れ|いれ|見せ|映し|写し|使っ|ほしい|欲しい|見たい)|増やし|\b(more|mostly|focus|lots)\b|\bmás\b|sobre todo|\bmais\b|principalmente"#)
                || found(text, #"(料理|グルメ|食べ歩き|スイーツ|犬|猫|ねこ|いぬ|わんこ|にゃんこ|ペット|動物|景色|風景|絶景)の?(動画|vlog|ブイログ|ビデオ|ムービー|映像)"#) else {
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
        let text = asked(raw).precomposedStringWithCompatibilityMapping.lowercased()
            // 「曲が静かなので変えて」は、静かな曲の頼みではない
            .replacingOccurrences(of: "(曲|bgm|音楽)が(?![^、。]{0,10}(いい|良|よい|好き|ほし|欲し|たい))[^、。]{1,10}?(から|ので|んで|けど)", with: "曲", options: .regularExpression)
        // 「画面を明るく」は、曲のことではない
        guard !found(text, "画面|映像を|画質|色を|顔を") else { return nil }
        let words: [(BGMMood, String)] = [
            (.classical, #"クラシック(音楽|っぽ|の?曲|に|で|が|$)|\bclassical\b|música (clásica|clássica)"#),
            (.dance, #"ダンス(ミュージック|っぽい?曲|の?曲)|クラブ(ミュージック|っぽ)|(?<![a-z])edm(?![a-z])|\bdance music\b"#),
            (.horror, #"ホラー(っぽ|風|に|で|な|$)|(怖い|こわい|不気味な)(感じ|雰囲気|曲|bgm|音楽)|\b(scary|horror|spooky) (music|song|vibe)\b|música de (terror|miedo)"#),
            (.mysterious, #"ミステリアス|(不思議な|神秘的な)(感じ|雰囲気|曲|bgm|音楽)|\bmysterious\b|misterios[oa]"#),
            (.tense, #"緊張感|緊迫|スリル|\b(tense|suspenseful)\b"#),
            (.cute, #"かわいい|かわいく|可愛い|可愛く|\b(cute|tiern[oa]|fof[oa])\b"#),
            (.stylish, #"おしゃれ|オシャレ|お洒落|スタイリッシュ|かっこいい|かっこよく|カッコいい|カッコよく|クール|上品|高級感|大人っぽ|シック|洗練|\b(stylish|cool|elegante?|estilos[oa])\b"#),
            (.emotional, #"悲し|暗(い|めの)(曲|bgm|音楽)|感動|エモ|泣ける|切ない|切なく|しんみり|ドラマチック|\b(emotional|touching|dramatic|emotiv[oa]|emocionante)\b"#),
            (.calm, #"(曲|bgm|音楽)のテンポ(を|が|は)?(もっと|もう少し|少し|ちょっと)?(下げ|さげ|落と|遅く|ゆっくり|速い|早い|速すぎ|早すぎ)"#),
            (.energetic, #"(曲|bgm|音楽)のテンポ(を|が|は)?(もっと|もう少し|少し|ちょっと)?(上げ|あげ|速く|早く|遅い|おそい|遅すぎ)|\bmore energy\b|元気|派手|豪華|迫力|盛り上げ|ノリノリ|ノリのいい|ノリの良い|テンション|激しい|激しく|熱い|アツい|疾走感|パワフル|盛り上がる(曲|感じ)|\b(energetic|upbeat|epic|enérgic[oa]|animad[oa])\b"#),
            (.calm, #"落ち着|静かな|癒|穏やか|おだやか|しっとり|ほのぼの|のんびり|まったり|ゆるい|ゆるく|ゆるっと|チル|\b(calm|relaxing|chill|tranquil[oa]|calm[oa]|suave)\b"#),
            (.bright, #"明るい|明るく(?!な[いかっ])|楽しい|楽しく(?!な[いかっ])|楽しげ|楽しそう|ポップ|爽やか|さわやか|にぎやか|賑やか|ワクワク|わくわく|\b(bright|happy|cheerful|fun|alegre|feliz|divertid[oa])\b"#),
        ]
        return words.first { found(text, $0.1) }?.0
    }

    /// 「30秒で明るい曲にして」のように、ほかの頼みと一緒に、別の曲を頼んでいるか
    static func wantsOtherSong(_ raw: String) -> Bool {
        parts(raw).contains { part in
            let wish = withoutTitle(part)
            return refusal(in: part) == nil && musicMood(wish) != nil && found(wish, songWords) && !explicitlyRemovesMusic(wish)
        }
    }

    // MARK: 見分けに使う言葉

    static func found(_ text: String, _ pattern: String) -> Bool {
        matches(text, WordRule.made(pattern, ignoresCase: true))
    }

    private static let aiWords = #"^(ai|gpt|chatgpt|エーアイ|アストラ)(で|に|を使って)|\s*\b(with|using|by) ai\b|\buse ai( to)?\b|\s*\bcon (la )?ia\b|\s*\bcom (a )?ia\b"#

    private static let songWords = #"曲|bgm|音楽|\b(music|songs?|soundtrack|música|canción|trilha)\b"#

    /// 曲の注文。選べるのは雰囲気だけなので、musicMood で読めないもの(「ジャズにして」)は、編集画面で選んでもらう
    private static let songRequest = #"(?<![作編])(曲|bgm|音楽)(を|に|で|が|は|も|$)"#
        + #"|(ジャズ|ロック|ヒップホップ|ピアノ|ギター|洋楽|邦楽|ボカロ|レゲエ|ローファイ|lo-?fi)(っぽ|風|系|調|に(して|変|$)|で$|がいい|が良い)"#
        + #"|\b(with|use|add|put|some|play|want|like)\b.*\b(music|songs?|soundtrack)\b|\b(music|songs?|soundtrack)$"#
        + #"|\b(con|com|pon|usa|use|coloca|quiero|quero)\b.*\b(música|canción|trilha)\b|\b(música|canción|trilha)$"#

    /// 会話ではできない編集(編集画面でできる)
    private static let notHere = hiddenFaces + #"|(暗|明る)い(所|ところ|とこ|場面|シーン|部分|クリップ)(だけ)?(を|は)?(もっと|もう少し|少し)?(明る|暗)く|顔を(アップ|大き|拡大)|(色|色味|明るさ|音量|大きさ|向き|形)(を|は)?(元|もと|前)(に|の)|\b(better|higher|improve|increase)\b.*\b(quality|resolution)\b"# + #"|(ナンバー|車番|名札|住所|表札|個人情報|電話番号)[^、。]{0,8}(隠|消|見えない|伏せ)"#
        + #"|画質|解像度|(?<![a-z0-9])4k(?![a-z0-9])|カラーに|(風|風切り|周り|まわり|周囲|車|電車|環境|生活|背景|後ろ)の?(切り)?音(を|が|は|も)|音(声)?(が|は|の|と)?(映像と|動画と|口と)?(ずれ|ズレ)|口と(音|声)"#
        + #"|(字幕|テロップ|キャプション)(が|を|は|の)(?![^、。]{0,6}(付|つけ|入|いれ|あり))[^、。]{0,6}(長|短|早|速|遅|読め|はみ|改行|切れ|消える|出ない)"#
        + #"|\b(change|move|fix|edit|restyle)( the| my)? (captions?|subtitles?)\b|\b(bigger|larger|smaller|different)( \w+)? (captions?|subtitles?)\b"#
        + #"|\b(captions?|subtitles?)( are| is| look)?( too| a bit)? (bigger|larger|smaller|big|small|wrong|late|early|off|hard to read|unreadable)\b|\b(caption|subtitle) (colou?r|size|position|font|style)\b"#
        + #"|\b(subtítulos|legendas)( más| mais)? (grandes?|pequeñ[oa]s|pequenas|maiores|menores)\b|\b(cambia|mueve|corrige|muda|move|corrija)( los| as)? (subtítulos|legendas)\b"#
        + #"|モザイク|ぼかし|スロー(モーション|に|$)|早送り|早回し|倍速|倍の速さ|(スピード|速度|速さ)[^、。]{0,6}倍|再生(速度|スピード)|\b[0-9.]+ ?x\b|\b(double|half)[- ]speed\b|\b(velocidad doble|doble velocidad|velocidade dobrada|dobro da velocidade)\b|彩度|コントラスト|逆再生|タイムラプス|音量|ボリューム|読み上げ|ナレーション|翻訳|効果音|エフェクト"#
        + #"|ズーム|キラキラ|手(ブレ|ぶれ|振れ)|画面分割|ワイプ|切り抜き(?!動画|ビデオ)|合成|グリーンバック|背景を|フォント|フェード|反転|回転(?!寿司|ずし)|ノイズ|雑音|(?<!プ)ロゴ|透かし|顔を(明る|きれい|綺麗|キレイ|白|小さ)|美肌|小顔|肌を|写真を(入れ|追加|足)|画面を|明るさ"#
        + #"|正方形|(縦|横)(向き|長)|(縦|横)に(して|する|変)|鮮やかに|白黒|モノクロ|セピア|レトロ|ビンテージ|ヴィンテージ|フィルターを|暖色|寒色|(赤|青|黄色|緑|ピンク|紫|オレンジ)(っぽ|色に)"#
        + #"|色を(変え(?!ない)|変更|替え|つけ|付け)|(色|色味)(を|は|が)?(もっと|もう少し|少し|ちょっと)?(鮮やか|濃|薄|明る|暗)"#
        + #"|(音|音楽|曲|bgm|声)(の音)?(を|は|が)?(もっと|もう少し|少し|ちょっと)?(大き|小さ|下げ|上げ|うるさ)|文字を|テキストを|スタンプ|ステッカー|絵文字|サムネ|表紙|カバー(画像|写真|を作)"#
        + #"|(字幕|テロップ|キャプション)[^、。]*(直|修正|間違|ずれ|ズレ|変え|変更|大き|小さ|色|位置|見にく|見づら|読みにく|多|かわい|可愛|おしゃれ|オシャレ|かっこ|カッコ|目立|派手|デザイン|倍|(上|下|左|右|真ん中|中央)(に|へ))|(字幕|テロップ|キャプション)(の数)?(を|は|が|も)?(もっと|もう少し|少し|ちょっと)?(減ら|増や)"#
        + #"|(英語|中国語|韓国語|スペイン語|ポルトガル語)(の)?(字幕|テロップ)"#
        + #"|\b(mosaic|blur|slow motion|slow-mo|fast forward|reverse|volume|voice-?over|narration|translate|sound effects?|split screen|green screen|background|fade|rotate|flip|logo|watermark|font)\b"#
        + #"|\b(mosaico|desenfo\w+|desfo\w+|cámara lenta|câmera lenta|volumen|voz en off|narración|narração|traduc\w+|traduz\w*|efectos? de sonido|efeitos? sonoros?|pantalla dividida|tela dividida|fondo|fundo)\b"#

    private static let pointer = #"^(ここ(?!最近|数|[0-9一二三四五])|そこ(?!そこ)|あそこ|(この|その|あの|今の)(場面|シーン|部分|所|ところ|辺|へん|あたり))"#

    /// 何秒かが書いていない所(「最初」「最後の場面」「2番目のクリップ」「1分20秒の所」)
    private static let vaguePlaces = #"(一番)?(最初|冒頭|はじめ|初め|始め|頭|出だし|オープニング|最後|終わり|おわり|ラスト|末尾|エンディング|真ん中|途中|前半|後半|前置き|前フリ|前ふり|前振り)(の(所|ところ|とこ|部分|場面|シーン|方|ほう|辺|へん|あたり|クリップ|カット|動画))?"#
        + #"|([0-9]+|[一二三四五六七八九十]+)(番目|つ目|個目|本目|枚目|シーン目|カット目)(の(所|ところ|部分|場面|シーン|クリップ|カット|動画|写真))?"#
        + #"|([0-9]+分([0-9]+秒)?|[0-9]+秒|[0-9]{1,2}:[0-5][0-9])(目|くらい|ぐらい|あたり|ごろ|頃)*の?(所|ところ|とこ|場面|シーン|部分|あたり|辺|へん)"#

    /// どこのことか、文だけでは分からない(「ここを切って」「最初を切って」)
    private static let somewhere = pointer + #"(だけ)?(を|は|が|も|の|いらない|要らない|切|カット|消|残|長|短|$)"#
        + "|^(" + vaguePlaces + ")" + #"(だけ)?(を|は|が|も)?(全部|もっと|もう少し|もうちょっと|少し|ちょっと)?(いらない|要らない|不要|切(?!れ|り替)|カット|消|削|短く|長い|長すぎ|長過ぎ)"#
        + #"|^(cut|trim|remove|shorten|delete)( off| out)?( the| my)? (start|beginning|intro|opening|middle|ending|end|outro|(first|last) (part|scene|clip))$"#
        + #"|^(don.?t|do not|never) (cut|trim|remove|shorten|delete)( off| out)?( the| my)? (start|beginning|intro|opening|middle|ending|end|outro)$"#
        + #"|^(no|não|nao) (cortes?|quites?|recortes?|tires?|remova)( el| la| o| a)? (principio|inicio|comienzo|final|intro|início|começo|fim)$"#
        + #"|^(corta|quita|recorta|corte|tire|remova)( el| la| o| a)? (principio|inicio|comienzo|final|intro|início|começo|fim)$"#
        + #"|^(this|that) (part|scene|bit|moment)\b|^(cut|remove|delete|trim) (this|that|it|here)( part| scene| bit)?$|^(corta|quita|elimina|corte|tire|remova) (esto|esta parte|isto|isso|aqu[ií])\b"#

    /// 「最初の5秒に字幕を入れて」「10秒から15秒は曲なしで」のような、動画の一部だけの字幕・曲・音の頼みか。
    /// 会話ではできないので、全部に付けたり、全部から外したりしない(編集画面でしてもらう)
    static func isForPart(_ part: String) -> Bool {
        if isPaceOfPart(part) { return true }
        let text = withoutTitle(part).lowercased()
        return found(text, partOfMovie)
            && found(text, captionWords + "|" + songWords + #"|(?<![録発])音(?!読)|声(を|は|が)|\b(mute|sound|audio|volume|volumen|silencia|sonido|áudio|som)\b"#)
    }

    /// 「後半はテンポよく」「最初の10秒だけゆっくり」。全部のテンポを変えない(「1分から3分くらいでテンポよく」は、長さとテンポ)
    private static func isPaceOfPart(_ part: String) -> Bool {
        let text = withoutTitle(part).lowercased()
        // 「技をゆっくり見せて30秒にして」は、長さも読む
        if found(text, slowTrick), !found(text, #"[0-9]\s*(秒|分)"#) { return true }
        return found(text, pacePlace) && found(text, #"テンポ|サクサク|さくさく|ゆっくり|じっくり|\b(faster|slower|snappier|pace|slow down|speed up|más (rápid[oa]|lent[oa])|mais (rápid[oa]|lent[oa]))\b"#)
            && !found(text, captionWords + "|" + songWords)
    }
    /// 「着地をゆっくり見せて」「技をもっとゆっくり」
    private static let slowTrick = #"(技|着地|ジャンプ|トリック|オーリー|フリップ|グラブ|スピン|リプレイ|(転|こ)(ん|け|ぶ)[^、。]{0,4}(所|ところ|とこ|シーン|場面)|決まった(所|ところ|とこ|シーン|場面|瞬間))"#
        + #"(の(所|ところ|とこ|シーン|場面|瞬間))?(を|は|だけ|も|で)*(もっと|もう少し|もうちょっと|ちょっと|少し)?(ゆっくり|じっくり)"#
    private static let pacePlace = #"(前半|後半)(の|は|だけ|から|も)"#
        + #"|((最初|冒頭|はじめ|初め|始め|最後|ラスト|終わり)の?\s*([0-9]+分)?([0-9]+秒|[0-9]+分)|([0-9]+分([0-9]+秒)?|[0-9]+秒)\s*(以降|以後|から(後|最後)))(は|だけ|から)"#
        + #"|\b(first|second|last|primera|segunda|última|primeira) (half|mitad|metade)\b"#

    private static func withoutPartWishes(_ raw: String) -> String {
        let all = parts(raw)
        let rest = all.filter { !isForPart($0) }
        return rest.count == all.count ? raw : rest.joined(separator: "\n")
    }

    /// 「最初の5秒」「10秒から15秒」「1分以降」「後半」のような、動画の一部
    private static let partOfMovie = #"(最初|冒頭|はじめ|初め|始め|頭|最後|ラスト|終わり|おわり)(の|から)?\s*([0-9]+分)?([0-9]+秒|[0-9]+分)(?!の(動画|ショート|リール))"#
        + #"|([0-9]+分([0-9]+秒)?|[0-9]+秒?|[0-9]{1,2}:[0-5][0-9])\s*(から|〜|~|-)\s*([0-9]+分([0-9]+秒)?|[0-9]+秒|[0-9]{1,2}:[0-5][0-9])"#
        + #"|([0-9]+分([0-9]+秒)?|[0-9]+秒|[0-9]{1,2}:[0-5][0-9])\s*(以降|以後|以前|より(も)?(前|まえ|手前|後|あと|うしろ|先)|(から|〜|~|-)\s*(最後|ラスト|終わり|おわり|後|あと|先))"#
        + #"|(前半|後半)(の|は|だけ|に|から|も)"#
        + #"|\b(first|last|primeros|últimos|primeiros) [0-9]+ ?(s|secs?|seconds?|mins?|minutes?|segundos?|minutos?)\b"#
        + #"|\b(from|between|de|entre) [0-9:]+ ?(s|secs?|seconds?|segundos?)? ?(to|and|a|y|e) [0-9:]+"#
        + #"|\b(after|before|past|después de|despues de|depois de|antes de) ([0-9]+ ?(s|secs?|seconds?|mins?|minutes?|segundos?|minutos?)|[0-9]{1,2}:[0-5][0-9])\b"#
        + #"|\b(first|second|last|primera|segunda|última|primeira) (half|mitad|metade)\b"#

    /// 英語・スペイン語・ポルトガル語の、動画の中の一点(「remove the cough at 0:45」「the part between 10 and 20 seconds is boring」)
    private static let latinMoment = #"\b(at|around|near|en|em|no|na|aos?|às|a los?|from|since|desde)( the| el| la)? ?(minute |minuto |second |segundo )?[0-9]{1,2}:[0-5][0-9]\b"#
        + #"|\b(at|en|em|aos?|a los)( the| el| la)? [0-9]+ ?(s|secs?|seconds?|segundos?|mins?|minutes?|minutos?)\b|\b[0-9]+ ?(s|secs?|seconds?|segundos?) in\b"#
        + #"|\b(parts?|bits?|scenes?|sections?|partes?|trozos?|cenas?|trechos?)\b.{0,12}\b(between|from|entre|del?) [0-9]"#

    /// 「0:45に変な音がする」「45秒から音がずれてる」のような、動画の中の一点のことか
    static func namesMoment(_ text: String) -> Bool {
        if isLatin(text) { return found(text, latinMoment) && parseDuration(text) == nil }
        // 「30秒まで切って」は、最初の 30 秒を切るのか、30 秒に縮めるのか分からない
        if found(text, #"^(最後の|ラスト|残り)?([0-9]+分([0-9]+秒|半)?|[0-9]+秒|[0-9]{1,2}:[0-5][0-9])\s*まで\s*(切(?!り?[替詰])|カット|削|消)"#) { return true }
        guard let time = text.range(of: #"^([0-9]+分([0-9]+秒)?|[0-9]+秒|[0-9]{1,2}:[0-5][0-9])\s*(目)?"#, options: .regularExpression) else { return false }
        let after = String(text[time.upperBound...])
        // 「10秒に1回切り替えて」は、時刻のことではない
        guard !found(after, #"^に\s*([0-9一二三]+|何)(回|度)"#) else { return false }
        return found(after, momentAfter) || found(after, #"^(くらい|ぐらい|あたり|辺り|頃|ごろ)?(から|の時|のとき)[^、。\n]{0,16}(ずれ|ズレ|消え|切れ|途切|おかし|止ま|飛ん|乱れ|聞こえ|うるさ|変(?![えわ更]))"#)
    }

    /// 手ぶれ・ピンぼけ・暗すぎる所
    private static let shakyPlaces = #"(手?(ぶれ|ブレ|振れ)(て|た|の|し)|真っ暗|暗い|暗すぎ|ピンボケ|ピンぼけ|ボケ(て|た)|ぼけ(て|た)|ピントが)[^、。]{0,8}(所|ところ|とこ|部分|場面|シーン)|\b(blurry|shaky|out of focus) (parts?|bits?|scenes?|moments?|shots?|footage)\b"#

    /// つまらない・要らない所(切るのは、いつもしていること)
    static let dullPlaces = #"(無駄|ムダ|むだ)(が|を|な|は)?(多|ない|なく|省|切|カット|削)|(いらない|要らない|不要な|無駄な|ムダな|むだな|余計な|余分な|つまらない|つまんない|退屈な|だるい|長い|冗長な|(だらだら|ダラダラ|間延び)(した|して(い)?る))(所|ところ|とこ|部分|場面|シーン|もの)"#
        + #"|\b(boring|dull|unnecessary|useless|slow|dead|empty) (parts?|bits?|scenes?|moments?|shots?|footage|stuff)\b|\bpartes? (aburridas?|innecesarias?|chatas?|desnecessárias?|entediantes?)\b"#

    /// 「〜の所」のような、場面を指す言葉
    private static let sceneNouns = #"所|ところ|とこ(?!と)|場面|シーン|部分|瞬間|\b(parts?|scenes?|moments?|shots?|where|when|partes?|escenas?|momentos?|donde|cuando|cenas?|trechos?|onde|quando)\b"#

    /// 場面を指す言葉が入っていても、中身を見なくてもできること
    private static let knownPlaces = #"見どころ|見所|(いい|良い|面白い|おもしろい|楽しい|大事な|大切な|重要な|印象的な|盛り上が(る|った|っている))(所|ところ|場面|シーン|部分)|(笑顔|顔)(の|が((映|写|出)って(い)?る|(出て|見えて)(い)?る|見える))(所|ところ|とこ|場面|シーン|部分)|(話し|話を?し|しゃべっ|喋っ)て(い)?る(所|ところ|とこ|場面|シーン|部分)|(トーク|会話)の(所|ところ|場面|シーン|部分)|場所"#
        + #"|\b(best|top) (parts?|scenes?|moments?|shots?)\b|\bhighlights?\b|\b(mejores|melhores) (momentos|partes|escenas|cenas)\b"#
        + #"|\b(talking|speaking) (parts?|bits?|scenes?|moments?)\b|\b(parts?|scenes?|moments?|shots?) with (faces|talking)\b"#
        + #"|\b(partes|momentos|escenas|cenas) (hablando|habladas|falando|faladas|con rostros|com rostos)\b"#

    private static let captionWords = #"字幕|テロップ|キャプション|文字起こし|\b(subtitles?|captions?|subtítulos?|legendas?)\b"#

    /// 字幕はいらない、という言い方(「字幕あり、BGMなし」の「なし」は、字幕のことではない)
    private static let noCaptions = #"(字幕|テロップ|キャプション|文字起こし)((?!あり|有り|付け(?!ない)|つけ(?!ない)|入れ(?!ない)|いれ(?!ない)|bgm|曲|音楽|タイトル|題名)[^、。\n]){0,10}"#
        + #"(なし|無し|邪魔|じゃま|いらない|要らない|不要|付けない|つけない|入れない|消|外し|取って|なくし|オフ|やめ)"#
        + #"|\b(no|without|remove|delete|hide|sin|sem|quita\w*|elimina\w*|tir[ae]\w*|remov\w*)\b((?!\b(with|con|com|add|and|y|e|but|pero|mas)\b)[^,.\n]){0,20}\b(subtitles?|captions?|subtítulos?|legendas?)\b"#

    /// 字幕を付けてほしいか。字幕のことを言っていなければ nil
    private static func captionWish(_ text: String) -> Bool? {
        guard found(text, captionWords) else { return nil }
        if found(text, noCaptions) { return false }
        if found(text, #"付け|つけ|入れ|いれ|追加|ほしい|欲しい|あり|作っ|\b(add|with|put|con|com|pon|poner|añad\w*|agreg\w*|coloc\w*|adicion\w*)\b"#) { return true }
        return found(text, sceneNouns) ? nil : true
    }

    /// 中身を見ないと選べない場面の名前(「笑っている所を多めに」→「笑っている所」)。場面のことでなければ nil
    private static func sceneName(_ part: String) -> String? {
        let text = part.replacingOccurrences(of: knownPlaces + "|(場面|シーン)(の)?(切り?替え|転換)", with: "", options: [.regularExpression, .caseInsensitive])
        guard let range = text.range(of: sceneNouns, options: [.regularExpression, .caseInsensitive]) else { return nil }
        // 日本語は「〜の所」まで。英語などは語順が違うので、頼みをそのまま出す
        return isLatin(part) ? shortName(part) : shortName(String(text[..<range.upperBound]))
    }

    /// 「くしゃみを切って」「転んだのを残して」の、切る・残すもの
    private static func cutTarget(_ part: String) -> String? {
        if isLatin(part) {
            // 「keep it under 1 minute」は、場面のことではない
            return found(part, #"\b(keep(?! (it|this|the video)\b)|remove|skip|drop|delete|quita|elimina|corta|conserva|remova|tire|mantenha|corte)\b"#)
                && !isGeneric(part) ? shortName(part) : nil
        }
        guard let range = part.range(of: #"(を|は|だけ(は|を)?)(全部|すべて|必ず|絶対(に)?|絶対)?(切|カット|消|削|抜|除|省|残)"#, options: .regularExpression) else { return nil }
        let target = String(part[..<range.lowerBound])
        if part[range].hasPrefix("だけ"), found(target, "[0-9]|" + methodWords) || found(target, knownPlaces) { return nil }
        // 「弟は残して」「犬を切って」の 1 文字は、助詞ではない
        return isGeneric(target) && !found(target, "^(?![他次前後今何頭端])[一-龥]$") ? nil : shortName(target)
    }

    static func isLatin(_ text: String) -> Bool {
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

    /// 何の動画かを言っているだけか(「ツーリング動画」「釣りの動画を作って」)。「笑っている動画」のような、中身の頼みは含めない
    private static func isDescription(_ part: String) -> Bool {
        let text = AutoEditChat.plain(part)
        if isLatin(part) {
            let made = #"^(make |create |haz |hazme |faça |faz )?(a |an |my |the |un |una |mi |um |uma |meu )?"#
            return found(text, made + #"[\w' ]{1,24} (video|vlog|movie|film|reel|montage|recap)$"#)
                || found(text, made + #"(vídeo|video|vlog|película|filme|resumen|resumo) (de|del|do|da|para)( la| el| mi| meu| minha)? [\w' ]{1,30}$"#)
        }
        // 「ゲーム実況をまとめて」「授業の動画を要約して」
        if found(text, #"^[^をがはで]{1,16}(?<![るたいうなだ])を?(まとめ|つなげ|つない|つなぎ|繋げ|繋い|編集|要約|(一|1|ひと)つの?(動画|ムービー)?に|一本に|1本に|(動画|ムービー|作品)に)(て|たい|し(て|たい)?|した|する|ること)?$"#) { return true }
        return found(text, #"^[^をがはで]{1,14}(?<![るたいう])(動画|ムービー|ビデオ|vlog|ブイログ|記録|リール|映像)(を|に|で|っぽく|風に|みたいに)?(作って?|つくって?|(作り|つくり|し)たい|まとめ(て|たい)?|編集(したい)?)?$"#)
    }

    /// 撮ったものや出来事を書いただけか(「ピアノの発表会」「富士山に登った」)。編集の頼みではないので、そのまま作る
    private static func isTopic(_ part: String) -> Bool {
        if isLatin(part) { return part.range(of: "^[A-Z0-9]{2,8}$", options: .regularExpression) != nil }
        guard !found(part, #"なし|無し|不要|禁止|以外|削除|追加|修正|変更|調整|補正|強調|加工|差し替え|入れ替え|並べ替え|並び替え|順|もっと|少し|ちょっと|だけ|のみ"#) else { return false }
        return found(part, #"^[^をがはでに]{1,16}[\p{Han}\p{Katakana}ーり]$"#)
            || found(part, #"(った|んだ|いた|した|きた|来た|べた|見た|みた|えた|けた|めた|れた)(とき|時|日|やつ|もの)?(の)?(動画|ムービー|ビデオ|映像|記録|思い出)?(です|だよ|よ)?$"#)
    }

    /// 長いものから順に消す(「お願いします」より先に「します」を消すと「お願い」が残るため)
    private static let plainWords: [String] = plainWordList.sorted { $0.count > $1.count }
    private static let plainWordList: [String] = [
        "なんでもいい", "何でもいい", "どれでもいい", "なんでも", "何でも", "好きなように", "好きに", "つなげるだけ", "つなぐだけ", "並べるだけ", "くっつけるだけ",
        "instagram", "tiktok", "ティックトック", "スマホ", "携帯", "iphone", "ストーリーズ", "facebook", "twitter", "とりあえず", "作ってみて", "やってみて",
        "おまかせ", "お任せ", "任せて", "まかせて", "任せる", "まかせる", "頼んで", "たのんで", "頼む", "いい感じ", "良い感じ", "いいかんじ", "よい感じ", "かっこいい", "かっこよく", "カッコいい", "カッコよく", "格好いい", "格好よく", "格好良く",
        "おしゃれ", "オシャレ", "お洒落", "かわいい", "かわいく", "可愛い", "可愛く", "見やすい", "見やすく", "わかりやすい", "わかりやすく", "分かりやすい", "分かりやすく",
        "楽しい", "楽しく", "面白い", "面白く", "おもしろい", "おもしろく", "きれい", "キレイ", "綺麗", "すてき", "素敵", "最高", "センス", "プロ", "今どき", "今っぽく",
        "流行り", "流行", "バズる", "バズり", "シンプル", "自然", "普通", "ふつう", "適当", "自由", "自動", "短く", "短め", "長く", "長め",
        "お願いします", "お願い", "おねがい", "お願いね", "ください", "下さい", "ほしいです", "ほしい", "欲しい", "見どころ", "見所", "いいところ", "いい所", "良いところ", "良い所",
        "ハイライト", "ベスト", "まとめて", "まとめ", "つなげて", "つないで", "繋げて", "繋いで", "組み立てて", "組み立て", "1本に", "一本に", "1本の", "一本の", "仕上げて", "仕上げ", "編集", "カット", "動画", "映像", "ムービー", "ビデオ", "作品", "クリップ", "素材",
        "インスタ", "youtube", "ユーチューブ", "sns", "投稿", "上げる", "あげる", "載せる", "のせる", "上げたい", "あげたい", "載せたい", "のせたい", "したい", "アップする", "アップ", "撮った", "とった", "撮影した", "昨日", "今日", "先週", "この前",
        "笑える", "全体的", "全体", "全部", "もう少し", "もっと", "少し", "ちょっと", "とにかく", "なんか", "それっぽく", "っぽく",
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
        "whatever", "think", "surprise", "anything", "up", "choose", "decide", "don", "t", "not", "try", "again", "bad", "wrong", "another", "different", "version", "something", "else",
        "gusta", "otra", "otro", "vez", "mal", "feo", "fea", "diferente", "distinto", "prueba", "intenta", "não", "nao", "gostei", "gosto", "novo", "outra", "outro", "ruim", "feio", "tente", "tenta",
    ]
}

/// 言葉の決まり。長いものは作るのに時間がかかるので、一度作ったら取っておく(1 つの文を読むのに、同じ決まりを何度も使う)
enum WordRule {
    private static let kept: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 3000
        return cache
    }()

    static func made(_ pattern: String, ignoresCase: Bool) -> NSRegularExpression? {
        let key = NSString(string: (ignoresCase ? "i:" : "c:") + pattern)
        if let rule = kept.object(forKey: key) { return rule }
        guard let rule = try? NSRegularExpression(pattern: pattern, options: ignoresCase ? [.caseInsensitive] : []) else { return nil }
        kept.setObject(rule, forKey: key)
        return rule
    }
}
