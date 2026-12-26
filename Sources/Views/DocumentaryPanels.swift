import SwiftUI
import UIKit
import AVFoundation
import Observation

// =====================================================================
// ドキュメンタリー風演出のための下部パネル
//   - EditorDocumentaryPanel : 全体の色味・黒帯・フェード・ダッキングなど
//   - EditorTitleCardPanel   : 章タイトル 1 件の編集 + 一覧
//   - EditorLowerThirdPanel  : テロップ 1 件の編集 + 一覧
// =====================================================================

// MARK: - 共通部品

/// パネル内の小見出し
private struct DocumentarySectionTitle: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(VM.Palette.textSecondary)
    }
}

/// ラベルつきの 1 行テキスト入力
private struct DocumentaryTextFieldRow: View {
    let title: String
    let placeholder: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DocumentarySectionTitle(title: title)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .padding(8)
                .background(BrandStyle.surfaceStrong, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.chip))
        }
    }
}

/// 一覧の 1 行(時刻 + 本文)。選択中は白背景
private struct DocumentaryListRow: View {
    let time: Double
    let text: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            HStack(spacing: 10) {
                Text(EditorTimeFormat.short(time))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? VM.Palette.onInk.opacity(0.7) : VM.Palette.ink.opacity(0.7))
                Text(text.isEmpty ? String(localized: "(空)") : text)
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? VM.Palette.onInk : VM.Palette.ink)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.onInk.opacity(0.7))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isSelected ? VM.Palette.ink : VM.Palette.panelCard,
                        in: RoundedRectangle(cornerRadius: BrandStyle.Radius.chip))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 「再生位置から始める」「削除」の 2 ボタン行
