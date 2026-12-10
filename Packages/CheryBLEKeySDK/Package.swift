// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CheryBLEKeySDK",
    platforms: [.iOS(.v15), .macOS(.v12), .watchOS(.v8)],
    products: [.library(name: "CheryBLEKeySDK", targets: ["CheryBLEKeySDK"])],
    targets: [
        .target(name: "CheryBLEKeySDK")
    ]
)
