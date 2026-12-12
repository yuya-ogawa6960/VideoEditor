import Foundation
import AVFoundation
import CoreImage
import ImageIO
import UIKit
import Vision

// =====================================================================
// おまかせ編集の「AI のオーダー読み取り」(サーバーの POST /v1/autoedit/plan。server/src/index.js の autoEditPlan)。
//   「最後は夕日」「海の場面を多めに」「盛り上がる所から始めて」「手ブレは使わないで」「明るい曲で」のようなオーダーを、
//   場面の候補の短い一覧と一緒に AI に読ませ、場面の順番・必ず入れる場面・使わない場面・最初と最後の場面・曲の希望を受け取る。
//   1. describeShots: 候補の場面ごとに、真ん中のコマを端末の Vision で見て「写っているもの」の言葉を付ける(動画・画像は送らない)
//   2. requestPlan: ポイントのサーバーに送り、AutoEditAIPlan を受け取る(1 回 20pt。サーバーの POINTS.autoEditPlan)
//   3. arrange: 候補と計画から、使う場面を再生する順に選ぶ(計画が空・合わないときは今までどおり点数と撮った順)
// - ポイントで使う設定(サインイン済み)のときだけ使える。自分の OpenAI キーの設定では使わない(キーワードの読み取りだけ)
// - サーバーの AUTO_EDIT_PLANNER が "test" の間は TestFlight 版だけ(isAvailable もテスト版だけ true)
// =====================================================================

/// サーバーが返した計画(どの項目も無いことがある。id は describeShots / shotID(forIndex:) の id)
struct AutoEditAIPlan: Decodable, Equatable {
    struct Music: Decodable, Equatable {
        /// 曲を付けたいか(false は「曲はいらない」)
        var wanted: Bool?
        /// 曲の雰囲気(BGMMood の raw value。"bright"・"calm" など)
        var mood: String?
    }

    /// AutoEditStyle の raw value("documentary"・"vlog"・"short"・"family"・"howto")
    var style: String?
    /// 頼まれた長さ(秒。0 = 全部使う)
    var seconds: Double?
    /// "slow"・"normal"・"fast"
    var pace: String?
    var music: Music?
    /// 再生する順の場面の id(順番の指示があったときだけ)
    var shotOrder: [String]?
    var mustInclude: [String]?
    var exclude: [String]?
    var openingShot: String?
    var endingShot: String?
    /// AI が読み取った内容の短い文(オーダーの言語)
    var notes: String?
    /// 使ったあとの残りポイントと、今回引いたポイント(送り直しで引かなかったときは 0)
    var points: Int?
    var spent: Int?

    /// 頼まれた曲の雰囲気(サーバーは BGMMood の raw value だけを返す)
    var bgmMood: BGMMood? {
        guard music?.wanted == true, let mood = music?.mood else { return nil }
        return BGMMood(rawValue: mood)
    }

    /// 場面の選び方・順番に関わる指示があるか
    var affectsShots: Bool {
        !(shotOrder ?? []).isEmpty || !(mustInclude ?? []).isEmpty || !(exclude ?? []).isEmpty
            || openingShot != nil || endingShot != nil
    }
}

/// オーダー読み取りだけのエラー(ほかは ScriptWriterError: sessionExpired・insufficientPoints・requestFailed・invalidResponse)
enum AutoEditPlannerError: LocalizedError {
    /// この版・この設定では使えない(App Store 版でサーバーが 403 を返した・ポイントで使う設定でない)。画面は黙ってキーワードの読み取りだけにする
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "AI のオーダー読み取りは、まだ使えません。")
        }
    }
}

enum AutoEditPlanner {

    // MARK: - 使えるか・値段・確認

    /// AI のオーダー読み取りを出してよいか(ポイントで使う設定でサインイン済み、かつ TestFlight 版。
    /// サーバーの AUTO_EDIT_PLANNER を "1" にしたら、AdsManager.usesTestAds の条件を外す)
    static var isAvailable: Bool {
        CloudAIGateway.usesPoints && AdsManager.usesTestAds
    }

