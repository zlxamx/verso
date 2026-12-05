// App 日志：JSONL 文件（logs/verso.log，5MB 轮转保留 3 个）+ 终端（make dev 能看到）。脱敏在 VersoLog 里（S3-24）。
import Foundation
import VersoStorage

enum Log {
  nonisolated static func info(_ s: String, _ category: String = "app") { VersoLog.info(category, s) }
  nonisolated static func error(_ s: String, _ category: String = "app") { VersoLog.error(category, s) }
}

func millis(since start: ContinuousClock.Instant) -> Double {
  let d = ContinuousClock.now - start
  return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
