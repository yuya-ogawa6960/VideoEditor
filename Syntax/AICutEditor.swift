import Foundation
import AVFoundation
import ImageIO
import UIKit

// =====================================================================
// おまかせ編集の「AI で作る」(サーバーの POST /v1/autoedit/cut。server/src/aiCut.js)。
//   人の編集者がするカット編集を AI に任せる: 素材の中身を見て、起承転結の流れで必要な所を残し、いらない所を削る。
//   見せ方は 2 つ(AICutSource。ふだんは写真。動画は「こだわり設定」で選んだときだけ):
//   - 写真: 2 秒おきの小さな静止画(長い辺 320px の JPEG)と、話している言葉。安いモデル(GPT-6.2 Sol)。
//     値段は素材の長さだけで決まり(price)、ボタンに出た数のまま引かれる
//   - 動画: クリップごとに小さくした動画(360p ほど)をサーバー経由で OpenAI に預け(POST /v1/autoedit/video)、
//     GPT-6.3 Astra が動きと音を見て・聞いて決める。動画の合計が 12 分まで(長いときは写真にする)
//   1. collect: クリップごとの話している言葉(字幕から。無ければ端末の中で聞き取ったもの。元素材上の秒)と、
//      静止画(動画のときは写真のクリップだけ)を集め、動画のときは小さくした動画を預けて印を受け取る
//   2. request: サーバーに送り、残す所(クリップ番号・元素材上の秒・起承転結のどこか・理由)を受け取る
//   3. 呼ぶ側(AutoEditViews)が planHints.shots + exclusiveShots に入れて AutoEditor.build で組み立てる
//      (話の途中で切らない・揺れている所で切らない、の手直しは AutoEditor がする)
// - 動画で見せるときの値段は、実際に使った AI の費用で決まる(原価 30%。サーバーの POINTS.aiCutPerDollar)。先に上限を確保し、使わなかった分は戻る
// - ポイントで使う設定(サインイン済み)かつ TestFlight 版だけ(サーバーの AI_CUT が "test" の間)
// =====================================================================

/// サーバーが返した AI カットの結果
struct AICutPlan: Decodable, Equatable {
    struct Keep: Decodable, Equatable {
        /// スナップショットのクリップの番号(0 から)
        var clip: Int
        /// 元素材上の秒
        var start: Double
        var end: Double
        /// "intro"・"development"・"climax"・"ending"
        var part: String
        var reason: String
    }

    struct Part: Decodable, Equatable {
        var part: String
        var title: String
    }

    /// 削った所と理由(「カットした場面」に出す)
    struct Removed: Decodable, Equatable {
        var clip: Int
        var start: Double
        var end: Double
        var reason: String
    }

    /// 詰めずに残す間(落ちの前の間・見せ場など。元素材上の秒)
    struct Pause: Decodable, Equatable {
        var clip: Int
        var start: Double
        var end: Double
    }

    /// 残した見どころと、利用者に見せる一言(「ひと口目の表情を残しました」など)
    struct Moment: Decodable, Equatable {
        var clip: Int
        var start: Double
        var end: Double
        var words: String
    }

    var pauses: [Pause]?
    var moments: [Moment]?
    var removed: [Removed]?
    /// 注文の 1 つずつと、できたか
    var requests: [AutoEditReport.Request]?
    var keep: [Keep]
    var parts: [Part]?
    var notes: String?
    var points: Int?
    var spent: Int?
}

