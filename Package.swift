// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FileShelf",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FileShelf", targets: ["FileShelf"])
    ],
    targets: [
        .executableTarget(
            name: "FileShelf",
            path: "Sources/FileShelf",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ImageIO"),
                .linkedFramework("PDFKit"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Vision")
            ]
        )
    ]
)
