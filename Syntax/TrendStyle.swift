import Foundation

// =====================================================================
// 流行りの作り方(おまかせ編集の「流行りの作り方」で選ぶ)。
//   カットの長さ・並べ方・曲の雰囲気・色・字幕・音を、界隈(同じ好みの人の集まり)ごとの見せ方にまとめて合わせる。
//   特定の人の動画・曲・フォントはまねしない。数値は目安で、依頼の文で言われたこと(長さ・テンポ・BGM なし など)を先にする。
//   選んだものを組み立てに渡すのは AutoEditSheetView、色・字幕・音・最初の文字の仕上げは TrendFinisher、画面は TrendStyleViews
// =====================================================================

enum TrendStyle: String, CaseIterable, Identifiable {
    case miniVlog, outing, cafe, poko, pets, skate, snow

    var id: String { rawValue }

    /// 保存した記録から。知らない名前(新しい版で増えた作り方)は「選んでいない」として読む
    init?(stored: String?) {
        guard let value = stored.flatMap({ TrendStyle(rawValue: $0) }) else { return nil }
        self = value
    }

    var name: String {
        switch self {
        case .miniVlog: return String(localized: "ミニVlog")
        case .outing: return String(localized: "旅行・おでかけ")
        case .cafe: return String(localized: "グルメ・カフェ")
        case .poko: return String(localized: "ぽこぽこ")
        case .pets: return String(localized: "ペットの日常")
        case .skate: return String(localized: "スケボー")
        case .snow: return String(localized: "スノボ")
        }
    }

    /// カードの一言
    var tagline: String {
        switch self {
        case .miniVlog: return String(localized: "短い場面をぽんぽんつなぐ")
        case .outing: return String(localized: "いちばんの景色から始まる")
        case .cafe: return String(localized: "おいしそうな場面から始まる")
        case .poko: return String(localized: "泡の音と、ぷっくりした文字")
        case .pets: return String(localized: "しぐさをゆっくり見せる")
        case .skate: return String(localized: "失敗もつないで、最後にいちばんの技")
        case .snow: return String(localized: "1日の滑りを、最後のジャンプまで")
        }
    }

    /// 「最初に出す文字」の例
    var titleExample: String {
        switch self {
        case .miniVlog: return String(localized: "例: 休日の過ごし方")
        case .outing: return String(localized: "例: 海まで行ってきた")
        case .cafe: return String(localized: "例: いちごのパフェ")
        case .poko: return String(localized: "例: 今日のおやつ")
        case .pets: return String(localized: "例: おひるね中")
        case .skate: return String(localized: "例: 夜のパーク")
        case .snow: return String(localized: "例: 初すべり")
        }
    }

    /// 「中身を見て編集」で AI に渡す一言(依頼の文のあとに足す)
    var instruction: String {
        switch self {
        case .miniVlog:
            return String(localized: "作り方: 短い場面をテンポよくつなぐミニVlog。1カットは1〜2秒くらい。長い前置きは使わず、似た場面は1つにまとめてください。")
        case .outing:
            return String(localized: "作り方: 旅行・おでかけの動画。いちばん景色のきれいな場面から始め、あとは撮った順に。1カットは2秒くらい。")
        case .cafe:
            return String(localized: "作り方: グルメ・カフェの動画。いちばんおいしそうな料理の場面から始め、料理と食べる場面を多めに。1カットは1〜2秒くらい。")
        case .poko:
            return String(localized: "作り方: やわらかくてかわいい雰囲気の動画。1カットは1〜2秒くらい。暗い場面や激しい場面は少なめにしてください。")
        case .pets:
            return String(localized: "作り方: ペットの日常の動画。しぐさや表情が見える場面を多めに、撮った順に。おもしろいことが起きる直前の間は切らないでください。")
        case .skate:
            return String(localized: "作り方: スケートボードの動画。挑戦を撮った順にテンポよくつなぎ、いちばんの技を最後にしてください。失敗も少し入れます。技は、滑り出しから着地のあとまで切らないでください。")
        case .snow:
            return String(localized: "作り方: スノーボードの動画。1日の滑りを撮った順にテンポよくつなぎ、いちばんのジャンプを最後にしてください。技は、踏み切りの前から着地のあとまで切らないでください。")
        }
    }

