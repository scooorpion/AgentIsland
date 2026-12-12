// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentIsland",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AgentIsland", targets: ["AgentIsland"])],
    targets: [
        .target(name: "AgentIslandCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "AgentIsland", dependencies: ["AgentIslandCore"]),
        .testTarget(name: "AgentIslandCoreTests", dependencies: ["AgentIslandCore"])
    ]
)
