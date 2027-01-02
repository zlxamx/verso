// 应用内更新器：检查 → 下载 → 安装并重启三步分离，基于 GitHub Releases + SHA-256 校验。
// 安装完成后自动清理下载归档、解压临时目录与旧包备份；启动时也会补清残留的旧版本缓存。

import AppKit
import CryptoKit
import Foundation
import Observation
import VersoModels

enum UpdateStage: Sendable, Equatable {
  case check
  case download
  case install
}

enum UpdateState: Equatable {
  case idle
  case checking
  case upToDate(checkedAt: Date)
  case available(AppReleaseInfo)
  case downloading(AppReleaseInfo, received: Int64, total: Int64)
  case readyToInstall(AppReleaseInfo, fileURL: URL)
  case installing(AppReleaseInfo)
  case failed(stage: UpdateStage, message: String, release: AppReleaseInfo?)

  var release: AppReleaseInfo? {
    switch self {
    case .available(let r), .downloading(let r, _, _), .readyToInstall(let r, _), .installing(let r): return r
    case .failed(_, _, let r): return r
    case .idle, .checking, .upToDate: return nil
    }
  }

  var hasUpdate: Bool { release != nil }
}

@MainActor
@Observable
final class AppUpdater {
  nonisolated static var latestReleaseURL: URL {
    if let override = ProcessInfo.processInfo.environment["VERSO_UPDATE_URL"],
      let url = URL(string: override)
    {
      return url
    }
    return URL(string: "https://api.github.com/repos/zlxamx/verso/releases/latest")!
  }
  private static let autoCheckKey = "verso.autoCheckUpdates"

  private(set) var state: UpdateState = .idle
  var autoCheckOnLaunch: Bool {
    didSet { UserDefaults.standard.set(autoCheckOnLaunch, forKey: Self.autoCheckKey) }
  }

  /// 发现新版本时的回调（仅静默检查触发，给 AppStore 弹轻提示）
  @ObservationIgnored var onSilentUpdateFound: ((AppReleaseInfo) -> Void)?
  @ObservationIgnored private var activeDownload: UpdateDownloadSession?
  @ObservationIgnored private var checkTask: Task<Void, Never>?

  init() {
    if UserDefaults.standard.object(forKey: Self.autoCheckKey) == nil {
      self.autoCheckOnLaunch = true
    } else {
      self.autoCheckOnLaunch = UserDefaults.standard.bool(forKey: Self.autoCheckKey)
    }
    let current = AppInfo.semVer
    Task.detached(priority: .utility) {
      UpdateCache.cleanupStale(currentVersion: current)
    }
  }

  // MARK: - 第一步：检查更新

  func check(manual: Bool) {
    if case .checking = state { return }
    if case .downloading = state { return }
    if case .installing = state { return }

    let previousState = state
    if manual { state = .checking }

    checkTask?.cancel()
    checkTask = Task {
      do {
        let release = try await Self.fetchLatestRelease()
        guard !Task.isCancelled else { return }
        let current = AppInfo.semVer
        if release.version > current {
          if let cached = UpdateCache.cachedFile(for: release) {
            state = .readyToInstall(release, fileURL: cached)
          } else {
            state = .available(release)
          }
          Log.info("发现新版本：\(release.tagName)（当前 \(current)）", "update")
          if !manual { onSilentUpdateFound?(release) }
        } else {
          if manual || !previousState.hasUpdate {
            state = .upToDate(checkedAt: Date())
          }
          Log.info("检查更新：已是最新版本（\(current)）", "update")
        }
      } catch is CancellationError {
        return
      } catch {
        Log.error("检查更新失败：\(error.localizedDescription)", "update")
        if manual {
          state = .failed(stage: .check, message: Self.friendlyError(error), release: nil)
        } else {
          state = previousState
        }
      }
    }
  }

  // MARK: - 第二步：下载更新

