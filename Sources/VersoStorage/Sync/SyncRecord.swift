// 同步的数据格式和合并规则。纯计算，不碰数据库，也不管怎么传。

public import VersoModels

public enum SyncKind: String, Codable, Sendable, CaseIterable {
  /// key = 订阅地址
  case feed
  /// key = 订阅地址 + 换行 + guid。只同步已读、星标、读到哪，文章各设备自己抓
  case article
  /// key = 随机编号，第一次同步时发
  case excerpt
}

public struct SyncField: Codable, Equatable, Sendable {
  public var value: String
  /// 什么时候改成这样的；0 = 开始同步之前就这样，不知道
  public var at: EpochMillis
  public init(_ value: String, at: EpochMillis) {
    self.value = value
    self.at = at
  }
}

public struct SyncRecord: Codable, Equatable, Sendable {
  public var kind: SyncKind
  public var key: String
  public var fields: [String: SyncField]
  /// 非空 = 已经删除（留着记录，别的设备才知道）
  public var deletedAt: EpochMillis?
  public init(kind: SyncKind, key: String, fields: [String: SyncField], deletedAt: EpochMillis? = nil) {
    self.kind = kind
    self.key = key
    self.fields = fields
    self.deletedAt = deletedAt
  }

  /// 内容一样（不看时间）
  func sameContent(_ o: SyncRecord) -> Bool {
    (deletedAt == nil) == (o.deletedAt == nil) && fields.mapValues(\.value) == o.fields.mapValues(\.value)
  }
  var lastChange: EpochMillis { fields.values.map(\.at).max() ?? 0 }
}

enum SyncMerge {
  /// 没有同步过的文章当作未读、没星标、没读过：只有一边动过的就听那一边的
  static func untouched(_ kind: SyncKind) -> [String: String] { kind == .article ? ["read": "0", "starred": "0", "progress": ""] : [:] }

  static func changed(_ r: SyncRecord, from base: SyncRecord?) -> [String: SyncField] {
    let old = base.flatMap { $0.deletedAt == nil ? $0.fields.mapValues(\.value) : nil } ?? untouched(r.kind)
    return r.fields.filter { old[$0.key] != $0.value.value }
  }

  /// 本机这条现在的样子
  enum Mine {
    /// 本机没有，也不是本机删的
    case absent
    case present(SyncRecord)
    case deleted(EpochMillis)
  }

  /// base 是上次一致的样子（nil = 从没同步过这条）。keep：不能因为对方删了就删（摘录挂在卡片上）
  static func merge(base: SyncRecord?, mine: Mine, remote: SyncRecord, keep: Bool = false) -> SyncRecord {
    switch mine {
    case .absent: return remote
    case .deleted(let at):
      guard remote.deletedAt == nil else { return remote }
      let edits = changed(remote, from: base)
      // 一边删一边改：写过字的留下；订阅源看谁在后
      let back = remote.kind == .excerpt ? !edits.isEmpty : (edits.values.map(\.at).max() ?? 0) > at
      return back ? remote : SyncRecord(kind: remote.kind, key: remote.key, fields: remote.fields, deletedAt: at)
    case .present(let m):
      guard let deletedAt = remote.deletedAt else { return fields(base: base, m, remote) }
      // 从没同步过的设备刚加入：不能一上来就删它的订阅
      guard let base, base.deletedAt == nil else { return base == nil || m.lastChange > deletedAt ? m : remote }
      let edits = changed(m, from: base)
      if remote.kind == .excerpt { return keep || !edits.isEmpty ? m : remote }
      return (edits.values.map(\.at).max() ?? 0) > deletedAt ? m : remote
    }
  }

  private static func fields(base: SyncRecord?, _ mine: SyncRecord, _ remote: SyncRecord) -> SyncRecord {
    var out = remote
    let (a, b) = (changed(mine, from: base), changed(remote, from: base))
    for (name, m) in a {
      guard let r = b[name] else {
        out.fields[name] = m
        continue
      }
      if r.value == m.value { continue }
      if remote.kind == .excerpt, name == "note" {
        out.fields[name] = bothNotes(m, r)
      } else if m.at > r.at {
        out.fields[name] = m
      }
    }
    return out
  }

  /// 两边都改了同一条想法：都留下，新的在前；一段包含另一段时只留长的
  static func bothNotes(_ a: SyncField, _ b: SyncField) -> SyncField {
    let (new, old) = a.at > b.at ? (a, b) : (b, a)
    if new.value.contains(old.value) { return new }
    if old.value.contains(new.value) { return SyncField(old.value, at: new.at) }
    return SyncField(new.value + "\n\n" + old.value, at: new.at)
  }
}

// MARK: - 传输

public struct SyncRemote: Equatable, Sendable {
  public var record: SyncRecord
  /// 服务器给的版本标记，每次保存都变
  public var version: String
  public init(record: SyncRecord, version: String) {
    self.record = record
    self.version = version
  }
}

public struct SyncUpload: Equatable, Sendable {
  public var record: SyncRecord
  /// 基于哪个版本改的；nil = 新的
  public var base: String?
}

public enum SyncSaved: Equatable, Sendable {
  case saved(version: String)
  /// 服务器上已经不是那个版本了，附上现在的
  case conflict(SyncRemote)
}

/// 怎么传（以后是 iCloud）。测试里用内存里的假服务器
public protocol SyncTransport: Sendable {
  /// token 之后变过的；nil = 从头取。自己存的也会再收到，版本相同会跳过
  func changes(since token: String?) async throws(VersoError) -> (changes: [SyncRemote], token: String)
  /// 结果和传进去的一一对应
  func save(_ uploads: [SyncUpload]) async throws(VersoError) -> [SyncSaved]
}

public struct SyncSummary: Equatable, Sendable {
  public var received = 0
  public var sent = 0
}
