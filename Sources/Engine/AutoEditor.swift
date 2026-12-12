import Foundation
import CoreGraphics
import UIKit

// =====================================================================
// おまかせ編集(ワンタップ編集)・テンプレート・スライドショー。
//
// build:
//   1. ハイライト(渡されなければ HighlightAnalyzer で解析)からスコア順に区間を選び、
//      targetDuration に収める(0 なら全クリップをそのまま使う)。各クリップから最低 1 件を
//      優先して拾い、足りなければ区間を前後に延ばす
//   2. スタイルに応じたトランジション、ルック(DocumentaryStyle / フィルタ)、BGM 音量、ダッキング
//   3. useBGMBeats かつ BGM があれば、カットの位置を近いビートに寄せる(BeatDetector)
//   4. addTitleCard なら先頭にタイトルカード
//   5. 字幕・マーカー・テキスト・オーバーレイなど出力タイムライン上の部品は、残った区間に
//      対応する新しい時刻へ移し替える(残らなかった部品は外す)
//   クリップの id は保つ(同じクリップから複数の区間を使うときは 2 つ目以降が duplicated())。
// slideshow:
//   写真を静止画クリップ(duration 3600、endTime = 1 枚の秒数)にし、ズームイン/アウトを交互に付ける。
// progress は 0...1(バックグラウンドのスレッドから呼ばれることがある)。
// =====================================================================

enum AutoEditorError: LocalizedError {
    case noClips
    case noImages
    case noMaterial

    var errorDescription: String? {
        switch self {
        case .noClips: return String(localized: "クリップがありません。先に動画を追加してください")
        case .noImages: return String(localized: "読み込める写真がありません")
        case .noMaterial: return String(localized: "使える区間が見つかりませんでした。目標の長さを変えてお試しください")
        }
    }
}

enum AutoEditor {

    // MARK: - テンプレート

    struct Template: Identifiable {
        let id: String
        let name: String
        let description: String
        let settings: AutoEditSettings
        let kind: FormatKind?
        /// build のあとにかけるリール風の仕上げ(ReelFinisher.swift)
        var finish: ReelFinish? = nil
    }

