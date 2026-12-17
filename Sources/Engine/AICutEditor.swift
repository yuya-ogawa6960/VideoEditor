import Foundation
import AVFoundation
import ImageIO
import UIKit

// =====================================================================
// おまかせ編集の「AI カット」(GPT-6.3 Astra。サーバーの POST /v1/autoedit/cut。server/src/aiCut.js)。
//   人の編集者がするカット編集を AI に任せる: 素材の中身を見て、起承転結の流れで必要な所を残し、いらない所を削る。
//   見せ方は 2 つ(画面で選ぶ。AICutSource):
//   - 動画: クリップごとに小さくした動画(360p ほど)をサーバー経由で OpenAI に預け(POST /v1/autoedit/video)、
//     Astra が動きと音を見て・聞いて決める。精度重視。動画の合計が 12 分まで(長いときは静止画にする)
//   - 静止画: 1 秒おきの小さな静止画(長い辺 320px の JPEG)。安い
//   1. collect: クリップごとの話している言葉(字幕から。元素材上の秒)と、静止画(動画のときは写真のクリップだけ)を集め、
//      動画のときは小さくした動画を預けて印を受け取る
//   2. request: サーバーに送り、残す所(クリップ番号・元素材上の秒・起承転結のどこか・理由)を受け取る
//   3. 呼ぶ側(AutoEditViews)が planHints.shots + exclusiveShots に入れて AutoEditor.build で組み立てる
//      (話の途中で切らない・揺れている所で切らない、の手直しは AutoEditor がする)
// - 値段は実際に使った AI の費用で決まる(原価 30%。サーバーの POINTS.aiCutPerDollar)。先に上限を確保し、使わなかった分は戻る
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

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "AI カットは、まだ使えません。")
        case .noFrames:
            return String(localized: "動画から静止画を取り出せませんでした。")
        case .videoExportFailed:
            return String(localized: "AI に見せる動画を作れませんでした。")
        case .videoTooLarge:
            return String(localized: "クリップが長すぎて、動画では送れませんでした。")
        case .tooManyClips:
            return String(localized: "AI カットは、クリップが \(AICutEditor.maxClips) 個までの作品で使えます。クリップを減らすか、標準のおまかせ編集を使ってください。")
        }
    }
}

/// AI カットで AI に見せるもの
enum AICutSource: String {
    /// 小さくした動画(動きと音までわかる)
    case video
    /// 1 秒おきの静止画
    case stills
}

enum AICutEditor {

    // MARK: - 使えるか・値段

    /// AI カットを選べるか(ポイントで使う設定でサインイン済み、かつ TestFlight 版。
    /// サーバーの AI_CUT を "1" にしたら、AdsManager.usesTestAds の条件を外す)
    static var isAvailable: Bool {
        CloudAIGateway.usesPoints && AdsManager.usesTestAds
    }

    /// AI の費用 1 ドルあたりのポイント(サーバーの prices.aiCutPerDollar)
    static var pointsPerDollar: Double {
        Double(AccountService.shared.price("aiCutPerDollar", default: 2040))
    }

