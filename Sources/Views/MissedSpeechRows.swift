import SwiftUI

// =====================================================================
// 字幕の一覧の「字幕の抜けを探す」。話し声が入っているのに字幕が無い所を並べて、聞いて書き足せるようにする
// (見つけ方は MissedSpeech.swift)。音の解析は端末の中だけで、ポイントは使わない。
// =====================================================================

extension MissedSpeech {
    /// 話し声の入っている所(出来上がりの動画の秒)と、音を調べられなかった動画の数。
    /// 先に HighlightAnalyzer.ensureVoiceRuns を済ませておく
    static func voices(in snapshot: ProjectSnapshot) -> (spans: [Span], unread: Int) {
        let spans = CompositionBuilder.heardRanges(snapshot, layout: CompositionBuilder.timelineLayout(for: snapshot)) {
            HighlightAnalyzer.talkingRuns(for: $0.id) ?? []
        }
        let unread = snapshot.clips.filter {
            $0.trimmedDuration > shortest && HighlightAnalyzer.isHeard($0, in: snapshot) && HighlightAnalyzer.talkingRuns(for: $0.id) == nil
        }.count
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
    /// 音を調べられなかった動画の数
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
            do {
                try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot, progress: nil)
                try Task.checkCancellation()
            } catch {
                // 中止と調べ直しのときは、そちらが表示を決めている
                if !Task.isCancelled { self?.phase = .idle }
                return
            }
            guard let self else { return }
            let found = MissedSpeech.voices(in: snapshot)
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
                Label("話し声のある所には、どこも字幕があります。", systemImage: "checkmark.circle.fill")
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
                Text("音を調べられなかった動画: \(unread)")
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
        // 文字を大きくしているときは、1 行に入らなければ 2 段に分ける
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VM.Space.s) {
                listenButton
                Spacer(minLength: VM.Space.s)
                writeButton
            }
            VStack(alignment: .leading, spacing: 0) {
                listenButton
                writeButton
            }
        }
    }

    private var listenButton: some View {
        Button(action: listen) {
            HStack(spacing: VM.Space.s) {
                Image(systemName: "play.circle.fill")
                    .font(VM.Font.heading)
                Text(verbatim: time)
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("聞く"))
        .accessibilityValue(Text(verbatim: time))
    }

    private var writeButton: some View {
        Button(action: write) {
            Label("字幕を書く", systemImage: "square.and.pencil")
                .font(VM.Font.body)
                .lineLimit(1)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isDisabled)
    }
}