    static let templates: [Template] = [
        Template(id: "reelTempoTalk",
                 name: String(localized: "テンポ系トーク(リール風)"),
                 description: String(localized: "無音と言いよどみを詰め、カットごとに寄り・引き。話題の変わり目に白飛びフラッシュ。字幕は話している言葉が黄色になる小さめの文字。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 0, useBGMBeats: false,
                                            addTitleCard: false, titleText: "", addTransitions: false,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil,
                 finish: .tempoTalk),
        Template(id: "reelKurashi",
                 name: String(localized: "丁寧な暮らし(リール風)"),
                 description: String(localized: "落ち着いた場面を 40 秒に。自然光のような明るくやわらかい色、ゆっくりしたディゾルブ、細い明朝のタイトルと字幕。"),
                 settings: AutoEditSettings(style: .vlog, targetDuration: 40, useBGMBeats: false,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .kurashi),
        Template(id: "reelRecipe",
                 name: String(localized: "料理レシピ(手元・テンポ)"),
                 description: String(localized: "手元の作業を 45 秒にテンポよく。おいしそうに見える暖かい色、つなぎ無しのカット、帯つきの読みやすい字幕と大きなタイトル。"),
                 settings: AutoEditSettings(style: .howto, targetDuration: 45, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: false,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .recipe),
        Template(id: "reelRoomTour",
                 name: String(localized: "ルームツアー"),
                 description: String(localized: "部屋の様子を 45 秒に。白い壁が明るく見える色、部屋から部屋へ流れるつなぎ、冒頭に「ROOM TOUR」。"),
                 settings: AutoEditSettings(style: .vlog, targetDuration: 45, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .roomTour),
        Template(id: "reelTravelBeat",
                 name: String(localized: "旅行ハイライト(ビート)"),
                 description: String(localized: "旅の動きのある場面を BGM のビートに合わせて 20 秒。鮮やかな色、ズームブラーとホイップのつなぎ、冒頭に「TRIP」。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 20, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .travelBeat),
        Template(id: "reelGRWM",
                 name: String(localized: "ファッション・GRWM"),
                 description: String(localized: "顔が映る場面と話を優先して 30 秒。肌がきれいに見える明るい色と美肌、テンポのいいフラッシュ、話している言葉に色が付く字幕。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 30, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil,
                 finish: .grwm),
        Template(id: "reelPet",
                 name: String(localized: "ペット"),
                 description: String(localized: "動きのあるかわいい場面をビートに合わせて 30 秒。明るく暖かい色、ときどき寄るつなぎ、手書き風のポップな字幕。"),
                 settings: AutoEditSettings(style: .family, targetDuration: 30, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .pet),
        Template(id: "reelCafe",
                 name: String(localized: "カフェ巡り"),
                 description: String(localized: "お店の雰囲気を 30 秒に。フィルムのような暖かく落ち着いた色、ゆっくりめのディゾルブ、細い明朝の字幕。"),
                 settings: AutoEditSettings(style: .vlog, targetDuration: 30, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .cafe),
        Template(id: "reelBeforeAfter",
                 name: String(localized: "Before/After"),
                 description: String(localized: "クリップを並べた順のまま、最初に「BEFORE」、最後に「AFTER」。After の直前で白く光らせる。色は変えない。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 0, useBGMBeats: false,
                                            addTitleCard: false, titleText: "", addTransitions: false,
                                            applyLook: false, preferFaces: false, preferSpeech: false),
                 kind: nil,
                 finish: .beforeAfter),
        Template(id: "reelGameHighlight",
                 name: String(localized: "ゲーム実況ハイライト"),
                 description: String(localized: "盛り上がって話している場面を 30 秒に。くっきりした色、ときどきグリッチのつなぎ、太い縁取りの字幕。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 30, useBGMBeats: false,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: true),
                 kind: nil,
                 finish: .gameHighlight),
        Template(id: "short15",
                 name: String(localized: "ショート15秒"),
                 description: String(localized: "いちばん動きのある 15 秒。ビートに合わせた短いカット、鮮やかな色。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 15, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: false),
                 kind: nil),
        Template(id: "talkShort30",
                 name: String(localized: "トーク系ショート30秒"),
                 description: String(localized: "話している場面を文の切れ目で拾って 30 秒。顔が映る場面を優先。"),
                 settings: AutoEditSettings(style: .short, targetDuration: 30, useBGMBeats: false,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil),
        Template(id: "vlogShort30",
                 name: String(localized: "Vlogショート30秒"),
                 description: String(localized: "動きのある場面をビートに合わせて 30 秒。暖かい色味。"),
                 settings: AutoEditSettings(style: .vlog, targetDuration: 30, useBGMBeats: true,
                                            addTitleCard: false, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: false),
                 kind: nil),
        Template(id: "documentary60",
                 name: String(localized: "ドキュメンタリー60秒"),
                 description: String(localized: "会話と表情を中心に 60 秒へ。ディゾルブと黒へのフェード、落ち着いた色味。"),
                 settings: AutoEditSettings(style: .documentary, targetDuration: 60, useBGMBeats: false,
                                            addTitleCard: true, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil),
        Template(id: "vlog90",
                 name: String(localized: "旅Vlog 90秒"),
                 description: String(localized: "動きのある場面を集めて 90 秒。BGM のビートに合わせてカット、暖かいシネマ調。"),
                 settings: AutoEditSettings(style: .vlog, targetDuration: 90, useBGMBeats: true,
                                            addTitleCard: true, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: false),
                 kind: nil),
        Template(id: "family",
                 name: String(localized: "家族の1日"),
                 description: String(localized: "顔が映っている場面と会話を大切に 2 分へ。やわらかいディゾルブ。"),
                 settings: AutoEditSettings(style: .family, targetDuration: 120, useBGMBeats: false,
                                            addTitleCard: true, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil),
        Template(id: "product",
                 name: String(localized: "商品紹介"),
                 description: String(localized: "説明している場面を優先して 45 秒。色味はそのまま、短いディゾルブ。"),
                 settings: AutoEditSettings(style: .howto, targetDuration: 45, useBGMBeats: false,
                                            addTitleCard: true, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: false, preferSpeech: true),
                 kind: nil),
        Template(id: "interview",
                 name: String(localized: "対談ダイジェスト"),
                 description: String(localized: "話している区間を文の切れ目で拾って 3 分のダイジェストに。BGM は会話中に下げる。"),
                 settings: AutoEditSettings(style: .documentary, targetDuration: 180, useBGMBeats: false,
                                            addTitleCard: true, titleText: "", addTransitions: true,
                                            applyLook: true, preferFaces: true, preferSpeech: true),
                 kind: nil),
    ]

    // MARK: - 内部表現

    /// 新しいクリップ 1 つ分: 元クリップの番号と元素材上の範囲
    private struct Piece {
        var clipIndex: Int
        var start: Double
        var end: Double
        var speed: Double
        /// 新しい出力タイムライン上の開始(トランジションの重なりは考慮しない)
        var timelineStart: Double = 0

        var outputDuration: Double { max(0, end - start) / max(speed, 0.01) }
    }

    private struct Candidate {
        var piece: Piece
        var score: Double
    }

    // MARK: - おまかせ編集

    static func build(snapshot: ProjectSnapshot, settings: AutoEditSettings, highlights: [HighlightSegment]?,
                      progress: ((Double) -> Void)?) async throws -> ProjectSnapshot {
        guard !snapshot.clips.isEmpty else { throw AutoEditorError.noClips }
        progress?(0.02)

        var segments: [HighlightSegment] = highlights ?? []
        if highlights == nil, settings.targetDuration > 0 {
            segments = try await HighlightAnalyzer.analyze(snapshot: snapshot, settings: settings) { fraction in
                progress?(0.02 + 0.63 * fraction)
            }
        }
        try Task.checkCancellation()
        progress?(0.66)

        // 見どころを先に探していて解析を飛ばしたときなど、声の区間が無いクリップがあれば音声だけ解析する
        try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot) { fraction in
            progress?(0.66 + 0.06 * fraction)
        }
        try Task.checkCancellation()
        // ディゾルブなどで音が重なる分だけ余白を広げる(文末がフェードで削られないように)
        let guardSpeech = SpeechGuard(snapshot: snapshot, pad: 0.15 + maxTransitionDuration(settings: settings))
        var pieces = plan(clips: snapshot.clips, settings: settings, highlights: segments, guardSpeech: guardSpeech)
        guard !pieces.isEmpty else { throw AutoEditorError.noMaterial }
        let transitions = transitionPlan(count: pieces.count, settings: settings)

        if settings.useBGMBeats, let bgmURL = snapshot.audio.bgmURL {
            var beats: [Double] = []
            do {
                // 使う長さ(できあがりの長さ + 少し)だけを読む(1 時間の曲を全部読むとメモリを使いすぎる)
                let covering = pieces.reduce(0) { $0 + $1.outputDuration } + 5
                beats = try await BeatDetector.detectBGMBeats(url: bgmURL, covering: covering,
                                                              sourceStart: snapshot.audio.bgmSourceStart, sensitivity: 0.5)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                beats = []
            }
            try Task.checkCancellation()
            if !beats.isEmpty {
                alignToBeats(&pieces, transitions: transitions, beats: beats, clips: snapshot.clips, guardSpeech: guardSpeech)
            }
        }
        progress?(0.85)
        layout(&pieces)

        // クリップ
        var newClips: [Clip] = []
        var usedOriginal = Set<Int>()
        for (i, piece) in pieces.enumerated() {
            let original = snapshot.clips[piece.clipIndex]
            var clip = usedOriginal.contains(piece.clipIndex) ? original.duplicated() : original
            usedOriginal.insert(piece.clipIndex)
            // 元のクリップの一部だけを使う区間は、速度カーブ・被写体フラッシュを区間に合わせ(Clip.restrictToSource)、
            // 途中で切った端には元の登場/退場アニメーション・音のフェード・J/L カットを付けない
            // (前は区間ごとに付いたままで、カットのたびに「ふわっと」が出直し、音が下がっていた)
            let cutHead = piece.start > original.startTime + 0.01
            let cutTail = piece.end < original.endTime - 0.01
            if cutHead || cutTail {
                clip.restrictToSource(piece.start, piece.end, of: original)
                clip.clearCutEdges(head: cutHead, tail: cutTail)
            }
            clip.startTime = piece.start
            clip.endTime = piece.end
            clip.transition = (i == pieces.count - 1) ? ClipTransition() : transitions[i]
            if settings.applyLook {
                applyClipLook(&clip, style: settings.style)
            }
            newClips.append(clip)
        }

        // 各切れ端の新しい開始を、再生と同じ並べ方(トランジションの重なりを引く。CompositionBuilder.timelineLayout と同じ)で決め直す。
        // layout(&pieces) は重なりを引かないので、字幕・テキスト・マーカーなどがつなぎ目ごとに重なりの分だけ遅れていた
        var placedCursor = 0.0
        for i in pieces.indices where i < newClips.count {
            pieces[i].timelineStart = placedCursor
            let placedEnd = placedCursor + newClips[i].outputDuration
            placedCursor = i + 1 < newClips.count
                ? max(placedCursor, placedEnd - CompositionBuilder.layoutOverlap(from: newClips[i], to: newClips[i + 1]))
                : placedEnd
        }

        // 出力タイムライン上の部品を移し替える
        let mapper = TimeMapper(originals: snapshot.clips, pieces: pieces)
        var subtitles: [SubtitleCue] = []
        for cue in snapshot.subtitles {
            guard let range = mapper.mapRange(start: cue.start, end: cue.end) else { continue }
            var moved = cue
            let delta = range.start - cue.start
            moved.start = range.start
            moved.end = range.end
            var words: [SubtitleWord] = []
            for word in cue.words {
                var shifted = word
                shifted.start += delta
                shifted.end += delta
                if shifted.start >= range.start - 0.05 && shifted.end <= range.end + 0.05 {
                    words.append(shifted)
                }
            }
            moved.words = words
            subtitles.append(moved)
        }
        var markers: [TimelineMarker] = []
        for marker in snapshot.markers {
            guard let time = mapper.map(marker.time) else { continue }
            var moved = marker
            moved.time = time
            markers.append(moved)
        }
        var titleCards: [TitleCard] = []
        for card in snapshot.titleCards {
            guard let time = mapper.map(card.start) else { continue }
            var moved = card
            moved.start = time
            titleCards.append(moved)
        }
        var lowerThirds: [LowerThird] = []
        for item in snapshot.lowerThirds {
            guard let time = mapper.map(item.start) else { continue }
            var moved = item
            moved.start = time
            lowerThirds.append(moved)
        }
        var overlays: [OverlayClip] = []
        for item in snapshot.overlays {
            guard let time = mapper.map(item.start) else { continue }
            var moved = item
            moved.start = time
            overlays.append(moved)
        }
        var narration: [NarrationClip] = []
        for item in snapshot.narration {
            var mapped = mapper.map(item.start)
            // 追加した曲(2 曲目以降の BGM)は、始まりがカットされた所にあっても消さない(前は曲ごと消えていた)。
            // その後ろで最初に残った所から鳴らす
            if mapped == nil, item.isMusic {
                var probe = item.start + 0.25
                while mapped == nil, probe < item.end {
                    mapped = mapper.map(probe)
                    probe += 0.25
                }
            }
            guard let time = mapped else { continue }
            var moved = item
            moved.start = time
            narration.append(moved)
        }
        var textClips: [TextClip] = []
        for item in snapshot.textClips {
            // 長さも移す(章の全長のテキストが、縮んだ章の次の章へはみ出さないように)
            guard let time = mapper.map(item.start),
                  let end = mapper.mapEnd(start: item.start, end: item.end),
                  end - time >= 0.2 else { continue }
            var moved = item
            moved.start = time
            moved.duration = end - time
            // キーフレーム(部品の先頭からの秒)も同じように写し、切られた所のキーは外す
            // (写さないと、追尾の顔モザイクやステッカーがカットのたびに顔から遅れていき、顔が映っていた)
            if !item.keyframes.isEmpty {
                let mappedKeys: [Keyframe] = item.keyframes.compactMap { key in
                    guard let t = mapper.map(item.start + key.time), t >= time - 0.0005, t <= end + 0.0005 else { return nil }
                    var k = key
                    k.time = max(0, t - time)
                    return k
                }
                if !mappedKeys.isEmpty { moved.keyframes = mappedKeys.sorted { $0.time < $1.time } }
            }
            textClips.append(moved)
        }
        var drawings: [DrawingClip] = []
        for item in snapshot.drawings {
            guard let time = mapper.map(item.start) else { continue }
            var moved = item
            moved.start = time
            drawings.append(moved)
        }
        var videoEffects: [VideoEffectClip] = []
        for item in snapshot.videoEffects {
            guard let time = mapper.map(item.start) else { continue }
            var moved = item
            moved.start = time
            videoEffects.append(moved)
        }

        // 演出・音声
        var documentary = snapshot.documentary
        if settings.applyLook {
            documentary = lookStyle(base: documentary, style: settings.style)
            // 縦長・正方形の画面では上下の黒帯を付けない(9:16 では映像の約 4 分の 3 が隠れるため)
            if !isWideCanvas(snapshot) {
                documentary.letterbox = false
            }
        }
        if settings.preferSpeech && usesDucking(settings.style) {
            documentary.autoDucking = true
            documentary.duckingLevel = 0.3
        }
        var audio = snapshot.audio
        if audio.bgmURL != nil {
            audio.bgmVolume = bgmVolume(for: settings.style)
            audio.bgmFadeOut = true
            // できあがりは新しい並びなので、BGM は全体に流す(前の動画で決めた一部の範囲は合わない)
            audio.bgmStart = 0
            audio.bgmEnd = nil
        }
        if settings.addTitleCard {
            titleCards.insert(makeTitleCard(settings: settings), at: 0)
        }
        titleCards.sort { $0.start < $1.start }
        subtitles.sort { $0.start < $1.start }
        markers.sort { $0.time < $1.time }
        progress?(1)

        return ProjectSnapshot(clips: newClips,
                               subtitles: subtitles,
                               subtitleStyle: snapshot.subtitleStyle,
                               audio: audio,
                               canvas: snapshot.canvas,
                               documentary: documentary,
                               titleCards: titleCards,
                               lowerThirds: lowerThirds,
                               overlays: overlays,
                               narration: narration,
                               textClips: textClips,
                               drawings: drawings,
                               markers: markers,
                               watermark: snapshot.watermark,
                               cover: snapshot.cover,
                               videoEffects: videoEffects)
    }

    // MARK: - スライドショー

    /// canvas: 引き継ぐ画面比率と書き出し設定。nil なら縦 9:16
    static func slideshow(images: [URL], perImageSeconds: Double, settings: AutoEditSettings,
                          bgm: URL?, canvas: CanvasSettings? = nil) async throws -> ProjectSnapshot {
        guard !images.isEmpty else { throw AutoEditorError.noImages }
        let perSafe: Double = perImageSeconds.isFinite ? perImageSeconds : 4
        // 0.1 秒まで(コマ撮り)。1 秒より短いときは、ゆっくりズームとトランジションを入れない(速すぎて、ちらつくだけになる)
        let per = min(30, max(0.1, perSafe))
        let isStopMotion: Bool = per < 1

        var clips: [Clip] = []
        for (i, url) in images.enumerated() {
            try Task.checkCancellation()
            guard let size = MediaStore.imagePixelSize(of: url) else { continue }
            let thumb = MediaStore.makeImageClipThumbnail(url: url, maxPixel: 320)
            var clip = Clip(url: url,
                            duration: 3600,
                            naturalSize: size,
                            preferredTransform: .identity,
                            hasAudio: false,
                            thumbnail: thumb,
                            name: MediaStore.displayName(for: url, fallback: String(localized: "写真")))
            clip.stillImageURL = url
            clip.startTime = 0
            clip.endTime = per
            if !isStopMotion {
                clip.animation.inType = (i % 2 == 0) ? .zoomIn : .zoomOut
            }
            clip.animation.inDuration = min(per, 6)
            clip.animation.outType = .none
            clips.append(clip)
        }
        guard !clips.isEmpty else { throw AutoEditorError.noImages }

        var pieces: [Piece] = []
        for i in clips.indices {
            pieces.append(Piece(clipIndex: i, start: 0, end: per, speed: 1))
        }
        let transitions = transitionPlan(count: pieces.count, settings: settings)

        if settings.useBGMBeats, let bgmURL = bgm {
            var beats: [Double] = []
            do {
                // 使う長さ(1 枚あたり最大 1.5 倍まで延ばす分 + 少し)だけを読む
                let covering = per * Double(clips.count) * 1.5 + 5
                beats = try await BeatDetector.detectBGMBeats(url: bgmURL, covering: covering, sensitivity: 0.5)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                beats = []
            }
            if !beats.isEmpty {
                // ビートに寄せるときは 1 枚あたり 1.5 倍まで延ばしてよい
                var limits = clips
                for i in limits.indices { limits[i].endTime = per * 1.5 }
                // 写真だけなので話し声はない(空のガード)
                alignToBeats(&pieces, transitions: transitions, beats: beats, clips: limits, guardSpeech: SpeechGuard())
            }
        }
        try Task.checkCancellation()

        for i in clips.indices {
            clips[i].endTime = max(isStopMotion ? 0.1 : 1, pieces[i].end)
            clips[i].transition = (i == clips.count - 1 || isStopMotion) ? ClipTransition() : transitions[i]
            clips[i].animation.inDuration = min(clips[i].endTime, 6)
            if settings.applyLook {
                applyClipLook(&clips[i], style: settings.style)
            }
        }

        var audio = AudioSettings()
        if let bgmURL = bgm {
            audio.bgmURL = bgmURL
            audio.bgmName = MediaStore.displayName(for: bgmURL, fallback: "BGM")
            audio.bgmVolume = 0.6
            audio.bgmFadeOut = true
        }
        var documentary = DocumentaryStyle()
        if settings.applyLook {
            documentary = lookStyle(base: documentary, style: settings.style)
        }
        var titleCards: [TitleCard] = []
        if settings.addTitleCard {
            titleCards.append(makeTitleCard(settings: settings))
        }
        let resolvedCanvas: CanvasSettings = canvas ?? {
            var c = CanvasSettings()
            c.aspect = .portrait9x16
            // 横の写真も切らずに、背景をぼかして縦の画面に収める
            c.scaling = .fitBlur
            return c
        }()
        // 縦長・正方形の画面では上下の黒帯を付けない(映像の大半が隠れるため)
        if !isWideCanvas(ProjectSnapshot(clips: clips, subtitles: [], subtitleStyle: SubtitleStyle.starter,
                                         audio: audio, canvas: resolvedCanvas)) {
            documentary.letterbox = false
        }

        return ProjectSnapshot(clips: clips,
                               subtitles: [],
                               subtitleStyle: SubtitleStyle.starter,
                               audio: audio,
                               canvas: resolvedCanvas,
                               documentary: documentary,
                               titleCards: titleCards,
                               lowerThirds: [],
                               overlays: [],
                               narration: [],
                               textClips: [],
                               drawings: [],
                               markers: [],
                               watermark: WatermarkSettings(),
                               cover: CoverSettings())
    }

    // MARK: - 区間の選択

    private static func plan(clips: [Clip], settings: AutoEditSettings, highlights: [HighlightSegment],
                             guardSpeech: SpeechGuard) -> [Piece] {
        let target = settings.targetDuration
        if target <= 0 {
            var all: [Piece] = []
            for (i, clip) in clips.enumerated() where clip.trimmedDuration > 0.05 {
                all.append(Piece(clipIndex: i, start: clip.startTime, end: clip.endTime, speed: clip.speed))
            }
            return all
        }

        var indexByID: [UUID: Int] = [:]
        for (i, clip) in clips.enumerated() { indexByID[clip.id] = i }

        var candidates: [Candidate] = []
        for segment in highlights {
            guard let index = indexByID[segment.clipID] else { continue }
            let clip = clips[index]
            // 話の途中から始めたり、途中で終えたりしない(文の始まりから終わりまでに広げる)
            let s = guardSpeech.safeStart(max(clip.startTime, segment.start), clip: index, lower: clip.startTime)
            let e = guardSpeech.safeEnd(min(clip.endTime, segment.end), clip: index, upper: clip.endTime)
            guard e - s >= 0.8 else { continue }
            candidates.append(Candidate(piece: Piece(clipIndex: index, start: s, end: e, speed: clip.speed),
                                        score: segment.score))
        }
        if candidates.isEmpty {
            return evenPlan(clips: clips, target: target, guardSpeech: guardSpeech)
        }
        candidates.sort { $0.score > $1.score }

        var chosen: [Piece] = []
        var total = 0.0
        var taken = [Bool](repeating: false, count: candidates.count)

        // 1) 各クリップから最高の 1 件。クリップ順ではなく、その 1 件の点数が高いクリップから入れる
        //    (前はクリップ順だったので、クリップが多くて全部は入らないとき、先頭の数本だけで目標の長さが埋まり、
        //     後ろのクリップの良い場面が使われなかった。選んだ区間は下でクリップ順に並べ直す)
        var bestPerClip: [Int] = []
        var seenClips = Set<Int>()
        for ci in candidates.indices {
            let clipIndex = candidates[ci].piece.clipIndex
            if seenClips.contains(clipIndex) { continue }
            seenClips.insert(clipIndex)
            bestPerClip.append(ci)
        }
        for ci in bestPerClip {
            if total >= target - 0.25 { break }
            var piece = candidates[ci].piece
            if total + piece.outputDuration > target {
                let allowed = target - total
                if allowed < 1.5 { continue }
                // 話の途中で切らない: 話の切れ目まで戻す(短くなりすぎるなら使わない)
                let cut = guardSpeech.retreatToSafe(piece.start + allowed * piece.speed, clip: piece.clipIndex)
                if (cut - piece.start) / piece.speed < 1.5 { continue }
                piece.end = cut
            }
            taken[ci] = true
            chosen.append(piece)
            total += piece.outputDuration
        }

        // 2) 残りをスコア順
        for ci in candidates.indices where !taken[ci] {
            if total >= target - 0.25 { break }
            var piece = candidates[ci].piece
            if overlaps(piece, chosen) { continue }
            if total + piece.outputDuration > target {
                let allowed = target - total
                if allowed < 1.5 { continue }
                let cut = guardSpeech.retreatToSafe(piece.start + allowed * piece.speed, clip: piece.clipIndex)
                if (cut - piece.start) / piece.speed < 1.5 { continue }
                piece.end = cut
            }
            taken[ci] = true
            chosen.append(piece)
            total += piece.outputDuration
        }

        chosen.sort { a, b in
            if a.clipIndex != b.clipIndex { return a.clipIndex < b.clipIndex }
            return a.start < b.start
        }

        // 3) 足りなければ前後に延ばす
        if total < target * 0.9 && !chosen.isEmpty {
            var remaining = target - total
            var passes = 0
            while remaining > 0.3 && passes < 3 {
                let share = remaining / Double(chosen.count)
                var gained = 0.0
                for i in chosen.indices {
                    let clip = clips[chosen[i].clipIndex]
                    var upper = clip.endTime
                    if i + 1 < chosen.count, chosen[i + 1].clipIndex == chosen[i].clipIndex {
                        upper = min(upper, chosen[i + 1].start - 0.05)
                    }
                    let wantSource = share * chosen[i].speed
                    let forward = min(wantSource, max(0, upper - chosen[i].end))
                    if forward > 0.01 {
                        chosen[i].end += forward
                        gained += forward / chosen[i].speed
                    }
                    var lower = clip.startTime
                    if i > 0, chosen[i - 1].clipIndex == chosen[i].clipIndex {
                        lower = max(lower, chosen[i - 1].end + 0.05)
                    }
                    let backward = min(max(0, wantSource - forward), max(0, chosen[i].start - lower))
                    if backward > 0.01 {
                        chosen[i].start -= backward
                        gained += backward / chosen[i].speed
                    }
                }
                if gained < 0.01 { break }
                remaining -= gained
                passes += 1
            }
        }
        // 最後にもう一度、すべての切れ目を話の切れ目にそろえる(延ばした所が話の途中にならないように)
        for i in chosen.indices {
            let clip = clips[chosen[i].clipIndex]
            var upper = clip.endTime
            if i + 1 < chosen.count, chosen[i + 1].clipIndex == chosen[i].clipIndex {
                upper = min(upper, chosen[i + 1].start)
            }
            var lower = clip.startTime
            if i > 0, chosen[i - 1].clipIndex == chosen[i].clipIndex {
                lower = max(lower, chosen[i - 1].end)
            }
            let clipIndex = chosen[i].clipIndex
            var newStart = guardSpeech.safeStart(chosen[i].start, clip: clipIndex, lower: lower)
            var newEnd = guardSpeech.safeEnd(chosen[i].end, clip: clipIndex, upper: upper)
            // 前後の区間が同じ発話の中で終わる/始まるなら、間を埋めてひと続きにする(区間を捨てない)
            if newEnd < chosen[i].start + 0.3, i + 1 < chosen.count, chosen[i + 1].clipIndex == clipIndex,
               guardSpeech.isInsideSpeech(chosen[i + 1].start, clip: clipIndex) {
                newEnd = chosen[i + 1].start
            }
            if newStart > chosen[i].end - 0.3, i > 0, chosen[i - 1].clipIndex == clipIndex,
               guardSpeech.isInsideSpeech(chosen[i - 1].end, clip: clipIndex) {
                newStart = chosen[i - 1].end
            }
            chosen[i].start = newStart
            chosen[i].end = newEnd
        }
        chosen = chosen.filter { $0.end - $0.start > 0.3 }
        return merged(chosen)
    }

    /// ハイライトが無いときの代替: 各クリップの真ん中から長さに比例して切り出す
    private static func evenPlan(clips: [Clip], target: Double, guardSpeech: SpeechGuard) -> [Piece] {
        var totalOut = 0.0
        for clip in clips { totalOut += clip.outputDuration }
        guard totalOut > 0 else { return [] }
        var pieces: [Piece] = []
        if totalOut <= target {
            for (i, clip) in clips.enumerated() where clip.trimmedDuration > 0.05 {
                pieces.append(Piece(clipIndex: i, start: clip.startTime, end: clip.endTime, speed: clip.speed))
            }
            return pieces
        }
        for (i, clip) in clips.enumerated() {
            let out = clip.outputDuration
            let share = target * out / totalOut
            guard share >= 1.0 else { continue }
            let sourceLength = min(clip.trimmedDuration, share * clip.speed)
            let center = (clip.startTime + clip.endTime) / 2
            var s = max(clip.startTime, center - sourceLength / 2)
            var e = min(clip.endTime, s + sourceLength)
            // ここでも話の途中で切らない
            s = guardSpeech.safeStart(s, clip: i, lower: clip.startTime)
            e = guardSpeech.safeEnd(e, clip: i, upper: clip.endTime)
            guard e - s > 0.3 else { continue }
            pieces.append(Piece(clipIndex: i, start: s, end: e, speed: clip.speed))
        }
        return pieces
    }

    private static func overlaps(_ piece: Piece, _ others: [Piece]) -> Bool {
        for other in others where other.clipIndex == piece.clipIndex {
            if piece.start < other.end - 0.01 && piece.end > other.start + 0.01 { return true }
        }
        return false
    }

    /// 同じクリップで隣り合う(すき間 0.3 秒未満)区間をつなぐ
    private static func merged(_ pieces: [Piece]) -> [Piece] {
        var result: [Piece] = []
        for piece in pieces {
            if var last = result.last, last.clipIndex == piece.clipIndex, piece.start - last.end < 0.3 {
                last.end = max(last.end, piece.end)
                result[result.count - 1] = last
            } else {
                result.append(piece)
            }
        }
        return result
    }

    /// 出力タイムライン上の開始(トランジションの重なりは考慮しない。EditorProject.clipStartTimes と同じ)
    private static func layout(_ pieces: inout [Piece]) {
        var cursor = 0.0
        for i in pieces.indices {
            pieces[i].timelineStart = cursor
            cursor += pieces[i].outputDuration
        }
    }

    // MARK: - トランジション・ビート

    private static func transitionPlan(count: Int, settings: AutoEditSettings) -> [ClipTransition] {
        guard settings.addTransitions else {
            return [ClipTransition](repeating: ClipTransition(), count: count)
        }
        var result: [ClipTransition] = []
        for i in 0..<count {
            let t: ClipTransition
            switch settings.style {
            case .documentary:
                t = (i % 4 == 3) ? ClipTransition(type: .fadeBlack, duration: 0.6)
                                 : ClipTransition(type: .dissolve, duration: 0.6)
            case .vlog:
                t = ClipTransition(type: .dissolve, duration: 0.4)
            case .short:
                t = (i % 3 == 2) ? ClipTransition(type: .zoomIn, duration: 0.25) : ClipTransition()
            case .family:
                t = ClipTransition(type: .dissolve, duration: 0.5)
            case .howto:
                t = ClipTransition(type: .dissolve, duration: 0.3)
            }
            result.append(t)
        }
        return result
    }

    /// スタイルで使うトランジションの最長(秒)。話し声の余白をこの分だけ広げる
    static func maxTransitionDuration(settings: AutoEditSettings) -> Double {
        guard settings.addTransitions else { return 0 }
        switch settings.style {
        case .documentary: return 0.6
        case .vlog: return 0.4
        case .short: return 0.25
        case .family: return 0.5
        case .howto: return 0.3
        }
    }

    /// 各カット(トランジションの中央)が近いビートに乗るよう、区間の終わりを前後させる
    private static func alignToBeats(_ pieces: inout [Piece], transitions: [ClipTransition], beats: [Double], clips: [Clip],
                                     guardSpeech: SpeechGuard) {
        guard pieces.count >= 2, !beats.isEmpty else { return }
        let sorted = beats.sorted()
        var cursor = 0.0
        for i in 0..<(pieces.count - 1) {
            let out = pieces[i].outputDuration
            // 話を消さないつなぎ方(keepsContent)は重ならないので、切れ目はクリップの終わり
            let overlap: Double = (i < transitions.count && transitions[i].isActive && !transitions[i].keepsContent)
                ? transitions[i].duration : 0
            let cutTime = cursor + out - overlap / 2
            let tolerance = min(0.5, out * 0.25)

            var nearest: Double? = nil
            var bestDistance = Double.greatestFiniteMagnitude
            for beat in sorted {
                let distance = abs(beat - cutTime)
                if distance < bestDistance {
                    bestDistance = distance
                    nearest = beat
                }
                if beat > cutTime + tolerance { break }
            }

            var newOut = out
            if let beat = nearest, bestDistance <= tolerance {
                let candidateOut = beat - cursor + overlap / 2
                let clip = clips[pieces[i].clipIndex]
                var limit = clip.endTime
                if pieces[i + 1].clipIndex == pieces[i].clipIndex {
                    limit = min(limit, pieces[i + 1].start)
                }
                let newEnd = pieces[i].start + candidateOut * pieces[i].speed
                // ビートに合わせても、話の途中になる所では動かさない
                if candidateOut >= 0.8 && newEnd <= limit + 1e-6
                    && !guardSpeech.isInsideSpeech(newEnd, clip: pieces[i].clipIndex) {
                    pieces[i].end = newEnd
                    newOut = candidateOut
                }
            }
            let effectiveOverlap = min(overlap, newOut * 0.5)
            cursor += newOut - effectiveOverlap
        }
    }

    // MARK: - ルック・音声・タイトル

    /// 横長の画面か(上下の黒帯を入れてよいか)。縦長・正方形では黒帯で映像の大半が隠れるので入れない
    static func isWideCanvas(_ snapshot: ProjectSnapshot) -> Bool {
        let size = CompositionBuilder.renderSize(for: snapshot, purpose: .export)
        guard size.width > 0, size.height > 0 else { return false }
        return size.width / size.height >= 1.3
    }

    private static func lookStyle(base: DocumentaryStyle, style: AutoEditStyle) -> DocumentaryStyle {
        var d = base
        switch style {
        case .documentary:
            d.look = .documentary
            d.lookIntensity = 0.85
            d.letterbox = true
            d.filmGrain = 0
            d.vignette = 0
            d.fadeFromToBlack = true
        case .family:
            d.look = .documentary
            d.lookIntensity = 0.6
            d.letterbox = false
            d.filmGrain = 0
            d.vignette = 0
            d.fadeFromToBlack = true
        case .vlog:
            d.look = .cinematicWarm
            d.lookIntensity = 0.7
            d.letterbox = false
            d.filmGrain = 0
            d.vignette = 0
            d.fadeFromToBlack = true
        case .short:
            d.look = LookPreset.none
            d.letterbox = false
            d.filmGrain = 0
            d.vignette = 0
            d.fadeFromToBlack = false
        case .howto:
            d.look = LookPreset.none
            d.letterbox = false
            d.filmGrain = 0
            d.vignette = 0
            d.fadeFromToBlack = true
        }
        d.dipToBlackBetweenClips = false
        return d
    }

    private static func applyClipLook(_ clip: inout Clip, style: AutoEditStyle) {
        switch style {
        case .short:
            clip.filter.preset = .vivid
            clip.filter.intensity = 0.8
        case .documentary, .vlog, .family, .howto:
            break
        }
    }

    private static func usesDucking(_ style: AutoEditStyle) -> Bool {
        switch style {
        case .documentary, .howto, .family: return true
        case .vlog, .short: return false
        }
    }

    private static func bgmVolume(for style: AutoEditStyle) -> Float {
        switch style {
        case .short, .vlog: return 0.6
        case .documentary, .family, .howto: return 0.35
        }
    }

    private static func defaultTitle(for style: AutoEditStyle) -> String {
        switch style {
        case .documentary: return String(localized: "ある日の記録")
        case .vlog: return String(localized: "旅の記録")
        case .short: return String(localized: "ハイライト")
        case .family: return String(localized: "家族の1日")
        case .howto: return String(localized: "ご紹介")
        }
    }

    private static func makeTitleCard(settings: AutoEditSettings) -> TitleCard {
        let text = settings.titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = text.isEmpty ? defaultTitle(for: settings.style) : text
        let formatter = DateFormatter()
        // 動画に焼き込まれるので端末の言語の書き方にする(暦は端末の設定によらず西暦)
        formatter.locale = .current
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        let heading = formatter.string(from: Date())
        var card = TitleCard(start: 0, heading: heading, title: title)
        switch settings.style {
        case .documentary:
            card.duration = 3
            card.opaqueBackground = true
        case .family:
            card.duration = 2.5
            card.opaqueBackground = true
        case .vlog:
            card.duration = 2
            card.opaqueBackground = false
        case .short:
            card.duration = 1.2
            card.opaqueBackground = false
        case .howto:
            card.duration = 2.5
            card.opaqueBackground = true
        }
        return card
    }

    // MARK: - 時刻の移し替え

    /// 元の出力タイムライン上の時刻 → 新しい出力タイムライン上の時刻
    private struct TimeMapper {
        let originals: [Clip]
        let originalStarts: [Double]
        let pieces: [Piece]

        init(originals: [Clip], pieces: [Piece]) {
            self.originals = originals
            self.pieces = pieces
            // 元の並びも再生と同じ並べ方(トランジションの重なりを引く。CompositionBuilder.timelineLayout と同じ)
            var starts: [Double] = []
            var cursor = 0.0
            for (i, clip) in originals.enumerated() {
                starts.append(cursor)
                let end = cursor + clip.outputDuration
                cursor = i + 1 < originals.count
                    ? max(cursor, end - CompositionBuilder.layoutOverlap(from: clip, to: originals[i + 1]))
                    : end
            }
            originalStarts = starts
        }

        /// 元タイムラインの時刻 → (元クリップ番号, 元素材上の秒)
        private func locate(_ time: Double) -> (index: Int, source: Double)? {
            guard !originals.isEmpty else { return nil }
            for (i, clip) in originals.enumerated() {
                let start = originalStarts[i]
                let end = start + clip.outputDuration
                if time < end || i == originals.count - 1 {
                    let local = max(0, min(time - start, clip.outputDuration))
                    return (i, clip.sourceTime(atOutputOffset: local))
                }
            }
            return nil
        }

        private func pieceContaining(source: Double, clipIndex: Int) -> Piece? {
            for candidate in pieces where candidate.clipIndex == clipIndex {
                if source >= candidate.start - 1e-6 && source <= candidate.end + 1e-6 { return candidate }
            }
            return nil
        }

        func map(_ time: Double) -> Double? {
            guard let located = locate(time) else { return nil }
            guard let found = pieceContaining(source: located.source, clipIndex: located.index) else { return nil }
            return found.timelineStart + (located.source - found.start) / max(found.speed, 0.01)
        }

        /// 区間 [start, end] の移し替え。片側だけ残るときは残った区間の端に合わせる
        func mapRange(start: Double, end: Double) -> (start: Double, end: Double)? {
            let length = max(0, end - start)
            let mappedStart = map(start)
            let mappedEnd = map(max(start, end - 0.001))
            if let s = mappedStart, let e = mappedEnd, e > s + 0.05 {
                return (s, e)
            }
            if let s = mappedStart, let located = locate(start),
               let found = pieceContaining(source: located.source, clipIndex: located.index) {
                let pieceEnd = found.timelineStart + found.outputDuration
                if pieceEnd - s > 0.3 {
                    return (s, min(pieceEnd, s + length))
                }
            }
            if let e = mappedEnd, let located = locate(max(start, end - 0.001)),
               let found = pieceContaining(source: located.source, clipIndex: located.index) {
                let pieceStart = found.timelineStart
                if e - pieceStart > 0.3 {
                    return (max(pieceStart, e - length), e)
                }
            }
            return nil
        }

        /// 区間の終わりの移し替え。終わりの瞬間が切られていたら、start〜end の中で残っている
        /// 最後の区間の終わりに合わせる(mapRange は最初の区間の終わりで止まる。pieces は元の順に並んでいる)
        func mapEnd(start: Double, end: Double) -> Double? {
            if let mapped = map(max(start, end - 0.001)) { return mapped }
            var last: Double? = nil
            for piece in pieces where piece.clipIndex < originals.count {
                let clip = originals[piece.clipIndex]
                let speed = max(clip.speed, 0.01)
                let origin = originalStarts[piece.clipIndex]
                let pieceStart = origin + (piece.start - clip.startTime) / speed
                let pieceEnd = origin + (piece.end - clip.startTime) / speed
                if pieceStart < end && pieceEnd > start {
                    last = piece.timelineStart + piece.outputDuration
                }
            }
            return last
        }
    }
}


// MARK: - 話している区間(この途中では切らない)

/// クリップごとの「話している区間」(元素材上の秒)。字幕の文(。!? や間で区切る)と、
/// HighlightAnalyzer が見つけた声の区間を合わせたもの。切れ目はこの区間の外にだけ置く
struct SpeechGuard {
    /// クリップの番号 → ひとまとまりの発話の区間(前後に pad 秒の余白。元素材の秒)
    private var intervals: [Int: [ClosedRange<Double>]] = [:]
    /// クリップの番号 → 素材として使える範囲(startTime...endTime)
    private var bounds: [Int: ClosedRange<Double>] = [:]
    /// この間(秒)より短い間は同じ発話とみなしてつなぐ(文の途中の小さな間を切れ目にしない)
    static let joinGap: Double = 0.6

    /// 話し声の区間なし(写真だけのスライドショーなど)
    init() {}

    /// pad: 発話の前後に取る余白(秒)。ディゾルブで音が重なる分を足して渡す
    init(snapshot: ProjectSnapshot, pad: Double = 0.15) {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        var byClip: [Int: [ClosedRange<Double>]] = [:]
        // 字幕 → 文ごとの区間(出力タイムライン → 元素材の秒)。句点などで終わらない限り、短い間はつなぐ
        let cues = snapshot.subtitles.sorted { $0.start < $1.start }
        var sentences: [(start: Double, end: Double)] = []
        var previousText = ""
        for cue in cues {
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let endsSentence = ["。", "!", "?", "！", "？", "."].contains { previousText.hasSuffix($0) }
            if var last = sentences.last, cue.start - last.end < Self.joinGap, !endsSentence {
                last.end = max(last.end, cue.end)
                sentences[sentences.count - 1] = last
            } else {
                sentences.append((cue.start, cue.end))
            }
            previousText = text
        }
        for (index, clip) in snapshot.clips.enumerated() where index < layout.count {
            let placement = layout[index]
            var list: [ClosedRange<Double>] = HighlightAnalyzer.voiceRuns(for: clip.id)
            for sentence in sentences where sentence.end > placement.start && sentence.start < placement.end {
                let a = clip.sourceTime(atOutputOffset: max(0, sentence.start - placement.start))
                let b = clip.sourceTime(atOutputOffset: min(placement.end, sentence.end) - placement.start)
                if b > a { list.append(a...b) }
            }
            byClip[index] = Self.merge(list, pad: pad)
            if clip.endTime > clip.startTime {
                bounds[index] = clip.startTime...clip.endTime
            }
        }
        intervals = byClip
    }

    /// 重なりと短い間(joinGap 未満)をつないでから、前後に pad の余白を付ける
    private static func merge(_ list: [ClosedRange<Double>], pad: Double) -> [ClosedRange<Double>] {
        let sorted = list.sorted { $0.lowerBound < $1.lowerBound }
        var joined: [ClosedRange<Double>] = []
        for range in sorted {
            if let last = joined.last, range.lowerBound <= last.upperBound + joinGap {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                joined.append(range)
            }
        }
        return joined.map { ($0.lowerBound - pad)...($0.upperBound + pad) }
    }

    /// t が話している区間の途中か(区間の端ちょうどは途中ではない)
    func isInsideSpeech(_ t: Double, clip: Int) -> Bool {
        interval(containing: t, clip: clip) != nil
    }

    private func interval(containing t: Double, clip: Int) -> ClosedRange<Double>? {
        intervals[clip]?.first { t > $0.lowerBound + 0.01 && t < $0.upperBound - 0.01 }
    }

    /// 終わりの位置: 話の途中なら、その話の終わりまで延ばす。延ばせない(upper を超える)ときは、
    /// upper が素材の端ならそこで切る(素材自体がそこで終わっている)、そうでなければ話の始まりまで戻す
    func safeEnd(_ t: Double, clip: Int, upper: Double) -> Double {
        guard let range = interval(containing: t, clip: clip) else { return t }
        if range.upperBound <= upper { return range.upperBound }
        if let bound = bounds[clip], upper >= bound.upperBound - 0.01 { return upper }
        return max(range.lowerBound, bounds[clip]?.lowerBound ?? 0)
    }

    /// 始まりの位置: 話の途中なら、その話の始まりまで戻す。戻れない(lower より前)ときは、
    /// lower が素材の端ならそこから始める、そうでなければ話の終わりまで進める
    func safeStart(_ t: Double, clip: Int, lower: Double) -> Double {
        guard let range = interval(containing: t, clip: clip) else { return t }
        if range.lowerBound >= lower { return range.lowerBound }
        if let bound = bounds[clip], lower <= bound.lowerBound + 0.01 { return lower }
        return min(range.upperBound, bounds[clip]?.upperBound ?? range.upperBound)
    }

    /// 発話(ひとまとまりの話)の始まり(元素材の秒)。pad: 0 で作ったときは実際の始まり
    func utteranceStarts(clip: Int) -> [Double] {
        (intervals[clip] ?? []).map { $0.lowerBound }
    }

    /// 長さに収めるために切るとき: 話の途中なら、その話が始まる前まで戻す
    func retreatToSafe(_ t: Double, clip: Int) -> Double {
        guard let range = interval(containing: t, clip: clip) else { return t }
        return range.lowerBound
    }
}