    /// 1 回のポイント(サーバーの /v1/me の prices.autoEditPlan。取る前はサーバーの既定と同じ 20)
    static var cost: Int {
        AccountService.shared.price("autoEditPlan", default: 20)
    }

    /// オーダーに、言葉の手がかり(AutoEditOrder)では読めない「場面の選び方・順番・曲」の指示がありそうか。
    /// true のときだけ AI に送る(長さ・スタイル・タイトルだけのオーダーでポイントを使わないように)
    static func orderNeedsPlanner(_ text: String) -> Bool {
        let order = text.precomposedStringWithCompatibilityMapping.lowercased()
        guard !order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let words: [String] = [
            // 順番・最初・最後
            "最初", "始め", "はじめ", "始ま", "冒頭", "最後", "終わり", "おわり", "締め", "ラスト", "オープニング", "エンディング", "順番", "順に", "時系列", "から始",
            // 多め・少なめ・使わない
            "多め", "多く", "たくさん", "中心", "メイン", "少なめ", "減らし", "使わない", "入れない", "いらない", "抜いて", "外して", "除いて", "なしで",
            // 場面の中身
            "場面", "シーン", "景色", "夕日", "夕焼け", "朝日", "海", "山", "空", "夜景", "花", "料理", "ご飯", "犬", "猫", "子ども", "子供", "手ブレ", "ブレ", "暗い", "盛り上が", "ハイライト",
            // 曲
            "曲", "音楽", "bgm", "明るい", "しっとり", "かっこいい", "エモい", "静か",
            // English / Español / Português
            "first", "start with", "begin", "end with", "ending", "last", "order", "more ", "less ", "without", "don't use", "no shaky", "scene", "shot", "sunset", "beach", "music", "song",
            "empez", "termin", "al final", "orden", "más ", "menos", "sin ", "escena", "atardecer", "playa", "música", "canción",
            "começ", "no final", "ordem", "mais ", "sem ", "cena", "pôr do sol", "praia", "música",
        ]
        return words.contains { order.contains($0) }
    }

    /// 送る前の確認: 初回だけの送り先の同意と、ポイントの確認。「使う」で true
    @MainActor
    static func confirmSpend() async -> Bool {
        guard await CloudAIGateway.ensureConsent() else { return false }
        return await CloudAIGateway.confirmPoints(
            cost,
            title: String(localized: "AI でオーダーを読み取る"),
            detail: String(localized: "オーダーの文と、場面ごとに写っているもの(「海」「夕日」などの言葉)・話している言葉の一部を AI に送ります。動画や写真そのものは送りません。")
        )
    }

    // MARK: - 場面の一覧(端末の中だけ)

    /// 場面の候補の元(describeShots に渡す)
    struct ShotSource {
        /// サーバーに送る id(shotID(forIndex:) で作る。arrange でも同じ id を使う)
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

