import XCTest
@testable import VideoEditor

final class AudioFileImportTests: XCTestCase {
    func testSplitKeepsOrder() {
        let urls = ["a.MOV", "voice.wav", "b.jpg", "song.MP3", "c.m4a", "d.mp4", "e.WAVE"].map { URL(fileURLWithPath: "/tmp/" + $0) }
        let parts = AudioFileImport.split(urls)
        XCTAssertEqual(parts.audio.map(\.lastPathComponent), ["voice.wav", "song.MP3", "c.m4a", "e.WAVE"])
        XCTAssertEqual(parts.other.map(\.lastPathComponent), ["a.MOV", "b.jpg", "d.mp4"])
    }

    func testMoviesAndPhotosAreNotAudio() {
        for name in ["clip.mov", "clip.mp4", "clip.m4v", "photo.heic", "photo.png", "anim.gif", "noextension"] {
            XCTAssertFalse(AudioFileImport.isAudio(URL(fileURLWithPath: "/tmp/" + name)), name)
        }
        for name in ["a.wav", "a.aiff", "a.caf", "a.flac", "a.aac"] {
            XCTAssertTrue(AudioFileImport.isAudio(URL(fileURLWithPath: "/tmp/" + name)), name)
        }
    }

    func testStartsFollowEachOther() {
        XCTAssertEqual(AudioFileImport.starts(from: 3, durations: [2, 5, 1]), [3, 5, 10])
        XCTAssertEqual(AudioFileImport.starts(from: -1, durations: [2]), [0])
        XCTAssertTrue(AudioFileImport.starts(from: 3, durations: []).isEmpty)
    }
}