private struct DocumentaryActionRow: View {
    let onMoveToPlayhead: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                EditorHaptics.tap()
                onMoveToPlayhead()
            } label: {
                Label("再生位置から始める", systemImage: "arrow.right.to.line")
                    .font(VM.Font.label(.footnote))
                    .foregroundStyle(VM.Palette.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(BrandStyle.surfaceStrong, in: VM.pill)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                EditorHaptics.tap()
                onDelete()
            } label: {
                Label("削除", systemImage: "trash")
                    .font(VM.Font.label(.footnote))
                    .foregroundStyle(VM.Palette.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(VM.Palette.danger.opacity(0.15), in: VM.pill)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// 操作の下に出す 1 行の説明(やさしい言葉で)
private struct DocumentaryHint: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private func percentText(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

private func secondsText(_ value: Double) -> String {
    String(localized: "\(String(format: "%.1f", value)) 秒")
}

// MARK: - ドキュメンタリー(全体演出)

struct EditorDocumentaryPanel: View {
    @Bindable var project: EditorProject
    /// 見本に使う再生位置のコマを取るため(なければ先頭クリップのサムネイル)
    var player: PlayerController? = nil

    @State private var previews = DocumentaryPreviews()
    @State private var isLoadingPreviews = false
    /// 強さを動かしている間、beginInteraction を呼んだままか
    @State private var holdsInteraction = false

    /// 「おまかせ」で適用する設定
    static var recommendedStyle: DocumentaryStyle {
        var style = DocumentaryStyle()
        style.look = .documentary
        style.lookIntensity = 0.85
        style.letterbox = true
        style.filmGrain = 0
        style.vignette = 0
        style.fadeFromToBlack = true
        style.dipToBlackBetweenClips = false
        style.autoDucking = true
        style.duckingLevel = 0.3
        return style
    }

    /// 「リセット」で適用する設定(演出をすべてオフ)
    private static var offStyle: DocumentaryStyle {
        var style = DocumentaryStyle()
        style.look = .none
        style.letterbox = false
        style.filmGrain = 0
        style.vignette = 0
        style.fadeFromToBlack = false
        style.dipToBlackBetweenClips = false
        style.autoDucking = false
        return style
    }

    /// 色の強さ。合成の作り直しを待たずに、いまの映像へそのまま入れる
    private var lookIntensity: Binding<Double> {
        Binding(get: { project.documentary.lookIntensity },
                set: { value in
                    project.documentary.lookIntensity = value
                    player?.setLiveLookIntensity(value)
                })
    }

    /// 強さを動かしている間は合成を作り直さない(離したら 1 回だけ作り直す)
    private func setEditing(_ editing: Bool) {
        guard editing != holdsInteraction, let player else { return }
        holdsInteraction = editing
        if editing {
            player.beginInteraction(cancelPendingRebuild: true)
        } else {
            player.endInteraction()
        }
    }

    private var duckingPercent: String {
        "\(Int((Double(project.documentary.duckingLevel) * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // おまかせ
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    EditorHaptics.tap()
                    var style = Self.recommendedStyle
                    // 縦長・正方形の画面では上下の黒帯を付けない(9:16 では映像の約 4 分の 3 が隠れるため。AutoEditor.isWideCanvas)
                    if !AutoEditor.isWideCanvas(project.snapshot()) {
                        style.letterbox = false
                    }
                    project.documentary = style
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 18, weight: .semibold))
                        Text("おまかせでドキュメンタリー風にする")
                            .font(VM.Font.label(.subheadline, .bold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(VM.Palette.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(VM.Palette.accent, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card))
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    EditorChip(title: String(localized: "すべてオフ"),
                               isSelected: false) {
                        project.documentary = Self.offStyle
                    }
                    Spacer()
                    if project.documentary.isActive {
                        Text("適用中")
                            .font(.caption2)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                }
            }

            // 色(再生位置のコマに色をかけた見本から選ぶ)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    DocumentarySectionTitle(title: String(localized: "色"))
                    Spacer()
                    Button {
                        EditorHaptics.tap()
                        reloadPreviews()
                    } label: {
                        Label("いまのコマで見本を更新", systemImage: "arrow.clockwise")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .disabled(isLoadingPreviews)
                }
                // 強さは見本の上に置く(パネルが低い iPhone でも、スクロールせずに見えるように)
                EditorSliderRow(title: String(localized: "強さ"),
                                value: lookIntensity,
                                range: 0...1,
                                display: percentText(project.documentary.lookIntensity),
                                onEditingChanged: setEditing)
                    .disabled(project.documentary.look == .none)
                    .opacity(project.documentary.look == .none ? 0.4 : 1)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LookPreset.allCases) { preset in
                            EditorVisualTile(title: preset.displayName,
                                             isSelected: project.documentary.look == preset) {
                                project.documentary.look = preset
                                // 強さを 0 にしたまま選び直すと何も変わって見えないので、ふつうの強さに戻す
                                if preset != .none, project.documentary.lookIntensity <= 0.01 {
                                    project.documentary.lookIntensity = 0.85
                                }
                            } preview: {
                                DocumentaryFrameTile(image: previews.looks[preset] ?? previews.base)
                            }
                        }
                    }
                }
            }

            // 画面演出(タップでオン・オフ。見本つき)
            VStack(alignment: .leading, spacing: 10) {
                DocumentarySectionTitle(title: String(localized: "画面"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        EditorVisualTile(title: String(localized: "上下の黒帯"),
                                         isSelected: project.documentary.letterbox) {
                            project.documentary.letterbox.toggle()
                        } preview: {
                            DocumentaryFrameTile(image: previews.base)
                                .overlay(alignment: .top) { Color.black.frame(height: 9) }
                                .overlay(alignment: .bottom) { Color.black.frame(height: 9) }
                        }
                        EditorVisualTile(title: String(localized: "最初と最後を黒から"),
                                         isSelected: project.documentary.fadeFromToBlack) {
                            project.documentary.fadeFromToBlack.toggle()
                        } preview: {
                            DocumentaryFrameTile(image: previews.base)
                                .overlay {
                                    LinearGradient(colors: [.black, .black.opacity(0)],
                                                   startPoint: .leading,
                                                   endPoint: UnitPoint(x: 0.65, y: 0.5))
                                }
                        }
                        EditorVisualTile(title: String(localized: "つなぎ目を一瞬黒に"),
                                         isSelected: project.documentary.dipToBlackBetweenClips) {
                            project.documentary.dipToBlackBetweenClips.toggle()
                        } preview: {
                            HStack(spacing: 0) {
                                DocumentaryFrameTile(image: previews.base)
                                    .clipped()
                                Color.black.frame(width: 8)
                                DocumentaryFrameTile(image: previews.base)
                                    .clipped()
                            }
                        }
                    }
                }

                // ざらつき・四すみは見本(オフ / 弱め / ふつう / 強め)から選ぶ
                DocumentarySectionTitle(title: String(localized: "フィルムのざらつき"))
                levelTiles(current: project.documentary.filmGrain, images: previews.grain) { value in
                    project.documentary.filmGrain = value
                }

                DocumentarySectionTitle(title: String(localized: "四すみを暗く"))
                levelTiles(current: project.documentary.vignette, images: previews.vignette) { value in
                    project.documentary.vignette = value
                }
            }

            // 音
            VStack(alignment: .leading, spacing: 10) {
                DocumentarySectionTitle(title: String(localized: "音"))
                Toggle("話している間 BGM を下げる", isOn: $project.documentary.autoDucking)
                    .font(.subheadline)
                    .tint(VM.Palette.accent)
                EditorSliderRow(title: String(localized: "下げたときの大きさ"),
                                value: $project.documentary.duckingLevel,
                                range: 0.1...0.8,
                                display: duckingPercent)
                    .disabled(!project.documentary.autoDucking)
                    .opacity(project.documentary.autoDucking ? 1 : 0.4)
            }
        }
        .padding(.top, 6)
        .onAppear { reloadPreviews() }
        .onDisappear { setEditing(false) }
    }

    // MARK: 見本

    /// 強さの見本(オフ / 弱め / ふつう / 強め)。タップでその強さにする
    private func levelTiles(current: Double, images: [Int: UIImage],
                            set: @escaping (Double) -> Void) -> some View {
        let selectedIndex = DocumentaryPreviews.nearestLevel(current)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(DocumentaryPreviews.levels.enumerated()), id: \.offset) { index, level in
                    EditorVisualTile(title: level.name, isSelected: index == selectedIndex) {
                        set(level.value)
                    } preview: {
                        DocumentaryFrameTile(image: images[index] ?? previews.base)
                    }
                }
            }
        }
    }

    /// 再生位置のコマを取り、色味・ざらつき・四すみの見本を作り直す
    private func reloadPreviews() {
        guard !isLoadingPreviews else { return }
        let time = player?.currentTime ?? 0
        var clip: Clip? = project.clips.first
        var sourceTime: Double = clip?.startTime ?? 0
        if let location = project.locate(timelineTime: time), location.index < project.clips.count {
            clip = project.clips[location.index]
            sourceTime = location.sourceTime
        }
        guard let clip else {
            previews = DocumentaryPreviews()
            return
        }
        isLoadingPreviews = true
        Task {
            let base = await DocumentaryPreviewSource.frame(clip: clip, sourceTime: sourceTime)
            let built = await Task.detached(priority: .userInitiated) {
                DocumentaryPreviews.build(from: base)
            }.value
            previews = built
            isLoadingPreviews = false
        }
    }
}