    /// 静止画を何秒おきに取るか(1 秒おき。素材が長いほど間をあけ、480 枚ほどに収める)
    static func frameInterval(footageSeconds: Double) -> Double {
        max(1.0, footageSeconds / 480)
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

    /// 使うポイントの目安と上限(作る前の確認に出す)。サーバーと同じ値段(1M トークンで入力 8 ドル・答え 40 ドル)で見積もる。
    /// 動画は 1 秒あたり、目安 150・上限 330 トークン(サーバーの VIDEO_TOKENS_PER_SECOND_MAX)
    static func estimate(snapshot: ProjectSnapshot, source: AICutSource = .stills,
                         wishes: Wishes? = nil) -> (typical: Int, maximum: Int) {
        let useVideo = source == .video && canUseVideo(snapshot)
        let footage = videoSeconds(snapshot)
        let interval = frameInterval(footageSeconds: footage)
        var frames = 0
        for clip in snapshot.clips {
            if clip.isStill {
                frames += 1
            } else if !useVideo {
                frames += max(1, Int((clip.trimmedDuration / interval).rounded(.up)))
            }
        }
        frames = min(frames, maxFrames)
        let speech = snapshot.subtitles.reduce(0) { $0 + $1.text.count }
        let text = Double(speech + snapshot.clips.count * 60 + frames * 20)
        let video = useVideo ? footage : 0
        // 注文の文・言葉・必ず残す場面の分(サーバーの見積もりより少なく出さない)
        let typicalInput = 3000 + Double(frames) * 72 + text + video * 150
        // 送る注文が決まっているときは、その長さで数える(多く見積もって、足りるのに断らないように)
        var fixed = 4500.0
        if let wishes {
            let words = (wishes.must + wishes.avoid).reduce(0) { $0 + $1.count + 4 }
            fixed = Double(2700 + min(wishes.order.count, 500) + words + wishes.keeps.count * 12)
        }
        let maximumInput = fixed + Double(frames) * 110 + text + video * 330
        let perDollar = pointsPerDollar
        let typical = (typicalInput * 8 + 3000 * 40) / 1_000_000 * perDollar
        let maximum = (maximumInput * 8 + 8000 * 40) / 1_000_000 * perDollar
        return (max(1, Int(typical.rounded(.up))), max(1, Int(maximum.rounded(.up))))
    }

    /// 送る前の確認: 初回だけの送り先の同意と、ポイントの確認。「使う」で true
    @MainActor
    static func confirmSpend(snapshot: ProjectSnapshot, source: AICutSource, wishes: Wishes) async -> Bool {
        guard await CloudAIGateway.ensureConsent() else { return false }
        let cost = estimate(snapshot: snapshot, source: source, wishes: wishes)
        var detail: String
        if source == .video && canUseVideo(snapshot) {
            detail = String(localized: "小さくした動画(約 \(videoUploadMB(snapshot))MB)と字幕の言葉を AI(OpenAI の GPT-6.3 Astra)に送ります。動画は使い終わるとすぐ消します。Wi-Fi をおすすめします。")
        } else {
            detail = String(localized: "1 秒おきの小さな静止画と、字幕の言葉を AI(OpenAI の GPT-6.3 Astra)に送ります。動画そのものは送りません。")
        }
        if !wishes.order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !wishes.must.isEmpty || !wishes.avoid.isEmpty {
            detail += "\n" + String(localized: "オーダーの文と、案件の「必ず入れる言葉」「使わない言葉」も送ります。")
        }
        detail += "\n" + String(localized: "モザイクをかけた所は塗りつぶし、音を消したクリップは音を抜いて送ります。")
        detail += "\n" + String(localized: "ポイントは実際に AI が使った分だけ引きます(多くても \(cost.maximum)pt)。")
        if snapshot.subtitles.isEmpty && !(source == .video && canUseVideo(snapshot)) {
            detail += "\n" + String(localized: "字幕が無いため、話の中身は見ずに画で決めます。先に字幕を作ると、話の中身でも選べます。")
        }
        return await CloudAIGateway.confirmPoints(cost.typical, title: String(localized: "AI カット(GPT-6.3 Astra)"), detail: detail)
    }

    // MARK: - 送る内容を集める(端末の中だけ)

    struct Input {
        var clips: [[String: Any]]
        var frames: [[String: Any]]
        /// "video" か "stills"
        var mode: String = "stills"
    }

    /// クリップごとの言葉と、静止画を集める(動画で見せるときは、写真のクリップの静止画と、小さくした動画の印)。
    /// キャンセルされたら CancellationError
    static func collect(snapshot: ProjectSnapshot, source: AICutSource = .stills,
                        progress: ((Double) -> Void)? = nil) async throws -> Input {
        // 受け取れない数は、送る前(時間もポイントも使う前)に断る
        guard snapshot.clips.count <= maxClips else { throw AICutError.tooManyClips }
        let useVideo = source == .video && canUseVideo(snapshot)
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        // モザイクをかけた所・消した音は、AI にも見せない
        let privacies: [AICutPrivacy] = snapshot.clips.map { clip in
            AICutPrivacy(clip: clip, placement: layout.first(where: { $0.clipID == clip.id }), snapshot: snapshot)
        }
        var clips: [[String: Any]] = []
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
                var t = clip.startTime + min(step / 2, clip.trimmedDuration / 2)
                repeat {
                    times.append((index, t))
                    t += step
                } while t < clip.endTime - 0.05
            }
            return times
        }
        var times = plannedTimes(interval)
        // どのクリップからも最低 1 枚は取るので、クリップの数より少なくはならない(そこで止める)
        while times.count > max(maxFrames, snapshot.clips.count) {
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
        return Input(clips: clips, frames: frames, mode: useVideo ? "video" : "stills")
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
            if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
            throw ScriptWriterError.requestFailed(String(localized: "動画を送れませんでした: \(error.localizedDescription)"))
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
                let summary = String(localized: "動画を送れませんでした(\(status))")
                let detail = errorBody.displayMessage
                throw ScriptWriterError.requestFailed(detail.isEmpty ? summary : summary + ": " + detail)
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
        /// 必ず残す場面(元素材上の秒)
        var keeps: [AutoEditShotHint] = []
        /// 案件で言う約束の言葉・使わない言葉
        var must: [String] = []
        var avoid: [String] = []
    }

