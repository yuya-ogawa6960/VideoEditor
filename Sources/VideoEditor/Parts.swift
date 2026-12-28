import Foundation



enum AutoEditStyle: String, CaseIterable, Identifiable, Codable {
    case documentary, vlog, short, family, howto
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .documentary: return String(localized: "ドキュメンタリー")
        case .vlog: return String(localized: "Vlog・旅行")
        case .short: return String(localized: "ショート")
        case .family: return String(localized: "家族の記録")
        case .howto: return String(localized: "解説・紹介")
        }
    }
}

struct AutoEditSettings: Equatable, Codable {
    /// planHints は作るたびに決めるので残さない
    private enum CodingKeys: String, CodingKey {
        case style, targetDuration, useBGMBeats, addTitleCard, titleText, addTransitions, applyLook, preferFaces, preferSpeech
        case cutNonSpeech, cutRetakes, cutLookups, styleIsExplicit, pace, wantsMusic, automaticLength, most, storyOrder
    }


    var style: AutoEditStyle = .documentary
    /// 目標の長さ(秒)。0 = 全部使う
    var targetDuration: Double = 60 {
        didSet {
            // 前に言われた上限より長くしてほしい(または全部使う)ときは、上限を忘れる(計算の端数では忘れない)
            if let limit = most, targetDuration <= 0 || targetDuration > limit + 0.05 { most = nil }
        }
    }
    /// 「1分以内に」と頼まれた、できあがりが超えてはいけない長さ(秒)。このあとの直しでも守る
    private(set) var most: Double? = nil
    var useBGMBeats: Bool = true
    /// 最初にタイトルを入れる(ふだんはオフ)
    var addTitleCard: Bool = false
    var titleText: String = ""
    var addTransitions: Bool = true
    var applyLook: Bool = true
    var preferFaces: Bool = true
    var preferSpeech: Bool = true
    /// 話していない所(声の無い区間・言いよどみ)を詰める(TalkCleanup.swift)
    var cutNonSpeech: Bool = true
    /// 言い直しは最後の回だけ残す
    var cutRetakes: Bool = true
    /// 調べ物の場面(声の無い 2 秒以上)を切る。当たりはずれがあるのでふだんはオフ
    var cutLookups: Bool = false
    /// style を人(画面のカード・オーダー・テンプレート)が選んだか。false なら作る前に素材から決める
    /// (AutoEditor.inferStyle。縦 → ショート、話が多い → 解説、話が少ない → Vlog)。
    /// 黒帯(レターボックス)は、ドキュメンタリーをはっきり選んだときだけ付ける
    var styleIsExplicit: Bool = true
    /// カットのテンポ(1 カットの長さとトランジションの多さ)
    var pace: AutoEditPace = .normal
    /// BGM。nil = 指定なし(曲が無ければ用意された曲から選ぶ)、true = つけてほしい、false = いらない
    var wantsMusic: Bool? = nil
    /// 長さをおまかせにするか(targetDuration には素材から決めた目安を入れておく。AI カットでは AI が決める)
    var automaticLength: Bool = false
    /// 並べ方(撮った順 / いちばんの見どころから始める / おまかせ)
    var storyOrder: AutoEditStoryOrder = .auto
    /// 外から渡す編集の方針(あとで AI の「編集プラン」が入れる)。nil なら使わない
    var planHints: AutoEditPlanHints? = nil

    /// 長さを「おまかせ」にしたときの目安(秒)。縦の動画は 15〜60 秒、横の動画は 30 秒〜10 分
    static func automaticTarget(footage: Double, vertical: Bool) -> Double {
        let wanted = vertical ? min(max(footage * 0.4, 15), 60) : min(max(footage * 0.35, 30), 600)
        // 素材より長い目安は出さない
        return min((wanted / 5).rounded() * 5, max(footage, 5))
    }

    /// クリップ 1 つのときの目安。作品全体の目安のままだと、短いクリップはどこも切らずに終わる
    static func clipTarget(footage: Double, vertical: Bool) -> Double {
        min(automaticTarget(footage: footage, vertical: vertical), max(2, (footage * 0.7).rounded()))
    }

    /// 人が変えた項目(previous と current で違うもの)だけを入れた設定
    func takingChanges(from previous: AutoEditSettings, to current: AutoEditSettings) -> AutoEditSettings {
        var result = self

        func take<T: Equatable>(_ path: WritableKeyPath<AutoEditSettings, T>) {
            if previous[keyPath: path] != current[keyPath: path] { result[keyPath: path] = current[keyPath: path] }
        }

        take(\.style)
        take(\.styleIsExplicit)
        take(\.useBGMBeats)
        take(\.addTitleCard)
        take(\.titleText)
        take(\.addTransitions)
        take(\.applyLook)
        take(\.preferFaces)
        take(\.preferSpeech)
        take(\.cutNonSpeech)
        take(\.cutRetakes)
        take(\.cutLookups)
        take(\.pace)
        take(\.wantsMusic)
        take(\.storyOrder)
        if previous.withLength(of: current) != previous { result = result.withLength(of: current) }
        return result
    }