/// 「全体の仕上げ」の見本画像(元のコマ、色味ごと、ざらつき・四すみの強さごと)
struct DocumentaryPreviews {
    var base: UIImage?
    var looks: [LookPreset: UIImage] = [:]
    var grain: [Int: UIImage] = [:]
    var vignette: [Int: UIImage] = [:]

    static let levels: [(name: String, value: Double)] = [(String(localized: "オフ"), 0), (String(localized: "弱め"), 0.35), (String(localized: "ふつう"), 0.7), (String(localized: "強め"), 1)]

    /// スライダーの値にいちばん近い見本の番号(0 はオフだけ)
    static func nearestLevel(_ value: Double) -> Int {
        if value <= 0.001 { return 0 }
        var best = 1
        var bestDistance = Double.infinity
        for (index, level) in levels.enumerated() where index > 0 {
            let distance = abs(level.value - value)
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }

    static func build(from base: UIImage?) -> DocumentaryPreviews {
        var result = DocumentaryPreviews(base: base)
        guard let base else { return result }
        for look in LookPreset.allCases {
            result.looks[look] = look == .none ? base : (FilterEngine.previewLook(base, look: look, intensity: 1) ?? base)
        }
        for (index, level) in levels.enumerated() {
            if index == 0 {
                result.grain[index] = base
                result.vignette[index] = base
            } else {
                result.grain[index] = FilterEngine.previewTexture(base, grain: level.value, vignette: 0) ?? base
                result.vignette[index] = FilterEngine.previewTexture(base, grain: 0, vignette: level.value) ?? base
            }
        }
        return result
    }
}

/// 見本用に、クリップの元素材から 1 コマ取り出す(小さめ)
enum DocumentaryPreviewSource {
    static func frame(clip: Clip, sourceTime: Double) async -> UIImage? {
        if let still = clip.stillImageURL, let image = UIImage(contentsOfFile: still.path) {
            return await image.byPreparingThumbnail(ofSize: fitSize(image.size, max: 360)) ?? clip.thumbnail
        }
        let asset = AVURLAsset(url: clip.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let time = CMTime(seconds: max(0, sourceTime), preferredTimescale: 600)
        if let cg = try? await generator.image(at: time).image {
            return UIImage(cgImage: cg)
        }
        return clip.thumbnail
    }

    private static func fitSize(_ size: CGSize, max limit: CGFloat) -> CGSize {
        let longest = Swift.max(size.width, size.height, 1)
        let scale = Swift.min(1, limit / longest)
        return CGSize(width: Swift.max(1, size.width * scale), height: Swift.max(1, size.height * scale))
    }
}

/// 見本のタイル(1 コマ)。EditorVisualTile の枠(縦長)いっぱいに切り抜く
private struct DocumentaryFrameTile: View {
    let image: UIImage?