    /// 集めた内容を送り、残す所を受け取る。targetSeconds: 頼まれた長さ(0 = 場面は全部残す。wishes.automaticLength なら AI が決める)。
    /// clipIDs: input.clips と同じ順のクリップの id(必ず残す場面を番号に直すため)
    /// エラー: AICutError.unavailable、ScriptWriterError(.sessionExpired・.insufficientPoints・.requestFailed・.invalidResponse)、CancellationError
    static func request(_ input: Input, targetSeconds: Double, wishes: Wishes = Wishes(),
                        clipIDs: [UUID] = []) async throws -> AICutPlan {
        guard CloudAIGateway.usesPoints, let base = AccountService.serverURL else { throw AICutError.unavailable }
        let payloadClips = adding(wishes.keeps, to: input.clips, clipIDs: clipIDs)
        var payload: [String: Any] = ["clips": payloadClips, "frames": input.frames,
                                      "seconds": wishes.automaticLength ? 0 : max(0, targetSeconds),
                                      "mode": input.mode]
        if wishes.automaticLength { payload["length"] = "auto" }
        let order = wishes.order.trimmingCharacters(in: .whitespacesAndNewlines)
        if !order.isEmpty { payload["order"] = String(order.prefix(500)) }
        if !wishes.must.isEmpty { payload["must"] = wishes.must }
        if !wishes.avoid.isEmpty { payload["avoid"] = wishes.avoid }
        if let language = Locale.preferredLanguages.first { payload["language"] = language }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw ScriptWriterError.requestFailed(String(localized: "リクエストを作成できませんでした"))
        }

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
        request.setValue(UUID().uuidString, forHTTPHeaderField: "x-vm-request-id")
        request.httpBody = body
        // 動画を見る・静止画が多いと AI が考える時間も長いので、長めに待つ
        request.timeoutInterval = input.mode == "video" ? 480 : 240

        var result: (Data, URLResponse)? = nil
        for attempt in 0..<2 {
            do {
                result = try await URLSession.shared.data(for: request)
                break
            } catch {
                if error is CancellationError { throw CancellationError() }
                if let urlError = error as? URLError {
                    if urlError.code == .cancelled { throw CancellationError() }
                    if attempt == 0, urlError.code == .networkConnectionLost || urlError.code == .timedOut { continue }
                }
                throw ScriptWriterError.requestFailed(String(localized: "通信エラー: \(error.localizedDescription)"))
            }
        }
        guard let received = result else {
            throw ScriptWriterError.requestFailed(String(localized: "サーバーにつながりませんでした"))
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
                throw ScriptWriterError.insufficientPoints
            case 403 where errorBody.code == "ai_cut_unavailable":
                throw AICutError.unavailable
            case 429:
                throw ScriptWriterError.requestFailed(String(localized: "AI カットを続けて使いすぎました。しばらくしてからお試しください。"))
            default:
                if errorBody.code == "content_blocked" {
                    throw ScriptWriterError.requestFailed(String(localized: "この字幕の内容は AI で扱えません。"))
                }
                let summary = String(localized: "サーバーがエラーを返しました(\(status))")
                let detail = errorBody.displayMessage
                throw ScriptWriterError.requestFailed(detail.isEmpty ? summary : summary + ": " + detail)
            }
        }
        AccountService.shared.updatePoints(from: response)
        guard let plan = try? JSONDecoder().decode(AICutPlan.self, from: data), !plan.keep.isEmpty else {
            throw ScriptWriterError.invalidResponse
        }
        return plan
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
            lines.append(String(localized: "AI カットで \(spent)pt を使いました"))
        }
        return lines.joined(separator: "\n")
    }
}
