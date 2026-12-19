import XCTest
@testable import VideoEditor

final class VideoPatternExportTests: XCTestCase {
    private func snapshot(_ canvas: CanvasSettings = CanvasSettings()) -> ProjectSnapshot {
        ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                        audio: AudioSettings(), canvas: canvas)
    }

    private func custom() -> CanvasSettings {
        var canvas = CanvasSettings()
        canvas.resolution = .fhd1080
        canvas.quality = .high
        canvas.frameRate = 60
        canvas.codec = .hevc
        canvas.fileFormat = .mov
        canvas.burnInSubtitles = false
        canvas.bitrateMbps = 24
        canvas.audioBitrateKbps = 256
        return canvas
    }

    func testANewStyleRemembersTheExportSettings() {
        let pattern = VideoPattern(source: snapshot(custom()), name: "型")
        XCTAssertEqual(pattern.export, VideoPatternExport(custom()))
    }

    func testApplyingChangesExportSettingsButNotTheFrame() {
        var target = CanvasSettings()
        target.aspect = .portrait9x16
        target.scaling = .fill
        target.preserveHDR = true

        let next = VideoPatternExport(custom()).applied(to: target, cap: .uhd4k)
        XCTAssertEqual(next.resolution, .fhd1080)
        XCTAssertEqual(next.quality, .high)
        XCTAssertEqual(next.frameRate, 60)
        XCTAssertEqual(next.codec, .hevc)
        XCTAssertEqual(next.fileFormat, .mov)
        XCTAssertFalse(next.burnInSubtitles)
        XCTAssertEqual(next.bitrateMbps, 24)
        XCTAssertEqual(next.audioBitrateKbps, 256)
        // 比率・収め方・HDR は作品のまま
        XCTAssertEqual(next.aspect, .portrait9x16)
        XCTAssertEqual(next.scaling, .fill)
        XCTAssertTrue(next.preserveHDR)
    }

    func testResolutionIsLoweredToThePlanLimit() {
        var canvas = custom()
        canvas.resolution = .uhd4k
        let saved = VideoPatternExport(canvas)

        XCTAssertEqual(saved.applied(to: CanvasSettings(), cap: .hd720).resolution, .hd720)
        XCTAssertEqual(saved.applied(to: CanvasSettings(), cap: .uhd4k).resolution, .uhd4k)

        // プランの上限で下がっているだけなら「もうその設定」とみなす
        let lowered = saved.applied(to: CanvasSettings(), cap: .hd720)
        XCTAssertTrue(saved.matches(lowered, cap: .hd720))
        XCTAssertFalse(saved.matches(lowered, cap: .uhd4k))
    }

    func testUnreadableValuesFallBackToDefaults() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(VideoPatternExport(custom()))) as? [String: Any]
        )
        object["resolution"] = "future8k"
        object["quality"] = "ultra"
        object["codec"] = "av2"
        object["fileFormat"] = "webm"
        object["frameRate"] = 0
        object["bitrateMbps"] = -3
        object["audioBitrateKbps"] = 9999
        let saved = try JSONDecoder().decode(
            VideoPatternExport.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        let base = CanvasSettings()
        let next = saved.applied(to: base, cap: .uhd4k)
        XCTAssertEqual(next.resolution, base.resolution)
        XCTAssertEqual(next.quality, base.quality)
        XCTAssertEqual(next.codec, base.codec)
        XCTAssertEqual(next.fileFormat, base.fileFormat)
        XCTAssertEqual(next.frameRate, base.frameRate)
        XCTAssertNil(next.bitrateMbps)
        XCTAssertEqual(next.audioBitrateKbps, base.audioBitrateKbps)
    }

    func testOfferOnlyWhenTheStyleHasDifferentSettings() {
        let pattern = VideoPattern(source: snapshot(custom()), name: "型")

        XCTAssertNotNil(VideoPatternExport.offer(pattern: pattern, canvas: CanvasSettings(), cap: .uhd4k))
        // もう同じ設定
        XCTAssertNil(VideoPatternExport.offer(pattern: pattern, canvas: custom(), cap: .uhd4k))
        // 型なし
        XCTAssertNil(VideoPatternExport.offer(pattern: nil, canvas: CanvasSettings(), cap: .uhd4k))

        // 以前に保存した型(書き出し設定なし)
        var old = pattern
        old.export = nil
        XCTAssertNil(VideoPatternExport.offer(pattern: old, canvas: CanvasSettings(), cap: .uhd4k))

        // 字幕だけを読み取った型
        var captions = pattern
        captions.captionOnly = true
        XCTAssertNil(VideoPatternExport.offer(pattern: captions, canvas: CanvasSettings(), cap: .uhd4k))
    }

    func testOlderStylesWithoutExportSettingsStillDecode() throws {
        let pattern = VideoPattern(source: snapshot(), name: "型")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(pattern)) as? [String: Any]
        )
        object.removeValue(forKey: "export")
        let decoded = try JSONDecoder().decode(
            VideoPattern.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(decoded.export)
        XCTAssertEqual(decoded.name, "型")
    }

    func testSummaryNamesTheMainSettings() {
        let text = VideoPatternExport(custom()).summary(cap: .uhd4k)
        XCTAssertTrue(text.contains("1080p"))
        XCTAssertTrue(text.contains("60fps"))
        XCTAssertTrue(text.contains("MOV"))
    }

    func testUpdateSheetOffersExportSettingsWhenTheyDiffer() {
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "型")

        var report = AutoEditReport(
            original: base,
            recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        )
        VideoPatternRules.stamp(&report, pattern: pattern, previousID: nil, result: base)

        var project = base
        project.autoEditReport = report
        let id = UUID()

        XCTAssertFalse(VideoPatternUpdate.items(snapshot: project, projectID: id, pattern: pattern).contains(.export))

        project.canvas = custom()
        XCTAssertTrue(VideoPatternUpdate.items(snapshot: project, projectID: id, pattern: pattern).contains(.export))

        let merged = VideoPatternUpdate.merged(pattern, from: project, items: [.export])
        XCTAssertEqual(merged.export, VideoPatternExport(custom()))
        XCTAssertEqual(merged.music, pattern.music)
    }
}
