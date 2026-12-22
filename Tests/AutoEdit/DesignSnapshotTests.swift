import XCTest
import SwiftUI
import UIKit
@testable import VideoEditor

/// デザインの見本画像(2026-12 リニューアル「D 夜のコーラル + ロボット」)。
/// 主な 5 画面を iPhone の大きさで描いて AUTO_EDIT_OUTPUT_DIR/design/ に PNG で置く。
/// 画素の確かめはしない(ファイルが書ければ通る)。CI の成果物 auto-edit-samples に入る
final class DesignSnapshotTests: XCTestCase {
    private static let size = CGSize(width: 393, height: 852)

    private var outputDirectory: URL? {
        guard let dir = ProcessInfo.processInfo.environment["AUTO_EDIT_OUTPUT_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("design", isDirectory: true)
    }

    // MARK: 画面ごと

    @MainActor
    func testHome() throws {
        try render(name: "1-home.png") {
            AnyView(ProjectLibraryView(openedPackageURL: .constant(nil), onOpen: { _, _, _ in })
                .preferredColorScheme(.dark))
        }
    }

    @MainActor
    func testEditor() throws {
        let meta = try makeSample()
        defer { ProjectLibrary.shared.delete(id: meta.id) }
        try render(name: "2-editor.png", wait: 2.5) {
            AnyView(ContentView(projectID: meta.id, onClose: { _ in })
                .preferredColorScheme(.dark))
        }
    }

    @MainActor
    func testAutoEdit() throws {
        let (project, player) = try loadedSample()
        try render(name: "3-autoedit.png") {
            AnyView(AutoEditSheetView(project: project, player: player, history: EditorHistory(),
                                      onApplied: { _ in })
                .preferredColorScheme(.dark))
        }
    }

    @MainActor
    func testCaptions() throws {
        let (project, player) = try loadedSample()
        try render(name: "4-captions.png") {
            AnyView(SubtitleEditorView(project: project, player: player)
                .environment(\.captionScopes, CaptionScopes(project: nil, pattern: nil, hasBrief: false))
                .preferredColorScheme(.dark))
        }
    }

    @MainActor
    func testExport() throws {
        let (project, player) = try loadedSample()
        try render(name: "5-export.png") {
            AnyView(ExportView(project: project, player: player, projectID: nil, history: EditorHistory())
                .preferredColorScheme(.dark))
        }
    }

    // MARK: 見本の作品

    @MainActor
    private func makeSample() throws -> ProjectMeta {
        guard let meta = SampleProject.create(library: .shared) else {
            throw XCTSkip("サンプル作品を作れなかった")
        }
        return meta
    }

    /// サンプル作品の中身を EditorProject に入れたもの(一覧には足さない)
    @MainActor
    private func loadedSample() throws -> (EditorProject, PlayerController) {
        guard let images = SampleProject.prepareImages(in: MediaStore.mediaDirectory),
              let snapshot = SampleProject.snapshot(images: images) else {
            throw XCTSkip("サンプル作品の素材を作れなかった")
        }
        let project = EditorProject()
        project.restore(snapshot)
        return (project, PlayerController())
    }

    // MARK: 描いて書き出す

    @MainActor
    private func render(name: String, wait: TimeInterval = 1.0, view make: () -> AnyView) throws {
        guard let directory = outputDirectory else {
            throw XCTSkip("AUTO_EDIT_OUTPUT_DIR が無いので書き出さない")
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("画面が無いので描けない")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let host = UIHostingController(rootView: make())
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.size)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(wait))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: Self.size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: Self.size))
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            XCTFail("\(name) を PNG にできなかった")
            return
        }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        print("DESIGN_SNAPSHOT=\(url.path)")
    }
}
