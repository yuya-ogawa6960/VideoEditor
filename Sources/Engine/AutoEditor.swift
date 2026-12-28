import Foundation
import CoreGraphics
import UIKit

// =====================================================================
// おまかせ編集(ワンタップ編集)・テンプレート・スライドショー。
//
// build:
//   1. ハイライト(渡されなければ HighlightAnalyzer で解析)からスコア順に区間を選び、
//      targetDuration に収める(0 なら全クリップをそのまま使う)。1 カットはスタイルとテンポ(pace)の長さまで
//      (長い話は文の切れ目で切る)。各クリップから最低 1 件を優先して拾い、足りなければ見どころ以外の所から足し、
//      最後の手段として区間を前後に延ばす。並べ方は plan の orderPieces(撮った順・見どころから・planHints)
//   2. トランジションは場面(クリップ)が変わる所だけ(cutTransitions)、ルック(DocumentaryStyle / フィルタ)、
//      BGM 音量、ダッキング(話していない切れ端の音は BGM の下に下げる)
//   3. useBGMBeats かつ BGM があれば、曲のテンポから拍の格子を作り、1 カットを拍の倍数にしてカットを拍に置く
//      (「全部使う」は近いビートに寄せるだけ)。最後に長さを頼まれた長さの ±10% に収める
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
        /// 見どころの点数(並べ方・外す順に使う)
        var score: Double = 0
        /// 外から渡された区間(planHints.shots)の並び順。nil なら指定なし
        var orderKey: Double? = nil
        /// 話のクリップで、音のない間だけを切った切れ端(TalkPlanner)。このあとの手直し
        /// (曲の拍・長さ合わせ・短いカットの手直し・話の端まで広げる)では動かさない
        var locked: Bool = false
        /// スローで見せる所で、クリップの速さに掛ける速さ(speed には、もう入っている)
        var slow: Double = 1
        /// 技を並べた作品(スケボー・スノボ)での役割
        var role: SkatePlan.Role? = nil

        var outputDuration: Double { max(0, end - start) / max(speed, 0.01) }
    }

    private struct Candidate {
        var piece: Piece
        var score: Double
    }

    // MARK: - おまかせ編集

    /// readSpoken: 話のクリップを受け取り、言い直し・言いよどみの所(クリップの ID → 元素材の秒)を返す(SpokenReader)。
    /// どの話を残すかを決める前に 1 回だけ呼ぶ。nil なら、音の間だけを見て作る。
    /// foundBeats: ビートに合わせるとき、曲のビートを読み取れたか(読めなければ、合わせずに作る)。
    /// songStart: 曲が鳴り始める所(できあがりの秒。クリップ 1 つだけを作るときは、前から鳴っているので負になる)。
    /// foundBoard: 技を並べて作ったとき(スケボー・スノボ)、仕上げに渡すこと
    static func build(snapshot: ProjectSnapshot, settings: AutoEditSettings, highlights: [HighlightSegment]?,
                      readSpoken: (([Clip]) async throws -> [UUID: [SpokenTidy.Drop]])? = nil,
                      foundBeats: ((Bool) -> Void)? = nil, songStart: Double = 0, foundBoard: ((BoardCut) -> Void)? = nil,
                      progress: ((Double) -> Void)?) async throws -> ProjectSnapshot {
        guard !snapshot.clips.isEmpty else { throw AutoEditorError.noClips }
        progress?(0.02)
        // AI カットは、AI が選んだ所の外を映さない(長さに合わせて延ばさない。拍には、終わりを少し早めて合わせる)
        let exclusive = settings.planHints?.exclusiveShots == true && settings.targetDuration > 0

        // スケボー・スノボ: 見どころの点数ではなく、技の始まりから終わりまでを探す(見つからなければ、ふつうに選ぶ)
        let sport = settings.targetDuration > 0 ? settings.planHints?.board : nil
        var tricks: [SkatePlan.Source] = []
        var loudClips: Set<Int> = []
        if let sport {
            // 掛け声を、板の音と間違えないように、声の区間を先に調べる
            if sport == .skate { try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot) { progress?(0.02 + 0.04 * $0) } }
            let found = try await BoardFootage.find(in: snapshot, sport: sport,
                                                    excluded: Set(settings.planHints?.excludedClipIDs ?? [])) { progress?(0.06 + 0.39 * $0) }
            if !boardPieces(found.sources, sport: sport, grid: nil, clips: snapshot.clips, settings: settings).isEmpty {
                tricks = found.sources
                loudClips = found.loud
            }
        }
        let isBoard = !tricks.isEmpty && !exclusive

        var segments: [HighlightSegment] = highlights ?? []
        if highlights == nil, settings.targetDuration > 0, tricks.isEmpty {
            // 技が見つからなかったときは、続きから進める(進み具合が、はじめに戻らないように)
            let begun = sport == nil ? 0.02 : 0.45
            segments = try await HighlightAnalyzer.analyze(snapshot: snapshot, settings: settings) { fraction in
                progress?(begun + (0.65 - begun) * fraction)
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
        var guardSpeech = SpeechGuard(snapshot: snapshot, pad: 0.15 + maxTransitionDuration(settings: settings))
        let shape = ShotShape(settings: settings)
        // 人が話しているクリップは、音のない間だけを切る(声の途中で切らない。TalkPlanner)。
        // ほかのクリップは、残りの長さの分を今までどおり見どころから選ぶ
        let talking = isBoard ? [] : talkClipIndexes(clips: snapshot.clips, settings: settings, guardSpeech: guardSpeech)
        // 話した言葉を読んで、言い直し・言いよどみの所を先に外しておく
        var drops: [UUID: [SpokenTidy.Drop]] = [:]
        if let readSpoken, !talking.isEmpty {
            drops = try await readSpoken(talking.map { snapshot.clips[$0] })
            try Task.checkCancellation()
            // 読んだ言葉で、声の区間から漏れていた短い音(「を」「は」など)が足されていることがある
            guardSpeech = SpeechGuard(snapshot: snapshot, pad: 0.15 + maxTransitionDuration(settings: settings))
        }
        let talk = talkPlan(indexes: talking, clips: snapshot.clips, settings: settings, highlights: segments,
                            guardSpeech: guardSpeech, drops: drops)
        /// 曲のビート(できあがりの秒)。合わせないとき・読めなければ空
        func songBeats(covering seconds: Double) async throws -> [Double] {
            guard settings.useBGMBeats, let bgmURL = snapshot.audio.bgmURL else { return [] }
            var beats: [Double] = []
            do {
                // 使う長さ(できあがりの長さ + 少し)だけを読む(1 時間の曲を全部読むとメモリを使いすぎる)
                beats = try await BeatDetector.detectBGMBeats(url: bgmURL, covering: seconds + 5 + max(0, -songStart),
                                                              sourceStart: snapshot.audio.bgmSourceStart, sensitivity: 0.5)
                if songStart != 0 { beats = beats.map { $0 + songStart }.filter { $0 >= 0 } }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                beats = []
            }
            try Task.checkCancellation()
            foundBeats?(!beats.isEmpty)
            return beats
        }
        var pieces: [Piece]
        if isBoard, let sport {
            // 技の着地とカットを、曲の拍の上に置く
            let grid = beatGrid(onsets: try await songBeats(covering: settings.targetDuration + 5))
            pieces = boardPieces(tricks, sport: sport, grid: grid, clips: snapshot.clips, settings: settings,
                                 keeping: (settings.planHints?.keeps ?? []) + (settings.planHints?.shots ?? []))
        } else if talk.pieces.isEmpty {
            pieces = plan(clips: snapshot.clips, settings: settings, highlights: segments, guardSpeech: guardSpeech, shape: shape)
        } else {
            let others = montagePlan(around: talk, clips: snapshot.clips, settings: settings, highlights: segments,
                                     guardSpeech: guardSpeech, shape: shape)
            pieces = woven(montage: others, talk: talk.pieces)
        }
        guard !pieces.isEmpty else { throw AutoEditorError.noMaterial }
        let shots = shotNumbers(of: snapshot)
        var transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)

        if !isBoard {
            let beats = try await songBeats(covering: pieces.reduce(0) { $0 + $1.outputDuration })
            if !beats.isEmpty {
                // 長さを決めて作るときは、曲のテンポから拍の格子を作り、1 カットを拍の倍数(テンポで 2・4・8 拍など)にして
                // カットを拍の上に置く。「全部使う」と、テンポが読めない曲は、前と同じく近い拍に寄せるだけ
                if exclusive {
                    alignToBeats(&pieces, transitions: transitions, beats: beats, clips: snapshot.clips, guardSpeech: guardSpeech,
                                 onlyShortens: true)
                } else if settings.targetDuration > 0, let grid = beatGrid(onsets: beats) {
                    fitToBeatGrid(&pieces, transitions: transitions, grid: grid, shape: shape,
                                  clips: snapshot.clips, guardSpeech: guardSpeech)
                } else {
                    alignToBeats(&pieces, transitions: transitions, beats: beats, clips: snapshot.clips, guardSpeech: guardSpeech)
                }
            }
        }
        // 頼まれた長さの ±10% に収める(つなぎの重なりも引いた長さで見る)。技を並べたときは、もう合わせてある
        if settings.targetDuration > 0, !exclusive, !isBoard {
            if fitToTarget(&pieces, transitions: transitions, target: settings.targetDuration, most: settings.most ?? .infinity,
                           shape: shape, guardSpeech: guardSpeech, clips: snapshot.clips) {
                transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)
            }
        }
        // 1 秒未満のせわしないカットを残さない(話の切れ目に合わせて縮んだ所など)。延ばせなければ外す
        if settings.targetDuration > 0, !isBoard, enforceMinimum(&pieces, clips: snapshot.clips, guardSpeech: guardSpeech, shape: shape) {
            transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)
        }
        // 必ず残す場面は、ここまでの手直しで削れた分も含めて全部入れる(長さより優先)
        if isBoard {
            let wanted = (settings.planHints?.keeps ?? []) + (settings.planHints?.shots ?? [])
            if addKeeps(wanted, to: &pieces, clips: snapshot.clips) {
                transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)
            }
        } else if enforceKeeps(&pieces, keeps: settings.planHints?.keeps ?? [], clips: snapshot.clips, guardSpeech: guardSpeech) {
            transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)
        }
        // 最後の確認: ここまでのどの手直しのあとでも、話の途中で切れている所・話の中にあいた短い穴を直す
        // (AI カット・ふつうのおまかせ編集のどちらも通る。長さより話を優先する)
        if settings.targetDuration > 0, !isBoard, sealSpeech(&pieces, clips: snapshot.clips, guardSpeech: guardSpeech, shape: shape) {
            transitions = cutTransitions(pieces: pieces, shots: shots, settings: settings)
        }
        if exclusive, !tricks.isEmpty { keepTricksWhole(&pieces, tricks) }
        progress?(0.85)
        layout(&pieces)
        let hasMusic = snapshot.audio.bgmURL != nil
        var anySpeechUnderMusic = false
        // 会場の大きな音楽が入っている素材では、撮ったときの音を小さくする(付けた曲とぶつかって、聞きづらい)
        if !tricks.isEmpty, hasMusic { await SoundKindFinder.learn(Set(pieces.map(\.clipIndex)).sorted().map { snapshot.clips[$0] }) }
        func isLoud(_ index: Int) -> Bool {
            let clip = snapshot.clips[index]
            return !tricks.isEmpty && hasMusic && clip.hasAudio && (loudClips.contains(index) || SoundKindFinder.kind(of: clip.url) == .music)
        }
        let loudLength = pieces.filter { isLoud($0.clipIndex) }.reduce(0) { $0 + $1.outputDuration }
        let isLoudPlace = loudLength > 0.5 * pieces.reduce(0) { $0 + $1.outputDuration }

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
            if piece.slow != 1 { clip.speed = piece.speed }
            clip.transition = (i == pieces.count - 1 || i >= transitions.count) ? ClipTransition() : transitions[i]
            if settings.applyLook {
                applyClipLook(&clip, style: settings.style)
            }
            /// 曲の下での、撮ったときの音の大きさ
            let level = isLoud(piece.clipIndex) ? 0.2 : settings.planHints?.ambientLevel ?? clipAudioUnderMusic(for: settings.style)
            // BGM があるときは、話していない切れ端の音(風・雑音・周りの音)を下げて曲を聞かせる。
            // 話している切れ端はそのまま(BGM の方を話の間だけ下げる。下の autoDucking)
            if isBoard {
                // 滑る音・弾く音・着地の音を聞かせる。冒頭といちばんの技では、曲の方を下げる
                let role = piece.role
                clip.audio.leadsMusic = sport == .skate && !isLoudPlace && clip.hasAudio && (role == .opening || role == .best)
                if hasMusic, clip.hasAudio, !clip.isMuted {
                    clip.audio.lower(to: role == .replay ? level * 0.5 : level)
                }
            } else if hasMusic, clip.hasAudio, !clip.isMuted {
                // 人が話しているクリップでは、声と決めきれなかった音も話として数える(言葉かもしれない音を小さくしない)。
                // 話のクリップとして切った切れ端(locked)は、言葉とその前後だけなので下げない
                let share = max(guardSpeech.speechCoverage(start: piece.start, end: piece.end, clip: piece.clipIndex),
                                guardSpeech.soundCoverage(start: piece.start, end: piece.end, clip: piece.clipIndex))
                // 長い切れ端(「全部使う」など)は、少しでも話していれば下げない(話の所まで小さくなるため)
                let quiet = !piece.locked && (isLoud(piece.clipIndex) || (piece.outputDuration > 12 ? share < 0.1 : share < 0.3))
                if quiet {
                    clip.audio.lower(to: level)
                } else {
                    // 前の回に小さくした場面でも、話している所だけに切ったら、声は元の大きさに戻す(手直しを守るときの 1 では変えない)
                    if level < 1 { clip.audio.undoLowering() }
                    anySpeechUnderMusic = true
                }
            }
            newClips.append(clip)
        }
        // 切った所に、隠してあった顔などがあれば、効果の間に見えないようにする
        MosaicCarry.removeRevealingEffects(from: &newClips, known: MosaicCarry.states(of: snapshot))
        // 話のクリップとして間を詰めた切れ端を覚えておく(このあとの「話の整理」で、同じ所をもう一度詰めない)
        var planned: [TalkPlannedRange] = []
        for (i, piece) in pieces.enumerated() where piece.locked && i < newClips.count {
            planned.append(TalkPlannedRange(url: newClips[i].url, start: piece.start, end: piece.end))
        }
        rememberTalkPlanned(planned)
        if let sport, !tricks.isEmpty {
            var cut = BoardCut(sport: sport, tries: BoardFootage.Found(sources: tricks).whole(in: snapshot.clips), isLoud: isLoudPlace)
            for (clip, piece) in zip(newClips, pieces) {
                cut.roles[clip.id] = piece.role ?? role(of: piece, tricks)
                let tries = tricks.first { $0.clip == piece.clipIndex }?.tries ?? []
                cut.pops[clip.id] = tries.first { $0.pop >= piece.start - 0.05 && $0.landing <= piece.end + 0.05 }?.pop
            }
            foundBoard?(cut)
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
        // 言い直し・言いよどみとして外した所(元の出力タイムラインの秒)
        var dropped: [SpokenTidy.Drop] = []
        for index in talk.clipIndexes.sorted() {
            let clip = snapshot.clips[index]
            let origin = mapper.originalStarts[index]
            for drop in drops[clip.id] ?? [] {
                func moved(_ source: Double) -> Double { origin + clip.outputOffset(atSourceTime: source) }
                dropped.append(SpokenTidy.Drop(before: moved(drop.before), start: moved(drop.start), end: moved(drop.end),
                                               after: moved(drop.after), kind: drop.kind))
            }
        }
        var subtitles: [SubtitleCue] = []
        for cue in snapshot.subtitles {
            // 外した所にかかる字幕は、残った言葉だけにする
            let touching = dropped.filter { min($0.end, cue.end) - max($0.start, cue.start) > 0.1 }
            if !touching.isEmpty, let map = mapper.squeezed(from: cue.start, to: cue.end) {
                if let rest = remaining(cue, without: touching, map: map) { subtitles.append(rest) }
                continue
            }
            guard let range = mapper.mapRange(start: cue.start, end: cue.end) else { continue }
            var moved = cue
            let delta = range.start - cue.start
            moved.start = range.start
            moved.end = range.end
            let isWhole = abs(moved.duration - cue.duration) < 0.02
            var words: [SubtitleWord] = []
            for word in cue.words {
                var shifted = word
                if isWhole {
                    shifted.start += delta
                    shifted.end += delta
                } else {
                    // 途中が切れているときは、言葉ごとに、残った所の時刻にする
                    guard let from = mapper.map(word.start), let to = mapper.map(max(word.start, word.end - 0.001)), to > from else { continue }
                    shifted.start = from
                    shifted.end = to
                }
                if shifted.start >= range.start - 0.05 && shifted.end <= range.end + 0.05 {
                    words.append(shifted)
                }
            }
            moved.words = words
            // 全部残っていれば、言葉の時刻は合ったまま(このあとの直しで、切った言葉だけを外せる)
            moved.cutTimed = cue.cutTimed && words.count == cue.words.count && isWhole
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
            // 始まりに出すタイトルは、始まりの場面を使わなくても、始まりに出す(新しいタイトルを出すときは、そちらを使う)
            let isOpening = card.start < 0.05 && !settings.addTitleCard
            guard let time = isOpening ? 0 : mapper.map(card.start) else { continue }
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
        /// 重ねた素材の、できあがりでの動いた量(秒)。重ねた素材の上のモザイクも同じだけ動かす
        var overlayShifts: [UUID: Double] = [:]
        for item in snapshot.overlays {
            if let time = mapper.map(item.start) {
                var moved = item
                moved.start = time
                overlays.append(moved)
                overlayShifts[item.id] = time - item.start
                continue
            }
            // 始まりがカットされた所にあっても、後ろが残っていれば、残った所から出す(前は丸ごと消えていた)
            guard let kept = mapper.fragments(from: item.start, to: item.end)
                .filter({ $0.oldEnd - $0.oldStart >= 0.3 }).min(by: { $0.oldStart < $1.oldStart }) else { continue }
            let removedHead = kept.oldStart - item.start
            var moved = item
            moved.start = kept.newStart
            moved.duration = item.duration - removedHead
            if !item.isImage { moved.sourceStart = item.sourceStart + removedHead * item.speed }
            moved.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: removedHead)
            overlays.append(moved)
            overlayShifts[item.id] = kept.newStart - kept.oldStart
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
            // モザイクは、残ったどの区間でも同じ所を隠し続ける(前は始まりがカットされると丸ごと消え、顔が映っていた)
            if item.isMosaic {
                textClips.append(contentsOf: mosaicPieces(item, snapshot: snapshot, mapper: mapper, overlayShifts: overlayShifts))
                continue
            }
            // スタンプ(ステッカー)で顔を隠す人もいるので、残ったどの区間でも出す(前は始まりがカットされると丸ごと消えていた)。
            // 続いている所は 1 つにまとめる
            if item.isSticker {
                let parts = mapper.fragments(from: item.start, to: item.end).filter { $0.newEnd - $0.newStart > 0.05 }.map { part in
                    item.mosaicSlice(from: part.oldStart, to: part.oldEnd, newStart: part.newStart, newEnd: part.newEnd, map: part.map)
                }
                textClips.append(contentsOf: TextClip.separated(TextClip.joined(parts)))
                continue
            }
            // 長さも移す(章の全長のテキストが、縮んだ章の次の章へはみ出さないように)
            guard let spot = mapper.place(start: item.start, end: item.end) else { continue }
            let (time, end) = (spot.start, spot.end)
            // 始まりが切られて、ほんの少しだけ残った文字は、出さない(一瞬だけ光って見える)
            let isCutAtStart = spot.oldStart > item.start + 0.05
            guard end - time >= (isCutAtStart ? min(0.8, item.duration / 2) : 0.2) else { continue }
            var moved = item
            moved.start = time
            moved.duration = end - time
            // キーフレーム(部品の先頭からの秒)も同じように写し、切られた所のキーは外す
            // (写さないと、追尾の顔モザイクやステッカーがカットのたびに顔から遅れていき、顔が映っていた)
            if !item.keyframes.isEmpty, isCutAtStart {
                // 始まりが切られた: その時点の位置・大きさから始める
                moved.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: spot.oldStart - item.start)
            } else if !item.keyframes.isEmpty {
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
            guard let spot = mapper.place(start: item.start, end: item.start + item.duration),
                  spot.end - spot.start >= min(0.2, item.duration / 2) else { continue }
            var moved = item
            moved.start = spot.start
            moved.duration = min(item.duration, spot.end - spot.start)
            videoEffects.append(moved)
        }

        // 演出・音声
        var documentary = snapshot.documentary
        if settings.applyLook {
            documentary = lookStyle(base: documentary, style: settings.style)
            // 縦長・正方形の画面では上下の黒帯を付けない(9:16 では映像の約 4 分の 3 が隠れるため)。
            // 黒帯はドキュメンタリーをはっきり選んだときだけ(素材から決めたときは付けない)
            if !isWideCanvas(snapshot) || !settings.styleIsExplicit {
                documentary.letterbox = false
            }
        }
        // 話している間は BGM を下げる(話を優先するスタイル、または曲の下で話している切れ端があるとき)
        if (settings.preferSpeech && usesDucking(settings.style)) || anySpeechUnderMusic {
            documentary.autoDucking = true
            documentary.duckingLevel = 0.3
        }
        if newClips.contains(where: \.audio.leadsMusic) {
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
                               canvas: canvas(of: snapshot, showing: newClips),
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
                               videoEffects: videoEffects,
                               sponsorBrief: snapshot.sponsorBrief)
    }

    /// 「元のまま」の画面の形は、先頭のクリップで決まる。並べ替えて、形の違うクリップが先頭に来ても、
    /// 縦長の動画が横長に(横長の動画が縦長に)変わらないように、いまの形にいちばん近い形を選んでおく
    static func canvas(of snapshot: ProjectSnapshot, showing clips: [Clip]) -> CanvasSettings {
        var canvas = snapshot.canvas
        guard canvas.aspect == .original, let before = snapshot.clips.first.flatMap(CompositionBuilder.shape),
              let after = clips.first.flatMap(CompositionBuilder.shape), abs(log(before / after)) > 0.02 else { return canvas }
        func distance(_ aspect: CanvasAspect) -> CGFloat { aspect.ratio.map { abs(log($0 / before)) } ?? .infinity }
        canvas.aspect = CanvasAspect.allCases.min { distance($0) < distance($1) } ?? canvas.aspect
        return canvas
    }

    /// 外した所(drops。元の出力タイムラインの秒)にかかる字幕を、残った言葉だけにして移す。言葉が残らなければ nil。
    /// 言葉の時刻が分からない字幕は、文をそのままにして「要確認」の印を付ける(EditorProject.removeOutputRanges と同じ)。
    /// map: 切った所を詰めた時刻(TimeMapper.squeezed)
    private static func remaining(_ cue: SubtitleCue, without drops: [SpokenTidy.Drop],
                                  map: (Double) -> Double) -> SubtitleCue? {
        var moved = cue
        moved.start = map(cue.start)
        moved.end = map(cue.end)
        guard moved.end - moved.start >= 0.1 else { return nil }
        let spelled = cue.words.map { $0.text }.joined().filter { !$0.isWhitespace }
        guard cue.cutTimed, !cue.words.isEmpty, spelled == cue.text.filter({ !$0.isWhitespace }) else {
            moved.words = []
            moved.cutTimed = false
            moved.cutReview = true
            moved.issueDismissed = false
            return moved
        }
        var removed = Set<Int>()
        var words: [SubtitleWord] = []
        for (i, word) in cue.words.enumerated() {
            // 認識した言葉の時刻は、前後の間まで伸びていることがある。どの話の言葉かは、始まりと、重なりの長さで見る
            let isGone = drops.contains { drop in
                if word.end <= drop.start + 0.02 || word.start >= drop.end - 0.02 || word.start < drop.before - 0.04 { return false }
                let shared = min(word.end, drop.end) - max(word.start, drop.start)
                return shared >= word.end - drop.after
            }
            if isGone {
                removed.insert(i)
                continue
            }
            var kept = word
            kept.start = max(moved.start, map(word.start))
            kept.end = min(moved.end, max(kept.start + 0.02, map(word.end)))
            if kept.end > kept.start { words.append(kept) }
        }
        moved.words = words
        if !removed.isEmpty {
            let text = TranscriptEditor.textRemovingWords(cue.text, words: cue.words, removed: removed)
            guard !words.isEmpty, !text.isEmpty else { return nil }
            moved.text = text
            moved.translatedText = nil
            moved.doubtfulWords.removeAll { !CaptionIssueCheck.containsWord($0, in: text) }
        }
        moved.cutTimed = true
        return moved
    }

    /// 最後の確認。何か変えたら true
    ///  1) 並びで隣り合う同じ素材の切れ端の間が、ひと続きの話の中の短い穴(3 秒か 1 カットの目安まで)なら、埋めて 1 つにする
    ///  2) 切れ端の端が話の途中(文の終わり・声の間ではない所)なら、その区切りの端まで広げる。
    ///     同じ素材のほかの切れ端・素材の端は越えない。縮めることはしない(言葉を足すだけ)
    ///  3) ひと続きの話に入れなかった音(短い声かもしれない音など)の途中にある端は、その音の外まで広げる
    ///  4) 広げてくっついた、並びで隣り合う切れ端を 1 つにする
    private static func sealSpeech(_ pieces: inout [Piece], clips: [Clip], guardSpeech: SpeechGuard,
                                   shape: ShotShape) -> Bool {
        var changed = false
        func joinNeighbours(maxHole: (Piece) -> Double, needSpeech: Bool) {
            var i = 0
            while i + 1 < pieces.count {
                let a = pieces[i]
                let b = pieces[i + 1]
                let hole = b.start - a.end
                var join = a.clipIndex == b.clipIndex && b.start >= a.start && hole <= maxHole(a)
                if join, needSpeech {
                    // 話のクリップで、間として詰めた所(どちらも locked)は埋め直さない
                    join = hole > 0.01 && !(a.locked && b.locked)
                        && guardSpeech.sameUtterance(a.end, b.start, clip: a.clipIndex)
                }
                if join {
                    pieces[i].end = max(a.end, b.end)
                    pieces[i].score = max(a.score, b.score)
                    pieces[i].locked = a.locked || b.locked
                    if let key = b.orderKey { pieces[i].orderKey = min(a.orderKey ?? key, key) }
                    pieces.remove(at: i + 1)
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        joinNeighbours(maxHole: { max(3.0, shape.target) * max($0.speed, 0.01) }, needSpeech: true)
        for i in pieces.indices {
            let ci = pieces[i].clipIndex
            // 話のクリップの切れ端(locked)は、音のない所で切ってあるので広げない(外した話を戻さない)
            guard ci < clips.count, !clips[ci].isStill, !pieces[i].locked else { continue }
            var lower = clips[ci].startTime
            var upper = clips[ci].endTime
            for (j, other) in pieces.enumerated() where j != i && other.clipIndex == ci {
                if other.end <= pieces[i].start + 1e-6 { lower = max(lower, other.end) }
                if other.start >= pieces[i].end - 1e-6 { upper = min(upper, other.start) }
            }
            // 広げるのは 1 カットの上限の長さまで(切れ目の無い長い話し声で、どこまでも延びないように)
            let reach = shape.cap * max(pieces[i].speed, 0.01)
            let newStart = max(lower, guardSpeech.unitStart(pieces[i].start, clip: ci))
            if newStart < pieces[i].start - 0.01, pieces[i].start - newStart <= reach {
                pieces[i].start = newStart
                changed = true
            }
            let newEnd = min(upper, guardSpeech.unitEnd(pieces[i].end, clip: ci))
            if newEnd > pieces[i].end + 0.01, newEnd - pieces[i].end <= reach {
                pieces[i].end = newEnd
                changed = true
            }
        }
        // 3) ひと続きの話に入れなかった音(短い声かもしれない音・長く鳴る音)の途中にある端は、その音の端の少し外まで
        //    広げる(3 秒まで)。縮めることはしない(必ず残す場面を削らないため)。
        //    同じ素材のほかの切れ端には 1.5 秒より近づけない(少しだけ飛ぶカットにしない。extendLimit と同じ)。
        //    話していない切れ端(音が 3 割未満)は、1 カットの上限の 1.2 倍より長くしない
        for i in pieces.indices {
            let ci = pieces[i].clipIndex
            guard ci < clips.count, !clips[ci].isStill, !pieces[i].locked else { continue }
            let speed = max(pieces[i].speed, 0.01)
            let reach = 3.0 * speed
            let longest = shape.cap * 1.2 * speed
            var lower = clips[ci].startTime
            var upper = clips[ci].endTime
            for (j, other) in pieces.enumerated() where j != i && other.clipIndex == ci {
                if other.end <= pieces[i].start + 1e-6 { lower = max(lower, other.end + 1.5 * speed) }
                if other.start >= pieces[i].end - 1e-6 { upper = min(upper, other.start - 1.5 * speed) }
            }
            let start = pieces[i].start
            if let out = guardSpeech.soundExit(before: start, clip: ci) {
                let wide = max(out, clips[ci].startTime)
                let fits = pieces[i].end - wide <= longest
                    || guardSpeech.soundCoverage(start: wide, end: pieces[i].end, clip: ci) >= 0.3
                if fits, wide < start - 0.01, wide >= lower, start - wide <= reach {
                    pieces[i].start = wide
                    changed = true
                }
            }
            let end = pieces[i].end
            if let out = guardSpeech.soundExit(after: end, clip: ci) {
                let wide = min(out, clips[ci].endTime)
                let fits = wide - pieces[i].start <= longest
                    || guardSpeech.soundCoverage(start: pieces[i].start, end: wide, clip: ci) >= 0.3
                if fits, wide > end + 0.01, wide <= upper, wide - end <= reach {
                    pieces[i].end = wide
                    changed = true
                }
            }
        }
        joinNeighbours(maxHole: { 0.05 * max($0.speed, 0.01) }, needSpeech: false)
        return changed
    }

    /// 検査用: merged を、(素材の番号・始まり・終わり)の並びで呼ぶ(等速)
    static func mergedForTesting(_ ranges: [(clip: Int, start: Double, end: Double)], joinGap: Double, maxOutput: Double,
                                 minOutput: Double, guardSpeech: SpeechGuard?) -> [(clip: Int, start: Double, end: Double)] {
        let list = ranges.map { Piece(clipIndex: $0.clip, start: $0.start, end: $0.end, speed: 1) }
        return merged(list, joinGap: joinGap, maxOutput: maxOutput, minOutput: minOutput, guardSpeech: guardSpeech)
            .map { (clip: $0.clipIndex, start: $0.start, end: $0.end) }
    }

    /// 必ず残す場面のうち、まだ入っていない所を足す。すぐ隣まで使っている切れ端があればそれを延ばし、
    /// 無ければ撮った順の場所に新しい切れ端を入れる。何か変えたら true
    private static func enforceKeeps(_ pieces: inout [Piece], keeps: [AutoEditShotHint], clips: [Clip],
                                     guardSpeech: SpeechGuard) -> Bool {
        var changed = false
        for keep in AutoEditScenes.merged(keeps) {
            guard let index = clips.firstIndex(where: { $0.id == keep.clipID }) else { continue }
            let clip = clips[index]
            let from = max(clip.startTime, keep.start)
            let to = min(clip.endTime, keep.end)
            guard to - from > 0.05 else { continue }
            let used = pieces.filter { $0.clipIndex == index }.map { (start: $0.start, end: $0.end) }
            for gap in EditorProject.subtracting(used, from: [(from, to)], minimumLength: 0.02) {
                changed = true
                let lower = used.filter { $0.end <= gap.start + 0.001 }.map(\.end).max() ?? clip.startTime
                let upper = used.filter { $0.start >= gap.end - 0.001 }.map(\.start).min() ?? clip.endTime
                if let i = pieces.firstIndex(where: { $0.clipIndex == index && abs($0.end - gap.start) < 0.02 }) {
                    // 話のクリップの切れ端(locked)は、あとで話の端まで広げないので、ここで音の終わりまで入れる
                    pieces[i].end = pieces[i].locked ? max(gap.end, min(upper, guardSpeech.soundEnd(gap.end, clip: index))) : gap.end
                    continue
                }
                if let i = pieces.firstIndex(where: { $0.clipIndex == index && abs($0.start - gap.end) < 0.02 }) {
                    pieces[i].start = pieces[i].locked ? min(gap.start, max(lower, guardSpeech.soundStart(gap.start, clip: index))) : gap.start
                    continue
                }
                // 話の途中から始まる・終わるときは、3 秒以内なら文の端まで広げる(ほかの切れ端とは重ねない)
                let speechStart = guardSpeech.safeStart(gap.start, clip: index, lower: lower)
                let speechEnd = guardSpeech.safeEnd(gap.end, clip: index, upper: upper)
                let start = speechStart < gap.start && gap.start - speechStart <= 3 ? speechStart : gap.start
                let end = speechEnd > gap.end && speechEnd - gap.end <= 3 ? speechEnd : gap.end
                let place = ScenePlacement.insertionIndex(pieces.map { ScenePlacement.Item(clip: $0.clipIndex, start: $0.start) },
                                                          clip: index, start: start)
                pieces.insert(Piece(clipIndex: index, start: start, end: end, speed: clip.speed, score: 3),
                              at: min(place, pieces.count))
            }
        }
        if changed { pieces = merged(pieces, joinGap: 0.05) }
        return changed
    }

    // MARK: - スケボー・スノボ(技を、始まりから終わりまで見せる)

    /// 必ず残す場面 wanted をあとで足しても、頼まれた長さになるように、その分だけほかを短く並べる
    private static func boardPieces(_ sources: [SkatePlan.Source], sport: BoardSport, grid: BeatGridLine?, clips: [Clip],
                                    settings: AutoEditSettings, keeping wanted: [AutoEditShotHint]) -> [Piece] {
        let goal = settings.targetDuration
        let isExact = !settings.automaticLength && settings.most == nil
        let first = boardPieces(sources, sport: sport, grid: grid, clips: clips, settings: settings)
        guard !wanted.isEmpty, !first.isEmpty else { return first }
        /// wanted も入れた長さの、頼まれた長さからのずれ
        func gap(_ pieces: [Piece]) -> Double {
            var whole = pieces
            _ = addKeeps(wanted, to: &whole, clips: clips)
            return whole.reduce(0) { $0 + $1.outputDuration } - goal
        }
        /// 直したいずれの大きさ(おまかせの長さと「1分以内で」は、長すぎるときだけ)
        func off(_ gap: Double) -> Double { isExact ? abs(gap) : max(0, gap) }
        let line = isExact || settings.most != nil ? 0.05 : 0.3
        // いちばん短い並べ方(いちばんの技だけ)までは試す
        let least = min(goal, 2)
        var result = first
        var left = gap(first)
        var best = goal
        /// その長さで並べ直して、頼まれた長さに近づいたら、それにする。戻り値: ずれ(並べられなければ nil)
        func attempt(_ length: Double) -> Double? {
            let pieces = boardPieces(sources, sport: sport, grid: grid, clips: clips, settings: settings, length: length)
            guard !pieces.isEmpty else { return nil }
            let now = gap(pieces)
            if off(now) < off(left) { (result, left, best) = (pieces, now, length) }
            return now
        }
        var length = goal
        var now = left
        for _ in 0..<6 where off(left) > line {
            let next = min(goal, max(least, length - now))
            guard abs(next - length) > 0.01, let found = attempt(next) else { break }
            (length, now) = (next, found)
        }
        if isExact || settings.most != nil {
            // 並べ方が替わる所で行ったり来たりするときは、いちばん近かった長さのまわりを、細かく試す
            // (前は、15 秒の頼みが 16.75 秒になることがあった)
            let middle = best
            for step in 1...8 {
                for side in [-0.25, 0.25] where off(left) > line {
                    let next = min(goal, max(least, middle + side * Double(step)))
                    if abs(next - middle) > 0.01 { _ = attempt(next) }
                }
            }
        }
        // 残す場面だけで頼まれた長さになるなら、それだけにする(前は、残す場面が多いと、15 秒の頼みが 26 秒になった)
        if left > 0.3 {
            var only: [Piece] = []
            _ = addKeeps(wanted, to: &only, clips: clips)
            let total = only.reduce(0) { $0 + $1.outputDuration }
            if !only.isEmpty, abs(total - goal) < left { return only }
        }
        return result
    }

    /// 見つけた技と場面を、頼まれた長さと曲の拍に合わせて並べる。技が 1 つも無ければ空。length: 頼まれた長さと違う長さで並べるとき
    private static func boardPieces(_ sources: [SkatePlan.Source], sport: BoardSport, grid: BeatGridLine?, clips: [Clip],
                                    settings: AutoEditSettings, length: Double? = nil) -> [Piece] {
        let hints = settings.planHints
        var ordered = sources
        if let order = hints?.clipOrder, !order.isEmpty {
            func rank(_ index: Int) -> Int { order.firstIndex(of: clips[index].id) ?? order.count + index }
            ordered.sort { rank($0.clip) < rank($1.clip) }
        }
        func number(_ id: UUID?) -> Int? { id.flatMap { id in clips.firstIndex { $0.id == id } } }
        var tempo = 1.0
        switch settings.pace {
        case .fast: tempo = 0.75
        case .normal: tempo = 1
        case .slow: tempo = 1.35
        }
        // 雪の上では、飛ぶ前の滑りと、着地のあとの滑りも長めに見せる
        if sport == .snow { tempo *= 1.2 }
        let wish = SkatePlan.Wish(length: length ?? settings.targetDuration, isExact: !settings.automaticLength && settings.most == nil, tempo: tempo,
                                  period: grid?.period ?? 0.5, origin: grid?.origin ?? 0, likesSlow: sport == .snow,
                                  bestClip: number(hints?.endingClipID), openingClip: number(hints?.openingClipID))
        return SkatePlan.shots(from: ordered, wish: wish).map { shot in
            let speed = sources.first { $0.clip == shot.clip }?.speed ?? 1
            return Piece(clipIndex: shot.clip, start: shot.start, end: shot.end, speed: speed * shot.slow, slow: shot.slow, role: shot.role)
        }
    }

    /// 必ず残す場面のうち、まだ入っていない所を足す(enforceKeeps の、技を並べた作品用。スローの所とはつながない)。何か変えたら true
    private static func addKeeps(_ keeps: [AutoEditShotHint], to pieces: inout [Piece], clips: [Clip]) -> Bool {
        var changed = false
        for keep in AutoEditScenes.merged(keeps) {
            guard let index = clips.firstIndex(where: { $0.id == keep.clipID }) else { continue }
            let from = max(clips[index].startTime, keep.start)
            let to = min(clips[index].endTime, keep.end)
            guard to - from > 0.05 else { continue }
            let used = pieces.filter { $0.clipIndex == index && $0.role != .replay }.map { (start: $0.start, end: $0.end) }
            for gap in EditorProject.subtracting(used, from: [(from, to)], minimumLength: 0.05) {
                changed = true
                if let i = pieces.firstIndex(where: { $0.clipIndex == index && $0.role != .replay && abs($0.end - gap.start) < 0.02 }) {
                    pieces[i].end = gap.end
                } else if let i = pieces.firstIndex(where: { $0.clipIndex == index && $0.role != .replay && abs($0.start - gap.end) < 0.02 }) {
                    pieces[i].start = gap.start
                } else {
                    // 冒頭の場面のあと、いちばんの技の前の、撮った順の場所
                    let place = pieces.firstIndex {
                        $0.role == .best || ($0.role == .attempt && ($0.clipIndex > index || ($0.clipIndex == index && $0.start > gap.start)))
                    }
                    pieces.insert(Piece(clipIndex: index, start: gap.start, end: gap.end, speed: clips[index].speed, role: .attempt),
                                  at: place ?? pieces.count)
                }
            }
        }
        return changed
    }

    /// AI の選んだ場面が、技の途中で始まる・終わるときは、技の全部が入るまで広げる(同じクリップのほかの場面とは重ねない)
    private static func keepTricksWhole(_ pieces: inout [Piece], _ tricks: [SkatePlan.Source]) {
        for i in pieces.indices {
            guard let source = tricks.first(where: { $0.clip == pieces[i].clipIndex }) else { continue }
            for item in source.tries where item.score >= 0.4 && pieces[i].end > item.pop && pieces[i].start < item.landing {
                let piece = pieces[i]
                var lower = source.start
                var upper = source.end
                for (k, other) in pieces.enumerated() where k != i && other.clipIndex == piece.clipIndex {
                    if other.end <= piece.start + 0.001 { lower = max(lower, other.end) }
                    if other.start >= piece.end - 0.001 { upper = min(upper, other.start) }
                }
                pieces[i].start = min(piece.start, max(lower, item.pop - 0.6))
                pieces[i].end = max(piece.end, min(upper, item.landing + 0.9))
            }
        }
    }

    /// AI の選んだ場面の役割(技が入っているか、短い場面か)
    private static func role(of piece: Piece, _ tricks: [SkatePlan.Source]) -> SkatePlan.Role {
        let tries = tricks.first { $0.clip == piece.clipIndex }?.tries ?? []
        let hasTrick = tries.contains { $0.pop < piece.end && $0.landing > piece.start }
        return hasTrick || piece.outputDuration > 2.5 ? .attempt : .detail
    }

    // MARK: - 話のクリップ(音のない間だけを切る)

    /// 話のクリップを TalkPlanner で切った結果
    private struct TalkPlan {
        /// 話のクリップの番号
        var clipIndexes: Set<Int> = []
        /// 残す切れ端(クリップの順 → 素材の時刻の順)。どれも locked
        var pieces: [Piece] = []
    }

    /// 人が話しているクリップか。等速でそのまま使う 10 秒以上のクリップで、声と確かめられた所が 2 割以上
    /// (声かもしれない音が 35% 以上あるクリップは、1 割以上で、その音の 4 分の 1 以上でもよい。
    /// 字幕がかかっているクリップは、それだけで話とみなす)、声かもしれない音が 4 分の 1 から 9 割。
    /// ときどき声が入るだけのクリップ(旅行・家族の動画)、音がほとんど無いクリップ(風景)、ずっと鳴り続ける
    /// クリップ(曲・人ごみ。間が無いので間では切れない)は、今までどおり見どころから選ぶ(話の途中では切らない)
    private static func isTalkClip(_ clip: Clip, index: Int, guardSpeech: SpeechGuard) -> Bool {
        guard clip.hasAudio, !clip.isStill, !clip.isMuted, !clip.isReversed, !clip.speedCurve.enabled,
              abs(clip.speed - 1) < 0.01, clip.audio.volume > 0.01, clip.trimmedDuration >= 10 else { return false }
        let length = max(clip.trimmedDuration, 0.01)
        var sure = 0.0
        for run in HighlightAnalyzer.voiceRuns(for: clip.id) {
            sure += max(0, min(run.upperBound, clip.endTime) - max(run.lowerBound, clip.startTime))
        }
        var sound = 0.0
        var longest = 0.0
        for run in guardSpeech.soundRuns(clip: index) {
            sound += run.upperBound - run.lowerBound
            longest = max(longest, run.upperBound - run.lowerBound)
        }
        // 音の分類は、はっきり話している文でも声と決めきれないことがある。確かめられた所が 2 割に届かなくても、
        // 声かもしれない音がクリップの 35% 以上あり、その 4 分の 1 以上(クリップの 1 割以上)が声と確かめられて
        // いれば、話のクリップとみる(よく話しているのに話のクリップにならないと、見どころの寄せ集めの方で長い
        // ひと続きになる)。声かもしれない音が 35% に満たないクリップ(ときどき声が入る旅行・家族の動画)は変えない
        let confirmedEnough = sure >= 0.2 * length
            || (sound >= 0.35 * length && sure >= 0.1 * length && sure >= 0.25 * sound)
        guard confirmedEnough || guardSpeech.hasCaptions(clip: index) else { return false }
        let share = sound / length
        return share >= 0.25 && share <= 0.9 && longest <= 45
    }

    /// 音のない間だけで切る、話のクリップの番号。全部使う・AI カットや順番の指定があるときは空
    private static func talkClipIndexes(clips: [Clip], settings: AutoEditSettings, guardSpeech: SpeechGuard) -> [Int] {
        let target = settings.targetDuration
        let hints = settings.planHints
        // AI カット・使う所や順番を外から決められたときは、そのとおりに作る(今までどおり)
        guard target > 0, hints?.exclusiveShots != true, (hints?.shots ?? []).isEmpty,
              (hints?.clipOrder ?? []).isEmpty, hints?.openingClipID == nil, hints?.endingClipID == nil else { return [] }
        let excluded = Set(hints?.excludedClipIDs ?? [])
        // 素材が頼んだ長さとほぼ同じか短いなら、全部をそのまま使う(切る所がない。plan と同じ)
        guard usableFootage(clips, excluded: excluded) > target * 1.02 else { return [] }
        return clips.indices.filter {
            !excluded.contains(clips[$0].id) && isTalkClip(clips[$0], index: $0, guardSpeech: guardSpeech)
        }
    }

    /// 使ってよいクリップの長さの合計(秒)
    private static func usableFootage(_ clips: [Clip], excluded: Set<UUID>) -> Double {
        var total = 0.0
        for clip in clips where !excluded.contains(clip.id) { total += clip.outputDuration }
        return total
    }

    /// 話のクリップ(indexes)を、音のない間だけで切る。話のクリップが無いときは空。
    /// drops: 使わない所(言い直し・言いよどみ。クリップの ID → 元素材の秒)
    private static func talkPlan(indexes: [Int], clips: [Clip], settings: AutoEditSettings, highlights: [HighlightSegment],
                                 guardSpeech: SpeechGuard, drops: [UUID: [SpokenTidy.Drop]]) -> TalkPlan {
        var result = TalkPlan()
        guard !indexes.isEmpty else { return result }
        let hints = settings.planHints
        let footage = usableFootage(clips, excluded: Set(hints?.excludedClipIDs ?? []))

        // 話していない間の頭を少し見せる長さ(秒)。テンポが速いほど短く
        let glimpse: (shortest: Double, longest: Double)
        switch settings.pace {
        case .fast: glimpse = (1.0, 1.6)
        case .normal: glimpse = (1.2, 2.0)
        case .slow: glimpse = (1.5, 2.5)
        }
        var tracks: [TalkPlanner.Track] = []
        var talkFootage = 0.0
        for index in indexes {
            let clip = clips[index]
            let runs = TalkPlanner.normalized(guardSpeech.soundRuns(clip: index), lower: clip.startTime, upper: clip.endTime)
            var track = TalkPlanner.Track(lower: clip.startTime, upper: clip.endTime, runs: runs)
            // 言葉のあと 3 秒以上話していない所(食べる・手を動かす・見せるなど)は、頭を少し見せる。
            // 何かをしている途中なら、落ち着く所まで見せる(あと 2.5 秒まで)
            track.scenes = TalkPlanner.quietScenes(after: runs, upper: clip.endTime,
                                                   shortest: glimpse.shortest, longest: glimpse.longest) { gap in
                let last = min(gap.upperBound, gap.lowerBound + QuietAction.longest)
                return QuietAction.settles(after: gap.lowerBound, by: min(last, gap.lowerBound + glimpse.longest + 2.5),
                                           moving: HighlightAnalyzer.movingParts(for: clip.id, from: gap.lowerBound, to: last))
            }
            track.briefScenes = TalkPlanner.quietScenes(after: runs, upper: clip.endTime,
                                                        shortest: glimpse.shortest, longest: glimpse.longest)
            track.confirmed = HighlightAnalyzer.voiceRuns(for: clip.id)
            track.scores = highlights.filter { $0.clipID == clip.id }.map { (start: $0.start, end: $0.end, score: $0.score) }
            track.keeps = (hints?.keeps ?? []).filter { $0.clipID == clip.id && $0.end > $0.start }.map { $0.start...$0.end }
            track.drops = drops[clip.id] ?? []
            tracks.append(track)
            talkFootage += clip.outputDuration
        }
        // 頼まれた長さを、話のクリップとほかのクリップに、素材の長さの割合で分ける
        let budget = settings.targetDuration * talkFootage / max(footage, 0.01)
        var options = TalkPlanner.Options()
        switch settings.pace {
        case .fast: options.roomMinimum = 0.2
        case .normal: options.roomMinimum = 0.3
        case .slow: options.roomMinimum = 0.45
        }
        // ほかのクリップとのつなぎ(ディゾルブなど)で音が重なる分は、クリップの最初と最後に余白を足す
        options.edgeRoom = 0.15 + maxTransitionDuration(settings: settings)
        // 短くまとめるときは、話のまとまりを小さく分ける(いろいろな話が少しずつ入るように)
        options.maxBlock = min(20, max(8, budget / 4))
        guard let outcome = TalkPlanner.plan(tracks: tracks, budget: budget, options: options) else { return result }
        // 間がほとんど無く、いちばん短い話でも頼まれた長さを大きく超えるとき(息つぎの無い長い話)は、
        // 今までの作り方にまかせる(必ず残す場面で長くなるのは別。そちらは長さより優先)
        let hasKeeps = tracks.contains { !$0.keeps.isEmpty }
        if !hasKeeps, outcome.total > max(budget * 1.5, budget + 8) { return result }
        for (t, rows) in outcome.pieces.enumerated() where t < indexes.count {
            for row in rows where row.upperBound - row.lowerBound > 0.3 {
                var piece = Piece(clipIndex: indexes[t], start: row.lowerBound, end: row.upperBound,
                                  speed: clips[indexes[t]].speed, score: 1)
                piece.locked = true
                result.pieces.append(piece)
            }
        }
        if !result.pieces.isEmpty { result.clipIndexes = Set(indexes) }
        return result
    }

    /// 話のクリップ以外から、残りの長さの分を今までどおり選ぶ(見どころ・並べ方・1 カットの長さは plan のまま)
    private static func montagePlan(around talk: TalkPlan, clips: [Clip], settings: AutoEditSettings,
                                    highlights: [HighlightSegment], guardSpeech: SpeechGuard, shape: ShotShape) -> [Piece] {
        let excluded = Set(settings.planHints?.excludedClipIDs ?? [])
        var talkIDs = Set<UUID>()
        for index in talk.clipIndexes where index < clips.count { talkIDs.insert(clips[index].id) }
        let hasOthers = clips.contains { !talkIDs.contains($0.id) && !excluded.contains($0.id) && $0.trimmedDuration > 0.05 }
        var used = 0.0
        for piece in talk.pieces { used += piece.outputDuration }
        let rest = settings.targetDuration - used
        // 残りが 1 カット分も無いときは、ほかのクリップは使わない(必ず残す場面は、あとで enforceKeeps が入れる)。
        // plan は長さ 0 を「全部使う」と読むので、小さい数や 0 を渡さない
        guard hasOthers, rest >= max(shape.minimum, 1.0) else { return [] }
        var hints = settings.planHints ?? AutoEditPlanHints()
        hints.excludedClipIDs.append(contentsOf: talkIDs)
        // 話のクリップの「必ず残す場面」は、話のクリップの側で入れてある(plan は使わないクリップでも入れてしまう)
        hints.keeps = hints.keeps.filter { !talkIDs.contains($0.clipID) }
        var sub = settings
        sub.planHints = hints
        sub.targetDuration = rest
        return plan(clips: clips, settings: sub, highlights: highlights.filter { !talkIDs.contains($0.clipID) },
                    guardSpeech: guardSpeech, shape: shape)
    }

    /// 話の切れ端を、撮った順の場所(クリップの順 → 素材の時刻の順)に入れる。
    /// 先頭へ動かした「つかみ」と、最後へ動かした落ち着いた切れ端は、そのまま先頭と最後に残す
    private static func woven(montage: [Piece], talk: [Piece]) -> [Piece] {
        guard !montage.isEmpty else { return talk }
        func before(_ a: Piece, _ b: Piece) -> Bool {
            a.clipIndex != b.clipIndex ? a.clipIndex < b.clipIndex : a.start < b.start
        }
        var middle = montage
        var head: Piece? = nil
        var tail: Piece? = nil
        if middle.count >= 2, middle.dropFirst().contains(where: { before($0, middle[0]) }) {
            head = middle.removeFirst()
        }
        if middle.count >= 2, let last = middle.last, middle.dropLast().contains(where: { before(last, $0) }) {
            tail = middle.removeLast()
        }
        var result: [Piece] = []
        var next = 0
        for piece in middle {
            while next < talk.count, before(talk[next], piece) {
                result.append(talk[next])
                next += 1
            }
            result.append(piece)
        }
        while next < talk.count {
            result.append(talk[next])
            next += 1
        }
        if let head { result.insert(head, at: 0) }
        if let tail { result.append(tail) }
        return result
    }

    /// 話のクリップとして間を詰めた切れ端(素材と、元素材の秒の範囲)
    private struct TalkPlannedRange {
        var url: URL
        var start: Double
        var end: Double
    }
    private static let talkPlannedLock = NSLock()
    private static var talkPlannedRanges: [TalkPlannedRange] = []

    private static func rememberTalkPlanned(_ ranges: [TalkPlannedRange]) {
        talkPlannedLock.lock()
        talkPlannedRanges = ranges
        talkPlannedLock.unlock()
    }

    /// いちばん最近のおまかせ編集で、話のクリップとして「音のない間だけ」を詰めた切れ端か。
    /// そのあとの「話の整理」(TalkCleanup)が、同じ所をもう一度詰めないために使う。
    /// 仕上げで分けたあとの切れ端でも分かるように、クリップの ID ではなく素材と範囲で見る
    static func isTalkPlanned(_ clip: Clip) -> Bool {
        talkPlannedLock.lock()
        defer { talkPlannedLock.unlock() }
        return talkPlannedRanges.contains {
            $0.url == clip.url && clip.startTime >= $0.start - 0.05 && clip.endTime <= $0.end + 0.05
        }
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

    /// 1 カットの長さの目安(スタイル・テンポ・外からの方針で決める。秒は出力の秒)
    private struct ShotShape {
        /// 1 カットの目安
        var target: Double
        /// 1 カットの上限。話の途中でもここまでで切る(文の切れ目を優先)
        var cap: Double
        /// 1 カットの下限
        var minimum: Double
        /// ビートに合わせるときに使いたい拍数(テンポで変える)
        var beatCounts: [Int]

        init(settings: AutoEditSettings) {
            var base: Double
            var cap: Double
            switch settings.style {
            case .short:
                base = 2.5
                cap = 6
            case .vlog:
                base = 3.5
                cap = 7
            case .family:
                base = 4
                cap = 7
            case .howto:
                base = 4.5
                cap = 8
            case .documentary:
                base = 5
                cap = 8
            }
            switch settings.pace {
            case .fast:
                base *= 0.65
                cap -= 1.5
                beatCounts = [2, 4]
            case .normal:
                beatCounts = [4, 8]
            case .slow:
                base *= 1.4
                cap += 2
                beatCounts = [8, 16]
            }
            if let wanted = settings.planHints?.shotSeconds, wanted.isFinite, wanted > 0 {
                base = min(max(wanted, 1), 10)
                cap = max(cap, base * 1.6)
            }
            target = base
            self.cap = max(cap, base + 1)
            // 1 秒より短いカットはせわしなく見えるので作らない
            minimum = max(1.0, min(1.5, base * 0.45))
        }
    }

    /// 区間を選ぶ。target > 0 のとき:
    ///   0) planHints.shots(外から渡された必ず使う区間)
    ///   1) 各クリップの最高の 1 件(点数の高いクリップから) 2) 残りの見どころを点数順
    ///   3) まだ足りなければ、見どころ以外の所から 1 カット分ずつの切れ端(点数は低め)を足す
    ///   4) それでも 9 割に届かないときだけ、選んだ切れ端を前後に延ばす(まず 1 カットの上限まで、次に上限なし)
    ///   5) 切れ目を話の切れ目にそろえ(延ばすのは 1 カットの上限まで)、同じクリップで続く切れ端はつなぐ
    ///   6) 並べ方(orderPieces): 撮った順を基本に、外からの方針・見どころから始める・落ち着いた切れ端で終える
    private static func plan(clips: [Clip], settings: AutoEditSettings, highlights: [HighlightSegment],
                             guardSpeech: SpeechGuard, shape: ShotShape) -> [Piece] {
        let target = settings.targetDuration
        if target <= 0 {
            var all: [Piece] = []
            for (i, clip) in clips.enumerated() where clip.trimmedDuration > 0.05 {
                all.append(Piece(clipIndex: i, start: clip.startTime, end: clip.endTime, speed: clip.speed))
            }
            return all
        }

        let excluded = Set(settings.planHints?.excludedClipIDs ?? [])
        var indexByID: [UUID: Int] = [:]
        for (i, clip) in clips.enumerated() { indexByID[clip.id] = i }

        // 素材が頼んだ長さとほぼ同じか短いなら、全部をそのままの順で使う(落とす所がない)。
        // AI カットは、ほとんど全部を残すときも AI の選んだ所と順番を使う(前はここで素材の順に戻っていた)
        var footage = 0.0
        for clip in clips where !excluded.contains(clip.id) { footage += clip.outputDuration }
        if footage <= target * 1.02, settings.planHints?.exclusiveShots != true {
            var all: [Piece] = []
            for (i, clip) in clips.enumerated() where clip.trimmedDuration > 0.05 && !excluded.contains(clip.id) {
                all.append(Piece(clipIndex: i, start: clip.startTime, end: clip.endTime, speed: clip.speed))
            }
            if !all.isEmpty { return all }
        }

        // 0) 外から渡された「必ず使う区間」(この順に並べる)
        var hinted: [Candidate] = []
        for (order, shot) in (settings.planHints?.shots ?? []).enumerated() {
            guard let index = indexByID[shot.clipID] else { continue }
            let clip = clips[index]
            let lo = max(clip.startTime, min(shot.start, shot.end))
            let hi = min(clip.endTime, max(shot.start, shot.end))
            guard hi - lo >= 0.3 else { continue }
            // 話の途中なら話の端まで広げるが、選んだ所を大きくは動かさない(長い話の途中を選んだときに、
            // 話の終わりまで何秒も延びないように。延ばすのは 3 秒まで、それより先ならすぐの切れ目まで)。
            // そのまま使うのは AI カットのとき。ほかの指定は、あとの 5) でもう一度、話の端までそろえる
            let s = guardSpeech.nearStart(lo, clip: index, lower: clip.startTime)
            let e = guardSpeech.nearEnd(hi, clip: index, upper: clip.endTime)
            guard e - s >= 0.3 else { continue }
            var piece = Piece(clipIndex: index, start: s, end: e, speed: clip.speed)
            piece.orderKey = Double(order)
            hinted.append(Candidate(piece: piece, score: 2))
        }

        // AI カット: 渡された区間だけを、その順に使う(話の切れ目・画の落ち着いた所への手直しと、続きのまとめだけする)
        if settings.planHints?.exclusiveShots == true, !hinted.isEmpty {
            var list = hinted.map { $0.piece }
            polishCuts(&list, clips: clips, guardSpeech: guardSpeech, shape: shape)
            list = list.filter { $0.end - $0.start > 0.3 }
            // 話の切れ目まで広げて重なった所・すぐ続きの所(同じクリップで 0.6 秒より近い)は 1 つにする
            return merged(list, joinGap: 0.6)
        }

        var candidates: [Candidate] = []
        for segment in highlights {
            guard let index = indexByID[segment.clipID], !excluded.contains(segment.clipID) else { continue }
            let clip = clips[index]
            // 話の途中から始めたり、途中で終えたりしない(文の始まりから終わりまでに広げる)。
            // 長い話は 1 カットの上限で切る(文の切れ目を優先。shots)
            let s = guardSpeech.safeStart(max(clip.startTime, segment.start), clip: index, lower: clip.startTime)
            let e = guardSpeech.safeEnd(min(clip.endTime, segment.end), clip: index, upper: clip.endTime)
            guard e - s >= 0.8 else { continue }
            candidates.append(contentsOf: shots(clipIndex: index, start: s, end: e, score: segment.score,
                                                clip: clip, guardSpeech: guardSpeech, shape: shape))
        }
        if candidates.isEmpty {
            // 見どころが無いときの代わり: 各クリップから長さに比例して均等に
            candidates = evenCandidates(clips: clips, target: target, guardSpeech: guardSpeech, shape: shape, excluded: excluded)
        }
        if candidates.isEmpty && hinted.isEmpty && (settings.planHints?.keeps ?? []).isEmpty { return [] }
        candidates.sort { $0.score > $1.score }

        var chosen: [Piece] = []
        var total = 0.0

        func take(_ candidate: Candidate) {
            if total >= target - 0.25 { return }
            var piece = candidate.piece
            piece.score = candidate.score
            if overlaps(piece, chosen) { return }
            if total + piece.outputDuration > target {
                let allowed = target - total
                if allowed < shape.minimum { return }
                // 話の途中で切らない: 話の切れ目まで戻す(短くなりすぎるなら使わない)
                let cut = guardSpeech.retreatToSafe(piece.start + allowed * piece.speed, clip: piece.clipIndex)
                if (cut - piece.start) / max(piece.speed, 0.01) < shape.minimum { return }
                piece.end = cut
            }
            chosen.append(piece)
            total += piece.outputDuration
        }

        // 必ず残す場面は、長さに関係なく先に入れる(残りの長さをほかの場面で埋める)
        for keep in AutoEditScenes.merged(settings.planHints?.keeps ?? []) {
            guard let index = indexByID[keep.clipID] else { continue }
            let clip = clips[index]
            let start = max(clip.startTime, keep.start)
            let end = min(clip.endTime, keep.end)
            guard end - start > 0.05 else { continue }
            // 前の「必ず残す場面」を広げた区間に、もう入っている
            if chosen.contains(where: { $0.clipIndex == index && $0.start <= start + 0.01 && $0.end >= end - 0.01 }) { continue }
            var piece = Piece(clipIndex: index, start: start, end: end, speed: clip.speed, score: 3)
            // 順番を頼まれた区間と重なるなら 1 つにまとめ、その順番に置く(重なった区間はこのあと使われないため)
            let related = hinted.map { $0.piece }
                .filter { $0.clipIndex == index && $0.start < end - 0.05 && $0.end > start + 0.05 }
            if let order = related.compactMap({ $0.orderKey }).min() {
                piece.orderKey = order
                var wide = piece
                wide.start = min(start, related.map { $0.start }.min() ?? start)
                wide.end = max(end, related.map { $0.end }.max() ?? end)
                if !overlaps(wide, chosen) { piece = wide }
            }
            chosen.append(piece)
            total += piece.outputDuration
        }
        for candidate in hinted { take(candidate) }

        // 1) 各クリップから最高の 1 件。クリップ順ではなく、その 1 件の点数が高いクリップから入れる
        //    (クリップが多くて全部は入らないとき、先頭の数本だけで目標の長さが埋まらないように)
        var seenClips = Set<Int>()
        for candidate in candidates {
            let clipIndex = candidate.piece.clipIndex
            if seenClips.contains(clipIndex) { continue }
            seenClips.insert(clipIndex)
            take(candidate)
        }
        // 2) 残りを点数順
        for candidate in candidates { take(candidate) }

        // 3) 足りなければ、見どころ以外の所から 1 カット分ずつ足す(前は選んだ区間を全部均等に延ばしていたので、
        //    素材が頼んだ長さより少し長いだけのとき、ほとんど元のままの動画になっていた)
        if total < target * 0.95 {
            let fills = fillCandidates(clips: clips, chosen: chosen, guardSpeech: guardSpeech, shape: shape,
                                       settings: settings, excluded: excluded)
            for candidate in fills { take(candidate) }
        }

        chosen.sort { a, b in
            if a.clipIndex != b.clipIndex { return a.clipIndex < b.clipIndex }
            return a.start < b.start
        }

        // 4) それでも足りなければ前後に延ばす(最後の手段)。まず 1 カットの上限まで、それでも足りなければ上限なし
        if total < target * 0.9 && !chosen.isEmpty {
            var remaining = target - total
            for limitToCap in [true, false] {
                if !limitToCap && remaining <= target * 0.1 { break }
                var passes = 0
                while remaining > 0.3 && passes < 3 {
                    let share = remaining / Double(chosen.count)
                    var gained = 0.0
                    for i in chosen.indices {
                        let clip = clips[chosen[i].clipIndex]
                        let speed = max(chosen[i].speed, 0.01)
                        var room = Double.greatestFiniteMagnitude
                        if limitToCap {
                            room = max(0, shape.cap * speed - (chosen[i].end - chosen[i].start))
                        }
                        var upper = clip.endTime
                        if i + 1 < chosen.count, chosen[i + 1].clipIndex == chosen[i].clipIndex {
                            upper = min(upper, chosen[i + 1].start - 0.05)
                        }
                        let wantSource = min(share * speed, room)
                        let forward = min(wantSource, max(0, upper - chosen[i].end))
                        if forward > 0.01 {
                            chosen[i].end += forward
                            gained += forward / speed
                        }
                        var lower = clip.startTime
                        if i > 0, chosen[i - 1].clipIndex == chosen[i].clipIndex {
                            lower = max(lower, chosen[i - 1].end + 0.05)
                        }
                        let backward = min(max(0, wantSource - forward), max(0, chosen[i].start - lower))
                        if backward > 0.01 {
                            chosen[i].start -= backward
                            gained += backward / speed
                        }
                    }
                    if gained < 0.01 { break }
                    remaining -= gained
                    passes += 1
                }
            }
        }
        // 5) すべての切れ目を話の切れ目にそろえる(延ばした所が話の途中にならないように)。
        //    話の終わりまで延ばすのは 1 カットの上限まで(前は話が続く限りどこまでも延びていた)
        for i in chosen.indices {
            let clip = clips[chosen[i].clipIndex]
            let speed = max(chosen[i].speed, 0.01)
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
            if newEnd > chosen[i].end + 0.01, chosen[i].orderKey == nil, (newEnd - newStart) / speed > shape.cap {
                let capped = guardSpeech.cappedEnd(start: newStart, end: newEnd, clip: clipIndex,
                                                   maxLength: shape.cap * speed, minLength: shape.minimum * speed)
                newEnd = max(capped, min(chosen[i].end, newEnd))
            }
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
        // 5b) 切れ目を画の落ち着いた所へ少し動かす(カメラを振っている途中・揺れている所・構える所で切らない)
        polishCuts(&chosen, clips: clips, guardSpeech: guardSpeech, shape: shape)
        chosen = chosen.filter { $0.end - $0.start > 0.3 }
        // 6) 並べ方。並べ替えで隣り合った同じクリップのほぼ続きの切れ端は、もう一度つなぐ
        // 同じクリップで 1.5 秒(ゆっくりなら目安の半分)より近い切れ端はつなぐ。少しだけ飛ぶ所は、
        // 見る人には編集のミスに見える(ジャンプカット)
        let joinGap = max(1.5, shape.target * 0.5)
        let maxOutput = max(shape.cap, shape.target * 1.6)
        let ordered = orderPieces(merged(chosen, joinGap: joinGap, maxOutput: maxOutput, minOutput: shape.minimum,
                                         guardSpeech: guardSpeech),
                                  clips: clips, settings: settings, guardSpeech: guardSpeech, shape: shape)
        return merged(ordered, joinGap: joinGap, maxOutput: maxOutput, minOutput: shape.minimum, guardSpeech: guardSpeech)
    }

    /// 見どころ 1 件を、1 カットの長さに合わせた切れ端の候補にする。話している所は上限(文の切れ目を優先)で、
    /// 話していない長い所は目安の長さで切る。残りは次の候補(点数を少しずつ下げる)。話していない所は少し間をあける
    /// (すぐ続きだと 1 カットに戻るため)
    private static func shots(clipIndex: Int, start: Double, end: Double, score: Double, clip: Clip,
                              guardSpeech: SpeechGuard, shape: ShotShape) -> [Candidate] {
        let speed = max(clip.speed, 0.01)
        var result: [Candidate] = []
        var cursor = start
        var factor = 1.0
        var count = 0
        while end - cursor >= shape.minimum * speed, count < 40 {
            count += 1
            // これから切り出す 1 カット分の中で話しているか(前は残り全部の割合で見ていて、長い無言と短い話が
            // 混ざる食レポなどで、話している所まで「話していない所」として 2 秒ずつ飛ばしていた)
            let window = min(end, cursor + shape.cap * speed)
            let talking = guardSpeech.speechCoverage(start: cursor, end: window, clip: clipIndex) >= 0.3
            let limit = (talking ? shape.cap : shape.target * 1.3) * speed
            var pieceEnd = end
            if end - cursor > limit {
                pieceEnd = guardSpeech.cappedEnd(start: cursor, end: end, clip: clipIndex,
                                                 maxLength: limit, minLength: shape.minimum * speed)
            }
            guard pieceEnd - cursor >= min(0.8, shape.minimum) * speed else { break }
            result.append(Candidate(piece: Piece(clipIndex: clipIndex, start: cursor, end: pieceEnd, speed: clip.speed),
                                    score: score * factor))
            factor *= 0.85
            // 話していない所は 2 秒以上あける(すぐ続きだと、同じ場面が少しだけ飛ぶジャンプカットになる)。
            // あける所に話があるなら、あけない(話を飛ばさない)
            let next = talking ? pieceEnd
                : resumePoint(after: pieceEnd, clip: clipIndex, speed: speed, upper: end, guardSpeech: guardSpeech, shape: shape)
            cursor = next > cursor + 0.01 ? next : pieceEnd + max(2.0, shape.target * 0.5) * speed
        }
        return result
    }

    /// 切れ端の終わり end のあと、次の切れ端を始める所。ふつうは 2 秒(ゆっくりなら目安の半分)あける。
    /// end が話の途中ならすぐ続き、あける所に話があるなら、その話が始まる所から(話の一部を飛ばさない)
    private static func resumePoint(after end: Double, clip: Int, speed: Double, upper: Double,
                                    guardSpeech: SpeechGuard, shape: ShotShape) -> Double {
        let skip = max(2.0, shape.target * 0.5) * speed
        if guardSpeech.isInsideSpeech(end, clip: clip) { return end }
        let to = min(upper, end + skip)
        if to > end + 0.01, guardSpeech.speechCoverage(start: end, end: to, clip: clip) > 0.02 {
            return guardSpeech.nextSpeechStart(after: end, clip: clip) ?? end
        }
        return end + skip
    }

    /// 見どころが無いときの代わり: 各クリップから長さに比例した数の切れ端を、均等な間隔で取る
    private static func evenCandidates(clips: [Clip], target: Double, guardSpeech: SpeechGuard, shape: ShotShape,
                                       excluded: Set<UUID>) -> [Candidate] {
        var totalOut = 0.0
        for clip in clips where !excluded.contains(clip.id) { totalOut += clip.outputDuration }
        guard totalOut > 0 else { return [] }
        var result: [Candidate] = []
        for (i, clip) in clips.enumerated() {
            guard !excluded.contains(clip.id), clip.trimmedDuration > 0.3 else { continue }
            let share = target * clip.outputDuration / totalOut
            guard share >= 0.8 else { continue }
            let speed = max(clip.speed, 0.01)
            let count = max(1, Int((share / shape.target).rounded()))
            let length = min(clip.trimmedDuration / Double(count), share / Double(count) * speed)
            for k in 0..<count {
                let center = clip.startTime + clip.trimmedDuration * (Double(k) + 0.5) / Double(count)
                var s = max(clip.startTime, center - length / 2)
                var e = min(clip.endTime, s + length)
                // ここでも話の途中で切らない(長い話は 1 カットの上限まで)
                s = guardSpeech.safeStart(s, clip: i, lower: clip.startTime)
                e = guardSpeech.safeEnd(e, clip: i, upper: clip.endTime)
                if (e - s) / speed > shape.cap {
                    e = guardSpeech.cappedEnd(start: s, end: e, clip: i, maxLength: shape.cap * speed,
                                              minLength: shape.minimum * speed)
                }
                guard e - s > 0.3 else { continue }
                result.append(Candidate(piece: Piece(clipIndex: i, start: s, end: e, speed: clip.speed), score: 0.5))
            }
        }
        return result
    }

    /// 足りない分を埋める候補: 選んだ切れ端の外(前後 1 秒あける)から、1 カットの目安の長さで取る。
    /// 点数は見どころより低くし、まだ使っていないクリップと(話を優先するとき)話している所を少し優先する
    private static func fillCandidates(clips: [Clip], chosen: [Piece], guardSpeech: SpeechGuard, shape: ShotShape,
                                       settings: AutoEditSettings, excluded: Set<UUID>) -> [Candidate] {
        var result: [Candidate] = []
        for (i, clip) in clips.enumerated() {
            guard !excluded.contains(clip.id), clip.trimmedDuration > 0.3 else { continue }
            let speed = max(clip.speed, 0.01)
            // 選んだ切れ端のすぐ前後は使わない(同じ場面が少しだけ飛ぶジャンプカットになる)
            let margin = 2.0 * speed
            let used = chosen.filter { $0.clipIndex == i }.sorted { $0.start < $1.start }
            // 空いている所
            var free: [(start: Double, end: Double)] = []
            var cursor = clip.startTime
            // すぐ前後で話しているなら、あけない(あけると、続いている話の中に 2 秒の穴があく)
            for piece in used {
                let talkBefore = guardSpeech.isInsideSpeech(piece.start, clip: i)
                    || guardSpeech.speechCoverage(start: piece.start - margin, end: piece.start, clip: i) > 0.02
                let gapEnd = piece.start - (talkBefore ? 0 : margin)
                if gapEnd > cursor { free.append((start: cursor, end: gapEnd)) }
                let talkAfter = guardSpeech.isInsideSpeech(piece.end, clip: i)
                    || guardSpeech.speechCoverage(start: piece.end, end: piece.end + margin, clip: i) > 0.02
                cursor = max(cursor, piece.end + (talkAfter ? 0 : margin))
            }
            if clip.endTime > cursor { free.append((start: cursor, end: clip.endTime)) }
            let unusedClipBonus = used.isEmpty ? 0.1 : 0
            for region in free {
                let length = shape.target * speed
                var s = region.start
                var count = 0
                while region.end - s >= shape.minimum * speed, count < 200 {
                    count += 1
                    let windowEnd = min(region.end, s + length)
                    let a = guardSpeech.safeStart(s, clip: i, lower: region.start)
                    var b = guardSpeech.safeEnd(windowEnd, clip: i, upper: region.end)
                    if (b - a) / speed > shape.cap {
                        b = guardSpeech.cappedEnd(start: a, end: b, clip: i, maxLength: shape.cap * speed,
                                                  minLength: shape.minimum * speed)
                    }
                    if b - a >= shape.minimum * speed {
                        let talk = guardSpeech.speechCoverage(start: a, end: b, clip: i)
                        // もう選んだ切れ端のすぐ続き(同じ話の前後)を先に足す: 話の前置きや答えが欠けないように
                        let continues = talk > 0.3 && used.contains {
                            abs($0.end - a) < 0.1 * speed || abs($0.start - b) < 0.1 * speed
                        }
                        let score = 0.1 + unusedClipBonus + (settings.preferSpeech ? 0.1 * talk : 0) + (continues ? 0.25 : 0)
                        result.append(Candidate(piece: Piece(clipIndex: i, start: a, end: b, speed: clip.speed), score: score))
                    }
                    // 次の切れ端は少し間をあける(続きだと 1 カットに戻るため)。話している所はあけない
                    // (前は話の途中でも 4 秒使って 2 秒飛ばす並びになり、言葉が欠けていた)
                    let next = b > a ? resumePoint(after: b, clip: i, speed: speed, upper: region.end,
                                                   guardSpeech: guardSpeech, shape: shape) : s
                    s = next > s + 0.01 ? next : max(b, windowEnd) + max(2.0, shape.target * 0.5) * speed
                }
            }
        }
        return result.sorted { $0.score > $1.score }
    }

    /// できあがりの並べ方。基本は撮った順(クリップの順 → 素材の時刻)。
    /// 外からの方針(planHints)があればそれに従う。見どころから始める(頼まれたとき・ショート)、
    /// 最後は落ち着いた切れ端(話していない・点数が控えめ)で終える。「撮った順」と頼まれたら並べ替えない
    private static func orderPieces(_ pieces: [Piece], clips: [Clip], settings: AutoEditSettings,
                                    guardSpeech: SpeechGuard, shape: ShotShape) -> [Piece] {
        var list = pieces.sorted { a, b in
            if a.clipIndex != b.clipIndex { return a.clipIndex < b.clipIndex }
            return a.start < b.start
        }
        guard list.count >= 2 else { return list }
        let hints = settings.planHints
        let hasShotHints = list.contains { $0.orderKey != nil }
        if hasShotHints {
            // 指定の区間をその順に先に並べ、残りは撮った順で後ろへ
            let keyed = list.filter { $0.orderKey != nil }.sorted { ($0.orderKey ?? 0) < ($1.orderKey ?? 0) }
            let rest = list.filter { $0.orderKey == nil }
            list = keyed + rest.filter { $0.score < 3 }
            // 必ず残す場面は、後ろにまとめずに撮った順の場所へ入れる
            for piece in rest where piece.score >= 3 {
                let place = ScenePlacement.insertionIndex(list.map { ScenePlacement.Item(clip: $0.clipIndex, start: $0.start) },
                                                          clip: piece.clipIndex, start: piece.start)
                list.insert(piece, at: min(place, list.count))
            }
        } else if let order = hints?.clipOrder, !order.isEmpty {
            var rank: [Int: Int] = [:]
            for (r, id) in order.enumerated() {
                if let index = clips.firstIndex(where: { $0.id == id }), rank[index] == nil {
                    rank[index] = r
                }
            }
            let big = order.count
            list = list.enumerated().sorted { a, b in
                let ra = rank[a.element.clipIndex] ?? (big + a.element.clipIndex)
                let rb = rank[b.element.clipIndex] ?? (big + b.element.clipIndex)
                if ra != rb { return ra < rb }
                return a.offset < b.offset
            }.map { $0.element }
        }
        let chronological = settings.storyOrder == .chronological

        // 最初
        if let opening = hints?.openingClipID {
            if let index = bestIndex(in: list, matching: { clips[$0.clipIndex].id == opening }), index != 0 {
                let piece = list.remove(at: index)
                list.insert(piece, at: 0)
            }
        } else if !chronological && !hasShotHints {
            let wantsHook = settings.storyOrder == .hookFirst
                || (settings.storyOrder == .auto && settings.style == .short)
            if wantsHook, list.count >= 3, let index = bestIndex(in: list, matching: { _ in true }), index != 0 {
                var hook = list.remove(at: index)
                // つかみは短く(話していない長い切れ端は目安の 1.5 倍まで)
                let speed = max(hook.speed, 0.01)
                let limit = max(shape.target * 1.5, 2) * speed
                if hook.end - hook.start > limit,
                   guardSpeech.speechCoverage(start: hook.start, end: hook.end, clip: hook.clipIndex) < 0.3 {
                    hook.end = guardSpeech.cappedEnd(start: hook.start, end: hook.end, clip: hook.clipIndex,
                                                     maxLength: limit, minLength: shape.minimum * speed)
                }
                list.insert(hook, at: 0)
            }
        }

        // 最後
        if let ending = hints?.endingClipID {
            if let index = list.lastIndex(where: { clips[$0.clipIndex].id == ending }), index != 0, index != list.count - 1 {
                let piece = list.remove(at: index)
                list.append(piece)
            }
        } else if !chronological && !hasShotHints && settings.style != .howto && list.count >= 3 {
            // 落ち着いた切れ端で終える。並びを大きく崩さないよう、最後の 3 つから選ぶ
            func calmness(_ p: Piece) -> Double {
                let talk = guardSpeech.speechCoverage(start: p.start, end: p.end, clip: p.clipIndex)
                let tooShort = p.outputDuration < shape.minimum * 1.5 ? 0.5 : 0
                return (1 - talk) * 0.6 + (1 - min(max(p.score, 0), 1)) * 0.4 - tooShort
            }
            let lastIndex = list.count - 1
            var calmIndex = lastIndex
            var calmValue = calmness(list[lastIndex])
            for index in max(1, list.count - 3)..<lastIndex {
                let value = calmness(list[index])
                if value > calmValue + 0.15 {
                    calmValue = value
                    calmIndex = index
                }
            }
            if calmIndex != lastIndex {
                let piece = list.remove(at: calmIndex)
                list.append(piece)
            }
        }
        return list
    }

    /// 条件に合う切れ端のうち点数がいちばん高いものの番号
    private static func bestIndex(in list: [Piece], matching: (Piece) -> Bool) -> Int? {
        var best: Int? = nil
        var bestScore = -Double.greatestFiniteMagnitude
        for (i, piece) in list.enumerated() where matching(piece) {
            if piece.score > bestScore {
                bestScore = piece.score
                best = i
            }
        }
        return best
    }

    private static func overlaps(_ piece: Piece, _ others: [Piece]) -> Bool {
        for other in others where other.clipIndex == piece.clipIndex {
            if piece.start < other.end - 0.01 && piece.end > other.start + 0.01 { return true }
        }
        return false
    }

    /// 並びで隣り合う、同じクリップのほぼ続き(すき間 joinGap 秒未満。出力の秒)の切れ端をつなぐ
    /// (細かいジャンプカットにしない。後ろへ戻る並びはつながない)
    /// つなぐと 1 カットが maxOutput 秒を超えるときはつながず、後ろの切れ端の始まりを joinGap だけあけた所まで
    /// 遅らせる(それで minOutput 秒より短くなるなら、後ろの切れ端は使わない)
    ///
    /// guardSpeech を渡すと、遅らせる所が話にかかるときは遅らせずにつなぐ(上限を超えてよい)。
    /// 前は話を確かめずに遅らせていたので、文の途中の言葉が丸ごと消えるなど、続いている話の中に
    /// 2 秒の穴があいていた(1.12.137 までの「2 秒ずつ飛ぶ」の主な原因)
    private static func merged(_ pieces: [Piece], joinGap: Double = 0.5, maxOutput: Double = .infinity,
                               minOutput: Double = 0, guardSpeech: SpeechGuard? = nil) -> [Piece] {
        var result: [Piece] = []
        for original in pieces {
            var piece = original
            if let last = result.last, last.clipIndex == piece.clipIndex,
               piece.start >= last.start, piece.start - last.end < joinGap * max(piece.speed, 0.01) {
                let speed = max(piece.speed, 0.01)
                let joinedOutput = (max(last.end, piece.end) - last.start) / speed
                if joinedOutput > maxOutput {
                    let shifted = max(piece.start, last.end + joinGap * speed)
                    var cutsSpeech = false
                    if let guardSpeech {
                        let ci = piece.clipIndex
                        cutsSpeech = guardSpeech.isInsideSpeech(last.end, clip: ci)
                            || guardSpeech.isInsideSpeech(piece.start, clip: ci)
                            || guardSpeech.isInsideSpeech(shifted, clip: ci)
                            || (shifted > last.end + 0.01
                                && guardSpeech.speechCoverage(start: last.end, end: shifted, clip: ci) > 0.02)
                    }
                    if !cutsSpeech {
                        piece.start = shifted
                        if (piece.end - piece.start) / speed >= max(minOutput, 0.3) {
                            result.append(piece)
                        }
                        continue
                    }
                    // 話にかかる: 下でそのままつなぐ
                }
            }
            if var last = result.last, last.clipIndex == piece.clipIndex,
               piece.start >= last.start, piece.start - last.end < joinGap * max(piece.speed, 0.01) {
                last.end = max(last.end, piece.end)
                last.score = max(last.score, piece.score)
                last.locked = last.locked || piece.locked
                if let key = piece.orderKey {
                    last.orderKey = min(last.orderKey ?? key, key)
                }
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

    /// スライドショーのつなぎ(写真ごとに同じつなぎ)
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

    /// おまかせ編集のつなぎ: ほとんどはつなぎ無しのカット。場面(クリップ)が変わる所だけ、スタイルに合わせてときどき入れる
    /// (前はすべてのカットに同じディゾルブ、ドキュメンタリーは 4 カットごとに黒へのフェードが入っていた)。
    /// 途中に黒へのフェードは入れない(最後の黒へのフェードはルックの fadeFromToBlack)
    private static func cutTransitions(pieces: [Piece], shots: [Int], settings: AutoEditSettings) -> [ClipTransition] {
        let count = pieces.count
        var result = [ClipTransition](repeating: ClipTransition(), count: count)
        guard settings.addTransitions, count >= 2 else { return result }
        let pace = settings.pace
        var totalOut = 0.0
        for piece in pieces { totalOut += piece.outputDuration }
        // ショート・Vlog の動きのあるつなぎ(ズーム・ホイップ)は 30 秒に 1 回まで(テンポ速めは全体で 1 回)
        let flourishLimit = pace == .fast ? 1 : max(1, Int(totalOut / 30))
        var flourishes = 0
        var lastFlourishAt = -Double.greatestFiniteMagnitude
        var sceneChanges = 0
        var cursor = 0.0
        for i in 0..<(count - 1) {
            cursor += pieces[i].outputDuration
            // 同じクリップの中のカットはつなぎ無し
            guard shots[pieces[i].clipIndex] != shots[pieces[i + 1].clipIndex] else { continue }
            sceneChanges += 1
            let bothLong = pieces[i].outputDuration >= 1.5 && pieces[i + 1].outputDuration >= 1.5
            let flourishReady = bothLong && flourishes < flourishLimit && cursor >= totalOut * 0.25
            switch settings.style {
            case .documentary:
                if pace == .fast && sceneChanges % 2 == 0 { continue }
                result[i] = ClipTransition(type: .dissolve, duration: pace == .slow ? 0.7 : (pace == .fast ? 0.3 : 0.5))
            case .family:
                if pace == .fast && sceneChanges % 2 == 0 { continue }
                result[i] = ClipTransition(type: .dissolve, duration: pace == .slow ? 0.6 : (pace == .fast ? 0.3 : 0.4))
            case .howto:
                // 場面が変わる 2 回に 1 回だけ短く。テンポ速めならつなぎ無し
                if pace == .fast || sceneChanges % 2 == 0 { continue }
                result[i] = ClipTransition(type: .dissolve, duration: pace == .slow ? 0.4 : 0.25)
            case .vlog:
                if pace == .slow {
                    result[i] = ClipTransition(type: .dissolve, duration: 0.4)
                } else if flourishReady, cursor - lastFlourishAt >= 12 {
                    result[i] = ClipTransition(type: flourishes % 2 == 0 ? .whipLeft : .whipRight, duration: 0.3)
                    flourishes += 1
                    lastFlourishAt = cursor
                }
            case .short:
                if flourishReady, cursor - lastFlourishAt >= 8 {
                    result[i] = ClipTransition(type: .zoomIn, duration: 0.25)
                    flourishes += 1
                    lastFlourishAt = cursor
                }
            }
        }
        return result
    }

    /// クリップごとの、撮影の番号。できあがりから続けて直すときは、1 つの撮影が何本にも切れているので、
    /// いちばん最初の作品で同じクリップだったものを同じ番号にする(前は、直すたびに、話の途中の切れ目にも効果が付いた)
    private static func shotNumbers(of snapshot: ProjectSnapshot) -> [Int] {
        guard let first = snapshot.autoEditReport?.original.last else { return Array(snapshot.clips.indices) }
        return ClipOrigin.assign(snapshot.clips, to: first.clips).enumerated().map { $0.element ?? -1 - $0.offset }
    }

    /// スタイルで使うトランジションの最長(秒)。話し声の余白をこの分だけ広げる
    static func maxTransitionDuration(settings: AutoEditSettings) -> Double {
        guard settings.addTransitions else { return 0 }
        let slow = settings.pace == .slow
        switch settings.style {
        case .documentary: return slow ? 0.7 : 0.5
        case .vlog: return slow ? 0.4 : 0.3
        case .short: return 0.25
        case .family: return slow ? 0.6 : 0.4
        case .howto: return slow ? 0.4 : 0.25
        }
    }

    /// 曲の拍の格子(1 拍の秒と、最初の拍の位置。出力タイムラインの秒)
    private struct BeatGridLine {
        let period: Double
        let origin: Double

        /// t にいちばん近い拍(0 秒より前にはしない)
        func nearest(_ t: Double) -> Double {
            let k = ((t - origin) / period).rounded()
            return origin + max(0, k) * period
        }
    }

    /// 曲の拍(BeatDetector のオンセット)からテンポと拍の頭を求める(BGMBeatGrid と同じ求め方)。読めなければ nil
    private static func beatGrid(onsets: [Double]) -> BeatGridLine? {
        guard let bpm = BeatDetector.estimateBPM(onsets: onsets), bpm.isFinite, bpm > 0 else { return nil }
        let period = 60 / bpm
        var sx = 0.0
        var sy = 0.0
        for t in onsets {
            let x = t / period
            let angle = 2 * Double.pi * (x - floor(x))
            sx += cos(angle)
            sy += sin(angle)
        }
        var phase = atan2(sy, sx) / (2 * Double.pi)
        if phase < 0 { phase += 1 }
        return BeatGridLine(period: period, origin: phase * period)
    }

    /// 拍の格子に合わせて、各切れ端の長さを拍の倍数にし、カット(つなぎの中央)を拍の上に置く。
    /// 拍数はテンポの候補(shape.beatCounts。速め 2・4 拍、ふつう 4・8 拍、ゆっくり 8・16 拍)と、いまの長さに近い偶数の拍から、
    /// いまの長さに近いものを選ぶ(同じ拍数が 3 回続かないようにして変化をつける)。
    /// 話の途中になる所・素材の外・ほかの切れ端と重なる所には動かさない(そのときは今の長さのまま)
    private static func fitToBeatGrid(_ pieces: inout [Piece], transitions: [ClipTransition], grid: BeatGridLine,
                                      shape: ShotShape, clips: [Clip], guardSpeech: SpeechGuard) {
        guard !pieces.isEmpty, grid.period > 0.05 else { return }
        var cursor = 0.0
        var previousCounts: [Int] = []
        for i in pieces.indices {
            let out = pieces[i].outputDuration
            let isLast = i == pieces.count - 1
            let overlap: Double = (!isLast && i < transitions.count && transitions[i].isActive && !transitions[i].keepsContent)
                ? transitions[i].duration : 0
            // 話のクリップの切れ端は動かさない(拍に合わせると、言葉の途中で切れる)。位置だけ進める
            if pieces[i].locked {
                cursor += out - min(overlap, out * 0.5)
                continue
            }
            let speed = max(pieces[i].speed, 0.01)
            let clipIndex = pieces[i].clipIndex
            // 素材の上限: クリップの終わりと、同じクリップで後ろにある切れ端の手前(ジャンプカットにならない所まで)
            let limit = extendLimit(for: i, in: pieces, clipEnd: clips[clipIndex].endTime)
            let endIsInsideSpeech = guardSpeech.isInsideSpeech(pieces[i].end, clip: clipIndex)
            let near = max(2, Int((out / grid.period / 2).rounded()) * 2)
            var counts = Set(shape.beatCounts)
            counts.insert(near)
            counts.insert(near + 2)
            if near > 2 { counts.insert(near - 2) }
            let recent = Array(previousCounts.suffix(2))
            var best: (out: Double, count: Int, cost: Double)? = nil
            for count in counts.sorted() {
                let cut = grid.nearest(cursor + Double(count) * grid.period)
                let newOut = cut - cursor + overlap / 2
                guard newOut >= shape.minimum, newOut <= max(shape.cap * 1.25, out) + 1e-6 else { continue }
                let newEnd = pieces[i].start + newOut * speed
                guard newEnd > pieces[i].start, newEnd <= limit + 1e-6 else { continue }
                // 話の途中で切らない(もともと話の途中で切っていた所=長い話を上限で切った所は、そのままでよい)
                if !endIsInsideSpeech && guardSpeech.isInsideSpeech(newEnd, clip: clipIndex) { continue }
                // 拍に合わせても、カメラを振っている途中・揺れている所には動かさない
                if isWorseCut(newEnd, than: pieces[i].end, clip: clips[clipIndex]) { continue }
                var cost = abs(newOut - out)
                if !shape.beatCounts.contains(count) { cost += grid.period * 0.5 }
                if recent.count == 2 && recent.allSatisfy({ $0 == count }) { cost += grid.period }
                if let current = best, current.cost <= cost { continue }
                best = (out: newOut, count: count, cost: cost)
            }
            var placedOut = out
            if let best {
                pieces[i].end = pieces[i].start + best.out * speed
                placedOut = best.out
                previousCounts.append(best.count)
            }
            cursor += placedOut - min(overlap, placedOut * 0.5)
        }
    }

    /// 切れ端 i の終わりを延ばしてよい上限: クリップの終わりと、同じクリップで後ろにある切れ端の 1.5 秒手前
    /// (それより近づけると、同じ場面が少しだけ飛ぶジャンプカットになる)。すでに近いときは今の終わり(延ばさない)
    private static func extendLimit(for i: Int, in pieces: [Piece], clipEnd: Double) -> Double {
        var limit = clipEnd
        let gap = 1.5 * max(pieces[i].speed, 0.01)
        for (j, other) in pieces.enumerated() where j != i && other.clipIndex == pieces[i].clipIndex
            && other.start >= pieces[i].end - 1e-6 {
            limit = min(limit, max(pieces[i].end, other.start - gap))
        }
        return limit
    }

    /// 最後のカット以外で 1 カットの下限より短い切れ端を、まず後ろへ、次に前へ延ばす(話の途中・同じクリップの
    /// ほかの切れ端の手前 1.5 秒・素材の外には延ばさない)。延ばせなければ外す。外したら true
    private static func enforceMinimum(_ pieces: inout [Piece], clips: [Clip], guardSpeech: SpeechGuard,
                                       shape: ShotShape) -> Bool {
        var removed = false
        var i = 0
        while i < pieces.count {
            let ci = pieces[i].clipIndex
            guard ci < clips.count, i < pieces.count - 1, !clips[ci].isStill, !pieces[i].locked,
                  pieces[i].outputDuration < shape.minimum - 0.01 else {
                i += 1
                continue
            }
            let clip = clips[ci]
            let speed = max(pieces[i].speed, 0.01)
            let need = shape.minimum * speed - (pieces[i].end - pieces[i].start)
            let upper = extendLimit(for: i, in: pieces, clipEnd: clip.endTime)
            var newEnd = min(upper, pieces[i].end + need)
            if guardSpeech.isInsideSpeech(newEnd, clip: ci) {
                newEnd = max(pieces[i].end, guardSpeech.retreatToSafe(newEnd, clip: ci))
            }
            pieces[i].end = newEnd
            var lower = clip.startTime
            for (j, other) in pieces.enumerated() where j != i && other.clipIndex == ci && other.end <= pieces[i].start + 1e-6 {
                lower = max(lower, min(pieces[i].start, other.end + 1.5 * speed))
            }
            let stillNeed = shape.minimum * speed - (pieces[i].end - pieces[i].start)
            if stillNeed > 0.01 {
                var newStart = max(lower, pieces[i].start - stillNeed)
                if guardSpeech.isInsideSpeech(newStart, clip: ci) {
                    newStart = min(pieces[i].start, guardSpeech.safeStart(newStart, clip: ci, lower: lower))
                    if newStart < lower { newStart = pieces[i].start }
                }
                pieces[i].start = newStart
            }
            if pieces[i].outputDuration < shape.minimum - 0.01, pieces.count > 2 {
                pieces.remove(at: i)
                removed = true
                continue
            }
            i += 1
        }
        return removed
    }

    /// t で切るのが、いまの切れ目 current よりはっきり悪いか(カメラを振っている途中・揺れている所)
    private static func isWorseCut(_ t: Double, than current: Double, clip: Clip) -> Bool {
        guard let cost = HighlightAnalyzer.cutCost(clipID: clip.id, at: t) else { return false }
        let now = HighlightAnalyzer.cutCost(clipID: clip.id, at: current) ?? 0
        return cost >= 0.6 && cost > now + 0.2
    }

    /// 切れ目の向かなさ: カメラを振っている・揺れている所、録画の始まり(構える所)と終わり(止めようとする所)
    private static func cutPointCost(_ t: Double, clip: Clip) -> Double {
        var cost = HighlightAnalyzer.cutCost(clipID: clip.id, at: t) ?? 0
        if t < 0.6 { cost += 0.6 }
        if clip.duration > 1.5, t > clip.duration - 0.8 { cost += 0.6 }
        return cost
    }

    /// 各切れ端の始まりと終わりを、前後 0.5 秒(4 マス)の中で画のいちばん落ち着いた所へ動かす。
    /// 話の中には動かさず、話をまたいでも動かさない(声を切ったり足したりしない)。
    /// 同じクリップのほかの切れ端・素材の範囲は越えず、1 カットの下限より短くしない。
    /// はっきり良くなるとき(0.15 以上)だけ動かす
    private static func polishCuts(_ pieces: inout [Piece], clips: [Clip], guardSpeech: SpeechGuard, shape: ShotShape) {
        for i in pieces.indices {
            let ci = pieces[i].clipIndex
            guard ci < clips.count else { continue }
            let clip = clips[ci]
            guard !clip.isStill else { continue }
            let speed = max(pieces[i].speed, 0.01)
            let minLength = shape.minimum * speed
            var lower = clip.startTime
            var upper = clip.endTime
            for (j, other) in pieces.enumerated() where j != i && other.clipIndex == ci {
                if other.end <= pieces[i].start + 1e-6 { lower = max(lower, other.end) }
                if other.start >= pieces[i].end - 1e-6 { upper = min(upper, other.start) }
            }
            func movable(_ from: Double, _ to: Double) -> Bool {
                !guardSpeech.isInsideSpeech(to, clip: ci)
                    && guardSpeech.speechCoverage(start: min(from, to), end: max(from, to), clip: ci) <= 0.001
            }
            let s0 = pieces[i].start
            if !guardSpeech.isInsideSpeech(s0, clip: ci) {
                var best = s0
                var bestCost = cutPointCost(s0, clip: clip)
                for k in -4...4 where k != 0 {
                    let t = s0 + Double(k) * 0.125 * speed
                    guard t >= lower - 1e-6, pieces[i].end - t >= minLength, movable(s0, t) else { continue }
                    let cost = cutPointCost(t, clip: clip) + 0.05 * Double(abs(k))
                    if cost < bestCost - 0.15 {
                        best = t
                        bestCost = cost
                    }
                }
                pieces[i].start = best
            }
            let e0 = pieces[i].end
            if !guardSpeech.isInsideSpeech(e0, clip: ci) {
                var best = e0
                var bestCost = cutPointCost(e0, clip: clip)
                for k in -4...4 where k != 0 {
                    let t = e0 + Double(k) * 0.125 * speed
                    guard t <= upper + 1e-6, t - pieces[i].start >= minLength, movable(e0, t) else { continue }
                    let cost = cutPointCost(t, clip: clip) + 0.05 * Double(abs(k))
                    if cost < bestCost - 0.15 {
                        best = t
                        bestCost = cost
                    }
                }
                pieces[i].end = best
            }
        }
    }

    /// できあがりの長さ(つなぎの重なりを引いた長さ。話を消さないつなぎ方は重ならない)
    private static func placedLength(_ pieces: [Piece], transitions: [ClipTransition]) -> Double {
        var total = 0.0
        for (i, piece) in pieces.enumerated() {
            let out = piece.outputDuration
            total += out
            if i + 1 < pieces.count, i < transitions.count, transitions[i].isActive, !transitions[i].keepsContent {
                total -= min(transitions[i].duration, out * 0.5, pieces[i + 1].outputDuration * 0.5)
            }
        }
        return total
    }

    /// 頼まれた長さより 8% 以上長いとき、+3% まで縮める: 長い切れ端の終わりから詰め(話の途中なら話の前まで戻す)、
    /// それでも 10% を超えるときは点数の低い切れ端を外す(最初と最後は残す)。外したら true(つなぎを作り直す)。
    /// most: 超えてはいけない長さ(「1分以内に」・いまのプランで書き出せる長さ)。少しでも超えるなら縮める
    private static func fitToTarget(_ pieces: inout [Piece], transitions: [ClipTransition], target: Double, most: Double,
                                    shape: ShotShape, guardSpeech: SpeechGuard, clips: [Clip]) -> Bool {
        guard target > 0 else { return false }
        // 短すぎるとき(先頭の見せ場を詰めた・つなぎの重なりで減ったなど)は、点数の高い切れ端から後ろへ延ばす。
        // 1 カットの上限・素材の終わり・同じクリップのほかの切れ端・話の途中は越えない
        // (CI の検査で、30 秒と頼んで 25 秒になっていた)
        if placedLength(pieces, transitions: transitions) < target * 0.92 {
            var deficit = target * 0.98 - placedLength(pieces, transitions: transitions)
            let byScore = pieces.indices.sorted { pieces[$0].score > pieces[$1].score }
            for pass in 0..<2 where deficit > 0.05 {
                for i in byScore where deficit > 0.05 {
                    guard pieces[i].clipIndex < clips.count, !pieces[i].locked else { continue }
                    let clip = clips[pieces[i].clipIndex]
                    let speed = max(pieces[i].speed, 0.01)
                    let upper = extendLimit(for: i, in: pieces, clipEnd: clip.endTime)
                    // 1 回目は 1 カットの上限まで、2 回目は上限の 1.2 倍まで(前は 1.5 倍。話のクリップの切れ端は
                    // 延ばさなくなったので、足りない分が話していない切れ端に集まり、1 カットが 10 秒を超えていた)
                    let capOut = shape.cap * (pass == 0 ? 1.0 : 1.2)
                    let roomOut = min(capOut - pieces[i].outputDuration, (upper - pieces[i].end) / speed)
                    let addOut = min(deficit, roomOut)
                    guard addOut > 0.2 else { continue }
                    var newEnd = pieces[i].end + addOut * speed
                    if guardSpeech.isInsideSpeech(newEnd, clip: pieces[i].clipIndex) {
                        newEnd = guardSpeech.retreatToSafe(newEnd, clip: pieces[i].clipIndex)
                    }
                    let gained = (newEnd - pieces[i].end) / speed
                    guard gained > 0.05 else { continue }
                    pieces[i].end = newEnd
                    deficit -= gained
                }
            }
            return false
        }
        guard placedLength(pieces, transitions: transitions) > min(target * 1.08, most) else { return false }
        var excess = placedLength(pieces, transitions: transitions) - min(target * 1.03, most)
        var tried = Set<Int>()
        while excess > 0.05 {
            var pick: Int? = nil
            var longest = 0.0
            for i in pieces.indices where !tried.contains(i) && !pieces[i].locked {
                let out = pieces[i].outputDuration
                if out > shape.target, out > longest {
                    longest = out
                    pick = i
                }
            }
            guard let i = pick else { break }
            tried.insert(i)
            let speed = max(pieces[i].speed, 0.01)
            let out = pieces[i].outputDuration
            let cut = min(excess, out - max(shape.target, shape.minimum))
            guard cut > 0.05 else { continue }
            var newEnd = pieces[i].start + (out - cut) * speed
            if guardSpeech.isInsideSpeech(newEnd, clip: pieces[i].clipIndex) {
                let back = guardSpeech.retreatToSafe(newEnd, clip: pieces[i].clipIndex)
                guard (back - pieces[i].start) / speed >= shape.minimum else { continue }
                newEnd = back
            }
            let gained = (pieces[i].end - newEnd) / speed
            if gained > 0.01 {
                pieces[i].end = newEnd
                excess -= gained
            }
        }
        var removed = false
        while pieces.count > 2, placedLength(pieces, transitions: transitions) > min(target * 1.1, most) {
            // 話のクリップの切れ端(locked)は外さない(話のまとまりごとに、長さに合わせて選んである)
            var lowest: Int? = nil
            for i in 1..<(pieces.count - 1) where !pieces[i].locked {
                if let current = lowest, pieces[current].score <= pieces[i].score { continue }
                lowest = i
            }
            guard let low = lowest else { break }
            pieces.remove(at: low)
            removed = true
        }
        return removed
    }

    /// 各カット(トランジションの中央)が近いビートに乗るよう、区間の終わりを前後させる。
    /// onlyShortens: 延ばさない(手前のビートだけを見る)
    private static func alignToBeats(_ pieces: inout [Piece], transitions: [ClipTransition], beats: [Double], clips: [Clip],
                                     guardSpeech: SpeechGuard, onlyShortens: Bool = false) {
        guard pieces.count >= 2, !beats.isEmpty else { return }
        let sorted = beats.sorted()
        var cursor = 0.0
        for i in 0..<(pieces.count - 1) {
            let out = pieces[i].outputDuration
            // 話を消さないつなぎ方(keepsContent)は重ならないので、切れ目はクリップの終わり
            let overlap: Double = (i < transitions.count && transitions[i].isActive && !transitions[i].keepsContent)
                ? transitions[i].duration : 0
            // 話のクリップの切れ端は動かさない(位置だけ進める)
            if pieces[i].locked {
                cursor += out - min(overlap, out * 0.5)
                continue
            }
            let cutTime = cursor + out - overlap / 2
            let tolerance = min(0.5, out * 0.25)

            var nearest: Double? = nil
            var bestDistance = Double.greatestFiniteMagnitude
            for beat in sorted {
                if onlyShortens, beat > cutTime { break }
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
                // 並べ替えたあとは、同じクリップの切れ端が離れた位置にあることもある。
                // どの切れ端の中にも延ばさず、すぐ手前(ジャンプカットになる所)までも延ばさない
                let limit = extendLimit(for: i, in: pieces, clipEnd: clip.endTime)
                let newEnd = pieces[i].start + candidateOut * pieces[i].speed
                // ビートに合わせても、話の途中になる所では動かさない
                if candidateOut >= 0.8 && newEnd <= limit + 1e-6
                    && !guardSpeech.isInsideSpeech(newEnd, clip: pieces[i].clipIndex)
                    && !isWorseCut(newEnd, than: pieces[i].end, clip: clip) {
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

    /// BGM があるときの、話していない切れ端の音(周りの音)の大きさ(元の音量に掛ける)
    private static func clipAudioUnderMusic(for style: AutoEditStyle) -> Float {
        switch style {
        case .short, .vlog, .family: return 0.25
        case .documentary, .howto: return 0.3
        }
    }

    // MARK: - スタイルを素材から決める

    /// 人がスタイルを選んでいないときに、素材から決める:
    /// 縦の画面・縦のクリップが中心 → ショート、話している所が半分以上 → 解説・紹介、それ以外(話が少ない) → Vlog。
    /// ドキュメンタリーは選ばない(はっきり頼まれたときだけ)。
    /// 声の区間を使うので、先に HighlightAnalyzer.ensureVoiceRuns を済ませておく(済んでいなければ字幕だけで見る)
    static func inferStyle(snapshot: ProjectSnapshot) -> AutoEditStyle {
        let size = CompositionBuilder.renderSize(for: snapshot, purpose: .export)
        var portrait = 0.0
        var total = 0.0
        for clip in snapshot.clips {
            let out = clip.outputDuration
            total += out
            let display = clip.displaySize
            if display.height > display.width * 1.05 { portrait += out }
        }
        // 縦でも、長くて話が中心の素材(食レポ・トークなど)はショートのテンポ(1 カット 2.5 秒)にしない。
        // 前は縦というだけでショートにしていて、長い話が細かく刻まれていた
        if total >= 120, speechShare(snapshot: snapshot) >= 0.5 { return .howto }
        if size.width > 0, size.height > size.width * 1.05 { return .short }
        if total > 0, portrait / total > 0.6 { return .short }
        return speechShare(snapshot: snapshot) >= 0.5 ? .howto : .vlog
    }

    /// 素材のうち話している割合 0...1(声の区間と字幕の多い方)
    static func speechShare(snapshot: ProjectSnapshot) -> Double {
        var voiced = 0.0
        var footage = 0.0
        for clip in snapshot.clips where !clip.isStill && clip.trimmedDuration > 0.05 {
            footage += clip.trimmedDuration
            var covered = 0.0
            for run in HighlightAnalyzer.voiceRuns(for: clip.id) {
                let a = max(clip.startTime, run.lowerBound)
                let b = min(clip.endTime, run.upperBound)
                if b > a { covered += b - a }
            }
            voiced += min(covered, clip.trimmedDuration)
        }
        let voiceShare = footage > 0 ? voiced / footage : 0
        // 字幕が出ている時間(重なりはまとめる)
        let total = snapshot.totalDuration
        var captioned = 0.0
        var reach = -Double.greatestFiniteMagnitude
        for cue in snapshot.subtitles.sorted(by: { $0.start < $1.start }) {
            let a = max(cue.start, reach)
            if cue.end > a { captioned += cue.end - a }
            reach = max(reach, cue.end)
        }
        let captionShare = total > 0 ? captioned / total : 0
        return min(1, max(voiceShare, captionShare))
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

    /// 始まりに出すタイトル(できあがったあとに付けるとき)
    static func titleCard(_ title: String, settings: AutoEditSettings) -> TitleCard {
        var named = settings
        named.titleText = title
        return makeTitleCard(settings: named)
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

    // MARK: - モザイクの移し替え

    /// モザイク item を、残った区間ごとに分けて移す。重ねた素材の上のモザイクは、その素材と一緒に動かす
    private static func mosaicPieces(_ item: TextClip, snapshot: ProjectSnapshot, mapper: TimeMapper,
                                     overlayShifts: [UUID: Double]) -> [TextClip] {
        var result: [TextClip] = []
        /// V1 の映像に付いている時間(重ねた素材に付いている時間を除いていく)
        var onMain: [(start: Double, end: Double)] = [(item.start, item.end)]
        if item.mosaic?.coversOverlays ?? false {
            for overlay in snapshot.overlays {
                let from = max(item.start, overlay.start)
                let to = min(item.end, overlay.end)
                guard to - from > 0.01, MosaicRemap.lies(item, on: overlay, at: (from + to) / 2, snapshot: snapshot) else { continue }
                if let shift = overlayShifts[overlay.id] {
                    result.append(item.mosaicSlice(from: from, to: to, newStart: from + shift, newEnd: to + shift) { $0 + shift })
                }
                onMain = EditorProject.subtracting([(from, to)], from: onMain, minimumLength: 0.01)
            }
        }
        for range in onMain {
            for part in mapper.fragments(from: range.start, to: range.end) {
                result.append(item.mosaicSlice(from: part.oldStart, to: part.oldEnd,
                                               newStart: part.newStart, newEnd: part.newEnd, map: part.map))
            }
        }
        for i in result.indices where i > 0 { result[i].id = UUID() }
        return result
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
                    return (i, clip.shownSourceTime(atOutputOffset: local))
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
            let local = originals[located.index].showsReversed ? found.end - located.source : located.source - found.start
            return found.timelineStart + local / max(found.speed, 0.01)
        }

        /// 区間 [from, to] のうち、できあがりに残っている所を全部(残った切れ端ごとに 1 つ)。
        /// map は、その中の元の時刻 → 新しい時刻
        func fragments(from: Double, to: Double)
            -> [(oldStart: Double, oldEnd: Double, newStart: Double, newEnd: Double, map: (Double) -> Double)] {
            var result: [(oldStart: Double, oldEnd: Double, newStart: Double, newEnd: Double, map: (Double) -> Double)] = []
            for piece in pieces where piece.clipIndex < originals.count {
                let clip = originals[piece.clipIndex]
                let origin = originalStarts[piece.clipIndex]
                // 逆再生のクリップは、画面に出ている順(元素材の後ろから)で見る(モザイクが別の場面に付かないように)
                let shown = clip.shownOutputRange(from: piece.start, to: piece.end)
                let lower = origin + shown.start
                let upper = origin + shown.end
                let oldStart = max(from, lower)
                let oldEnd = min(to, upper)
                guard oldEnd - oldStart > 0.005 else { continue }
                let placedStart = piece.timelineStart
                let placedEnd = piece.timelineStart + piece.outputDuration
                let map: (Double) -> Double = { time in
                    let source = clip.shownSourceTime(atOutputOffset: time - origin)
                    let local = clip.showsReversed ? piece.end - source : source - piece.start
                    return min(max(placedStart + local / max(piece.speed, 0.01), placedStart), placedEnd)
                }
                let newStart = oldStart <= lower + 0.0005 ? placedStart : map(oldStart)
                let newEnd = oldEnd >= upper - 0.0005 ? placedEnd : map(oldEnd)
                guard newEnd - newStart > 0.001 else { continue }
                result.append((oldStart, oldEnd, newStart, newEnd, map))
            }
            return result
        }

        /// 区間の中で残った所だけをつないだ、元の時刻 → 新しい時刻(切った所の時刻は、次に残った所の頭になる)。
        /// 何も残らない・間にほかの場面が入るときは nil
        func squeezed(from: Double, to: Double) -> ((Double) -> Double)? {
            let parts = fragments(from: from, to: to).sorted { $0.oldStart < $1.oldStart }
            guard let first = parts.first, let last = parts.last else { return nil }
            for (a, b) in zip(parts, parts.dropFirst()) {
                guard b.newStart > a.newStart, b.newStart <= a.newEnd + 0.05 else { return nil }
            }
            return { time in
                if time <= first.oldStart { return first.newStart }
                for part in parts {
                    if time < part.oldStart { return part.newStart }
                    if time <= part.oldEnd { return part.map(time) }
                }
                return last.newEnd
            }
        }

        /// 区間 [start, end] の移し替え。片側だけ残るときは残った区間の端に合わせる
        func mapRange(start: Double, end: Double) -> (start: Double, end: Double)? {
            let length = max(0, end - start)
            let mappedStart = map(start)
            let mappedEnd = map(max(start, end - 0.001))
            if let s = mappedStart, let e = mappedEnd, e > s + 0.05 {
                // 始まりと終わりの間に、ほかの場面が入っていなければ、そのまま(入っていたら、下で片側だけにする)
                let kept = fragments(from: start, to: end).filter { !isReplay($0.newStart, $0.newEnd) }.reduce(0) { $0 + ($1.newEnd - $1.newStart) }
                if e - s <= kept + 0.1 { return (s, e) }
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

        /// ひと続きに残った所。first: スローの方を除いた長さ、firstEnd: スローの方を除いた終わり
        private struct Run {
            var start: Double
            var end: Double
            var oldStart: Double
            var first = 0.0
            var firstEnd = 0.0
        }

        /// 区間 [start, end] の文字や効果を出す所。残った所が、ほかの場面をはさんで分かれたら、いちばん長く続く所だけにする
        /// (前は、始まりが切られると丸ごと消え、並べ替えたときは、間に入ったほかの場面の上まで出ていた)。
        /// oldStart: その中でいちばん早い、元の時刻
        func place(start: Double, end: Double) -> (start: Double, end: Double, oldStart: Double)? {
            var runs: [Run] = []
            for part in fragments(from: start, to: end).sorted(by: { $0.newStart < $1.newStart }) {
                var run = Run(start: part.newStart, end: part.newEnd, oldStart: part.oldStart)
                if let last = runs.last, part.newStart <= last.end + 0.05 {
                    run = last
                    run.end = max(last.end, part.newEnd)
                    run.oldStart = min(last.oldStart, part.oldStart)
                    runs.removeLast()
                }
                if !isReplay(part.newStart, part.newEnd) {
                    run.first += part.newEnd - part.newStart
                    run.firstEnd = max(run.firstEnd, part.newEnd)
                }
                runs.append(run)
            }
            // 技に付けた文字は、はじめに見せる方に出す。すぐ後ろのスローまで続けて、元より長く出すことはしない
            let longest = runs.max { a, b in a.first != b.first ? a.first < b.first : a.end - a.start < b.end - b.start }
            return longest.map { run in
                let last = run.first > 0 ? min(run.end, max(run.firstEnd, run.start + end - start)) : run.end
                return (run.start, last, run.oldStart)
            }
        }

        /// できあがりのこの区間が、技をスローでもう一度見せる所か
        private func isReplay(_ start: Double, _ end: Double) -> Bool {
            pieces.contains { $0.role == .replay && start >= $0.timelineStart - 0.001 && end <= $0.timelineStart + $0.outputDuration + 0.001 }
        }
    }
}


// MARK: - 話している区間(この途中では切らない)

/// クリップごとの「話している区間」(元素材上の秒)。字幕の文(。!? や間で区切る)と、
/// HighlightAnalyzer が見つけた声の区間を合わせたもの。切れ目はこの区間の外にだけ置く。
/// 守り方は 2 段: 声と確かめられた音・0.6 秒以上続く音は、短い間をつないだ「ひと続きの話」として守る(intervals)。
/// 短くて声と決めきれなかった音(ピッという音・物音)は、1 つずつ、その途中で切らないことだけを守る(raw・soundExit)
struct SpeechGuard {
    /// クリップの番号 → ひとまとまりの発話の区間(前後に pad 秒の余白。元素材の秒)
    private var intervals: [Int: [ClosedRange<Double>]] = [:]
    /// クリップの番号 → 素材として使える範囲(startTime...endTime)
    private var bounds: [Int: ClosedRange<Double>] = [:]
    /// クリップの番号 → 話の中の切れ目(文の終わり・声の短い間。元素材の秒)。
    /// 長い話を 1 カットの上限で切るときに、ここを優先する(cappedEnd)
    private var breaks: [Int: [Double]] = [:]
    /// クリップの番号 → 余白を付ける前の、声かもしれない音の区間(元素材の秒。使える範囲の中だけ。
    /// 音の区間が無いクリップは字幕の文)。話のクリップを間だけで切るとき(TalkPlanner)に使う
    private var raw: [Int: [ClosedRange<Double>]] = [:]
    /// 字幕の文がかかっているクリップの番号
    private var captioned: Set<Int> = []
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
            // 声かもしれない音の全部(人が話しているクリップでは、声と決めきれなかった音も入る)。話のクリップを
            // 間だけで切るとき(TalkPlanner)と、音の途中で切らない最後の確認(soundExit)に使う
            let acoustic: [ClosedRange<Double>] = HighlightAnalyzer.protectedRuns(for: clip.id)
            // ひと続きの話としてつなぐのは、声と確かめられた音・0.6 秒以上続く音(と字幕の文)。短くて声と決めきれ
            // なかった音までつなぐと、ピッという音や物音が次の話までひと続きになり、1 カットが何十秒にもなっていた
            var list: [ClosedRange<Double>] = HighlightAnalyzer.utteranceRuns(for: clip.id)
            for sentence in sentences where sentence.end > placement.start && sentence.start < placement.end {
                let a = clip.sourceTime(atOutputOffset: max(0, sentence.start - placement.start))
                let b = clip.sourceTime(atOutputOffset: min(placement.end, sentence.end) - placement.start)
                if b > a {
                    list.append(a...b)
                    captioned.insert(index)
                }
            }
            byClip[index] = Self.merge(list, pad: pad)
            if clip.endTime > clip.startTime {
                bounds[index] = clip.startTime...clip.endTime
                // 間だけで切るとき(TalkPlanner)は、音で見つけた区間を使う。字幕の時刻は、前後の字幕とすき間なく
                // 続くことが多く、足すと間が無くなる。字幕があるのに音の分類で声と決めきれなかったクリップは、
                // 音のある所(45 秒より長く鳴り続ける所は除く)を話として扱う。どちらも無いときだけ字幕の文を使う
                var runs = acoustic
                if captioned.contains(index), !HighlightAnalyzer.hasLikelySpeech(for: clip.id) {
                    let sound = HighlightAnalyzer.soundRuns(for: clip.id).filter { $0.upperBound - $0.lowerBound <= 45 }
                    if !sound.isEmpty { runs = sound }
                }
                if runs.isEmpty { runs = list }
                raw[index] = TalkPlanner.normalized(runs, lower: clip.startTime, upper: clip.endTime)
            }
        }
        intervals = byClip

        // 話の中の切れ目: 字幕の文の終わり(句点など・次の字幕まで 0.35 秒以上の間)と、声の区間どうしの 0.25 秒以上の間
        var breakTimes: [Int: [Double]] = [:]
        for (ci, cue) in cues.enumerated() {
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let endsSentence = ["。", "!", "?", "！", "？", ".", "…"].contains { text.hasSuffix($0) }
            let nextStart = ci + 1 < cues.count ? cues[ci + 1].start : cue.end + 1
            guard endsSentence || nextStart - cue.end >= 0.35 else { continue }
            // 文の終わりと次の文の始まりの間(次がすぐなら、終わりの少し後)
            let point = min(cue.end + 0.1, (cue.end + max(nextStart, cue.end)) / 2)
            for (index, clip) in snapshot.clips.enumerated() where index < layout.count {
                let placement = layout[index]
                guard point > placement.start, point < placement.end else { continue }
                breakTimes[index, default: []].append(clip.sourceTime(atOutputOffset: point - placement.start))
            }
        }
        for (index, clip) in snapshot.clips.enumerated() {
            let runs = HighlightAnalyzer.protectedRuns(for: clip.id).sorted { $0.lowerBound < $1.lowerBound }
            guard runs.count >= 2 else { continue }
            for k in 1..<runs.count {
                let gapStart = runs[k - 1].upperBound
                let gapEnd = runs[k].lowerBound
                if gapEnd - gapStart >= 0.25 {
                    breakTimes[index, default: []].append((gapStart + gapEnd) / 2)
                }
            }
        }
        breaks = breakTimes.mapValues { $0.sorted() }
    }

    /// 区間 [start, end](元素材の秒)のうち、話している区間(余白を含む)の割合 0...1
    func speechCoverage(start: Double, end: Double, clip: Int) -> Double {
        guard end > start, let list = intervals[clip] else { return 0 }
        var covered = 0.0
        for range in list {
            let a = max(start, range.lowerBound)
            let b = min(end, range.upperBound)
            if b > a { covered += b - a }
        }
        return min(1, covered / (end - start))
    }

    /// 区間 [start, end](元素材の秒)のうち、声かもしれない音(余白なし。声と決めきれなかった音も入る)の割合 0...1
    func soundCoverage(start: Double, end: Double, clip: Int) -> Double {
        guard end > start, let list = raw[clip] else { return 0 }
        var covered = 0.0
        for range in list {
            let a = max(start, range.lowerBound)
            let b = min(end, range.upperBound)
            if b > a { covered += b - a }
        }
        return min(1, covered / (end - start))
    }

    /// 終わりを長さの上限(start + maxLength)に収める。上限が話の外ならそこで、話の途中なら上限の中で最後の
    /// 話の切れ目(文の終わり・声の間)で切る。切れ目が無ければ話が始まる前まで戻し、それも minLength より短く
    /// なるときは、上限を超えて次の切れ目(無ければその話の終わり)まで延ばす。話の途中では切らない
    /// (前は上限ちょうどで切っていて、言葉が欠けていた)。end が上限より手前ならそのまま
    func cappedEnd(start: Double, end: Double, clip: Int, maxLength: Double, minLength: Double) -> Double {
        let limit = start + max(0.1, maxLength)
        guard end > limit else { return end }
        if !isInsideSpeech(limit, clip: clip) { return limit }
        let lower = start + max(0, minLength)
        if let point = (breaks[clip] ?? []).last(where: { $0 > lower && $0 <= limit }) { return point }
        let back = retreatToSafe(limit, clip: clip)
        if back >= lower, back < limit { return back }
        // 切れ目の無い音が上限の 2 倍より長く続くとき(曲・人ごみなど。話なら息つぎがある)は、上限で切る
        let unit = unitEnd(limit, clip: clip)
        if unit - limit > max(0.1, maxLength) { return limit }
        return min(end, unit)
    }

    /// 声かもしれない音の区間(余白なし。元素材の秒。音の区間が無いクリップは字幕の文)
    func soundRuns(clip: Int) -> [ClosedRange<Double>] {
        raw[clip] ?? []
    }

    /// 字幕の文がかかっているクリップか
    func hasCaptions(clip: Int) -> Bool {
        captioned.contains(clip)
    }

    /// t が声かもしれない音の途中なら、その音の始まりの少し手前。途中でなければ t
    func soundStart(_ t: Double, clip: Int, margin: Double = 0.15) -> Double {
        guard let run = soundRun(containing: t, clip: clip) else { return t }
        return run.lowerBound - margin
    }

    /// t が声かもしれない音の途中なら、その音の終わりの少し後。途中でなければ t
    func soundEnd(_ t: Double, clip: Int, margin: Double = 0.15) -> Double {
        guard let run = soundRun(containing: t, clip: clip) else { return t }
        return run.upperBound + margin
    }

    private func soundRun(containing t: Double, clip: Int) -> ClosedRange<Double>? {
        raw[clip]?.first { t > $0.lowerBound + 0.02 && t < $0.upperBound - 0.02 }
    }

    /// t が声かもしれない音(1 つ)の途中なら、その音の終わりの少し後(次の音との間の真ん中は越えない)。
    /// 途中でなければ nil。短くて声と決めきれなかった音は、ひと続きの話にはつながないが、途中では切らない
    func soundExit(after t: Double, clip: Int, margin: Double = 0.15) -> Double? {
        guard let runs = raw[clip],
              let k = runs.firstIndex(where: { t > $0.lowerBound + 0.02 && t < $0.upperBound - 0.02 }) else { return nil }
        var edge = runs[k].upperBound + margin
        if k + 1 < runs.count { edge = min(edge, (runs[k].upperBound + runs[k + 1].lowerBound) / 2) }
        return max(edge, runs[k].upperBound)
    }

    /// t が声かもしれない音(1 つ)の途中なら、その音の始まりの少し手前(前の音との間の真ん中は越えない)。
    /// 途中でなければ nil
    func soundExit(before t: Double, clip: Int, margin: Double = 0.15) -> Double? {
        guard let runs = raw[clip],
              let k = runs.firstIndex(where: { t > $0.lowerBound + 0.02 && t < $0.upperBound - 0.02 }) else { return nil }
        var edge = runs[k].lowerBound - margin
        if k > 0 { edge = max(edge, (runs[k - 1].upperBound + runs[k].lowerBound) / 2) }
        return min(edge, runs[k].lowerBound)
    }

    /// t を含む「話のひと区切り」の終わり: t より後の最初の切れ目(文の終わり・声の間)か、その話の終わり。
    /// t が話の外ならそのまま
    func unitEnd(_ t: Double, clip: Int) -> Double {
        guard let range = interval(containing: t, clip: clip) else { return t }
        if isBreak(t, clip: clip) { return t }
        if let next = (breaks[clip] ?? []).first(where: { $0 > t && $0 < range.upperBound }) { return next }
        return range.upperBound
    }

    /// t を含む「話のひと区切り」の始まり: t より前の最後の切れ目か、その話の始まり。t が話の外ならそのまま
    func unitStart(_ t: Double, clip: Int) -> Double {
        guard let range = interval(containing: t, clip: clip) else { return t }
        if isBreak(t, clip: clip) { return t }
        if let previous = (breaks[clip] ?? []).last(where: { $0 < t && $0 > range.lowerBound }) { return previous }
        return range.lowerBound
    }

    /// t が話の中の切れ目(文の終わり・声の間)の上か
    func isBreak(_ t: Double, clip: Int) -> Bool {
        (breaks[clip] ?? []).contains { abs($0 - t) < 0.03 }
    }

    /// a と b(a < b)が同じひと続きの話の中にあるか(間に話の外をはさまない)
    func sameUtterance(_ a: Double, _ b: Double, clip: Int) -> Bool {
        guard let list = intervals[clip] else { return false }
        return list.contains { a >= $0.lowerBound - 0.01 && b <= $0.upperBound + 0.01
            && a < $0.upperBound - 0.01 && b > $0.lowerBound + 0.01 }
    }

    /// t より後で最初に話が始まる所(t が話の途中なら t)。もう話が無ければ nil
    func nextSpeechStart(after t: Double, clip: Int) -> Double? {
        if isInsideSpeech(t, clip: clip) { return t }
        return (intervals[clip] ?? []).map { $0.lowerBound }.filter { $0 >= t - 0.01 }.min()
    }

    /// 検査用: 話の区間・切れ目・声かもしれない音の区間を直接渡して作る
    init(testIntervals: [Int: [ClosedRange<Double>]], bounds: [Int: ClosedRange<Double>], breaks: [Int: [Double]] = [:],
         sounds: [Int: [ClosedRange<Double>]] = [:]) {
        self.intervals = testIntervals
        self.bounds = bounds
        self.breaks = breaks.mapValues { $0.sorted() }
        self.raw = sounds.mapValues { list in list.sorted { $0.lowerBound < $1.lowerBound } }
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

    /// 選んだ所の終わり(大きく動かさない版): 話の途中なら、その話の終わりまで延ばす。延ばす長さが reach 秒を
    /// 超えるときは、すぐ後の切れ目(文の終わり・声の間)まで。切れ目も far 秒より先なら動かさない
    /// (曲や物音が長く続いている所。話なら、そこまでに息つぎがある)
    func nearEnd(_ t: Double, clip: Int, upper: Double, reach: Double = 3, far: Double = 12) -> Double {
        let full = safeEnd(t, clip: clip, upper: upper)
        if full >= t, full - t <= reach { return full }
        let unit = min(upper, unitEnd(t, clip: clip))
        if unit >= t, unit - t <= far { return unit }
        return t
    }

    /// 選んだ所の始まり(大きく動かさない版): 話の途中なら、その話の始まりまで戻す。戻す長さが reach 秒を
    /// 超えるときは、すぐ前の切れ目まで。切れ目も far 秒より前なら動かさない
    func nearStart(_ t: Double, clip: Int, lower: Double, reach: Double = 3, far: Double = 12) -> Double {
        let full = safeStart(t, clip: clip, lower: lower)
        if full <= t, t - full <= reach { return full }
        let unit = max(lower, unitStart(t, clip: clip))
        if unit <= t, t - unit <= far { return unit }
        return t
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
