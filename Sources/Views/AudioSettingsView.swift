import SwiftUI
import Observation
import UniformTypeIdentifiers
import AVFoundation

/// 「BGM・音量」で選んだ曲(BGM がもうあるときに、入れ替えるか・もう 1 曲として足すかを聞く間だけ持つ)
struct PickedSong: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

/// 追加・入れ替え・キャンセルのどれかを済ませた曲の id(AudioSettingsView.dialogClosed が、何も選ばずに閉じた曲だけを消すのに使う)
private final class SettledSongs {
    var ids: Set<UUID> = []
}

struct AudioSettingsView: View {
    @Bindable var project: EditorProject
    /// 画面を開いたときの再生位置(「もう 1 曲として追加」した曲をここから流す)
    var playhead: Double = 0

    @Environment(\.dismiss) private var dismiss
    /// 選んだ曲(BGM がもうあるとき。入れ替えるか・足すかを聞く)
    @State private var pickedSong: PickedSong?
    /// 「もう 1 曲として追加」したあとのお知らせ
    @State private var addedNote: String?
    /// 「もう 1 曲として追加」できなかった理由(再生位置が動画の終わり・今の BGM の始まりにあるとき)
    @State private var placementMessage: String?
    /// 追加・入れ替え・キャンセルのどれかを済ませた曲(吹き出しを外側のタップで閉じたときだけ、コピーしたファイルを消すため)。
    /// 画面を閉じたあとでも読めるように、値ではなく入れ物で持つ
    @State private var settledSongs = SettledSongs()

    @State private var isImporterPresented = false
    @State private var isImporting = false
    @State private var errorMessage: String?
    /// 「用意された曲」の試聴(シートを閉じたときに止める)
    @State private var bgmPreview = BGMPreviewPlayer()
    /// いまの BGM の長さ(秒。曲の開始位置のスライダーに使う)
    @State private var bgmDuration: Double = 0

