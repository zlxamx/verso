// PlayerController 状态机（契约 §2.8，对应 features/player/store.ts）。

import Foundation
import Testing
@testable import VersoPlayer

@MainActor
@Suite("播放器状态机")
struct PlayerControllerTests {
  let backend = FakeBackend()
  let store = MemoryPersistence()
  let clock = FakeNow()

  func make(_ store: MemoryPersistence? = nil) -> PlayerController {
    let c = clock
    return PlayerController(backend: backend, persistence: store ?? self.store, now: { c.ms })
  }

  @Test("启动恢复为已暂停、进度与倍速音量都在，不加载音频（S4-10）")
  func restorePausedWithoutLoading() {
    let saved = PlayerSnapshot(episode: .sample(7), currentTime: 754, duration: 3600, rate: 1.5, volume: 0.4, muted: true)
    let s = MemoryPersistence(state: PlayerCodec.encodeState(saved), positions: nil)
    let p = make(s)
    #expect(p.episode == .sample(7))
    #expect(p.phase == .paused)
    #expect(p.currentTime == 754)
    #expect(p.rate == 1.5 && p.volume == 0.4 && p.isMuted)
    #expect(backend.loads.isEmpty)
    // 点播放：这时才加载，并从上次位置开始
    p.togglePlayPause()
    #expect(backend.loads == [.load("https://cdn.example.com/ep7.mp3", start: 754, rate: 1.5)])
    #expect(p.phase == .loading)
    backend.send(.playing)
    #expect(p.phase == .playing)
  }

  @Test("没有保存的状态：idle，默认 1× 音量 1")
  func emptyStart() {
    let p = make()
    #expect(p.episode == nil && p.phase == .idle && p.rate == 1 && p.volume == 1 && !p.isMuted)
  }

  @Test("切到别的集：先记下当前进度，新集从它上次的位置开始；快播完的从头开始")
  func switchEpisodes() {
    let p = make()
    p.play(.sample(1))
    backend.send(.playing)
    backend.send(.time(300, duration: 3600))
    p.play(.sample(2))
    #expect(p.savedPosition(for: 1) == 300)
    #expect(backend.loads.last == .load("https://cdn.example.com/ep2.mp3", start: 0, rate: 1))
    backend.send(.time(3599, duration: 3600))
    // 回到第 1 集：从 300 秒继续；第 2 集离结尾不到 1.5 秒，记为 0
    p.play(.sample(1))
    #expect(backend.loads.last == .load("https://cdn.example.com/ep1.mp3", start: 300, rate: 1))
    #expect(p.savedPosition(for: 2) == 0)
  }

  @Test("同一集正在播放时再点 play 不重复加载；暂停后继续不重新加载")
  func sameEpisodeResume() {
    let p = make()
    p.play(.sample(1))
    backend.send(.playing)
    p.play(.sample(1))
    #expect(backend.loads.count == 1)
    p.togglePlayPause()
    #expect(p.phase == .paused)
    backend.send(.time(42, duration: 3600))
    p.togglePlayPause()
    #expect(backend.loads.count == 1)
    #expect(backend.calls.suffix(2) == [.seek(42), .play(1)])
  }

  @Test("播放中每 3 秒写一次进度，暂停立即写")
  func persistThrottle() {
    let p = make()
    p.play(.sample(1))
    backend.send(.playing)
    let base = store.saves
    clock.advance(1)
    backend.send(.time(1, duration: 3600))
    clock.advance(1)
    backend.send(.time(2, duration: 3600))
    #expect(store.saves == base)
    clock.advance(1.2)
    backend.send(.time(3.2, duration: 3600))
    #expect(store.saves == base + 1)
    #expect(store.snapshot.currentTime == 3.2)
    p.pause()
    #expect(store.saves == base + 2)
    #expect(store.snapshot.positions[1]?.time == 3.2)
  }

  @Test("音频失败：显示错误、不转圈；再点播放重新加载")
  func failureThenRetry() {
    let p = make()
    p.play(.sample(1))
    backend.send(.failed("网络异常，音频加载失败"))
    #expect(p.phase == .failed("网络异常，音频加载失败"))
    p.togglePlayPause()
    #expect(backend.loads.count == 2)
    #expect(p.phase == .loading)
  }

  @Test("地址不是 http(s)：直接失败，不加载")
  func invalidURL() {
    let p = make()
    p.play(.sample(1, url: "ftp://x/y.mp3"))
    #expect(p.phase == .failed("音频地址无效"))
    #expect(backend.loads.isEmpty)
  }

  @Test("加载超时转成失败（S4-13）")
  func loadTimeout() async throws {
    let p = make()
    p.loadTimeout = .milliseconds(30)
    p.play(.sample(1))
    try await Task.sleep(for: .milliseconds(150))
    #expect(p.phase == .failed("音频加载超时，请检查网络后重试"))
    #expect(backend.calls.contains(.unload))
  }

  @Test("播到结尾：进度归零、已暂停")
  func ended() {
    let p = make()
    p.play(.sample(1))
    backend.send(.playing)
    backend.send(.time(3599.5, duration: 3600))
    backend.send(.ended)
    #expect(p.phase == .paused && p.currentTime == 0)
    #expect(store.snapshot.positions[1]?.time == 0)
  }

  @Test("关闭：停止并收起，记住进度；重启后没有当前集，但列表进度还在")
  func closeRemembers() {
    let p = make()
    p.play(.sample(1))
    backend.send(.time(120, duration: 3600))
    p.close()
    #expect(p.episode == nil && p.phase == .idle)
    #expect(backend.calls.last == .unload)
    let again = make(store)
    #expect(again.episode == nil)
    #expect(again.savedPosition(for: 1) == 120)
  }

  @Test("跳转、±10 秒在时长范围内；未加载时只改进度，开始播放时从那里开始")
  func seekAndSkip() {
    let saved = PlayerSnapshot(episode: .sample(3, duration: 100), currentTime: 95, duration: 100)
    let p = make(MemoryPersistence(state: PlayerCodec.encodeState(saved)))
    p.skip(by: 10)
    #expect(p.currentTime == 100)
    #expect(backend.calls.filter { if case .seek = $0 { true } else { false } }.isEmpty)
    p.skip(by: -30)
    p.skip(by: -100)
    #expect(p.currentTime == 0)
    p.seek(to: 50)
    p.togglePlayPause()
    #expect(backend.loads == [.load("https://cdn.example.com/ep3.mp3", start: 50, rate: 1)])
  }

  @Test("倍速限制在 0.5–4；音量拖到 0 = 静音，取消静音恢复上次音量")
  func rateAndVolume() {
    let p = make()
    p.setRate(9)
    #expect(p.rate == 4)
    p.setRate(0.75)
    #expect(p.rate == 0.75)
    p.setVolume(0.6)
    p.setVolume(0)
    #expect(p.isMuted)
    p.setMuted(false)
    #expect(!p.isMuted && p.volume == 0.6)
    p.setMuted(true)
    #expect(p.isMuted && p.volume == 0.6)
    let s = store.snapshot
    #expect(s.rate == 0.75 && s.volume == 0.6 && s.muted)
  }

  @Test("进度最多记 200 条，淘汰最久没动的")
  func pruneTo200() {
    let p = make()
    for i in 1...205 {
      p.play(.sample(Int64(i)))
      backend.send(.time(Double(i), duration: 3600))
      clock.advance(1)
    }
    p.close()
    #expect(p.positions.count == 200)
    #expect(p.positions[1] == nil && p.positions[5] == nil && p.positions[6] != nil)
    #expect(store.snapshot.positions.count == 200)
  }
}
