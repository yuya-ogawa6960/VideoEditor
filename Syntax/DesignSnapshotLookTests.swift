import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import XCTest
@testable import VideoEditor

/// アプリの見た目(AppSkin)の見本画像。画面の部品をまとめて描き、読めない文字や、合わない色が残っていないかを目で見る。
/// 環境変数 AUTO_EDIT_LOOK で見た目を選ぶ(無ければ標準の見た目)。testLooks と testFullScreenLooks は、標準の回に全部の見た目を描く
extension DesignSnapshotTests {
    /// 主な画面を描く見た目。標準の回だけ全部(ほかの回でも全部描くと、同じ絵を何度も作ることになる)
    private static var drawnLooks: [AppSkin] { look == .standard ? AppSkin.allCases : [look] }

    // MARK: 見た目ごとの主な画面

    @MainActor
    func testLooks() throws {
        let meta = try makeSample()
        // 一覧がスクロールできる数にする
        let others = (1...9).map { ProjectLibrary.shared.create(name: "サンプル \($0)", mediaMode: .appCopy) }
        defer { ([meta] + others).forEach { ProjectLibrary.shared.delete(id: $0.id) } }
        // 名前の番号(初めからその見た目で開いた絵・開いたまま変えた絵)、待つ秒、スクロール、画面。
        // same: 開いたまま変えても、同じ絵になるはず(編集画面は、映像の出る早さで変わるので確かめない)。title: 絵の中で読めるはずの題名
        typealias Screen = (first: String, switched: String, wait: TimeInterval, scrolled: CGFloat, same: Bool, title: String?, make: () -> AnyView)
        let home = { AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in }).vmSkinRoot()) }
        let settings = { AnyView(NavigationStack { AppSettingsView() }.vmSkinRoot()) }
        let screens: [Screen] = [
            ("1-home", "6-switched-home", 1.5, 0, true, Self.homeTitle, home),
            // スクロールしたときの題名
            ("5-scrolled", "9-switched-scrolled", 1.5, 90, true, Self.homeTitle, home),
            ("3-settings", "7-switched-settings", 1, 0, true, nil, settings),
            ("10-settings-end", "11-switched-settings-end", 1, .infinity, true, nil, settings),
            // 一覧の「その他」から開くシート(起動して最初のシートは、止まるまでに時間がかかる)
            ("12-sheet", "13-switched-sheet", 3.5, 0, true, nil, { AnyView(LookSheetSample().vmSkinRoot()) }),
            ("2-editor", "8-switched-editor", 2.5, 0, false, nil,
             { AnyView(ContentView(projectID: meta.id, onClose: { _ in }).vmSkinRoot()) }),
        ]
        // 画面を開いたまま変えたとき。後ろの 2 つは、変えてから元に戻す。
        // どの見た目の絵を描く回でも同じ結果になるので、標準の回だけで確かめる
        let ways: [(from: AppSkin, through: [AppSkin])] = Self.look != .standard ? [] :
            [(.standard, [.cute]), (.cute, [.cool]), (.cool, [.standard]), (.standard, [.cute, .standard]), (.cute, [.standard, .cute])]
        for screen in screens {
            var opened: [AppSkin: SmallPicture] = [:]
            for look in Self.drawnLooks {
                opened[look] = try render(name: "look-\(look.rawValue)-\(screen.first).png", wait: screen.wait, scrolled: screen.scrolled,
                                          look: look, title: screen.title, view: screen.make)
            }
            for way in ways {
                let look = way.through.last ?? way.from
                let isBack = look == way.from
                if isBack && !screen.same { continue }
                let picture = try render(name: "look-\(look.rawValue)-\(screen.switched)\(isBack ? "-back" : "").png", wait: screen.wait,
                                         scrolled: screen.scrolled, look: way.from, switchedTo: way.through, title: screen.title, view: screen.make)
                guard screen.same, let first = opened[look] else { continue }
                let gap = Self.difference(screen.scrolled == .infinity ? picture.nudged : [picture], first)
                XCTAssertLessThan(gap, Self.sameLimit,
                                  "\(screen.switched): \(way.from.rawValue) から \(look.rawValue) に変えた画面が、初めからの絵と違う")
            }
        }
        // 大きな題名が、上のアイコンの下に入っていく途中。まだ下に出ている分は見える
        for look in Self.drawnLooks {
            try render(name: "look-\(look.rawValue)-14-half.png", wait: 1.5, scrolled: 16, look: look, title: Self.homeTitle, view: home)
        }
        // 素材をまだ入れていない編集画面(ロボットと大きなボタン)
        let empty = ProjectLibrary.shared.create(mediaMode: .appCopy)
        defer { ProjectLibrary.shared.delete(id: empty.id) }
        for look in Self.drawnLooks {
            try render(name: "look-\(look.rawValue)-4-empty.png", wait: 1.5, look: look) {
                AnyView(ContentView(projectID: empty.id, onClose: { _ in }).vmSkinRoot())
            }
        }
    }

    /// プロジェクト一覧の題名
    private static var homeTitle: String { String(localized: "プロジェクト") }

    /// 同じはずの 2 枚の絵で、違ってよい割合(題名の 1 文字が違う色でも、これより大きい)
    private static var sameLimit: Double { 0.0002 }

    /// 一覧 → 設定(または「その他」のシート) → 見た目を変える → 一覧に戻る、の流れ。初めからその見た目で開いた絵と同じになるはず
    @MainActor
    func testLookChangedInSettings() throws {
        try XCTSkipUnless(Self.look == .standard, "標準の回だけで確かめる")
        func run(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        for (from, to) in [(AppSkin.standard, AppSkin.cute), (.cute, .standard), (.standard, .cool)] {
            /// change: 開いた画面で to に変える。back: 一覧に戻る。sheet: 設定ではなく、シートで変える
            func picture(_ name: String, look: AppSkin, change: Bool, back: Bool, sheet: Bool) throws -> SmallPicture {
                let route = LookRoute()
                return try render(name: "route-\(from.rawValue)-\(to.rawValue)-\(name).png", wait: 1.5, look: look, act: {
                    if sheet { route.showsSheet = true } else { route.path = [1] }
                    run(1)
                    if change { SkinChrome.change(to: to) }
                    run(1)
                    if back {
                        route.path = []
                        route.showsSheet = false
                    }
                    run(1.2)
                }, title: back ? Self.homeTitle : nil) { AnyView(LookRouteSample(route: route).vmSkinRoot()) }
            }
            for (screen, back, sheet) in [("settings", false, false), ("home", true, false), ("sheet-closed", true, true)] {
                let share = Self.difference(try picture(screen + "-first", look: to, change: false, back: back, sheet: sheet),
                                            try picture(screen + "-changed", look: from, change: true, back: back, sheet: sheet))
                XCTAssertLessThan(share, Self.sameLimit, "\(screen): \(from.rawValue) から \(to.rawValue) に変えた画面が、初めからの絵と違う")
            }
        }
    }

    /// 端末の画面いっぱいに描く(上の testLooks は、どの端末でも 393 × 852pt の窓)。iPhone Duo では、開いた広い画面も描く
    @MainActor
    func testFullScreenLooks() throws {
        guard let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.screen.bounds.size else {
            throw XCTSkip("画面が無い")
        }
        // 使い方の吹き出しは出さない(testLooks に写る)
        let hint = "timeline.reorderTrimHintShown"
        let shown = UserDefaults.standard.object(forKey: hint)
        UserDefaults.standard.set(true, forKey: hint)
        defer { UserDefaults.standard.set(shown, forKey: hint) }
        let library = ProjectLibrary.shared
        let pictures = SampleProject.prepareImages(in: MediaStore.mediaDirectory) ?? []
        var made: [UUID] = []
        defer { made.forEach { library.delete(id: $0) } }
        // 表紙のある作品を並べる(先頭が編集画面で開く作品)
        for (name, picture, seconds) in [("夜のきらきら", 3, 34.0), ("夕方のさんぽ", 2, 61.0), ("カフェでひと息", 1, 28.0), ("朝のルーティン", 0, 12.0)] {
            let id = try makeSample().id
            made.append(id)
            library.rename(id: id, to: name)
            library.touch(id: id, duration: seconds, clipCount: 4)
            if pictures.indices.contains(picture), let image = UIImage(contentsOfFile: pictures[picture].path) {
                ProjectStore.saveThumbnail(image, projectID: id)
            }
        }
        library.noteThumbnailChanged()
        let sample = try XCTUnwrap(made.last)

        let isDuo = (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").contains("Duo")
        for look in Self.drawnLooks {
            try render(name: "full-\(look.rawValue)-1-home.png", wait: 2, size: screen, look: look, title: Self.homeTitle) {
                AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in }).vmSkinRoot())
            }
            try render(name: "full-\(look.rawValue)-2-editor.png", wait: 2.5, size: screen, look: look) {
                AnyView(ContentView(projectID: sample, onClose: { _ in }).vmSkinRoot())
            }
            try render(name: "full-\(look.rawValue)-3-settings.png", size: screen, look: look) {
                AnyView(NavigationStack { AppSettingsView() }.vmSkinRoot())
            }
            guard isDuo else { continue }
            let wide = CGSize(width: 904, height: 640)
            let home = try render(name: "open-\(look.rawValue)-1-home.png", wait: 2, size: wide, scale: 2, ignoresSafeArea: true, look: look,
                                  opened: true) {
                AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in }).vmSkinRoot())
            }
            if look != .standard, Self.look == .standard {
                let switched = try render(name: "open-\(look.rawValue)-3-switched-home.png", wait: 2, size: wide, scale: 2, ignoresSafeArea: true,
                                          look: .standard, switchedTo: [look], opened: true) {
                    AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in }).vmSkinRoot())
                }
                XCTAssertLessThan(Self.difference(home, switched), Self.sameLimit, "開いた iPhone Duo で \(look.rawValue) に変えた一覧が、初めからの絵と違う")
            }
            try render(name: "open-\(look.rawValue)-2-editor.png", wait: 2.5, size: wide, scale: 2, ignoresSafeArea: true, look: look, opened: true) {
                AnyView(ContentView(projectID: sample, onClose: { _ in }).vmSkinRoot())
            }
        }
    }

    // MARK: 編集画面の部品

    /// 段が全部そろったタイムラインと、下のツールバー。選んでいるもの(無し・クリップ・字幕・文字・音声・重ね)ごと
    @MainActor
    func testTimelineGallery() throws {
        // 使い方の吹き出しが段に重なるので、ここでは出さない(吹き出しは look-…-2-editor に写る)
        let hint = "timeline.reorderTrimHintShown"
        let hintWasShown = UserDefaults.standard.bool(forKey: hint)
        UserDefaults.standard.set(true, forKey: hint)
        defer { UserDefaults.standard.set(hintWasShown, forKey: hint) }
        let (project, player) = try fullSample()
        let picks: [EditorSelection?] = [nil, .clip(project.clips[0].id), .subtitle(project.subtitles[0].id),
                                         .text(project.textClips[0].id), .narration(project.narration[0].id), .overlay(project.overlays[0].id)]
        try gallery("10-timeline.png", columns: 3, cell: CGSize(width: 393, height: 760), picks.map { pick in
            let state = TimelineState()
            state.pacing = PacingSample.segments
            return AnyView(TimelineSample(project: project, player: player, state: state, selection: pick))
        })
    }

    @MainActor
    func testClipPanelGallery() throws {
        let (project, player) = try fullSample()
        let clip = project.clips[0]
        let sound = try XCTUnwrap(project.audio.bgmURL)
        var basics = PanelList()
        basics.add("速度", Held(clip) { EditorSpeedPanel(project: project, clip: $0) })
        basics.add("音量", Held(clip) { EditorVolumePanel(project: project, clip: $0) })
        basics.add("フィルター", Held(clip) { EditorFilterPanel(project: project, clip: $0, player: player) })
        basics.add("色の調整", Held(clip) { EditorColorAdjustPanel(clip: $0) })
        basics.add("切り替え", Held(clip) { EditorTransitionPanel(project: project, clip: $0, player: player) })
        basics.add("動き", Held(clip) { EditorClipAnimationPanel(clip: $0, project: project, player: player) })
        basics.add("速度の変化", Held(clip) { EditorSpeedCurvePanel(project: project, clip: $0) })
        basics.add("位置と大きさ", Held(clip) { EditorGeometryPanel(clip: $0, canvasAspect: 9.0 / 16) })
        basics.add("キーフレーム", Held(clip) { EditorClipKeyframePanel(project: project, player: player, clip: $0) })
        try panels("11-clip-panels-a.png", basics)
        var looks = PanelList()
        looks.add("HSL", Held(clip) { EditorHSLPanel(clip: $0) })
        looks.add("LUT", Held(clip) { EditorLUTPanel(clip: $0) })
        looks.add("色合わせ", Held(clip) { EditorColorMatchPanel(project: project, clip: $0) })
        looks.add("使う所", Held(clip) { EditorSlipPanel(project: project, clip: $0, player: player) })
        looks.add("レタッチ", Held(clip) { EditorRetouchPanel(clip: $0, player: player) })
        looks.add("マスク", Held(clip) { EditorClipMaskPanel(clip: $0) })
        looks.add("人物の光", Held(clip) { EditorSubjectFlashPanel(clip: $0, project: project, player: player) })
        looks.add("背景を消す", Held(clip) { EditorClipBackgroundRemovalPanel(clip: $0, project: project, player: player) })
        looks.add("音の効果", Held(AudioEffects()) { EditorAudioEffectsPanel(url: sound, itemID: UUID(), name: "声", effects: $0, project: project) })
        try panels("11-clip-panels-b.png", looks)
    }

    @MainActor
    func testTextPanelGallery() throws {
        let (project, player) = try fullSample()
        let history = EditorHistory()
        let analysis = EditorAnalysisRunner()
        let text = project.textClips[0]
        var strokes = [DrawingStroke(points: [NormalizedPoint(x: 0.2, y: 0.3), NormalizedPoint(x: 0.7, y: 0.6)])]
        strokes[0].colorHex = "#FFD60A"
        let still = KeyframeInterpolator.Value(center: .center, scale: 1, rotation: 0, opacity: 1)
        let state = TimelineState()
        state.pacing = PacingSample.segments
        var words = PanelList()
        words.add("字幕の文字", Held(project.subtitles[0]) { EditorTextEditPanel(cue: $0, canStepBack: true, canStepForward: true, onStep: { _ in }) })
        words.add("文字の位置", Held(text) { EditorTextPlacementPanel(text: $0, player: player, project: project) })
        words.add("文字のキーフレーム", Held([Keyframe(time: 0.4), Keyframe(time: 1.2)]) {
            EditorKeyframePanel(player: player, start: 0, duration: 3, currentValue: still, keyframes: $0)
        })
        words.add("手書き", Held(strokes) { EditorDrawingToolsPanel(strokes: $0, colorHex: .constant("#FFD60A"), width: .constant(0.012), onFinish: {}, onCancel: {}) })
        words.add("透かし", EditorWatermarkPanel(project: project))
        words.add("読み上げ", EditorTextToSpeechPanel(project: project, player: player, history: history, onAdded: { _ in }))
        words.add("パーツ", EditorFormatKitPanel(project: project, player: player, history: history, selectedClipID: project.clips[0].id))
        words.add("ドキュメンタリー", EditorDocumentaryPanel(project: project, player: player))
        words.add("名前テロップ", Held(project.lowerThirds[0]) {
            EditorLowerThirdPanel(project: project, player: player, item: $0, onSelect: { _ in }, onDelete: { _ in })
        })
        try panels("12-text-panels-a.png", words)
        var others = PanelList()
        others.add("色の画面", EditorColorScreenPanel(onAdd: { _, _ in }))
        others.add("比率", EditorAspectPanel(project: project))
        others.add("ナレーション", EditorNarrationRecordPanel(project: project, player: player, history: history, onRecorded: { _ in }))
        others.add("テンポ", EditorPacingPanel(timeline: state, player: player, onRerun: {}, onFix: { _ in }))
        others.add("画面の効果", Held(project.videoEffects[0]) { EditorVideoEffectPanel(effect: $0, totalDuration: 12, player: player) })
        others.add("スタンプ", EditorStickerPanel(onPick: { _ in }, onPickVector: { _ in }))
        others.add("重ねる場所", Held(project.overlays[0]) { EditorOverlayPlacementPanel(project: project, overlay: $0, history: history) })
        others.add("型で編集", EditorAutoEditTemplatePanel(project: project, player: player, history: history, analysis: analysis, onApplied: {}))
        others.add("吹き替え", EditorDubbingPanel(project: project, player: player, history: history, analysis: analysis))
        try panels("12-text-panels-b.png", others)
        let cue = project.subtitles[0]
        try gallery("13-small-parts.png", columns: 3, cell: CGSize(width: 393, height: 420), [
            AnyView(VStack(spacing: 14) {
                EditorTransportRow(player: player, canUndo: true, canRedo: false, onUndo: {}, onRedo: {}).frame(height: 44)
                EditorScrubBar(player: player, highlight: 2...4, canUndo: true, undoLabel: "元に戻す", onUndo: {}).frame(height: 44)
                CaptionTimingBar(cue: cue, previousEnd: nil, nextStart: cue.end + 0.5, totalDuration: 12, playheadTime: cue.start + 0.4,
                                 onChange: { _, _ in }, onPlay: {})
                ExportProgressBanner()
            }.padding(.horizontal, 16)),
            AnyView(VStack(spacing: 14) {
                EditorToastView(toast: EditorToast("クリップを分けました", canUndo: true), onUndo: {})
                EditorToastView(toast: EditorToast("ここでは分けられません", style: .warning), onUndo: {})
                EditorToastView(toast: EditorToast("再生位置を動かしてください", style: .info), onUndo: {})
                EditorModeBadge(title: "クリップを編集中")
                MediaDropHighlight(title: "ここに落とす").frame(height: 90)
            }.padding(.horizontal, 16)),
            AnyView(AIWorkingCard(title: "見どころを探しています", fraction: 0.42, detail: "3 / 8 本目", note: BackgroundWorkNote.analysis,
                                  noteIcon: BackgroundWorkNote.analysisIcon, inlineAd: false, onCancel: {})),
        ])
    }

    // MARK: 設定・プラン・そのほかの画面

    @MainActor
    func testScreenGallery() throws {
        let (project, player) = try fullSample()
        let history = EditorHistory()
        let meta = try makeSample()
        defer { ProjectLibrary.shared.delete(id: meta.id) }
        let cell = CGSize(width: 393, height: 852)
        try gallery("20-screens-home.png", columns: 3, cell: cell, [
            AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in })),
            AnyView(NavigationStack { AppSettingsView() }),
            AnyView(NewProjectAspectSheet(selected: .constant(.portrait9x16), mediaMode: .appCopy, onChangeMediaMode: { _ in }, onPick: { _, _ in })
                .background(VM.Palette.background)),
        ])
        try gallery("21-screens-plan.png", columns: 3, cell: cell, [
            AnyView(PlanPaywallView()),
            AnyView(AccountPointsSheet()),
            AnyView(TranscriptionSettingsSheet()),
        ])
        try gallery("22-screens-look.png", columns: 3, cell: cell, [
            AnyView(CompareView(project: project, player: player)),
            AnyView(CoverMakerView(project: project)),
            AnyView(NavigationStack { SponsorCheckView(project: project, history: history) }),
        ])
        try gallery("23-screens-tools.png", columns: 3, cell: cell, [
            AnyView(EditorToolSearchSheet(contextEntries: [], contextTitle: "", rootEntries: EditorToolSearchIndex.flatten(
                TimelineSample.tools, isRoot: true, contextTitle: "全体の編集"), onPick: { _ in })),
            AnyView(CaptionSplitSheet(cue: project.subtitles[0], playheadTime: 0.6, onSplit: { _, _ in })),
            AnyView(SlideshowSheetView(images: project.clips.compactMap(\.stillImageURL), project: project, player: player, history: history,
                                       onApplied: { _ in })),
        ])
        try gallery("24-screens-write.png", columns: 3, cell: cell, [
            AnyView(ScriptWriterSheetView(project: project, player: player, history: history, projectID: meta.id, onNarrationAdded: { _ in })),
            AnyView(ScopeSheetView(player: player, clip: project.clips[0])),
            AnyView(VideoPatternSaveSheet(snapshot: project.snapshot(), source: .export, onSaved: { _ in })),
        ])
        try gallery("25-screens-lists.png", columns: 3, cell: cell, [
            AnyView(NavigationStack { ExportFilesView() }),
            AnyView(NavigationStack { ReadingListView() }),
            AnyView(NavigationStack { VideoPatternListView() }),
        ])
        try gallery("26-screens-work.png", columns: 3, cell: cell, [
            AnyView(TranscriptionWorkingOverlay(project: project, fraction: 0.4, status: "2 / 5 本目", onCancel: {})
                .background(VM.Palette.background)),
            AnyView(AudioSettingsView(project: project)),
            AnyView(TeleprompterScriptSheet()),
        ])
        try gallery("28-screens-more.png", columns: 3, cell: cell, [
            AnyView(VideoPatternHomeSheet(onChoose: { _ in })),
            AnyView(VM2SoundManager(data: .constant(Data()), selected: .constant(nil))),
            AnyView(GooglePhotosImportView(onPicked: { _ in })),
            AnyView(PacePreview(snapshot: project.snapshot(), only: nil, apply: { _ in })),
            AnyView(JobDeliverySheet(id: meta.id, source: project.snapshot(), url: URL(fileURLWithPath: "/tmp/sample.mp4"))),
            // iPhone Duo では、右に時計などの列がある
            AnyView(NavigationStack { VideoPatternListView() }.padding(.trailing, 84)),
        ])
        // 選ぶ所。大きな文字の設定では縦に並ぶ
        try gallery("27-look-picker.png", columns: 3, cell: cell, [
            AnyView(AppSkinSheet().background(VM.Palette.background)),
            AnyView(AppSkinSheet().background(VM.Palette.background).environment(\.dynamicTypeSize, .accessibility2)),
            AnyView(NavigationStack { AppSettingsView() }.environment(\.dynamicTypeSize, .accessibility2)),
        ])
    }

    /// たまにしか出ないお知らせ(使わない言葉・直した所・長さの上限・型で作る帯)と、画面を覆う進み具合
    @MainActor
    func testNoticeGallery() throws {
        let (project, player) = try fullSample()
        let (long, _) = try loadedSample()
        for i in long.clips.indices { long.clips[i].endTime = long.clips[i].startTime + 200 }
        let pattern = VideoPattern(source: project.snapshot(), name: "夏の旅")
        let words = ["最安", "絶対", "必ず", "日本一"].enumerated().map { JobWordWatch.Hit(word: $1, time: Double($0) * 4 + 1.5) }
        let spots = [RevisionSpots.Spot(id: 0, time: 1, label: "字幕を直しました"), RevisionSpots.Spot(id: 1, time: 4, label: "文字を直しました")]
        try gallery("29-notices.png", columns: 4, cell: CGSize(width: 393, height: 420), [
            AnyView(JobWordBanner(hits: .constant(words), onSeek: { _ in })),
            AnyView(RevisionSpotsBanner(spots: .constant(spots), player: player)),
            AnyView(VStack(spacing: 14) {
                PlanLengthNotice(project: long, onFirstExceed: { _ in }, onFit: { _ in })
                VideoPatternStartBar(pattern: pattern, enabled: true, onStart: {}, onCancel: {})
                VideoPatternStartBar(pattern: pattern, enabled: false, onStart: {}, onCancel: {})
                HStack(spacing: 14) { TimelineMultiSelectBadge(isOn: true); TimelineMultiSelectBadge(isOn: false); TimelineTimeBubble(time: 3.4) }
            }),
            AnyView(AudioToolProgressOverlay(progress: AudioToolProgress(title: "無音を検出中", done: 2, total: 8), onCancel: {})),
        ])
    }

    /// 「音をきれいに」: 選ぶ前・声・歌や演奏・まわりの音と、声の変化などもある「音声効果」
    @MainActor
    func testSoundCleanGallery() throws {
        let (project, _) = try fullSample()
        let sound = try toneFile()
        func panel(_ cleanup: SoundCleanup?, part: EditorAudioEffectsPanel.Part = .clean) -> AnyView {
            var effects = AudioEffects()
            effects.clean(cleanup)
            let panel: EditorPanel = part == .clean ? .soundClean(UUID()) : .audioEffects(UUID())
            return AnyView(EditorPanelContainer(title: panel.title + " – " + String(localized: "クリップ\(1)"), height: panel.height, onCancel: {}, onClose: {}, onCompare: { _ in }) {
                Held(effects) { EditorAudioEffectsPanel(part: part, url: sound, itemID: UUID(), name: "", effects: $0, project: project) }
            }
            .tint(VM.Palette.accent)
            .frame(maxHeight: .infinity, alignment: .bottom))
        }
        try gallery("31-sound-clean.png", columns: 5, cell: CGSize(width: 393, height: 340), [
            panel(nil), panel(SoundCleanup(.voice)), panel(SoundCleanup(.music)), panel(SoundCleanup(.scene)), panel(SoundCleanup(.music), part: .all),
        ])
    }

    /// 「用意された曲」の行(使用中・追加済み・使う・ダウンロード)を、ふつうの幅と iPhone Duo の幅で
    @MainActor
    func testMusicRows() throws {
        let store = BGMTrackStore.shared
        func reload() {
            let done = expectation(description: "曲の一覧")
            Task {
                await store.loadCatalog()
                done.fulfill()
            }
            wait(for: [done], timeout: 60)
        }
        reload()
        let saved = Array(store.tracks.prefix(3))
        guard saved.count == 3 else { throw XCTSkip("曲の一覧を読めなかった") }
        // 初めの 3 曲は、ダウンロードしてあることにする
        let files = saved.map { store.localURL($0) }.filter { !FileManager.default.fileExists(atPath: $0.path) }
        defer {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            reload()
        }
        for file in files { try Data([0]).write(to: file) }
        reload()
        let project = EditorProject()
        project.audio.bgmName = saved[0].name
        var added = NarrationClip(url: store.localURL(saved[1]), name: saved[1].name, start: 0, duration: 3)
        added.isMusic = true
        project.narration = [added]
        let player = BGMPreviewPlayer()
        try gallery("30-music-rows.png", columns: 2, cell: CGSize(width: 393, height: 560), [
            AnyView(VMList { BGMLibrarySection(project: project, player: player) }),
            // iPhone Duo では、右に時計などの列がある
            AnyView(VMList { BGMLibrarySection(project: project, player: player) }.padding(.trailing, 84)),
        ])
    }

    // MARK: 並べて描く

    /// 部品を cell の大きさで columns 列に並べて 1 枚に描く。
    /// 部品を作るときに読む色(.tint など)もあるので、見た目を決めてから makeViews を呼ぶ
    @MainActor
    private func gallery(_ name: String, columns: Int, cell: CGSize, _ makeViews: @autoclosure () -> [AnyView]) throws {
        AppSkinStore.shared.choose(Self.look)
        defer { AppSkinStore.shared.choose(.standard) }
        let views = makeViews()
        let rows = (views.count + columns - 1) / columns
        let size = CGSize(width: CGFloat(columns) * (cell.width + 12) + 12, height: CGFloat(rows) * (cell.height + 12) + 12)
        try render(name: name, wait: 2, size: size, scale: 2, ignoresSafeArea: true) {
            AnyView(VStack(spacing: 12) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(0..<columns, id: \.self) { column in
                            let index = row * columns + column
                            Group {
                                if index < views.count { views[index] } else { Color.clear }
                            }
                            .frame(width: cell.width, height: cell.height)
                            .background(VM.Palette.background)
                            .clipped()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.45))
            .ignoresSafeArea()
            .vmSkinRoot())
        }
    }

    /// 編集画面の下から出るパネルを 9 枚ずつ並べる
    @MainActor
    private func panels(_ name: String, _ list: PanelList) throws {
        try gallery(name, columns: 3, cell: CGSize(width: 393, height: 460), list.items.map { item in
            AnyView(EditorPanelContainer(title: item.title, height: 452, onCancel: {}, onClose: {}) { item.content }
                .tint(VM.Palette.accent)
                .frame(maxHeight: .infinity, alignment: .bottom))
        })
    }

    // MARK: 見本の作品

    /// 段が全部そろった作品(字幕・文字・名前テロップ・重ね・ナレーション・BGM・手書き・画面の効果・目印)
    @MainActor
    private func fullSample() throws -> (EditorProject, PlayerController) {
        let (project, player) = try loadedSample()
        let sound = try toneFile()
        let still = try XCTUnwrap(project.clips[1].stillImageURL)
        project.overlays = [
            OverlayClip(url: still, isImage: true, name: "写真", naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                        sourceDuration: 3, start: 0.8, duration: 2.2),
        ]
        project.narration = [NarrationClip(url: sound, name: "ナレーション", start: 0.3, duration: 2.4),
                             NarrationClip(url: sound, name: "効果音", start: 3, duration: 0.8, track: 2)]
        project.audio.bgmURL = sound
        project.audio.bgmName = "おだやかな曲"
        project.lowerThirds = [LowerThird(start: 0.4, duration: 2, primary: "青空珈琲", secondary: "店長")]
        project.drawings = [DrawingClip(start: 1.4, duration: 1.5, strokes: [DrawingStroke(points: [.center, NormalizedPoint(x: 0.7, y: 0.6)])])]
        project.videoEffects = [VideoEffectClip(type: .sparkles, start: 0.5, duration: 2)]
        project.markers = [TimelineMarker(time: 1, name: "ここ"), TimelineMarker(time: 2, kind: .beat), TimelineMarker(time: 2.6, kind: .chapter)]
        return (project, player)
    }

    /// 波形の出る音(だんだん大きくなる、12 秒)
    private func toneFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("look-tone.caf")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let frames = 22_050 * 12
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<frames {
            let t = Double(i) / 22_050
            samples[i] = Float(sin(t * 2 * .pi * 220) * (0.15 + 0.5 * abs(sin(t * 1.7))))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }
}

