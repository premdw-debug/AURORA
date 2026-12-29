// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "AuroraPackages",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "AuroraCore",
            targets: ["AuroraCore"]
        ),
        .library(
            name: "AuroraDesignSystem",
            targets: ["AuroraDesignSystem"]
        ),
        .library(
            name: "FileAccessService",
            targets: ["FileAccessService"]
        ),
        .library(
            name: "AuroraDatabase",
            targets: ["AuroraDatabase"]
        ),
        .library(
            name: "MediaImageEngine",
            targets: ["MediaImageEngine"]
        ),
        .library(
            name: "MediaVideoEngine",
            targets: ["MediaVideoEngine"]
        ),
        .library(
            name: "AuroraIndexing",
            targets: ["AuroraIndexing"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/groue/GRDB.swift.git",
            exact: "7.12.1"
        ),
    ],
    targets: [
        .systemLibrary(
            name: "CLibMPV"
        ),
        .target(
            name: "AuroraCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "AuroraCoreTests",
            dependencies: ["AuroraCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "AuroraDesignSystem",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "AuroraDesignSystemTests",
            dependencies: ["AuroraDesignSystem"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "FileAccessService",
            dependencies: [
                "AuroraCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "FileAccessServiceTests",
            dependencies: ["FileAccessService"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "AuroraDatabase",
            dependencies: [
                "AuroraCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "AuroraDatabaseTests",
            dependencies: [
                "AuroraDatabase",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "MediaImageEngine",
            dependencies: [
                "AuroraCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "MediaImageEngineTests",
            dependencies: [
                "MediaImageEngine",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "MediaVideoEngine",
            dependencies: [
                "AuroraCore",
                "CLibMPV",
            ],
            cSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"]),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .unsafeFlags(["-Xcc", "-I/opt/homebrew/include"]),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("OpenGL"),
                .linkedFramework("QuartzCore"),
                .linkedLibrary("mpv"),
                .unsafeFlags(["-L/opt/homebrew/lib", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"]),
            ]
        ),
        .testTarget(
            name: "MediaVideoEngineTests",
            dependencies: [
                "MediaVideoEngine",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedLibrary("mpv"),
                .unsafeFlags(["-L/opt/homebrew/lib", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"]),
            ]
        ),
        .target(
            name: "AuroraIndexing",
            dependencies: [
                "AuroraCore",
                "FileAccessService",
                "AuroraDatabase",
                "MediaImageEngine",
                "MediaVideoEngine",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("CoreServices"),
                .linkedFramework("ImageIO"),
                .linkedLibrary("mpv"),
                .unsafeFlags(["-L/opt/homebrew/lib", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"]),
            ]
        ),
        .testTarget(
            name: "AuroraIndexingTests",
            dependencies: [
                "AuroraIndexing",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedLibrary("mpv"),
                .unsafeFlags(["-L/opt/homebrew/lib", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"]),
            ]
        ),
    ]
)
