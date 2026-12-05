// 系统媒体中心（契约 §2.8）：MPNowPlayingInfoCenter 显示节目名、播客名、封面、进度；
// MPRemoteCommandCenter 接媒体键 / AirPods / 控制中心：播放、暂停、切换、±10 秒、拖动进度；「停止」只暂停（同 PlayerHost.tsx）。
// 封面图要 NSImage，VersoPlayer 不能 import AppKit，由 App 注入 artwork 加载闭包。

public import Foundation
public import MediaPlayer

@MainActor
public final class NowPlayingCenter: NowPlayingPublishing {
  public typealias ArtworkLoader = @MainActor (URL) async -> MPMediaItemArtwork?

  private let center = MPNowPlayingInfoCenter.default()
  private let commands = MPRemoteCommandCenter.shared()
  private let artworkLoader: ArtworkLoader?
  private weak var controller: PlayerController?
  private var shownArticleId: Int64?
  private var shownPhase: PlaybackPhase = .idle
  private var shownRate: Float = 0
  private var shownTime: Double = 0
  private var shownAt = Date()
  private var artwork: MPMediaItemArtwork?
  private var artworkTask: Task<Void, Never>?

  public init(artworkLoader: ArtworkLoader?) {
    self.artworkLoader = artworkLoader
  }

  public func attach(to controller: PlayerController) {
    self.controller = controller
    commands.playCommand.addTarget { [weak self] _ in self?.run { c in if let e = c.episode { c.play(e) } } ?? .noActionableNowPlayingItem }
    commands.pauseCommand.addTarget { [weak self] _ in self?.run { $0.pause() } ?? .noActionableNowPlayingItem }
    commands.togglePlayPauseCommand.addTarget { [weak self] _ in self?.run { $0.togglePlayPause() } ?? .noActionableNowPlayingItem }
    commands.stopCommand.addTarget { [weak self] _ in self?.run { $0.pause() } ?? .noActionableNowPlayingItem }
    commands.skipBackwardCommand.preferredIntervals = [10]
    commands.skipForwardCommand.preferredIntervals = [10]
    commands.skipBackwardCommand.addTarget { [weak self] e in
      let s = (e as? MPSkipIntervalCommandEvent)?.interval ?? 10
      return self?.run { $0.skip(by: -(s > 0 ? s : 10)) } ?? .noActionableNowPlayingItem
    }
    commands.skipForwardCommand.addTarget { [weak self] e in
      let s = (e as? MPSkipIntervalCommandEvent)?.interval ?? 10
      return self?.run { $0.skip(by: s > 0 ? s : 10) } ?? .noActionableNowPlayingItem
    }
    commands.changePlaybackPositionCommand.addTarget { [weak self] e in
      guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
      return self?.run { $0.seek(to: t) } ?? .noActionableNowPlayingItem
    }
    // 上一首 / 下一首不用：媒体键的 ⏮ ⏭ 映射成 ±10 秒更顺手，但系统会优先显示 skip 按钮
    commands.nextTrackCommand.isEnabled = false
    commands.previousTrackCommand.isEnabled = false
  }

  /// 远程命令回调在主线程
  nonisolated private func run(_ body: @escaping @MainActor (PlayerController) -> Void) -> MPRemoteCommandHandlerStatus {
    MainActor.assumeIsolated {
      guard let c = controller, c.episode != nil else { return .noActionableNowPlayingItem }
      body(c)
      return .success
    }
  }

  public func update(episode: Episode?, phase: PlaybackPhase, time: Double, duration: Double?, rate: Float) {
    guard let episode else {
      if shownArticleId != nil {
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        shownArticleId = nil
        artworkTask?.cancel()
        artwork = nil
      }
      return
    }
    let playing = phase == .playing
    let effectiveRate: Float = playing ? rate : 0
    // 时间戳由系统按 rate 外推；只在状态变化、跳转（偏差 > 2 秒）时重写，避免每 0.5 秒刷新
    let expected = shownTime + Date().timeIntervalSince(shownAt) * Double(shownRate)
    let changed = episode.articleId != shownArticleId || phase != shownPhase || effectiveRate != shownRate || abs(expected - time) > 2
    guard changed else { return }
    if episode.articleId != shownArticleId { loadArtwork(episode) }
    shownArticleId = episode.articleId
    shownPhase = phase
    shownRate = effectiveRate
    shownTime = time
    shownAt = Date()
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: episode.title,
      MPMediaItemPropertyArtist: episode.feedTitle,
      MPMediaItemPropertyAlbumTitle: episode.feedTitle,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
      MPNowPlayingInfoPropertyPlaybackRate: Double(effectiveRate),
      MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate)
    ]
    if let duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
    if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
    center.nowPlayingInfo = info
    center.playbackState = playing ? .playing : .paused
  }

  private func loadArtwork(_ episode: Episode) {
    artworkTask?.cancel()
    artwork = nil
    guard let loader = artworkLoader, let s = episode.coverUrl, let url = URL(string: s) else { return }
    let id = episode.articleId
    artworkTask = Task { [weak self] in
      guard let art = await loader(url), !Task.isCancelled, let self, self.shownArticleId == id else { return }
      self.artwork = art
      var info = self.center.nowPlayingInfo ?? [:]
      info[MPMediaItemPropertyArtwork] = art
      self.shownTime += Date().timeIntervalSince(self.shownAt) * Double(self.shownRate)
      self.shownAt = Date()
      info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = self.shownTime
      self.center.nowPlayingInfo = info
    }
  }
}
