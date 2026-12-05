// S0：日志直接打到终端（make dev 能看到）。S4 换成脱敏 JSONL 文件日志。
import Foundation
import os

enum Log {
  nonisolated static let logger = Logger(subsystem: "local.verso.reader", category: "app")
  nonisolated static func info(_ s: String) { emit("INFO", s) }
  nonisolated static func error(_ s: String) { emit("ERROR", s) }
  nonisolated private static func emit(_ level: String, _ s: String) {
    // 任何日志都不允许出现 Key（S3-24：日志里 grep sk- 必须为空，替换成不含 sk- 的占位）
    let safe = s.replacingOccurrences(of: #"sk-[A-Za-z0-9_\-•*]*"#, with: "[key]", options: .regularExpression)
    let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) [\(level)] \(safe)\n"
    FileHandle.standardError.write(Data(line.utf8))
    logger.log("\(safe, privacy: .public)")
  }
}

func millis(since start: ContinuousClock.Instant) -> Double {
  let d = ContinuousClock.now - start
  return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