    // MARK: - 組み立て

    /// 板に乗って滑る動画。技の始まりから終わりまでを探して並べる
    var board: BoardSport? {
        switch self {
        case .skate: return .skate
        case .snow: return .snow
        default: return nil
        }
    }

    /// 組み立ての元にするスタイル
    var base: AutoEditStyle {
        switch self {
        case .miniVlog, .cafe, .skate, .snow: return .short
        case .outing, .poko: return .vlog
        case .pets: return .family
        }
    }

    var pace: AutoEditPace {
        switch self {
        case .miniVlog, .cafe: return .fast
        case .outing, .poko, .pets, .skate, .snow: return .normal
        }
    }

    private var order: AutoEditStoryOrder {
        switch self {
        case .outing, .cafe: return .hookFirst
        case .miniVlog, .poko, .pets, .skate, .snow: return .chronological
        }
    }

    /// 1 カットの目安の長さ(秒)。テンポを選び直したら、それに合わせて延ばす・縮める
    func shotSeconds(for chosen: AutoEditPace) -> Double {
        let seconds: Double
        switch self {
        case .miniVlog: seconds = 1.2
        case .cafe, .poko: seconds = 1.5
        case .outing: seconds = 2
        case .skate: seconds = 2.2
        case .snow: seconds = 2.6
        case .pets: seconds = 3
        }
        let order: [AutoEditPace] = [.slow, .normal, .fast]
        let steps = (order.firstIndex(of: chosen) ?? 1) - (order.firstIndex(of: pace) ?? 1)
        return seconds * pow(steps > 0 ? 0.7 : 1.4, Double(abs(steps)))
    }

    /// 長さをおまかせにしたときの範囲(秒)
    var lengthRange: ClosedRange<Double> {
        switch self {
        case .miniVlog: return 20...40
        case .outing: return 20...45
        case .cafe: return 15...30
        case .poko: return 25...50
        case .pets: return 10...30
        case .skate: return 20...60
        case .snow: return 20...40
        }
    }

    /// 長さをおまかせにしたときの目安(秒)。素材より長くはしない
    func automaticTarget(footage: Double) -> Double {
        let wanted = min(max(footage * 0.4, lengthRange.lowerBound), lengthRange.upperBound)
        return min((wanted / 5).rounded() * 5, max(footage, 5))
    }

    /// 設定に入れる(依頼の文を読み取る前に入れて、文で言われたことが勝つようにする)
    func applying(to settings: AutoEditSettings) -> AutoEditSettings {
        var result = settings
        result.style = base
        result.styleIsExplicit = true
        result.pace = pace
        result.storyOrder = order
        result.addTransitions = self == .outing
        result.addTitleCard = false
        // 色は、スタイルの色味の代わりに、この作り方の色を付ける(TrendFinisher)
        result.applyLook = true
        result.preferFaces = subject == nil && board == nil
        result.preferSpeech = false
        result.cutLookups = false
        if board != nil {
            // 話していない所(滑っている所)が主役なので、話の整理はしない
            result.cutNonSpeech = false
            result.cutRetakes = false
        }
        return result
    }

    /// 「こだわり設定」で人が変えた所(changes。古い順)は、作り方の値で上書きしない。スタイルだけは、作り方で決まる
    func applying(to settings: AutoEditSettings, keeping changes: [(previous: AutoEditSettings, current: AutoEditSettings)]) -> AutoEditSettings {
        var result = changes.reduce(applying(to: settings)) { $0.takingChanges(from: $1.previous, to: $1.current) }
        result.style = base
        result.styleIsExplicit = true
        return result
    }

    /// 組み立ての方針に、この作り方の目安を足す
    func apply(to hints: inout AutoEditPlanHints, pace chosen: AutoEditPace) {
        hints.musicMood = musicMood.rawValue
        hints.shotSeconds = shotSeconds(for: chosen)
        hints.ambientLevel = ambientLevel
        hints.subject = subject
        hints.board = board
        hints.songs = songs
    }