  func download() {
    guard let release = state.release else { return }
    if case .downloading = state { return }
    if case .installing = state { return }

    let expectedTotal = release.asset.size
    state = .downloading(release, received: 0, total: expectedTotal)

    // 下载新版本前先清掉其他旧版本的缓存，确保磁盘最多只留一份待装包
    let tagName = release.tagName
    Task.detached(priority: .utility) {
      UpdateCache.cleanupOtherVersions(keeping: tagName)
    }

    let session = UpdateDownloadSession(
      url: release.asset.downloadURL,
      onProgress: { [weak self] received, total in
        Task { @MainActor [weak self] in
          guard let self, case .downloading(let r, _, _) = self.state, r.tagName == release.tagName else { return }
          self.state = .downloading(r, received: received, total: total > 0 ? total : expectedTotal)
        }
      },
      onFinished: { [weak self] result in
        Task { @MainActor [weak self] in
          await self?.handleDownloadFinished(release: release, result: result)
        }
      }
    )
    activeDownload = session
    session.start()
  }

  func cancelDownload() {
    guard case .downloading(let release, _, _) = state else { return }
    activeDownload?.cancel()
    activeDownload = nil
    state = .available(release)
    let tag = release.tagName
    Task.detached(priority: .utility) {
      UpdateCache.removeVersion(tag)
    }
  }

  private func handleDownloadFinished(release: AppReleaseInfo, result: Result<URL, any Error>) async {
    activeDownload = nil
    switch result {
    case .failure(let error):
      if (error as? URLError)?.code == .cancelled {
        state = .available(release)
        return
      }
      Log.error("下载更新失败：\(error.localizedDescription)", "update")
      state = .failed(stage: .download, message: Self.friendlyError(error), release: release)
    case .success(let tempFile):
      do {
        let dest = try await Task.detached(priority: .userInitiated) {
          try UpdateCache.storeAndVerify(tempFile: tempFile, release: release)
        }.value
        Log.info("更新包已就绪：\(dest.lastPathComponent)", "update")
        state = .readyToInstall(release, fileURL: dest)
      } catch {
        try? FileManager.default.removeItem(at: tempFile)
        Log.error("更新包校验失败：\(error.localizedDescription)", "update")
        state = .failed(stage: .download, message: Self.friendlyError(error), release: release)
      }
    }
  }

  // MARK: - 第三步：安装并重启

  func installAndRelaunch() {
    guard case .readyToInstall(let release, let fileURL) = state else { return }
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      state = .available(release)
      return
    }
    state = .installing(release)
    let targetApp = Bundle.main.bundleURL
    let expectedBundleID = Bundle.main.bundleIdentifier ?? "local.verso.reader"
    let relaunchDB = ProcessInfo.processInfo.environment["VERSO_DB"] ?? ""
    let pid = ProcessInfo.processInfo.processIdentifier

    Task {
      do {
        try await Task.detached(priority: .userInitiated) {
          try UpdateInstaller.prepareAndScheduleSwap(
            archiveURL: fileURL,
            assetKind: release.asset.kind,
            cacheVersionDir: fileURL.deletingLastPathComponent(),
            targetAppURL: targetApp,
            expectedBundleID: expectedBundleID,
            relaunchDB: relaunchDB,
            currentPID: pid
          )
        }.value
        Log.info("更新已排期，退出并重启到 \(release.tagName)", "update")
        // 在任务外面退出：退出前要等笔记的保存任务（AppDelegate.applicationShouldTerminate）
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
      } catch {
        Log.error("安装更新失败：\(error.localizedDescription)", "update")
        state = .failed(stage: .install, message: Self.friendlyError(error), release: release)
      }
    }
  }

  /// 清理已下载但未安装的缓存包并退回「发现新版本」状态
  func discardDownloaded() {
    guard case .readyToInstall(let release, _) = state else { return }
    let tag = release.tagName
    state = .available(release)
    Task.detached(priority: .utility) {
      UpdateCache.removeVersion(tag)
    }
  }

  func revealDownloadedInFinder() {
    guard case .readyToInstall(_, let fileURL) = state else { return }
    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
  }

  // MARK: - 网络与文案

  nonisolated private static func fetchLatestRelease() async throws -> AppReleaseInfo {
    var req = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("Verso", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      throw UpdaterError.network("服务器响应无效")
    }
    if http.statusCode == 404 {
      throw UpdaterError.network("仓库还没有已发布的正式版本")
    }
    if http.statusCode == 403 || http.statusCode == 429 {
      // 未登录的 GitHub API 每个 IP 每小时只有 60 次，走代理时出口 IP 常与很多人共用，很容易被用完；
      // 改走不占 API 配额的网页跳转拿最新版本号
      Log.info("GitHub API 返回 \(http.statusCode)（剩余配额 \(http.value(forHTTPHeaderField: "x-ratelimit-remaining") ?? "?")），改用网页跳转检查", "update")
      if let info = try? await fetchLatestReleaseFromPage() { return info }
      throw UpdaterError.network("GitHub 接口请求过于频繁，请稍后再试")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw UpdaterError.network("检查更新失败（HTTP \(http.statusCode)）")
    }
    guard let info = GitHubReleaseParser.parse(data) else {
      throw UpdaterError.network("最新 Release 缺少可用的 macOS 安装包")
    }
    return info
  }

  /// HEAD 请求 releases/latest，跟随跳转后从最终地址（/releases/tag/<tag>）取版本号
  nonisolated private static func fetchLatestReleaseFromPage() async throws -> AppReleaseInfo {
    let page = URL(string: "https://github.com/zlxamx/verso/releases/latest")!
    var req = URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    req.httpMethod = "HEAD"
    req.setValue("Verso", forHTTPHeaderField: "User-Agent")
    let (_, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
      let finalURL = http.url, let info = GitHubReleaseParser.fromLatestRedirect(finalURL)
    else {
      throw UpdaterError.network("无法从 Release 页面读取最新版本")
    }
    return info
  }

  private static func friendlyError(_ error: any Error) -> String {
    if let e = error as? UpdaterError { return e.message }
    if let urlErr = error as? URLError {
      switch urlErr.code {
      case .notConnectedToInternet: return "当前没有网络连接"
      case .timedOut: return "连接超时，请稍后重试"
      case .cannotFindHost, .cannotConnectToHost: return "无法连接到 GitHub，请检查网络"
      default: break
      }
    }
    return error.localizedDescription
  }
}

