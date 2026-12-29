// swift-tools-version: 6.1
import PackageDescription

let package = Package(
  name: "Suzuri",
  platforms: [.macOS(.v13)],
  products: [.library(name: "SuzuriCore", targets: ["SuzuriCore"])],
  targets: [
    .target(name: "SuzuriZenz"),
    .executableTarget(name: "evaluate", dependencies: ["SuzuriCore", "SuzuriHistory"]),
    .executableTarget(name: "zenzbench", dependencies: ["SuzuriZenz"]),
    .target(name: "SuzuriCore"),
    .systemLibrary(name: "CZstd", pkgConfig: "libzstd", providers: [.brew(["zstd"])]),
    .target(name: "SuzuriHistory", dependencies: ["SuzuriCore", "CZstd", "SuzuriZenz"]),
    .target(name: "SuzuriInput", dependencies: ["SuzuriCore"]),
    .testTarget(name: "SuzuriInputTests", dependencies: ["SuzuriInput", "SuzuriCore"]),
    .executableTarget(
      name: "SuzuriIME", dependencies: ["SuzuriCore", "SuzuriInput", "SuzuriHistory", "SuzuriZenz"]),
    .executableTarget(name: "suzuri", dependencies: ["SuzuriCore", "SuzuriZenz", "SuzuriHistory"]),
    .testTarget(
      name: "SuzuriCoreTests", dependencies: ["SuzuriCore", "SuzuriZenz", "SuzuriHistory"]),
  ]
)
