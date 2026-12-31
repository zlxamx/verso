// 设置（契约 §1 解码规则、§2.6、§6.2）。settings 表 'app' 键的 JSON 与 TS 版 src/main/services/settings.ts 共用：
// - 读：缺的键、类型不对的键、不认识的枚举值都取默认值；单价为 null 时回到默认价（与 TS 版 get() 相同）。
// - 写：读出原 JSON 字典，只覆盖本次改动的键再写回，本版本不认识的键原样保留。
// API Key 只进 Keychain，这里只给掩码。

public import VersoModels
import Foundation
import GRDB

public enum SettingsCodec {
  static let appKey = "app"

  /// JSON 字典 → Settings
  public static func decode(_ obj: [String: Any]) -> Settings {
    var s = Settings()
    func str(_ k: String) -> String? { obj[k] as? String }
    func bool(_ k: String) -> Bool? { (obj[k] as? NSNumber).flatMap { isBool($0) ? $0.boolValue : nil } }
    func int(_ k: String) -> Int? { (obj[k] as? NSNumber).flatMap { isBool($0) ? nil : $0.intValue } }
    func en<E: RawRepresentable>(_ k: String, _: E.Type) -> E? where E.RawValue == String { str(k).flatMap(E.init(rawValue:)) }

    if let v = str("baseUrl") { s.baseUrl = v }
    if let v = str("model") { s.model = v }
    if let v = en("translationStyle", TranslationStyle.self) { s.translationStyle = v }
    if let v = bool("translationQuoteStyle") { s.translationQuoteStyle = v }
    if let v = bool("showTokenEstimate") { s.showTokenEstimate = v }
    if let v = bool("autoTranslateTitles") { s.autoTranslateTitles = v }
    if let v = en("listTitleMode", ListTitleMode.self) { s.listTitleMode = v }
    if let v = int("refreshIntervalMin") { s.refreshIntervalMin = v }
    if let v = en("theme", Theme.self) { s.theme = v }
    if let v = en("accentColor", AccentColor.self) { s.accentColor = v }
    if let v = en("readerFont", ReaderFont.self) { s.readerFont = v }
    if let v = int("readerFontSize") { s.readerFontSize = v }
    if let v = en("readerLineHeight", ReaderLineHeight.self) { s.readerLineHeight = v }
    if let v = bool("sidebarShowUnreadCount") { s.sidebarShowUnreadCount = v }
    if let v = bool("hideReadFeeds") { s.hideReadFeeds = v }
    if let v = en("feedSortOrder", FeedSortOrder.self) { s.feedSortOrder = v }
    if let v = bool("showDockBadge") { s.showDockBadge = v }
    if let v = bool("launchAtLogin") { s.launchAtLogin = v }
    if let v = bool("reduceMotion") { s.reduceMotion = v }
    if let v = bool("showThumbnails") { s.showThumbnails = v }
    if let v = en("bookLayout", BookLayout.self) { s.bookLayout = v }
    if let v = int("bookFontSize"), Settings.bookFontSizes.contains(v) { s.bookFontSize = v }
    if let v = en("bookTheme", BookTheme.self) { s.bookTheme = v }
    if let v = bool("bookIndent") { s.bookIndent = v }
    if let v = en("translationEngine", TranslationEngine.self) { s.translationEngine = v }
    if let v = str("aiConsentHost") { s.aiConsentHost = v }
    // 快捷键：不认识的操作、不允许的键忽略；和默认相同的不存
    for (k, v) in obj["shortcuts"] as? [String: Any] ?? [:] {
      guard let a = ShortcutAction(rawValue: k), let key = v as? String, ShortcutAction.isAllowedKey(key), key != a.defaultKey else { continue }
      s.shortcuts[a] = key
    }
    // F 是后来加的（专注阅读）：以前把别的操作改成 F 的，保留用户的，专注另找一个没用的键
    if s.shortcuts[.toggleFocus] == nil, s.shortcuts.values.contains(ShortcutAction.toggleFocus.defaultKey) {
      let used = Set(ShortcutAction.allCases.map(s.shortcutKey))
      s.shortcuts[.toggleFocus] = "abcdefghijklmnopqrstuvwxyz".map(String.init).first { !used.contains($0) }
    }
    if !shortcutConflicts(s).isEmpty { s.shortcuts = [:] }
    let p = obj["price"] as? [String: Any] ?? [:]
    // 缺这个键 → 默认价；显式 null → 用户清空了，不填（S3-21 显示「—」）。
    // TS 版 settings.ts 用 `??` 把 null 也换回默认价，清空后永远显示不出「—」，这里不照搬。
    func num(_ k: String, _ fallback: Double?) -> Double? {
      guard let v = p[k] else { return fallback }
      if v is NSNull { return nil }
      return (v as? NSNumber).flatMap { isBool($0) ? fallback : $0.doubleValue } ?? fallback
    }
    let d = Price.default
    s.price = Price(
      inputPerM: num("inputPerM", d.inputPerM), outputPerM: num("outputPerM", d.outputPerM),
      offPeakInputPerM: num("offPeakInputPerM", d.offPeakInputPerM), offPeakOutputPerM: num("offPeakOutputPerM", d.offPeakOutputPerM))
    return s
  }

