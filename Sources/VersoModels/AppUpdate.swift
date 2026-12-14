// 语义化版本（SemVer 2.0）与 GitHub Release 更新信息解析（纯值类型，供 VersoApp 与单测复用）。

public import Foundation

/// 遵循 SemVer 2.0 的版本号：major.minor.patch[-prerelease][+build]
public struct SemVer: Sendable, Hashable, Comparable, CustomStringConvertible {
  public let major: Int
  public let minor: Int
  public let patch: Int
  public let prerelease: [String]

  public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
    self.major = major
    self.minor = minor
    self.patch = patch
    self.prerelease = prerelease
  }

  /// 支持带或不带前导 v/V（如 "v0.5.0"、"0.5.0"、"0.5.0-beta.1+12"）
  public init?(_ raw: String) {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
    // 忽略 +build 元数据（不参与大小比较）
    if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }

    let corePart: String
    let prePart: String?
    if let dash = s.firstIndex(of: "-") {
      corePart = String(s[..<dash])
      prePart = String(s[s.index(after: dash)...])
    } else {
      corePart = s
      prePart = nil
    }

    let nums = corePart.split(separator: ".", omittingEmptySubsequences: false)
    guard nums.count == 3,
      let maj = Int(nums[0]), maj >= 0,
      let min = Int(nums[1]), min >= 0,
      let pat = Int(nums[2]), pat >= 0,
      nums.allSatisfy({ $0.allSatisfy(\.isNumber) && !$0.isEmpty })
    else { return nil }

    let pre: [String]
    if let prePart {
      let ids = prePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      guard !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty }) else { return nil }
      pre = ids
    } else {
      pre = []
    }

    self.major = maj
    self.minor = min
    self.patch = pat
    self.prerelease = pre
  }

  public var description: String {
    let base = "\(major).\(minor).\(patch)"
    return prerelease.isEmpty ? base : "\(base)-\(prerelease.joined(separator: "."))"
  }

  public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
    // 正式版 > 预发布版
    if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty {
      return !lhs.prerelease.isEmpty
    }
    for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
      switch (Int(a), Int(b)) {
      case let (na?, nb?): return na < nb
      case (.some, .none): return true
      case (.none, .some): return false
      case (.none, .none): return a < b
      }
    }
    return lhs.prerelease.count < rhs.prerelease.count
  }
}

public struct AppReleaseAsset: Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable {
    case zip
    case dmg
  }

  public let name: String
  public let kind: Kind
  public let downloadURL: URL
  public let size: Int64
  public let sha256: String?

  public init(name: String, kind: Kind, downloadURL: URL, size: Int64, sha256: String? = nil) {
    self.name = name
    self.kind = kind
    self.downloadURL = downloadURL
    self.size = size
    self.sha256 = sha256
  }
}

public struct AppReleaseInfo: Sendable, Equatable {
  public let version: SemVer
  public let tagName: String
  public let title: String
  public let notes: String
  public let publishedAt: Date?
  public let htmlURL: URL
  public let asset: AppReleaseAsset
  public let checksumAssetURL: URL?

  public init(
    version: SemVer,
    tagName: String,
    title: String,
    notes: String,
    publishedAt: Date?,
    htmlURL: URL,
    asset: AppReleaseAsset,
    checksumAssetURL: URL? = nil
  ) {
    self.version = version
    self.tagName = tagName
    self.title = title
    self.notes = notes
    self.publishedAt = publishedAt
    self.htmlURL = htmlURL
    self.asset = asset
    self.checksumAssetURL = checksumAssetURL
  }
}

public enum GitHubReleaseParser {
  private struct RawRelease: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool?
    let prerelease: Bool?
    let publishedAt: String?
    let htmlUrl: String
    let assets: [RawAsset]?

