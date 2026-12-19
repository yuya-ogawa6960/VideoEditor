import SwiftUI

// =====================================================================
// SNS の安全エリア確認: 縦長の動画を投稿すると、アプリのボタンや説明文が動画の上に重なる。
// 字幕と画面の文字が、その重なる所に入っていないかを書き出す前に確かめる。
//   - 重なる範囲は投稿先ごとの「目安」。アプリの版や端末で変わるので、保証はしない(画面にもそう書く)
//   - 見るのは字幕と画面の文字(テキスト・テロップ)だけ。映像の中に写っている文字はわからない
//   - 縦長(9:16 に近い)動画だけ。横長・正方形は投稿先で重なり方が違うので何も言わない
//   - 端末の中だけで調べる(ポイントは使わない)
// =====================================================================

enum SafeAreaCheck {
    enum Platform: String, CaseIterable, Identifiable {
        case tiktok, reels, shorts
        var id: String { rawValue }
        var label: String {
            switch self {
                case .tiktok: return "TikTok"
                case .reels: return String(localized: "Instagram リール")
                case .shorts: return String(localized: "YouTube ショート")
            }
        }
        /// 重なる範囲の目安(画面の高さ・幅に対する割合)
        var zones: Zones {
            switch self {
                // 各社の広告向けの案内や実測の資料を参考にした目安(通常の投稿では、もう少し狭いこともある)
                case .tiktok: return Zones(top: 0.125, bottom: 0.33, right: 0.165, rightFrom: 0.44)
                case .reels: return Zones(top: 0.14, bottom: 0.35, right: 0.14, rightFrom: 0.50)
                case .shorts: return Zones(top: 0.10, bottom: 0.25, right: 0.16, rightFrom: 0.45)
            }
        }
    }

    struct Zones: Equatable {
        var top: Double
        var bottom: Double
        var right: Double
        /// 右のボタンの列が始まる高さ(上から)
        var rightFrom: Double

        func rect(_ area: Area) -> CGRect {
            switch area {
                case .top: return CGRect(x: 0, y: 0, width: 1, height: top)
                case .bottom: return CGRect(x: 0, y: 1 - bottom, width: 1, height: bottom)
                case .right: return CGRect(x: 1 - right, y: rightFrom, width: right, height: max(0, 1 - bottom - rightFrom))
            }
        }
    }

    enum Area: CaseIterable, Equatable {
        case top, bottom, right
        var note: String {
            switch self {
                case .top: return String(localized: "上の表示に重なります")
                case .bottom: return String(localized: "下の説明文やボタンに重なります")
                case .right: return String(localized: "右のボタンに重なります")
            }
        }
    }

