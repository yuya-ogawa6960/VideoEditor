import SwiftUI

struct FirstMovieChoices<NewButton: View>: View {
    let open: (ProjectMeta) -> Void
    @ViewBuilder var newButton: () -> NewButton
    @State private var failed = false

    var body: some View {
        VStack(spacing: 14) {
            Text("どこから始めますか？").font(.title2.bold())
            newButton()
            ReferenceCaptionButton { pattern in
                if let meta = create(pattern) { open(meta) } else { failed = true }
            }
            if !VideoPatternStore.shared.items.isEmpty {
                VideoPatternHomeButton(onOpen: { meta, _ in open(meta) })
            }
        }
        .alert("新しいプロジェクトを作れませんでした。空き容量を確認してください。", isPresented: $failed) {
            Button("OK") {}
        }
    }

    private func create(_ pattern: VideoPattern) -> ProjectMeta? {
        guard let item = VideoPatternStore.shared.item(id: pattern.id) else { return nil }
        let mode = NewProjectMediaMode.last
        let library = ProjectLibrary.shared
        let meta = library.create(mediaMode: mode)
        var initial = EditorProject().snapshot()
        initial.canvas.aspect = item.ratio
        if item.ratio == .portrait9x16 { initial.canvas.scaling = .fitBlur }
        guard ProjectStore.saveNow(initial, projectID: meta.id) else {
            library.delete(id: meta.id)
            return nil
        }
        VideoPatternHandoff.set(patternID: item.id, for: meta.id)
        Analytics.shared.track("project_create", ["media": String(describing: mode)])
        return meta
    }
}

enum FirstMovieCheck {
    static func reduction(_ before: Double, _ after: Double) -> Double? {
        guard before.isFinite, after.isFinite, after >= 0, before - after >= 1 else { return nil }
        return before - after
    }
    static func captionMatch(_ snapshot: ProjectSnapshot, style: SubtitleStyle) -> Bool {
        var expected = style
        expected.displayMode = snapshot.subtitleStyle.displayMode
        return !snapshot.subtitles.isEmpty && expected == snapshot.subtitleStyle
    }
}

struct FirstMovieResult: View {
    let report: AutoEditReport
    let snapshot: ProjectSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let seconds = FirstMovieCheck.reduction(report.originalSeconds,
                                                       CompositionBuilder.totalDuration(for: snapshot)) {
                Text("動画を\(MediaTimeText.mmss(seconds))短縮")
            }
            if let id = report.recipe?.patternID, let item = VideoPatternStore.shared.item(id: id) {
                Text("今の仕上がりといつもの型の比較").font(.headline)
                row("画面の比率", snapshot.canvas.aspect == item.ratio)
                row("字幕の基本デザイン", FirstMovieCheck.captionMatch(snapshot, style: item.subtitle.value))
                if item.captionOnly != true {
                    row("色の設定", !snapshot.clips.isEmpty && VideoPattern.Tone(snapshot) == item.color)
                    row("BGMの有無と音量", VideoPattern.Music(snapshot) == item.music)
                }
                Text("丸印はいつもの型と一致、横線は設定が異なるか対象がありません。").font(.caption)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func row(_ title: LocalizedStringKey, _ same: Bool) -> some View {
        Label(title, systemImage: same ? "checkmark.circle" : "minus")
    }
}