nonisolated enum UpdaterError: Error, LocalizedError {
  case network(String)
  case integrity(String)
  case install(String)

  var message: String {
    switch self {
    case .network(let s), .integrity(let s), .install(let s): return s
    }
  }

  var errorDescription: String? { message }
}

// MARK: - 下载会话（nonisolated，安全桥接 URLSessionDownloadDelegate）

nonisolated private final class UpdateDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let url: URL
  private let onProgress: @Sendable (Int64, Int64) -> Void
  private let onFinished: @Sendable (Result<URL, any Error>) -> Void
  private let lock = NSLock()
  private var session: URLSession?
  private var task: URLSessionDownloadTask?
  private var finished = false

  init(
    url: URL,
    onProgress: @escaping @Sendable (Int64, Int64) -> Void,
    onFinished: @escaping @Sendable (Result<URL, any Error>) -> Void
  ) {
    self.url = url
    self.onProgress = onProgress
    self.onFinished = onFinished
  }

  func start() {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 30
    cfg.timeoutIntervalForResource = 600
    let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    var req = URLRequest(url: url)
    req.setValue("Verso", forHTTPHeaderField: "User-Agent")
    let t = s.downloadTask(with: req)
    lock.withLock {
      session = s
      task = t
    }
    t.resume()
  }

  func cancel() {
    let (s, t) = lock.withLock { (session, task) }
    t?.cancel()
    s?.invalidateAndCancel()
  }

  private func complete(_ result: Result<URL, any Error>) {
    let shouldCall: Bool = lock.withLock {
      if finished { return false }
      finished = true
      return true
    }
    guard shouldCall else { return }
    let s = lock.withLock { session }
    s?.finishTasksAndInvalidate()
    onFinished(result)
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    onProgress(totalBytesWritten, totalBytesExpectedToWrite)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      complete(.failure(UpdaterError.network("下载失败（HTTP \(http.statusCode)）")))
      return
    }
    // location 在本回调返回后就会被系统删除，立刻移到独立临时文件
    let preserved = FileManager.default.temporaryDirectory
      .appending(path: "verso-update-\(UUID().uuidString).tmp")
    do {
      try FileManager.default.moveItem(at: location, to: preserved)
      complete(.success(preserved))
    } catch {
      complete(.failure(error))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    if let error { complete(.failure(error)) }
  }
}

// MARK: - 缓存与清理（防止更新包堆积导致磁盘膨胀）

