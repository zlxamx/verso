// JSONL 文件日志（契约 §6.3）：logs/verso.log，单文件超过 5MB 轮转为 verso.1.log、verso.2.log，最多 3 个文件。
// 每行一个 JSON：{"cat":…,"level":…,"msg":…,"ts":…}（键按字母序）。写出前把 `sk-…` 整段换成 `[key]`（S3-24）。
// App、VersoTranslation 都通过 VersoLog 写；没配置文件时只写 stderr（测试、命令行工具）。

public import Foundation

public enum LogLevel: String, Sendable { case info, warn, error }

/// 一个日志文件及其轮转。线程安全（内部加锁）。
public final class JSONLLogFile: @unchecked Sendable {
  public let url: URL
  public let maxBytes: Int
  /// 总文件数（含当前文件）
  public let keep: Int
  private let lock = NSLock()
  private var handle: FileHandle?
  private var size = 0

  public init(url: URL, maxBytes: Int = 5 * 1024 * 1024, keep: Int = 3) {
    self.url = url
    self.maxBytes = maxBytes
    self.keep = max(1, keep)
  }

  deinit { try? handle?.close() }

  /// 第 i 个旧文件：verso.1.log、verso.2.log…
  public func rotatedURL(_ i: Int) -> URL {
    let base = url.deletingPathExtension().lastPathComponent
    return url.deletingLastPathComponent().appending(path: "\(base).\(i).\(url.pathExtension)")
  }

  /// 追加一行（自动补换行）。写入后超过上限就轮转，下一行写进新文件。
  public func append(_ line: String) {
    let data = Data((line.hasSuffix("\n") ? line : line + "\n").utf8)
    lock.withLock {
      guard let h = openIfNeeded() else { return }
      do {
        try h.write(contentsOf: data)
        size += data.count
        if size >= maxBytes { rotate() }
      } catch {
        try? h.close()
        handle = nil
      }
    }
  }

  private func openIfNeeded() -> FileHandle? {
    if let handle { return handle }
    let fm = FileManager.default
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
    guard let h = try? FileHandle(forWritingTo: url) else { return nil }
    size = Int((try? h.seekToEnd()) ?? 0)
    handle = h
    return h
  }

  private func rotate() {
    try? handle?.close()
    handle = nil
    let fm = FileManager.default
    if keep == 1 {
      try? fm.removeItem(at: url)
      return
    }
    try? fm.removeItem(at: rotatedURL(keep - 1))
    for i in stride(from: keep - 2, through: 1, by: -1) where fm.fileExists(atPath: rotatedURL(i).path) {
      try? fm.moveItem(at: rotatedURL(i), to: rotatedURL(i + 1))
    }
    try? fm.moveItem(at: url, to: rotatedURL(1))
    size = 0
  }
}

public enum VersoLog {
  nonisolated(unsafe) private static var file: JSONLLogFile?
  private static let lock = NSLock()

  /// App 启动时调用一次：logs 目录
  public static func configure(directory: URL, maxBytes: Int = 5 * 1024 * 1024, keep: Int = 3) {
    lock.withLock { file = JSONLLogFile(url: directory.appending(path: "verso.log"), maxBytes: maxBytes, keep: keep) }
  }

  public static var fileURL: URL? { lock.withLock { file?.url } }

  /// 任何日志、快照都不允许出现 Key
  public static func redact(_ s: String) -> String {
    s.replacingOccurrences(of: #"sk-[A-Za-z0-9_\-•*]*"#, with: "[key]", options: .regularExpression)
  }

  public static func line(_ level: LogLevel, _ category: String, _ message: String, date: Date = Date()) -> String {
    let obj: [String: Any] = [
      "ts": date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)),
      "level": level.rawValue, "cat": category, "msg": redact(message)
    ]
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: data, as: UTF8.self)
  }

  /// 写一行：文件（已配置时）+ stderr
  public static func write(_ level: LogLevel, _ category: String, _ message: String) {
    let l = line(level, category, message)
    FileHandle.standardError.write(Data((l + "\n").utf8))
    lock.withLock { file }?.append(l)
  }

  public static func info(_ category: String, _ message: String) { write(.info, category, message) }
  public static func error(_ category: String, _ message: String) { write(.error, category, message) }
}
