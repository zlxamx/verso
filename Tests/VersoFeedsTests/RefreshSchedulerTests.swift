// 定时刷新调度（S4-02）：sleep 注入为「记下要等多久，然后立即返回 / 挂起」，不真等。

import Foundation
import Testing
@testable import VersoFeeds

/// 每次 sleep 先记下时长，再等测试放行
private actor Gate {
  var waits: [Duration] = []
  private var pending: [CheckedContinuation<Void, any Error>] = []

  func sleep(_ d: Duration) async throws {
    waits.append(d)
    try await withCheckedThrowingContinuation { pending.append($0) }
    try Task.checkCancellation()
  }

  func release() {
    guard !pending.isEmpty else { return }
    pending.removeFirst().resume()
  }

  var waiting: Int { pending.count }
}

private actor HitCounter {
  var n = 0
  func hit() { n += 1 }
}

@Suite("定时刷新")
struct RefreshSchedulerTests {
  private func settle() async { for _ in 0..<20 { await Task.yield() } }

  @Test("间隔 30 分钟：启动后先等 5 秒刷一次，之后每 30 分钟一次")
  func periodic() async {
    let gate = Gate(), count = HitCounter()
    let s = RefreshScheduler(sleep: { try await gate.sleep($0) }, refresh: { await count.hit() })
    await s.setInterval(30, initialDelay: .seconds(5))
    await settle()
    #expect(await gate.waits == [.seconds(5)])
    await gate.release()
    await settle()
    #expect(await count.n == 1)
    #expect(await gate.waits == [.seconds(5), .seconds(1800)])
    await gate.release()
    await settle()
    #expect(await count.n == 2)
    await s.stop()
  }

  @Test("间隔 0：只手动刷新，不计时；唤醒也不刷")
  func manualOnly() async {
    let gate = Gate(), count = HitCounter()
    let s = RefreshScheduler(sleep: { try await gate.sleep($0) }, refresh: { await count.hit() })
    await s.setInterval(0, initialDelay: .seconds(5))
    await s.didWake()
    await settle()
    #expect(await gate.waits.isEmpty)
    #expect(await count.n == 0)
  }

  @Test("睡眠唤醒：立即补一次，再从头计时")
  func wakeRefreshes() async {
    let gate = Gate(), count = HitCounter()
    let s = RefreshScheduler(sleep: { try await gate.sleep($0) }, refresh: { await count.hit() })
    await s.setInterval(15)
    await settle()
    #expect(await gate.waits == [.seconds(900)])
    await s.didWake()
    await settle()
    #expect(await count.n == 1)
    // 旧的计时被取消；新的从 15 分钟开始
    #expect(await gate.waits.last == .seconds(900))
    await s.stop()
  }

  @Test("改间隔立即重新计时，旧计时不再触发；同样的值不重置")
  func changeInterval() async {
    let gate = Gate(), count = HitCounter()
    let s = RefreshScheduler(sleep: { try await gate.sleep($0) }, refresh: { await count.hit() })
    await s.setInterval(30)
    await settle()
    await s.setInterval(30)
    await settle()
    #expect(await gate.waits == [.seconds(1800)])
    await s.setInterval(5)
    await settle()
    #expect(await gate.waits == [.seconds(1800), .seconds(300)])
    await s.setInterval(0)
    await settle()
    #expect(await count.n == 0)
  }

  @Test("刷新进行中改间隔或唤醒：不取消正在进行的刷新")
  func restartDoesNotCancelRunningRefresh() async {
    let gate = Gate(), started = HitCounter(), finished = HitCounter(), cancelled = HitCounter()
    let release = Gate()
    let s = RefreshScheduler(sleep: { try await gate.sleep($0) }, refresh: {
      await started.hit()
      do { try await release.sleep(.zero) } catch { await cancelled.hit() }
      if Task.isCancelled { await cancelled.hit() }
      await finished.hit()
    })
    await s.setInterval(30, initialDelay: .seconds(5))
    await settle()
    await gate.release()
    await settle()
    #expect(await started.n == 1)
    // 刷新还没结束：唤醒、改间隔
    await s.didWake()
    await s.setInterval(15)
    await settle()
    await release.release()
    await settle()
    #expect(await finished.n >= 1)
    #expect(await cancelled.n == 0)
    await s.stop()
  }
}