    /// 長さの決め方(秒・おまかせか・上限)だけを、other と同じにした設定
    func withLength(of other: AutoEditSettings) -> AutoEditSettings {
        var result = self
        result.targetDuration = other.targetDuration
        result.automaticLength = other.automaticLength
        result.most = other.most
        return result
    }

    /// ちょうどの長さを頼まれているか(おまかせの長さと、「1分以内で」のような上限だけのときは、短めでもよい)
    var asksExactLength: Bool {
        !automaticLength && targetDuration > 0 && targetDuration < (most ?? .infinity) - 0.04
    }

    /// できあがりを、seconds 秒より長くしない
    mutating func limit(to seconds: Double?) {
        if let seconds, targetDuration > seconds { targetDuration = seconds }
        most = seconds
    }
}

enum AutoEditPace: String, CaseIterable, Identifiable, Equatable, Codable {
    case slow, normal, fast
    var id: String { rawValue }
}

enum AutoEditStoryOrder: String, CaseIterable, Identifiable, Equatable, Codable {
    /// ショートはいちばんの見どころから、それ以外は撮った順。最後は落ち着いた場面で終える
    case auto
    /// 撮った順(クリップの順・素材の時刻の順)のまま
    case chronological
    /// いちばんの見どころから始めて、あとは撮った順
    case hookFirst
    var id: String { rawValue }
}

struct AutoEditPlanHints: Equatable {
    /// 必ず使いたい区間(この順に並べる)。clipID のクリップの元素材上の秒
    var shots: [AutoEditShotHint] = []
    /// クリップの並べたい順(クリップの id)。ここに無いクリップは後ろに元の順で並べる
    var clipOrder: [UUID] = []
    /// 最初に見せたいクリップ(その中でいちばん良い区間を先頭に置く)
    var openingClipID: UUID? = nil
    /// 最後に見せたいクリップ(その中の区間を最後に置く)
    var endingClipID: UUID? = nil
    /// 使わないクリップ
    var excludedClipIDs: [UUID] = []
    /// 曲の雰囲気(BGMMood の rawValue)。曲を選ぶときにいちばん優先する
    var musicMood: String? = nil
    /// 1 カットの目安の長さ(秒)。nil ならスタイルとテンポで決める
    var shotSeconds: Double? = nil
    /// shots だけを使う(AI カット。ほかの見どころで埋めない・頼まれた長さに合わせて詰めたり延ばしたりしない)。
    /// 話の途中で切らない・揺れている所で切らない、の手直しだけはする
    var exclusiveShots: Bool = false
    /// 必ず残す場面(人が選んだ所・案件で言う約束の言葉がある所)。並び順は決めず、どのカットの決め方でも、
    /// 長さを超えても、この区間は全部残す(AutoEditor.enforceKeeps)
    var keeps: [AutoEditShotHint] = []
    /// 曲を付けたときに、話していない切れ端の音をどれだけ残すか(元の音量に掛ける)。nil ならスタイルで決める
    var ambientLevel: Float? = nil
    /// 優先して選ぶ、映っているもの(HighlightAnalyzer の点数に足す)
    var subject: AutoEditSubject? = nil
    /// 板に乗って滑る動画として、技の始まりから終わりまでを探して並べる(BoardFootage・SkatePlan)。見つからなければ、ふつうに選ぶ
    var board: BoardSport? = nil
    /// 先に選ぶ曲(BGMTrack の id)
    var songs: [String] = []

    init(shots: [AutoEditShotHint] = [], clipOrder: [UUID] = [], openingClipID: UUID? = nil,
         endingClipID: UUID? = nil, excludedClipIDs: [UUID] = [], musicMood: String? = nil,
         shotSeconds: Double? = nil, exclusiveShots: Bool = false, keeps: [AutoEditShotHint] = [],
         ambientLevel: Float? = nil, subject: AutoEditSubject? = nil) {
        self.keeps = keeps
        self.ambientLevel = ambientLevel
        self.subject = subject
        self.shots = shots
        self.clipOrder = clipOrder
        self.openingClipID = openingClipID
        self.endingClipID = endingClipID
        self.excludedClipIDs = excludedClipIDs
        self.musicMood = musicMood
        self.shotSeconds = shotSeconds
        self.exclusiveShots = exclusiveShots
    }
}

struct AutoEditShotHint: Equatable, Codable {
    var clipID: UUID
    var start: Double
    var end: Double

    init(clipID: UUID, start: Double, end: Double) {
        self.clipID = clipID
        self.start = start
        self.end = end
    }
}

