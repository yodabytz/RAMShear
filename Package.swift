// swift-tools-version: 5.7
import PackageDescription
let package = Package(
    name: "RAMShear", platforms: [.macOS(.v12)],
    products: [.executable(name: "RAMShear", targets: ["RAMShear"]),
               .executable(name: "RAMShearBenchmark", targets: ["RAMShearBenchmark"])],
    targets: [
        .target(name: "ReclaimBuffer", publicHeadersPath: "include"),
        .target(name: "ProcessStats", publicHeadersPath: "include"),
        .target(name: "MemoryCore", dependencies: ["ReclaimBuffer", "ProcessStats"]),
        .target(name: "HelperProtocol"),
        .target(name: "LegacyPrivileges", dependencies: ["HelperProtocol"], path: "Support/LegacyPrivileges", exclude: ["README.md"]),
        .executableTarget(name: "RAMShear", dependencies: ["MemoryCore", "HelperProtocol"], resources: [.process("Resources")]),
        .executableTarget(name: "RAMShearHelper", dependencies: ["HelperProtocol"]),
        .executableTarget(name: "RAMShearBenchmark", dependencies: ["MemoryCore"]),
        .testTarget(name: "MemoryCoreTests", dependencies: ["MemoryCore"]),
        .testTarget(name: "HelperSecurityTests", dependencies: ["HelperProtocol", "LegacyPrivileges", "RAMShear"])
    ]
)
