import SwiftUI
import PhotosUI

struct VM3SeriesButton: View {
    @State private var pattern: VideoPattern?
    var body: some View {
        if !VideoPatternStore.shared.items.isEmpty {
            Menu {
                ForEach(VideoPatternStore.shared.items) { item in
                    Button { pattern = item } label: { Text(verbatim: item.name) }
                }
            } label: {
                Label("シリーズをまとめて作る", systemImage: "square.stack.3d.up")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.onQuietGlass)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(FacetedBrandBackground(dark: true))
                    .overlay(VM.skin.buttonShape.strokeBorder(VM.Palette.hairline))
            }
            .sheet(item: $pattern) { VM3Series(pattern: $0) }
        }
    }
}

struct VM3Series: View {
    let pattern: VideoPattern
    @State private var picks: [PhotosPickerItem] = []
    @State private var job: Task<Void, Never>?
    @State private var captions = true
    @State private var language = TranscriptionLanguage.japanese
    @State private var incomplete = [Int]()
    @State private var speech = TranscriptionService(seriesLocal: true)
    @State private var recognizing = false
    @State private var saved = 0
    @State private var failed = [Int]()
    @State private var writeFailures = Set<Int>()
    @State private var current = 0
    /// 型に曲が入っていないときに選んだ曲(1 曲だけ選んで、どの動画にも使う)
    @State private var song: AutoEditMusicPicker.Picked?
    @State private var hasPickedSong = false
    /// 合う曲を用意できず、BGM なしで作った動画があるか
    @State private var lacksSong = false
    @Environment(\.dismiss) private var dismiss

    /// この型は BGM を付ける型なのに、曲が入っていないか(合う曲を選んで付ける)
    private var needsSong: Bool {
        pattern.song == nil && VideoPatternRules.settings(pattern: pattern, footage: 60, vertical: false).wantsMusic != false
    }

    static func saveFailed(_ error: Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return [.fileWriteOutOfSpace, .fileWriteNoPermission, .fileWriteUnknown].contains(error.code)
    }

    static func name(_ pattern: String, index: Int) -> String {
        pattern + " " + String(format: "%02d", index + 1)
    }