/// 1 枚に並べるパネル(題名と中身)
private struct PanelList {
    private(set) var items: [(title: String, content: AnyView)] = []

    mutating func add<Panel: View>(_ title: String, _ panel: Panel) {
        items.append((title: title, content: AnyView(panel)))
    }
}

/// 中だるみチェックの結果(緑・黄・赤が 1 つずつ)
private enum PacingSample {
    static var segments: [PacingSegment] {
        [PacingLevel.good, .loose, .dull].enumerated().map { index, level in
            PacingSegment(start: Double(index), end: Double(index) + 1, level: level, reasons: ["同じ画が続いています"], suggestions: ["短くする"])
        }
    }
}

/// 書き替えられる見本の値で部品を開いたもの
private struct Held<Value, Content: View>: View {
    @State private var value: Value
    private let content: (Binding<Value>) -> Content

    init(_ value: Value, @ViewBuilder content: @escaping (Binding<Value>) -> Content) {
        _value = State(initialValue: value)
        self.content = content
    }

    var body: some View { content($value) }
}

/// 再生の行・タイムライン・ツールバーを、編集画面と同じ順に並べたもの
private struct TimelineSample: View {
    let project: EditorProject
    let player: PlayerController
    let state: TimelineState
    @State var selection: EditorSelection?
    @State private var path: [String] = []