    var body: some View {
        ZStack {
            BrandStyle.surfaceStrong
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 14))
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - 章タイトル

struct EditorTitleCardPanel: View {
    @Bindable var project: EditorProject
    let player: PlayerController
    /// 編集中のカード。見つからない(削除済みなど)なら nil
    let card: Binding<TitleCard>?
    /// 一覧でタップされたとき
    let onSelect: (UUID) -> Void
    /// 削除ボタン
    let onDelete: (UUID) -> Void

    private var sortedCards: [TitleCard] {
        project.titleCards.sorted { $0.start < $1.start }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let card {
                editor(card)
            } else {
                Text("章タイトルが見つかりません。下の一覧から選んでください。")
                    .font(.footnote)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                DocumentarySectionTitle(title: String(localized: "章タイトル一覧"))
                if sortedCards.isEmpty {
                    Text("章タイトルはまだありません")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(sortedCards) { item in
                            DocumentaryListRow(time: item.start,
                                               text: listText(item),
                                               isSelected: card?.wrappedValue.id == item.id) {
                                onSelect(item.id)
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, 6)
    }

    private func listText(_ item: TitleCard) -> String {
        let heading = item.heading.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if heading.isEmpty { return title }
        if title.isEmpty { return heading }
        return "\(heading)  \(title)"
    }

    @ViewBuilder
    private func editor(_ card: Binding<TitleCard>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(MediaTimeText.precise(card.wrappedValue.start)) – \(MediaTimeText.precise(card.wrappedValue.end))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(VM.Palette.textSecondary)

            DocumentaryTextFieldRow(title: String(localized: "見出し"), placeholder: String(localized: "例: 第1章"), text: card.heading)
            DocumentaryTextFieldRow(title: String(localized: "タイトル"), placeholder: String(localized: "例: はじまり"), text: card.title)

            EditorSliderRow(title: String(localized: "長さ"),
                            value: card.duration,
                            range: 1.5...8,
                            display: secondsText(card.wrappedValue.duration))
            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    card.wrappedValue.duration = 3
                }
            }

            Toggle("黒背景(映像を隠す)", isOn: card.opaqueBackground)
                .font(.subheadline)
                .tint(VM.Palette.accent)

            DocumentaryActionRow(onMoveToPlayhead: {
                // 動画の終わりにいるときは、長さが収まる所まで戻す(終わりちょうどに置くと、どこにも映らない)
                let latest: Double = max(0, project.layoutDuration - card.wrappedValue.duration)
                card.wrappedValue.start = max(0, min(player.currentTime, latest))
            }, onDelete: {
                onDelete(card.wrappedValue.id)
            })
        }
    }
}

// MARK: - テロップ

struct EditorLowerThirdPanel: View {
    @Bindable var project: EditorProject
    let player: PlayerController
    /// 編集中のテロップ。見つからない(削除済みなど)なら nil
    let item: Binding<LowerThird>?
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void