enum AICutError: LocalizedError {
    /// この版・この設定では使えない
    case unavailable
    /// 送れる静止画が 1 枚も作れなかった
    case noFrames
    /// 動画を小さくできなかった
    case videoExportFailed
    /// 小さくしても動画が大きすぎる
    case videoTooLarge
    /// クリップの数が多すぎる(サーバーが受け取れる数を超えた)
    case tooManyClips
    /// ボタンに出ていた値段と、サーバーの値段が違った(1 ポイントも引かれていない)
    case priceChanged
    /// ネットにつながっていない
    case offline
    /// 途中で通信が切れた・時間切れ
    case connectionLost
    /// 続けて頼みすぎた(429)
    case busy
    /// 話の内容が、AI で扱えないと判定された
    case blocked
    /// サーバーでうまくいかなかった(HTTP の番号)
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "AIでの編集は、まだ使えません。")
        case .noFrames:
            return String(localized: "動画から静止画を取り出せませんでした。")
        case .videoExportFailed:
            return String(localized: "AI に見せる動画を作れませんでした。")
        case .videoTooLarge:
            return String(localized: "クリップが長すぎて、動画では送れませんでした。")
        case .tooManyClips:
            return String(localized: "AIで編集できるのは、クリップ \(AICutEditor.maxClips) 個までです。")
        case .priceChanged:
            return String(localized: "必要なポイントが変わりました。")
        case .offline:
            return String(localized: "ネットにつながっていません。")
        case .connectionLost:
            return String(localized: "通信が途切れました。")
        case .busy:
            return String(localized: "混み合っています。少し待ってください。")
        case .blocked:
            return String(localized: "この動画の内容は、AIで扱えません。")
        case .server:
            return String(localized: "AIで編集できませんでした。")
        }
    }

    /// もう一度頼めば、うまくいくことがあるか
    var canRetry: Bool {
        switch self {
        case .unavailable, .tooManyClips, .blocked: return false
        default: return true
        }
    }

    /// 答えが届かなかっただけかもしれないか(送ったものを取っておき、そのまま送り直す)
    var mayHaveBeenAnswered: Bool {
        switch self {
        case .connectionLost, .offline, .busy: return true
        case .server(let status): return status >= 500
        default: return false
        }
    }

    /// 通信の失敗を、画面に出せる短いものにする
    static func network(_ error: Error) -> AICutError {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
        default: return .connectionLost
        }
    }
}

/// AI に見せるもの
enum AICutSource: String {
    /// 小さな写真と、話している言葉(ふだんはこちら。値段は素材の長さだけで決まる)
    case quick
    /// 小さくした動画(動きと音までわかる。GPT-6.3 Astra。使った分だけ引く)
    case video

    /// 「こだわり設定」で選んだもの
    static let key = "vm.autoEdit.aiLook"
}

/// 話している言葉の 1 行(元素材上の秒)
struct SpokenLine: Equatable {
    var start: Double
    var end: Double
    var text: String
}

enum AICutEditor {

    // MARK: - 使えるか・値段

    /// AI カットを選べるか(ポイントで使う設定のとき。サインインは、「AIで作る」を押したときにすすめる)。
    /// TestFlight 版ではいつでも。App Store 版では、サーバーの AI_CUT を "1" にしたときから(アプリは直さなくてよい)
    static var isAvailable: Bool {
        #if DEBUG
        if fakeServer != nil { return true }
        if isClosed { return false }
        #endif
        return CloudAIGateway.prefersPoints && (AdsManager.usesTestAds || AccountService.shared.aiCutIsOpen)
    }

    #if DEBUG
    /// 会話を通しで動かすテストで、サーバーの代わりに答えるもの(どこにも送らず、ポイントも使わない)
    struct FakeServer {
        var points: Int
        /// 前に送ったものの控えが、もう消えているか
        var hasForgotten = false
        var answer: @MainActor ([String: Any]) throws -> AICutPlan
    }
    @MainActor static var testServer: FakeServer? {
        get { fakeServer }
        set { fakeServer = newValue }
    }
    nonisolated(unsafe) private static var fakeServer: FakeServer?

    /// AI に頼めないとき(App Store 版で、サーバーがまだ開けていないとき)を試すか
    @MainActor static var isClosedForTest: Bool {
        get { isClosed }
        set { isClosed = newValue }
    }
    nonisolated(unsafe) private static var isClosed = false
    #endif

    enum Balance: Equatable {
        case points(Int), signedOut
        /// 通信できなかったなど
        case unknown
    }

    /// AI に頼む前に、サインインが要るか
    static var needsSignIn: Bool {
        #if DEBUG
        if fakeServer != nil { return false }
        #endif
        return !AccountService.shared.isSignedIn
    }

    /// 残りのポイントを、サーバーに確かめる
    @MainActor
    static func balance() async -> Balance {
        #if DEBUG
        if let fakeServer { return .points(fakeServer.points) }
        #endif
        let account = AccountService.shared
        await account.refresh()
        guard account.isSignedIn else { return .signedOut }
        guard account.lastError == nil, let points = account.points else { return .unknown }
        return .points(points)
    }

    /// AI の費用 1 ドルあたりのポイント(サーバーの prices.aiCutPerDollar)
    static var pointsPerDollar: Double {
        Double(AccountService.shared.price("aiCutPerDollar", default: 2040))
    }

