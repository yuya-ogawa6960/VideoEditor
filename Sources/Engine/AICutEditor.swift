import Foundation
import AVFoundation
import ImageIO
import UIKit

// =====================================================================
// おまかせ編集の「AI カット」(GPT-6.3 Astra。サーバーの POST /v1/autoedit/cut。server/src/aiCut.js)。
//   人の編集者がするカット編集を AI に任せる: 素材の中身を見て、起承転結の流れで必要な所を残し、いらない所を削る。
//   1. collect: クリップごとの話している言葉(字幕から。元素材上の秒)と、数秒おきの小さな静止画(長い辺 320px の JPEG)を集める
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

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "AI カットは、まだ使えません。")
        case .noFrames:
            return String(localized: "動画から静止画を取り出せませんでした。")
        }
    }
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

    /// 静止画を何秒おきに取るか(素材が長いほど間をあけ、240 枚ほどに収める)
    static func frameInterval(footageSeconds: Double) -> Double {
        max(2.0, footageSeconds / 240)
    }

    /// 送る静止画の枚数の上限(サーバーの CUT_MAX_FRAMES より少し少なく)
    static let maxFrames = 280

    /// 使うポイントの目安と上限(作る前の確認に出す)。サーバーと同じ値段(1M トークンで入力 8 ドル・答え 40 ドル)で見積もる
    static func estimate(snapshot: ProjectSnapshot) -> (typical: Int, maximum: Int) {
        let footage = snapshot.clips.reduce(0) { $0 + ($1.isStill ? 0 : $1.trimmedDuration) }
        let interval = frameInterval(footageSeconds: footage)
        var frames = 0
        for clip in snapshot.clips {
            frames += clip.isStill ? 1 : max(1, Int((clip.trimmedDuration / interval).rounded(.up)))
        }
        frames = min(frames, maxFrames)
        let speech = snapshot.subtitles.reduce(0) { $0 + $1.text.count }
        let text = Double(speech + snapshot.clips.count * 40 + frames * 20)
        let typicalInput = 2500 + Double(frames) * 72 + text
        let maximumInput = 2500 + Double(frames) * 110 + text
        let perDollar = pointsPerDollar
        let typical = (typicalInput * 8 + 3000 * 40) / 1_000_000 * perDollar
        let maximum = (maximumInput * 8 + 8000 * 40) / 1_000_000 * perDollar
        return (max(1, Int(typical.rounded(.up))), max(1, Int(maximum.rounded(.up))))
    }

    /// 送る前の確認: 初回だけの送り先の同意と、ポイントの確認。「使う」で true
    @MainActor
    static func confirmSpend(snapshot: ProjectSnapshot) async -> Bool {
        guard await CloudAIGateway.ensureConsent() else { return false }
        let cost = estimate(snapshot: snapshot)
        var detail = String(localized: "数秒おきの小さな静止画と、字幕の言葉を AI(OpenAI の GPT-6.3 Astra)に送ります。動画そのものは送りません。")
        detail += "\n" + String(localized: "ポイントは実際に AI が使った分だけ引きます(多くても \(cost.maximum)pt)。")
        if snapshot.subtitles.isEmpty {
            detail += "\n" + String(localized: "字幕が無いため、話の中身は見ずに画で決めます。先に字幕を作ると、話の中身でも選べます。")
        }
        return await CloudAIGateway.confirmPoints(cost.typical, title: String(localized: "AI カット(GPT-6.3 Astra)"), detail: detail)
    }

    // MARK: - 送る内容を集める(端末の中だけ)

    struct Input {
        var clips: [[String: Any]]
        var frames: [[String: Any]]
    }

    /// クリップごとの言葉と、数秒おきの静止画を集める。キャンセルされたら CancellationError
    static func collect(snapshot: ProjectSnapshot, progress: ((Double) -> Void)? = nil) async throws -> Input {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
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

        // 静止画を取る時刻(クリップ番号と元素材上の秒)
        let footage = snapshot.clips.reduce(0) { $0 + ($1.isStill ? 0 : $1.trimmedDuration) }
        var interval = frameInterval(footageSeconds: footage)
        func plannedTimes(_ step: Double) -> [(clip: Int, time: Double)] {
            var times: [(clip: Int, time: Double)] = []
            for (index, clip) in snapshot.clips.enumerated() {
                if clip.isStill {
                    times.append((index, clip.startTime))
                    continue
                }
                var t = clip.startTime + min(step / 2, clip.trimmedDuration / 2)
                repeat {
                    times.append((index, t))
                    t += step
                } while t < clip.endTime - 0.05
            }
            return times
        }
        var times = plannedTimes(interval)
        while times.count > maxFrames {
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
            if let image, let base64 = jpegBase64(image) {
                frames.append(["clip": item.clip, "t": round1(item.time), "image": base64])
            }
            progress?(Double(n + 1) / Double(max(1, times.count)))
        }
        guard !frames.isEmpty else { throw AICutError.noFrames }
        return Input(clips: clips, frames: frames)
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

    /// 集めた内容を送り、残す所を受け取る。targetSeconds: 頼まれた長さ(0 = AI が決める)。
    /// エラー: AICutError.unavailable、ScriptWriterError(.sessionExpired・.insufficientPoints・.requestFailed・.invalidResponse)、CancellationError
    static func request(_ input: Input, targetSeconds: Double) async throws -> AICutPlan {
        guard CloudAIGateway.usesPoints, let base = AccountService.serverURL else { throw AICutError.unavailable }
        var payload: [String: Any] = ["clips": input.clips, "frames": input.frames, "seconds": max(0, targetSeconds)]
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
        // 静止画が多いと AI が考える時間も長いので、長めに待つ
        request.timeoutInterval = 240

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
