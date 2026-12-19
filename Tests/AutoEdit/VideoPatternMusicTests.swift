import XCTest
@testable import VideoEditor

final class VideoPatternMusicTests: XCTestCase {
    private var root: URL!
    private var store: URL { root.appendingPathComponent("Music", isDirectory: true) }
    private var media: URL { root.appendingPathComponent("Media", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-style-music-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func empty() -> ProjectSnapshot {
        ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    private func projectWithSong() throws -> ProjectSnapshot {
        let song = media.appendingPathComponent("usual.MP3")
        try Data([1, 2, 3, 4]).write(to: song)
        var s = empty()
        s.audio.bgmURL = song
        s.audio.bgmName = "Morning"
        s.audio.bgmSourceStart = 12
        return s
    }

    func testCaptureCopiesTheSongAndApplyPutsItInANewProject() throws {
        let id = UUID()
        let saved = try XCTUnwrap(
            VideoPatternMusic.capture(from: try projectWithSong(), patternID: id, directory: store)
        )
        XCTAssertEqual(saved.file, id.uuidString + ".mp3")
        XCTAssertEqual(saved.name, "Morning")
        XCTAssertEqual(saved.start, 12)

        // 元の作品の曲が消えても、型の曲は残る
        try FileManager.default.removeItem(at: media.appendingPathComponent("usual.MP3"))

        var fresh = empty()
        XCTAssertTrue(VideoPatternMusic.apply(saved, to: &fresh, directory: store, media: media))
        let url = try XCTUnwrap(fresh.audio.bgmURL)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3, 4]))
        XCTAssertEqual(fresh.audio.bgmName, "Morning")
        XCTAssertEqual(fresh.audio.bgmSourceStart, 12)
        XCTAssertTrue(VideoPatternMusic.uses(saved, in: fresh))

        // 2 本目でも同じファイルを使い、増やさない
        var second = empty()
        XCTAssertTrue(VideoPatternMusic.apply(saved, to: &second, directory: store, media: media))
        XCTAssertEqual(second.audio.bgmURL, url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.path).count, 1)
    }

    func testApplyNeverReplacesMusicTheProjectAlreadyHas() throws {
        let saved = try XCTUnwrap(
            VideoPatternMusic.capture(from: try projectWithSong(), patternID: UUID(), directory: store)
        )
        var busy = try projectWithSong()
        let before = busy
        XCTAssertFalse(VideoPatternMusic.apply(saved, to: &busy, directory: store, media: media))
        XCTAssertEqual(busy, before)
    }

    func testMissingOrUnsafeFilesAreIgnored() throws {
        var fresh = empty()
        let gone = VideoPatternSong(file: "nothing.mp3", name: nil, start: 0)
        XCTAssertFalse(VideoPatternMusic.apply(gone, to: &fresh, directory: store, media: media))
        let outside = VideoPatternSong(file: "../Media/usual.MP3", name: nil, start: 0)
        _ = try projectWithSong()
        XCTAssertFalse(VideoPatternMusic.apply(outside, to: &fresh, directory: store, media: media))
        XCTAssertNil(fresh.audio.bgmURL)
        XCTAssertNil(VideoPatternMusic.capture(from: empty(), patternID: UUID(), directory: store))
    }

    func testStripRemovesOnlyTheStyleSong() throws {
        let saved = try XCTUnwrap(
            VideoPatternMusic.capture(from: try projectWithSong(), patternID: UUID(), directory: store)
        )
        var fresh = empty()
        XCTAssertTrue(VideoPatternMusic.apply(saved, to: &fresh, directory: store, media: media))
        VideoPatternMusic.strip(saved, from: &fresh)
        XCTAssertNil(fresh.audio.bgmURL)
        XCTAssertNil(fresh.audio.bgmName)

        var own = try projectWithSong()
        let before = own
        VideoPatternMusic.strip(saved, from: &own)
        XCTAssertEqual(own, before)
    }

    func testRemoveDeletesTheSavedCopy() throws {
        let saved = try XCTUnwrap(
            VideoPatternMusic.capture(from: try projectWithSong(), patternID: UUID(), directory: store)
        )
        VideoPatternMusic.remove(saved, directory: store)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.appendingPathComponent(saved.file).path
        ))
    }
}
