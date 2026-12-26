import AVFoundation
import SwiftUI

// =====================================================================
// 字幕の一覧の「字幕の抜けを探す」。話し声が入っているのに字幕が無い所を並べて、聞いて書き足せるようにする
// (見つけ方は MissedSpeech.swift)。音の解析は端末の中だけで、ポイントは使わない。
// =====================================================================

extension MissedSpeech {
    /// メインの動画のほかの、話し声が入っていることのある音 1 つ
    /// (録音したナレーション・読み上げ・動画から切り離した音声・音の出る重ねた動画)
    struct Extra {
        /// 音を調べるためのクリップ(id は部品と同じ。時刻は元素材の秒)
        var clip: Clip
        /// 出来上がりの動画での始まり(秒)
        var start: Double
        var speed: Double = 1

        /// 元素材の区間を、出来上がりの動画の秒にする(使っていない所なら nil)
        func span(_ run: ClosedRange<Double>) -> Span? {
            let from = max(run.lowerBound, clip.startTime)
            let to = min(run.upperBound, clip.endTime)
            guard to > from else { return nil }
            return (start: start + (from - clip.startTime) / speed, end: start + (to - clip.startTime) / speed)
        }
    }

    static func extras(in snapshot: ProjectSnapshot) -> [Extra] {
        var result: [Extra] = []
        for item in snapshot.narration where TranscriptionService.isSpoken(item) && item.effectiveVolume > 0.01 {
            result.append(Extra(clip: TranscriptionService.narrationSourceClip(item, sourceStart: item.sourceStart, sourceEnd: item.sourceEnd),
                                start: item.start))
        }
        for item in snapshot.overlays where !item.isImage && item.volume > 0.01 && item.duration >= 0.3 {
            let speed = max(item.speed, 0.01)
            let start = max(0, item.sourceStart)
            let end = start + item.duration * speed
            var clip = Clip(id: item.id, url: item.url, duration: max(end, item.sourceDuration), naturalSize: .zero,
                            preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: item.name)
            clip.startTime = start
            clip.endTime = item.sourceDuration > start ? min(end, item.sourceDuration) : end
            result.append(Extra(clip: clip, start: item.start, speed: speed))
        }
        return result
    }

    /// 話し声の入っている所(出来上がりの動画の秒)と、音を調べられなかった動画・音声の数。
    /// 先に HighlightAnalyzer.ensureVoiceRuns を済ませておく
    static func voices(in snapshot: ProjectSnapshot, extras: [Extra]) -> (spans: [Span], unread: Int) {
        var spans = CompositionBuilder.heardRanges(snapshot, layout: CompositionBuilder.timelineLayout(for: snapshot)) {
            HighlightAnalyzer.talkingRuns(for: $0.id) ?? []
        }
        for extra in extras {
            spans += (HighlightAnalyzer.talkingRuns(for: extra.clip.id) ?? []).compactMap { extra.span($0) }
        }
        let heard = snapshot.clips.filter { HighlightAnalyzer.isHeard($0, in: snapshot) } + extras.map(\.clip)
        let unread = heard.filter { $0.trimmedDuration > shortest && HighlightAnalyzer.talkingRuns(for: $0.id) == nil }.count
        return (spans: spans, unread: unread)
    }
}

/// 進み具合と結果。字幕の画面が持つ(行に持たせると、一覧を送ったときに消えることがある)
@MainActor
@Observable
final class MissedSpeechSearch {
    enum Phase: Equatable {
        case idle, searching, done
    }

    private(set) var phase = Phase.idle
    /// 話し声の入っている所(出来上がりの動画の秒)
    private(set) var voices: [MissedSpeech.Span] = []
    /// 音を調べられなかった動画・音声の数
    private(set) var unread = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {}

    /// 調べ終わったところから始める(画面の見本を描くとき)
    init(voices: [MissedSpeech.Span], unread: Int = 0) {
        self.voices = voices
        self.unread = unread
        phase = .done
    }

