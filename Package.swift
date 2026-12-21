// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WindowBar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MaterialSupport"),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
        ),
        .executableTarget(
            name: "WindowBar",
            dependencies: ["MaterialSupport", "Sparkle"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("EventKit"),
                .linkedFramework("Network")
            ]
        ),
        .testTarget(name: "WindowBarTests", dependencies: ["WindowBar"])
    ]
)
