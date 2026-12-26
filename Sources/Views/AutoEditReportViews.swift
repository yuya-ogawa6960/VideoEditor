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
        VM.Palette.surfaceRaised
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(VM.Palette.textDisabled)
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
    var sponsorKeeps: [AutoEditShotHint] = []

    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [AutoEditScene] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: VM.Space.l) {
                    Text("残したい場面をタップしてください。選んだ場面は、短くまとめるときも切りません。")
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("チェックは、場面の一部だけを選んだ場合にも付きます")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                    if !sponsorKeeps.isEmpty {
                        Label("案件の約束で残る部分は「すべて外す」でも残ります", systemImage: "lock.fill")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.warning)
                    }
                    ForEach(clipIndices, id: \.self) { index in
                        section(index)
                    }
                }
                .padding(VM.Space.l)
            }
            .vmScreenBackground()
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(keeps.isEmpty ? String(localized: "まだ選んでいません")
                                       : String(localized: "選んだ場面の合計 \(SponsorCheck.seconds(total))"))
                        .font(VM.Font.time.weight(.semibold))
                        .foregroundStyle(VM.Palette.textPrimary)
                    Spacer()
                    if !keeps.isEmpty {
                        Button("すべて外す") {
                            keeps = []
                        }
                        .font(VM.Font.caption.weight(.semibold))
                    }
                }
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.m)
                .background(VM.Palette.surface)
            }
            .navigationTitle("必ず残す場面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
        .tint(VM.Palette.accent)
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
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Text(verbatim: "\(index + 1). \(snapshot.clips[index].name)")
                .font(VM.Font.caption.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
                .lineLimit(1)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: VM.Space.s)], spacing: VM.Space.s) {
                ForEach(scenes.filter { $0.clipIndex == index }) { scene in
                    tile(scene)
                }
            }
        }
    }

    private func tile(_ scene: AutoEditScene) -> some View {
        let selected = isSelected(scene)
        let locked = EditKeeps.overlaps(scene, sponsorKeeps)
        return Button {
            EditorHaptics.tap()
            toggle(scene)
        } label: {
            VStack(alignment: .leading, spacing: VM.Space.xs) {
                SceneThumbnail(clip: snapshot.clips[scene.clipIndex], time: (scene.start + scene.end) / 2)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(VM.Font.title)
                            .foregroundStyle(selected ? VM.Palette.accent : VM.Palette.textPrimary)
                            .background(VM.Palette.preview.opacity(0.72), in: Circle())
                            .padding(VM.Space.xs)
                    }
                        .overlay(alignment: .topLeading) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(VM.Palette.warning)
                                .padding(5)
                                .background(VM.Palette.preview.opacity(0.78), in: Circle())
                                .padding(5)
                        }
                    }
                        .overlay(alignment: .bottomLeading) {
                        Text(verbatim: SponsorCheck.clock(scene.start))
                            .font(VM.Font.time)
                            .foregroundStyle(VM.Palette.textPrimary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VM.Palette.preview.opacity(0.78), in: Capsule())
                            .padding(5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous)
                            .strokeBorder(selected ? VM.Palette.accent : VM.Palette.hairline, lineWidth: selected ? 3 : 1)
                    )
                Text(scene.text.isEmpty ? " " : scene.text)
                    .font(VM.Font.caption)
                    .foregroundStyle(selected ? VM.Palette.textPrimary : VM.Palette.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(SponsorCheck.clock(scene.start)) \(scene.text)"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(locked ? Text("案件の約束で自動選択") : Text(""))
    }

    private func isSelected(_ scene: AutoEditScene) -> Bool {
        EditKeeps.overlaps(scene, keeps)
    }

    private func toggle(_ scene: AutoEditScene) {
        if isSelected(scene) {
            // この場面の分だけ外す(つながった選択は前後を残す)
            keeps = keeps.flatMap { keep -> [AutoEditShotHint] in
                guard keep.clipID == scene.clipID else { return [keep] }
                return EditorProject.subtracting([(scene.start, scene.end)], from: [(keep.start, keep.end)], minimumLength: 0.000001)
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
    /// 文で希望を書いたときだけ、元の動画からの作り直しへ進む。
    var onFollowUp: ((AutoEditFollowUp) -> Void)? = nil
    /// 「編集画面に戻る」を押したとき(nil ならこの画面を閉じるだけ)
    var onEdit: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [AutoEditCutScene] = []
    /// 元の動画の読み込みが終わったか(見つからない動画が残っているかは cutVideosToLoad)
    @State private var finishedLoading = false
    @State private var quickTask: Task<Void, Never>?
    @State private var quickChange: AutoEditTalk.QuickChange?
    @State private var quickMessage: String?
    @State private var quickOperationID = UUID()
    @AppStorage(VM3Keep.key) private var protectWork = true
    @State private var followUp = ""
    @FocusState private var followUpFocused: Bool
    /// 最後に戻した場面・外した所の一言
    @State private var restoredNote: String?
    /// 切るか迷って残した所(まだ選んでいないもの)
    @State private var doubts: [DoubtPlace] = []
    /// 「聞く」で流している所
    @State private var listening: UUID?
    @State private var showsSponsor = false

    private var report: AutoEditReport? { project.autoEditReport }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: VM.Space.l) {
                    if let report {
                        preview
                        summaryCard(report)
                        if !doubts.isEmpty {
                            DoubtsCard(places: doubts, playing: listening, isBusy: quickChange != nil,
                                       listen: listen, remove: remove, keep: keep)
                        }
                        VM3HookPanel(project: project, history: history) {
                            restoredNote = nil
                            player.pause()
                            player.seek(to: 0)
                        }.disabled(quickChange != nil)
                        FirstMovieResult(report: report, snapshot: project.snapshot())
                        if report.recipe != nil {
                            let source = quickSource
                            quickEditSection(source)
                            if let onFollowUp {
                                followUpSection(onFollowUp, source: source)
                            }
                        }
                        if !report.requests.isEmpty { requestsSection(report) }
                        VideoPatternBookendsRow(project: project, history: history)
                        if project.sponsorBrief != nil { sponsorRow }
                        cutsSection(report)
                    } else {
                        Text("おまかせ編集の記録はありません")
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                }
                .padding(VM.Space.l)
            }
            .vmScreenBackground()
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let restoredNote { restoredBar(restoredNote) }
                    if !followUpFocused {
                        Button {
                            if let onEdit { onEdit() } else { dismiss() }
                        } label: {
                            Text("編集画面に戻る")
                                .frame(maxWidth: .infinity, minHeight: 26)
                        }
                        .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                        .padding(.horizontal, VM.Space.l)
                        .padding(.vertical, VM.Space.s)
                        Text("動画を保存するには、編集画面で「書き出し」を選びます。")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .padding(.horizontal, VM.Space.l)
                            .padding(.bottom, VM.Space.s)
                    }
                }
                .background(VM.Palette.background)
            }
            .navigationTitle("できあがり")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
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
        .tint(VM.Palette.accent)
        .preferredColorScheme(.dark)
        .onAppear { refresh() }
            .onDisappear {
            stopListening()
            player.pause()
            cancelQuickEdit()
        }
        // ほかの操作で再生が止まったら、「聞く」の繰り返しもやめる
        .onChange(of: player.isPlaying) { _, isPlaying in
            if !isPlaying { stopListening() }
        }
            .task(id: !cutVideosToLoad.isEmpty) {
            await loadCutVideos()
        }
        // 「元に戻す」のボタンは、最後にしたことが「戻す」のときだけ出す(案件チェックの変更を戻してしまわないように)
        .onChange(of: showsSponsor) { _, _ in restoredNote = nil }
        .onChange(of: project.clips) { refresh() }
    }

    private func refresh() {
        scenes = report?.cutScenes(current: project.clips) ?? []
        doubts = (report?.openDoubts(in: project.snapshot()) ?? []).map {
            DoubtPlace(doubt: $0.doubt, start: $0.start, end: $0.end)
        }
    }

    // MARK: 切るか迷って残した所

    private func listen(_ place: DoubtPlace) {
        guard listening != place.id else {
            stopListening()
            return
        }
        listening = place.id
        player.startLoop(place.listeningRange)
    }

    private func stopListening() {
        guard listening != nil else { return }
        listening = nil
        player.stopLoop()
    }

    private func remove(_ place: DoubtPlace) {
        guard quickChange == nil, let report,
              report.doubts?.contains(where: { $0.id == place.id && $0.removed == nil }) == true else { return }
        stopListening()
        player.pause()
        quickMessage = nil
        let before = project.snapshot()
        let draft = EditorProject()
        draft.restore(before)
        guard let done = draft.removeDoubt(place.doubt) else {
            quickMessage = String(localized: "ここを外せませんでした。今のプロジェクトは変更していません。")
            refresh()
            return
        }
        history.record(project)
        project.restore(draft.snapshot())
        // 話す人を選んで作ったときは、言い直しの切り方の好みとして覚える(VM3Retake)
        if place.doubt.kind != SpokenTidy.Doubt.Kind.search.rawValue { VM3Retake.record(report, restored: false) }
        refresh()
        EditorHaptics.success()
        // 押したらすぐ、つなぎ目を確かめられるように
        player.seek(to: max(0, done.time - 1.5))
        let seconds = max(1, Int(done.seconds.rounded()))
        withAnimation {
            restoredNote = String(localized: "\(SponsorCheck.clock(done.time)) の所を外しました(約\(seconds)秒短くなりました)")
        }
    }

    private func keep(_ place: DoubtPlace) {
        stopListening()
        project.keepDoubt(place.doubt)
        EditorHaptics.tap()
        withAnimation { refresh() }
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
        finishedLoading = false
        _ = await PhotoMediaResolver.prepareDetailed(references: Array(expected.keys), expectedDurations: expected)
        guard !Task.isCancelled,
        let fresh = await ProjectStore.reloaded(report),
        !Task.isCancelled,
        let current = project.autoEditReport,
        current.id == report.id,
        let merged = current.replacingLoadedOriginal(from: fresh) else {
            return
        }

        // 待っている間に「戻す」で増えた keeps やその他の編集記録は維持する。
        project.autoEditReport = merged
        refresh()
    }

    /// その場で見る(タップで再生・停止)
    private var preview: some View {
        let size = player.renderSize
        return PreviewView(player: player)
            .background(VM.Palette.preview)
            .overlay {
                if !player.isPlaying {
                    Image(systemName: "play.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 54, height: 54)
                        .foregroundStyle(VM.Palette.textPrimary, VM.Palette.preview.opacity(0.55))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { togglePreview() }
            .accessibilityElement()
            .accessibilityLabel(player.isPlaying ? Text("一時停止") : Text("再生"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { togglePreview() }
            .frame(height: size.width > size.height ? 210 : 340)
            .frame(maxWidth: .infinity)
    }

    /// 「聞く」の繰り返しの途中なら、止めるだけ(次に押したら、そこから続きを流す)
    private func togglePreview() {
        if listening != nil { stopListening() } else { player.togglePlay() }
    }

    enum QuickSource: Equatable {
        case ready, loading, missing

        static func status(pending: Bool, finished: Bool, missing: Bool) -> QuickSource {
            if pending { return finished ? .missing : .loading }
            return missing ? .missing : .ready
        }

        func blocks(_ change: AutoEditTalk.QuickChange) -> Bool {
            self != .ready && change.addsFootage
        }
    }

    private var quickSource: QuickSource {
        let pending = !cutVideosToLoad.isEmpty
        let missing = !pending && (report?.original.first?.clips.contains(where: {
            ProjectStore.isMissingMedia($0)
        }) ?? true)
        return QuickSource.status(pending: pending, finished: finishedLoading, missing: missing)
    }

    private func quickEditSection(_ source: QuickSource) -> some View {
        return VStack(alignment: .leading, spacing: VM.Space.m) {
            Text("長さ調整とテンポの変更")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)

            Text("無料。手で直した内容を残します。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)

            quickEditButtons(source)

            if source == .loading {
                ProgressView("元の動画を読み込んでいます…")
                    .font(VM.Font.caption)
                    .tint(VM.Palette.robot)
                Text("読み込みが終わると「もう少し長く」「ゆったり」を選べます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else if source == .missing {
                Text("元の動画が見つからないため「もう少し長く」「ゆったり」は使えません。元の動画を確認して、この画面を開き直してください。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let change = quickChange {
                quickEditProgress(change)
            }

            if let quickMessage {
                Text(quickMessage)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .vmCard()
    }

    private func quickEditButtons(_ source: QuickSource) -> some View {
        EditorChipFlow {
            ForEach(AutoEditTalk.QuickChange.allCases) { change in
                EditorChip(
                    title: change.label,
                    isSelected: quickChange == change
                ) {
                    startQuickEdit(change)
                }
                    .disabled(quickChange != nil || source.blocks(change))
            }
        }
    }

    private func quickEditProgress(
        _ change: AutoEditTalk.QuickChange
    ) -> some View {
        HStack(spacing: VM.Space.m) {
            ProgressView()
                .controlSize(.small)
                .tint(VM.Palette.robot)

            Text("調整しています…")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.robot)

            Spacer()

            Button("中止") {
                cancelQuickEdit()
            }
                .font(VM.Font.caption.weight(.semibold))
        }
            .accessibilityElement(children: .contain)
    }

    private func cancelQuickEdit() {
        quickOperationID = UUID()
        quickTask?.cancel()
        quickTask = nil
        quickChange = nil
    }

    private func startQuickEdit(_ change: AutoEditTalk.QuickChange) {
        guard quickChange == nil,
        let report = project.autoEditReport,
        report.recipe != nil else {
            return
        }

        guard !quickSource.blocks(change) else { return }

        player.pause()
        quickMessage = nil
        restoredNote = nil

        let expected = project.snapshot()
        let operationID = UUID()
        quickOperationID = operationID
        quickChange = change

        quickTask = Task { @MainActor in
            defer {
                if quickOperationID == operationID {
                    quickChange = nil
                    quickTask = nil
                }
            }

            do {
                let result = try await AutoEditQuickEditor.make(
                    change: change,
                    snapshot: expected
                )

                guard !Task.isCancelled,
                quickOperationID == operationID else {
                    return
                }

                guard var result else {
                    quickMessage = AutoEditQuickEditor.unavailableMessage(
                        for: change
                    )
                    return
                }

                // 元動画の読み込みだけが先に終わった場合は、その情報を維持する。
                if let latest = project.autoEditReport,
                let edited = result.snapshot.autoEditReport,
                latest.id == edited.id,
                let merged = edited.replacingLoadedOriginal(from: latest) {
                    result.snapshot.autoEditReport = merged
                }

                guard AutoEditQuickEditor.commit(
                    result,
                    replacing: expected,
                    project: project,
                    history: history
                ) else {
                    quickMessage = String(localized: "調整中にプロジェクトが変更されたため、調整を中止しました。")
                    return
                }

                refresh()
                player.seek(to: result.seekTime)
                EditorHaptics.success()

                withAnimation {
                    restoredNote = result.message
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                quickOperationID == operationID else {
                    return
                }

                quickMessage = String(localized: "動画を調整できませんでした。今のプロジェクトは変更していません。")
            }
        }
    }

    /// 文で新しい希望を頼んだ場合だけ、作り直しへ進む。
    private func followUpSection(_ send: @escaping (AutoEditFollowUp) -> Void, source: QuickSource) -> some View {
        let isBlocked = source != .ready || quickChange != nil
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("新しい希望を書いて作り直す")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            Toggle("手直しを守る", isOn: $protectWork)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .tint(VM.Palette.accent)
            followUpExplanation(source)
            HStack(spacing: VM.Space.s) {
                TextField("ほかの直しを書く", text: $followUp)
                    .focused($followUpFocused)
                    .submitLabel(.send)
                    .onSubmit { if !text.isEmpty, !isBlocked { send(AutoEditFollowUp(text: text)) } }
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .padding(.horizontal, VM.Space.m)
                    .frame(minHeight: 44)
                    .background(VM.Palette.surfaceRaised, in: Capsule())
                    .overlay(Capsule().strokeBorder(followUpFocused ? VM.Palette.accent : VM.Palette.hairline))
                Button {
                    send(AutoEditFollowUp(text: text))
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(VM.Font.title)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(text.isEmpty)
                .accessibilityLabel(Text("直しを送る"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard()
        .disabled(isBlocked)
    }

    private func followUpExplanation(_ source: QuickSource) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            if quickChange != nil {
                Text("調整が終わるまでお待ちください。")
            } else if source == .loading {
                Text("元の動画を読み込んでいます…")
            } else if source == .missing {
                Text("元の動画の一部が見つからないため、作り直せません。")
            } else if protectWork {
                Text("今の編集をもとに、直した字幕・テロップ・カット位置を守ります。削った場面は戻りません。")
                if report?.recipe?.manualBaseline == nil {
                    Text("このプロジェクトでは手直しを判別できないため、すべての字幕・テロップ・カット位置を守ります。")
                }
                Text("かんたん自動（無料）で作ります。「中身を見て編集」は使えません。")
            } else {
                Text("元の動画から作り直すと、字幕の修正や追加したテロップは消えます。ホームに控えを残すので、元の素材は削除しないでください。ポイントを使う場合は作成前に確認できます。")
            }
        }
        .font(VM.Font.caption)
        .foregroundStyle(source == .missing || (!protectWork && source == .ready) ? VM.Palette.warning : VM.Palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func summaryCard(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: VM.Space.s) {
                Text(MediaTimeText.mmss(report.originalSeconds))
                    .foregroundStyle(VM.Palette.textSecondary)
                Image(systemName: "arrow.right")
                    .foregroundStyle(VM.Palette.textSecondary).font(VM.Font.heading)
                Text(MediaTimeText.mmss(CompositionBuilder.totalDuration(for: project.snapshot())))
                    .foregroundStyle(VM.Palette.robot)
            }
            .font(VM.Font.title.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard()
    }

    private func requestsSection(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("オーダーはどうなったか")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            VStack(alignment: .leading, spacing: VM.Space.s) {
                ForEach(Array(report.requests.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: VM.Space.s) {
                        Image(systemName: icon(item.result))
                            .foregroundStyle(color(item.result))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.request)
                                .font(VM.Font.body.weight(.semibold))
                                .foregroundStyle(VM.Palette.textPrimary)
                            Text(item.note.isEmpty ? label(item.result) : label(item.result) + " ・ " + item.note)
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .vmCard()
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
        case .done: return VM.Palette.success
        case .partly: return VM.Palette.warning
        case .notDone: return VM.Palette.danger
        case .notMine, .read: return VM.Palette.textSecondary
        }
    }

    private func label(_ result: AutoEditReport.Request.Result) -> String {
        switch result {
        case .done: return String(localized: "できました")
        case .partly: return String(localized: "一部できました")
        case .notDone: return String(localized: "できませんでした")
        case .notMine:
        return String(localized: "対応していません")
        case .read:
        return String(localized: "確認結果")
        }
    }

    private var sponsorRow: some View {
        Button {
            showsSponsor = true
        } label: {
            SponsorSummaryRow(project: project)
                .vmCard()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func cutsSection(_ report: AutoEditReport) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            Text("カットした場面")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            Text(scenes.isEmpty ? String(localized: "カットした場面はありません")
                                : String(localized: "\(scenes.count) か所。「戻す」を押すと、元の順番の場所に入ります(ポイントは使いません)"))
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let speaker = report.recipe?.retakeSpeaker, speaker > 0,
           scenes.contains(where: { VM3Retake.matches($0.scene, report) }) {
            VM3RetakeVote(report: report, speaker: speaker)
        }
        ForEach(scenes) { item in
            row(item, report: report)
        }
    }

    private func row(_ item: AutoEditCutScene, report: AutoEditReport) -> some View {
        let clips = report.original.first?.clips ?? []
        let clip = clips.indices.contains(item.scene.clipIndex) ? clips[item.scene.clipIndex] : nil
        let isUnavailable = clip.map {
            ProjectStore.unavailablePhotoReference(for: $0.url) != nil
                || ProjectStore.isMissingMedia($0)
        } ?? true
        return HStack(alignment: .center, spacing: VM.Space.m) {
            SceneThumbnail(clip: clip, time: (item.scene.start + item.scene.end) / 2)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.reason)
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(2)
                if !item.scene.text.isEmpty {
                    Text(verbatim: "「\(item.scene.text)」")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .lineLimit(2)
                }
                Text(verbatim: "\(item.scene.clipIndex + 1). \(SponsorCheck.clock(item.scene.start)) – \(SponsorCheck.clock(item.scene.end))")
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textSecondary)
                if isUnavailable {
                    Text(finishedLoading
                            ? String(localized: "元の動画が見つかりません。")
                            : String(localized: "元の動画を読み込んでいます…"))
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.warning)
                }
            }
            Spacer(minLength: 4)
            Button("戻す") {
                restore(item, report: report)
            }
            .font(VM.Font.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isUnavailable || quickChange != nil)
        }
        .vmCard(padding: VM.Space.m)
    }

    private func restore(_ item: AutoEditCutScene, report: AutoEditReport) {
        guard quickChange == nil,
        var current = project.autoEditReport,
        current.id == report.id,
        current.cutScenes(current: project.clips).contains(where: {
                $0.scene == item.scene
            }) else {
            return
        }

        player.pause()
        quickMessage = nil

        let before = project.snapshot()
        let draft = EditorProject()
        draft.restore(before)

        guard let time = draft.restoreCutScene(item.scene, from: current) else {
            quickMessage = String(localized: "この場面を戻せませんでした。今のプロジェクトは変更していません。")
            return
        }

        current.rememberRestoredScene(item.scene)

        if var recipe = current.recipe,
        let original = current.original.first,
        let automaticCuts = recipe.automaticCuts {
            recipe.automaticCuts = AutoEditQuickEditor.remainingAutomaticCuts(
                automaticCuts,
                current: draft.clips,
                original: original
            )

            current.recipe = recipe
        }

        draft.autoEditReport = current

        guard project.snapshot() == before else { return }

        history.record(project)
        project.restore(draft.snapshot())
        if VM3Retake.matches(item.scene, report) { VM3Retake.record(report, restored: true) }
        refresh()
        EditorHaptics.success()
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
        HStack(spacing: VM.Space.m) {
            Text(note)
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("元に戻す") {
                guard quickChange == nil else { return }
                player.pause()
                history.undo(project)
                refresh()
                player.seek(to: 0)
                quickMessage = nil
                withAnimation { restoredNote = nil }
            }
                .disabled(quickChange != nil || !history.canUndo)
            .font(VM.Font.caption.weight(.semibold))
        }
        .padding(.horizontal, VM.Space.l)
        .padding(.vertical, VM.Space.m)
        .background(VM.Palette.surfaceRaised)
    }
}
