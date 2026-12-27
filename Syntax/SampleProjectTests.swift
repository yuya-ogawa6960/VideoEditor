import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class SampleProjectTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-sample-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCaptionsStayInsideTheirSceneAndNeverOverlap() {
        let count = SampleProject.scenes.count
        XCTAssertEqual(count, 4)

        var previousEnd = 0.0
        for index in 0..<count {
            let range = SampleProject.captionRange(index)
            let sceneStart = Double(index) * SampleProject.sceneSeconds
            XCTAssertGreaterThanOrEqual(range.lowerBound, sceneStart)
            XCTAssertLessThanOrEqual(range.upperBound, sceneStart + SampleProject.sceneSeconds)
            XCTAssertGreaterThan(range.upperBound - range.lowerBound, 1)
            XCTAssertGreaterThanOrEqual(range.lowerBound, previousEnd)
            previousEnd = range.upperBound
        }

        XCTAssertEqual(Set((0..<count).map(SampleProject.fileName)).count, count)
        XCTAssertFalse(SampleProject.scenes.contains { $0.caption.isEmpty })
    }

    func testImagesAreDrawnOnceAndReused() throws {
        let first = try XCTUnwrap(SampleProject.prepareImages(in: directory))
        XCTAssertEqual(first.count, SampleProject.scenes.count)

        for url in first {
            let size = try XCTUnwrap(MediaStore.imagePixelSize(of: url))
            XCTAssertEqual(size.width, SampleProject.imageSize.width, accuracy: 1)
            XCTAssertEqual(size.height, SampleProject.imageSize.height, accuracy: 1)
            XCTAssertTrue(MediaStore.isImageFile(url))
        }

        // 2 回目は同じファイルを使う(中身を書き換えない)
        let marker = Data([1, 2, 3])
        try marker.write(to: first[0])
        let second = try XCTUnwrap(SampleProject.prepareImages(in: directory))
        XCTAssertEqual(second, first)
        XCTAssertEqual(try Data(contentsOf: first[0]), marker)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).count,
            SampleProject.scenes.count
        )
    }

    func testSnapshotIsAPlayableVerticalProjectWithCaptions() throws {
        let images = (0..<SampleProject.scenes.count).map {
            directory.appendingPathComponent(SampleProject.fileName($0))
        }
        let snapshot = try XCTUnwrap(SampleProject.snapshot(images: images, thumbnails: false))

        XCTAssertEqual(snapshot.clips.count, 4)
        XCTAssertEqual(snapshot.canvas.aspect, .portrait9x16)
        XCTAssertEqual(snapshot.totalDuration, 12, accuracy: 0.001)
        XCTAssertTrue(snapshot.clips.allSatisfy { $0.isStill && !$0.hasAudio })
        XCTAssertEqual(snapshot.clips.map { $0.url.lastPathComponent },
                       (0..<4).map(SampleProject.fileName))

        XCTAssertEqual(snapshot.subtitles.count, 4)
        XCTAssertEqual(snapshot.subtitles.map(\.text), SampleProject.scenes.map(\.caption))
        XCTAssertTrue(snapshot.subtitles.allSatisfy { $0.end <= 12 && $0.end > $0.start })

        XCTAssertEqual(snapshot.textClips.count, 1)
        XCTAssertEqual(snapshot.textClips.first?.text, SampleProject.heading)

        // 写真・音楽・AI に関わるものは入れない
        XCTAssertNil(snapshot.audio.bgmURL)
        XCTAssertNil(snapshot.autoEditReport)
        XCTAssertNil(snapshot.sponsorBrief)
    }

    /// 写真のうしろに敷く黒い映像。組み立てを途中でやめても、使っているものを消したり、短いまま残したりしない
    func testStoppingABuildKeepsTheBlackPicture() async throws {
        let made = await CompositionPlaceholder.blackVideoURL()
        let url = try XCTUnwrap(made)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await CompositionBuilder.loadPlaceholderSource()
        }.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        CompositionPlaceholder.discard(url)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await CompositionPlaceholder.blackVideoURL()
        }.value
        let source = await CompositionBuilder.loadPlaceholderSource()
        XCTAssertGreaterThan(try XCTUnwrap(source).timeRange.duration.seconds, 0.85)
    }

    func testSnapshotNeedsEveryImage() {
        XCTAssertNil(SampleProject.snapshot(images: [], thumbnails: false))
        XCTAssertNil(SampleProject.snapshot(
            images: [directory.appendingPathComponent(SampleProject.fileName(0))],
            thumbnails: false
        ))
    }
}
