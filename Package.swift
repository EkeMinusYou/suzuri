// swift-tools-version: 6.1
import PackageDescription

let package = Package(
  name: "Suzuri",
  platforms: [.macOS(.v13)],
  products: [.library(name: "SuzuriCore", targets: ["SuzuriCore"])],
  targets: [
    .target(name: "SuzuriZenz"),
    .executableTarget(name: "zenzbench", dependencies: ["SuzuriZenz"]),
    .target(name: "SuzuriCore"),
    .executableTarget(name: "SuzuriIME", dependencies: ["SuzuriCore", "SuzuriZenz"]),
    .executableTarget(name: "suzuri", dependencies: ["SuzuriCore", "SuzuriZenz"]),
    .testTarget(name: "SuzuriCoreTests", dependencies: ["SuzuriCore", "SuzuriZenz"]),
  ]
)