    /// AI で作る値段(ポイント): 決まった分 + 素材 1 分ごと。写真のクリップは長さに数えない。
    /// サーバーの quickCutPoints と同じ数え方で、ボタンに出したこの数のまま引かれる
    static func price(_ snapshot: ProjectSnapshot) -> Int {
        var seconds = 0.0
        for clip in snapshot.clips where !clip.isStill {
            let end = max(clip.endTime, clip.startTime + 0.1)
            seconds += round1(end) - round1(clip.startTime)
        }
        let base = AccountService.shared.price("aiCutBase", default: 30)
        let perMinute = AccountService.shared.price("aiCutPerMinute", default: 20)
        return price(seconds: seconds, base: base, perMinute: perMinute)
    }

    /// 1 秒までの端数は切り捨てる(1 分 0.4 秒は 1 分)
    static func price(seconds: Double, base: Int, perMinute: Int) -> Int {
        base + perMinute * max(1, Int(((seconds - 1) / 60).rounded(.up)))
    }

    /// 写真を何秒おきに取るか(2 秒おき。素材が長いほど間をあけ、480 枚ほどに収める)
    static func frameInterval(footageSeconds: Double) -> Double {
        max(2.0, footageSeconds / 480)
    }

    /// そのクリップの写真の間(短いクリップからも 3 枚は取る)
    static func frameStep(_ interval: Double, clipSeconds: Double) -> Double {
        min(interval, max(0.5, clipSeconds / 3))
    }

    /// 送る静止画の枚数の上限(サーバーの CUT_MAX_FRAMES より少し少なく)
    static let maxFrames = 560

    /// 送れるクリップの数(サーバーの CUT_MAX_CLIPS と同じ)
    static let maxClips = 60

    /// 動画で見せられる、動画の合計の長さの上限(秒。サーバーの CUT_MAX_VIDEO_SECONDS)
    static let maxVideoSeconds: Double = 12 * 60

    /// 動画のクリップの長さの合計(秒。元素材の使う範囲)
    static func videoSeconds(_ snapshot: ProjectSnapshot) -> Double {
        snapshot.clips.reduce(0) { $0 + ($1.isStill ? 0 : $1.trimmedDuration) }
    }

    /// 動画で見せられるか(動画のクリップがあり、合計が上限以内)
    static func canUseVideo(_ snapshot: ProjectSnapshot) -> Bool {
        let seconds = videoSeconds(snapshot)
        return seconds > 0.5 && seconds <= maxVideoSeconds
    }

    /// 小さくした動画の送る量の目安(MB。360p ほどで 1 分 約 5MB)
    static func videoUploadMB(_ snapshot: ProjectSnapshot) -> Int {
        max(1, Int((videoSeconds(snapshot) / 60 * 5).rounded(.up)))
    }

    /// 使うポイントの目安と上限。写真で見せるときは決まった値段(目安 = 上限)。
    /// 動画で見せるときは、サーバーと同じ値段(1M トークンで入力 8 ドル・答え 40 ドル)で見積もる:
    /// 1 秒あたり、目安 150・上限 330 トークン(サーバーの VIDEO_TOKENS_PER_SECOND_MAX)
    static func estimate(snapshot: ProjectSnapshot, source: AICutSource = .quick,
                         wishes: Wishes? = nil) -> (typical: Int, maximum: Int) {
        guard source == .video, canUseVideo(snapshot) else {
            let fixed = price(snapshot)
            return (fixed, fixed)
        }
        let frames = min(snapshot.clips.filter { $0.isStill }.count, maxFrames)
        let speech = snapshot.subtitles.reduce(0) { $0 + $1.text.count }
        let text = Double(speech + snapshot.clips.count * 60 + frames * 20)
        let video = videoSeconds(snapshot)
        // 注文の文・言葉・必ず残す場面の分(サーバーの見積もりより少なく出さない)
        let typicalInput = 3000 + Double(frames) * 72 + text + video * 150
        // 送る注文が決まっているときは、その長さで数える(多く見積もって、足りるのに断らないように)
        var fixed = 4500.0
        if let wishes {
            let words = (wishes.must + wishes.avoid).reduce(0) { $0 + $1.count + 4 }
            fixed = Double(2700 + min(wishes.order.count, AutoEditTalk.maxOrderCharacters) + words + wishes.keeps.count * 12)
        }
        let maximumInput = fixed + Double(frames) * 110 + text + video * 330
        let perDollar = pointsPerDollar
        let typical = (typicalInput * 8 + 3000 * 40) / 1_000_000 * perDollar
        let maximum = (maximumInput * 8 + 8000 * 40) / 1_000_000 * perDollar
        return (max(1, Int(typical.rounded(.up))), max(1, Int(maximum.rounded(.up))))
    }

    // MARK: - 送る内容を集める(端末の中だけ)

