// S0-03：从 .app 的 Contents/Resources 读资源（Bundle.main），并用 DOMWorker 切一段，确认 dom-worker.js 能用。
import Foundation
import VersoDOM

enum SelfCheck {
  nonisolated static func run() -> Int32 {
    var ok = true
    func check(_ name: String, _ sub: String?) {
      let parts = (name as NSString)
      let url = Bundle.main.url(forResource: parts.deletingPathExtension, withExtension: parts.pathExtension, subdirectory: sub)
      let size = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
      print(url != nil && size > 0 ? "✓ \(sub.map { "\($0)/" } ?? "")\(name)（\(size) 字节）" : "✗ 缺少 \(name)")
      ok = ok && url != nil && size > 0
    }
    print("Bundle.main = \(Bundle.main.bundlePath)")
    check("dom-worker.js", nil)
    for f in ["reader-shell.html", "reader.css", "reader-bridge.js", "purify.min.js"] { check(f, "reader") }
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var result = "" }
    let box = Box()
    Task.detached {
      do {
        let w = try DOMWorker(bundle: .main)
        let s = try await w.segment("<p>Hello <b>world</b>, self check.</p>")
        box.result = "✓ DOMWorker 切段：\(s.blocks.count) 段，hash \(s.blocks.first?.hash ?? "-")"
      } catch {
        box.result = "✗ DOMWorker：\(error)"
      }
      sem.signal()
    }
    sem.wait()
    print(box.result)
    ok = ok && box.result.hasPrefix("✓")
    print(ok ? "自检通过" : "自检失败")
    return ok ? 0 : 1
  }
}
