import Foundation

// =====================================================================
// 流行りの作り方(おまかせ編集の「流行りの作り方」で選ぶ)。
//   カットの長さ・並べ方・曲の雰囲気・色・字幕・音を、界隈(同じ好みの人の集まり)ごとの見せ方にまとめて合わせる。
//   特定の人の動画・曲・フォントはまねしない。数値は目安で、依頼の文で言われたこと(長さ・テンポ・BGM なし など)を先にする。
//   選んだものを組み立てに渡すのは AutoEditSheetView、色・字幕・音・最初の文字の仕上げは TrendFinisher、画面は TrendStyleViews
// =====================================================================

enum TrendStyle: String, CaseIterable, Identifiable {
    case miniVlog, outing, cafe, poko, pets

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
        }
    }

    /// 選んだときに出す、できあがりの説明
    var detail: String {
        switch self {
        case .miniVlog:
            return String(localized: "1〜2秒の短い場面を、かわいい曲に合わせてつなぎます。字幕は小さめの丸い文字を真ん中に出し、出るたびに小さく「ぽこっ」と鳴ります。")
        case .outing:
            return String(localized: "景色のきれいな場面を先頭にして、2秒くらいずつつなぎます。色は少しあざやかに、字幕は下にすっきり出します。")
        case .cafe:
            return String(localized: "料理が映っている場面を優先して、いちばん良い場面から始めます。食べる音や店の音は残し、字幕は太い文字にします。")
        case .poko:
            return String(localized: "泡の音を曲のうしろでずっと流します。字幕はぷっくりした丸い文字で、出るたびに「ぷくっ」と鳴ります。色は明るくやわらかめです。")
        case .pets:
            return String(localized: "動物が映っている場面を優先して、撮った順にゆったり見せます。鳴き声はそのまま残し、字幕は茶色のふちの丸い文字にします。")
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
        }
    }

    // MARK: - 組み立て

    /// 組み立ての元にするスタイル
    var base: AutoEditStyle {
        switch self {
        case .miniVlog, .cafe: return .short
        case .outing, .poko: return .vlog
        case .pets: return .family
        }
    }

    var pace: AutoEditPace {
        switch self {
        case .miniVlog, .cafe: return .fast
        case .outing, .poko, .pets: return .normal
        }
    }

    private var order: AutoEditStoryOrder {
        switch self {
        case .outing, .cafe: return .hookFirst
        case .miniVlog, .poko, .pets: return .chronological
        }
    }

    /// 1 カットの目安の長さ(秒)。テンポを選び直したら、それに合わせて延ばす・縮める
    func shotSeconds(for chosen: AutoEditPace) -> Double {
        let seconds: Double
        switch self {
        case .miniVlog: seconds = 1.2
        case .cafe, .poko: seconds = 1.5
        case .outing: seconds = 2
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
        result.preferFaces = subject == nil
        result.preferSpeech = false
        result.cutLookups = false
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
    }

    /// 優先して選ぶ、映っているもの
    var subject: AutoEditSubject? {
        switch self {
        case .outing: return .scenery
        case .cafe: return .food
        case .pets: return .animal
        case .miniVlog, .poko: return nil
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
        }
    }

    /// アプリが選んだ曲の音量
    var musicVolume: Float {
        switch self {
        case .miniVlog, .outing: return 0.5
        case .cafe, .poko: return 0.35
        case .pets: return 0.3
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
        }
        return item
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
