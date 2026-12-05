// 针对单篇文章的操作（列表右键菜单、快捷键 V 用）：需要原文链接时先取文章。

import Foundation
import VersoModels

extension AppStore {
  private func withArticle(_ id: Int64, _ body: @escaping (Article) -> Void) {
    if let a = reader.article, a.id == id { return body(a) }
    guard let articles = env.kit?.articles else { return }
    Task {
      do throws(VersoError) { body(try await articles.get(id)) } catch { show(error.message) }
    }
  }

  func openArticleExternal(_ id: Int64) {
    withArticle(id) { [weak self] a in self?.openExternal(a.url) }
  }

  func copyArticleLink(_ id: Int64) {
    withArticle(id) { [weak self] a in
      guard let url = a.url else { return self?.show("这篇文章没有原文链接") ?? () }
      self?.copy(url, done: "已复制链接")
    }
  }

  /// 列表右键「抓取全文」：当前打开的就是这篇时交给阅读页（会重新显示）
  func fetchFullText(_ id: Int64) {
    if reader.article?.id == id { return reader.fetchFullText() }
    guard let articles = env.kit?.articles else { return }
    Task {
      do throws(VersoError) {
        _ = try await articles.fetchFullText(id)
        list.fullTextSaved(id)
        show("已抓取全文")
      } catch {
        Log.error("抓取全文失败 article=\(id)：\(error.detail ?? error.message)", "fulltext")
        show(error.message, action: "在浏览器中打开", duration: .seconds(8)) { self.openArticleExternal(id) }
      }
    }
  }
}

extension AppStore {
  /// 角落播放器点标题 / ↗：打开该节目（不在当前列表里也能打开），速览模式先回到三栏（S4-07）
  func showEpisode(_ articleId: Int64) {
    if skimMode { skimMode = false }
    if list.selectedId == articleId, reader.article?.id != articleId {
      reader.open(articleId)
    } else {
      list.select(articleId)
    }
  }
}