    /// 使えるもの・使えないもの・消すもの・中に入るものが 1 つずつ
    static var tools: [EditorToolItem] {
        [EditorToolItem("分割", systemImage: "scissors", action: {}),
         EditorToolItem("速度", systemImage: "gauge.with.dots.needle.67percent", action: {}),
         EditorToolItem("重ねる", systemImage: "square.on.square", enabled: false, disabledReason: "使えません", action: {}),
         .group("音声", systemImage: "music.note", items: [EditorToolItem("音量", systemImage: "speaker.wave.2", action: {})]),
         EditorToolItem("削除", systemImage: "trash", destructive: true, action: {}),
         EditorToolItem("コピー", systemImage: "doc.on.doc", action: {}),
         EditorToolItem("反転", systemImage: "arrow.left.and.right", action: {})]
    }

    init(project: EditorProject, player: PlayerController, state: TimelineState, selection: EditorSelection?) {
        self.project = project
        self.player = player
        self.state = state
        _selection = State(initialValue: selection)
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorTransportRow(player: player, canUndo: true, canRedo: false, onUndo: {}, onRedo: {})
                .padding(.horizontal, 16)
                .frame(height: 44)
            TimelineView(project: project, player: player, history: EditorHistory(), timeline: state, selection: $selection, maxHeight: 600,
                         followsPanelSelection: true)
                .frame(height: 600)
            EditorToolbar(items: Self.tools, onBack: selection == nil ? nil : {}, onDisabledTap: { _ in }, groupPath: $path,
                          pickerItems: .constant([]), overlayPickerItems: .constant([]), replacePickerItem: .constant(nil),
                          extractAudioPickerItem: .constant(nil), slideshowPickerItems: .constant([]))
            Spacer(minLength: 0)
        }
    }
}

