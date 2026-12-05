// 定时刷新（S4-02，对应 src/main/index.ts 的 schedule）：按 refreshIntervalMin 刷新全部订阅；0 = 只手动刷新。
// 改了间隔立即重新计时；电脑睡眠唤醒后补刷一次并重新计时；启动后（间隔 > 0）先等 5 秒刷新一次。
// 只调用注入的 refresh（= FeedService.refresh(.all)），不碰翻译。sleep 注入，测试不用真等。
// 重新计时不会取消正在进行的那次刷新。

public import Foundation

public actor RefreshScheduler {
  public typealias Sleeper = @Sendable (Duration) async throws -> Void

  private let refresh: @Sendable () async -> Void
  private let sleep: Sleeper
  private var intervalMin = 0
  private var loop: Task<Void, Never>?
  /// 每次重新计时加一，旧循环醒来后发现过期就退出
  private var generation = 0
  public private(set) var runs = 0

  public init(sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }, refresh: @escaping @Sendable () async -> Void) {
    self.sleep = sleep
    self.refresh = refresh
  }

  public var interval: Int { intervalMin }

  /// 设置间隔（分钟）。值没变不重新计时；initialDelay 非空时先等这么久刷一次（启动时用）
  public func setInterval(_ minutes: Int, initialDelay: Duration? = nil) {
    let m = max(0, minutes)
    if m == intervalMin, loop != nil, initialDelay == nil { return }
    intervalMin = m
    restart(first: initialDelay)
  }

  /// 系统唤醒：间隔 > 0 时立即补刷一次，再重新计时
  public func didWake() {
    guard intervalMin > 0 else { return }
    restart(first: .zero)
  }

  public func stop() {
    generation += 1
    loop?.cancel()
    loop = nil
  }

  private func restart(first: Duration?) {
    stop()
    guard intervalMin > 0 else { return }
    let gen = generation
    let every = Duration.seconds(intervalMin * 60)
    loop = Task { [sleep] in
      var wait = first ?? every
      while !Task.isCancelled {
        do { if wait > .zero { try await sleep(wait) } } catch { return }
        guard await self.fire(gen) else { return }
        wait = every
      }
    }
  }

  private func fire(_ gen: Int) async -> Bool {
    guard gen == generation, !Task.isCancelled else { return false }
    runs += 1
    // 刷新与计时分开：改间隔、唤醒会取消计时循环，但不能取消正在进行的刷新
    // （否则每个源的请求都被取消，侧栏全部标红「请求已取消」）
    let refresh = self.refresh
    await Task.detached { await refresh() }.value
    return gen == generation
  }
}