    /// 優先して選ぶ、映っているもの
    var subject: AutoEditSubject? {
        switch self {
        case .outing: return .scenery
        case .cafe: return .food
        case .pets: return .animal
        case .miniVlog, .poko, .skate, .snow: return nil
        }
    }

    // MARK: - 音

    var musicMood: BGMMood {
        switch self {
        case .miniVlog: return .cute
        case .outing: return .natural
        case .cafe: return .meal
        case .poko: return .slowLiving
        case .pets: return .natural
        case .skate, .snow: return .energetic
        }
    }

    /// 先に選ぶ曲(BGMTrack の id)。スケボーは速いロック・パンク、スノボはドラムンベースなど。どちらも、始まってすぐ盛り上がる曲
    var songs: [String] {
        switch self {
        case .skate:
            return ["upbeat.hashiridasu", "everyday.after-school", "event_sports_relay", "daily_school_road", "energy_jump", "upbeat.vlogday"]
        case .snow:
            return ["energy_dash", "energy_run", "upbeat.hashiridasu", "energy_jump", "upbeat.vlogday"]
        default:
            return []
        }
    }

    /// 曲を付けたときに、話していない場面の音(店の音・鳴き声・波の音など)をどれだけ残すか(元の音量に掛ける)
    var ambientLevel: Float {
        switch self {
        case .miniVlog: return 0.35
        case .outing: return 0.45
        case .cafe: return 0.9
        case .poko: return 0.7
        case .pets: return 1
        // 滑る音と、着地の音を聞かせる
        case .skate: return 1
        // 風の音ばかりなので、下げる
        case .snow: return 0.3
        }
    }

    /// アプリが選んだ曲の音量
    var musicVolume: Float {
        switch self {
        case .miniVlog, .outing: return 0.5
        case .cafe, .poko: return 0.35
        case .pets: return 0.3
        case .skate: return 0.4
        case .snow: return 0.8
        }
    }

    /// BGM のうしろでずっと流す音
    var bed: SoundBed? { self == .poko ? SoundBed() : nil }

    // MARK: - 見た目

    /// 色(クリップの調整の値)
    var color: ColorAdjustments {
        var value = ColorAdjustments()
        switch self {
        case .miniVlog:
            value.brightness = 0.03
            value.contrast = 0.95
            value.saturation = 1.05
        case .outing:
            value.contrast = 1.05
            value.saturation = 1.12
        case .cafe:
            value.brightness = 0.02
            value.saturation = 1.15
            value.temperature = 0.15
        case .poko:
            value.brightness = 0.04
            value.contrast = 0.9
            value.saturation = 1.08
        case .pets:
            value.brightness = 0.02
            value.saturation = 1.05
            value.temperature = 0.08
        case .skate:
            value.contrast = 1.12
            value.saturation = 0.92
            value.sharpness = 0.15
        case .snow:
            // 雪を白く飛ばさず、空の青を濃く見せる
            value.contrast = 1.06
            value.saturation = 1.1
            value.highlights = -0.35
            value.temperature = -0.05
        }
        return value
    }

    /// 縁と光の色(「ぷっくり」の字幕と文字)
    private static let brown = "#8B5E3C"

    /// 字幕の見た目。原文・訳文の選び方だけは今のまま
    func captionStyle(from current: SubtitleStyle) -> SubtitleStyle {
        var style = SubtitleStyle()
        style.displayMode = current.displayMode
        switch self {
        case .miniVlog:
            style.fontName = "ZenMaruGothic-Bold"
            style.sizeRatio = 0.046
            style.position = .center
            style.sound = CaptionSound(kind: .poko, volume: 0.35)
        case .outing:
            style.fontName = "HiraginoSans-W6"
            style.sizeRatio = 0.046
            style.position = .bottom
        case .cafe:
            style.template = .outlineBig
            style.fontName = "DelaGothicOne-Regular"
            style.sizeRatio = 0.06
            style.position = .bottom
        case .poko:
            style.template = .glow
            style.fontName = PuffyCaption.fontName
            style.highlightColorHex = PuffyCaption.tones[0].hex
            style.sizeRatio = 0.06
            style.position = .center
            style.sound = CaptionSound(kind: .puku)
        case .pets:
            style.template = .glow
            style.fontName = "MochiyPopOne-Regular"
            style.highlightColorHex = Self.brown
            style.sizeRatio = 0.056
            style.position = .bottom
            style.sound = CaptionSound(kind: .powan, volume: 0.45)
        case .skate:
            style.fontName = "DelaGothicOne-Regular"
            style.sizeRatio = 0.046
            style.position = .bottom
        case .snow:
            style.fontName = "HiraginoSans-W6"
            style.sizeRatio = 0.046
            style.position = .bottom
        }
        return style
    }

