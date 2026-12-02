// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Fennec",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Fennec", targets: ["Fennec"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .binaryTarget(name: "CTranscribe", url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.4.1/TranscribeCpp.xcframework.zip", checksum: "fb5646e564036a6c49659e3efcf72eb567af20da31b8569045c9a08181d35126"),
        .binaryTarget(name: "whisper", url: "https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/whisper-v1.9.2-xcframework.zip", checksum: "af74fed13ea7f2d5ca2a39d9f58ec177713fafd7cab63aef4e27b79f3ceca80b"),
        .binaryTarget(name: "SherpaOnnxMacOS", url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v1.13.8-macos-static.xcframework.zip", checksum: "93f7a064abe99e0d6185a88c5b36ce18c4bff35cd0d5e4e81f81151de8e3e7e5"),
        .binaryTarget(name: "OnnxruntimeMacOS", url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-macos-static-xcframework-1.28.2.xcframework.zip", checksum: "cb0b0bec912c77229517c463e28a3fac9674c521f9599919efff1ef2b42f3da0"),
        .systemLibrary(name: "CArchive"),
        .target(name: "FennecKit", dependencies: ["CArchive", "whisper", "SherpaOnnxMacOS", "OnnxruntimeMacOS", "CTranscribe"], linkerSettings: [.linkedLibrary("c++"), .linkedFramework("CoreML")]),
        .executableTarget(name: "Fennec", dependencies: ["FennecKit", .product(name: "Sparkle", package: "Sparkle")], resources: [.process("Resources"), .copy("Explainer")]),
        .testTarget(name: "FennecKitTests", dependencies: ["FennecKit", "Fennec"])
    ]
)
