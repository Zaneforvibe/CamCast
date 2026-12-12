// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FocusRecord",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FocusRecord", targets: ["FocusRecord"])
    ],
    targets: [
        .executableTarget(
            name: "FocusRecord",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/FocusRecord/Info.plist"
                ])
            ]
        )
    ]
)