    struct Item: Equatable {
        enum Kind: Equatable { case caption, text }
        var kind: Kind
        var time: Double
        var text: String
        /// 左上が原点の 0...1
        var rect: CGRect
    }

    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        var note: String
        var time: Double
        var rect: CGRect
    }

    /// 文字のかたまりのうち、これ以上が重なったら知らせる割合
    static let share = 0.06

    /// 置き場所を正しく求められない文字があるか(動く文字・回した文字・多すぎる字幕)。
    /// あるときは「見つかりませんでした」と言い切らない
    static func isPartial(_ snapshot: ProjectSnapshot) -> Bool {
        if snapshot.canvas.burnInSubtitles, snapshot.subtitles.count > captionLimit { return true }
        return snapshot.textClips.contains { !$0.isSticker && !$0.isMosaic && (!$0.keyframes.isEmpty || abs($0.rotation) > 0.5) }
    }
    static let textLimit = 12
    static let captionLimit = 400

    /// 縦長の動画か(9:16 に近い。4:5 や正方形は投稿先での重なり方が違うので対象外)
    static func isVertical(_ size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        return size.width / size.height < 0.62
    }

    static func areas(_ rect: CGRect, zones: Zones) -> [Area] {
        let canvas = CGRect(x: 0, y: 0, width: 1, height: 1)
        let visible = rect.standardized.intersection(canvas)
        let total = visible.width * visible.height
        guard !visible.isNull, total > 0 else { return [] }
        return Area.allCases.filter { area in
            let hit = visible.intersection(zones.rect(area))
            guard !hit.isNull else { return false }
            return Double(hit.width * hit.height / total) >= share
        }
    }

    /// 知らせる行。字幕は重なり方ごとに 1 行にまとめ(同じ位置に並ぶので)、画面の文字は 1 つずつ
    static func rows(_ items: [Item], zones: Zones) -> [Row] {
        var rows: [Row] = []
        for area in Area.allCases {
            let hits = items.filter { $0.kind == .caption && areas($0.rect, zones: zones).contains(area) }
                .sorted { $0.time < $1.time }
            guard let first = hits.first else { continue }
            rows.append(Row(id: "caption-\(area)", title: String(localized: "字幕 \(hits.count) 件"),
                            note: area.note, time: first.time, rect: first.rect))
        }
        var count = 0
        for item in items.filter({ $0.kind == .text }).sorted(by: { $0.time < $1.time }) {
            let hit = areas(item.rect, zones: zones)
            guard !hit.isEmpty, count < textLimit else { continue }
            count += 1
            let short = String(item.text.replacingOccurrences(of: "\n", with: " ").prefix(18))
            rows.append(Row(id: "text-\(count)", title: "「\(short)」",
                            note: hit.map(\.note).joined(separator: " / "), time: item.time, rect: item.rect))
        }
        return rows
    }

    /// 字幕と画面の文字の置き場所を集める(字幕は書き出しに焼き込むときだけ)
    static func items(_ snapshot: ProjectSnapshot) async -> [Item] {
        let canvas = CompositionBuilder.renderSize(for: snapshot, purpose: .preview)
        guard canvas.width >= 2, canvas.height >= 2 else { return [] }
        var items: [Item] = []
        for clip in snapshot.textClips where !clip.isSticker && !clip.isMosaic {
            guard let block = TextRenderer.blockSize(for: clip, canvasSize: canvas) else { continue }
            let scale = CGFloat(max(0.01, clip.scale))
            let center = TextRenderer.placedCenter(for: clip, canvasSize: canvas, documentary: snapshot.documentary)
            let width = block.width * scale / canvas.width
            let height = block.height * scale / canvas.height
            items.append(Item(kind: .text, time: clip.start, text: TextRenderer.visibleText(of: clip),
                              rect: CGRect(x: CGFloat(center.x) - width / 2, y: CGFloat(center.y) - height / 2,
                                           width: width, height: height)))
        }
        guard snapshot.canvas.burnInSubtitles else { return items }
        let bar = DocumentaryRenderer.letterboxBarHeight(canvasSize: canvas, style: snapshot.documentary)
        for (index, cue) in snapshot.subtitles.prefix(captionLimit).enumerated() {
            if Task.isCancelled { return [] }
            if index % 20 == 19 { await Task.yield() }
            let lines = cue.displayLines(mode: snapshot.subtitleStyle.displayMode)
            if lines.isEmpty { continue }
            guard let image = SubtitleRenderer.positioned(lines: lines, words: cue.words, originalText: cue.text,
                    time: (cue.start + cue.end) / 2, cueStart: cue.start, cueEnd: cue.end,
                    style: cue.resolvedStyle(snapshot.subtitleStyle), renderSize: canvas,
                    letterboxBar: bar, placement: cue.placement) else { continue }
            let extent = image.extent
            guard !extent.isInfinite, !extent.isEmpty else { continue }
            // CoreImage は左下が原点
            items.append(Item(kind: .caption, time: cue.start, text: cue.text,
                              rect: CGRect(x: extent.minX / canvas.width, y: 1 - extent.maxY / canvas.height,
                                           width: extent.width / canvas.width, height: extent.height / canvas.height)))
        }
        return items
    }
}

