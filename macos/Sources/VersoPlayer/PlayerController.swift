// 播放器状态机（契约 §2.8），对应 src/renderer/src/features/player/store.ts。
// - 启动恢复为 paused，不加载音频；点播放时才加载并跳到上次位置（S4-10）。
// - 播放中每 3 秒写一次进度；暂停、切集、关闭、退出（flush）时立即写。
// - 音频后端、持久化、系统媒体中心都注入，测试不碰 AVPlayer 和数据库。

public import Foundation
public import Observation

/// 系统「正在播放」与远程命令（媒体键、AirPods、控制中心）。测试里不传。
@MainActor
public protocol NowPlayingPublishing: AnyObject {
  func attach(to controller: PlayerController)
  func update(episode: Episode?, phase: PlaybackPhase, time: Double, duration: Double?, rate: Float)
}

@MainActor
@Observable
public final class PlayerController {
  // MARK: 只读状态
  public private(set) var episode: Episode?
  public private(set) var phase: PlaybackPhase = .idle
  public private(set) var currentTime: Double = 0
  public private(set) var duration: Double?
  public private(set) var rate: Float = 1
  public private(set) var volume: Float = 1
  public private(set) var isMuted = false
  public private(set) var positions: [Int64: SavedPosition] = [:]

  // MARK: 依赖
  @ObservationIgnored private let backend: any AudioBackend
  @ObservationIgnored private let persistence: (any PlayerPersisting)?
  @ObservationIgnored private let nowPlaying: (any NowPlayingPublishing)?
  @ObservationIgnored private let now: () -> Int64
  @ObservationIgnored public var saveInterval: Int64 = 3000
  /// 开始加载后这么久还没开始播放 → 失败（S4-13：不一直转圈）
  @ObservationIgnored public var loadTimeout: Duration = .seconds(30)

  @ObservationIgnored private var loadedArticleId: Int64?
  @ObservationIgnored private var lastSavedAt: Int64 = 0
  @ObservationIgnored private var lastNonZeroVolume: Float = 1
  @ObservationIgnored private var watchdog: Task<Void, Never>?

  static let endThreshold = 1.5

  public init(
    backend: any AudioBackend, persistence: (any PlayerPersisting)?, nowPlaying: (any NowPlayingPublishing)? = nil,
    now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.backend = backend
    self.persistence = persistence
    self.nowPlaying = nowPlaying
    self.now = now
    if let persistence {
      let raw = persistence.load()
      let s = PlayerCodec.decode(state: raw.state, positions: raw.positions)
      episode = s.episode
      phase = s.episode == nil ? .idle : .paused
      currentTime = s.currentTime
      duration = s.duration > 0 ? s.duration : nil
      rate = s.rate
      volume = s.volume
      isMuted = s.muted
      positions = s.positions
      if s.volume > 0 { lastNonZeroVolume = s.volume }
    }
    backend.setVolume(volume, muted: isMuted)
    backend.onEvent = { [weak self] e in self?.handle(e) }
    nowPlaying?.attach(to: self)
    publish()
  }

  // MARK: - 查询

  /// 列表进度条用：当前集返回实时进度，其他返回记住的进度（没听过 → nil）
  public func savedPosition(for articleId: Int64) -> Double? {
    if episode?.articleId == articleId { return currentTime }
    return positions[articleId]?.time
  }

  public func isCurrent(_ articleId: Int64) -> Bool { episode?.articleId == articleId }

  /// 已知时长：播放器拿到的优先，否则用订阅源里写的
  public var effectiveDuration: Double? {
    if let duration, duration > 0 { return duration }
    return episode?.durationSec.flatMap { $0 > 0 ? Double($0) : nil }
  }

  // MARK: - 操作

  /// 同一集 = 继续（已在播放则不动）；别的集 = 保存当前进度后切换，从该集上次进度开始
  public func play(_ ep: Episode) {
    if let cur = episode, cur.articleId == ep.articleId {
      if phase == .playing || phase == .loading { return }
      let atEnd = (effectiveDuration ?? 0) > 0 && currentTime >= effectiveDuration! - Self.endThreshold
      start(ep, at: atEnd ? 0 : currentTime, reload: phase.isFailed || loadedArticleId != ep.articleId)
      return
    }
    if let cur = episode { record(cur.articleId, currentTime) }
    let saved = PlayerCodec.sanitize(positions[ep.articleId]?.time ?? 0)
    let known = Double(ep.durationSec ?? 0)
    start(ep, at: known > 0 && saved >= known - Self.endThreshold ? 0 : saved, reload: true)
  }

  /// 内嵌播放器在还没播放的那一集上拖进度 / 快进：从指定位置开始播
  public func play(_ ep: Episode, at seconds: Double) {
    if let cur = episode, cur.articleId != ep.articleId { record(cur.articleId, currentTime) }
    start(ep, at: seconds, reload: episode?.articleId != ep.articleId || phase.isFailed || loadedArticleId != ep.articleId)
  }

  public func togglePlayPause() {
    guard let ep = episode else { return }
    if phase == .playing || phase == .loading { pause() } else { play(ep) }
  }

