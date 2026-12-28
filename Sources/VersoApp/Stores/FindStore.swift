// 正文查找（⌘F）：查找条的状态。找和画都在网页里（reader-bridge.js「正文查找」），正文变了网页会自己重新找并报来结果。
// 文章用 ReaderStore.find；每本书的阅读视图自己有一个，换章接着找。

import Foundation

@MainActor
@Observable
final class FindStore {
  private(set) var isOpen = false
  private(set) var text = ""
  private(set) var result = ReaderBridge.FindResult()
  /// 递增 = 把键盘焦点放进查找框
  private(set) var focusSeq = 0
  /// 查找框已经响应到第几次：从搜索结果打开的不抢焦点
  @ObservationIgnored var shownSeq = 0
  /// 键盘焦点在查找框里
  @ObservationIgnored var focused = false
  /// 从文章搜索打开的：空白分开的词各找各的；自己改了字就按整句找
  @ObservationIgnored private var words = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private let bridge: () -> ReaderBridge?

  init(bridge: @escaping () -> ReaderBridge?) { self.bridge = bridge }

  /// ⌘F：已经开着就只是把焦点放回去
  func open() {
    focusSeq += 1
    guard !isOpen else { return }
    isOpen = true
    send(jump: "here")
  }

  func type(_ s: String) {
    guard s != text else { return }
    text = s
    words = false
    send(jump: "here")
  }

  /// 打开一条搜索结果：标出命中的词并跳到第一处；只有标题、作者命中而正文里没有时不显示
  func show(_ query: String) async {
    text = query
    words = true
    await request(jump: "first")
    isOpen = result.total > 0
  }

  func step(_ delta: Int) {
    guard isOpen, let b = bridge() else { return }
    Task { if let r = await b.findStep(delta) { changed(r) } }
  }

  func close() {
    guard isOpen else { return }
    isOpen = false
    focused = false
    result = .init()
    task?.cancel()
    guard let b = bridge() else { return }
    Task { _ = await b.find("", words: false, jump: nil) }
  }

  /// 网页重新载入过（进程退出）：它已经不记得在找什么
  func restore() { if isOpen { send(jump: nil) } }

  func changed(_ r: ReaderBridge.FindResult) { if isOpen { result = r } }

  private func send(jump: String?) {
    task?.cancel()
    task = Task { await request(jump: jump) }
  }

  private func request(jump: String?) async {
    let asked = text
    guard !Task.isCancelled, let r = await bridge()?.find(asked, words: words, jump: jump), asked == text else { return }
    result = r
  }
}
