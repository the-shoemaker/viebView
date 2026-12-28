// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Static FFmpeg built by scripts/build-ffmpeg.sh, outside the project folder.
let cache = ProcessInfo.processInfo.environment["VIEBVIEW_BUILD_CACHE"]
    ?? "\(ProcessInfo.processInfo.environment["HOME"] ?? "")/Library/Caches/viebView-build"
let ffmpeg = "\(cache)/ffmpeg"
// VIEBVIEW_DEV=1: with the demo and everything that drives it for tests (DevTools.swift). Never in a release.
let conditions: [SwiftSetting] = ProcessInfo.processInfo.environment["VIEBVIEW_DEV"] == "1" ? [.define("DEV")] : []

let package = Package(
    name: "viebView",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Updates of the Mac app: GitHub releases and a signed feed.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
    ],
    targets: [
        .target(
            name: "CVideo",
            path: "Sources/CVideo",
            cSettings: [.unsafeFlags(["-O2", "-I\(ffmpeg)/include"])],
            linkerSettings: [
                .unsafeFlags(["-L\(ffmpeg)/lib"]),
                .linkedLibrary("avfilter"), .linkedLibrary("avformat"), .linkedLibrary("avcodec"),
                .linkedLibrary("swresample"), .linkedLibrary("avutil"), .linkedLibrary("dav1d"),
                .linkedLibrary("z"), .linkedLibrary("bz2"), .linkedLibrary("iconv"),
            ]
        ),
        .executableTarget(
            name: "viebView",
            dependencies: ["CVideo", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/viebView",
            swiftSettings: [.swiftLanguageMode(.v5)] + conditions,
            // Sparkle.framework lies in viebView.app/Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