  public func pause() {
    guard episode != nil else { return }
    backend.pause()
    stopWatchdog()
    if phase == .playing || phase == .loading {
      phase = .paused
      persist()
    }
    publish()
  }

  public func seek(to seconds: Double) {
    guard episode != nil else { return }
    let d = effectiveDuration ?? 0
    let target = d > 0 ? PlayerCodec.clamp(seconds, 0...d) : PlayerCodec.sanitize(seconds)
    currentTime = target
    if loadedArticleId == episode?.articleId { backend.seek(to: target) }
    persist()
    publish()
  }

  /// ±10 秒
  public func skip(by seconds: Double) { seek(to: currentTime + seconds) }

  public func setRate(_ r: Float) {
    rate = PlayerCodec.clamp(r, PlayerCodec.rateRange)
    backend.setRate(rate)
    persist()
    publish()
  }

  /// 音量拖到 0 = 静音；从 0 拖上来自动取消静音（同 store.ts）
  public func setVolume(_ v: Float) {
    volume = PlayerCodec.clamp(v, 0...1)
    if volume > 0 { lastNonZeroVolume = volume }
    isMuted = volume == 0
    backend.setVolume(volume, muted: isMuted)
    persist()
  }

  public func setMuted(_ m: Bool) {
    if !m, volume == 0 { volume = lastNonZeroVolume }
    isMuted = m
    backend.setVolume(volume, muted: isMuted)
    persist()
  }

  /// 停止、收起卡片，记住进度
  public func close() {
    guard let ep = episode else { return }
    record(ep.articleId, currentTime)
    stopWatchdog()
    backend.unload()
    loadedArticleId = nil
    episode = nil
    phase = .idle
    currentTime = 0
    duration = nil
    persist()
    publish()
  }

  /// 退出前调用：立即写盘
  public func flush() {
    if phase == .playing || phase == .loading, let ep = episode { record(ep.articleId, currentTime) }
    persist()
  }

  // MARK: - 内部

  private func start(_ ep: Episode, at seconds: Double, reload: Bool) {
    let sameEpisode = episode?.articleId == ep.articleId
    let knownDuration = sameEpisode ? effectiveDuration : ep.durationSec.flatMap { $0 > 0 ? Double($0) : nil }
    let begin = knownDuration.map { PlayerCodec.clamp(seconds, 0...$0) } ?? PlayerCodec.sanitize(seconds)
    episode = ep
    currentTime = begin
    if !sameEpisode { duration = knownDuration }
    guard PlayerCodec.isValidAudioURL(ep.audioUrl), let url = URL(string: ep.audioUrl.trimmingCharacters(in: .whitespaces)) else {
      phase = .failed("音频地址无效")
      persist()
      publish()
      return
    }
    phase = .loading
    persist()
    if reload || loadedArticleId != ep.articleId {
      loadedArticleId = ep.articleId
      backend.load(url: url, start: begin, rate: rate)
    } else {
      backend.seek(to: begin)
      backend.play(rate: rate)
    }
    startWatchdog()
    publish()
  }

  private func handle(_ e: AudioBackendEvent) {
    guard let ep = episode else { return }
    switch e {
    case .time(let t, let d):
      currentTime = PlayerCodec.sanitize(t)
      if let d { duration = d }
      if now() - lastSavedAt >= saveInterval { persist() }
    case .duration(let d):
      duration = d
    case .playing:
      stopWatchdog()
      phase = .playing
    case .waiting:
      if phase == .playing { phase = .loading }
    case .ended:
      record(ep.articleId, 0)
      currentTime = 0
      phase = .paused
      backend.pause()
      persist()
    case .failed(let msg):
      stopWatchdog()
      loadedArticleId = nil
      phase = .failed(msg)
      persist()
    }
    publish()
  }

  private func startWatchdog() {
    watchdog?.cancel()
    let timeout = loadTimeout
    watchdog = Task { [weak self] in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, let self, self.phase == .loading else { return }
      self.backend.unload()
      self.loadedArticleId = nil
      self.phase = .failed("音频加载超时，请检查网络后重试")
      self.persist()
      self.publish()
    }
  }

  private func stopWatchdog() {
    watchdog?.cancel()
    watchdog = nil
  }

  /// 播完（距结尾 1.5 秒内）记为 0
  private func record(_ articleId: Int64, _ t: Double) {
    let d = articleId == episode?.articleId ? (effectiveDuration ?? 0) : 0
    let finished = d > 0 && t >= d - Self.endThreshold
    positions[articleId] = SavedPosition(time: finished ? 0 : PlayerCodec.sanitize(t), updatedAt: now())
    positions = PlayerCodec.prune(positions)
  }

  private func persist() {
    lastSavedAt = now()
    guard let persistence else { return }
    if let ep = episode { record(ep.articleId, currentTime) }
    let s = PlayerSnapshot(
      episode: episode, currentTime: currentTime, duration: duration ?? 0, rate: rate, volume: volume, muted: isMuted)
    persistence.save(state: PlayerCodec.encodeState(s), positions: PlayerCodec.encodePositions(positions))
  }

  private func publish() {
    nowPlaying?.update(episode: episode, phase: phase, time: currentTime, duration: effectiveDuration, rate: rate)
  }
}