    private static let audioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]

    var body: some View {
        NavigationStack {
            Form {
                bgmSection
                // 2 曲目以降(タイムラインに並ぶ。動かす・長さを変えるのはタイムラインで)
                if !musicClips.isEmpty {
                    extraSongsSection
                }
                // 音量は曲の一覧の上に置く(前は 183 曲の一覧の下で、長くスクロールしないと出てこなかった)
                volumeSection
                // アプリが作る曲(BGMLibrarySection.swift)
                BGMLibrarySection(project: project, player: bgmPreview, onPick: { url, name in
                    pick(url: url, name: name)
                })
            }
            // BGM がもうあるときは、入れ替えるか・もう 1 曲として足すかを聞く
            .confirmationDialog("この曲をどうしますか?",
                                isPresented: Binding(get: { pickedSong != nil },
                                                     set: { if !$0 { dialogClosed() } }),
                                titleVisibility: .visible,
                                presenting: pickedSong) { song in
                Button("もう 1 曲として追加(再生位置から)") { addAsExtraSong(song) }
                Button("今の BGM と入れ替える") { useAsBGM(song) }
                Button("キャンセル", role: .cancel) { discard(song) }
            }
            // 曲の一覧の読み込みと試聴の停止は、行ごとではなく画面全体で(BGMLibrarySection.swift)
            .task { await BGMTrackStore.shared.loadCatalog() }
            .task(id: project.audio.bgmURL) { await loadBGMDuration() }
            .onDisappear { bgmPreview.stop() }
            .navigationTitle("BGM・音量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .fileImporter(isPresented: $isImporterPresented,
                          allowedContentTypes: AudioSettingsView.audioTypes,
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .alert("BGMを読み込めませんでした", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        // 上の読み込み失敗のお知らせとは別の所に付ける(同じ所に 2 つ付けると片方が出ないことがある)
        .alert("ここからは追加できません", isPresented: Binding(
            get: { placementMessage != nil },
            set: { if !$0 { placementMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(placementMessage ?? "")
        }
    }

    // MARK: BGM

    private var bgmSection: some View {
        Section {
            if let name = project.audio.bgmName, project.audio.bgmURL != nil {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .foregroundStyle(Color.accentColor)
                    Text(BGMTrack.displayName(forStoredName: name))
                        .lineLimit(2)
                    Spacer()
                    Button(role: .destructive) {
                        removeBGM()
                    } label: {
                        Text("削除")
                    }
                    .buttonStyle(.borderless)
                }
                Button {
                    isImporterPresented = true
                } label: {
                    Label("別の曲を選ぶ(入れ替え・追加)", systemImage: "plus.circle")
                }
                .disabled(isImporting)
            } else {
                // 曲が無いときは、いちばん目立つ大きなボタンにする
                Button {
                    isImporterPresented = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 20, weight: .semibold))
                        Text("曲を選ぶ")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(BrandStyle.coral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .disabled(isImporting)
            }

            if isImporting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("読み込み中…")
                        .foregroundStyle(.secondary)
                }
            }

            if let addedNote {
                Label(addedNote, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            }

            if project.audio.bgmURL != nil {
                // 曲のどこから使うか(長いクラシックの有名な部分から始めるなど。0 = 頭から)
                if bgmDuration > 3 {
                    bgmStartRow
                }
                // 一部だけに流しているときは範囲を見せ、全体に戻せるようにする(範囲はタイムラインで BGM を選んで変える)
                if project.audio.bgmIsPartial {
                    bgmRangeRow
                }
                // 最初のフェードインと最後のフェードアウト(0 = しない。AudioFadePanels.swift)
                AudioFadeSliderRow(title: String(localized: "フェードイン"),
                                   value: $project.audio.bgmFadeIn,
                                   range: 0...5,
                                   compact: false)
                AudioFadeSliderRow(title: String(localized: "フェードアウト"),
                                   value: bgmFadeOutSecondsBinding,
                                   range: 0...5,
                                   compact: false)
            }
        } header: {
            Text("BGM")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if project.audio.bgmURL != nil {
                    Text("動画の一部だけに流すときは、タイムラインで BGM を選んで「ここから流す」「ここで止める」を押します")
                    Text("2 曲目を入れるときは、もう一度曲を選んで「もう 1 曲として追加」を押します")
                }
                Text("Apple Music の曲は使えません")
            }
        }
    }

    // MARK: 2 曲目以降

    /// 追加の曲(始まりの早い順)
    private var musicClips: [NarrationClip] {
        project.narration.filter { $0.isMusic }.sorted { $0.start < $1.start }
    }

    private var extraSongsSection: some View {
        Section {
            ForEach(musicClips) { clip in
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(BGMTrack.displayName(forStoredName: clip.name))
                            .lineLimit(2)
                        Text(verbatim: "\(Self.timeText(clip.start)) – \(Self.timeText(clip.end))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        project.removeNarration(id: clip.id)
                        addedNote = nil
                    } label: {
                        Text("削除")
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("追加した曲")
        } footer: {
            Text("追加した曲は、タイムラインで動かしたり、端を引っぱって長さを変えたりできます。音量やフェードは、タイムラインで曲を選んで変えます")
        }
    }

    /// 曲を選んだ: BGM がまだ無ければそのまま BGM に、あれば入れ替えるか・足すかを聞く
    private func pick(url: URL, name: String) {
        addedNote = nil
        let song = PickedSong(url: url, name: name)
        if project.audio.bgmURL == nil {
            useAsBGM(song)
        } else {
            pickedSong = song
        }
    }

    private func useAsBGM(_ song: PickedSong) {
        settledSongs.ids.insert(song.id)
        pickedSong = nil
        project.audio.bgmURL = song.url
        project.audio.bgmName = song.name
        project.audio.bgmSourceStart = 0
        // 前の曲の拍のマーカーは、新しい曲には合わないので消す
        project.markers.removeAll { $0.fromBGM }
    }

    /// 選ぶのをやめた: コピーしたファイルを消す
    private func discard(_ song: PickedSong) {
        settledSongs.ids.insert(song.id)
        pickedSong = nil
        try? FileManager.default.removeItem(at: song.url)
    }

    /// 「この曲をどうしますか?」が閉じた。iPad では吹き出しの外をタップして閉じられ、そのときは「キャンセル」の処理が走らない
    /// (前はコピーした曲のファイルが残り続けていた)。ボタンを押したときは、その処理がこの後に走ることがあるので、
    /// 少し待ってから、追加・入れ替え・キャンセルのどれも済んでいなければファイルを消す
    private func dialogClosed() {
        guard let song = pickedSong else { return }
        pickedSong = nil
        let settled = settledSongs
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if !settled.ids.contains(song.id) {
                try? FileManager.default.removeItem(at: song.url)
            }
        }
    }

    /// 選んだ曲を、再生位置から「追加の曲」としてタイムラインに置く(動画の終わりまで。曲のほうが短ければ曲の長さ)。
    /// そこで鳴っている BGM・前に追加した曲は、その位置で終わらせる(前は鳴り続けて、2 曲が重なっていた)
    private func addAsExtraSong(_ song: PickedSong) {
        settledSongs.ids.insert(song.id)
        pickedSong = nil
        let total = TimelineView.timelineDuration(for: project.snapshot())
        let bgm = project.audio.bgmRange(total: total)
        let bgmSounding = project.audio.bgmURL != nil && playhead >= bgm.start - 0.001 && playhead < bgm.end
        // 動画の終わりぎわでは足さない(前は 1 秒だけの曲になっていた)。再生位置を動かしてもらう
        if total > 0, total - playhead < min(3, total / 2) {
            try? FileManager.default.removeItem(at: song.url)
            placementMessage = String(localized: "再生位置が動画の終わりにあります。2 曲目を始めたい所へ再生位置を動かしてから、もう一度曲を選んでください。")
            return
        }
        // 今の BGM の始まりぎわでも足さない(BGM をそこで終わらせると、ほとんど鳴らなくなる)
        if bgmSounding, playhead - bgm.start < 1 {
            try? FileManager.default.removeItem(at: song.url)
            placementMessage = String(localized: "再生位置が今の BGM の始まりにあります。2 曲目を始めたい所へ再生位置を動かしてから、もう一度曲を選んでください。同じ所から別の曲にするときは「今の BGM と入れ替える」を選びます。")
            return
        }
        Task { @MainActor in
            let loaded = try? await AVURLAsset(url: song.url).load(.duration)
            let seconds = loaded.map { CMTimeGetSeconds($0) } ?? 0
            guard seconds.isFinite, seconds > 0.2 else {
                try? FileManager.default.removeItem(at: song.url)
                errorMessage = String(localized: "この形式の音声は BGM に使えません。MP3・M4A・WAV などの曲を選んでください。")
                return
            }
            // 再生位置が動画の終わりにあるときは、少し手前から(長さ 0 の曲にしない)
            let start = max(0, min(playhead, total - 1))
            let duration = min(seconds, max(total - start, 1))
            var clip = NarrationClip(url: song.url, name: song.name, start: start, duration: duration)
            clip.isMusic = true
            clip.volume = min(max(project.audio.bgmVolume, 0), 1)
            // 曲の始まりと終わりは、ぶつ切りにならないように少しフェードする(長さの 1/4 まで)
            let fade = min(1.0, duration / 4)
            clip.fadeIn = fade
            clip.fadeOut = fade
            // そこで鳴っている曲は、新しい曲のフェードインが終わる所で終わらせる(入れ替わるように聞こえる)
            var endedPrevious = false
            if bgmSounding {
                project.audio.setBGMRange(start: bgm.start, end: start + fade, total: total)
                endedPrevious = true
            }
            for i in project.narration.indices where project.narration[i].isMusic {
                let other = project.narration[i]
                guard other.start < start - 1, other.end > start + fade else { continue }
                project.narration[i].duration = start + fade - other.start
                project.narration[i].fadeOut = max(other.fadeOut, fade)
                endedPrevious = true
            }
            project.narration.append(clip)
            project.sortNarration()
            let time = Self.timeText(start)
            let name = BGMTrack.displayName(forStoredName: song.name)
            addedNote = endedPrevious
                ? String(localized: "\(time) から「\(name)」を追加しました。前の曲はそこで終わります(重ねたいときは、タイムラインで前の曲のバーを伸ばします)")
                : String(localized: "\(time) から「\(name)」を追加しました")
        }
    }

    /// BGM を流す範囲(タイムライン上の秒)。一部だけのときに出す
    private var bgmRangeRow: some View {
        let total = TimelineView.timelineDuration(for: project.snapshot())
        let range = project.audio.bgmRange(total: total)
        return HStack {
            Text("流す範囲")
            Spacer()
            Text(verbatim: "\(Self.timeText(range.start)) – \(Self.timeText(range.end))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("全体に流す") {
                let bgmStartBefore = project.audio.bgmStart
                project.audio.bgmStart = 0
                project.audio.bgmEnd = nil
                // BGM の拍のマーカーも曲と一緒に動かす
                project.moveBGMBeatMarkers(fromBGMStart: bgmStartBefore)
            }
            .buttonStyle(.borderless)
        }
    }

    /// 曲の開始位置(曲の中の秒)。動画が曲より長いときは、2 回目から曲の頭に戻ってくり返す
    private var bgmStartRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("曲の開始位置")
                Spacer()
                Text(Self.timeText(min(project.audio.bgmSourceStart, max(0, bgmDuration - 1))))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $project.audio.bgmSourceStart, in: 0...max(1, bgmDuration - 1), step: 1)
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func loadBGMDuration() async {
        guard let url = project.audio.bgmURL else {
            bgmDuration = 0
            return
        }
        let loaded = try? await AVURLAsset(url: url).load(.duration)
        let seconds = loaded.map { CMTimeGetSeconds($0) } ?? 0
        bgmDuration = (seconds.isFinite && seconds > 0) ? seconds : 0
    }

    /// フェードアウトの秒数(0 = しない)。bgmFadeOut のオン/オフはそのまま残す
    private var bgmFadeOutSecondsBinding: Binding<Double> {
        Binding(
            get: { project.audio.bgmFadeOut ? project.audio.bgmFadeOutSeconds : 0 },
            set: { newValue in
                project.audio.bgmFadeOut = newValue > 0.05
                if newValue > 0.05 { project.audio.bgmFadeOutSeconds = newValue }
            })
    }

    // MARK: 音量

    private var volumeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("BGM音量")
                    Spacer()
                    Text(percentText(project.audio.bgmVolume))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $project.audio.bgmVolume, in: 0...1)
            }
            .disabled(project.audio.bgmURL == nil)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("元の音声の音量")
                    Spacer()
                    Text(percentText(project.audio.originalVolume))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $project.audio.originalVolume, in: 0...1)
            }
        } header: {
            Text("音量")
        }
    }

    // MARK: 処理

    private func percentText(_ value: Float) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = String(localized: "もう一度「曲を選ぶ」から選び直してください。\n\n詳細: ") + error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            isImporting = true
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
                isImporting = false
            }
            do {
                let localURL = try MediaStore.importExternalFile(url)
                let name = url.deletingPathExtension().lastPathComponent
                // 読み込めない形式(MIDI・保護された曲・壊れたファイルなど)は使わずに知らせる(前はエラーにならず無音になった)
                Task { @MainActor in
                    isImporting = true
                    let usable = await AudioFileCheck.isUsableAudio(localURL)
                    isImporting = false
                    if usable {
                        pick(url: localURL, name: name)
                    } else {
                        try? FileManager.default.removeItem(at: localURL)
                        errorMessage = String(localized: "この形式の音声は BGM に使えません。MP3・M4A・WAV などの曲を選んでください。")
                    }
                }
            } catch {
                errorMessage = String(localized: "空き容量を確かめて、もう一度選んでください。Apple Music の曲は使えません。\n\n詳細: ") + error.localizedDescription
            }
        }
    }

    private func removeBGM() {
        project.audio.bgmURL = nil
        project.audio.bgmName = nil
        project.audio.bgmSourceStart = 0
        // その曲の拍のマーカーも一緒に消す
        project.markers.removeAll { $0.fromBGM }
    }
}
