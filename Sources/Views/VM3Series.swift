import SwiftUI
import PhotosUI

struct VM3SeriesButton: View {
    @State private var pattern: VideoPattern?
    var body: some View {
        if !VideoPatternStore.shared.items.isEmpty {
            Menu("シリーズをまとめて作る") {
                ForEach(VideoPatternStore.shared.items) { item in
                    Button { pattern = item } label: { Text(verbatim: item.name) }
                }
            }
            .sheet(item: $pattern) { VM3Series(pattern: $0) }
        }
    }
}

struct VM3Series: View {
    let pattern: VideoPattern
    @State private var picks: [PhotosPickerItem] = []
    @State private var job: Task<Void, Never>?
    @State private var saved = 0
    @State private var failed = [Int]()
    @State private var current = 0
    @Environment(\.dismiss) private var dismiss

    static func name(_ pattern: String, index: Int) -> String {
        pattern + " " + String(format: "%02d", index + 1)
    }

    var body: some View {
        NavigationStack {
            Form {
                Text(verbatim: pattern.name)
                Text("動画1本につき1作品を端末内で作ります。作成済みの作品は中止しても残ります。")
                Text("字幕は各作品を開いてから作ります。シリーズ作成時は字幕を使った言い直しのカットは行いません。")
                if job == nil {
                    PhotosPicker(selection: $picks, maxSelectionCount: 0, selectionBehavior: .ordered, matching: .videos) {
                        Text("動画を順番に選ぶ")
                    }
                    Button("選んだ動画から作る（\(picks.count)本）") {
                        let queue = picks
                        saved = 0
                        failed = []
                        job = Task { @MainActor in
                            defer { job = nil; picks = [] }
                            for (i, pick) in queue.enumerated() {
                                if Task.isCancelled { break }
                                current = i + 1
                                do {
                                    try await make(pick, index: i)
                                    saved += 1
                                } catch {
                                    if Task.isCancelled { break }
                                    failed.append(i + 1)
                                }
                            }
                        }
                    }.disabled(picks.isEmpty)
                    Button("閉じる") { dismiss() }
                } else {
                    ProgressView(value: Double(saved + failed.count), total: Double(max(1, picks.count)))
                    Text("作成中：\(current) / \(picks.count)")
                    Button("中止") { job?.cancel() }
                }
                Text("保存済み：\(saved)本")
                ForEach(failed, id: \.self) { number in
                    Text("\(number)本目を作成できませんでした。")
                }
            }
            .navigationTitle("シリーズをまとめて作る")
        }
        .interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    @MainActor private func make(_ pick: PhotosPickerItem, index: Int) async throws {
        guard let movie = try await pick.loadTransferable(type: PickedMovie.self) else { throw CocoaError(.fileReadUnknown) }
        var savedCopy = false
        defer { if !savedCopy { try? FileManager.default.removeItem(at: movie.url) } }
        try Task.checkCancellation()
        let clip = try await MediaStore.makeClip(from: movie.url)
        var source = EditorProject().snapshot()
        source.clips = [clip]
        source = VideoPatternRules.prepared(source, pattern: pattern)
        let size = CompositionBuilder.renderSize(for: source, purpose: .export)
        var settings = VideoPatternRules.settings(pattern: pattern, footage: clip.outputDuration, vertical: size.height > size.width)
        if !settings.styleIsExplicit {
            try await HighlightAnalyzer.ensureVoiceRuns(snapshot: source) { _ in }
            settings.style = AutoEditor.inferStyle(snapshot: source)
        }
        try Task.checkCancellation()
        let built = try await AutoEditor.build(snapshot: source, settings: settings, highlights: nil, progress: nil)
        let work = EditorProject()
        work.restore(built)
        var options = TalkCleanupOptions(settings: settings)
        options.minimumSpeechShare = 0.35
        let plan = try await TalkCleanup.plan(snapshot: built, subtitles: built.subtitles, options: options)
        if !plan.isEmpty { TalkCleanup.apply(plan, to: work) }
        var result = VideoPatternRules.finished(work.snapshot(), pattern: pattern, settings: settings)
        guard !result.clips.isEmpty else { throw CocoaError(.fileReadUnknown) }
        var report = AutoEditReport(original: source,
            reasons: AutoEditReport.reasons(for: plan, built: built, originals: source.clips),
            recipe: .init(settings: settings, order: "", keeps: []))
        report.fillReasons(current: result.clips)
        VideoPatternRules.stamp(&report, pattern: pattern, previousID: nil, result: result)
        report.recipe?.manualBaseline = VM4Baseline.capture(result)
        result.autoEditReport = report
        try Task.checkCancellation()
        let library = ProjectLibrary.shared
        let meta = library.create(name: Self.name(pattern.name, index: index))
        guard ProjectStore.saveNow(result, projectID: meta.id) else {
            library.delete(id: meta.id)
            throw CocoaError(.fileWriteUnknown)
        }
        savedCopy = true
        library.touch(id: meta.id, duration: CompositionBuilder.totalDuration(for: result), clipCount: result.clips.count)
        library.flush()
    }
}
