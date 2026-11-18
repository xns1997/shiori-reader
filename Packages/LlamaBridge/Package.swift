// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LlamaBridge",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(name: "LlamaBridge", targets: ["LlamaBridge"])
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            path: "Artifacts/llama.xcframework"
        ),
        .target(
            name: "LlamaBridge",
            dependencies: ["llama"],
            path: "Sources/LlamaBridge",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "LlamaProbe",
            dependencies: ["LlamaBridge"],
            path: "Sources/LlamaProbe"
        )
    ]
)