nonisolated enum UpdateCache {
  static var rootDir: URL {
    // 自查用单独的一处，不清掉装好的 Verso 下载的包
    if let dir = ProcessInfo.processInfo.environment["VERSO_UPDATE_CACHE"] { return URL(filePath: dir, directoryHint: .isDirectory) }
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appending(path: "Verso/Updates", directoryHint: .isDirectory)
  }

  static func versionDir(for tagName: String) -> URL {
    let safe = tagName.replacingOccurrences(of: #"[^0-9A-Za-z._-]"#, with: "_", options: .regularExpression)
    return rootDir.appending(path: safe, directoryHint: .isDirectory)
  }

  static func cachedFile(for release: AppReleaseInfo) -> URL? {
    let url = versionDir(for: release.tagName).appending(path: release.asset.name)
    guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      vals.isRegularFile == true, (vals.fileSize ?? 0) > 0
    else { return nil }
    if let expected = release.asset.sha256 {
      guard let actual = try? sha256Hex(of: url), actual == expected else {
        try? FileManager.default.removeItem(at: url)
        return nil
      }
    }
    return url
  }

  static func storeAndVerify(tempFile: URL, release: AppReleaseInfo) throws -> URL {
    try verify(tempFile, release: release)
    let dir = versionDir(for: release.tagName)
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appending(path: release.asset.name)
    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
    try fm.moveItem(at: tempFile, to: dest)
    return dest
  }

  /// 拿不到校验值也算不通过：不能让没校验过的包显示「可以安装」
  static func verify(_ file: URL, release: AppReleaseInfo) throws {
    guard let expected = resolveExpectedSHA256(for: release) else {
      throw UpdaterError.integrity("下载不到校验文件，无法确认安装包是否完整，请稍后重试")
    }
    guard try sha256Hex(of: file) == expected else {
      throw UpdaterError.integrity("安装包 SHA-256 校验不一致，请重新下载")
    }
  }

  static func removeVersion(_ tagName: String) {
    try? FileManager.default.removeItem(at: versionDir(for: tagName))
  }

  static func cleanupOtherVersions(keeping tagName: String) {
    let fm = FileManager.default
    let keepName = versionDir(for: tagName).lastPathComponent
    guard let entries = try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil) else { return }
    for entry in entries where entry.lastPathComponent != keepName {
      try? fm.removeItem(at: entry)
    }
  }

  /// 启动时清理：删掉残留的 staging-* 目录，以及 <= 当前版本的已下载安装包
  static func cleanupStale(currentVersion: SemVer) {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil) else { return }
    for entry in entries {
      let name = entry.lastPathComponent
      if name.hasPrefix("staging-") {
        try? fm.removeItem(at: entry)
        continue
      }
      if let v = SemVer(name), v <= currentVersion {
        try? fm.removeItem(at: entry)
      }
    }
  }

  private static func resolveExpectedSHA256(for release: AppReleaseInfo) -> String? {
    if let digest = release.asset.sha256 { return digest }
    guard let url = release.checksumAssetURL else { return nil }
    // 同步读取几百字节的 SHA256SUMS.txt（已在后台线程执行）
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    req.setValue("Verso", forHTTPHeaderField: "User-Agent")
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var data: Data? }
    let box = Box()
    URLSession.shared.dataTask(with: req) { data, resp, _ in
      if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
        box.data = data
      }
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 10)
    guard let data = box.data, let text = String(data: data, encoding: .utf8) else { return nil }
    return GitHubReleaseParser.parseChecksum(text: text, fileName: release.asset.name)
  }

  static func sha256Hex(of fileURL: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

// MARK: - 解压、校验并排期原子替换与清理

nonisolated enum UpdateInstaller {
  static func prepareAndScheduleSwap(
    archiveURL: URL,
    assetKind: AppReleaseAsset.Kind,
    cacheVersionDir: URL,
    targetAppURL: URL,
    expectedBundleID: String,
    relaunchDB: String,
    currentPID: Int32
  ) throws {
    let fm = FileManager.default
    guard targetAppURL.pathExtension.lowercased() == "app" else {
      throw UpdaterError.install("当前不是从 .app 启动，无法自动替换安装")
    }
    let parentDir = targetAppURL.deletingLastPathComponent()
    guard fm.isWritableFile(atPath: parentDir.path) else {
      throw UpdaterError.install("没有写入「\(parentDir.path)」的权限，请手动打开下载的安装包覆盖安装")
    }

    let stagingDir = UpdateCache.rootDir.appending(path: "staging-\(UUID().uuidString)", directoryHint: .isDirectory)
    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

    var keepStagingForHelper = false
    defer {
      if !keepStagingForHelper { try? fm.removeItem(at: stagingDir) }
    }

    let stagedApp = try extractApp(from: archiveURL, kind: assetKind, into: stagingDir)
    try validateApp(at: stagedApp, expectedBundleID: expectedBundleID)

    let script = """
    pid="$1"
    src="$2"
    dst="$3"
    staging="$4"
    cache_dir="$5"
    relaunch_db="$6"
    backup="${dst}.verso-backup-$$"

    i=0
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do
      sleep 0.1
      i=$((i + 1))
    done

    if [ -e "$dst" ]; then
      mv "$dst" "$backup" || { rm -rf "$staging"; exit 1; }
    fi
    if mv "$src" "$dst"; then
      rm -rf "$backup" "$staging" "$cache_dir"
      if [ -n "$relaunch_db" ]; then
        VERSO_DB="$relaunch_db" "$dst/Contents/MacOS/Verso" >/dev/null 2>&1 &
      else
        /usr/bin/open "$dst"
      fi
    else
      [ -e "$backup" ] && mv "$backup" "$dst"
      rm -rf "$staging"
      exit 1
    fi
    """

    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = [
      "-c", script, "verso-updater",
      String(currentPID), stagedApp.path, targetAppURL.path,
      stagingDir.path, cacheVersionDir.path, relaunchDB
    ]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
    keepStagingForHelper = true
  }

  private static func extractApp(from archiveURL: URL, kind: AppReleaseAsset.Kind, into stagingDir: URL) throws -> URL {
    let fm = FileManager.default
    switch kind {
    case .zip:
      try runTool("/usr/bin/ditto", ["-xk", archiveURL.path, stagingDir.path], errorMessage: "解压更新包失败")
      guard let app = findAppBundle(in: stagingDir) else {
        throw UpdaterError.install("更新包里没有找到 Verso.app")
      }
      return app
    case .dmg:
      let mountDir = stagingDir.appending(path: "mnt", directoryHint: .isDirectory)
      try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
      try runTool(
        "/usr/bin/hdiutil",
        ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, archiveURL.path],
        errorMessage: "挂载 DMG 失败"
      )
      defer {
        _ = try? runTool("/usr/bin/hdiutil", ["detach", mountDir.path, "-force"], errorMessage: "")
      }
      guard let mountedApp = findAppBundle(in: mountDir) else {
        throw UpdaterError.install("DMG 里没有找到 Verso.app")
      }
      let copied = stagingDir.appending(path: mountedApp.lastPathComponent)
      try runTool("/usr/bin/ditto", [mountedApp.path, copied.path], errorMessage: "复制新版本失败")
      return copied
    }
  }

  private static func findAppBundle(in dir: URL) -> URL? {
    let fm = FileManager.default
    if let direct = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
      if let exact = direct.first(where: { $0.lastPathComponent == "Verso.app" }) { return exact }
      if let anyApp = direct.first(where: { $0.pathExtension.lowercased() == "app" }) { return anyApp }
    }
    return nil
  }

  private static func validateApp(at appURL: URL, expectedBundleID: String) throws {
    let plistURL = appURL.appending(path: "Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let bid = dict["CFBundleIdentifier"] as? String
    else {
      throw UpdaterError.install("新版本缺少有效的 Info.plist")
    }
    guard bid == expectedBundleID else {
      throw UpdaterError.install("新版本 Bundle ID 不匹配（\(bid)）")
    }
    _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appURL.path], errorMessage: "")
    try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path], errorMessage: "新版本签名校验失败")
    try UpdateSigner.check(appURL, UpdateSigner.ownRequirement())
  }

  @discardableResult
  private static func runTool(_ path: String, _ args: [String], errorMessage: String) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    let err = Pipe()
    p.standardOutput = out
    p.standardError = err
    try p.run()
    p.waitUntilExit()
    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    if p.terminationStatus != 0 {
      let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw UpdaterError.install(stderr.isEmpty ? errorMessage : "\(errorMessage)：\(stderr)")
    }
    return stdout
  }
}
