// 音频后端：PlayerController 只通过这个协议控制播放，测试换成假的（不发网络请求）。
// AVAudioBackend 用 AVPlayer：变速不变调（spectral），播放就绪后再跳到起始位置。

import AVFoundation
public import Foundation

public enum AudioBackendEvent: Equatable, Sendable {
  /// 当前时间与时长（时长未知时为 nil）
  case time(Double, duration: Double?)
  case duration(Double)
  case playing
  /// 播放中缓冲
  case waiting
  case ended
  /// 中文原因
  case failed(String)
}

@MainActor
public protocol AudioBackend: AnyObject {
  var onEvent: ((AudioBackendEvent) -> Void)? { get set }
  /// 加载新地址，就绪后跳到 start 并按 rate 开始播放
  func load(url: URL, start: Double, rate: Float)
  func play(rate: Float)
  func pause()
  func seek(to seconds: Double)
  func setRate(_ rate: Float)
  func setVolume(_ volume: Float, muted: Bool)
  /// 停止并卸载（关闭播放器）
  func unload()
}

@MainActor
public final class AVAudioBackend: AudioBackend {
  public var onEvent: ((AudioBackendEvent) -> Void)?
  private let player = AVPlayer()
  private var controlObservation: NSKeyValueObservation?
  private var observations: [NSKeyValueObservation] = []
  private var timeObserver: Any?
  private var endObserver: (any NSObjectProtocol)?
  private var failObserver: (any NSObjectProtocol)?
  private var pendingStart: Double?
  private var wantsPlay = false
  private var rate: Float = 1
  /// 每次 load 加一，丢弃旧 item 的迟到回调
  private var generation = 0

  public init() {
    player.automaticallyWaitsToMinimizeStalling = true
    timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] t in
      MainActor.assumeIsolated { self?.tick(t) }
    }
    controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
      let status = p.timeControlStatus
      Task { @MainActor in self?.control(status) }
    }
  }

  public func load(url: URL, start: Double, rate: Float) {
    detachItem()
    generation += 1
    let gen = generation
    let item = AVPlayerItem(url: url)
    item.audioTimePitchAlgorithm = .spectral
    pendingStart = start > 0 ? start : nil
    wantsPlay = true
    self.rate = rate
    observations.append(
      item.observe(\.status, options: [.new]) { [weak self] it, _ in
        let status = it.status
        let message = it.error.map(Self.describe)
        Task { @MainActor in self?.itemStatus(status, message, gen) }
      })
    observations.append(
      item.observe(\.duration, options: [.new]) { [weak self] it, _ in
        let d = it.duration.seconds
        Task { @MainActor in if gen == self?.generation, d.isFinite, d > 0 { self?.onEvent?(.duration(d)) } }
      })
    endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.onEvent?(.ended) }
    }
    failObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
    ) { [weak self] n in
      let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
      let message = err.map(Self.describe) ?? "音频加载失败，请检查网络后重试"
      MainActor.assumeIsolated { self?.onEvent?(.failed(message)) }
    }
    player.replaceCurrentItem(with: item)
  }

  public func play(rate: Float) {
    self.rate = rate
    wantsPlay = true
    guard player.currentItem?.status == .readyToPlay, pendingStart == nil else { return }
    player.defaultRate = rate
    player.play()
  }

  public func pause() {
    wantsPlay = false
    player.pause()
  }

  public func seek(to seconds: Double) {
    guard player.currentItem?.status == .readyToPlay else {
      pendingStart = seconds
      return
    }
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }

  public func setRate(_ rate: Float) {
    self.rate = rate
    player.defaultRate = rate
    if player.timeControlStatus != .paused { player.rate = rate }
  }

  public func setVolume(_ volume: Float, muted: Bool) {
    player.volume = volume
    player.isMuted = muted
  }

  public func unload() {
    wantsPlay = false
    player.pause()
    detachItem()
    generation += 1
    player.replaceCurrentItem(with: nil)
  }

  // MARK: - 回调

  private func detachItem() {
    observations.removeAll()
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
    endObserver = nil
    failObserver = nil
    pendingStart = nil
  }

  private func itemStatus(_ status: AVPlayerItem.Status, _ message: String?, _ gen: Int) {
    guard gen == generation else { return }
    switch status {
    case .readyToPlay:
      let d = player.currentItem?.duration.seconds ?? .nan
      if d.isFinite, d > 0 { onEvent?(.duration(d)) }
      if let start = pendingStart {
        pendingStart = nil
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
          Task { @MainActor in self?.startIfWanted(gen) }
        }
      } else {
        startIfWanted(gen)
      }
    case .failed:
      onEvent?(.failed(message ?? "音频加载失败，请检查网络后重试"))
    default: break
    }
  }

  private func startIfWanted(_ gen: Int) {
    guard gen == generation, wantsPlay else { return }
    player.defaultRate = rate
    player.play()
  }

  private func control(_ status: AVPlayer.TimeControlStatus) {
    guard player.currentItem != nil else { return }
    switch status {
    case .playing: onEvent?(.playing)
    case .waitingToPlayAtSpecifiedRate:
      if player.reasonForWaitingToPlay != .noItemToPlay { onEvent?(.waiting) }
    default: break
    }
  }

  private func tick(_ t: CMTime) {
    guard let item = player.currentItem, item.status == .readyToPlay, pendingStart == nil else { return }
    let d = item.duration.seconds
    onEvent?(.time(t.seconds, duration: d.isFinite && d > 0 ? d : nil))
  }

  nonisolated static func describe(_ error: any Error) -> String {
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain {
      return ns.code == NSURLErrorTimedOut ? "音频加载超时，请检查网络后重试" : "网络异常，音频加载失败"
    }
    if ns.domain == AVFoundationErrorDomain, ns.code == AVError.Code.fileFormatNotRecognized.rawValue {
      return "无法播放此音频，格式不受支持或地址无效"
    }
    return "音频加载失败，请检查网络后重试"
  }
}