    func start(_ snapshot: ProjectSnapshot) {
        task?.cancel()
        phase = .searching
        task = Task { [weak self] in
            var extras: [MissedSpeech.Extra] = []
            do {
                for extra in MissedSpeech.extras(in: snapshot) {
                    // 音の入っていない重ねた動画は、調べない(読めないファイルは、調べられなかった数に入れる)
                    let tracks = try? await AVURLAsset(url: extra.clip.url).loadTracks(withMediaType: .audio)
                    if tracks?.isEmpty != true { extras.append(extra) }
                }
                var all = snapshot
                all.clips += extras.map(\.clip)
                try await HighlightAnalyzer.ensureVoiceRuns(snapshot: all, progress: nil)
                try Task.checkCancellation()
            } catch {
                // 中止と調べ直しのときは、そちらが表示を決めている
                if !Task.isCancelled { self?.phase = .idle }
                return
            }
            guard let self else { return }
            let found = MissedSpeech.voices(in: snapshot, extras: extras)
            self.voices = found.spans
            self.unread = found.unread
            self.phase = .done
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if phase == .searching { phase = .idle }
    }
}

/// 一覧に入れる行(調べる前・調べている間・結果)
struct MissedSpeechRows: View {
    let search: MissedSpeechSearch
    let captions: [SubtitleCue]
    let isDisabled: Bool
    let start: () -> Void
    let listen: (MissedSpeech.Spot) -> Void
    let write: (MissedSpeech.Spot) -> Void

    var body: some View {
        switch search.phase {
        case .idle:
            Button(action: start) {
                Label("字幕の抜けを探す", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(isDisabled)
            .vmSubtitleRows()
        case .searching:
            HStack(spacing: VM.Space.s) {
                ProgressView()
                Text("話し声の入っている所を調べています…")
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("キャンセル") { search.cancel() }
                    .buttonStyle(.borderless)
            }
            .vmSubtitleRows()
        case .done:
            MissedSpeechResults(spots: MissedSpeech.spots(voices: search.voices,
                                                          captions: captions.map { (start: $0.start, end: $0.end) }),
                                unread: search.unread, isDisabled: isDisabled, listen: listen, write: write)
        }
    }
}

private struct MissedSpeechResults: View {
    let spots: [MissedSpeech.Spot]
    let unread: Int
    let isDisabled: Bool
    let listen: (MissedSpeech.Spot) -> Void
    let write: (MissedSpeech.Spot) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            if spots.isEmpty {
                Label("字幕の抜けは見つかりませんでした。", systemImage: unread == 0 ? "checkmark.circle.fill" : "magnifyingglass")
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
            } else {
                Text("話し声があるのに、字幕が無い所: \(spots.count)")
                    .font(VM.Font.body.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                Text("周りの人の声のこともあります。聞いてみて、要る所だけ書いてください。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            if unread > 0 {
                Text("音を調べられなかった動画・音声: \(unread)")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
            }
        }
        .padding(.vertical, VM.Space.xs)
        .vmSubtitleRows()

        ForEach(spots.prefix(MissedSpeech.most)) { spot in
            MissedSpeechRow(spot: spot, isDisabled: isDisabled, listen: { listen(spot) }, write: { write(spot) })
                .vmSubtitleRows()
        }
        if spots.count > MissedSpeech.most {
            Text("書き足すと、続きが出ます。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .vmSubtitleRows()
        }
    }
}

private struct MissedSpeechRow: View {
    let spot: MissedSpeech.Spot
    let isDisabled: Bool
    let listen: () -> Void
    let write: () -> Void

    private var time: String { "\(subtitleTimeString(spot.start)) – \(subtitleTimeString(spot.end))" }

    var body: some View {
        // 1 行に入らなければ(狭い画面・大きい文字)、2 段に分ける
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VM.Space.s) {
                listenButton(oneLine: true)
                Spacer(minLength: VM.Space.s)
                writeButton(oneLine: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                listenButton(oneLine: false)
                writeButton(oneLine: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private func listenButton(oneLine: Bool) -> some View {
        Button(action: listen) {
            HStack(spacing: VM.Space.s) {
                Image(systemName: "play.circle.fill")
                    .font(VM.Font.heading)
                Text(verbatim: time)
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(oneLine ? 1 : 0.6)
                    .fixedSize(horizontal: oneLine, vertical: true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("聞く"))
        .accessibilityValue(Text(verbatim: time))
    }

    private func writeButton(oneLine: Bool) -> some View {
        Button(action: write) {
            // 一覧の中の Label は、幅を小さく見積もって文字が切れるので使わない
            HStack(spacing: VM.Space.s) {
                Image(systemName: "square.and.pencil")
                Text("字幕を書く")
                    .lineLimit(oneLine ? 1 : nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: oneLine, vertical: true)
            }
            .font(VM.Font.body)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isDisabled)
    }
}