    enum CodingKeys: String, CodingKey {
      case tagName = "tag_name"
      case name, body, draft, prerelease, assets
      case publishedAt = "published_at"
      case htmlUrl = "html_url"
    }
  }

  private struct RawAsset: Decodable {
    let name: String
    let size: Int64?
    let browserDownloadUrl: String
    let digest: String?

    enum CodingKeys: String, CodingKey {
      case name, size, digest
      case browserDownloadUrl = "browser_download_url"
    }
  }

  /// 解析 GitHub `/releases/latest` 返回体。优先挑选当前架构的 `.zip`，其次 `.dmg`。
  public static func parse(_ data: Data, arch: String = currentArch) -> AppReleaseInfo? {
    guard let raw = try? JSONDecoder().decode(RawRelease.self, from: data) else { return nil }
    if raw.draft == true || raw.prerelease == true { return nil }
    guard let version = SemVer(raw.tagName), let htmlURL = URL(string: raw.htmlUrl) else { return nil }

    let assets = raw.assets ?? []
    guard let picked = selectAsset(from: assets, arch: arch) else { return nil }

    let checksumURL = findChecksumAssetURL(in: assets, for: picked.name)
    let publishedAt = raw.publishedAt.flatMap(parseISO8601)
    let title = (raw.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    return AppReleaseInfo(
      version: version,
      tagName: raw.tagName,
      title: title.isEmpty ? raw.tagName : title,
      notes: (raw.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
      publishedAt: publishedAt,
      htmlURL: htmlURL,
      asset: picked,
      checksumAssetURL: checksumURL
    )
  }

  /// API 被限流时的退路：`github.com/<owner>/<repo>/releases/latest` 会跳到 `/releases/tag/<tag>`，网页不占 API 配额。
  /// 安装包按 `make dmg` 的固定文件名 `Verso-<arch>.zip` 拼下载地址，校验用同一 Release 的 `SHA256SUMS.txt`；
  /// 拿不到更新说明、发布时间和文件大小（界面上这几项留空）。
  public static func fromLatestRedirect(_ finalURL: URL, arch: String = currentArch) -> AppReleaseInfo? {
    let parts = finalURL.pathComponents.filter { $0 != "/" }
    guard finalURL.host?.lowercased() == "github.com", parts.count == 5, parts[2] == "releases", parts[3] == "tag",
      let version = SemVer(parts[4])
    else { return nil }
    let tag = parts[4]
    guard let base = URL(string: "https://github.com/\(parts[0])/\(parts[1])/releases/download/") else { return nil }
    let dir = base.appending(path: tag, directoryHint: .isDirectory)
    let name = "Verso-\(arch).zip"
    return AppReleaseInfo(
      version: version,
      tagName: tag,
      title: tag,
      notes: "",
      publishedAt: nil,
      htmlURL: finalURL,
      asset: AppReleaseAsset(name: name, kind: .zip, downloadURL: dir.appending(path: name), size: 0),
      checksumAssetURL: dir.appending(path: "SHA256SUMS.txt")
    )
  }

  /// 从 SHA256SUMS.txt 或单文件 `.sha256` 里提取目标文件名的 64 位小写 hex 摘要
  public static func parseChecksum(text: String, fileName: String) -> String? {
    let lines = text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("#") }

    for line in lines {
      let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard let first = parts.first else { continue }
      let hex = String(first).lowercased()
      guard isValidSHA256(hex) else { continue }
      if parts.count == 1 {
        if lines.count == 1 { return hex }
        continue
      }
      var target = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if target.hasPrefix("*") { target.removeFirst() }
      let base = (target as NSString).lastPathComponent
      if base == fileName || target == fileName { return hex }
    }
    return nil
  }

  public static var currentArch: String {
    #if arch(arm64)
      return "arm64"
    #elseif arch(x86_64)
      return "x86_64"
    #else
      return "universal"
    #endif
  }

  private static func selectAsset(from assets: [RawAsset], arch: String) -> AppReleaseAsset? {
    let otherArch = arch == "arm64" ? "x86_64" : (arch == "x86_64" ? "arm64" : "")
    var best: (score: Int, asset: AppReleaseAsset)?

    for a in assets {
      let lower = a.name.lowercased()
      let kind: AppReleaseAsset.Kind
      if lower.hasSuffix(".zip") {
        kind = .zip
      } else if lower.hasSuffix(".dmg") {
        kind = .dmg
      } else {
        continue
      }
      // 跳过明显属于其他架构或系统的包
      if !otherArch.isEmpty && lower.contains(otherArch) && !lower.contains("universal") { continue }
      if lower.contains("win") || lower.contains("linux") { continue }
      guard let url = URL(string: a.browserDownloadUrl) else { continue }

      var score = (kind == .zip ? 100 : 50)
      if lower.contains(arch) { score += 20 }
      else if lower.contains("universal") { score += 10 }

      let candidate = AppReleaseAsset(
        name: a.name,
        kind: kind,
        downloadURL: url,
        size: a.size ?? 0,
        sha256: parseDigest(a.digest)
      )
      if best == nil || score > best!.score {
        best = (score, candidate)
      }
    }
    return best?.asset
  }

  private static func findChecksumAssetURL(in assets: [RawAsset], for assetName: String) -> URL? {
    let exact = "\(assetName.lowercased()).sha256"
    if let match = assets.first(where: { $0.name.lowercased() == exact }),
      let url = URL(string: match.browserDownloadUrl)
    {
      return url
    }
    if let sums = assets.first(where: {
      let n = $0.name.lowercased()
      return n == "sha256sums.txt" || n == "sha256sums" || n == "checksums.txt"
    }), let url = URL(string: sums.browserDownloadUrl) {
      return url
    }
    return nil
  }

  private static func parseDigest(_ digest: String?) -> String? {
    guard let digest else { return nil }
    let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hex = trimmed.hasPrefix("sha256:") ? String(trimmed.dropFirst(7)) : trimmed
    return isValidSHA256(hex) ? hex : nil
  }

  private static func isValidSHA256(_ hex: String) -> Bool {
    hex.count == 64 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
  }

  private static func parseISO8601(_ raw: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: raw) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: raw)
  }
}
