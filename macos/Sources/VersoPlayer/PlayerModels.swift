// 播放器的值类型与持久化格式（契约 §2.8、§6.2）。对应 src/renderer/src/features/player/storage.ts。
// 持久化在 settings 表两个键：playerState（当前集、进度、倍速、音量、静音）、playerPositions（按文章记进度，最多 200 条）。
// 解析宽松：字段缺失或类型不对时取默认值，不抛错（与 storage.ts 的 loadPersistedPlayer 相同）。

import Foundation

public struct Episode: Codable, Equatable, Sendable {
  public var articleId: Int64
  public var audioUrl: String
  public var title: String
  public var feedTitle: String
  public var coverUrl: String?
  public var durationSec: Int?

  public init(articleId: Int64, audioUrl: String, title: String, feedTitle: String, coverUrl: String? = nil, durationSec: Int? = nil) {
    self.articleId = articleId
    self.audioUrl = audioUrl
    self.title = title
    self.feedTitle = feedTitle
    self.coverUrl = coverUrl
    self.durationSec = durationSec
  }
}

public enum PlaybackPhase: Equatable, Sendable {
  case idle, loading, playing, paused
  /// 中文原因，可直接显示
  case failed(String)

  public var isFailed: Bool { if case .failed = self { true } else { false } }
}

public struct SavedPosition: Equatable, Sendable {
  public var time: Double
  /// 毫秒时间戳，超过 200 条时按它淘汰最旧的
  public var updatedAt: Int64

  public init(time: Double, updatedAt: Int64) {
    self.time = time
    self.updatedAt = updatedAt
  }
}

/// 启动恢复用的完整状态
public struct PlayerSnapshot: Equatable, Sendable {
  public var episode: Episode?
  public var currentTime: Double = 0
  public var duration: Double = 0
  public var rate: Float = 1
  public var volume: Float = 1
  public var muted = false
  public var positions: [Int64: SavedPosition] = [:]

  public init(
    episode: Episode? = nil, currentTime: Double = 0, duration: Double = 0, rate: Float = 1, volume: Float = 1, muted: Bool = false,
    positions: [Int64: SavedPosition] = [:]
  ) {
    self.episode = episode
    self.currentTime = currentTime
    self.duration = duration
    self.rate = rate
    self.volume = volume
    self.muted = muted
    self.positions = positions
  }
}

/// settings 表里 playerState / playerPositions 的读写（同步，调用方在主线程）
public protocol PlayerPersisting: Sendable {
  func load() -> (state: String?, positions: String?)
  func save(state: String, positions: String)
}

public enum PlayerCodec {
  public static let maxPositions = 200
  public static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
  public static let rateRange: ClosedRange<Float> = 0.5...4

  public static func clamp<T: Comparable>(_ v: T, _ r: ClosedRange<T>) -> T { min(max(v, r.lowerBound), r.upperBound) }

  /// 负数、NaN、无穷 → 0
  public static func sanitize(_ t: Double) -> Double { t.isFinite && t > 0 ? t : 0 }

  public static func isValidAudioURL(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty, let u = URL(string: t), let scheme = u.scheme?.lowercased(), u.host?.isEmpty == false else { return false }
    return scheme == "http" || scheme == "https"
  }

  /// 1 → "1.0×"，1.25 → "1.25×"（storage.ts formatRate）
  public static func formatRate(_ r: Float) -> String {
    r == r.rounded() ? String(format: "%.1f×", r) : "\(Double(r).formatted(.number.precision(.fractionLength(0...2))))×"
  }

  /// 超过 max 条时按 updatedAt 保留最新的
  public static func prune(_ p: [Int64: SavedPosition], max: Int = maxPositions) -> [Int64: SavedPosition] {
    guard p.count > max else { return p }
    let kept = p.sorted { ($0.value.updatedAt, $0.key) > ($1.value.updatedAt, $1.key) }.prefix(max)
    return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
  }

  // MARK: - 解析

  public static func decode(state: String?, positions: String?) -> PlayerSnapshot {
    var s = PlayerSnapshot()
    s.positions = decodePositions(positions)
    guard let obj = object(state) else { return s }
    s.episode = episode(obj["episode"])
    s.rate = number(obj["rate"]).map { clamp(Float($0), rateRange) } ?? 1
    s.volume = number(obj["volume"]).map { clamp(Float($0), 0...1) } ?? 1
    s.muted = (obj["muted"] as? NSNumber).flatMap { isBool($0) ? $0.boolValue : nil } ?? false
    guard let ep = s.episode else { return s }
    let fallback = Double(ep.durationSec ?? 0)
    s.duration = number(obj["duration"]).flatMap { $0 > 0 ? $0 : nil } ?? fallback
    let t = sanitize(number(obj["currentTime"]) ?? 0)
    s.currentTime = s.duration > 0 ? min(t, s.duration) : t
    return s
  }

  public static func decodePositions(_ raw: String?) -> [Int64: SavedPosition] {
    guard let obj = object(raw) else { return [:] }
    var out: [Int64: SavedPosition] = [:]
    for (k, v) in obj {
      guard let id = Int64(k) else { continue }
      if let t = number(v), t >= 0 {
        out[id] = SavedPosition(time: t, updatedAt: 0)
      } else if let d = v as? [String: Any], let t = number(d["time"]), t >= 0 {
        out[id] = SavedPosition(time: t, updatedAt: number(d["updatedAt"]).map { Int64($0) } ?? 0)
      }
    }
    return prune(out)
  }

  private static func episode(_ raw: Any?) -> Episode? {
    guard let d = raw as? [String: Any], let id = number(d["articleId"]), id == id.rounded(),
      let url = d["audioUrl"] as? String, !url.trimmingCharacters(in: .whitespaces).isEmpty,
      let title = d["title"] as? String, let feedTitle = d["feedTitle"] as? String
    else { return nil }
    let cover = (d["coverUrl"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    let dur = number(d["durationSec"]).flatMap { $0 >= 0 ? Int($0) : nil }
    return Episode(articleId: Int64(id), audioUrl: url, title: title, feedTitle: feedTitle, coverUrl: cover, durationSec: dur)
  }

  // MARK: - 序列化

  public static func encodeState(_ s: PlayerSnapshot) -> String {
    var o: [String: Any] = [
      "currentTime": sanitize(s.currentTime), "duration": sanitize(s.duration),
      "rate": Double(clamp(s.rate, rateRange)), "volume": Double(clamp(s.volume, 0...1)), "muted": s.muted
    ]
    if let e = s.episode {
      var d: [String: Any] = ["articleId": e.articleId, "audioUrl": e.audioUrl, "title": e.title, "feedTitle": e.feedTitle]
      d["coverUrl"] = e.coverUrl ?? NSNull()
      d["durationSec"] = e.durationSec ?? NSNull()
      o["episode"] = d
    } else {
      o["episode"] = NSNull()
    }
    return json(o)
  }

  public static func encodePositions(_ p: [Int64: SavedPosition]) -> String {
    var o: [String: Any] = [:]
    for (id, v) in prune(p) { o[String(id)] = ["time": sanitize(v.time), "updatedAt": v.updatedAt] }
    return json(o)
  }

  // MARK: - 工具

  private static func object(_ raw: String?) -> [String: Any]? {
    guard let raw, let data = raw.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private static func number(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, !isBool(n) else { return nil }
    let d = n.doubleValue
    return d.isFinite ? d : nil
  }

  private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

  private static func json(_ o: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
  }
}