enum BGMMood: String, CaseIterable, Identifiable, Codable {
    case bright
    case calm
    case stylish
    case emotional
    case energetic
    case cute
    case tense
    case natural
    case meal
    case party
    case variety
    case slowLiving
    case horror
    case mysterious
    case seasonal
    case lifeEvent
    /// ダンス(配信の曲だけ。合成のプリセットには無い)
    case dance
    /// クラシック(パブリックドメインの録音。配信の曲だけ)
    case classical

    var id: String { rawValue }

    /// 画面に出す名前
    var title: String {
        switch self {
        case .bright: return String(localized: "明るい")
        case .calm: return String(localized: "落ち着いた")
        case .stylish: return String(localized: "おしゃれ")
        case .emotional: return String(localized: "感動")
        case .energetic: return String(localized: "元気")
        case .cute: return String(localized: "かわいい")
        case .tense: return String(localized: "緊張")
        case .natural: return String(localized: "ナチュラル")
        case .meal: return String(localized: "食事")
        case .party: return String(localized: "パーティー")
        case .variety: return String(localized: "バラエティ")
        case .slowLiving: return String(localized: "ていねいな暮らし")
        case .horror: return String(localized: "ホラー")
        case .mysterious: return String(localized: "ミステリアス")
        case .seasonal: return String(localized: "季節")
        case .lifeEvent: return String(localized: "行事")
        case .dance: return String(localized: "ダンス")
        case .classical: return String(localized: "クラシック")
        }
    }

    /// 絞り込みチップのアイコン
    var symbolName: String {
        switch self {
        case .bright: return "sun.max"
        case .calm: return "moon"
        case .stylish: return "sparkles"
        case .emotional: return "heart"
        case .energetic: return "bolt"
        case .cute: return "star"
        case .tense: return "exclamationmark.triangle"
        case .natural: return "leaf"
        case .meal: return "fork.knife"
        case .party: return "party.popper"
        case .variety: return "face.smiling"
        case .slowLiving: return "cup.and.saucer"
        case .horror: return "moon.haze"
        case .mysterious: return "questionmark.circle"
        case .seasonal: return "calendar"
        case .lifeEvent: return "gift"
        case .dance: return "figure.dance"
        case .classical: return "music.quarternote.3"
        }
    }
}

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

enum CanvasAspect: String, CaseIterable, Identifiable {
    // 4:3 / 3:4 は後から足した(古い版で開くと、知らない値として初期値に戻る)
    case original, portrait9x16, landscape16x9, square, portrait4x5, landscape4x3, portrait3x4
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .original: return String(localized: "元のまま")
        case .portrait9x16: return String(localized: "9:16 縦")
        case .landscape16x9: return String(localized: "16:9 横")
        case .square: return String(localized: "1:1 正方形")
        case .portrait4x5: return String(localized: "4:5 縦")
        case .landscape4x3: return String(localized: "4:3 横")
        case .portrait3x4: return String(localized: "3:4 縦")
        }
    }
    /// 幅 / 高さ。original は nil
    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .portrait9x16: return 9.0 / 16.0
        case .landscape16x9: return 16.0 / 9.0
        case .square: return 1
        case .portrait4x5: return 4.0 / 5.0
        case .landscape4x3: return 4.0 / 3.0
        case .portrait3x4: return 3.0 / 4.0
        }
    }
}

enum BoardSport: String, Equatable {
    case skate, snow
}

enum SoundCleanup {
enum Kind: String, CaseIterable, Identifiable {
        case voice, music, scene
        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .voice: return String(localized: "声")
            case .music: return String(localized: "歌・演奏")
            case .scene: return String(localized: "まわりの音")
            }
        }
    }
}

enum AutoEditReport {
struct Request: Codable, Equatable {
        enum Result: String, Codable {
            case done, partly
            case notDone = "not_done"
            /// カットでは扱えない指示(BGM・色味など)
            case notMine = "not_mine"
            /// いつもの自動: 設定として読み取った(できたかまでは確かめていない)
            case read

            /// 新しい版が書いた知らない値でも、作品ごと読めなくならないようにする
            init(from decoder: Decoder) throws {
                self = Result(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .read
            }
        }
        var request: String
        var result: Result
        var note: String
    }
}

struct TrendStyle: Equatable { var instruction = "" }
enum SubtitlePolisher { static let isOnDeviceAvailable = false }
enum ScriptWriter {
    enum Engine { case onDevice }
    static func generate(engine: Engine, instructions: String, prompt: String, apiKey: String, temperature: Double) async throws -> String { "" }
    static func seconds(from value: Any?) -> Double? { value as? Double }
}
extension String {
    init(localized value: String) { self = value }
    init(localized value: String, defaultValue: String) { self = defaultValue }
}
