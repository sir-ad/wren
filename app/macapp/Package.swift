// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Wren",
    // macOS 14: FluidAudio (Parakeet speech recognition on the Neural Engine) needs it.
    platforms: [.macOS(.v14)],
    dependencies: [
        // Apache-2.0. Models (downloaded on first use from huggingface.co/FluidInference): Parakeet TDT v3, CC-BY-4.0.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
    ],
    targets: [
        .executableTarget(name: "Wren",
                          dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
                          path: "Sources/Wren",
                          exclude: ["DictationSpec.md"])
    ]
)
