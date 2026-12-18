import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class ReferenceCaptionRulesTests: XCTestCase {

    private func hit(
        _ frame: Int,
        key: Int,
        x: Double = 0.5,
        y: Double = 0.72,
        height: Double = 0.04,
        confidence: Double = 0.88,
        color: SubtitleColor? = .white
    ) -> ReferenceCaptionHit {
        ReferenceCaptionHit(
            frame: frame,
            textKey: key,
            x: x,
            y: y,
            width: 0.55,
            height: height,
            confidence: confidence,
            color: color
        )
    }

    func testSampleCountIsLimited() {
        let times = ReferenceCaptionRules.sampleTimes(duration: 600)

        XCTAssertEqual(times.count, 24)
        XCTAssertTrue(times.allSatisfy { $0 > 0 && $0 < 600 })
    }

    func testBadDurationDoesNotProduceSamples() {
        XCTAssertTrue(
            ReferenceCaptionRules.sampleTimes(duration: 0).isEmpty
        )
        XCTAssertTrue(
            ReferenceCaptionRules.sampleTimes(duration: .nan).isEmpty
        )
        XCTAssertTrue(
            ReferenceCaptionRules.sampleTimes(duration: .infinity).isEmpty
        )
    }

    func testVeryShortVideoHasFewSamples() {
        let times = ReferenceCaptionRules.sampleTimes(duration: 1)
        XCTAssertEqual(times.count, 3)
    }

    func testFixedLogoIsIgnored() {
        let fixed = (0..<15).map {
            hit($0, key: 100)
        }

        XCTAssertNil(ReferenceCaptionRules.best(fixed))
    }

    func testOneFrameDoesNotCountAsMany() {
        let items = (0..<8).map {
            hit(0, key: $0)
        }

        XCTAssertNil(ReferenceCaptionRules.best(items))
    }

    func testDifferentPositionsAreNotMerged() {
        let items = [
            hit(0, key: 1, y: 0.2),
            hit(1, key: 2, y: 0.5),
            hit(2, key: 3, y: 0.8)
        ]

        XCTAssertNil(ReferenceCaptionRules.best(items))
    }

    func testSmallPositionErrorsDoNotSplitCaption() throws {
        let items = [
            hit(0, key: 1, y: 0.699),
            hit(1, key: 2, y: 0.701),
            hit(2, key: 3, y: 0.713),
            hit(3, key: 4, y: 0.715)
        ]

        let result = try XCTUnwrap(
            ReferenceCaptionRules.best(items)
        )

        XCTAssertEqual(result.frameCount, 4)
        XCTAssertEqual(result.y, 0.707, accuracy: 0.001)
    }

    func testChangingCaptionWinsOverLogo() throws {
        let logo = (0..<12).map {
            hit($0, key: 42, x: 0.8, y: 0.1)
        }

        let subtitles = (0..<8).map {
            hit($0, key: $0, y: 0.75)
        }

        let result = try XCTUnwrap(
            ReferenceCaptionRules.best(logo + subtitles)
        )

        XCTAssertEqual(result.y, 0.75, accuracy: 0.001)
        XCTAssertTrue(result.reliable)
    }

    func testLowConfidenceIsIgnored() {
        let items = (0..<8).map {
            hit($0, key: $0, confidence: 0.2)
        }

        XCTAssertNil(ReferenceCaptionRules.best(items))
    }

    func testDifferentColorsDoNotGiveFalseMajority() {
        XCTAssertNil(
            ReferenceCaptionRules.commonColor(
                [.white, .yellow, .cyan, .black]
            )
        )
    }

    func testCommonColor() {
        XCTAssertEqual(
            ReferenceCaptionRules.commonColor(
                [.yellow, .yellow, .white]
            ),
                .yellow
        )
    }

    func testPixelColors() {
        XCTAssertEqual(
            ReferenceCaptionRules.pixelColor(
                red: 255, green: 255, blue: 255
            ),
                .white
        )

        XCTAssertEqual(
            ReferenceCaptionRules.pixelColor(
                red: 255, green: 215, blue: 25
            ),
                .yellow
        )

        XCTAssertEqual(
            ReferenceCaptionRules.pixelColor(
                red: 100, green: 230, blue: 255
            ),
                .cyan
        )

        XCTAssertEqual(
            ReferenceCaptionRules.pixelColor(
                red: 10, green: 10, blue: 10
            ),
                .black
        )

        XCTAssertNil(
            ReferenceCaptionRules.pixelColor(
                red: 220, green: 30, blue: 60
            )
        )
    }

    func testAspect() {
        XCTAssertEqual(
            ReferenceCaptionRules.aspect(width: 1080, height: 1920),
                .portrait9x16
        )

        XCTAssertEqual(
            ReferenceCaptionRules.aspect(width: 1920, height: 1080),
                .landscape16x9
        )

        XCTAssertEqual(
            ReferenceCaptionRules.aspect(width: 1080, height: 1080),
                .square
        )

        XCTAssertEqual(
            ReferenceCaptionRules.aspect(width: 1080, height: 1350),
                .portrait4x5
        )

        XCTAssertEqual(
            ReferenceCaptionRules.aspect(width: 0, height: 0),
                .original
        )
    }

    func testPortraitSizeUsesShortSide() {
        let size = ReferenceCaptionRules.sizeRatio(
            height: 0.035,
            widthPixels: 1080,
            heightPixels: 1920
        )

        XCTAssertEqual(size, 0.06222, accuracy: 0.0001)
    }

    func testSizeIsClamped() {
        let size = ReferenceCaptionRules.sizeRatio(
            height: 0.8,
            widthPixels: 1080,
            heightPixels: 1920
        )

        XCTAssertEqual(size, SubtitleStyle.sizeRange.upperBound)
    }

    func testPositionUsesCenterOffset() throws {
        let items = (0..<8).map {
            hit($0, key: $0, x: 0.48, y: 0.78)
        }

        let found = try XCTUnwrap(
            ReferenceCaptionRules.best(items)
        )

        let style = ReferenceCaptionRules.style(
            result: found,
            width: 1080,
            height: 1920
        )

        XCTAssertEqual(style.position, .center)
        XCTAssertEqual(style.offsetY, 0.28, accuracy: 0.0001)
        XCTAssertEqual(style.offsetX, -0.02, accuracy: 0.0001)
    }

    func testReferencePatternDoesNotForceMusicOff() {
        let item = ReferenceCaptionRules.makePattern(
            name: "test",
            style: SubtitleStyle(),
            aspect: .portrait9x16
        )

        XCTAssertEqual(item.captionOnly, true)
        XCTAssertNil(item.settingsForNewMaterial().wantsMusic)
        XCTAssertTrue(item.settingsForNewMaterial().applyLook)
    }

    func testReferencePatternPreservesNewMusicVolume() {
        let item = ReferenceCaptionRules.makePattern(
            name: "test",
            style: SubtitleStyle(),
            aspect: .portrait9x16
        )

        var audio = AudioSettings()
        audio.bgmVolume = 0.22

        var source = ProjectSnapshot(
            clips: [],
            subtitles: [],
            subtitleStyle: SubtitleStyle(),
            audio: audio,
            canvas: CanvasSettings()
        )

        item.prepareNewMaterial(&source)

        XCTAssertEqual(source.audio.bgmVolume, 0.22, accuracy: 0.001)
    }

    func testReferencePatternDoesNotSaveRecognizedText() throws {
        let item = ReferenceCaptionRules.makePattern(
            name: "test",
            style: SubtitleStyle(),
            aspect: .portrait9x16
        )

        let data = try JSONEncoder().encode(item)

        let decoded = try JSONDecoder().decode(
            VideoPattern.self,
            from: data
        )

        XCTAssertEqual(decoded.captionOnly, true)
        XCTAssertTrue(decoded.settings.titleText.isEmpty)
        XCTAssertNil(decoded.text)
        XCTAssertNil(decoded.settings.planHints)
    }

    func testOldPatternWithoutCaptionOnlyLoads() throws {
        let source = ProjectSnapshot(
            clips: [],
            subtitles: [],
            subtitleStyle: SubtitleStyle(),
            audio: AudioSettings(),
            canvas: CanvasSettings()
        )

        let item = VideoPattern(source: source, name: "old")
        let data = try JSONEncoder().encode(item)

        let decoded = try JSONDecoder().decode(
            VideoPattern.self,
            from: data
        )

        XCTAssertNil(decoded.captionOnly)
    }
}
