import XCTest
@testable import VideoEditor

final class SafeAreaCheckTests: XCTestCase {
    private let zones = SafeAreaCheck.Zones(top: 0.1, bottom: 0.2, right: 0.15, rightFrom: 0.5)

    private func item(_ kind: SafeAreaCheck.Item.Kind, _ time: Double, _ rect: CGRect, _ text: String = "文字") -> SafeAreaCheck.Item {
        SafeAreaCheck.Item(kind: kind, time: time, text: text, rect: rect)
    }

    func testOnlyNearlyNineBySixteenCounts() {
        XCTAssertTrue(SafeAreaCheck.isVertical(CGSize(width: 1080, height: 1920)))
        XCTAssertFalse(SafeAreaCheck.isVertical(CGSize(width: 1080, height: 1350)))
        XCTAssertFalse(SafeAreaCheck.isVertical(CGSize(width: 1920, height: 1080)))
        XCTAssertFalse(SafeAreaCheck.isVertical(.zero))
    }

    func testTextInTheMiddleIsFine() {
        XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.1), zones: zones).isEmpty)
    }

    func testBottomCaptionOverlaps() {
        XCTAssertEqual(SafeAreaCheck.areas(CGRect(x: 0.1, y: 0.85, width: 0.8, height: 0.08), zones: zones), [.bottom])
    }

    func testSmallTouchIsIgnoredButRealOverlapIsNot() {
        // 下の範囲(0.8 から)に 3% だけ入る → 知らせない
        XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 0.1, y: 0.703, width: 0.5, height: 0.1), zones: zones).isEmpty)
        // 30% 入る → 知らせる
        XCTAssertEqual(SafeAreaCheck.areas(CGRect(x: 0.1, y: 0.73, width: 0.5, height: 0.1), zones: zones), [.bottom])
    }

    func testRightButtonColumnOnlyBelowItsStart() {
        XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 0.8, y: 0.2, width: 0.2, height: 0.1), zones: zones).isEmpty)
        XCTAssertEqual(SafeAreaCheck.areas(CGRect(x: 0.8, y: 0.55, width: 0.2, height: 0.1), zones: zones), [.right])
    }

    func testTopAndPartsOutsideTheScreen() {
        XCTAssertEqual(SafeAreaCheck.areas(CGRect(x: 0.2, y: -0.05, width: 0.5, height: 0.12), zones: zones), [.top])
        XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 2, y: 2, width: 0.5, height: 0.1), zones: zones).isEmpty)
        XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 0.2, y: 0.4, width: 0, height: 0), zones: zones).isEmpty)
    }

    func testCaptionsAreGroupedAndTextsAreListedOneByOne() {
        let low = CGRect(x: 0.1, y: 0.85, width: 0.8, height: 0.08)
        let fine = CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.08)
        let rows = SafeAreaCheck.rows([
            item(.caption, 9, low), item(.caption, 3, low), item(.caption, 5, fine),
            item(.text, 20, low, "商品名\nはこちら"), item(.text, 1, fine),
        ], zones: zones)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].id, "caption-bottom")
        XCTAssertEqual(rows[0].time, 3)
        XCTAssertEqual(rows[1].title, "「商品名 はこちら」")
        XCTAssertEqual(rows[1].time, 20)
    }

    func testTextRowsAreCapped() {
        let low = CGRect(x: 0.1, y: 0.85, width: 0.8, height: 0.08)
        let many = (0..<30).map { item(.text, Double($0), low) }
        XCTAssertEqual(SafeAreaCheck.rows(many, zones: zones).count, SafeAreaCheck.textLimit)
    }

    func testMovingOrRotatedTextMeansTheCheckIsPartial() {
        var s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        s.textClips = [TextClip(text: "まっすぐ", start: 0)]
        XCTAssertFalse(SafeAreaCheck.isPartial(s))
        var turned = TextClip(text: "ななめ", start: 1)
        turned.rotation = 20
        s.textClips.append(turned)
        XCTAssertTrue(SafeAreaCheck.isPartial(s))
    }

    func testEveryPlatformHasSensibleZones() {
        for p in SafeAreaCheck.Platform.allCases {
            let z = p.zones
            XCTAssertTrue(z.top > 0 && z.top < 0.3)
            XCTAssertTrue(z.bottom > 0 && z.bottom < 0.4)
            XCTAssertTrue(z.rect(.right).height > 0)
            XCTAssertTrue(SafeAreaCheck.areas(CGRect(x: 0.15, y: 0.4, width: 0.5, height: 0.08), zones: z).isEmpty)
        }
    }
}
