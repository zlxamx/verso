// S1-03 / S1-04 与 tests/settings.test.ts 的移植。
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

@Suite("设置")
struct SettingsTests {
  func make(_ raw: String? = nil) throws -> (LibraryDatabase, LiveSettingsService, InMemorySecretStore) {
    let db = try LibraryDatabase.inMemory()
    if let raw { try db.writer.write { try $0.execute(sql: "INSERT INTO settings (key, value) VALUES ('app', ?)", arguments: [raw]) } }
    let secrets = InMemorySecretStore()
    return (db, LiveSettingsService(db, secrets: secrets), secrets)
  }

  func rawApp(_ db: LibraryDatabase) throws -> [String: Any] {
    let raw = try db.writer.read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = 'app'") } ?? "{}"
    return try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
  }

  @Test("写入后能读回，未写的项用默认值")
  func roundTrip() async throws {
    let (_, s, _) = try make()
    #expect(try await s.get().0.theme == .system)
    _ = try await s.update { $0.theme = .dark }
    let got = try await s.get().0
    #expect(got.theme == .dark)
    #expect(got.model == "deepseek-flash")
    #expect(got.price == Price(inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4))
  }

  @Test("显示文章缩略图：缺键时默认开，关掉后能读回")
  func showThumbnails() async throws {
    let (db, s, _) = try make(#"{"theme":"dark"}"#)
    #expect(try await s.get().0.showThumbnails)
    _ = try await s.update { $0.showThumbnails = false }
    #expect(try await s.get().0.showThumbnails == false)
    #expect(try rawApp(db)["showThumbnails"] as? Bool == false)
  }

  @Test("读书的版式：默认滚动，选了双页能读回；不认识的值当滚动")
  func bookLayout() async throws {
    let (db, s, _) = try make(#"{"theme":"dark"}"#)
    #expect(try await s.get().0.bookLayout == .spread)
    _ = try await s.update { $0.bookLayout = .scroll }
    #expect(try await s.get().0.bookLayout == .scroll)
    #expect(try rawApp(db)["bookLayout"] as? String == "scroll")
    #expect(SettingsCodec.decode(["bookLayout": "x"]).bookLayout == .spread)
    #expect(try await s.get().0.bookFontSize == 18)
    #expect(try await s.get().0.bookIndent == false)
    _ = try await s.update { $0.bookFontSize = 24; $0.bookTheme = .sepia; $0.bookIndent = true }
    let v = try await s.get().0
    #expect(v.bookFontSize == 24 && v.bookTheme == .sepia && v.bookIndent)
    #expect(SettingsCodec.decode(["bookFontSize": 99, "bookTheme": "x"]).bookFontSize == 18)
    await #expect(throws: VersoError.self) { try await s.update { $0.bookFontSize = 40 } }
  }

  @Test("单价只改一项时另一项保留")
  func pricePartial() async throws {
    let (_, s, _) = try make()
    _ = try await s.update { $0.price.inputPerM = 2; $0.price.outputPerM = 3 }
    _ = try await s.update { $0.price.inputPerM = 4; $0.price.outputPerM = 3 }
    let p = try await s.get().0.price
    #expect(p.inputPerM == 4 && p.outputPerM == 3 && p.offPeakInputPerM == 1)
  }

  @Test("清空的单价读回来仍是不填（显式 null），缺键才用默认价（S3-21）")
  func priceClearedStaysNil() async throws {
    let (_, s, _) = try make()
    _ = try await s.update { $0.price.inputPerM = nil; $0.price.outputPerM = nil }
    let p = try await s.get().0.price
    #expect(p.inputPerM == nil && p.outputPerM == nil)
    #expect(p.offPeakInputPerM == 1 && p.offPeakOutputPerM == 4)
  }

  @Test("接口地址必须是 http(s)；字号 15–18；刷新间隔 ≥ 0")
  func validation() async throws {
    let (db, s, _) = try make()
    await #expect(throws: VersoError(.validation, "接口地址需要以 http:// 或 https:// 开头。")) { try await s.update { $0.baseUrl = "ftp://x" } }
    await #expect(throws: VersoError(.validation, "正文字号需要在 15 到 18 之间。")) { try await s.update { $0.readerFontSize = 19 } }
    await #expect(throws: VersoError(.validation, "刷新间隔需要是不小于 0 的整数。")) { try await s.update { $0.refreshIntervalMin = -1 } }
    // 校验失败不写库
    let stored = try await db.writer.read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = 'app'") }
    #expect(stored == nil)
  }

  @Test("S1-03：19 项设置按 TS 版键名读取；缺的键、类型不对、未知枚举值取默认值；单价缺键取默认价、显式 null = 不填（S3 起，与 TS 版不同）")
  func decodeRules() throws {
    let s = SettingsCodec.decode([
      "baseUrl": "https://proxy.example.com", "model": "deepseek-pro", "translationStyle": "literal", "translationQuoteStyle": false,
      "showTokenEstimate": true, "autoTranslateTitles": true, "listTitleMode": "translation-only", "refreshIntervalMin": 0,
      "theme": "dark", "accentColor": "teal", "readerFont": "serif", "readerFontSize": 18, "readerLineHeight": "relaxed",
      "sidebarShowUnreadCount": false, "hideReadFeeds": true, "showDockBadge": false, "launchAtLogin": true, "reduceMotion": true,
      "price": ["inputPerM": 3, "outputPerM": NSNull(), "offPeakInputPerM": 1.5],
    ])
    var e = Settings()
    e.baseUrl = "https://proxy.example.com"
    e.model = "deepseek-pro"
    e.translationStyle = .literal
    e.translationQuoteStyle = false
    e.showTokenEstimate = true
    e.autoTranslateTitles = true
    e.listTitleMode = .translationOnly
    e.refreshIntervalMin = 0
    e.theme = .dark
    e.accentColor = .teal
    e.readerFont = .serif
    e.readerFontSize = 18
    e.readerLineHeight = .relaxed
    e.sidebarShowUnreadCount = false
    e.hideReadFeeds = true
    e.showDockBadge = false
    e.launchAtLogin = true
    e.reduceMotion = true
    e.price = Price(inputPerM: 3, outputPerM: nil, offPeakInputPerM: 1.5, offPeakOutputPerM: 4)
    #expect(s == e)
    // 类型不对 / 未知值 → 默认
    let d = SettingsCodec.decode(["theme": "sepia", "readerFontSize": "17", "showDockBadge": 1, "refreshIntervalMin": true])
    #expect(d == Settings())
  }

  @Test("S1-03：写回后原 JSON 里不认识的键还在，没改的键保持原值")
  func preservesUnknownKeys() async throws {
    let (db, s, _) = try make(#"{"theme":"light","futureFlag":{"a":[1,2]},"legacy":"x","price":{"inputPerM":null,"extra":9}}"#)
    _ = try await s.update { $0.accentColor = .pink }
    let obj = try rawApp(db)
    #expect(obj["accentColor"] as? String == "pink")
    #expect(obj["theme"] as? String == "light")
    #expect(obj["legacy"] as? String == "x")
    #expect((obj["futureFlag"] as? [String: Any])?["a"] as? [Int] == [1, 2])
    // 单价没改：原样保留（包括 null 和不认识的子键）
    let price = obj["price"] as? [String: Any]
    #expect(price?["inputPerM"] is NSNull)
    #expect(price?["extra"] as? Int == 9)
    #expect(obj.count == 5)
  }

  @Test("S1-04：API Key 存进钥匙串，返回 sk-••••••••8f2a 格式的掩码；库里没有明文")
  func apiKey() async throws {
    let (db, s, secrets) = try make()
    let out = try await s.setApiKey("  sk-1234567890abcdef8f2a ")
    #expect(out == ApiKeyStatus(configured: true, masked: "sk-••••••••8f2a"))
    #expect(try secrets.read() == "sk-1234567890abcdef8f2a")
    let dump = try await db.writer.read { try String.fetchAll($0, sql: "SELECT value FROM settings") }.joined()
    #expect(!dump.contains("sk-"))
    // 原生版不用 UserDefaults 存任何设置或密钥
    #expect(!"\(UserDefaults.standard.dictionaryRepresentation())".contains("sk-1234567890abcdef8f2a"))
    #expect(try await s.get().1 == out)
    #expect(try await s.clearApiKey() == ApiKeyStatus(configured: false, masked: nil))
    await #expect(throws: VersoError(.validation, "API Key 不能为空。")) { try await s.setApiKey("   ") }
  }

  @Test("observe：外观、开机启动、Dock 角标等设置改了立即推送（替代 Electron 版的 AppHooks 联动）")
  func observe() async throws {
    let (_, s, _) = try make()
    var it = s.observe().makeAsyncIterator()
    #expect(await it.next()?.launchAtLogin == false)
    _ = try await s.update { $0.launchAtLogin = true; $0.showDockBadge = false }
    let next = await it.next()
    #expect(next?.launchAtLogin == true && next?.showDockBadge == false)
  }
}

@Suite("密钥与游标")
struct KeyAndCursorTests {
  @Test("内存密钥存储：空值报 VALIDATION，读写删")
  func memoryStore() throws {
    let s = InMemorySecretStore()
    #expect(throws: VersoError(.validation, "API Key 不能为空。")) { try s.write("  \n") }
    try s.write(" sk-abc \n")
    #expect(try s.read() == "sk-abc")
    try s.delete()
    #expect(try s.read() == nil)
  }

  @Test("掩码格式")
  func mask() {
    #expect(maskApiKey("sk-1234567890abcdef8f2a") == "sk-••••••••8f2a")
    #expect(maskApiKey("abcdefghijkl") == "••••••••ijkl")
    #expect(maskApiKey("short") == "••••••••")
  }

  struct CursorCase: Decodable {
    struct In: Decodable { var p: Int64; var i: Int64 }
    var input: In
    var output: String
  }

  @Test("S1-14：游标字符串与 TS 版 Buffer.toString('base64url') 逐字相同（Golden/misc/cursor.json）")
  func cursor() throws {
    let cases = try JSONDecoder().decode([CursorCase].self, from: Data(contentsOf: StoragePaths.golden.appending(path: "misc/cursor.json")))
    #expect(!cases.isEmpty)
    for c in cases {
      #expect(Cursor.encode(publishedAt: c.input.p, id: c.input.i) == c.output)
      let d = try Cursor.decode(c.output)
      #expect(d.p == c.input.p && d.i == c.input.i)
    }
    #expect(throws: VersoError(.validation, "分页游标无效。")) { try Cursor.decode("!!") }
  }

  struct LastErrorCase: Decodable {
    struct In: Decodable { var code: String; var message: String; var detail: String? }
    var input: In
    var output: String
  }

  @Test("S1-10：feeds.last_error 的 JSON 与 TS 版 JSON.stringify(toVersoError(…)) 逐字节相同")
  func lastErrorJSON() throws {
    let cases = try JSONDecoder().decode([LastErrorCase].self, from: Data(contentsOf: StoragePaths.golden.appending(path: "misc/last-error.json")))
    for c in cases {
      let e = VersoError(ErrorCode(rawValue: c.input.code)!, c.input.message, detail: c.input.detail)
      #expect(LastErrorCodec.encode(e) == c.output)
      #expect(LastErrorCodec.decode(c.output) == e)
    }
    #expect(LastErrorCodec.decode("{broken") == nil)
    #expect(LastErrorCodec.decode(#"{"code":"NETWORK"}"#) == nil)
  }

  @Test("数据库错误包成 INTERNAL（替代 Electron 版「抛错会变成 { ok: false }」）")
  func wrapsInternal() throws {
    let db = try LibraryDatabase.inMemory()
    #expect(throws: VersoError.self) {
      try wrap("测试") { try db.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM no_such_table") } }
    }
    do {
      _ = try wrap("测试") { try db.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM no_such_table") } }
    } catch {
      #expect(error.code == .internal)
      #expect(error.message == "出了点问题，请重试。")
      #expect(error.detail?.contains("no_such_table") == true)
    }
  }

}

extension SettingsTests {
  @Test("自定义快捷键：只存改过的键，读回生效；改回默认后从 JSON 去掉")
  func shortcutsRoundTrip() async throws {
    let (db, s, _) = try make()
    _ = try await s.update { $0.shortcuts[.refresh] = "u" }
    let got = try await s.get().0
    #expect(got.shortcutKey(.refresh) == "u" && got.shortcutKey(.next) == "j")
    #expect(try rawApp(db)["shortcuts"] as? [String: String] == ["refresh": "u"])
    _ = try await s.update { $0.shortcuts[.refresh] = nil }
    #expect(try rawApp(db)["shortcuts"] as? [String: String] == [:])
  }

  @Test("快捷键解码：不认识的操作、不允许的键忽略；有重复键时整组回到默认")
  func shortcutsDecode() {
    let a = SettingsCodec.decode(["shortcuts": ["refresh": "u", "nope": "x", "next": "ab", "previous": " ", "toggleRead": 1]])
    #expect(a.shortcuts == [.refresh: "u"])
    let b = SettingsCodec.decode(["shortcuts": ["refresh": "j"]])
    #expect(b.shortcuts.isEmpty)
    // 0.10.0 时把刷新改成了 F：保留，后来加的「专注阅读」另找一个键
    let c = SettingsCodec.decode(["shortcuts": ["refresh": "f", "next": "a"]])
    #expect(c.shortcuts == [.refresh: "f", .next: "a", .toggleFocus: "b"])
  }

  @Test("快捷键校验：重复键、非法键拒绝保存")
  func shortcutsValidation() async throws {
    let (_, s, _) = try make()
    await #expect(throws: VersoError(.validation, "快捷键「J」被多个操作使用。")) { try await s.update { $0.shortcuts[.refresh] = "j" } }
    await #expect(throws: VersoError(.validation, "快捷键只能是字母、数字或符号单键。")) { try await s.update { $0.shortcuts[.refresh] = "R" } }
    #expect(try await s.get().0.shortcuts.isEmpty)
  }
}
