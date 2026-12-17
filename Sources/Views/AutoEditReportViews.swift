import SwiftUI
import AVFoundation
import ImageIO

// =====================================================================
// おまかせ編集の「場面」を見せる画面
//   - AutoEditKeepPickerView: 作る前に「必ず残す場面」をタップで選ぶ
//   - AutoEditReportView    : 作ったあとの結果(注文がどうなったか・カットした場面と理由・「戻す」)
// =====================================================================

/// 場面のサムネイルを作る(メモリに少しだけ残す。同じファイルの読み出しは 1 つの生成器を使い回す)
@MainActor
final class SceneThumbnailLoader {
    static let shared = SceneThumbnailLoader()

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()
    private var generators: [URL: AVAssetImageGenerator] = [:]

    func image(for clip: Clip, at time: Double) async -> UIImage? {
        let url = clip.stillImageURL ?? clip.url
        let key = "\(url.path)#\(Int(time * 10))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        var made: UIImage? = nil
        if let still = clip.stillImageURL {
            made = await Task.detached(priority: .utility) { Self.stillThumbnail(still) }.value
        } else {
            let generator: AVAssetImageGenerator
            if let existing = generators[url] {
                generator = existing
            } else {
                generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 240, height: 240)
                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
                if generators.count > 12 { generators.removeAll() }
                generators[url] = generator
            }
            if let image = try? await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)).image {
                made = UIImage(cgImage: image)
            }
        }
        if let made { cache.setObject(made, forKey: key) }
        return made
    }

    nonisolated private static func stillThumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

struct SceneThumbnail: View {
    let clip: Clip?
    /// 元素材上の秒
    let time: Double
    @State private var image: UIImage?

    var body: some View {
        // 大きさは親の枠に合わせる(画像の縦横比で枠が伸び縮みしないように、色の上に重ねて切る)
        Color.white.opacity(0.08)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(Color.white.opacity(0.3))
                }
            }
            .clipped()
            .task(id: "\(clip?.id.uuidString ?? "")-\(clip?.url.path ?? "")-\(time)") {
                guard let clip else { return }
                image = await SceneThumbnailLoader.shared.image(for: clip, at: time)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 必ず残す場面を選ぶ

struct AutoEditKeepPickerView: View {
    let snapshot: ProjectSnapshot
    @Binding var keeps: [AutoEditShotHint]

    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [AutoEditScene] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("残したい場面をタップしてください。選んだ場面は、短くまとめるときも切りません。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(clipIndices, id: \.self) { index in
                        section(index)
                    }
                }
                .padding(16)
            }
            .background(Color(white: 0.07).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(keeps.isEmpty ? String(localized: "まだ選んでいません")
                                       : String(localized: "選んだ場面の合計 \(SponsorCheck.seconds(total))"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if !keeps.isEmpty {
                        Button("すべて外す") {
                            keeps = []
                        }
                        .font(.subheadline)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("必ず残す場面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if scenes.isEmpty { scenes = AutoEditScenes.scenes(in: snapshot) }
        }
    }

    private var clipIndices: [Int] {
        snapshot.clips.indices.filter { index in scenes.contains { $0.clipIndex == index } }
    }

    private var total: Double { keeps.reduce(0) { $0 + ($1.end - $1.start) } }

    private func section(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "\(index + 1). \(snapshot.clips[index].name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(scenes.filter { $0.clipIndex == index }) { scene in
                    tile(scene)
                }
            }
        }
    }

    private func tile(_ scene: AutoEditScene) -> some View {
        let selected = isSelected(scene)
        return Button {
            EditorHaptics.tap()
            toggle(scene)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                SceneThumbnail(clip: snapshot.clips[scene.clipIndex], time: (scene.start + scene.end) / 2)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? Color.accentColor : Color.white)
                            .shadow(radius: 2)
                            .padding(6)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text(verbatim: SponsorCheck.clock(scene.start))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .padding(5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 3)
                    )
                Text(scene.text.isEmpty ? " " : scene.text)
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(SponsorCheck.clock(scene.start)) \(scene.text)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func isSelected(_ scene: AutoEditScene) -> Bool {
        keeps.contains { $0.clipID == scene.clipID && min($0.end, scene.end) - max($0.start, scene.start) >= scene.duration * 0.9 }
    }

    private func toggle(_ scene: AutoEditScene) {
        if isSelected(scene) {
            // この場面の分だけ外す(つながった選択は前後を残す)
            keeps = keeps.flatMap { keep -> [AutoEditShotHint] in
                guard keep.clipID == scene.clipID else { return [keep] }
                return EditorProject.subtracting([(scene.start, scene.end)], from: [(keep.start, keep.end)], minimumLength: 0.3)
                    .map { AutoEditShotHint(clipID: keep.clipID, start: $0.start, end: $0.end) }
            }
        } else {
            keeps = AutoEditScenes.merged(keeps + [AutoEditShotHint(clipID: scene.clipID, start: scene.start, end: scene.end)])
        }
    }
}