    struct Input {
        var clips: [[String: Any]]
        var frames: [[String: Any]]
        var source: AICutSource = .quick
        /// 話している言葉に、機械が聞き取ったもの(人が直していないもの)を使ったか
        var usesHeard = false
    }

    /// 動画を送れなかったとき、写真に替えれば作れそうか(サインイン切れやクリップの多すぎは、写真でも同じなので false)
    static func mayWorkWithStills(_ error: Error) -> Bool {
        if let cut = error as? AICutError {
            switch cut {
            case .videoExportFailed, .videoTooLarge, .connectionLost, .server: return true
            case .unavailable, .noFrames, .tooManyClips, .priceChanged, .offline, .busy, .blocked: return false
            }
        }
        return CloudAIGateway.recovery(for: error) == .none
    }

    /// 預けた動画の印。途中で止まったときに、消してもらうのに使う
    private final class Uploads {
        var tokens: [String] = []
    }

    /// クリップごとの言葉と、静止画を集める(動画で見せるときは、写真のクリップの静止画と、小さくした動画の印)。
    /// heard: 端末の中で聞き取った言葉(クリップの id ごと)。字幕の無いクリップにだけ使う。
    /// 途中で失敗・中止したら、もう預けた動画は消してもらう。キャンセルされたら CancellationError
    static func collect(snapshot: ProjectSnapshot, source: AICutSource = .quick, heard: [UUID: [SpokenLine]] = [:],
                        progress: ((Double) -> Void)? = nil) async throws -> Input {
        let uploads = Uploads()
        do {
            return try await gather(snapshot: snapshot, source: source, heard: heard, uploads: uploads, progress: progress)
        } catch {
            discard(uploads.tokens)
            throw error
        }
    }

    /// 預けた動画を、使わないまま終わったので消してもらう。通信できなくても、1 時間で消える(サーバーの VIDEO_EXPIRE_SECONDS)
    static func discard(_ tokens: [String]) {
        guard !tokens.isEmpty, let base = AccountService.serverURL,
              let body = try? JSONSerialization.data(withJSONObject: ["videos": tokens]) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/autoedit/video/delete"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(AccountService.shared.sessionToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 30
        URLSession.shared.dataTask(with: request).resume()
    }

