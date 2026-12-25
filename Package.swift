// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VideoEditor",
    targets: [
        .target(name: "VideoEditor"),
        .testTarget(name: "VideoEditorTests", dependencies: ["VideoEditor"])
    ]
)
