import XCTest
import CoreGraphics
import UIKit
@testable import VideoEditor

// =====================================================================
// 隠した顔(モザイク)が、映像を写す・間に入れる・並べ替える・止めるときに外れないことの検査(MosaicCarry)。
// 前は、見どころを先頭に入れる・終了画面・複製・フレーム保持などで、写した先の映像にだけモザイクが無かった。
// =====================================================================

final class MosaicCarryTests: XCTestCase {

    private let unit = CGSize(width: 1, height: 1)

    private func clip(_ name: String, seconds: Double) -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds,
             naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
             hasAudio: true, thumbnail: nil, name: name)
    }

    private func snapshot(_ clips: [Clip], _ textClips: [TextClip] = []) -> ProjectSnapshot {
        var result = ProjectSnapshot(clips: clips, subtitles: [], subtitleStyle: SubtitleStyle.starter,
                                     audio: AudioSettings(), canvas: CanvasSettings())
        result.textClips = textClips
        return result
    }

    private func makeProject(_ clips: [Clip], _ textClips: [TextClip]) -> EditorProject {
        let project = EditorProject()
        project.restore(snapshot(clips, textClips))
        return project
    }

    private func mosaic(_ start: Double, _ duration: Double) -> TextClip {
        var item = TextClip(text: "", start: start, duration: duration)
        item.mosaic = MosaicStyle()
        item.widthRatio = 0.2
        return item
    }

    /// 6 秒かけて左から右へ動く顔を追ったモザイク(2〜8 秒)
    private func movingMosaic() -> TextClip {
        var item = mosaic(2, 6)
        item.keyframes = [Keyframe(time: 0, center: NormalizedPoint(x: 0.2, y: 0.5), easing: .linear),
                          Keyframe(time: 6, center: NormalizedPoint(x: 0.8, y: 0.5), easing: .linear)]
        return item
    }

    private func isHidden(_ project: EditorProject, at t: Double) -> Bool {
        project.textClips.contains { $0.isMosaic && $0.start <= t && $0.end >= t }
    }

    /// from〜to がずっと隠れているか(shown なら、ずっと隠れていないか)
    private func check(_ project: EditorProject, from: Double, to: Double, hidden: Bool,
                       _ message: String, line: UInt = #line) {
        var t = from + 0.02
        while t < to - 0.02 {
            if isHidden(project, at: t) != hidden {
                XCTFail("\(message): \(String(format: "%.2f", t)) 秒", line: line)
                return
            }
            t += 0.05
        }
    }

    // MARK: 写す

    func testDuplicatedClipKeepsTheMosaic() {
        let a = clip("a", seconds: 10)
        let b = clip("b", seconds: 10)
        let project = makeProject([a, b], [mosaic(2, 4), mosaic(12, 3)])
        project.duplicateClip(id: a.id)
        XCTAssertEqual(project.clips.count, 3)
        check(project, from: 2, to: 6, hidden: true, "元のクリップのモザイクが無くなった")
        check(project, from: 12, to: 16, hidden: true, "複製したクリップで顔が見えている")
        check(project, from: 22, to: 25, hidden: true, "後ろのクリップのモザイクが置いていかれた")
        check(project, from: 7, to: 11.5, hidden: false, "関係のない所にモザイクがかかった")
        check(project, from: 17, to: 21.5, hidden: false, "関係のない所にモザイクがかかった")
    }

    func testCopyMovesTheSameWay() throws {
        let item = movingMosaic()
        let copies = MosaicCarry.copies(in: snapshot([clip("a", seconds: 10)], [item]), from: 4, to: 7, shift: -4)
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first)
        XCTAssertNotEqual(copy.id, item.id)
        XCTAssertEqual(copy.start, 0, accuracy: 0.001)
        XCTAssertEqual(copy.duration, 3, accuracy: 0.001)
        for t in [0.1, 0.9, 1.7, 2.8] {
            let here = try XCTUnwrap(copy.mosaicRect(at: t, in: unit))
            let there = try XCTUnwrap(item.mosaicRect(at: t + 4, in: unit))
            XCTAssertEqual(here.midX, there.midX, accuracy: 0.005, "写した先で顔から外れた")
        }
        // 出ていない所からは写さない
        XCTAssertTrue(MosaicCarry.copies(in: snapshot([clip("a", seconds: 10)], [item]), from: 8.5, to: 10, shift: 0).isEmpty)
    }

    func testStickerIsCopiedOnlyWhenAsked() {
        var sticker = TextClip(text: "😀", start: 1, duration: 5)
        sticker.isSticker = true
        let title = TextClip(text: "タイトル", start: 1, duration: 5)
        let all = snapshot([clip("a", seconds: 10)], [sticker, title])
        XCTAssertTrue(MosaicCarry.copies(in: all, from: 0, to: 10, shift: 10).isEmpty)
        let copies = MosaicCarry.copies(in: all, from: 0, to: 10, shift: 10, includingStickers: true)
        XCTAssertEqual(copies.map { $0.text }, ["😀"], "文字のタイトルまで写した")
        XCTAssertEqual(copies.first?.start ?? 0, 11, accuracy: 0.001)
    }

    /// 重ねた素材(ワイプ)の上のモザイクは、写した映像には付けない(ワイプは写さないため)
    func testMosaicOnAnOverlayIsNotCopied() {
        var overlay = OverlayClip(url: URL(fileURLWithPath: "/tmp/w.jpg"), isImage: true, name: "w",
                                  naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                                  sourceDuration: 3600, start: 1, duration: 8)
        overlay.frame = NormalizedRect(x: 0.6, y: 0.05, width: 0.35, height: 0.35)
        var onOverlay = mosaic(2, 4)
        onOverlay.center = NormalizedPoint(x: 0.775, y: 0.225)
        onOverlay.widthRatio = 0.1
        onOverlay.mosaic?.heightRatio = 0.06
        var onFootage = mosaic(2, 4)
        onFootage.center = NormalizedPoint(x: 0.25, y: 0.7)
        var all = snapshot([clip("a", seconds: 10)], [onOverlay, onFootage])
        all.overlays = [overlay]
        let copies = MosaicCarry.copies(in: all, from: 0, to: 10, shift: 10)
        XCTAssertEqual(copies.map { $0.center.x }, [0.25])
    }

    // MARK: 止める

    func testHeldFrameKeepsTheMosaicStill() throws {
        let item = movingMosaic()
        let all = snapshot([clip("a", seconds: 10)], [item])
        let held = MosaicCarry.held(in: all, at: 5, start: 10, duration: 8)
        XCTAssertEqual(held.count, 1)
        let still = try XCTUnwrap(held.first)
        XCTAssertEqual(still.start, 10, accuracy: 0.001)
        XCTAssertEqual(still.end, 18, accuracy: 0.001)
        let there = try XCTUnwrap(item.mosaicRect(at: 5, in: unit))
        for t in [10.0, 14, 17.9] {
            let here = try XCTUnwrap(still.mosaicRect(at: t, in: unit))
            XCTAssertEqual(here.midX, there.midX, accuracy: 0.001, "止めた画面でモザイクが動いた")
        }
        XCTAssertTrue(MosaicCarry.held(in: all, at: 9, start: 10, duration: 8).isEmpty, "もう出ていないモザイク")
    }

    /// 止めた静止画は、キーフレームで寄せた構図のまま止まる(構図が飛ぶと、モザイクも顔から外れる)
    func testHeldFrameKeepsTheFraming() throws {
        var source = clip("a", seconds: 10)
        source.keyframes = [Keyframe(time: 0, center: .center, scale: 1, easing: .linear),
                            Keyframe(time: 10, center: NormalizedPoint(x: 0.7, y: 0.4), scale: 2, easing: .linear)]
        source.backgroundRemoval.mode = .auto
        var still = clip("still", seconds: 3600)
        still.holdLook(of: source, at: 10, usedAngleFrame: false)
        let key = try XCTUnwrap(still.keyframes.first)
        XCTAssertEqual(still.keyframes.count, 1)
        XCTAssertEqual(key.scale, 2, accuracy: 0.001)
        XCTAssertEqual(key.center.x, 0.7, accuracy: 0.001)
        XCTAssertEqual(still.backgroundRemoval, source.backgroundRemoval, "消した背景が、止めた画面に出てしまう")
    }

    // MARK: 間に入れる・並べ替える

    func testClipPutInBetweenSplitsTheMosaic() {
        let project = makeProject([clip("a", seconds: 10), clip("b", seconds: 10)], [mosaic(8, 6)])
        project.clips.insert(clip("c", seconds: 5), at: 1)
        project.insertTimelineGap(at: 10, length: 5)
        check(project, from: 8, to: 10, hidden: true, "前のクリップで顔が見えている")
        check(project, from: 15, to: 19, hidden: true, "後ろのクリップで顔が見えている")
        check(project, from: 10.1, to: 14.9, hidden: false, "入れたクリップにモザイクがかかった")
    }

    func testSwappedClipsTakeTheirMosaics() {
        let project = makeProject([clip("a", seconds: 10), clip("b", seconds: 10)], [mosaic(8, 6)])
        let layout = project.captureClipLayout()
        project.clips.swapAt(0, 1)
        project.rippleTimelineItems(from: layout)
        check(project, from: 0, to: 4, hidden: true, "先に来たクリップで顔が見えている")
        check(project, from: 18, to: 20, hidden: true, "後ろに回ったクリップで顔が見えている")
        check(project, from: 4.2, to: 17.8, hidden: false, "関係のない所にモザイクがかかった")
    }

    // MARK: 元の動画から作り直すとき

    /// a(30 秒)の 0〜8 秒と 18〜30 秒、b(20 秒)の 0〜10 秒を使ったできあがりと、作る前の動画
    private func edited(_ textClips: [TextClip] = []) -> (original: ProjectSnapshot, present: ProjectSnapshot) {
        let a = clip("a", seconds: 30), b = clip("b", seconds: 20)
        var head = a
        head.endTime = 8
        var tail = a.duplicated()
        tail.startTime = 18
        var rest = b
        rest.endTime = 10
        return (snapshot([a, b]), snapshot([head, tail, rest], textClips))
    }

    private func remade(_ original: ProjectSnapshot, as present: ProjectSnapshot) -> (snapshot: ProjectSnapshot, project: EditorProject) {
        let made = MosaicCarry.keepHidden(in: original, original: original, present: present)
        let project = EditorProject()
        project.restore(made)
        return (made, project)
    }

    /// できあがったあとに手で付けたモザイクは、元の動画から作り直しても同じ絵の上に残る(前は消えて、隠した顔が映っていた)
    func testMosaicAddedAfterwardsIsKeptInARemake() {
        // できあがりの 9〜12 秒は a の 19〜22 秒、23〜25 秒は b の 3〜5 秒
        let (original, present) = edited([mosaic(9, 3), mosaic(23, 2)])
        let (made, project) = remade(original, as: present)
        XCTAssertEqual(made.textClips.count, 2)
        XCTAssertTrue(Set(made.textClips.map(\.id)).isDisjoint(with: present.textClips.map(\.id)))
        check(project, from: 19, to: 22, hidden: true, "a の顔が見えている")
        check(project, from: 33, to: 35, hidden: true, "b の顔が見えている")
        check(project, from: 0, to: 18.9, hidden: false, "関係のない所にモザイクがかかった")
        check(project, from: 22.1, to: 32.9, hidden: false, "関係のない所にモザイクがかかった")
        // もう隠れている所には、重ねて付けない
        XCTAssertEqual(MosaicCarry.keepHidden(in: made, original: made, present: present), made)
    }

    /// 切れ目まで隠していたら、その先も少し隠す(切った続きにも、同じ顔が映っている)
    func testMosaicReachesALittleBeyondTheCutInARemake() {
        // 5〜8 秒は a の 5〜8 秒。8〜12 秒は a の 18〜22 秒
        for (item, hidden) in [(mosaic(5, 3), (5.0, 9.0)), (mosaic(8, 4), (17.0, 22.0))] {
            let (original, present) = edited([item])
            let project = remade(original, as: present).project
            check(project, from: hidden.0, to: hidden.1, hidden: true, "切れ目の先で顔が見えている")
            check(project, from: 0, to: hidden.0 - 0.1, hidden: false, "関係のない所にモザイクがかかった")
            check(project, from: hidden.1 + 0.1, to: 49, hidden: false, "関係のない所にモザイクがかかった")
        }
    }

    /// 切れ目をまたいで隠していたら、切った間もずっと隠す(作り直すと、その場面が出てくることがある)
    func testMosaicAcrossACutHidesTheCutSceneInARemake() {
        // 5〜12 秒は、a の 5〜8 秒と 18〜22 秒
        let (original, present) = edited([mosaic(5, 7)])
        let project = remade(original, as: present).project
        check(project, from: 5, to: 22, hidden: true, "切ってあった場面の顔が見えている")
        check(project, from: 0, to: 4.9, hidden: false, "関係のない所にモザイクがかかった")
        check(project, from: 22.1, to: 49, hidden: false, "関係のない所にモザイクがかかった")
    }

    /// 映っている所を全部隠していた動画は、作り直してほかの場面が出ても、ずっと隠す
    func testAVideoHiddenThroughoutStaysHiddenInARemake() {
        // a が映っているのは 0〜20 秒、b は 20〜30 秒
        let (original, present) = edited([mosaic(0, 20)])
        let project = remade(original, as: present).project
        check(project, from: 0, to: 30, hidden: true, "切ってあった場面の顔が見えている")
        check(project, from: 30.1, to: 49, hidden: false, "関係のない所にモザイクがかかった")

        let (first, whole) = edited([mosaic(0, 30)])
        check(remade(first, as: whole).project, from: 0, to: 50, hidden: true, "切ってあった場面の顔が見えている")
    }

    /// 元からあるスタンプを動かしたら、作り直しても、動かした所に出す(前は元の場所に戻って、隠した顔が見えていた)
    func testAMovedStickerStaysWhereItWasPut() throws {
        var sticker = TextClip(text: "😀", start: 2, duration: 6)
        sticker.isSticker = true
        var (original, present) = edited()
        original.textClips = [sticker]
        present.textClips = [sticker]
        XCTAssertEqual(remade(original, as: present).snapshot.textClips, [sticker], "動かしていなければ、元のまま")

        present.textClips[0].center = NormalizedPoint(x: 0.2, y: 0.3)
        present.textClips[0].scale = 1.6
        let made = remade(original, as: present).snapshot
        XCTAssertEqual(made.textClips.count, 1)
        let kept = try XCTUnwrap(made.textClips.first)
        XCTAssertEqual(kept.center, present.textClips[0].center)
        XCTAssertEqual(kept.scale, 1.6)
        XCTAssertEqual(kept.start, 2, accuracy: 0.01)
        XCTAssertEqual(kept.end, 8, accuracy: 0.01)

        // 後ろの場面(a の 20〜23 秒)へ動かしたとき
        present.textClips[0].start = 10
        present.textClips[0].duration = 3
        let later = try XCTUnwrap(remade(original, as: present).snapshot.textClips.first)
        XCTAssertEqual(later.start, 20, accuracy: 0.01)
        XCTAssertEqual(later.end, 23, accuracy: 0.01)
    }

    func testMovingMosaicStaysOnTheFaceInARemake() throws {
        var item = movingMosaic()
        // 前のクリップの 2〜8 秒と、次のクリップの頭(a の 18 秒)から 6 秒
        for (start, shift, edge, held) in [(2.0, 0.0, 8.5, 0.8), (8.0, 10.0, 17.5, 0.2)] {
            item.start = start
            let (original, present) = edited([item])
            let made = remade(original, as: present).snapshot
            XCTAssertEqual(made.textClips.count, 1)
            let copy = try XCTUnwrap(made.textClips.first)
            for t in stride(from: start + 0.1, to: start + 5.9, by: 0.4) {
                let here = try XCTUnwrap(copy.mosaicRect(at: t + shift, in: unit))
                let there = try XCTUnwrap(item.mosaicRect(at: t, in: unit))
                XCTAssertEqual(here.midX, there.midX, accuracy: 0.005, "作り直したら顔から外れた \(t)")
            }
            // のばした所は、端の位置のまま
            XCTAssertEqual(try XCTUnwrap(copy.mosaicRect(at: edge, in: unit)).midX, held, accuracy: 0.005)
        }
    }

    /// 逆再生にしたクリップでも、隠した絵の上に付ける
    func testReversedClipKeepsItsMosaicInARemake() {
        var (original, present) = edited([mosaic(1, 2)])
        present.clips[0].isReversed = true
        present.clips[0].reversedURL = URL(fileURLWithPath: "/tmp/r.mov")
        original.textClips = []
        // 0〜8 秒を逆に流しているので、1〜3 秒に映っているのは元の 5〜7 秒
        let project = remade(original, as: present).project
        check(project, from: 5, to: 7, hidden: true, "逆再生にした顔が見えている")
        check(project, from: 0, to: 4.9, hidden: false, "関係のない所にモザイクがかかった")
        check(project, from: 7.1, to: 30, hidden: false, "関係のない所にモザイクがかかった")
    }

    /// 前の回に切った場面も、そのときに隠していた所は隠す。映っている場面で外したモザイクは戻さない
    func testScenesCutLastTimeStayHiddenInARemake() {
        var (original, present) = edited()
        var before = original
        before.textClips = [mosaic(10, 5), mosaic(19, 2)]
        original.textClips = []
        present.autoEditReport = AutoEditReport(original: before)
        let project = remade(original, as: present).project
        check(project, from: 10, to: 15, hidden: true, "切ってあった場面の顔が見えている")
        check(project, from: 18, to: 30, hidden: false, "外したモザイクが戻った")
    }

    /// 強くしたモザイクは、元からある弱いモザイクの上に重ねる
    func testStrongerMosaicIsKeptInARemake() {
        var strong = mosaic(9, 3)
        strong.mosaic?.strength = 0.9
        var (original, present) = edited([strong])
        original.textClips = [mosaic(19, 3)]
        present.sponsorBrief = nil
        let made = remade(original, as: present).snapshot
        XCTAssertEqual(made.textClips.compactMap { $0.mosaic?.strength }.sorted(), [0.5, 0.9])
        XCTAssertEqual(made.textClips.last?.mosaic?.strength, 0.9)
    }

    /// 画面の形を変えていたら、元からあるモザイクも、同じ絵の上に置き直す
    func testMosaicFollowsTheNewShapeInARemake() throws {
        var item = mosaic(2, 3)
        item.center = NormalizedPoint(x: 0.3, y: 0.25)
        var (original, present) = edited()
        original.canvas.scaling = .fit
        original.textClips = [item]
        present.canvas.scaling = .fit
        present.canvas.aspect = .square
        present.textClips = MosaicRemap.remapped([item], from: original, to: present)
        var base = original
        base.canvas = present.canvas
        let made = MosaicCarry.keepHidden(in: base, original: original, present: present)
        XCTAssertEqual(made.textClips.count, 1, "同じ所に二重に付いた")
        // 縦長(9:16)の絵は、正方形の画面の真ん中に 9/16 の幅で映る
        let moved = try XCTUnwrap(made.textClips.first)
        XCTAssertEqual(moved.center.x, 0.5 + (0.3 - 0.5) * 9 / 16, accuracy: 0.01)
        XCTAssertEqual(moved.center.y, 0.25, accuracy: 0.01)
        XCTAssertEqual(moved.widthRatio, 0.2 * 9 / 16, accuracy: 0.01)

        // 正方形にしてから付けたモザイクも、そのまま同じ絵の上に残る
        original.textClips = []
        base.textClips = []
        let kept = MosaicCarry.keepHidden(in: base, original: original, present: present)
        XCTAssertEqual(try XCTUnwrap(kept.textClips.first).center.x, moved.center.x, accuracy: 0.01)
    }

    /// 重ねた素材の上のモザイクは、素材と一緒に戻る
    func testMosaicOnAWipeIsKeptInARemake() throws {
        let item = mosaicOnWipe(11, 3)
        var (original, present) = edited([item])
        // 作る前は 20 秒から出ていた素材が、できあがりでは 10 秒から出ている
        let old = wipe(20, 6)
        var now = old
        now.start = 10
        original.overlays = [old]
        present.overlays = [now]
        let made = remade(original, as: present).snapshot
        XCTAssertEqual(made.textClips.count, 1)
        let copy = try XCTUnwrap(made.textClips.first)
        XCTAssertEqual(copy.start, 21, accuracy: 0.01)
        XCTAssertEqual(copy.end, 24, accuracy: 0.01)
        for t in stride(from: 11.1, to: 13.9, by: 0.4) {
            let here = try XCTUnwrap(copy.mosaicRect(at: t + 10, in: unit))
            let there = try XCTUnwrap(item.mosaicRect(at: t, in: unit))
            XCTAssertEqual(here.midY, there.midY, accuracy: 0.005, "素材の顔から外れた \(t)")
        }
    }

    /// 顔を隠しているかもしれないスタンプも、同じ絵が映る間に出す
    func testStickerIsKeptInARemake() throws {
        var short = TextClip(text: "😀", start: 9, duration: 3)
        short.isSticker = true
        var whole = TextClip(text: "🐶", start: 0, duration: 30)
        whole.isSticker = true
        let title = TextClip(text: "文字", start: 1, duration: 5)
        let (original, present) = edited([whole, title, short])
        let made = remade(original, as: present).snapshot
        XCTAssertEqual(made.textClips.map(\.text), ["🐶", "😀"], "文字まで写した")
        XCTAssertEqual(made.textClips[0].end, 50, accuracy: 0.01)
        XCTAssertEqual(made.textClips[1].start, 19, accuracy: 0.01)
        XCTAssertEqual(made.textClips[1].end, 22, accuracy: 0.01)
        XCTAssertEqual(MosaicCarry.keepHidden(in: made, original: made, present: present), made)
    }

    private func sticker(_ start: Double, _ duration: Double) -> TextClip {
        var item = TextClip(text: "😀", start: start, duration: duration)
        item.isSticker = true
        return item
    }

    /// スタンプが出ている所
    private func spans(_ snapshot: ProjectSnapshot) -> [[Double]] {
        snapshot.textClips.filter(\.isSticker).sorted { $0.start < $1.start }
            .map { [($0.start * 100).rounded() / 100, ($0.end * 100).rounded() / 100] }
    }

    /// 映像に付けたスタンプは切った間にも出す。数秒の飾りが切れ目にかかっただけなら、切った間には出さない(何分も出たままになっていた)
    func testStickerAcrossACutInARemake() {
        // できあがりの 0〜8 秒は a の 0〜8 秒、8〜20 秒は a の 18〜30 秒
        for (item, expected) in [(sticker(5, 7), [[5.0, 9], [17, 22]]), (sticker(0, 12), [[0, 22]]), (sticker(3, 17), [[3, 30]])] {
            let (original, present) = edited([item])
            let made = remade(original, as: present).snapshot
            XCTAssertEqual(spans(made), expected)
            XCTAssertEqual(Set(made.textClips.map(\.id)).count, made.textClips.count, "同じ番号が 2 つある")
            XCTAssertTrue(made.textClips.contains { $0.id == item.id })
            XCTAssertEqual(MosaicCarry.keepHidden(in: made, original: made, present: present), made, "もう一度行うと増える")
        }
    }

    /// 元からあるスタンプの、出す時間や動きを変えたら、作り直しても変えたとおりに出す。いま映っていない所には、元のとおりに出す
    func testAChangedStickerIsFollowedInARemake() throws {
        var (original, present) = edited()
        let first = sticker(2, 6)
        original.textClips = [first]
        // 後ろの場面(a の 22 秒)までのばした
        present.textClips = [first.timed(from: 2, to: 12)]
        XCTAssertEqual(spans(remade(original, as: present).snapshot), [[2, 9], [17, 22]])

        // 動きを付けた
        present.textClips = [first]
        present.textClips[0].keyframes = [Keyframe(time: 0, center: NormalizedPoint(x: 0.2, y: 0.5), easing: .linear),
                                          Keyframe(time: 6, center: NormalizedPoint(x: 0.8, y: 0.5), easing: .linear)]
        let moved = try XCTUnwrap(remade(original, as: present).snapshot.textClips.first)
        XCTAssertEqual(moved.keyframes.last?.center.x ?? 0, 0.8, accuracy: 0.01)
        XCTAssertEqual(moved.start, 2, accuracy: 0.01)
        XCTAssertEqual(moved.end, 8, accuracy: 0.01)

        // 元は 5〜15 秒。8 秒から先は切ってあり、残った所のスタンプを動かした
        original.textClips = [sticker(5, 10)]
        present.textClips = [original.textClips[0].timed(from: 5, to: 8)]
        XCTAssertEqual(remade(original, as: present).snapshot.textClips, original.textClips, "切って短くなっただけなら、元のまま")
        present.textClips[0].center = NormalizedPoint(x: 0.2, y: 0.3)
        let whole = remade(original, as: present).snapshot
        XCTAssertEqual(spans(whole), [[5, 15]])
        XCTAssertEqual(whole.textClips.first?.center, present.textClips[0].center)
    }

    /// 隠したものが増えた・長くなったときだけ、位置を確かめてもらう
    func testAsksToCheckWhatHides() {
        let look = String(localized: "ステッカーの位置を確かめてください。")
        XCTAssertNil(MosaicCarry.checkHint(before: [], after: []))
        XCTAssertNil(MosaicCarry.checkHint(before: [sticker(1, 5), mosaic(1, 5)], after: [mosaic(1, 9), sticker(3, 2)]))
        XCTAssertEqual(MosaicCarry.checkHint(before: [mosaic(1, 5)], after: [mosaic(1, 5), mosaic(8, 1)]),
                       String(localized: "モザイクの位置を確かめてください。"))
        XCTAssertEqual(MosaicCarry.checkHint(before: [sticker(1, 5)], after: [sticker(1, 8)]), look)
        XCTAssertEqual(MosaicCarry.checkHint(before: [], after: [sticker(1, 8)]), look)
        XCTAssertNil(MosaicCarry.checkHint(before: [], after: [TextClip(text: "文字", start: 0, duration: 5)]))
    }

    // MARK: ワイプの上のモザイク

    /// 右上のワイプ(動画)。中身は元の素材の 5 秒から
    private func wipe(_ start: Double, _ duration: Double) -> OverlayClip {
        var overlay = OverlayClip(url: URL(fileURLWithPath: "/tmp/w.mov"), isImage: false, name: "w",
                                  naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                                  sourceDuration: 60, start: start, duration: duration)
        overlay.sourceStart = 5
        overlay.frame = NormalizedRect(x: 0.6, y: 0.05, width: 0.35, height: 0.35)
        return overlay
    }

    /// ワイプに映った顔のモザイク(少しずつ下へ動く)
    private func mosaicOnWipe(_ start: Double, _ duration: Double) -> TextClip {
        var item = mosaic(start, duration)
        item.widthRatio = 0.1
        item.mosaic?.heightRatio = 0.06
        item.mosaic?.coversOverlays = true
        item.center = NormalizedPoint(x: 0.775, y: 0.15)
        item.keyframes = [Keyframe(time: 0, center: item.center, scale: 1, easing: .linear),
                          Keyframe(time: duration, center: NormalizedPoint(x: 0.775, y: 0.3), scale: 1, easing: .linear)]
        return item
    }

    /// 10 秒のクリップ 2 本と、切れ目(10 秒)をまたぐワイプ
    private func wipeProject(_ overlay: OverlayClip, _ textClips: [TextClip]) -> EditorProject {
        var all = snapshot([clip("a", seconds: 10), clip("b", seconds: 10)], textClips)
        all.overlays = [overlay]
        let project = EditorProject()
        project.restore(all)
        return project
    }

    /// ワイプの素材の同じ秒を、前と同じ所で隠しているか。隠していた秒のうち、まだ映っている所を全部見る
    private func checkWipe(_ project: EditorProject, was item: TextClip, on old: OverlayClip, _ message: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let now = try XCTUnwrap(project.overlays.first, message, file: file, line: line)
        let mosaics = project.textClips.filter { $0.isMosaic }
        XCTAssertEqual(mosaics.count, 1, message, file: file, line: line)
        var checked = 0
        for t in stride(from: item.start + 0.02, to: item.end - 0.02, by: 0.1) {
            let second = old.sourceStart + (t - old.start) * old.speed
            let shown = now.start + (second - now.sourceStart) / now.speed
            guard shown > now.start + 0.01, shown < now.end - 0.01 else { continue }
            let before = try XCTUnwrap(item.mosaicRect(at: t, in: unit), file: file, line: line)
            let after = mosaics.first { $0.start <= shown && $0.end >= shown }?.mosaicRect(at: shown, in: unit)
            XCTAssertEqual(after?.midY ?? -1, before.midY, accuracy: 0.004, "\(message) \(second) 秒", file: file, line: line)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 3, message, file: file, line: line)
    }

    /// 並べ替えても、ワイプのモザイクはワイプと一緒に 1 つのまま動く(前は途中から離れて、ワイプの顔が見えていた)
    func testMosaicOnAWipeMovesWithItWhenClipsAreSwapped() throws {
        for item in [mosaicOnWipe(8, 6), mosaicOnWipe(9, 4), mosaicOnWipe(11, 2)] {
            let old = wipe(8, 6)
            let project = wipeProject(old, [item])
            let layout = project.captureClipLayout()
            project.clips.swapAt(0, 1)
            project.rippleTimelineItems(from: layout)
            try checkWipe(project, was: item, on: old, "並べ替え \(item.start)")
        }
    }

    /// 間に入れても、その場に残るワイプのモザイクは残り、後ろへずれるワイプのモザイクはずれる
    func testMosaicOnAWipeStaysWithItWhenAClipIsPutInBetween() throws {
        for (old, item) in [(wipe(8, 6), mosaicOnWipe(9, 4)), (wipe(8, 6), mosaicOnWipe(11, 2)),
                            (wipe(11, 5), mosaicOnWipe(12, 3))] {
            let project = wipeProject(old, [item])
            project.clips.insert(clip("c", seconds: 5), at: 1)
            project.insertTimelineGap(at: 10, length: 5)
            try checkWipe(project, was: item, on: old, "間に入れる \(old.start) \(item.start)")
        }
    }

    /// 下の映像を詰めても、ワイプの中身は続いて流れる。モザイクも中身に合わせる
    func testMosaicOnAWipeFollowsThePictureWhenTimeIsRemoved() throws {
        for (from, to) in [(10.0, 11.0), (7.0, 9.0), (2.0, 4.0), (13.0, 15.0)] {
            let old = wipe(8, 6)
            let item = mosaicOnWipe(8.5, 5)
            let project = wipeProject(old, [item])
            project.removeTimelineRange(from: from, to: to)
            try checkWipe(project, was: item, on: old, "\(from)〜\(to) 秒を詰める")
        }
        // 隠していた所が、ワイプごと切られた
        let gone = wipeProject(wipe(8, 6), [mosaicOnWipe(12.5, 1.5)])
        gone.removeTimelineRange(from: 12, to: 16)
        XCTAssertEqual(gone.overlays.count, 1)
        XCTAssertTrue(gone.textClips.isEmpty, "映っていない所のモザイクが残った")
    }

    /// クリップの終わりを縮めたときも、ワイプの中身に合わせる
    func testMosaicOnAWipeFollowsThePictureWhenAClipIsTrimmed() throws {
        let old = wipe(8, 6)
        let item = mosaicOnWipe(8.5, 5)
        let project = wipeProject(old, [item])
        let layout = project.captureClipLayout()
        project.clips[0].endTime = 9
        project.rippleTimelineItems(from: layout)
        try checkWipe(project, was: item, on: old, "縮める")
    }

    /// 下の映像をゆっくりにしてワイプが長く映るときは、続きの絵も隠す
    func testMosaicReachesTheEndWhenTheWipeGetsLonger() throws {
        let old = wipe(2, 4)
        let item = mosaicOnWipe(3, 3)
        let project = wipeProject(old, [item])
        let layout = project.captureClipLayout()
        project.clips[0].speed = 0.5
        project.rippleTimelineItems(from: layout)
        try checkWipe(project, was: item, on: old, "ゆっくりにする")
        let now = try XCTUnwrap(project.overlays.first)
        XCTAssertGreaterThan(now.duration, 7)
        XCTAssertEqual(project.textClips.first?.end ?? 0, now.end, accuracy: 0.02, "長くなった分の顔が見えている")
    }

    /// 画面いっぱいに重ねた画像。まわりだけに絵がある(まん中は透けている)か、全部に絵がある
    private func picture(_ name: String, hasHole: Bool) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: 90, height: 160)
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if hasHole { context.cgContext.clear(CGRect(x: 15, y: 25, width: 60, height: 110)) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 画面いっぱいに重ねた枠の飾りの下の顔は、映像に付いたモザイクとして写す。スクリーンショットの上のモザイクは、その画像のもの
    func testMosaicUnderASeeThroughFrameBelongsToTheFootage() throws {
        let frame = try picture("frame.png", hasHole: true)
        let screenshot = try picture("shot.png", hasHole: false)
        func copies(_ url: URL, _ change: (inout OverlayClip) -> Void = { _ in }) -> Int {
            var overlay = OverlayClip(url: url, isImage: true, name: "f",
                                      naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                                      sourceDuration: 3600, start: 0, duration: 10)
            change(&overlay)
            var item = mosaic(2, 4)
            item.mosaic?.coversOverlays = true
            var all = snapshot([clip("a", seconds: 10)], [item])
            all.overlays = [overlay]
            return MosaicCarry.copies(in: all, from: 0, to: 10, shift: 10).count
        }
        XCTAssertEqual(copies(frame), 1, "枠の飾りの下の顔が、写した映像で見えてしまう")
        XCTAssertEqual(copies(screenshot), 0)
        XCTAssertEqual(copies(screenshot) { $0.opacity = 0.5 }, 1)
        XCTAssertEqual(copies(screenshot) { $0.backgroundRemoval.mode = .auto }, 1)
        // 小さく重ねた画像も、モザイクの所に絵があるかで決める
        let small = NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        XCTAssertEqual(copies(screenshot) { $0.frame = small }, 0)
        XCTAssertEqual(copies(frame) { $0.frame = small }, 1)
        // ゆっくり寄る画像は、そのとき映している範囲で見る(枠の線の上は絵がある)
        XCTAssertTrue(ImageClearness.isClear(frame, at: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(ImageClearness.isClear(frame, at: CGPoint(x: 0.05, y: 0.5)))
        XCTAssertFalse(ImageClearness.isClear(frame, at: CGPoint(x: 0.5, y: 0.05)))
        XCTAssertFalse(ImageClearness.isClear(URL(fileURLWithPath: "/tmp/none.png"), at: CGPoint(x: 0.5, y: 0.5)))
    }

    // MARK: 1 つのままにするとき

    /// 前後が離れないなら、1 つのモザイクのまま(細かく分けない)
    func testTrimmedClipKeepsOneMosaic() {
        let project = makeProject([clip("a", seconds: 10), clip("b", seconds: 10)], [mosaic(8, 6)])
        let layout = project.captureClipLayout()
        project.clips[0].endTime = 9
        project.rippleTimelineItems(from: layout)
        XCTAssertEqual(project.textClips.filter { $0.isMosaic }.count, 1)
        check(project, from: 8, to: 13, hidden: true, "詰めたあとに顔が見えている")
    }

    // MARK: つなぎの前後

    /// 話を消さないつなぎ方では、切り替わりの前後にクリップの外側の映像が見えるので、その間も隠す
    func testMosaicReachesOverTheTransition() throws {
        var a = clip("a", seconds: 20)
        a.endTime = 10
        a.transition.type = .dissolve
        a.transition.duration = 1
        XCTAssertTrue(a.transition.keepsContent)
        let b = clip("b", seconds: 10)
        let untilCut = mosaic(5, 5)
        var fromCut = movingMosaic()
        fromCut.start = 10
        let far = mosaic(2, 2)
        let all = snapshot([a, b], [untilCut, fromCut, far])
        let layout = CompositionBuilder.timelineLayout(for: all)
        XCTAssertEqual(layout[1].start, 10, accuracy: 0.001)
        let drawn = MosaicCarry.coveringTransitions(all.textClips, in: all, layout: layout)
        XCTAssertEqual(drawn[0].start, 5, accuracy: 0.001)
        XCTAssertEqual(drawn[0].end, 10.5, accuracy: 0.01, "切れ目のあとに、前のクリップの顔が見える")
        XCTAssertEqual(drawn[1].start, 9.5, accuracy: 0.01, "切れ目の前に、次のクリップの顔が見える")
        XCTAssertEqual(drawn[1].end, 16, accuracy: 0.01)
        XCTAssertEqual(drawn[2], far)
        // 広げても、動きは元のまま
        for t in [10.0, 12, 15] {
            let here = try XCTUnwrap(drawn[1].mosaicRect(at: t, in: unit))
            let there = try XCTUnwrap(fromCut.mosaicRect(at: t, in: unit))
            XCTAssertEqual(here.midX, there.midX, accuracy: 0.001)
        }
    }

    /// 切った所を隠してあって、効果の間だけそこが見えてしまうなら、ふつうに切り替える
    func testEffectsDoNotUncoverWhatWasHidden() {
        let a = clip("a", seconds: 20), b = clip("b", seconds: 20)
        /// 元の作品では a が 0〜20 秒、b が 20〜40 秒。効果の間だけ見えるのは、a の 10〜10.25 秒と b の 4.75〜5 秒
        func keepsEffect(_ items: [TextClip]) -> Bool {
            var first = a, second = b
            first.endTime = 10
            second.startTime = 5
            first.transition = ClipTransition(type: .dissolve, duration: 0.5)
            var clips = [first, second]
            MosaicCarry.removeRevealingEffects(from: &clips, known: [snapshot([a, b], items)])
            return clips[0].transition.isActive
        }
        XCTAssertTrue(keepsEffect([]))
        XCTAssertTrue(keepsEffect([mosaic(12, 3), mosaic(5, 4)]))
        XCTAssertFalse(keepsEffect([mosaic(10.1, 2)]), "前のクリップの続きの顔が見える")
        XCTAssertFalse(keepsEffect([mosaic(23, 1.9)]), "次のクリップの手前の顔が見える")
        // 切れ目まで続いていれば、効果の間も、のばして隠す
        XCTAssertTrue(keepsEffect([mosaic(8, 4)]))
        XCTAssertTrue(keepsEffect([mosaic(23, 4)]))
        // スタンプはのばさないので、どちらの場面にも出ているときだけ
        XCTAssertFalse(keepsEffect([sticker(8, 4)]))
        XCTAssertFalse(keepsEffect([sticker(10.1, 1)]))
        XCTAssertTrue(keepsEffect([sticker(0, 40)]))
        XCTAssertTrue(keepsEffect([sticker(8, 2)]))
    }

    /// 顔が映り始める手前まで切ったとき
    func testCuttingUpToAHiddenFaceRemovesTheEffect() {
        func keepsEffect(_ item: TextClip) -> Bool {
            var a = clip("a", seconds: 20)
            a.transition = ClipTransition(type: .dissolve, duration: 0.5)
            let project = makeProject([a, clip("b", seconds: 10)], [item])
            XCTAssertEqual(project.removeOutputRanges([(start: 15, end: 20)]), 5, accuracy: 0.01)
            XCTAssertEqual(project.clips.map(\.endTime), [15, 10])
            return project.clips[0].transition.isActive
        }
        XCTAssertFalse(keepsEffect(mosaic(15.1, 2)))
        XCTAssertFalse(keepsEffect(sticker(15.1, 2)))
        XCTAssertTrue(keepsEffect(mosaic(14, 4)))
        XCTAssertTrue(keepsEffect(mosaic(2, 4)))
    }

    /// 前の回に切った所に隠してあった顔は、前の作品にしか残っていない。続けて直しても、効果の間に見せない
    func testFacesHiddenInAnEarlierRoundStayHidden() {
        let a = clip("a", seconds: 20), b = clip("b", seconds: 10), c = clip("c", seconds: 10)
        var first = a, middle = b, last = c
        first.endTime = 10
        last.startTime = 3
        first.transition = ClipTransition(type: .dissolve, duration: 0.5)
        middle.transition = first.transition
        var present = snapshot([first, middle, last], [])
        // 元の作品では、a が 0〜20 秒、c が 30〜40 秒。c の 1〜2.9 秒の顔を隠してあった
        func effects(_ items: [TextClip]) -> [Bool] {
            present.autoEditReport = AutoEditReport(original: snapshot([a, b, c], items))
            var clips = present.clips
            MosaicCarry.removeRevealingEffects(from: &clips, known: MosaicCarry.states(of: present))
            return clips.map(\.transition.isActive)
        }
        XCTAssertEqual(effects([]), [true, true, false])
        XCTAssertEqual(effects([mosaic(10.1, 2)]), [false, true, false])
        XCTAssertEqual(effects([mosaic(10.1, 2), mosaic(31, 1.9)]), [false, false, false])

        // 手で切ったときに見るのは、切ってできたつなぎ目だけ(ほかの所の効果は、自分で付けたもの)
        XCTAssertEqual(effects([mosaic(8.1, 1), mosaic(31, 1.9)]), [true, false, false])
        let project = EditorProject()
        project.restore(present)
        XCTAssertEqual(project.removeOutputRanges([(start: 8, end: 10)]), 2, accuracy: 0.01)
        XCTAssertEqual(project.clips.map(\.endTime), [8, 10, 10])
        XCTAssertEqual(project.clips.map(\.transition.isActive), [false, true, false])
    }

    // MARK: もう隠れているか

    func testHalfHiddenFaceIsNotCalledHidden() {
        let canvas = CGSize(width: 1080, height: 1920)
        let face = NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.12)
        func item(_ width: Double, _ height: Double, x: Double = 0.5) -> TextClip {
            var item = mosaic(0, 5)
            item.center = NormalizedPoint(x: x, y: 0.46)
            item.widthRatio = width
            item.mosaic?.heightRatio = height
            return item
        }
        func covered(_ items: [TextClip], at time: Double = 1) -> Bool {
            FaceMosaicPlanner.isCovered(face, time: time, by: items, onOverlay: false, canvas: canvas)
        }
        // 自動でかけた大きさ(顔の幅の 1.35 倍・高さの 1.5 倍)なら隠れている
        XCTAssertTrue(covered([item(0.27, 0.18)]))
        // 前は「もうモザイクがかかっています」と伝えていた: 顔の 7 割の大きさ・半分ずれている
        XCTAssertFalse(covered([item(0.14, 0.084)]))
        XCTAssertFalse(covered([item(0.27, 0.18, x: 0.6)]))
        // 2 つ合わせて隠れている
        XCTAssertTrue(covered([item(0.27, 0.18, x: 0.45), item(0.27, 0.18, x: 0.55)]))
        // 出ていない時間・モザイクなし
        XCTAssertFalse(covered([item(0.27, 0.18)], at: 9))
        XCTAssertFalse(covered([]))
    }

    /// 回したモザイクは、回した形で調べる
    func testRotatedMosaicIsCheckedAsShown() {
        let canvas = CGSize(width: 1000, height: 1000)
        var item = mosaic(0, 5)
        item.widthRatio = 0.4
        item.mosaic?.heightRatio = 0.1
        item.mosaic?.shape = .rectangle
        XCTAssertTrue(item.mosaicCovers(CGPoint(x: 650, y: 500), at: 1, in: canvas))
        XCTAssertFalse(item.mosaicCovers(CGPoint(x: 500, y: 650), at: 1, in: canvas))
        item.rotation = 90
        XCTAssertFalse(item.mosaicCovers(CGPoint(x: 650, y: 500), at: 1, in: canvas))
        XCTAssertTrue(item.mosaicCovers(CGPoint(x: 500, y: 650), at: 1, in: canvas))
        // 楕円の角は隠れていない
        item.rotation = 0
        item.mosaic?.shape = .ellipse
        XCTAssertFalse(item.mosaicCovers(CGPoint(x: 690, y: 545), at: 1, in: canvas))
    }
}