// MARK: - 結果

struct AutoEditReportView: View {
    @Bindable var project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    /// 「もう少し短く」などの直しを頼む(nil なら頼む欄を出さない
    var onFollowUp: ((AutoEditFollowUp) -> Void)? = nil
    /// 「これで編集へ」を押したとき(nil ならこの画面を閉じるだけ)
    var onEdit: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [AutoEditCutScene] = []
    /// 元の動画の読み込みが終わったか(見つからない動画が残っているかは cutVideosToLoad)
    @State private var finishedLoading = false
    @State private var followUp = ""
    /// 最後に戻した場面の一言
    @State private var restoredNote: String?
    @State private var showsSponsor = false

    private var report: AutoEditReport? { project.autoEditReport }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let report {
                        preview
                        summaryCard(report)
                        if let onFollowUp, report.recipe != nil { followUpSection(onFollowUp) }
                        if !report.requests.isEmpty { requestsSection(report) }
                        if project.sponsorBrief != nil { sponsorRow }
                        cutsSection(report)
                    } else {
                        Text("おまかせ編集の記録はありません")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .background(Color(white: 0.07).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let restoredNote { restoredBar(restoredNote) }
                    Button {
                        if let onEdit { onEdit() } else { dismiss() }
                    } label: {
                        Text("これで編集へ")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(BrandProminentButtonStyle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .navigationTitle("できあがり")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $showsSponsor) {
                SponsorCheckView(project: project, history: history)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { refresh() }
        .onDisappear { player.pause() }
        .task(id: !cutVideosToLoad.isEmpty) { await loadCutVideos() }
        // 「元に戻す」のボタンは、最後にしたことが「戻す」のときだけ出す(案件チェックの変更を戻してしまわないように)
        .onChange(of: showsSponsor) { _, _ in restoredNote = nil }
        .onChange(of: project.clips) { refresh() }
    }

    private func refresh() {
        scenes = report?.cutScenes(current: project.clips) ?? []
    }

    /// カットした場面だけで使う写真ライブラリの動画は、作品を開くときには読み込まない(開くのが遅くなるため)。ここで読み込む
    private var cutVideosToLoad: [String: Double] {
        guard let before = report?.original.first else { return [:] }
        var expected: [String: Double] = [:]
        for clip in before.clips {
            if let name = ProjectStore.unavailablePhotoReference(for: clip.url) { expected[name] = clip.duration }
            for angle in clip.multicam.angles {
                if let name = ProjectStore.unavailablePhotoReference(for: angle.url) { expected[name] = angle.duration }
            }
        }
        for overlay in before.overlays where !overlay.isImage {
            if let name = ProjectStore.unavailablePhotoReference(for: overlay.url) { expected[name] = overlay.sourceDuration }
        }
        return expected
    }

    private func loadCutVideos() async {
        let expected = cutVideosToLoad
        defer { if !Task.isCancelled { finishedLoading = true } }
        guard let report, !expected.isEmpty else { return }
        _ = await PhotoMediaResolver.prepareDetailed(references: Array(expected.keys), expectedDurations: expected)
        guard !Task.isCancelled, let fresh = await ProjectStore.reloaded(report), project.autoEditReport == report else { return }
        project.autoEditReport = fresh
        refresh()
    }

    /// その場で見る(タップで再生・停止)
    private var preview: some View {
        let size = player.renderSize
        return PreviewView(player: player)
            .overlay {
                if !player.isPlaying {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(.white, Color.black.opacity(0.45))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { player.togglePlay() }
            .accessibilityElement()
            .accessibilityLabel(player.isPlaying ? Text("一時停止") : Text("再生"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { player.togglePlay() }
            .frame(height: size.width > size.height ? 210 : 340)
            .frame(maxWidth: .infinity)
    }

    /// できあがったあとの直し: 選ぶか、ひとこと書く
    private func followUpSection(_ send: @escaping (AutoEditFollowUp) -> Void) -> some View {
        let isBlocked = !cutVideosToLoad.isEmpty
        let status = !isBlocked
            ? String(localized: "作る前に、内容をもう一度確かめます。元の動画から作り直すので、できあがったあとに手で直した所は消えます(「戻す」で戻した場面は残します)。")
            : (finishedLoading ? String(localized: "元の動画の一部が見つからないため、作り直せません。")
                               : String(localized: "元の動画を読み込んでいます…"))
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 10) {
            Text("直したい所はありますか?")
                .font(.headline)
                .foregroundStyle(.white)
            EditorChipFlow {
                ForEach(AutoEditTalk.QuickChange.allCases) { change in
                    EditorChip(title: change.label, isSelected: false) { send(AutoEditFollowUp(text: change.label, change: change)) }
                }
            }
            HStack(spacing: 8) {
                TextField("ほかの直しを書く", text: $followUp)
                    .submitLabel(.send)
                    .onSubmit { if !text.isEmpty, !isBlocked { send(AutoEditFollowUp(text: text)) } }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Color.white.opacity(0.08), in: Capsule())
                Button {
                    send(AutoEditFollowUp(text: text))
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                }
                .disabled(text.isEmpty)
                .accessibilityLabel(Text("直しを送る"))
            }
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
        .disabled(isBlocked)
    }

    private func summaryCard(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(MediaTimeText.mmss(report.originalSeconds))
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                Text(MediaTimeText.mmss(CompositionBuilder.totalDuration(for: project.snapshot())))
                    .foregroundStyle(.white)
            }
            .font(.title2.weight(.bold).monospacedDigit())
            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
    }

    private func requestsSection(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("オーダーはどうなったか")
                .font(.headline)
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(report.requests.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: icon(item.result))
                            .foregroundStyle(color(item.result))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.request)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(item.note.isEmpty ? label(item.result) : label(item.result) + " ・ " + item.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
        }
    }

    private func icon(_ result: AutoEditReport.Request.Result) -> String {
        switch result {
        case .done: return "checkmark.circle.fill"
        case .partly: return "circle.lefthalf.filled"
        case .notDone: return "xmark.circle.fill"
        case .notMine: return "minus.circle"
        case .read: return "text.badge.checkmark"
        }
    }

    private func color(_ result: AutoEditReport.Request.Result) -> Color {
        switch result {
        case .done: return .green
        case .partly: return .yellow
        case .notDone: return .red
        case .notMine, .read: return .secondary
        }
    }

    private func label(_ result: AutoEditReport.Request.Result) -> String {
        switch result {
        case .done: return String(localized: "できました")
        case .partly: return String(localized: "一部できました")
        case .notDone: return String(localized: "できませんでした")
        case .notMine: return String(localized: "AI カットの対象外(カット以外の指示)")
        case .read: return String(localized: "設定に入れて作りました")
        }
    }

    private var sponsorRow: some View {
        Button {
            showsSponsor = true
        } label: {
            SponsorSummaryRow(project: project)
                .padding(14)
                .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func cutsSection(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("カットした場面")
                .font(.headline)
                .foregroundStyle(.white)
            Text(scenes.isEmpty ? String(localized: "カットした場面はありません")
                                : String(localized: "\(scenes.count) か所。「戻す」を押すと、元の順番の場所に入ります(ポイントは使いません)"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(scenes) { item in
            row(item, report: report)
        }
    }

    private func row(_ item: AutoEditCutScene, report: AutoEditReport) -> some View {
        let clips = report.original.first?.clips ?? []
        let clip = clips.indices.contains(item.scene.clipIndex) ? clips[item.scene.clipIndex] : nil
        let isUnavailable = clip.map { ProjectStore.unavailablePhotoReference(for: $0.url) != nil } ?? true
        return HStack(alignment: .center, spacing: 12) {
            SceneThumbnail(clip: clip, time: (item.scene.start + item.scene.end) / 2)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.reason)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                if !item.scene.text.isEmpty {
                    Text(verbatim: "「\(item.scene.text)」")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(2)
                }
                Text(verbatim: "\(item.scene.clipIndex + 1). \(SponsorCheck.clock(item.scene.start)) – \(SponsorCheck.clock(item.scene.end))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if isUnavailable {
                    Text("元の動画を読み込んでいます。見つからないときは戻せません")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            Button("戻す") {
                restore(item, report: report)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isUnavailable)
        }
        .padding(10)
        .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
    }

    private func restore(_ item: AutoEditCutScene, report: AutoEditReport) {
        player.pause()
        history.record(project)
        guard let time = project.restoreCutScene(item.scene, from: report) else {
            history.discardLastIfUnchanged(project)
            return
        }
        EditorHaptics.success()
        // 作り直しでも残す(「元に戻す」なら、この印も一緒に戻る)
        project.autoEditReport?.recipe?.keeps.append(
            AutoEditShotHint(clipID: item.scene.clipID, start: item.scene.start, end: item.scene.end))
        player.seek(to: time)
        var note = String(localized: "\(SponsorCheck.clock(time)) の所に戻しました")
        if item.isManual {
            note += "\n" + String(localized: "おまかせ編集のあとに付けたモザイク・文字・直した字幕は戻りません。顔などが映っていないか確かめてください")
        } else if project.textClips.contains(where: { $0.isMosaic }) {
            note += "\n" + String(localized: "モザイクを使っている動画です。戻した場面も隠れているか確かめてください")
        }
        withAnimation { restoredNote = note }
    }

    private func restoredBar(_ note: String) -> some View {
        HStack(spacing: 12) {
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("元に戻す") {
                history.undo(project)
                withAnimation { restoredNote = nil }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }
}