    /// おまかせ編集の見どころ(HighlightSegment)から、場面の元を作る。clips はスナップショットのクリップ(並び順がクリップ番号)。
    /// speech は見どころごとの話している言葉(無ければ nil を返す)
    static func sources(for segments: [HighlightSegment], clips: [Clip],
                        speech: (HighlightSegment) -> String? = { _ in nil }) -> [ShotSource] {
        var result: [ShotSource] = []
        for (index, segment) in segments.enumerated() {
            guard let clipIndex = clips.firstIndex(where: { $0.id == segment.clipID }) else { continue }
            let clip = clips[clipIndex]
            result.append(ShotSource(id: shotID(forIndex: index), clipIndex: clipIndex,
                                     url: clip.stillImageURL ?? clip.url, isStill: clip.isStill,
                                     start: segment.start, end: segment.end, score: segment.score,
                                     speech: speech(segment)))
        }
        return result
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

    /// オーダーと場面の一覧をサーバーに送り、計画を受け取る。
    /// targetSeconds: 今の設定の長さ(0 = 全部使う。nil は送らない)。style: AutoEditStyle の raw value。
    /// 送る前の確認(confirmSpend)は呼ぶ側で済ませておく。
    /// エラー: AutoEditPlannerError.unavailable(使えない)、ScriptWriterError(.sessionExpired・.insufficientPoints・
    /// .requestFailed・.invalidResponse)、CancellationError
    static func requestPlan(order: String, targetSeconds: Double?, style: String?, shots: [Shot]) async throws -> AutoEditAIPlan {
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
        if let targetSeconds { payload["seconds"] = max(0, targetSeconds) }
        if let style, !style.isEmpty { payload["style"] = style }
        if let language = Locale.preferredLanguages.first { payload["language"] = language }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw ScriptWriterError.requestFailed(String(localized: "リクエストを作成できませんでした"))
        }

        let token = AccountService.shared.sessionToken
        var request = URLRequest(url: base.appendingPathComponent("v1/autoedit/plan"))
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
                throw ScriptWriterError.insufficientPoints
            case 403 where errorBody.code == "planner_unavailable":
                throw AutoEditPlannerError.unavailable
            case 429:
                throw ScriptWriterError.requestFailed(String(localized: "AI のオーダー読み取りを続けて使いすぎました。しばらくしてからお試しください。"))
            default:
                if errorBody.code == "content_blocked" {
                    throw ScriptWriterError.requestFailed(String(localized: "このオーダーは AI で読み取れません。言葉を変えてお試しください。"))
                }
                let summary = String(localized: "サーバーがエラーを返しました(\(status))")
                let detail = errorBody.displayMessage
                throw ScriptWriterError.requestFailed(detail.isEmpty ? summary : summary + ": " + detail)
            }
        }
        AccountService.shared.updatePoints(from: response)
        guard let plan = try? JSONDecoder().decode(AutoEditAIPlan.self, from: data) else {
            throw ScriptWriterError.invalidResponse
        }
        return plan
    }

    // MARK: - 場面を選んで並べる(計算だけ)

    /// 並べる候補
    struct Candidate: Equatable {
        /// describeShots / requestPlan で使った id
        var id: String
        /// できあがりでの長さの目安(秒)
        var duration: Double
        /// 0...1
        var score: Double
        /// 撮った順・素材の順(小さいほど先。クリップ番号 × 大きな数 + 元素材上の秒など)
        var timelineOrder: Double
    }

    /// 候補と計画から、使う場面を再生する順に選ぶ(候補の添字の配列)。
    /// - exclude の場面は使わない(全部が外れるときは exclude を無視する)
    /// - targetSeconds > 0 なら、その長さに収まるまで選ぶ。優先は 最初の場面 → 最後の場面 → mustInclude(点数の高い順)→
    ///   shotOrder の場面(その順)→ 残り(点数の高い順)。1 つも選べないときは最初の 1 つは長さを超えても入れる
    /// - targetSeconds <= 0(全部使う)なら、外す場面以外をすべて使う
    /// - 順番: shotOrder があればその順(載っていない場面は、撮った順で直前にある載っている場面のすぐ後ろ)、
    ///   無ければ撮った順。そのうえで openingShot を先頭に、endingShot を最後にする
    /// 計画が空なら、点数の高い順に選んで撮った順に並べる(今までの選び方と同じ考え方)
    static func arrange(_ candidates: [Candidate], plan: AutoEditAIPlan, targetSeconds: Double) -> [Int] {
        guard !candidates.isEmpty else { return [] }
        var indexByID: [String: Int] = [:]
        for (index, candidate) in candidates.enumerated() where indexByID[candidate.id] == nil {
            indexByID[candidate.id] = index
        }
        func indices(_ ids: [String]?) -> [Int] {
            var out: [Int] = []
            for id in ids ?? [] {
                if let index = indexByID[id], !out.contains(index) { out.append(index) }
            }
            return out
        }

        var excluded = Set(indices(plan.exclude))
        if excluded.count >= candidates.count { excluded = [] }
        let usable = candidates.indices.filter { !excluded.contains($0) }
        let opening = plan.openingShot.flatMap { indexByID[$0] }.flatMap { excluded.contains($0) ? nil : $0 }
        var ending = plan.endingShot.flatMap { indexByID[$0] }.flatMap { excluded.contains($0) ? nil : $0 }
        if ending == opening, usable.count > 1 { ending = nil }
        let order = indices(plan.shotOrder).filter { !excluded.contains($0) }
        let must = indices(plan.mustInclude).filter { !excluded.contains($0) }
            .sorted { candidates[$0].score > candidates[$1].score }

        // 選ぶ
        var chosen: [Int] = []
        var chosenSet = Set<Int>()
        if targetSeconds > 0 {
            var priority: [Int] = []
            if let opening { priority.append(opening) }
            if let ending { priority.append(ending) }
            priority += must
            priority += order
            priority += usable.sorted { candidates[$0].score > candidates[$1].score }
            var total = 0.0
            for index in priority where !chosenSet.contains(index) && !excluded.contains(index) {
                let length = max(0, candidates[index].duration)
                if chosen.isEmpty || total + length <= targetSeconds {
                    chosen.append(index)
                    chosenSet.insert(index)
                    total += length
                }
            }
        } else {
            chosen = usable
            chosenSet = Set(usable)
        }

        // 並べる
        let chronological = chosen.sorted {
            candidates[$0].timelineOrder == candidates[$1].timelineOrder ? $0 < $1
                : candidates[$0].timelineOrder < candidates[$1].timelineOrder
        }
        var arranged: [Int]
        let listed = order.filter { chosenSet.contains($0) }
        if listed.isEmpty {
            arranged = chronological
        } else {
            var rankOf: [Int: Double] = [:]
            for (rank, index) in listed.enumerated() { rankOf[index] = Double(rank) }
            var keyed: [(index: Int, rank: Double, step: Int)] = []
            var previousRank = -1.0
            var step = 0
            for index in chronological {
                if let rank = rankOf[index] {
                    previousRank = rank
                    step = 0
                    keyed.append((index, rank, 0))
                } else {
                    step += 1
                    keyed.append((index, previousRank + 0.5, step))
                }
            }
            arranged = keyed.sorted { $0.rank == $1.rank ? $0.step < $1.step : $0.rank < $1.rank }.map { $0.index }
        }
        if let opening, let position = arranged.firstIndex(of: opening) {
            arranged.remove(at: position)
            arranged.insert(opening, at: 0)
        }
        if let ending, let position = arranged.firstIndex(of: ending) {
            arranged.remove(at: position)
            arranged.append(ending)
        }
        return arranged
    }

    /// 見どころ(HighlightSegment)をそのまま並べる版。id は shotID(forIndex:)(segments の添字)。
    /// clips はスナップショットのクリップ(撮った順の目安にクリップの並びを使う)。長さは元素材上の秒(速度は見ない)
    static func arrange(_ segments: [HighlightSegment], clips: [Clip], plan: AutoEditAIPlan,
                        targetSeconds: Double) -> [HighlightSegment] {
        let candidates: [Candidate] = segments.enumerated().map { index, segment in
            let clipIndex = clips.firstIndex(where: { $0.id == segment.clipID }) ?? clips.count
            return Candidate(id: shotID(forIndex: index), duration: max(0, segment.end - segment.start),
                             score: segment.score, timelineOrder: Double(clipIndex) * 1_000_000 + segment.start)
        }
        return arrange(candidates, plan: plan, targetSeconds: targetSeconds).map { segments[$0] }
    }
}
