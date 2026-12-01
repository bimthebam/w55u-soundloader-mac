// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "soundloader-mac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SoundLoader", targets: ["SoundLoaderApp"]),
        .executable(name: "sltool", targets: ["sltool"]),
    ],
    targets: [
        .target(name: "SoundLoaderCore", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("IOUSBHost")]),
        .executableTarget(name: "SoundLoaderApp", dependencies: ["SoundLoaderCore"]),
        .executableTarget(name: "sltool", dependencies: ["SoundLoaderCore"]),
        .testTarget(name: "SoundLoaderCoreTests", dependencies: ["SoundLoaderCore"], exclude: ["Fixtures"]),
    ]
)
