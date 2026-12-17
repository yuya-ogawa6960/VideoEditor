import XCTest
import SwiftUI
@testable import VideoEditor

final class IndividualSubtitleStyleProjectTests: XCTestCase {
    private func makeCue() -> SubtitleCue {
        SubtitleCue(start: 1, end: 5,
            text: "今日は良い天気です",
            translatedText: "It is sunny today")
    }

    private func makeStyle() -> SubtitleStyle {
        var style = SubtitleStyle()
        style.color = .yellow
        style.sizeRatio = 0.075
        style.hasBackground = true
        style.position = .top
        style.template = .outlineBig
        style.fontName = "HiraginoSans-W6"
        style.highlightColorHex = "#FF3300"
        style.offsetX = 0.05
        style.offsetY = -0.08
        return style
    }

    private func version(_ data: Data) throws -> Int {
        let object = try JSONSerialization.jsonObject(with: data)
        let dictionary = try XCTUnwrap(object as? [String: Any])
        return try XCTUnwrap(dictionary["version"] as? Int)
    }

    @MainActor
    func testBindingDoesNotEditAnotherCueAfterReorder() async {
        let project = EditorProject()
        let first = makeCue()
        let second = makeCue()
        project.subtitles = [first, second]

        let binding = project.individualSubtitleStyleBinding(id: first.id)
        project.subtitles = [second, first]
        binding.wrappedValue = makeStyle()

        XCTAssertNil(project.subtitles[0].individualStyle)
        XCTAssertEqual(project.subtitles[1].individualStyle?.color, .yellow)

        project.subtitles.removeLast()
        binding.wrappedValue = makeStyle()
        XCTAssertNil(project.subtitles[0].individualStyle)
    }

    @MainActor
    func testGlobalPositionDoesNotResetIndividualCue() async {
        let project = EditorProject()
        var local = makeCue()
        local.individualStyle = makeStyle()
        local.placement = NormalizedPoint(x: 0.4, y: 0.3)

        var normal = makeCue()
        normal.placement = NormalizedPoint(x: 0.6, y: 0.7)

        project.subtitles = [local, normal]
        project.clearSubtitlePlacements()

        XCTAssertEqual(project.subtitles[0].placement, local.placement)
        XCTAssertNil(project.subtitles[1].placement)
    }

    @MainActor
    func testUndoAndRedoIndividualStyle() async {
        let project = EditorProject()
        let history = EditorHistory()
        var cue = makeCue()
        project.subtitles = [cue]
        history.record(project)

        cue.individualStyle = makeStyle()
        project.subtitles[0] = cue

        history.undo(project)
        XCTAssertNil(project.subtitles[0].individualStyle)

        history.redo(project)
        XCTAssertEqual(project.subtitles[0].individualStyle?.color, .yellow)
    }

    @MainActor
    func testNoIndividualStyleKeepsVersionThree() async throws {
        let project = EditorProject()
        project.subtitles = [makeCue()]

        let data = try ProjectStore.projectFileData(from: project.snapshot())
        XCTAssertEqual(try version(data), 3)

        let restored = try XCTUnwrap(
            ProjectStore.snapshot(fromProjectFileData: data)
        )
        XCTAssertNil(restored.subtitles.first?.individualStyle)
    }

    @MainActor
    func testVersionFourStillUsedWhenRequired() async throws {
        let project = EditorProject()
        project.canvas.aspect = .landscape4x3
        project.subtitles = [makeCue()]

        let data = try ProjectStore.projectFileData(from: project.snapshot())
        XCTAssertEqual(try version(data), 4)
    }

    @MainActor
    func testVersionFiveRoundTripAndReset() async throws {
        let project = EditorProject()
        var cue = makeCue()
        var style = makeStyle()
        style.displayMode = .translated
        cue.individualStyle = style
        cue.ownsDisplayMode = true
        cue.placement = NormalizedPoint(x: 0.35, y: 0.7)
        project.subtitles = [cue]

        let data = try ProjectStore.projectFileData(from: project.snapshot())
        XCTAssertEqual(try version(data), 5)

        let restored = try XCTUnwrap(
            ProjectStore.snapshot(fromProjectFileData: data)
        )
        let saved = try XCTUnwrap(restored.subtitles.first)

        XCTAssertEqual(saved.individualStyle, style)
        XCTAssertTrue(saved.ownsDisplayMode)
        XCTAssertEqual(saved.placement, cue.placement)
        XCTAssertEqual(saved.translatedText, cue.translatedText)
        XCTAssertEqual(saved.resolvedStyle(.starter).displayMode, .translated)

        project.resetIndividualSubtitleStyle(id: cue.id)

        let reset = try ProjectStore.projectFileData(from: project.snapshot())
        XCTAssertEqual(try version(reset), 3)
    }

    @MainActor
    func testIndividualFontIsIncludedInProjectFonts() async throws {
        let project = EditorProject()
        var cue = makeCue()
        var style = makeStyle()
        style.fontName = "IndividualSubtitleTestFont"
        cue.individualStyle = style
        project.subtitles = [cue]

        let data = try ProjectStore.projectFileData(from: project.snapshot())
        let fonts = ProjectStore.fontNames(inProjectFileData: data)
        XCTAssertTrue(fonts.contains("IndividualSubtitleTestFont"))
    }

    func testPanelTimelineRequiresEnoughPreviewSpace() throws {
        let compact = PanelTimelineLayout.availableHeight(
            fullHeight: 480, panelHeight: 250, timelineMax: 200
        )
        XCTAssertNil(compact)

        let tall = try XCTUnwrap(
            PanelTimelineLayout.availableHeight(
                fullHeight: 820, panelHeight: 310, timelineMax: 400
            )
        )
        XCTAssertGreaterThanOrEqual(tall, PanelTimelineLayout.minimumHeight)
        XCTAssertLessThanOrEqual(tall, PanelTimelineLayout.maximumHeight)

        let remaining = CGFloat(820) - 310 - 44 - tall
        XCTAssertGreaterThanOrEqual(remaining, PanelTimelineLayout.minimumPreview)
    }

    func testSelectedRowIsRevealedWithoutUnnecessaryMovement() {
        let visible = PanelTimelineLayout.offsetToReveal(
            100...132, current: 80, viewport: 100, maximum: 350
        )
        XCTAssertEqual(visible, 80, accuracy: 0.001)

        let below = PanelTimelineLayout.offsetToReveal(
            300...332, current: 10, viewport: 100, maximum: 350
        )
        XCTAssertEqual(below, 232, accuracy: 0.001)

        let above = PanelTimelineLayout.offsetToReveal(
            20...52, current: 100, viewport: 100, maximum: 350
        )
        XCTAssertEqual(above, 20, accuracy: 0.001)
    }

    @MainActor
    func testSubtitleRowIsFoundInTimeline() async throws {
        let project = EditorProject()
        let cue = makeCue()
        project.subtitles = [cue]
        let snapshot = project.snapshot()
        let rows = TimelineMetrics.visibleTracks(for: snapshot)
        let placements = TimelineView.rowPlacements(rows)

        let bounds = try XCTUnwrap(
            PanelTimelineLayout.selectedBounds(
                selection: .subtitle(cue.id),
                snapshot: snapshot,
                placements: placements
            )
        )
        XCTAssertEqual(bounds.upperBound - bounds.lowerBound,
            TimelineMetrics.subtitleHeight, accuracy: 0.001)
    }
}