  /// 把 new 相对 old 改动过的键写进 obj（其余键，包括不认识的，原样保留）
  public static func merge(_ obj: [String: Any], old: Settings, new: Settings) -> [String: Any] {
    var o = obj
    func put<T: Equatable>(_ k: String, _ a: T, _ b: T, _ v: Any) { if a != b { o[k] = v } }
    put("baseUrl", old.baseUrl, new.baseUrl, new.baseUrl)
    put("model", old.model, new.model, new.model)
    put("translationStyle", old.translationStyle, new.translationStyle, new.translationStyle.rawValue)
    put("translationQuoteStyle", old.translationQuoteStyle, new.translationQuoteStyle, new.translationQuoteStyle)
    put("showTokenEstimate", old.showTokenEstimate, new.showTokenEstimate, new.showTokenEstimate)
    put("autoTranslateTitles", old.autoTranslateTitles, new.autoTranslateTitles, new.autoTranslateTitles)
    put("listTitleMode", old.listTitleMode, new.listTitleMode, new.listTitleMode.rawValue)
    put("refreshIntervalMin", old.refreshIntervalMin, new.refreshIntervalMin, new.refreshIntervalMin)
    put("theme", old.theme, new.theme, new.theme.rawValue)
    put("accentColor", old.accentColor, new.accentColor, new.accentColor.rawValue)
    put("readerFont", old.readerFont, new.readerFont, new.readerFont.rawValue)
    put("readerFontSize", old.readerFontSize, new.readerFontSize, new.readerFontSize)
    put("readerLineHeight", old.readerLineHeight, new.readerLineHeight, new.readerLineHeight.rawValue)
    put("sidebarShowUnreadCount", old.sidebarShowUnreadCount, new.sidebarShowUnreadCount, new.sidebarShowUnreadCount)
    put("hideReadFeeds", old.hideReadFeeds, new.hideReadFeeds, new.hideReadFeeds)
    put("feedSortOrder", old.feedSortOrder, new.feedSortOrder, new.feedSortOrder.rawValue)
    put("showDockBadge", old.showDockBadge, new.showDockBadge, new.showDockBadge)
    put("launchAtLogin", old.launchAtLogin, new.launchAtLogin, new.launchAtLogin)
    put("reduceMotion", old.reduceMotion, new.reduceMotion, new.reduceMotion)
    put("showThumbnails", old.showThumbnails, new.showThumbnails, new.showThumbnails)
    put("bookLayout", old.bookLayout, new.bookLayout, new.bookLayout.rawValue)
    put("bookFontSize", old.bookFontSize, new.bookFontSize, new.bookFontSize)
    put("bookTheme", old.bookTheme, new.bookTheme, new.bookTheme.rawValue)
    put("bookIndent", old.bookIndent, new.bookIndent, new.bookIndent)
    if old.translationEngine != new.translationEngine { o["translationEngine"] = new.translationEngine?.rawValue }
    put("aiConsentHost", old.aiConsentHost, new.aiConsentHost, new.aiConsentHost)
    if old.shortcuts != new.shortcuts {
      o["shortcuts"] = Dictionary(uniqueKeysWithValues: new.shortcuts.map { ($0.key.rawValue, $0.value) })
    }
    if old.price != new.price {
      var p = o["price"] as? [String: Any] ?? [:]
      func pp(_ k: String, _ a: Double?, _ b: Double?) { if a != b { p[k] = b.map { $0 as Any } ?? NSNull() } }
      pp("inputPerM", old.price.inputPerM, new.price.inputPerM)
      pp("outputPerM", old.price.outputPerM, new.price.outputPerM)
      pp("offPeakInputPerM", old.price.offPeakInputPerM, new.price.offPeakInputPerM)
      pp("offPeakOutputPerM", old.price.offPeakOutputPerM, new.price.offPeakOutputPerM)
      o["price"] = p
    }
    return o
  }