    /// 「最初に出す文字」が出る時刻(秒)
    static let openingStart = 0.15

    /// 折り返しの改行と空白を除いた文字(出した文字と、頼まれたタイトルが同じかを比べる)
    static func openingWords(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// 最初に出す文字。書いていなければ何も出さない(文を勝手に作らない)
    func openingText(_ raw: String, total: Double) -> TextClip? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, total.isFinite, total > 0.8 else { return nil }
        var item = TextClip(text: text, start: Self.openingStart)
        item.duration = min(2.6, total - item.start)
        item.center = NormalizedPoint(x: 0.5, y: 0.3)
        item.widthRatio = 0.86
        item.animIn = .pop
        item.animInDuration = 0.35
        item.animOut = .fade
        item.animOutDuration = 0.3
        switch self {
        case .miniVlog:
            item.template = .plain
            item.style = TextStyle.preset(.plain)
            item.style.fontName = "ZenMaruGothic-Bold"
            item.style.sizeRatio = 0.075
            item.sound = CaptionSound(kind: .poko)
        case .outing:
            item.template = .plain
            item.style = TextStyle.preset(.plain)
            item.style.fontName = "HiraginoSans-W6"
            item.style.sizeRatio = 0.075
            item.style.letterSpacing = 0.08
            item.animIn = .fade
            item.animInDuration = 0.6
        case .cafe:
            item.template = .headline
            item.style = TextStyle.preset(.headline)
            item.style.fontName = "DelaGothicOne-Regular"
            item.style.bold = false
            item.style.sizeRatio = 0.1
            item.style.strokeWidth = 0.12
        case .poko:
            item.template = .puffyPink
            item.style = TextStyle.preset(.puffyPink)
            // 1 文字ずつ、音に合わせて出す(出方は音のほうで決まる)
            item.sound = CaptionSound(kind: .letters)
        case .pets:
            item.template = .puffyPink
            item.style = TextStyle.preset(.puffyPink)
            item.style.fontName = "MochiyPopOne-Regular"
            item.style.sizeRatio = 0.09
            item.style.strokeColorHex = Self.brown
            item.style.shadow.colorHex = Self.brown
            item.style.shadow.opacity = 0.6
            item.sound = CaptionSound(kind: .powan)
        case .skate:
            // 大きな白い文字を、動かさずに短く
            item.template = .plain
            item.style = TextStyle.preset(.plain)
            item.style.fontName = "DelaGothicOne-Regular"
            item.style.bold = false
            item.style.sizeRatio = 0.13
            item.center.y = 0.24
            item.duration = min(1.6, item.duration)
            item.animIn = .none
            item.animOut = .none
        case .snow:
            item.template = .plain
            item.style = TextStyle.preset(.plain)
            item.style.fontName = "HiraginoSans-W6"
            item.style.sizeRatio = 0.08
            item.style.letterSpacing = 0.12
            item.center.y = 0.24
            item.duration = min(2, item.duration)
            item.animIn = .fade
            item.animInDuration = 0.4
        }
        return item
    }
}

