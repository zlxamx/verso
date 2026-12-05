// swift-tools-version: 6.2
// Verso 原生版。纯 SwiftPM，不建 .xcodeproj；界面用 `make dev` 组装成 .app 启动，不要 `swift run`。
// 依赖方向（契约 §0.1）：VersoApp → Feeds/Translation/Player/DOM → Storage → Models
import PackageDescription

let strict: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault")
]

let package = Package(
  name: "Verso",
  platforms: [.macOS("26.0")],
  products: [
    .executable(name: "VersoApp", targets: ["VersoApp"]),
    .executable(name: "verso-tool", targets: ["VersoTool"])
  ],
  dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    .package(url: "https://github.com/kean/Nuke.git", from: "12.8.0")
  ],
  targets: [
    .target(name: "VersoModels", swiftSettings: strict),
    .target(
      name: "VersoStorage",
      dependencies: ["VersoModels", .product(name: "GRDB", package: "GRDB.swift")],
      swiftSettings: strict
    ),
    // dom-worker.js 不走 SwiftPM 资源（Bundle.module 在手工组装的 .app 里路径不对），由 Makefile 拷进 Contents/Resources
    .target(name: "VersoDOM", dependencies: ["VersoModels"], exclude: ["Resources"], swiftSettings: strict),
    .target(name: "VersoFeeds", dependencies: ["VersoModels", "VersoStorage", "VersoDOM"], swiftSettings: strict),
    .target(name: "VersoTranslation", dependencies: ["VersoModels", "VersoStorage", "VersoDOM"], swiftSettings: strict),
    .target(name: "VersoPlayer", dependencies: ["VersoModels"], swiftSettings: strict),
    .executableTarget(
      name: "VersoApp",
      dependencies: [
        "VersoModels", "VersoStorage", "VersoDOM", "VersoFeeds", "VersoTranslation", "VersoPlayer",
        .product(name: "Nuke", package: "Nuke"), .product(name: "NukeUI", package: "Nuke")
      ],
      exclude: ["Resources"],
      swiftSettings: strict + [.defaultIsolation(MainActor.self)]
    ),
    // 命令行工具：缓存对账、灌测试数据等开发脚本（可以 swift run，它没有界面）
    .executableTarget(
      name: "VersoTool",
      dependencies: ["VersoModels", "VersoStorage", "VersoDOM", "VersoFeeds", .product(name: "GRDB", package: "GRDB.swift")],
      swiftSettings: strict
    ),
    .testTarget(name: "VersoPlayerTests", dependencies: ["VersoPlayer"], swiftSettings: strict),
    .testTarget(name: "VersoDOMTests", dependencies: ["VersoDOM"], swiftSettings: strict),
    .testTarget(
      name: "VersoTranslationTests",
      dependencies: ["VersoTranslation", "VersoDOM", "VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
    .testTarget(name: "VersoStorageTests", dependencies: ["VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
    .testTarget(name: "VersoFeedsTests", dependencies: ["VersoFeeds", "VersoDOM", "VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict)
  ]
)
