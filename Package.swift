// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VideoEditor",
    targets: [
        .target(name: "NaturalLanguage"),
        .target(name: "VideoEditor", dependencies: ["NaturalLanguage"]),
        .testTarget(name: "VideoEditorTests", dependencies: ["VideoEditor"])
    ]
)