    private var sortedItems: [LowerThird] {
        project.lowerThirds.sorted { $0.start < $1.start }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let item {
                editor(item)
            } else {
                Text("テロップが見つかりません。下の一覧から選んでください。")
                    .font(.footnote)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                DocumentarySectionTitle(title: String(localized: "テロップ一覧"))
                if sortedItems.isEmpty {
                    Text("テロップはまだありません")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(sortedItems) { entry in
                            DocumentaryListRow(time: entry.start,
                                               text: listText(entry),
                                               isSelected: item?.wrappedValue.id == entry.id) {
                                onSelect(entry.id)
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, 6)
    }

    private func listText(_ entry: LowerThird) -> String {
        let primary = entry.primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = entry.secondary.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "[\(entry.kind.displayName)] "
        if primary.isEmpty { return prefix + secondary }
        if secondary.isEmpty { return prefix + primary }
        return prefix + "\(primary) / \(secondary)"
    }

    private func primaryLabel(_ kind: CaptionKind) -> String {
        switch kind {
        case .nameplate: return String(localized: "名前")
        case .location: return String(localized: "場所")
        }
    }

    private func secondaryLabel(_ kind: CaptionKind) -> String {
        switch kind {
        case .nameplate: return String(localized: "肩書き")
        case .location: return String(localized: "日付")
        }
    }

    @ViewBuilder
    private func editor(_ item: Binding<LowerThird>) -> some View {
        let kind = item.wrappedValue.kind
        VStack(alignment: .leading, spacing: 12) {
            Text("\(MediaTimeText.precise(item.wrappedValue.start)) – \(MediaTimeText.precise(item.wrappedValue.end))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(VM.Palette.textSecondary)

            VStack(alignment: .leading, spacing: 4) {
                DocumentarySectionTitle(title: String(localized: "種類"))
                Picker("種類", selection: item.kind) {
                    ForEach(CaptionKind.allCases) { captionKind in
                        Text(captionKind.displayName).tag(captionKind)
                    }
                }
                .pickerStyle(.segmented)
                DocumentaryHint(text: String(localized: "名前と肩書きは左下、場所と日付は左上に出ます。プレビューでドラッグすると、好きな場所に置けます。"))
                // 指で動かしたあとだけ出す: 基本の場所(左下・左上)へ戻す
                if item.wrappedValue.offsetX != 0 || item.wrappedValue.offsetY != 0 {
                    HStack {
                        Spacer()
                        EditorChip(title: String(localized: "位置を戻す"), isSelected: false) {
                            item.wrappedValue.offsetX = 0
                            item.wrappedValue.offsetY = 0
                        }
                    }
                }
            }

            // 見た目(標準 / 色の帯 / 2 段の帯)・帯の色・大きさ(前は 1 つの見た目だけだった)
            VStack(alignment: .leading, spacing: 6) {
                DocumentarySectionTitle(title: String(localized: "見た目"))
                Picker("見た目", selection: item.look) {
                    ForEach(TelopLook.allCases) { look in
                        Text(look.displayName).tag(look)
                    }
                }
                .pickerStyle(.segmented)
                if item.wrappedValue.look != .line {
                    HStack(spacing: 4) {
                        ForEach(TelopBarColor.allCases) { color in
                            barColorDot(color, isSelected: item.wrappedValue.barColor == color) {
                                item.wrappedValue.barColor = color
                            }
                        }
                        Spacer()
                    }
                }
                DocumentarySectionTitle(title: String(localized: "大きさ"))
                Picker("大きさ", selection: item.size) {
                    ForEach(TelopSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
            }

            DocumentaryTextFieldRow(title: primaryLabel(kind),
                                    placeholder: kind == .nameplate ? String(localized: "例: 山田 太郎") : String(localized: "例: 東京・浅草"),
                                    text: item.primary)
            DocumentaryTextFieldRow(title: secondaryLabel(kind),
                                    placeholder: kind == .nameplate ? String(localized: "例: 代表取締役") : String(localized: "例: 2026年10月"),
                                    text: item.secondary)

            EditorSliderRow(title: String(localized: "長さ"),
                            value: item.duration,
                            range: 2...10,
                            display: secondsText(item.wrappedValue.duration))
            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    item.wrappedValue.duration = 4
                }
            }

            DocumentaryActionRow(onMoveToPlayhead: {
                // 動画の終わりにいるときは、長さが収まる所まで戻す(終わりちょうどに置くと、どこにも映らない)
                let latest: Double = max(0, project.layoutDuration - item.wrappedValue.duration)
                item.wrappedValue.start = max(0, min(player.currentTime, latest))
            }, onDelete: {
                onDelete(item.wrappedValue.id)
            })
        }
    }

    /// 帯の色を選ぶ丸
    private func barColorDot(_ color: TelopBarColor, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let c = color.rgb
        return Button {
            EditorHaptics.tap()
            action()
        } label: {
            Circle()
                .fill(Color(red: c.r, green: c.g, blue: c.b))
                .frame(width: 28, height: 28)
                .overlay(
                    Circle()
                        .stroke(VM.Palette.ink.opacity(isSelected ? 1 : 0.3), lineWidth: isSelected ? 3 : 1)
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(color.displayName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