/// 一覧から設定へ進む道と、見た目を選ぶシートの開閉
@MainActor @Observable
private final class LookRoute {
    var path: [Int] = []
    var showsSheet = false
}

/// 見た目を選ぶシートを、一覧の上に開いたもの
private struct LookSheetSample: View {
    @State private var route = LookRoute()

    var body: some View {
        LookRouteSample(route: route).onAppear { route.showsSheet = true }
    }
}

/// プロジェクト一覧と同じ題名・同じ上のバーの画面から、設定へ進んだり、シートを開いたりできるようにしたもの
private struct LookRouteSample: View {
    @Bindable var route: LookRoute
    @State private var screenTop: CGFloat = 0

    var body: some View {
        NavigationStack(path: $route.path) {
            ScrollView {
                VStack(spacing: VM.Space.m) {
                    ForEach(0..<12, id: \.self) { number in
                        Text(verbatim: "\(number)")
                            .foregroundStyle(VM.Palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 90)
                            .vmCard()
                    }
                }
                .padding(VM.Space.l)
            }
            .vmHomeBarBackground(screenTop: screenTop)
            .vmScreenBackground()
            .navigationTitle("プロジェクト")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {} label: { Label("設定", systemImage: "gearshape").vmBarIcon() }
                }
            }
            .navigationDestination(for: Int.self) { _ in AppSettingsView() }
            .sheet(isPresented: $route.showsSheet) { AppSkinSheet() }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { screenTop = $0 }
    }
}
