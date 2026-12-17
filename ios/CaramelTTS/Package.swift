// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CaramelTTS",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CaramelTTS", targets: ["CaramelTTS"]),
        .executable(name: "caramel-cli", targets: ["caramel-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.1"),
    ],
    targets: [
        .target(
            name: "CaramelTTS",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
            ],
            resources: [
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "caramel-cli",
            dependencies: ["CaramelTTS"],
            path: "Sources/caramel-cli"
        ),
        .testTarget(
            name: "CaramelTTSTests",
            dependencies: ["CaramelTTS"],
            path: "Tests/CaramelTTSTests"
        ),
    ]
)