    private static func gather(snapshot: ProjectSnapshot, source: AICutSource, heard: [UUID: [SpokenLine]],
                               uploads: Uploads, progress: ((Double) -> Void)?) async throws -> Input {
        // 受け取れない数は、送る前(時間もポイントも使う前)に断る
        guard snapshot.clips.count <= maxClips else { throw AICutError.tooManyClips }
        let useVideo = source == .video && canUseVideo(snapshot)
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        // モザイクをかけた所・消した音は、AI にも見せない
        let privacies: [AICutPrivacy] = snapshot.clips.map { clip in
            AICutPrivacy(clip: clip, placement: layout.first(where: { $0.clipID == clip.id }), snapshot: snapshot)
        }
        var clips: [[String: Any]] = []
        var usesHeard = false
        for clip in snapshot.clips {
            var lines: [[String: Any]] = []
            if let placement = layout.first(where: { $0.clipID == clip.id }) {
                for cue in snapshot.subtitles.sorted(by: { $0.start < $1.start })
                where cue.end > placement.start && cue.start < placement.end {
                    let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let from = clip.sourceTime(atOutputOffset: max(0, cue.start - placement.start))
                    let to = clip.sourceTime(atOutputOffset: max(0, min(cue.end, placement.end) - placement.start))
                    lines.append(["start": round1(from), "end": round1(max(from, to)), "text": String(text.prefix(200))])
                }
            }
            // 字幕の無いクリップは、聞き取った言葉を使う(音を消したクリップの言葉は、写真と同じで見せない)
            if lines.isEmpty, !useVideo, !clip.isStill, !clip.isMuted, let spoken = heard[clip.id] {
                for line in spoken where line.end > clip.startTime && line.start < clip.endTime {
                    let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let from = max(line.start, clip.startTime)
                    lines.append(["start": round1(from), "end": round1(max(from, min(line.end, clip.endTime))),
                                  "text": String(text.prefix(200))])
                    usesHeard = true
                }
            }
            let start = clip.startTime
            let end = max(clip.endTime, start + 0.1)
            clips.append(["start": round1(start), "end": round1(end), "still": clip.isStill, "lines": lines])
        }

        // 動画で見せるときは、動画のクリップを小さくして預け、印を付ける(進み具合の前半)
        if useVideo {
            let videoIndices = snapshot.clips.indices.filter { !snapshot.clips[$0].isStill && snapshot.clips[$0].trimmedDuration > 0.05 }
            let total = max(0.1, videoIndices.reduce(0) { $0 + snapshot.clips[$1].trimmedDuration })
            var done = 0.0
            for index in videoIndices {
                try Task.checkCancellation()
                let clip = snapshot.clips[index]
                let share = clip.trimmedDuration / total
                let before = done
                let token = try await uploadProxy(of: clip, privacy: privacies[index]) { fraction in
                    progress?(0.85 * (before + share * fraction))
                }
                clips[index]["video"] = token
                uploads.tokens.append(token)
                done += share
            }
        }

        // 静止画を取る時刻(クリップ番号と元素材上の秒)。動画で見せるときは写真のクリップだけ
        let footage = videoSeconds(snapshot)
        var interval = frameInterval(footageSeconds: footage)
        func plannedTimes(_ step: Double) -> [(clip: Int, time: Double)] {
            var times: [(clip: Int, time: Double)] = []
            for (index, clip) in snapshot.clips.enumerated() {
                if clip.isStill {
                    times.append((index, clip.startTime))
                    continue
                }
                if useVideo { continue }
                let own = frameStep(step, clipSeconds: clip.trimmedDuration)
                var t = clip.startTime + min(own / 2, clip.trimmedDuration / 2)
                repeat {
                    times.append((index, t))
                    t += own
                } while t < clip.endTime - 0.05
            }
            return times
        }
        var times = plannedTimes(interval)
        // どのクリップからも 3〜4 枚は取るので、それより少なくはならない(そこで止める)
        while times.count > max(maxFrames, snapshot.clips.count * 4) {
            try Task.checkCancellation()
            interval *= 1.25
            times = plannedTimes(interval)
        }

        var generators: [URL: AVAssetImageGenerator] = [:]
        var frames: [[String: Any]] = []
        for (n, item) in times.enumerated() {
            try Task.checkCancellation()
            let clip = snapshot.clips[item.clip]
            var image: CGImage? = nil
            if let still = clip.stillImageURL {
                image = stillImage(still)
            } else {
                let generator: AVAssetImageGenerator
                if let cached = generators[clip.url] {
                    generator = cached
                } else {
                    generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 320, height: 320)
                    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
                    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.3, preferredTimescale: 600)
                    generators[clip.url] = generator
                }
                image = try? await generator.image(at: CMTime(seconds: max(0, item.time), preferredTimescale: 600)).image
            }
            let privacy = privacies[item.clip]
            let covered = image.flatMap {
                AICutPrivacy.cover($0, rects: clip.isStill ? privacy.allRects : privacy.rects(at: item.time))
            }
            if let covered, let base64 = jpegBase64(covered) {
                frames.append(["clip": item.clip, "t": round1(item.time), "image": base64])
            }
            let base = useVideo ? 0.85 : 0
            progress?(base + (1 - base) * Double(n + 1) / Double(max(1, times.count)))
        }
        guard !frames.isEmpty || useVideo else { throw AICutError.noFrames }
        return Input(clips: clips, frames: frames, source: useVideo ? .video : .quick, usesHeard: usesHeard)
    }

    // MARK: - 動画を小さくして預ける

    /// クリップの使う範囲を 360p ほどの mp4 にして、サーバー経由で OpenAI に預ける。返すのはサーバーの印
    private static func uploadProxy(of clip: Clip, privacy: AICutPrivacy, progress: ((Double) -> Void)?) async throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AICutProxy", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: file) }

        let asset = AVURLAsset(url: clip.url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else {
            throw AICutError.videoExportFailed
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: clip.startTime, preferredTimescale: 600),
                                        end: CMTime(seconds: clip.endTime, preferredTimescale: 600))
        session.shouldOptimizeForNetworkUse = true
        do {
            if let composition = try await privacy.videoComposition(for: asset) { session.videoComposition = composition }
            if let mix = try await privacy.audioMix(for: asset) { session.audioMix = mix }
            try await session.export(to: file, as: .mp4)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AICutError.videoExportFailed
        }
        progress?(0.4)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 1024 else { throw AICutError.videoExportFailed }
        guard size <= 90 * 1024 * 1024 else { throw AICutError.videoTooLarge }

        guard let base = AccountService.serverURL else { throw AICutError.unavailable }
        let token = AccountService.shared.sessionToken
        var request = URLRequest(url: base.appendingPathComponent("v1/autoedit/video"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        if AdsManager.usesTestAds {
            request.setValue("1", forHTTPHeaderField: "x-vm-test-build")
        }
        request.timeoutInterval = 300
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw AICutError.network(error)
        }
        progress?(1)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let errorBody = CloudAIErrorBody(data: data)
            switch status {
            case 401:
                await MainActor.run { AccountService.shared.handleSessionExpired(sentToken: token) }
                throw ScriptWriterError.sessionExpired
            case 403 where errorBody.code == "ai_cut_unavailable":
                throw AICutError.unavailable
            case 413:
                throw AICutError.videoTooLarge
            default:
                throw AICutError.server(status)
            }
        }
        struct Uploaded: Decodable { var video: String }
        guard let uploaded = try? JSONDecoder().decode(Uploaded.self, from: data), !uploaded.video.isEmpty else {
            throw ScriptWriterError.invalidResponse
        }
        return uploaded.video
    }

    private static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// 小さな JPEG(サーバーは 1 枚 60KB までの base64 を受ける)
    private static func jpegBase64(_ image: CGImage) -> String? {
        let ui = UIImage(cgImage: image)
        for quality in [0.5, 0.3, 0.15] {
            if let data = ui.jpegData(compressionQuality: quality) {
                let text = data.base64EncodedString()
                if text.count <= 58_000 { return text }
            }
        }
        return nil
    }

    private static func stillImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - サーバー

    /// 利用者の頼みごと(AI にそのまま渡す)
    struct Wishes {
        /// オーダーの文
        var order = ""
        /// 長さを AI に任せるか
        var automaticLength = false
        /// これより長くしない秒数(いまのプランで書き出せる長さ)
        var longest: Double?
        /// 必ず残す場面(元素材上の秒)
        var keeps: [AutoEditShotHint] = []
        /// 案件で言う約束の言葉・使わない言葉
        var must: [String] = []
        var avoid: [String] = []
        /// 直しのときの、今の動画の並び(元素材上の秒)。写真で見せるときだけ送る
        var current: [AutoEditShotHint] = []
    }

    /// 送る形にしたもの。答えが届かなかったら、これをそのまま送り直す
    /// (印と本文が同じなら、サーバーはもう一度ポイントを引かず、AI の答えの控えを返す)
    struct Sent {
        let id = UUID()
        let date = Date()
        /// 本文の番号が指すクリップ
        let clips: [Clip]
        /// 動画で見せるか
        let isVideo: Bool
        /// 端末の中で聞き取った言葉も渡すか
        let usesHeard: Bool
        fileprivate let body: Data
        /// 預けた動画の印
        fileprivate let videos: [String]

        /// サーバーが控えを持っている間か(1 時間で消える。預けた動画も同じ)
        var isFresh: Bool {
            #if DEBUG
            if AICutEditor.fakeServer?.hasForgotten == true { return false }
            #endif
            return Date().timeIntervalSince(date) < 40 * 60
        }

        /// 使わないまま終わったので、預けた動画を消してもらう(使った動画はサーバーが消す)
        func discard() { AICutEditor.discard(videos) }
    }

    /// 集めた内容を、送る形にする。targetSeconds: 頼まれた長さ(0 = 場面は全部残す。wishes.automaticLength なら AI が決める)。
    /// price: 押したボタンに出ていたポイント(写真で見せるとき。これより多くは引かれない)。clips: input.clips と同じ順のクリップ
    static func prepare(_ input: Input, targetSeconds: Double, wishes: Wishes, clips: [Clip], price: Int?) throws -> Sent {
        let content = payload(input, targetSeconds: targetSeconds, wishes: wishes, clipIDs: clips.map(\.id), price: price)
        let videos = input.clips.compactMap { $0["video"] as? String }
        guard let body = try? JSONSerialization.data(withJSONObject: content) else {
            discard(videos)
            throw ScriptWriterError.requestFailed(String(localized: "リクエストを作成できませんでした"))
        }
        return Sent(clips: clips, isVideo: input.source == .video, usesHeard: input.usesHeard, body: body, videos: videos)
    }

    /// サーバーに送る本文
    static func payload(_ input: Input, targetSeconds: Double, wishes: Wishes, clipIDs: [UUID], price: Int?) -> [String: Any] {
        var payload: [String: Any] = ["clips": adding(wishes.keeps, to: input.clips, clipIDs: clipIDs), "frames": input.frames,
                                      "seconds": wishes.automaticLength ? 0.0 : max(0, targetSeconds),
                                      "mode": input.source == .video ? "video" : "stills"]
        if input.source == .quick {
            payload["plan"] = "quick"
            if let price { payload["price"] = price }
            if input.usesHeard { payload["heard"] = true }
            // 動画で見せるクリップはファイルの頭が 0 秒なので、元素材の秒で書いた並びは写真のときだけ送る
            let current = wishes.current.compactMap { shot -> [Double]? in
                clipIDs.firstIndex(of: shot.clipID).map { [Double($0), round1(shot.start), round1(shot.end)] }
            }
            if !current.isEmpty { payload["current"] = current }
        }
        if wishes.automaticLength { payload["length"] = "auto" }
        if let longest = wishes.longest { payload["longest"] = longest }
        let order = Self.order(wishes.order, for: input.clips).trimmingCharacters(in: .whitespacesAndNewlines)
        if !order.isEmpty { payload["order"] = String(order.prefix(AutoEditTalk.maxOrderCharacters)) }
        if !wishes.must.isEmpty { payload["must"] = wishes.must }
        if !wishes.avoid.isEmpty { payload["avoid"] = wishes.avoid }
        if let language = Locale.preferredLanguages.first { payload["language"] = language }
        return payload
    }

    /// 送って、残す所を受け取る。
    /// エラー: AICutError、ScriptWriterError(.sessionExpired・.insufficientPoints・.invalidResponse)、CancellationError
    static func answer(to sent: Sent) async throws -> AICutPlan {
        try Task.checkCancellation()
        #if DEBUG
        if let fakeServer {
            var content = (try? JSONSerialization.jsonObject(with: sent.body)) as? [String: Any] ?? [:]
            content["request-id"] = sent.id.uuidString
            return try await fakeServer.answer(content)
        }
        #endif
        guard CloudAIGateway.usesPoints, let base = AccountService.serverURL else { throw AICutError.unavailable }

        let token = AccountService.shared.sessionToken
        var request = URLRequest(url: base.appendingPathComponent("v1/autoedit/cut"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // TestFlight 版の印(サーバーの AI_CUT = "test" の間は、これが無いと使えない)
        if AdsManager.usesTestAds {
            request.setValue("1", forHTTPHeaderField: "x-vm-test-build")
        }
        // 送り直しの印: 応答が届かずに同じ本文を送り直しても、サーバーはポイントを二重に引かない
        request.setValue(sent.id.uuidString, forHTTPHeaderField: "x-vm-request-id")
        request.httpBody = sent.body
        // 動画を見る・静止画が多いと AI が考える時間も長いので、長めに待つ
        request.timeoutInterval = sent.isVideo ? 480 : 240

        var result: (Data, URLResponse)? = nil
        for attempt in 0..<2 {
            do {
                result = try await URLSession.shared.data(for: request)
                break
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                let code = (error as? URLError)?.code
                guard attempt == 0, code == .networkConnectionLost || code == .timedOut || code == .cancelled else {
                    throw AICutError.network(error)
                }
                // ほかのアプリを開いている間に切れたときなど。つながり直すのを少し待つ
                try await Task.sleep(for: .seconds(3))
                // 長い間開いていなかったら、サーバーの控えが消えていて、もう一度引かれることがあるので、黙って送り直さない
                guard sent.isFresh else { throw AICutError.connectionLost }
            }
        }
        guard let received = result else {
            throw AICutError.connectionLost
        }
        let data = received.0
        let response = received.1
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let errorBody = CloudAIErrorBody(data: data)
            switch status {
            case 401:
                await MainActor.run { AccountService.shared.handleSessionExpired(sentToken: token) }
                throw ScriptWriterError.sessionExpired
            case 402:
                GrowthRules.blocked(.cut)
                throw ScriptWriterError.insufficientPoints
            case 403 where errorBody.code == "ai_cut_unavailable":
                throw AICutError.unavailable
            case 409 where errorBody.code == "price_changed":
                throw AICutError.priceChanged
            case 429:
                throw AICutError.busy
            case 503 where errorBody.code == "busy":
                // 前に送ったものの答えを、サーバーがまだ待っている
                throw AICutError.busy
            default:
                throw errorBody.code == "content_blocked" ? AICutError.blocked : AICutError.server(status)
            }
        }
        AccountService.shared.updatePoints(from: response)
        guard let plan = try? JSONDecoder().decode(AICutPlan.self, from: data), !plan.keep.isEmpty else {
            throw ScriptWriterError.invalidResponse
        }
        return plan
    }

    /// 注文の文にある場面の印(「clip 0: 12.0-20.0s」。元素材の秒)を、AI に見せるものの秒に直す。
    /// 動画で見せるクリップは、使う範囲だけを切り出したファイルの頭が 0 秒。写真で見せるクリップは元素材の秒のまま
    /// (サーバーの cutPayload と同じ)。長さをそろえるために途中で切れた印は、違う時刻に読めるので消す
    static func order(_ text: String, for clips: [[String: Any]]) -> String {
        var result = text.replacingOccurrences(of: #"(?m)\s*\[(?:remove )?clip \d[^\[\]\n]*$"#, with: "", options: .regularExpression)
        guard let mark = try? NSRegularExpression(pattern: #"\bclip (\d+): (\d+\.\d)-(\d+\.\d)s"#) else { return result }
        for match in mark.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            let parts = (0...3).compactMap { Range(match.range(at: $0), in: result) }
            guard parts.count == 4, let index = Int(result[parts[1]]), clips.indices.contains(index),
                  clips[index]["video"] is String, let base = clips[index]["start"] as? Double,
                  let start = Double(result[parts[2]]), let end = Double(result[parts[3]]) else { continue }
            result.replaceSubrange(parts[0], with: String(format: "clip %d: %.1f-%.1fs", locale: Locale(identifier: "en_US_POSIX"),
                                                          index, max(0, start - base), max(0, end - base)))
        }
        return result
    }

    /// クリップの一覧に、必ず残す場面を「keep: [[始まり, 終わり]]」として付ける
    static func adding(_ keeps: [AutoEditShotHint], to clips: [[String: Any]], clipIDs: [UUID]) -> [[String: Any]] {
        var result = clips
        for (index, id) in clipIDs.enumerated() where index < result.count {
            let ranges = AutoEditScenes.merged(keeps.filter { $0.clipID == id }).map { [round1($0.start), round1($0.end)] }
            if !ranges.isEmpty { result[index]["keep"] = ranges }
        }
        return result
    }

    // MARK: - 結果を編集の方針にする

    /// 残す所を planHints(shots + exclusiveShots)にし、できあがりの長さ(元素材の秒 ÷ 速度の合計)を返す。
    /// 使える所が無ければ nil
    static func hints(from plan: AICutPlan, clips: [Clip], base: AutoEditPlanHints?) -> (hints: AutoEditPlanHints, seconds: Double)? {
        var shots: [AutoEditShotHint] = []
        var seconds = 0.0
        for keep in plan.keep where keep.clip >= 0 && keep.clip < clips.count {
            let clip = clips[keep.clip]
            let start = max(clip.startTime, min(keep.start, keep.end))
            let end = min(clip.endTime, max(keep.start, keep.end))
            guard end - start >= 0.3 else { continue }
            shots.append(AutoEditShotHint(clipID: clip.id, start: start, end: end))
            seconds += (end - start) / max(clip.speed, 0.01)
        }
        guard !shots.isEmpty else { return nil }
        var hints = base ?? AutoEditPlanHints()
        hints.shots = shots
        hints.exclusiveShots = true
        hints.excludedClipIDs = []
        hints.clipOrder = []
        hints.openingClipID = nil
        hints.endingClipID = nil
        return (hints, seconds)
    }

    /// AI が「詰めずに残す」と選んだ間(話の整理で切らないように、必ず残す場面と同じ扱いにする)
    static func pauses(from plan: AICutPlan, clips: [Clip]) -> [AutoEditShotHint] {
        (plan.pauses ?? []).compactMap { pause in
            guard clips.indices.contains(pause.clip) else { return nil }
            let clip = clips[pause.clip]
            let start = max(clip.startTime, min(pause.start, pause.end))
            let end = min(clip.endTime, max(pause.start, pause.end))
            return end - start >= 0.3 ? AutoEditShotHint(clipID: clip.id, start: start, end: end) : nil
        }
    }

    /// 起承転結の名前
    static func partName(_ part: String) -> String {
        switch part {
        case "intro": return String(localized: "起")
        case "development": return String(localized: "承")
        case "climax": return String(localized: "転")
        case "ending": return String(localized: "結")
        default: return part
        }
    }

    /// できあがりのお知らせに出す一言(構成と、使ったポイント)
    static func summary(_ plan: AICutPlan) -> String {
        var lines: [String] = []
        let parts = (plan.parts ?? []).map { "\(partName($0.part)): \($0.title)" }
        if !parts.isEmpty {
            lines.append(String(localized: "AI の構成 ") + parts.joined(separator: " / "))
        }
        if let notes = plan.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            lines.append(notes.count > 120 ? String(notes.prefix(120)) + "…" : notes)
        }
        if let spent = plan.spent, spent > 0 {
            lines.append(String(localized: "AIの編集に\(spent)ポイント使いました"))
        }
        return lines.joined(separator: "\n")
    }
}
