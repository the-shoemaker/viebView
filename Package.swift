// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Static FFmpeg built by scripts/build-ffmpeg.sh, outside the project folder.
let cache = ProcessInfo.processInfo.environment["VIEBVIEW_BUILD_CACHE"]
    ?? "\(ProcessInfo.processInfo.environment["HOME"] ?? "")/Library/Caches/viebView-build"
let ffmpeg = "\(cache)/ffmpeg"

let package = Package(
    name: "viebView",
    platforms: [.macOS("26.0")],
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
            dependencies: ["CVideo"],
            path: "Sources/viebView",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
