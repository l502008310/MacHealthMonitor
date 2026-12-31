// swift-tools-version:6.0
// MacHealthMonitor 包定义。
// 目标：MonitorKit（只读硬件监控库）、SMCReadOnly（只读 SMC 底层端点）、Probe（只读诊断 CLI，不随应用发布）。
// 不引入任何第三方依赖。
import PackageDescription

let package = Package(
    name: "MacHealthMonitor",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MonitorKit", dependencies: ["SMCReadOnly"], path: "Sources/MonitorKit"),
        .target(name: "SMCReadOnly", path: "Sources/SMCReadOnly"),
        .executableTarget(
            name: "Probe",
            dependencies: ["MonitorKit", "SMCReadOnly"],
            path: "Sources/Probe"
        ),
    ]
)