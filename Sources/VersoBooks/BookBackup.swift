// 书文件的备份：backups/books/<uid>/，一本一份，不会变所以只备份一次（同一块盘上是 APFS 克隆，几乎不占空间）。
// 打开书时发现文件不见了，自动从这里拿回来；备份也没有时，由用户重新选原来那个文件（relink）。

public import Foundation
public import VersoModels
import VersoStorage

extension LiveBookService {
  /// 书删掉以后备份再留这么久，和每日数据库备份的份数对得上
  static let keepRemoved: Int64 = 7 * 86_400_000
  static let removedMark = ".removed"

  /// 没备份过的书各备份一份，清掉早已删除的。返回新备份了几本
  @discardableResult
  public func backupBooks() throws(VersoError) -> Int {
    guard let backupDir else { return 0 }
    let fm = FileManager.default
    let files = try repo.files()
    var added = 0
    var failed: String?
    for f in files {
      let dest = backupDir.appending(path: f.uid), source = booksDir.appending(path: f.uid)
      if fm.fileExists(atPath: dest.path) {
        try? fm.removeItem(at: dest.appending(path: Self.removedMark))
        continue
      }
      guard matches(source.appending(path: f.fileName), f) else { continue }
      let partial = backupDir.appending(path: f.uid + ".partial")
      do {
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try? fm.removeItem(at: partial)
        try fm.copyItem(at: source, to: partial)
        try fm.moveItem(at: partial, to: dest)
        added += 1
      } catch {
        try? fm.removeItem(at: partial)
        failed = "\(f.uid)：\(error)"
      }
    }
    pruneRemoved(Set(files.map(\.uid)), in: backupDir)
    if let failed { throw .internal("备份书失败 \(failed)") }
    return added
  }

  /// 库里已经没有的：先记下时间，过了期限再删。库被换成旧的或空的时，不会马上把备份清光
  private func pruneRemoved(_ alive: Set<String>, in dir: URL) {
    let fm = FileManager.default
    for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where UUID(uuidString: name) != nil && !alive.contains(name) {
      let mark = dir.appending(path: name).appending(path: Self.removedMark)
      guard let since = (try? String(contentsOf: mark, encoding: .utf8)).flatMap(Int64.init) else {
        try? "\(clock.now())".write(to: mark, atomically: true, encoding: .utf8)
        continue
      }
      if clock.now() - since > Self.keepRemoved { try? fm.removeItem(at: dir.appending(path: name)) }
    }
  }

  /// 文件不见了：从备份拿回来。拿不回来返回 false
  func restoreFromBackup(_ f: BookFile) -> Bool {
    guard let backupDir else { return false }
    let from = backupDir.appending(path: f.uid)
    guard matches(from.appending(path: f.fileName), f) else { return false }
    let cover = try? Data(contentsOf: from.appending(path: Self.coverName))
    return (try? put(from.appending(path: f.fileName), for: f, cover: cover)) != nil
  }

  public func hasFile(_ bookId: Int64) -> Bool {
    guard let f = try? repo.file(bookId) else { return true }
    return FileManager.default.fileExists(atPath: booksDir.appending(path: f.uid).appending(path: f.fileName).path)
  }

  public func relink(_ bookId: Int64, to url: URL) throws(VersoError) {
    let f = try repo.file(bookId)
    let source = url.resolvingSymlinksInPath()
    // 章的位置、划线都按原来那个文件记，内容差一点就对不上
    guard BookParser.hash(try BookParser.read(source)) == f.fileHash else {
      throw VersoError(.validation, "这不是原来那个文件，内容对不上。请选当初导入的那一份。")
    }
    let cover = (try? BookParser.parse(source))?.cover
    do { try put(source, for: f, cover: cover) } catch { throw VersoError(.internal, "没能把书放回书架，可能是磁盘空间不够。", detail: "\(error)") }
  }

  private func matches(_ url: URL, _ f: BookFile) -> Bool {
    guard let data = try? BookParser.read(url) else { return false }
    return BookParser.hash(data) == f.fileHash
  }

  private func put(_ source: URL, for f: BookFile, cover: Data?) throws {
    let fm = FileManager.default
    let dir = booksDir.appending(path: f.uid), dest = dir.appending(path: f.fileName)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let partial = dir.appending(path: ".partial")
    try? fm.removeItem(at: partial)
    try fm.copyItem(at: source, to: partial)
    try? fm.removeItem(at: dest)
    try fm.moveItem(at: partial, to: dest)
    let coverURL = dir.appending(path: Self.coverName)
    if let cover, !fm.fileExists(atPath: coverURL.path) { try? cover.write(to: coverURL) }
  }
}
