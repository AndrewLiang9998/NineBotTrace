// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "TraceNordicProbe", platforms: [.macOS(.v13)],
    dependencies: [
        .package(name: "NineBotTraceCore", path: "../.."),
        .package(url: "https://github.com/nordicsemi/IOS-CoreBluetooth-Mock.git", exact: "1.0.0")
    ],
    targets: [.testTarget(name: "TransportProbeTests", dependencies: [
        .product(name: "TraceCore", package: "NineBotTraceCore"),
        .product(name: "CoreBluetoothMock", package: "IOS-CoreBluetooth-Mock")
    ], path: "Tests")]
)
