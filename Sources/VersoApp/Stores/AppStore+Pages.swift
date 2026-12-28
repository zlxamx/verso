// 「存下的网页」：粘贴链接存成一篇文章。入口：在列表或正文里直接 ⌘V、「+」菜单和文件菜单（⇧⌘L）、添加订阅时没找到订阅源。

import AppKit
import VersoModels

extension AppStore {
  /// 存过网页才有
  var savedPages: Feed? { tree.feeds.first(where: \.isSavedPages) }
  func isSavedPages(_ item: SidebarItem) -> Bool { savedPages.map { item == .feed($0.id) } ?? false }

  /// 存好后打开它；等的时候用户已经去看别的了，就只提示。返回错误时由调用方显示
  func savePage(_ url: String) async -> VersoError? {
    guard let pages = env.kit?.pages else { return nil }
    let book = bookReader, item = selection, article = list.selectedId
    let saved: (articleId: Int64, title: String, isNew: Bool)
    do throws(VersoError) { saved = try await pages.save(url) } catch {
      Log.error("存网页失败：\(error.detail ?? error.message)", "fulltext")
      return error
    }
    // 第一次存时侧栏的树还没更新，这时选过去会被当成「源不存在」退回全部
    for _ in 0..<40 where savedPages == nil { try? await Task.sleep(for: .milliseconds(25)) }
    guard let feed = savedPages else { return nil }
    let text = saved.isNew ? "已存到「\(SavedPages.title)」" : "这个网页以前存过"
    guard bookReader === book, selection == item, list.selectedId == article else {
      if selection == .feed(feed.id) { list.mergeNewArticles() }
      show(text, action: "打开", duration: .seconds(8)) { [weak self] in self?.openSaved(saved.articleId, in: feed) }
      return nil
    }
    openSaved(saved.articleId, in: feed)
    show(text)
    return nil
  }

  private func openSaved(_ id: Int64, in feed: Feed) {
    focus.exit()
    skimMode = false
    if selection == .feed(feed.id), bookReader == nil {
      list.endSearch(reloading: false)
      list.reload()
    } else {
      select(.feed(feed.id))
    }
    list.select(id)
  }

  /// ⌘V：剪贴板里只有一个网址才接，别的照常处理
  func pasteLink() -> Bool {
    guard selection.scope != nil, bookReader == nil, env.kit != nil, let url = Self.link(in: pasteboard.string(forType: .string)) else { return false }
    guard !savingPage else { return true }
    savingPage = true
    show("正在存这个网页…", duration: .seconds(40))
    Task {
      if let e = await savePage(url) {
        show(e.message, action: "在浏览器中打开", duration: .seconds(8)) { [weak self] in self?.openExternal(url) }
      }
      savingPage = false
    }
    return true
  }

  static func link(in text: String?) -> String? {
    guard let s = text?.trimmingCharacters(in: .whitespacesAndNewlines), s.count < 4000, !s.contains(where: \.isWhitespace),
      let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()), u.host() != nil
    else { return nil }
    return s
  }

  /// 摘录留着；正开着就先关上
  func deletePage(_ id: Int64) {
    guard let pages = env.kit?.pages else { return }
    if list.selectedId == id { list.select(nil) }
    Task {
      do throws(VersoError) {
        try await pages.delete(id)
        list.remove(id)
        show("已删除")
      } catch { show(error.message) }
    }
  }
}