  /// 校验（§2.6）：readerFontSize 15–18，refreshIntervalMin ≥ 0，baseUrl 以 http(s):// 开头
  public static func validate(_ s: Settings) throws(VersoError) {
    guard s.baseUrl.hasPrefix("http://") || s.baseUrl.hasPrefix("https://") else {
      throw VersoError(.validation, "接口地址需要以 http:// 或 https:// 开头。")
    }
    guard s.refreshIntervalMin >= 0 else { throw VersoError(.validation, "刷新间隔需要是不小于 0 的整数。") }
    guard (15...18).contains(s.readerFontSize) else { throw VersoError(.validation, "正文字号需要在 15 到 18 之间。") }
    guard Settings.bookFontSizes.contains(s.bookFontSize) else { throw VersoError(.validation, "读书的字号需要在 14 到 30 之间。") }
    guard s.shortcuts.values.allSatisfy(ShortcutAction.isAllowedKey) else { throw VersoError(.validation, "快捷键只能是字母、数字或符号单键。") }
    if let key = shortcutConflicts(s).first { throw VersoError(.validation, "快捷键「\(key.uppercased())」被多个操作使用。") }
  }

  /// 被多个操作共用的键
  public static func shortcutConflicts(_ s: Settings) -> [String] {
    let keys = ShortcutAction.allCases.map(s.shortcutKey)
    return Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
  }

  static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

  static func parse(_ raw: String?) -> [String: Any] {
    guard let raw, let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return [:] }
    return obj
  }

  static func serialize(_ obj: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
  }
}

public struct LiveSettingsService: SettingsService {
  let db: LibraryDatabase
  let secrets: any SecretStoring

  public init(_ db: LibraryDatabase, secrets: any SecretStoring) {
    self.db = db
    self.secrets = secrets
  }

  public func get() async throws(VersoError) -> (Settings, ApiKeyStatus) {
    (try settings(), try keyStatus())
  }

  public func settings() throws(VersoError) -> Settings {
    try wrap("读取设置") { try db.writer.read(Self.fetch) }
  }

  public func update(_ edit: @Sendable (inout Settings) -> Void) async throws(VersoError) -> Settings {
    try wrap("保存设置") {
      try db.writer.write { db -> Settings in
        let obj = SettingsCodec.parse(try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'app'"))
        let old = SettingsCodec.decode(obj)
        var new = old
        edit(&new)
        try SettingsCodec.validate(new)
        let merged = SettingsCodec.merge(obj, old: old, new: new)
        try db.execute(
          sql: "INSERT INTO settings (key, value) VALUES ('app', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
          arguments: [try SettingsCodec.serialize(merged)])
        return SettingsCodec.decode(merged)
      }
    }
  }

  public func observe() -> AsyncStream<Settings> { db.observe("settings", Self.fetch) }

  public func setApiKey(_ key: String) async throws(VersoError) -> ApiKeyStatus {
    try secrets.write(key)
    return try keyStatus()
  }

  public func clearApiKey() async throws(VersoError) -> ApiKeyStatus {
    try secrets.delete()
    return try keyStatus()
  }

  func keyStatus() throws(VersoError) -> ApiKeyStatus {
    guard let key = try secrets.read() else { return ApiKeyStatus(configured: false, masked: nil) }
    return ApiKeyStatus(configured: true, masked: maskApiKey(key))
  }

  static func fetch(_ db: Database) throws -> Settings {
    SettingsCodec.decode(SettingsCodec.parse(try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'app'")))
  }
}