    var body: some View {
        NavigationStack {
            Form {
                Text(verbatim: pattern.name)
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .listRowBackground(VM.Palette.surface)
                Text("動画1本につき1つのプロジェクトを端末内で作ります。途中で中止しても作成済みのプロジェクトは残ります。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .listRowBackground(VM.Palette.surface)
                if needsSong {
                    Text("この型には曲が入っていないので、合う BGM を1曲選んで、どの動画にも付けます。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .listRowBackground(VM.Palette.surface)
                }
                VM4SeriesSettings(enabled: $captions, language: $language).disabled(job != nil)
                if job == nil {
                    PhotosPicker(selection: $picks, maxSelectionCount: 0, selectionBehavior: .ordered, matching: .videos) {
                        Text("動画を順番に選ぶ")
                            .font(VM.Font.body.weight(.semibold))
                    }
                    .listRowBackground(VM.Palette.surface)
                    Button("選んだ動画から作る（\(picks.count)本）") {
                        let queue = picks
                        saved = 0
                        failed = []
                        writeFailures = []
                        incomplete = []
                        song = nil
                        hasPickedSong = false
                        lacksSong = false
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
                                    if Self.saveFailed(error) { writeFailures.insert(i + 1) }
                                }
                            }
                        }
                    }
                    .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                    .listRowBackground(VM.Palette.surface)
                    .disabled(picks.isEmpty)
                    Button("閉じる") { dismiss() }
                        .listRowBackground(VM.Palette.surface)
                } else {
                    ProgressView(value: Double(saved + failed.count), total: Double(max(1, picks.count)))
                        .tint(VM.Palette.robot)
                        .listRowBackground(VM.Palette.surface)
                    Text("作成中：\(current) / \(picks.count)")
                        .font(VM.Font.heading.monospacedDigit())
                        .foregroundStyle(VM.Palette.textPrimary)
                        .listRowBackground(VM.Palette.surface)
                    if recognizing {
                        ProgressView("端末内で字幕を作成中…", value: speech.progress, total: 1)
                            .tint(VM.Palette.robot)
                            .listRowBackground(VM.Palette.surface)
                        Text(speech.statusText)
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .listRowBackground(VM.Palette.surface)
                    }
                    Button("中止") { job?.cancel(); speech.cancel() }
                        .tint(VM.Palette.danger)
                        .listRowBackground(VM.Palette.surface)
                }
                if job != nil {
                    Text("保存済み：\(saved)本")
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .listRowBackground(VM.Palette.surface)
                } else if saved > 0 {
                    Text("\(saved)本できました。閉じるとプロジェクトの一覧に表示されます。")
                        .foregroundStyle(VM.Palette.success)
                        .listRowBackground(VM.Palette.surface)
                }
                ForEach(incomplete, id: \.self) { number in
                    Text("\(number)本目は字幕がないか、一部不足しています。プロジェクトを開いて確認してください。")
                }
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.warning)
                .listRowBackground(VM.Palette.surface)
                if lacksSong {
                    Text("合う BGM を用意できなかったため、BGM なしで作りました。通信できる場所でプロジェクトを開いて、「BGM・音量」から入れてください。")
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.warning)
                        .listRowBackground(VM.Palette.surface)
                }
                ForEach(failed, id: \.self) { number in
                    if writeFailures.contains(number) {
                        Text("\(number)本目を保存できませんでした。空き容量を確認して、この動画を選び直してください。")
                    } else {
                        Text("\(number)本目を作成できませんでした。写真アプリで再生できるか確認して、この動画を選び直してください。")
                    }
                }
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.danger)
                .listRowBackground(VM.Palette.surface)
            }
            .scrollContentBackground(.hidden)
            .vmScreenBackground()
            .tint(VM.Palette.accent)
            .navigationTitle("シリーズをまとめて作る")
            .vmBarBackground()
        }
        .interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    /// どの動画にも使う曲。初めの 1 回だけ選ぶ(選べなければ、残りの動画でも探さない)
    @MainActor private func seriesSong(settings: AutoEditSettings, length: Double) async throws -> AutoEditMusicPicker.Picked? {
        if hasPickedSong { return song }
        var picked: AutoEditMusicPicker.Picked?
        do {
            picked = try await AutoEditMusicPicker.pick(settings: settings, length: length)
        } catch {
            try Task.checkCancellation()
        }
        song = picked
        hasPickedSong = true
        return picked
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
        var partial = false
        if captions && clip.hasAudio {
            recognizing = true
            defer { recognizing = false }
            do {
                let cues = try await speech.transcribe(snapshot: source, language: language,
                    scopes: CaptionScopes(pattern: pattern.id))
                source.subtitles = SubtitleWordTiming.fillingMissing(VM2LineMemory.apply(cues))
                partial = !speech.lastUnfinishedRanges.isEmpty
            } catch {
                try Task.checkCancellation()
                partial = true
            }
        }
        try Task.checkCancellation()
        let size = CompositionBuilder.renderSize(for: source, purpose: .export)
        var settings = VideoPatternRules.settings(pattern: pattern, footage: clip.outputDuration, vertical: size.height > size.width)
        if !settings.styleIsExplicit {
            try await HighlightAnalyzer.ensureVoiceRuns(snapshot: source) { _ in }
            settings.style = AutoEditor.inferStyle(snapshot: source)
        }
        try Task.checkCancellation()
        // 型に曲が入っていなければ、1 本だけ作るときと同じように、合う曲を選んで付ける(ビートにも合わせられる)
        if !EditMusic.hasMusic(source), settings.wantsMusic != false {
            let length = settings.targetDuration > 0 ? settings.targetDuration : clip.outputDuration
            if let picked = try await seriesSong(settings: settings, length: length) {
                source.audio.bgmURL = picked.url
                source.audio.bgmName = picked.name
                source.audio.bgmSourceStart = 0
            } else {
                lacksSong = true
            }
        }
        var options = TalkCleanupOptions(settings: settings)
        options.minimumSpeechShare = 0.35
        // 字幕を作ったときは、読んだ言葉がもうあるので、言い直し・言いよどみも探す(字幕なしでは、読む時間をかけない)
        let reader = SpokenReader(originals: source.clips, captions: source.subtitles,
                                  options: SpokenTidy.Options(retakes: captions && options.cutRetakes,
                                                              fillers: captions && options.cutNonSpeech && options.cutFillers),
                                  language: language)
        let built = try await AutoEditor.build(snapshot: source, settings: settings, highlights: nil,
                                               readSpoken: { clips in try await reader.plan(in: clips) { _ in } }, progress: nil)
        let work = EditorProject()
        work.restore(built)
        let spoken = try await reader.dropsForCleanup(in: built.clips, share: options.minimumSpeechShare) { _ in }
        var plan = try await TalkCleanup.plan(snapshot: built, subtitles: built.subtitles, options: options, spoken: spoken)
        plan.add(try await reader.retakes(in: built, cuts: plan.cuts.map { (start: $0.start, end: $0.end) }), reason: .retake)
        let dropped = AutoEditReport.droppedTalk(reader.planned, originals: source.clips, built: built.clips)
        plan.count(dropped)
        TalkCleanup.mark(dropped, built: built, on: work)
        if !plan.isEmpty { TalkCleanup.apply(plan, to: work) }
        var result = VideoPatternRules.finished(work.snapshot(), pattern: pattern, settings: settings)
        PatternChoice.read(pattern.id).accepted.applyPreferredVolume(to: &result, settings: settings)
        if captions && !result.subtitles.isEmpty {
            result.canvas.burnInSubtitles = true
            result.subtitleStyle.displayMode = EditorProject().snapshot().subtitleStyle.displayMode
        }
        guard !result.clips.isEmpty else { throw CocoaError(.fileReadUnknown) }
        var report = AutoEditReport(original: source,
            reasons: AutoEditReport.reasons(for: dropped)
                + AutoEditReport.reasons(for: plan, built: built, originals: source.clips),
            recipe: .init(settings: settings, order: "", keeps: []))
        report.fillReasons(current: result.clips)
        VideoPatternRules.stamp(&report, pattern: pattern, previousID: nil, result: result)
        report.recipe?.manualBaseline = VM4Baseline.capture(result)
        result.autoEditReport = report
        work.restore(result)
        HandEdits.remember(work)
        result = work.snapshot()
        try Task.checkCancellation()
        let library = ProjectLibrary.shared
        let meta = library.create(name: Self.name(pattern.name, index: index))
        guard ProjectStore.saveNow(result, projectID: meta.id) else {
            library.delete(id: meta.id)
            throw CocoaError(.fileWriteUnknown)
        }
        savedCopy = true
        if VM4SeriesSettings.warn(enabled: captions, count: result.subtitles.count, partial: partial) {
            incomplete.append(index + 1)
        }
        library.touch(id: meta.id, duration: CompositionBuilder.totalDuration(for: result), clipCount: result.clips.count)
        library.flush()
    }
}
