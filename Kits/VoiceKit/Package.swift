// swift-tools-version:5.9
import PackageDescription

// VoiceKit is its own package so that apps depending on HUDKit resolve none of its
// dependencies (ONNX Runtime, MLX). Depend on it with `.package(path: "../hudkit/Kits/VoiceKit")`.
let package = Package(
    name: "VoiceKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VoiceKit", targets: ["VoiceKit"]),
    ],
    dependencies: [
        .package(path: "Vendor/onnxruntime-swift-package-manager"),
        .package(path: "Vendor/Kokoro"),
        .package(path: "Vendor/Kokoro/Packages/Misaki"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.31.3"),
    ],
    targets: [
        .target(
            name: "VoiceKit",
            dependencies: [
                .product(name: "onnxruntime", package: "onnxruntime-swift-package-manager"),
                .product(name: "Kokoro", package: "Kokoro"),
                .product(name: "Misaki", package: "Misaki"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXOptimizers", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
            ],
            resources: [.copy("Resources/hey-computer")]
        ),
        .testTarget(
            name: "VoiceKitTests",
            dependencies: ["VoiceKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
