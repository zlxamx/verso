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

/// 进程启动到现在的毫秒数（S5-06 冷启动测量）
func msSinceProcessStart() -> Double {
  var kp = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.size
  var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
  guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return -1 }
  let st = kp.kp_proc.p_un.__p_starttime
  let start = Double(st.tv_sec) + Double(st.tv_usec) / 1e6
  return (Date().timeIntervalSince1970 - start) * 1000
}
