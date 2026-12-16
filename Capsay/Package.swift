// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Capsay",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Capsay", targets: ["Capsay"])],
    dependencies: [
        // WhisperKit (OpenAI Whisper on CoreML / Neural Engine)
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        // Parakeet on CoreML / Neural Engine: speech recognition only.
        // Text-to-speech and the diarizer stay out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5", traits: []),
    ],
    targets: [
        // llama.cpp, prebuilt by the project, running in-process on Metal (no server, no sockets).
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12602/llama-b12602-xcframework.zip",
            checksum: "8dd3a69339f80f622bcac6ca8592509ee201473e66cda0aefc3ed22578789bbb"
        ),
        .executableTarget(
            name: "Capsay",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                "llama",
            ],
            path: "Sources/Capsay",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(name: "CapsayTests", dependencies: ["Capsay"], path: "Tests/CapsayTests"),
    ],
    swiftLanguageModes: [.v5]
)
