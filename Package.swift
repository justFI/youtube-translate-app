// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "YouTubeLiveTranslate",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "YouTubeLiveTranslate", targets: ["YouTubeLiveTranslate"])
    ],
    targets: [
        .executableTarget(
            name: "YouTubeLiveTranslate",
            path: "Sources/YouTubeLiveTranslate"
        )
    ]
)
