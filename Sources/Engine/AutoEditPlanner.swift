import Foundation
import AVFoundation
import CoreImage
import ImageIO
import UIKit
import Vision

// =====================================================================
// おまかせ編集の会話で、AI に場面の一覧を読ませる係(サーバーの POST /v1/autoedit/ask。質問にするのは AutoEditTalk.askAI)。
//   1. describeShots: 場面ごとに、真ん中のコマを端末の Vision で見て「写っているもの」の言葉を付ける(動画・画像は送らない)
//   2. send: 依頼の文と一緒にポイントのサーバーに送る(1 回 20pt。サーバーの POINTS.autoEditAsk)
// - ポイントで使う設定(サインイン済み)のときだけ使える
// - サーバーの AUTO_EDIT_PLANNER が "test" の間は TestFlight 版だけ(isAvailable もテスト版だけ true)
// - 場面の順番・選び方を AI に決めさせる前の仕組み(/v1/autoedit/plan)は、古い版のためにサーバーにだけ残っている
// =====================================================================

/// 場面の一覧を読ませるときだけのエラー(ほかは ScriptWriterError: sessionExpired・insufficientPoints・requestFailed・invalidResponse)
enum AutoEditPlannerError: LocalizedError {
    /// この版・この設定では使えない(App Store 版でサーバーが 403 を返した・ポイントで使う設定でない)。画面は決まった質問だけにする
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "AI の質問は、まだ使えません。")
        }
    }
}

enum AutoEditPlanner {

    // MARK: - 使えるか・値段

    /// AI に場面の一覧を読ませてよいか(ポイントで使う設定でサインイン済み、かつ TestFlight 版。
    /// サーバーの AUTO_EDIT_PLANNER を "1" にしたら、AdsManager.usesTestAds の条件を外す)
    static var isAvailable: Bool {
        CloudAIGateway.usesPoints && AdsManager.usesTestAds
    }

    /// 1 回のポイント(サーバーの /v1/me の prices.autoEditAsk。取る前はサーバーの既定と同じ 20)
    static var cost: Int {
        AccountService.shared.price("autoEditAsk", default: 20)
    }

    // MARK: - 場面の一覧(端末の中だけ)

    /// 場面の候補の元(describeShots に渡す)
    struct ShotSource {
        /// サーバーに送る id(shotID(forIndex:) で作る)
        var id: String
        /// 何番目のクリップか(0 から)
        var clipIndex: Int
        /// コマを読むファイル(写真のクリップは stillImageURL)
        var url: URL
        var isStill: Bool
        /// 元素材上の秒
        var start: Double
        var end: Double
        /// 0...1
        var score: Double
        /// この場面で話している言葉(字幕から。無ければ nil。長いときは 120 文字に切って送る)
        var speech: String? = nil
        /// 撮った時刻(わからなければ nil。describeShots がファイルから読む)
        var recordedAt: Date? = nil
        /// 解析で分かっている印(英語。"shaky" など。Vision の言葉の前に付ける)
        var extraLabels: [String] = []
    }

    /// サーバーに送る場面
    struct Shot: Equatable {
        var id: String
        var clipIndex: Int
        var start: Double
        var end: Double
        var score: Double
        var labels: [String]
        var speech: String?
        var recordedAt: Date?
    }

    /// i 番目の候補の id("s0"・"s1"…)
    static func shotID(forIndex index: Int) -> String {
        "s\(index)"
    }

    /// 場面ごとに、真ん中のコマを Vision で見て写っているもの(確からしさ 0.3 より上の上位 5 つ)と、
    /// 暗い場面の印("dark")を付ける。撮った時刻が無ければファイルから読む。
    /// 読めない場面は言葉なしで返す(止めない)。キャンセルされたら CancellationError
    static func describeShots(_ sources: [ShotSource], progress: ((Double) -> Void)? = nil) async throws -> [Shot] {
        let context = CIContext()
        var generators: [URL: AVAssetImageGenerator] = [:]
        var recorded: [URL: Date?] = [:]
        var shots: [Shot] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            var labels = source.extraLabels
            let middle = (source.start + source.end) / 2
            var image: CGImage? = nil
            if source.isStill {
                image = stillImage(source.url)
            } else {
                let generator: AVAssetImageGenerator
                if let cached = generators[source.url] {
                    generator = cached
                } else {
                    generator = AVAssetImageGenerator(asset: AVURLAsset(url: source.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 360, height: 360)
                    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
                    generators[source.url] = generator
                }
                image = try? await generator.image(at: CMTime(seconds: max(0, middle), preferredTimescale: 600)).image
            }
            try Task.checkCancellation()
            if let image {
                for label in classify(image) where !labels.contains(label) {
                    labels.append(label)
                }
                if let luma = meanLuma(image, context: context), luma < 0.12, !labels.contains("dark") {
                    labels.append("dark")
                }
            }
            var date = source.recordedAt
            if date == nil {
                if let cached = recorded[source.url] {
                    date = cached
                } else {
                    let read: Date?
                    if source.isStill {
                        read = stillRecordedDate(source.url)
                    } else {
                        read = await movieRecordedDate(source.url)
                    }
                    recorded[source.url] = read
                    date = read
                }
            }
            shots.append(Shot(id: source.id, clipIndex: source.clipIndex, start: source.start, end: source.end,
                              score: source.score, labels: Array(labels.prefix(6)), speech: source.speech, recordedAt: date))
            progress?(Double(index + 1) / Double(max(1, sources.count)))
        }
        return shots
    }

