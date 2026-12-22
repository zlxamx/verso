// make smoke-fulltext：翻译途中自动抓到全文（段落整体后移）→ 每段译文仍跟着自己的原文；
// 再杀掉网页进程 → 正文和译文自动恢复。用 Scripts/mock-deepseek.py 同时模拟 DeepSeek 和文章网页。
#if DEBUG
  import Foundation
  import WebKit

  extension Smoke {
    static func fullText(_ app: AppStore) async {
      let reader = app.reader
      reader.translate()
      await waitUntil { reader.status == .running }
      check(reader.article?.isFullText == false, "开始翻译时还是 RSS 正文")
      let before = reader.counts.total
      await waitUntil { reader.counts.done > 0 }
      await waitUntil { reader.article?.isFullText == true }
      check(reader.article?.isFullText == true, "翻译途中换成了全文")
      await waitUntil { reader.status == .done }
      try? await Task.sleep(for: .milliseconds(500))
      check(reader.status == .done && reader.counts.done == reader.counts.total && reader.counts.total > before,
        "换成全文后接着翻完：\(before) 段 → \(reader.counts.done)/\(reader.counts.total) 段")
      await checkAligned(reader, "翻译途中换正文")

      guard let pid = (reader.bridge.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else {
        return fail("取不到网页进程号")
      }
      kill(pid, SIGKILL)
      try? await Task.sleep(for: .seconds(3))
      await checkAligned(reader, "网页进程退出后恢复")
      exitIfFailed()
      exit(0)
    }

    /// 每段译文（「〔译〕」+ 原文前 40 字）必须和同一个段落 id 的原文对得上
    private static func checkAligned(_ reader: ReaderStore, _ what: String) async {
      let js = """
        var n = 0, bad = []
        document.querySelectorAll('[data-verso-for]').forEach(function (e) {
          n++
          var id = e.getAttribute('data-verso-for'), src = document.querySelector('[data-block-id="' + id + '"]')
          var zh = e.textContent.trim().replace('〔译〕', '').slice(0, 30)
          if (!src || !zh || src.textContent.trim().indexOf(zh) !== 0) bad.push(id + ':' + zh)
        })
        return JSON.stringify({ n: n, bad: bad })
        """
      let r = (await reader.bridge.call(js) as? String) ?? "-"
      check(r == "{\"n\":\(reader.counts.total),\"bad\":[]}", "\(what)：\(reader.counts.total) 段译文都在自己的原文下面 \(r)")
    }
  }
#endif