extension TrendStyle {
    /// 「スケボー風に」「スノボの動画にして」のように、文で頼まれた作り方。板に乗って滑る動画だけ(ほかは、カードで選ぶ)。
    /// isChange: できあがりへの頼みか(「スケボーの所を切って」では、作り方を変えない)
    static func asked(in text: String, isChange: Bool) -> TrendStyle? {
        let line = text.lowercased()
        func has(_ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }
        let skate = has("スケボ|スケートボード|スケートパーク|スラッシャー|skateboard|thrasher|monopat[ií]n|patineta"
            + "|(?<![a-z])skate (video|edit|clip|part|park|style)|(v[ií]deo|estilo|edici[oó]n|edi[cç][aã]o) (de |do )?skate(?![a-z])")
        let snow = has("スノボ|スノーボード|グラトリ|snowboard")
        guard skate != snow else { return nil }
        // 話や旅行が中心の動画では、技を並べる作り方にしない
        guard !has("旅行|vlog|ブイログ|話|トーク|解説|説明|紹介|レビュー|しゃべ|喋|インタビュー|講座|ハウツー"
            + "|travel|(?<![a-z])trip|talk|interview|review|tutorial|how to|explain|viaje|viagem|entrevista|rese[nñ]a|hablar|falar") else { return nil }
        if isChange, !has("風|みたい|っぽ|編集|作り方|スタイル|(動画|ビデオ|映像)に|style|like an?(?![a-z])|edit|estilo") { return nil }
        return skate ? .skate : .snow
    }
}

/// おまかせ編集の画面で選んだこと(作り方と、最初に出す文字・字幕)
struct TrendPick: Equatable {
    /// 「最初に出す文字」の長さの上限(画面の上のほうに 2〜3 行で収まる長さ)
    static let maxTitle = 30

    /// nil なら作り方は選んでいない(ふだんのおまかせ編集)
    var style: TrendStyle? = nil
    /// 最初に出す文字(空なら出さない)
    var title = ""
    /// 話した言葉を字幕にする(もう字幕があれば、見た目をそろえる)
    var captions = true

    /// 無い字幕を作るか。滑る動画の声は、掛け声ばかりなので作らない(「字幕を付けて」と頼まれたら作る)
    var makesCaptions: Bool { captions && style?.board == nil }
}

/// 作り方で優先する、映っているもの(HighlightAnalyzer が、見どころを選ぶときの点数に足す)
enum AutoEditSubject: String, CaseIterable {
    case food, animal, scenery

    /// Vision の分類名に入っている言葉(「_」で区切った言葉と、丸ごと比べる)
    private var words: Set<String> {
        switch self {
        case .food:
            return ["food", "dessert", "cake", "bread", "fruit", "vegetable", "meat", "seafood", "sushi", "sashimi", "noodle", "noodles",
                    "ramen", "pasta", "pizza", "hamburger", "burger", "sandwich", "soup", "salad", "rice", "curry", "cheese", "egg",
                    "coffee", "tea", "drink", "beverage", "juice", "cocktail", "beer", "wine", "cream", "cookie", "chocolate",
                    "pastry", "donut", "doughnut", "pancake", "waffle", "steak", "bento", "dumpling", "meal", "tableware", "strawberry"]
        case .animal:
            return ["animal", "dog", "puppy", "cat", "kitten", "feline", "canine", "bird", "parrot", "rabbit", "hamster", "guinea",
                    "ferret", "hedgehog", "turtle", "tortoise", "fish", "goldfish", "horse", "pony", "duck", "chicken", "penguin", "squirrel",
                    "mammal", "pet"]
        case .scenery:
            return ["sky", "cloud", "cloudy", "sunset", "sunrise", "beach", "ocean", "sea", "shore", "coast", "lake", "river", "waterfall",
                    "mountain", "hill", "forest", "tree", "flower", "blossom", "garden", "park", "field", "meadow", "snow", "desert",
                    "city", "cityscape", "skyline", "street", "bridge", "tower", "castle", "temple", "shrine", "harbor", "island",
                    "landscape", "canyon", "cliff"]
        }
    }

    func matches(_ identifier: String) -> Bool {
        identifier.lowercased().split(whereSeparator: { !$0.isLetter }).contains { words.contains(String($0)) }
    }

    /// 1 コマに映っている度合い 0...1(分類の確からしさから。弱い答えは数えない)
    func presence(in labels: [(name: String, confidence: Double)]) -> Double {
        let best = labels.filter { matches($0.name) }.map(\.confidence).max() ?? 0
        guard best.isFinite else { return 0 }
        return min(1, max(0, (best - 0.15) / 0.45))
    }
}
