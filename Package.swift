// swift-tools-version: 5.10
import PackageDescription

let mpvInclude = "/opt/homebrew/opt/mpv/include"
let mpvLib = "/opt/homebrew/opt/mpv/lib"

let package = Package(
    name: "Vyro",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vyro", targets: ["Vyro"])
    ],
    targets: [
        .target(
            name: "CLibMPV",
            path: "Sources/CLibMPV",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(mpvInclude)"])
            ],
            linkerSettings: [
                .linkedLibrary("mpv"),
                .unsafeFlags(["-L\(mpvLib)", "-Xlinker", "-rpath", "-Xlinker", mpvLib])
            ]
        ),
        .target(
            name: "VyroDesignSystem",
            path: "Sources/VyroDesignSystem"
        ),
        .target(
            name: "VyroPermissions",
            path: "Sources/VyroPermissions"
        ),
        .target(
            name: "VyroPersistence",
            dependencies: ["VyroPermissions"],
            path: "Sources/VyroPersistence",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "VyroMPVCore",
            dependencies: ["CLibMPV", "VyroDesignSystem"],
            path: "Sources/VyroMPVCore",
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-I\(mpvInclude)"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(mpvLib)", "-Xlinker", "-rpath", "-Xlinker", mpvLib]),
                .linkedLibrary("mpv")
            ]
        ),
        .target(
            name: "VyroAmbientRenderer",
            dependencies: ["VyroDesignSystem"],
            path: "Sources/VyroAmbientRenderer",
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("MetalPerformanceShaders"),
                .linkedFramework("CoreImage")
            ]
        ),
        .target(
            name: "VyroMediaLibrary",
            dependencies: ["VyroPermissions", "VyroPersistence"],
            path: "Sources/VyroMediaLibrary",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreServices"),
                .linkedFramework("Network"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "Vyro",
            dependencies: [
                "CLibMPV",
                "VyroDesignSystem",
                "VyroPermissions",
                "VyroPersistence",
                "VyroMPVCore",
                "VyroAmbientRenderer",
                "VyroMediaLibrary"
            ],
            path: "Sources/Vyro",
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-I\(mpvInclude)"])
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("OpenGL"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedFramework("UniformTypeIdentifiers"),
                .unsafeFlags(["-L\(mpvLib)", "-Xlinker", "-rpath", "-Xlinker", mpvLib]),
                .linkedLibrary("mpv")
            ]
        ),
        .executableTarget(
            name: "VyroSelfTest",
            dependencies: [
                "VyroDesignSystem",
                "VyroPermissions",
                "VyroPersistence",
                "VyroMPVCore",
                "VyroMediaLibrary"
            ],
            path: "Sources/VyroSelfTest",
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-I\(mpvInclude)"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(mpvLib)", "-Xlinker", "-rpath", "-Xlinker", mpvLib]),
                .linkedLibrary("mpv")
            ]
        ),
        .testTarget(
            name: "VyroTests",
            dependencies: [
                "VyroDesignSystem",
                "VyroPermissions",
                "VyroPersistence",
                "VyroMPVCore",
                "VyroMediaLibrary"
            ],
            path: "Tests/VyroTests",
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-I\(mpvInclude)"])
            ]
        )
    ]
)
