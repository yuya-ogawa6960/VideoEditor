import SwiftUI

// MARK: - 型の書き出し設定
//
// 型に、いつもの書き出し設定(画質・fps・形式など)を一緒に覚えさせる。
// 型で作った作品の書き出し画面で、1 回押すだけでその設定にできる。
// 勝手には変えない。比率と HDR は作品ごとのものなので、ここでは扱わない。

struct VideoPatternExport: Codable, Equatable {
    var resolution: String
    var quality: String
    var frameRate: Int
    var codec: String
    var fileFormat: String
    var burnInSubtitles: Bool
    var bitrateMbps: Double?
    var audioBitrateKbps: Int

    init(_ canvas: CanvasSettings) {
        resolution = canvas.resolution.rawValue
        quality = canvas.quality.rawValue
        frameRate = canvas.frameRate
        codec = canvas.codec.rawValue
        fileFormat = canvas.fileFormat.rawValue
        burnInSubtitles = canvas.burnInSubtitles
        bitrateMbps = canvas.bitrateMbps
        audioBitrateKbps = canvas.audioBitrateKbps
    }

    /// 保存した値が読めないとき(将来の版で増えた値など)は、いまの初期値を使う
    private var savedResolution: ResolutionCap { ResolutionCap(rawValue: resolution) ?? CanvasSettings().resolution }

    /// この設定にした書き出し設定を返す。画質はプランの上限までに下げる。
    func applied(to canvas: CanvasSettings, cap limit: ResolutionCap) -> CanvasSettings {
        let base = CanvasSettings()
        var next = canvas
        next.resolution = savedResolution.capped(at: limit)
        next.quality = ExportQuality(rawValue: quality) ?? base.quality
        next.frameRate = (1...120).contains(frameRate) ? frameRate : base.frameRate
        next.codec = ExportCodec(rawValue: codec) ?? base.codec
        next.fileFormat = ExportFileFormat(rawValue: fileFormat) ?? base.fileFormat
        next.burnInSubtitles = burnInSubtitles
        if let rate = bitrateMbps, rate.isFinite, rate > 0 {
            next.bitrateMbps = rate
        } else {
            next.bitrateMbps = nil
        }
        next.audioBitrateKbps = (32...512).contains(audioBitrateKbps) ? audioBitrateKbps : base.audioBitrateKbps
        return next
    }

    /// いまの書き出し設定が、もうこの設定になっているか
    func matches(_ canvas: CanvasSettings, cap limit: ResolutionCap) -> Bool {
        applied(to: canvas, cap: limit) == canvas
    }

    /// 「1080p・30fps・標準・MP4」のような短い説明
    func summary(cap limit: ResolutionCap) -> String {
        let canvas = applied(to: CanvasSettings(), cap: limit)
        var parts = [
            canvas.resolution.displayName,
            "\(canvas.frameRate)fps",
            canvas.quality.displayName,
            canvas.fileFormat.displayName
        ]
        if !canvas.burnInSubtitles {
            parts.append(String(localized: "字幕は焼き込まない"))
        }
        return parts.joined(separator: "・")
    }

    /// 書き出し画面に出す型(型で作った作品で、型が書き出し設定を持っていて、まだその設定になっていないとき)
    static func offer(
        pattern: VideoPattern?,
        canvas: CanvasSettings,
        cap limit: ResolutionCap
    ) -> VideoPatternExport? {
        guard let pattern, pattern.captionOnly != true, let saved = pattern.export,
              !saved.matches(canvas, cap: limit) else { return nil }
        return saved
    }
}

// MARK: - 書き出し画面に出す行

struct VideoPatternExportRow: View {
    let project: EditorProject
    let cap: ResolutionCap
    /// 押して設定を変えたあとに呼ぶ(解像度を手で選んだ作品として覚えさせる)
    let onApply: () -> Void

    @State private var appliedName: String?

    private var pattern: VideoPattern? {
        guard let id = project.autoEditReport?.recipe?.patternID else { return nil }
        return VideoPatternStore.shared.item(id: id)
    }

    var body: some View {
        if let pattern,
           let saved = VideoPatternExport.offer(pattern: pattern, canvas: project.canvas, cap: cap) {
            Section {
                Button {
                    EditorHaptics.tap()
                    project.canvas = saved.applied(to: project.canvas, cap: cap)
                    appliedName = pattern.name
                    onApply()
                    Analytics.shared.track("style_export_apply")
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("「\(pattern.name)」の書き出し設定にする")
                                .font(.subheadline.weight(.semibold))
                            Text(verbatim: saved.summary(cap: cap))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "square.and.arrow.up.on.square")
                    }
                }
            } footer: {
                Text("この型を保存したときの画質や形式に、まとめて合わせます。比率は変わりません。")
            }
        } else if let appliedName, pattern?.export?.matches(project.canvas, cap: cap) == true {
            // 反映したあとで設定を変えたら、上の「〜の書き出し設定にする」に戻る
            Section {
                Label("「\(appliedName)」の書き出し設定にしました", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
