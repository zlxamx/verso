// PlayerController 测试用的假音频后端、内存持久化、可拨动的时钟。不碰 AVPlayer、不发网络请求、不碰数据库。

import Foundation
import VersoPlayer

@MainActor
final class FakeBackend: AudioBackend {
  enum Call: Equatable {
    case load(String, start: Double, rate: Float)
    case play(Float), pause, seek(Double), rate(Float), volume(Float, muted: Bool), unload
  }

  var onEvent: ((AudioBackendEvent) -> Void)?
  private(set) var calls: [Call] = []

  func load(url: URL, start: Double, rate: Float) { calls.append(.load(url.absoluteString, start: start, rate: rate)) }
  func play(rate: Float) { calls.append(.play(rate)) }
  func pause() { calls.append(.pause) }
  func seek(to seconds: Double) { calls.append(.seek(seconds)) }
  func setRate(_ rate: Float) { calls.append(.rate(rate)) }
  func setVolume(_ volume: Float, muted: Bool) { calls.append(.volume(volume, muted: muted)) }
  func unload() { calls.append(.unload) }

  var loads: [Call] { calls.filter { if case .load = $0 { true } else { false } } }
  func send(_ e: AudioBackendEvent) { onEvent?(e) }
  func reset() { calls = [] }
}

final class MemoryPersistence: PlayerPersisting, @unchecked Sendable {
  var state: String?
  var positions: String?
  private(set) var saves = 0

  init(state: String? = nil, positions: String? = nil) {
    self.state = state
    self.positions = positions
  }

  func load() -> (state: String?, positions: String?) { (state, positions) }
  func save(state: String, positions: String) {
    self.state = state
    self.positions = positions
    saves += 1
  }

  var snapshot: PlayerSnapshot { PlayerCodec.decode(state: state, positions: positions) }
}

final class FakeNow: @unchecked Sendable {
  var ms: Int64 = 1_700_000_000_000
  func advance(_ seconds: Double) { ms += Int64(seconds * 1000) }
}

extension Episode {
  static func sample(_ id: Int64 = 1, duration: Int? = 3600, url: String? = nil) -> Episode {
    Episode(
      articleId: id, audioUrl: url ?? "https://cdn.example.com/ep\(id).mp3", title: "第 \(id) 集", feedTitle: "The Daily",
      coverUrl: "https://cdn.example.com/cover.jpg", durationSec: duration)
  }
}
