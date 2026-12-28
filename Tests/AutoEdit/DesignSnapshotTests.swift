import XCTest
import CoreImage
import SwiftUI
import UIKit
@testable import VideoEditor

/// デザインの見本画像(2026-12 リニューアル「D 夜のコーラル + ロボット」)。
/// 主な 5 画面を iPhone の大きさで描いて AUTO_EDIT_OUTPUT_DIR/design/ に PNG で置く。
/// 画素の確かめはしない(ファイルが書ければ通る)。CI の成果物 auto-edit-samples に入る。
/// 環境変数 AUTO_EDIT_LOOK を cool か cute にすると、全部の画面をその見た目(AppSkin)で描く。
/// パネル・タイムライン・設定などの画面は DesignSnapshotLookTests.swift
final class DesignSnapshotTests: XCTestCase {
    static let size = CGSize(width: 393, height: 852)
    static let look = AppSkin(rawValue: ProcessInfo.processInfo.environment["AUTO_EDIT_LOOK"] ?? "") ?? .standard

    private var outputDirectory: URL? {
        guard let dir = ProcessInfo.processInfo.environment["AUTO_EDIT_OUTPUT_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("design", isDirectory: true)
    }

    // MARK: 画面ごと

    @MainActor
    func testHome() throws {
        try render(name: "1-home.png") {
            AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in })
                .vmSkinRoot())
        }
    }

    @MainActor
    func testEditor() throws {
        let meta = try makeSample()
        defer { ProjectLibrary.shared.delete(id: meta.id) }
        try render(name: "2-editor.png", wait: 2.5) {
            AnyView(ContentView(projectID: meta.id, onClose: { _ in })
                .vmSkinRoot())
        }
    }

    @MainActor
    func testAutoEdit() throws {
        let (project, player) = try loadedSample()
        func sheet(_ clip: UUID? = nil) -> AnyView {
            AnyView(AutoEditSheetView(project: project, player: player, history: EditorHistory(), onlyClipID: clip, onApplied: { _ in })
                .vmSkinRoot())
        }
        try render(name: "3-autoedit.png") { sheet() }
        try render(name: "3-autoedit-clip.png") { sheet(project.clips.first?.id) }
        AutoEditSheetView.opensDetails = true
        defer { AutoEditSheetView.opensDetails = false }
        try render(name: "3-autoedit-details.png", size: CGSize(width: 393, height: 1350)) { sheet() }
        // クリップの一部だけを選べるのは、動画のとき
        project.restore(try videoSample())
        try render(name: "3-autoedit-clip-details.png") { sheet(project.clips.first?.id) }
    }

    @MainActor
    func testCaptions() throws {
        let (project, player) = try loadedSample()
        try render(name: "4-captions.png") {
            AnyView(SubtitleEditorView(project: project, player: player)
                .environment(\.captionScopes, CaptionScopes(project: nil, pattern: nil, hasBrief: false))
                .vmSkinRoot())
        }
    }

    @MainActor
    func testExport() throws {
        let (project, player) = try loadedSample()
        try render(name: "5-export.png") {
            AnyView(ExportView(project: project, player: player, projectID: nil, history: EditorHistory())
                .vmSkinRoot())
        }
    }

    /// おまかせ編集の会話の、止めて見られない様子(選ぶ所・作っている途中・うまくいかなかったとき)
    @MainActor
    func testAutoEditChat() throws {
        let wish = String(localized: "笑っている所を多めに")
        let scene = AutoEditChat.quoted([AutoEditOrder.reading(wish).scenes.first ?? wish])
        let price = String(localized: "\(130.formatted())ポイント")
        func chat(_ stage: AutoEditChat.Stage, _ lines: [(AutoEditChat.Speaker, String)]) -> AutoEditChat {
            var chat = AutoEditChat()
            lines.forEach { chat.say($0.1, as: $0.0) }
            chat.stage = stage
            return chat
        }
        let offer = AutoEditChatOffer(price: price, note: String(localized: "写真と話した言葉をAIに送ります。"),
                                      freeNote: String(localized: "\(scene)は入りません。"), canPickKeeps: true)
        let asks = chat(.offer, [(.user, wish), (.app, String(localized: "\(scene)は、AIに頼むと探せます。"))])

        try render(chat: AutoEditChat(), name: "6-chat-pattern.png", greeting: String(localized: "「\("カフェ日記")」の型で作ります。"), startLabel: String(localized: "この型で作る"))
        try render(chat: AutoEditChat(), name: "6-chat-picks.png", text: String(localized: "旅行の思い出を1分で"), picks: [
            AutoEditChatPick(kind: .style, text: TrendStyle.cafe.name), AutoEditChatPick(kind: .keeps, text: String(localized: "残す場面 \(2)")),
            AutoEditChatPick(kind: .settings, text: String(localized: "こだわり設定")),
        ])
        try render(chat: AutoEditChat(), name: "6-chat-picks-only.png", picks: [AutoEditChatPick(kind: .style, text: TrendStyle.cafe.name)])
        try render(chat: asks, name: "6-chat-offer.png", offer: offer)
        try render(chat: asks, name: "6-chat-offer-large.png", offer: offer, type: .accessibility2)
        try render(chat: chat(.offer, [(.user, wish), (.app, String(localized: "\(scene)は、自動では探せません。"))]), name: "6-chat-offer-free.png",
                   offer: AutoEditChatOffer(canPickKeeps: true))
        try render(chat: chat(.working, [(.user, String(localized: "旅行の思い出を1分で"))]), name: "6-chat-working.png",
                   work: AutoEditChatWork(text: AutoEditChat.workingText(fraction: 0.3, usesAI: false), fraction: 0.3))
        try render(chat: chat(.trouble(.retry, offersFree: true), [
            (.user, wish), (.trouble, AICutError.connectionLost.errorDescription ?? ""), (.app, String(localized: "ポイントは使っていません。")),
        ]), name: "6-chat-trouble.png", retryPrice: price)
        try render(chat: chat(.trouble(.points, offersFree: true), [
            (.user, wish), (.trouble, String(localized: "あと\(80.formatted())ポイント必要です。")),
        ]), name: "6-chat-points.png")
        try render(name: "6-chat-source.png", size: CGSize(width: 393, height: 380)) {
            AnyView(VStack(spacing: VM.Space.l) {
                ForEach([AICutSource.quick, .video], id: \.rawValue) { source in
                    AutoEditAISourceCard(source: .constant(source.rawValue), price: 130, whole: 2342, megabytes: 25)
                }
            }
            .padding(VM.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .vmScreenBackground()
            .vmSkinRoot())
        }
    }

    @MainActor
    private func render(chat: AutoEditChat, name: String, greeting: String = String(localized: "どんな動画にしますか？"), startLabel: String? = nil,
                        text: String = "", picks: [AutoEditChatPick] = [], work: AutoEditChatWork? = nil, offer: AutoEditChatOffer = AutoEditChatOffer(),
                        retryPrice: String? = nil, type: DynamicTypeSize = .large) throws {
        try render(name: name, wait: 1.5) {
            AnyView(NavigationStack {
                AutoEditChatView(chat: chat, text: .constant(text), greeting: greeting, startLabel: startLabel,
                                 hint: String(localized: "例: \(AutoEditOrder.examples(aiCut: false)[0])"), picks: picks, work: work, offer: offer,
                                 retryPrice: retryPrice, canSendEmpty: !picks.isEmpty) { _ in }
                    .vmScreenBackground()
                    .navigationTitle(String(localized: "おまかせ編集"))
                    .navigationBarTitleDisplayMode(.inline)
                    .vmBarBackground()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("閉じる") {} }
                    }
            }
            .environment(\.dynamicTypeSize, type)
            .vmSkinRoot())
        }
    }

    /// できあがった動画で開いたおまかせ編集(縦と横の動画・文字を大きくしたとき)と、そこから開く「くわしい結果」
    @MainActor
    func testAutoEditResult() throws {
        let original = try videoSample()
        let caption = String(localized: "字幕を付ける")
        let scene = AutoEditOrder.reading(String(localized: "笑っている所を多めに")).scenes.first ?? ""
        for (name, aspect, type) in [("7-chat-result.png", CanvasAspect.portrait9x16, DynamicTypeSize.large),
                                     ("7-chat-result-wide.png", CanvasAspect.landscape16x9, DynamicTypeSize.large),
                                     ("7-chat-result-large.png", CanvasAspect.portrait9x16, DynamicTypeSize.accessibility2)] {
            let project = EditorProject()
            project.restore(original)
            project.canvas.aspect = aspect
            // うしろの半分を切ったことにする
            project.clips = project.clips.map { clip in
                var half = clip
                half.endTime = clip.startTime + clip.trimmedDuration / 2
                return half
            }
            var report = AutoEditReport(original: original, requests: [
                .init(request: caption, result: .done, note: ""), .init(request: scene, result: .notMine, note: ""),
            ], recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
            report.fillReasons(current: project.clips)
            report.doubts = [.init(clip: 0, start: project.clips[0].startTime, end: project.clips[0].endTime, kind: "again")]
            if aspect == .portrait9x16 { report.moments = moments(in: project.clips) }
            project.autoEditReport = report
            let player = PlayerController()
            player.update(with: project.snapshot())
            try render(name: name, wait: 3) {
                AnyView(AutoEditSheetView(project: project, player: player, history: EditorHistory(), onApplied: { _ in })
                    .environment(\.dynamicTypeSize, type)
                    .vmSkinRoot())
            }
        }
    }

    /// AI が残した見どころの見本(言葉は AI が書くので、アプリの文の一覧には無い)
    @MainActor
    private func moments(in clips: [Clip]) -> [AutoEditReport.Moment] {
        let words = Locale.preferredLanguages.first?.hasPrefix("ja") == true
            ? ["ひと口目の表情を残しました", "言葉を探す間も残しました"] : ["Kept your face at the first bite", "Kept the pause before the punch line"]
        return zip(words, clips).enumerated().map { index, item in
            AutoEditReport.Moment(clip: index, start: item.1.startTime + 0.5, end: item.1.startTime + 2, text: item.0)
        }
    }

    /// できあがりの画面の「切るか迷って残した所」
    @MainActor
    func testDoubts() throws {
        let snapshot = try videoSample()
        for (name, type, height) in [("7-doubts.png", DynamicTypeSize.large, 1450.0), ("7-doubts-large.png", DynamicTypeSize.accessibility2, 2300.0)] {
            let project = EditorProject()
            project.restore(snapshot)
            var report = AutoEditReport(original: snapshot, notes: [String(localized: "言い直し \(2) か所")])
            report.doubts = [.init(clip: 0, start: 2, end: 14, kind: "again"), .init(clip: 1, start: 3, end: 9, kind: "search")]
            report.moments = moments(in: project.clips)
            project.autoEditReport = report
            try render(name: name, wait: 2, size: CGSize(width: 393, height: height)) {
                AnyView(AutoEditReportView(project: project, player: PlayerController(), history: EditorHistory())
                    .environment(\.dynamicTypeSize, type)
                    .vmSkinRoot())
            }
        }
        try render(name: "7-doubts-rows.png", wait: 0.5, size: CGSize(width: 393, height: 220)) {
            AnyView(VStack(spacing: 0) {
                AutoEditSwitchRow(title: String(localized: "言い直しは最後だけ残す"), isOn: .constant(true))
                Divider()
                DoubtTasteRow()
                Divider()
                VM3SpeakerPicker()
            }
            .vmCard(padding: 0)
            .padding(VM.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .vmScreenBackground()
            .vmSkinRoot())
        }
    }

    /// 「ぷっくり」の字幕とテロップを、動画と同じ描き方で並べたもの(出た瞬間・1 文字ずつの途中・2 行・縦書き)
    @MainActor
    func testPuffyFrames() throws {
        BundledFonts.registerAll()
        let canvas = CGSize(width: 720, height: 1280)
        guard let backs = SampleProject.prepareImages(in: MediaStore.mediaDirectory), backs.count >= 2 else {
            throw XCTSkip("見本の写真を作れなかった")
        }
        let context = CIContext()
        var look = SubtitleStyle()
        var before: PuffyCaption.Before?
        look.choose(.glow, before: &before)
        var frames: [(name: String, image: UIImage)] = []

        /// 写真の上に重ねて、文字のまわりだけを切り出す
        func add(_ name: String, _ layer: CIImage?, height: CGFloat = 400) {
            guard let layer, let photo = CIImage(contentsOf: backs[frames.count % backs.count]) else {
                XCTFail("\(name) を描けなかった")
                return
            }
            let fit = max(canvas.width / photo.extent.width, canvas.height / photo.extent.height)
            let back = photo.transformed(by: CGAffineTransform(scaleX: fit, y: fit))
            let whole = CGRect(origin: .zero, size: canvas)
            let around = CGRect(x: 0, y: min(max(layer.extent.midY - height / 2, 0), canvas.height - height), width: canvas.width, height: height)
            guard let cg = context.createCGImage(layer.composited(over: back.cropped(to: whole)), from: around) else { return }
            frames.append((name, UIImage(cgImage: cg)))
        }
        func caption(_ text: String, _ time: Double, _ style: SubtitleStyle) -> CIImage? {
            SubtitleRenderer.positioned(lines: [text], words: [], originalText: text, time: time, cueStart: 0, cueEnd: 4,
                                        style: style, renderSize: canvas, letterboxBar: 0, placement: nil)
        }
        add("出そろった所", caption("というわけで", 1, look))
        add("出た瞬間", caption("というわけで", 0, look))
        add("0.05 秒後", caption("というわけで", 0.05, look))
        var letters = look
        letters.sound = CaptionSound(kind: .letters)
        add("1 文字ずつの途中", caption("というわけで", 0.33, letters))
        letters.highlightColorHex = PuffyCaption.tones[3].hex
        add("2 行", caption("今日は友達と新しくできたカフェに行ってきました", 3, letters))
        var purple = look
        purple.highlightColorHex = PuffyCaption.tones[5].hex
        purple.color = .yellow
        add("黄色の文字", caption("鬱憤を晴らす旅行の計画", 1, purple))
        for (template, text) in [(TextTemplate.puffyPink, "夏の思い出♡"), (.puffyMint, "朝ごはん"), (.puffyPurple, "推しの誕生日"), (.puffyWhiteEdge, "お花見日和")] {
            var telop = TextClip(text: text, start: 0)
            telop.template = template
            telop.style = TextStyle.preset(template)
            add(template.displayName, TextRenderer.layer(for: telop, time: 1, canvasSize: canvas, documentary: DocumentaryStyle()))
        }
        var tall = TextClip(text: "縦書きでも、ぷっくり。", start: 0)
        tall.template = .puffyPink
        tall.style = TextStyle.preset(.puffyPink)
        tall.style.vertical = true
        add("縦書き", TextRenderer.layer(for: tall, time: 1, canvasSize: canvas, documentary: DocumentaryStyle()), height: 1200)

        try render(name: "8-puffy-frames.png", size: CGSize(width: 600, height: 1250)) {
            AnyView(LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(frames.indices, id: \.self) { index in
                    VStack(spacing: 2) {
                        Image(uiImage: frames[index].image).resizable().scaledToFit()
                        Text(verbatim: frames[index].name).font(.system(size: 10)).foregroundStyle(.white)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.black))
        }
    }

    /// 字幕デザイン・テロップ・効果音のパネル(「ぷっくり」と、出るときの音)
    @MainActor
    func testPuffyPanels() throws {
        BundledFonts.registerAll()
        let (project, player) = try loadedSample()
        var before: PuffyCaption.Before?
        project.subtitleStyle.choose(.glow, before: &before)
        project.subtitleStyle.sound = CaptionSound(kind: .letters)
        var telop = TextClip(text: String(localized: "ぷっくり"), start: 0.5)
        telop.template = .puffyPink
        telop.style = TextStyle.preset(.puffyPink)
        telop.animIn = .pop
        telop.sound = CaptionSound(kind: .puku)

        func panel(_ name: String, title: String, height: CGFloat, size: DynamicTypeSize = .large, _ content: @escaping () -> AnyView) throws {
            try render(name: name, wait: 1.5, size: CGSize(width: 393, height: height)) {
                AnyView(EditorPanelContainer(title: title, height: height, onCancel: {}, onClose: {}, content: content)
                    // 端末の切り欠きのぶんまで狭く描かない(アプリの中では、編集画面が場所を決める)
                    .ignoresSafeArea()
                    .tint(VM.Palette.accent)
                    .environment(\.dynamicTypeSize, size)
                    .vmSkinRoot())
            }
        }
        try panel("8-caption-panel.png", title: String(localized: "字幕デザイン"), height: 820) {
            AnyView(EditorSubtitleStylePanel(project: project))
        }
        try panel("8-caption-panel-large.png", title: String(localized: "字幕デザイン"), height: 1100, size: .accessibility2) {
            AnyView(EditorSubtitleStylePanel(project: project))
        }
        try panel("8-telop-motion.png", title: String(localized: "アニメーション"), height: 560) {
            AnyView(TelopPanelSample(text: telop) { EditorTextAnimationPanel(text: $0) })
        }
        try panel("8-telop-design.png", title: String(localized: "テキスト"), height: 700) {
            AnyView(TelopPanelSample(text: telop) { EditorTextStylePanel(text: $0) })
        }
        try panel("8-sounds.png", title: String(localized: "効果音"), height: 620) {
            AnyView(EditorSoundEffectsPanel(project: project, player: player, history: EditorHistory()))
        }
    }

    /// 設定の「用語の登録」(お店や人の名前と、言葉の置き換え)。名前はどれも作り話
    @MainActor
    func testCaptionTerms() throws {
        let saved = CaptionTermDictionary.load()
        defer { CaptionTermDictionary.save(saved) }
        CaptionTermDictionary.save([CaptionTerm(from: "", to: "青空珈琲"), CaptionTerm(from: "", to: "ミナモ"),
                                    CaptionTerm(from: "ソラの葉", to: "空ノ葉"), CaptionTerm(from: "えっとね", to: "")])
        for (name, size) in [("8-terms.png", DynamicTypeSize.large), ("8-terms-large.png", .accessibility2)] {
            try render(name: name) {
                AnyView(NavigationStack { CaptionTermListView() }
                    .environment(\.dynamicTypeSize, size)
                    .vmSkinRoot())
            }
        }
    }

    /// 字幕の一覧の「字幕の抜けを探す」。押す前・見つかったとき・無かったとき・調べられない動画があるとき
    @MainActor
    func testMissedSpeech() throws {
        let captions = [SubtitleCue(start: 0, end: 4, text: "今日は友達と出かけます"), SubtitleCue(start: 9, end: 12, text: "着きました")]
        let found = MissedSpeechSearch(voices: [(start: 0, end: 7.4), (start: 9, end: 12), (start: 63.2, end: 66)])
        let samples = [MissedSpeechSearch(), found, MissedSpeechSearch(voices: [(start: 0, end: 4)], unread: 2)]
        for (name, size) in [("8-missed.png", DynamicTypeSize.large), ("8-missed-large.png", .accessibility2)] {
            try render(name: name) {
                AnyView(NavigationStack {
                    Form {
                        ForEach(samples.indices, id: \.self) { i in
                            Section {
                                MissedSpeechRows(search: samples[i], captions: captions, isDisabled: false,
                                                 start: {}, listen: { _ in }, write: { _ in })
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .vmScreenBackground()
                    .tint(VM.Palette.accent)
                }
                .environment(\.dynamicTypeSize, size)
                .vmSkinRoot())
            }
        }
    }

    /// おまかせ編集の「流行りの作り方」。選ぶ前・選んだあと・文字を大きくしたとき・カード全部
    @MainActor
    func testTrendStyles() throws {
        BundledFonts.registerAll()
        let snapshot = try videoSample()
        let chosen = TrendPick(style: .poko, title: "今日のおやつ")
        for (name, pick, type, height) in [("9-trends.png", TrendPick(), DynamicTypeSize.large, 700.0),
                                           ("9-trends-skate.png", TrendPick(style: .skate), DynamicTypeSize.large, 700.0),
                                           ("9-trends-snow.png", TrendPick(style: .snow), DynamicTypeSize.large, 700.0),
                                           ("9-trends-poko.png", chosen, DynamicTypeSize.large, 1000.0),
                                           ("9-trends-large.png", chosen, DynamicTypeSize.accessibility2, 1700.0)] {
            try render(name: name, wait: 1.5, size: CGSize(width: 393, height: height)) {
                AnyView(AutoEditChatStyleSheet(pick: .constant(pick), captionWork: .make, restarts: false) {}
                    .environment(\.dynamicTypeSize, type)
                    .vmSkinRoot())
            }
        }
        try render(name: "9-trends-cards.png", size: CGSize(width: 1000, height: 640)) {
            AnyView(TrendStylePicker(pick: .constant(TrendPick(style: .cafe)), captionWork: .align, restarts: true)
                .padding(VM.Space.l)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .vmScreenBackground()
                .vmSkinRoot())
        }
        let project = EditorProject()
        project.restore(snapshot)
        project.audio.bed = SoundBed()
        try render(name: "9-bed.png", size: CGSize(width: 393, height: 1100)) {
            AnyView(AudioSettingsView(project: project).vmSkinRoot())
        }
    }

    /// 作り方ごとの、最初の文字・字幕・色を、動画と同じ描き方で並べたもの
    @MainActor
    func testTrendFrames() throws {
        BundledFonts.registerAll()
        let canvas = CGSize(width: 540, height: 960)
        guard let backs = SampleProject.prepareImages(in: MediaStore.mediaDirectory), backs.count >= 2 else {
            throw XCTSkip("見本の写真を作れなかった")
        }
        let context = CIContext()
        var frames: [(name: String, image: UIImage)] = []
        for (index, style) in TrendStyle.allCases.enumerated() {
            guard let photo = CIImage(contentsOf: backs[index % backs.count]) else { return XCTFail("写真を開けなかった") }
            let fit = max(canvas.width / photo.extent.width, canvas.height / photo.extent.height)
            let whole = CGRect(origin: .zero, size: canvas)
            let back = photo.transformed(by: CGAffineTransform(scaleX: fit, y: fit)).cropped(to: whole)
            var filter = FilterSettings()
            filter.adjustments = style.color
            var image = FilterEngine.apply(filter, to: back)
            let text = "日曜日にお店へ行ったよ"
            if let caption = SubtitleRenderer.positioned(lines: [text], words: [], originalText: text, time: 1, cueStart: 0, cueEnd: 4,
                                                         style: style.captionStyle(from: SubtitleStyle()), renderSize: canvas,
                                                         letterboxBar: 0, placement: nil) {
                image = caption.composited(over: image)
            }
            if var opening = style.openingText("いちごのパフェを食べに", total: 20) {
                opening.text = TextRenderer.brokenBetweenWords(opening, canvasSize: canvas)
                if let layer = TextRenderer.layer(for: opening, time: 1.6, canvasSize: canvas, documentary: DocumentaryStyle()) {
                    image = layer.composited(over: image)
                }
            }
            guard let cg = context.createCGImage(image, from: whole) else { return XCTFail("描けなかった") }
            frames.append((style.name, UIImage(cgImage: cg)))
        }
        try render(name: "9-trend-frames.png", size: CGSize(width: 1000, height: 380)) {
            AnyView(HStack(spacing: 6) {
                ForEach(frames.indices, id: \.self) { index in
                    VStack(spacing: 2) {
                        Image(uiImage: frames[index].image).resizable().scaledToFit()
                        Text(verbatim: frames[index].name).font(.system(size: 11)).foregroundStyle(.white)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black))
        }
    }

    // MARK: 見本の作品

    private final class Box {
        var value: Result<ProjectSnapshot, Error>?
    }

    /// 合成した動画 2 本の作品。描いている間に縮小画像の読み込みも進むように、async にせず、ここで待つ
    @MainActor
    private func videoSample() throws -> ProjectSnapshot {
        let box = Box()
        Task { @MainActor in
            do {
                let urls = try await FootageLibrary.shared.shortSet()
                box.value = .success(try await AutoEditHarness.loadInput(urls: Array(urls.prefix(2)), bgmURL: nil).snapshot)
            } catch {
                box.value = .failure(error)
            }
        }
        let limit = Date().addingTimeInterval(600)
        while box.value == nil, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        guard let result = box.value else { throw XCTSkip("合成した動画を用意できなかった") }
        return try result.get()
    }

    @MainActor
    func makeSample() throws -> ProjectMeta {
        guard let meta = SampleProject.create(library: .shared) else {
            throw XCTSkip("サンプル作品を作れなかった")
        }
        return meta
    }

    /// サンプル作品の中身を EditorProject に入れたもの(一覧には足さない)
    @MainActor
    func loadedSample() throws -> (EditorProject, PlayerController) {
        guard let images = SampleProject.prepareImages(in: MediaStore.mediaDirectory),
              let snapshot = SampleProject.snapshot(images: images) else {
            throw XCTSkip("サンプル作品の素材を作れなかった")
        }
        let project = EditorProject()
        project.restore(snapshot)
        return (project, PlayerController())
    }

    // MARK: 描いて書き出す

    /// ignoresSafeArea: 部品を並べた絵では、端末の右の列や下の余白のぶん中身がずれて左が切れるので true にする
    /// scrolled: いちばん上から、この長さ(pt)だけ下へスクロールする(.infinity なら、いちばん下まで)
    /// switchedTo: look で開いてスクロールした後、画面を閉じずにこの見た目へ順に変えてから描く(設定で選んだときと同じ)
    /// opened: iPhone Duo を開いたときの、縦横とも広い画面として描く
    /// act: 描く前にすること(画面を進める・見た目を変えるなど)
    /// title: 上のバーの題名。ほかの部品の下に隠れたり、地と同じ色になったりしていないことを確かめる
    @MainActor @discardableResult
    func render(name: String, wait: TimeInterval = 1.0, size: CGSize = DesignSnapshotTests.size, scale: CGFloat = 3,
                ignoresSafeArea: Bool = false, scrolled: CGFloat = 0, look: AppSkin = DesignSnapshotTests.look,
                switchedTo: [AppSkin] = [], opened: Bool = false, act: (() -> Void)? = nil, title: String? = nil,
                view make: () -> AnyView) throws -> SmallPicture {
        // 何十枚も続けて描くので、1 枚ごとに絵のメモリを空ける(ためると Mac のメモリが足りなくなって止まる)
        try autoreleasepool {
            try SmallPicture(draw(name: name, wait: wait, size: size, scale: scale, ignoresSafeArea: ignoresSafeArea, scrolled: scrolled,
                                  look: look, switchedTo: switchedTo, opened: opened, act: act, title: title, view: make))
        }
    }

    @MainActor
    private func draw(name: String, wait: TimeInterval, size: CGSize, scale: CGFloat, ignoresSafeArea: Bool, scrolled: CGFloat, look: AppSkin,
                      switchedTo: [AppSkin], opened: Bool, act: (() -> Void)?, title: String?, view make: () -> AnyView) throws -> UIImage {
        guard let directory = outputDirectory else {
            throw XCTSkip("AUTO_EDIT_OUTPUT_DIR が無いので書き出さない")
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("画面が無いので描けない")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        AppSkinStore.shared.choose(look)
        SkinChrome.apply(look)
        defer {
            AppSkinStore.shared.choose(.standard)
            SkinChrome.apply(.standard)
        }

        let host = UIHostingController(rootView: make())
        if ignoresSafeArea { host.safeAreaRegions = [] }
        if opened {
            host.traitOverrides.horizontalSizeClass = .regular
            host.traitOverrides.verticalSizeClass = .regular
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = look.colorScheme == .light ? .light : .dark
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(wait))
        defer {
            if host.presentedViewController != nil { host.dismiss(animated: false) }
            window.isHidden = true
            window.rootViewController = nil
        }
        func scrollDown() throws {
            let scroller = try XCTUnwrap(Self.firstScrollView(in: host.view), "スクロールする所が無い")
            // 一覧の高さは、下の行が出るまで見積もりなので、何度か合わせる。大きな題名(52pt)が縮む途中の絵は、
            // 縮んだ分だけ上の余白も変わるので 1 回だけ動かす
            for _ in 0..<(scrolled < 52 ? 1 : 3) {
                let top = -scroller.adjustedContentInset.top
                let end = scroller.contentSize.height + scroller.adjustedContentInset.bottom - scroller.bounds.height
                scroller.setContentOffset(CGPoint(x: 0, y: scrolled.isInfinite ? max(top, end) : top + scrolled), animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            }
        }
        if scrolled > 0 {
            try scrollDown()
            print("SKIN_BARS \(name): \(Self.describeBars(in: window))")
        }
        if !switchedTo.isEmpty {
            // 明るさは画面のほうで固定していると変わらないので、選ぶ見た目に任せる
            window.overrideUserInterfaceStyle = .unspecified
            let lists = Self.scrollViews(in: window)
            for skin in switchedTo {
                SkinChrome.change(to: skin)
                RunLoop.main.run(until: Date().addingTimeInterval(1.3))
                print("SKIN_BARS \(name) \(skin.rawValue): \(Self.describeBars(in: window))")
            }
            // 画面が作り直されると、スクロールした所や開いているシートが失われる
            let lost = lists.filter { $0.window == nil }
            XCTAssertFalse(lists.isEmpty, "\(name): 一覧が見つからない")
            XCTAssertTrue(lost.isEmpty, "\(name): 見た目を変えたら作り直された一覧 \(lost.map { "\(type(of: $0)) \($0.frame)" })")
            // 見た目ごとに文字の高さが少し違うので、いちばん下を合わせ直す
            if scrolled.isInfinite { try scrollDown() }
        }
        if let act {
            window.overrideUserInterfaceStyle = .unspecified
            act()
            print("SKIN_BARS \(name): \(Self.describeBars(in: window))")
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let title {
            let places = Self.labels(in: window).filter { $0.text == title }.map { $0.convert($0.bounds, to: window) }
            let contrast = places.map { Self.contrast(of: image, in: $0) }.max() ?? 0
            XCTAssertGreaterThan(contrast, 0.4, "\(name): 題名「\(title)」が見えない \(places)")
        }
        let data = try XCTUnwrap(image.pngData(), "\(name) を PNG にできなかった")
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        print("DESIGN_SNAPSHOT=\(url.path)")
        return image
    }

    /// 2 枚の絵で、色の違う所の割合(0…1)
    static func difference(_ a: SmallPicture, _ b: SmallPicture) -> Double { difference([a], b) }

    /// 同じ画面の絵が何枚かあるとき(1 画素ずらした絵など)は、どの絵とも色の違う所だけを数える
    static func difference(_ pictures: [SmallPicture], _ b: SmallPicture) -> Double {
        let y = b.pixels, all = pictures.map(\.pixels)
        guard !y.isEmpty, !all.isEmpty, all.allSatisfy({ $0.count == y.count }) else { return 1 }
        func differs(_ x: [UInt8], _ i: Int) -> Bool {
            let red = abs(Int(x[i]) - Int(y[i])), green = abs(Int(x[i + 1]) - Int(y[i + 1])), blue = abs(Int(x[i + 2]) - Int(y[i + 2]))
            return max(red, green, blue) > 24
        }
        var different = 0
        for i in stride(from: 0, to: y.count, by: 4) where all.allSatisfy({ differs($0, i) }) { different += 1 }
        return Double(different) / Double(y.count / 4)
    }

    /// 画面の上のバーの設定と、題名の文字(見た目を変えたあとに題名が違うときの手がかり)
    @MainActor
    private static func describeBars(in view: UIView) -> String {
        func bars(_ view: UIView) -> [UINavigationBar] {
            if let bar = view as? UINavigationBar { return [bar] }
            return view.subviews.flatMap { bars($0) }
        }
        return bars(view).map { bar in
            let item = bar.topItem
            let own = [item?.standardAppearance, item?.scrollEdgeAppearance, item?.compactAppearance, bar.scrollEdgeAppearance, bar.compactAppearance]
                .map { $0 == nil ? "-" : "o" }.joined()
            let letters = labels(in: bar).map { "\($0.text ?? "") \($0.font.fontName) \($0.font.pointSize)" }.joined(separator: ", ")
            return "[\(own) \(letters) \(bar.convert(bar.bounds, to: view)) 画面の上 \(view.safeAreaInsets.top)]"
        }.joined(separator: " ")
    }

    @MainActor
    private static func labels(in view: UIView) -> [UILabel] {
        if let label = view as? UILabel { return [label] }
        return view.subviews.flatMap { labels(in: $0) }
    }

    /// 絵のその場所の、いちばん明るい所と暗い所の差(0…1)。文字が見えていれば大きく、地だけなら小さい
    private static func contrast(of image: UIImage, in place: CGRect) -> Double {
        let area = place.applying(CGAffineTransform(scaleX: image.scale, y: image.scale)).integral
        guard let part = image.cgImage?.cropping(to: area), part.width > 0, part.height > 0 else { return 0 }
        var grays = [UInt8](repeating: 0, count: part.width * part.height)
        let isDrawn = grays.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            return true
        }
        guard isDrawn, let low = grays.min(), let high = grays.max() else { return 0 }
        return Double(high - low) / 255
    }

    /// 縦に動く、いちばん外側の一覧
    @MainActor
    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        scrollViews(in: view).first { $0.bounds.height > 300 }
    }

    /// 画面の中の一覧(外側から順に)
    @MainActor
    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        let inner = view.subviews.flatMap { scrollViews(in: $0) }
        guard let list = view as? UIScrollView else { return inner }
        return [list] + inner
    }
}

/// 描いた絵を、縦横 1/4 に縮めた色だけにして持っておくもの(2 枚を比べるため)
struct SmallPicture {
    let pixels: [UInt8]
    private let image: UIImage

    /// 上下に 1 画素ずらした絵も入れた 3 枚。一覧の終わりまで送った画面は、行の高さの端数の丸めで 1 画素だけずれることがある
    var nudged: [SmallPicture] { [self, SmallPicture(image, down: 1), SmallPicture(image, down: -1)] }

    init(_ image: UIImage, down: Int = 0) {
        self.image = image
        // 縮めてからずらすと細い文字の濃さが変わるので、元の大きさのまま、切り取る所をずらす(上下の 2 画素はそのための余り)
        guard let whole = image.cgImage,
              let picture = whole.cropping(to: CGRect(x: 0, y: 2 - down, width: whole.width, height: whole.height - 4)) else {
            pixels = []
            return
        }
        let width = picture.width / 4, height = picture.height / 4
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        pixels = data
    }
}

/// テロップのパネルを、書き替えられる見本のテロップで開いたもの
private struct TelopPanelSample<Panel: View>: View {
    @State var text: TextClip
    @ViewBuilder let panel: (Binding<TextClip>) -> Panel

    init(text: TextClip, @ViewBuilder panel: @escaping (Binding<TextClip>) -> Panel) {
        _text = State(initialValue: text)
        self.panel = panel
    }

    var body: some View { panel($text) }
}