/// 書き出し画面の 1 行(縦長の動画のときだけ出す)
struct SafeAreaCheckRow: View {
    let project: EditorProject
    let onJump: ((Double) -> Void)?

    var body: some View {
        let snapshot = project.snapshot()
        if SafeAreaCheck.isVertical(CompositionBuilder.renderSize(for: snapshot, purpose: .preview)),
           !snapshot.textClips.isEmpty || !snapshot.subtitles.isEmpty {
            Section {
                NavigationLink {
                    SafeAreaCheckView(snapshot: snapshot, onJump: onJump)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("SNS の安全エリアを確認")
                                .font(.subheadline.weight(.semibold))
                            Text("字幕や文字が、投稿先のボタンや説明文に隠れないか確かめます")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "rectangle.dashed")
                    }
                    .frame(minHeight: 44, alignment: .leading)
                }
            }
        }
    }
}

struct SafeAreaCheckView: View {
    let snapshot: ProjectSnapshot
    let onJump: ((Double) -> Void)?

    @AppStorage("safeAreaPlatform") private var platformName = SafeAreaCheck.Platform.tiktok.rawValue
    @State private var items: [SafeAreaCheck.Item]?

    private var platform: SafeAreaCheck.Platform {
        SafeAreaCheck.Platform(rawValue: platformName) ?? .tiktok
    }

    var body: some View {
        let zones = platform.zones
        let rows = items.map { SafeAreaCheck.rows($0, zones: zones) }
        Form {
            Section {
                Picker("投稿先", selection: $platformName) {
                    ForEach(SafeAreaCheck.Platform.allCases) { p in
                        Text(p.label).tag(p.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                diagram(zones: zones)
                    .frame(maxWidth: .infinity)
            }
            Section {
                if let rows {
                    if rows.isEmpty {
                        if SafeAreaCheck.isPartial(snapshot) {
                            Label("確かめた範囲では見つかりませんでした。動く文字や回した文字は目で確認してください", systemImage: "eye")
                                .foregroundStyle(.yellow)
                        } else {
                            Label("重なりそうな字幕や文字は見つかりませんでした", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                    ForEach(rows) { row in
                        Button {
                            onJump?(row.time)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "\(SponsorCheck.clock(row.time))  \(row.title)")
                                    .font(.subheadline.weight(.semibold))
                                Text(row.note).font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                } else {
                    ProgressView("確認中…")
                }
            } header: {
                Text("確かめた結果")
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle("SNS の安全エリア")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard items == nil else { return }
            let found = await SafeAreaCheck.items(snapshot)
            guard !Task.isCancelled else { return }
            items = found
            Analytics.shared.track("safe_area_check")
        }
    }

    private var footer: String {
        var text = String(localized: "色の付いた所は、投稿先のボタンや説明文が重なる範囲の目安です。アプリの版や端末で変わるので、投稿前に実際の画面でも確認してください。映像の中に写っている文字は確かめられません。")
        if !snapshot.canvas.burnInSubtitles {
            text += " " + String(localized: "字幕の書き出しがオフなので、字幕は確かめていません。")
        } else if snapshot.subtitles.count > SafeAreaCheck.captionLimit {
            text += " " + String(localized: "字幕は最初の \(SafeAreaCheck.captionLimit) 件まで確かめました。")
        }
        return text
    }

    private func diagram(zones: SafeAreaCheck.Zones) -> some View {
        Canvas { context, size in
            func place(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * size.width, y: r.minY * size.height, width: r.width * size.width, height: r.height * size.height)
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.2)))
            for area in SafeAreaCheck.Area.allCases {
                context.fill(Path(place(zones.rect(area))), with: .color(.orange.opacity(0.35)))
            }
            for item in (items ?? []).prefix(80) {
                let bad = !SafeAreaCheck.areas(item.rect, zones: zones).isEmpty
                context.stroke(Path(place(item.rect)), with: .color(bad ? .red : .green), lineWidth: bad ? 2 : 1)
            }
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel(Text("投稿先のボタンや説明文が重なる範囲の図"))
    }
}
