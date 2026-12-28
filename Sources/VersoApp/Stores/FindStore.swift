// 正文查找（⌘F）：查找条的状态。找和画都在网页里（reader-bridge.js「正文查找」），正文变了网页会自己重新找并报来结果。
// 文章用 ReaderStore.find；每本书的阅读视图自己有一个，换章接着找。

import Foundation

/// 查找用到的网页接口；测试里换成假的
@MainActor
protocol FindPage: AnyObject {
  func find(_ text: String, words: Bool, jump: String?) async -> ReaderBridge.FindResult?
  func findStep(_ delta: Int) async -> ReaderBridge.FindResult?
}
extension ReaderBridge: FindPage {}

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
  /// 每次查找、收起加一：之前发出、还没回来的结果作废
  @ObservationIgnored private var seq = 0
  /// 网页里正找着（查找条不一定开着）
  @ObservationIgnored private var active = false
  @ObservationIgnored private let bridge: () -> (any FindPage)?

  init(bridge: @escaping () -> (any FindPage)?) { self.bridge = bridge }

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
    guard await request(jump: "first") else { return }
    isOpen = result.total > 0
    if !isOpen { stop() }
  }

  func step(_ delta: Int) {
    guard isOpen, let b = bridge() else { return }
    Task { if let r = await b.findStep(delta) { changed(r) } }
  }

  func close() {
    if isOpen { isOpen = false }
    focused = false
    stop()
  }

  /// 让网页停止查找、去掉标记
  private func stop() {
    seq += 1
    task?.cancel()
    guard active else { return }
    active = false
    result = .init()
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

  /// 返回 false = 已经作废，结果没有用上
  @discardableResult
  private func request(jump: String?) async -> Bool {
    guard !Task.isCancelled, let b = bridge() else { return false }
    seq += 1
    let mine = seq
    active = true
    guard let r = await b.find(text, words: words, jump: jump), mine == seq else { return false }
    result = r
    return true
  }
}