    /// Vision の分類(上位 5 つ。確からしさ 0.3 より上)。"sunset_sunrise" は "sunset sunrise" にする
    private static func classify(_ image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        VisionCompute.prepare([request])
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        guard let observations = request.results else { return [] }
        var labels: [String] = []
        for observation in observations where observation.confidence > 0.3 {
            let name = observation.identifier.replacingOccurrences(of: "_", with: " ")
            if !name.isEmpty, !labels.contains(name) { labels.append(name) }
            if labels.count >= 5 { break }
        }
        return labels
    }

    /// 画の平均の明るさ(0...1)
    private static func meanLuma(_ image: CGImage, context: CIContext) -> Double? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return (0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])) / 255
    }

    /// 写真の小さい画(向きをそろえる)
    private static func stillImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 動画の撮った時刻(ファイルの creationDate)
    private static func movieRecordedDate(_ url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)
        guard let item = try? await asset.load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }

    /// 写真の撮った時刻(Exif の DateTimeOriginal)
    private static func stillRecordedDate(_ url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text)
    }

    // MARK: - サーバー

    /// 依頼の文と場面の一覧をサーバーの path に送り、答え(JSON)を受け取る。
    /// 送る前の同意(CloudAIGateway.ensureConsent)は呼ぶ側で済ませておく。
    /// エラー: AutoEditPlannerError.unavailable(使えない)、ScriptWriterError(.sessionExpired・.insufficientPoints・
    /// .requestFailed・.invalidResponse)、CancellationError
    static func send(
        path: String,
        order: String,
        shots: [Shot],
        askAssets: [UUID]? = nil,
        wantsProposal: Bool = false
    ) async throws -> Data {
        guard CloudAIGateway.usesPoints, let base = AccountService.serverURL else { throw AutoEditPlannerError.unavailable }
        let text = order.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !shots.isEmpty else { throw ScriptWriterError.invalidResponse }

        let iso = ISO8601DateFormatter()
        var list: [[String: Any]] = []
        for shot in shots.prefix(150) {
            var item: [String: Any] = [
                "id": shot.id,
                "clip": shot.clipIndex,
                "start": (shot.start * 10).rounded() / 10,
                "end": (shot.end * 10).rounded() / 10,
                "score": (min(max(shot.score, 0), 1) * 100).rounded() / 100,
                "labels": shot.labels,
            ]
            if let speech = shot.speech?.trimmingCharacters(in: .whitespacesAndNewlines), !speech.isEmpty {
                item["speech"] = String(speech.prefix(120))
            }
            if let date = shot.recordedAt { item["recorded"] = iso.string(from: date) }
            list.append(item)
        }
        var payload: [String: Any] = ["order": String(text.prefix(500)), "shots": list]

        if path == "v1/autoedit/ask", let askAssets {
            guard !askAssets.isEmpty,
            askAssets.count <= AICutEditor.maxClips else {
                throw ScriptWriterError.invalidResponse
            }

            payload["askAssets"] = askAssets.map(\.uuidString)
            if wantsProposal { payload["wantsProposal"] = true }
        }
        if let language = Locale.preferredLanguages.first { payload["language"] = language }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw ScriptWriterError.requestFailed(String(localized: "リクエストを作成できませんでした"))
        }

        let token = AccountService.shared.sessionToken
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // TestFlight 版の印(サーバーの AUTO_EDIT_PLANNER = "test" の間は、これが無いと使えない)
        if AdsManager.usesTestAds {
            request.setValue("1", forHTTPHeaderField: "x-vm-test-build")
        }
        // 送り直しの印: 応答が届かずに同じ本文を送り直しても、サーバーはポイントを二重に引かない
        request.setValue(UUID().uuidString, forHTTPHeaderField: "x-vm-request-id")
        request.httpBody = body
        request.timeoutInterval = 60

        var result: (Data, URLResponse)? = nil
        for attempt in 0..<2 {
            do {
                result = try await URLSession.shared.data(for: request)
                break
            } catch {
                if error is CancellationError { throw CancellationError() }
                if let urlError = error as? URLError {
                    if urlError.code == .cancelled { throw CancellationError() }
                    // 途中で切れた・時間切れは 1 回だけ同じ印・同じ本文で送り直す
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
            GrowthRules.blocked(path == "v1/autoedit/ask" ? .ask : .plan)
            throw ScriptWriterError.insufficientPoints
            case 403 where errorBody.code == "planner_unavailable":
                throw AutoEditPlannerError.unavailable
            case 429:
                throw ScriptWriterError.requestFailed(String(localized: "AI の質問を続けて使いすぎました。しばらくしてからお試しください。"))
            default:
                if errorBody.code == "content_blocked" {
                    throw ScriptWriterError.requestFailed(String(localized: "この依頼は AI で読み取れません。言葉を変えてお試しください。"))
                }
                let summary = String(localized: "サーバーがエラーを返しました(\(status))")
                let detail = errorBody.displayMessage
                throw ScriptWriterError.requestFailed(detail.isEmpty ? summary : summary + ": " + detail)
            }
        }
        AccountService.shared.updatePoints(from: response)
        return data
    }
}
