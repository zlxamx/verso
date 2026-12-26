// swift-tools-version: 6.2
// Verso 原生版。纯 SwiftPM，不建 .xcodeproj；界面用 `make dev` 组装成 .app 启动，不要 `swift run`。
// 依赖方向（契约 §0.1）：VersoApp → Feeds/Translation/DOM → Storage → Models
import PackageDescription

let strict: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault")
]

let package = Package(
  name: "Verso",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    // 手机端（ios/）引用这六个核心模块；VersoApp / verso-tool 只在 macOS 上编译
    .library(name: "VersoModels", targets: ["VersoModels"]),
    .library(name: "VersoStorage", targets: ["VersoStorage"]),
    .library(name: "VersoDOM", targets: ["VersoDOM"]),
    .library(name: "VersoFeeds", targets: ["VersoFeeds"]),
    .library(name: "VersoBooks", targets: ["VersoBooks"]),
    .library(name: "VersoTranslation", targets: ["VersoTranslation"]),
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
    // 电子书：解析 EPUB / TXT、导入、取章节正文。只用系统框架，不加第三方依赖
    .target(name: "VersoBooks", dependencies: ["VersoModels", "VersoStorage"], swiftSettings: strict),
    .executableTarget(
      name: "VersoApp",
      dependencies: [
        "VersoModels", "VersoStorage", "VersoDOM", "VersoFeeds", "VersoTranslation", "VersoBooks",
        .product(name: "Nuke", package: "Nuke"), .product(name: "NukeUI", package: "Nuke")
      ],
      exclude: ["Resources"],
      swiftSettings: strict + [.defaultIsolation(MainActor.self)]
    ),
    // 命令行工具：缓存对账、灌测试数据等开发脚本（可以 swift run，它没有界面）
    .executableTarget(
      name: "VersoTool",
      dependencies: ["VersoModels", "VersoStorage", "VersoDOM", "VersoFeeds", "VersoBooks", .product(name: "GRDB", package: "GRDB.swift")],
      swiftSettings: strict
    ),
    .testTarget(
      name: "VersoBooksTests",
      dependencies: ["VersoBooks", "VersoTranslation", "VersoDOM", "VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
    .testTarget(name: "VersoDOMTests", dependencies: ["VersoDOM"], swiftSettings: strict),
    // 界面层 Store 的流转（NotesStore 等），用假的服务，不起窗口
    .testTarget(name: "VersoAppTests", dependencies: ["VersoApp", "VersoModels"], swiftSettings: strict + [.defaultIsolation(MainActor.self)]),
    .testTarget(
      name: "VersoTranslationTests",
      dependencies: ["VersoTranslation", "VersoDOM", "VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
    .testTarget(name: "VersoStorageTests", dependencies: ["VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
    .testTarget(name: "VersoFeedsTests", dependencies: ["VersoFeeds", "VersoDOM", "VersoStorage", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict)
  ]
)
