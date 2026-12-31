// swift-tools-version: 5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "MonitorCore"),
    .executableTarget(name: "tmcheck", dependencies: ["MonitorCore"]),
    .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
]

#if os(macOS)
targets += [
    .target(name: "MonitorUI", dependencies: ["MonitorCore"]),
    .executableTarget(name: "TokenMonitor", dependencies: ["MonitorCore", "MonitorUI"]),
    .executableTarget(
        name: "TokenMonitorWidget",
        dependencies: ["MonitorCore", "MonitorUI"],
        // 小组件是 app extension，入口必须是 NSExtensionMain 而不是 main。
        linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
    ),
]
#endif

let package = Package(name: "TokenMonitor", platforms: [.macOS(.v14)], targets: targets)
