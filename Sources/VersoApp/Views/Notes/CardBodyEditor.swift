// 卡片正文编辑器（§4.3 模式 A 编辑态，N2-01 / N2-03）：原生 NSTextView，不套自己的滚动视图，随内容长高——整个右栏只有外层一个滚动容器。
// 输入 [[ 时弹出补全（视觉稿 Notes.dc.html 的 edit 场景）：↑↓ 选择 · ↩ 插入 [[标题]] · Esc 关闭；没有同名卡片时最后一行
// 「+ 以「词」新建卡片并链接」。输入法组字时不弹、不拦键。⌘S、⌘E 走菜单命令。
// 输入 #（行首或空白后）时弹出已有标签的补全（N6-01，同一套状态和按键）：↩ / Tab 换成 #标签 并补一个空格；`# ` 是标题，不弹；
// 没有候选时不显示列表、不拦键；候选就是已经写完的这个标签时 ↩ 照常换行。

import AppKit
import SwiftUI
import VersoModels

/// [[ 补全的状态：编辑器的协调器写，补全列表读
@MainActor
@Observable
final class LinkCompletion {
  enum Kind { case link, tag }
  var active = false
  /// [[ 补全还是 # 标签补全
  var kind = Kind.link
  /// [[（或 #）在正文里的位置（UTF-16）
  var start = 0
  var query = ""
  var highlighted = 0
  /// 光标所在行（编辑器坐标，左上为原点）
  var caret: CGRect = .zero
  /// Esc 关掉的那个 [[：光标还在它后面时不再弹出
  @ObservationIgnored var dismissedStart: Int?
  /// 输入法正在组字（正文里有还没上屏的拼音）：这时不同步草稿，占位文字也不显示
  var composing = false
  /// 点列表里的一行（协调器设置）
  @ObservationIgnored var pick: (Int) -> Void = { _ in }

  /// 没有同名卡片（exists 按全部卡片判断，含当前这张）时多一行「新建卡片并链接」
  static func showsCreate(_ query: String, exists: Bool) -> Bool {
    let key = CardLinkSyntax.key(query)
    return !key.isEmpty && !query.contains(where: { $0 == "[" || $0 == "]" }) && !exists
  }
}

struct CardBodyEditor: NSViewRepresentable {
  let text: String
  let ink: Color
  let linkColor: Color
  let bracketColor: Color
  /// 为 true 时把焦点放进正文、光标移到末尾，放好后调 onFocusHandled（外面把它置回 false）
  let focusRequest: Bool
  let onFocusHandled: () -> Void
  let completion: LinkCompletion
  let suggest: (String) -> [CardRef]
  /// # 补全的候选（词、# 的位置）
  let tagSuggest: (String, Int) -> [CardTagSyntax.Usage]
  /// 已有这个标题的卡片（决定要不要「新建卡片并链接」）
  let titleExists: (String) -> Bool
  let onChange: (String) -> Void
  let onFocusChange: (Bool) -> Void
  /// 补全刚弹出（读一次卡片标题 / 全库标签）
  let onCompletionBegin: (LinkCompletion.Kind) -> Void
  /// 「新建卡片并链接」：建好后返回标题
  let onCreateLinked: (String) async -> String?

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> CardTextView {
    let tv = CardTextView.noteEditor(identifier: "verso.cardBody", label: "正文", lines: 1)
    tv.delegate = context.coordinator
    tv.onFocusChange = { [weak tv, completion] focused in
      // 焦点去了别的输入框（标题、搜索框）：补全收起。点补全列表本身不算（那时第一响应者不是文本输入）
      if !focused, let w = tv?.window, w.firstResponder !== tv, w.firstResponder is NSText || w.firstResponder is NSTextField {
        completion.active = false
      }
      context.coordinator.parent.onFocusChange(focused)
    }
    tv.onComposingChange = { [completion] now in if completion.composing != now { completion.composing = now } }
    tv.string = text
    context.coordinator.applyStyle(tv, ink: NSColor(ink), link: NSColor(linkColor), bracket: NSColor(bracketColor))
    context.coordinator.handleFocusRequest(tv)
    completion.pick = { [weak coordinator = context.coordinator, weak tv] i in
      guard let tv else { return }
      coordinator?.accept(i, in: tv)
    }
    return tv
  }

  func updateNSView(_ tv: CardTextView, context: Context) {
    let c = context.coordinator
    c.parent = self
    if tv.string != text, !tv.hasMarkedText() {
      let sel = tv.selectedRange()
      tv.string = text
      tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
      tv.invalidateIntrinsicContentSize()
      // 整段换掉的文字不一定带着正文样式：重刷一遍
      c.applyStyle(tv, ink: NSColor(ink), link: NSColor(linkColor), bracket: NSColor(bracketColor), force: true)
    }
    c.applyStyle(tv, ink: NSColor(ink), link: NSColor(linkColor), bracket: NSColor(bracketColor))
    c.handleFocusRequest(tv)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CardTextView, context: Context) -> CGSize? {
    guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
    return CGSize(width: w, height: nsView.height(forWidth: w))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: CardBodyEditor
    private var styledInk: NSColor?
    private var styledLink: NSColor?
    private var styledBracket: NSColor?
    private var focusing = false

    init(_ parent: CardBodyEditor) { self.parent = parent }

    /// 不在视图更新过程中改焦点和选区（会连带改补全状态），推迟一拍
    func handleFocusRequest(_ tv: CardTextView) {
      guard parent.focusRequest, !focusing else { return }
      focusing = true
      DispatchQueue.main.async { [weak self, weak tv] in
        tv?.focusAtEnd()
        self?.focusing = false
        self?.parent.onFocusHandled()
      }
    }

    func applyStyle(_ tv: NSTextView, ink: NSColor, link: NSColor, bracket: NSColor, force: Bool = false) {
      guard force || styledInk != ink || styledLink != link || styledBracket != bracket else { return }
      styledInk = ink
      styledLink = link
      styledBracket = bracket
      tv.applyNoteBodyStyle(ink: ink)
      tv.applyWikiLinkHighlights(ink: ink, link: link, bracket: bracket)
    }

    func textDidChange(_ notification: Notification) {
      guard let tv = notification.object as? NSTextView else { return }
      // 输入法组字中：正文里是还没上屏的拼音，不当草稿存（上屏或取消组字时还会再来一次）
      let composing = tv.hasMarkedText()
      if parent.completion.composing != composing { parent.completion.composing = composing }
      if composing {
        tv.invalidateIntrinsicContentSize()
        return
      }
      if let ink = styledInk, let link = styledLink, let bracket = styledBracket {
        tv.applyWikiLinkHighlights(ink: ink, link: link, bracket: bracket)
      }
      parent.onChange(tv.string)
      tv.invalidateIntrinsicContentSize()
      updateCompletion(tv)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let tv = notification.object as? NSTextView else { return }
      updateCompletion(tv)
    }

    /// 光标前有未闭合的 [[、或正在写的 #标签 就弹出（或更新）补全；组字、有选区时不弹
    private func updateCompletion(_ tv: NSTextView) {
      let c = parent.completion
      let sel = tv.selectedRange()
      let found: (kind: LinkCompletion.Kind, start: Int, query: String)? =
        CardLinkSyntax.openLink(in: tv.string, caret: sel.location).map { (.link, $0.start, $0.query) }
        ?? CardTagSyntax.openTag(in: tv.string, caret: sel.location).map { (.tag, $0.start, $0.query) }
      guard !tv.hasMarkedText(), sel.length == 0, let open = found else {
        if !tv.hasMarkedText() { c.dismissedStart = nil }
        if c.active { c.active = false }
        return
      }
      guard open.start != c.dismissedStart else { return }
      if !c.active || c.kind != open.kind { parent.onCompletionBegin(open.kind) }
      if c.query != open.query || !c.active || c.kind != open.kind || c.start != open.start { c.highlighted = 0 }
      c.kind = open.kind
      c.start = open.start
      c.query = open.query
      c.caret = caretRect(tv, sel.location)
      c.active = true
    }

    private func caretRect(_ tv: NSTextView, _ location: Int) -> CGRect {
      guard let w = tv.window else { return .zero }
      let screen = tv.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
      return tv.convert(w.convertFromScreen(screen), from: nil)
    }

    func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
      // 输入法组字时按键属于候选词，一个也不拦
      guard !tv.hasMarkedText() else { return false }
      let c = parent.completion
      // Esc 默认会弹出系统的拼写补全：没有我们的补全时也吞掉
      guard c.active else { return sel == #selector(NSResponder.cancelOperation(_:)) }
      let rows = rowCount(c)
      // 候选在补全期间重读过、变少了：选中行收回到范围内
      if c.highlighted >= rows { c.highlighted = max(0, rows - 1) }
      switch sel {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard rows > 0 else { return false }
        c.highlighted = (c.highlighted + (sel == #selector(NSResponder.moveDown(_:)) ? 1 : -1) + rows) % rows
      case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
        // 标签已经写完整（选中的就是它）时回车是换行：标签常写在行尾
        let typedWhole = c.kind == .tag && sel == #selector(NSResponder.insertNewline(_:))
          && parent.tagSuggest(c.query, c.start).indices.contains(c.highlighted)
          && CardTagSyntax.key(parent.tagSuggest(c.query, c.start)[c.highlighted].name) == CardTagSyntax.key(c.query)
        guard rows > 0, !typedWhole else {
          c.active = false
          return false
        }
        accept(c.highlighted, in: tv)
      case #selector(NSResponder.cancelOperation(_:)):
        c.dismissedStart = c.start
        c.active = false
      default:
        return false
      }
      return true
    }

    /// 列表有几行：[[ 补全是候选 +「新建卡片并链接」；# 补全只有候选
    private func rowCount(_ c: LinkCompletion) -> Int {
      switch c.kind {
      case .link: parent.suggest(c.query).count + (LinkCompletion.showsCreate(c.query, exists: parent.titleExists(c.query)) ? 1 : 0)
      case .tag: parent.tagSuggest(c.query, c.start).count
      }
    }

    /// 选中第 i 行：卡片 → 插入 [[标题]]；最后一行「新建卡片并链接」→ 先建卡再插入；标签 → 换成 #标签
    func accept(_ i: Int, in tv: NSTextView) {
      let c = parent.completion
      guard c.active else { return }
      if c.kind == .tag {
        let tags = parent.tagSuggest(c.query, c.start)
        if i < tags.count { insertTag(tags[i].name, start: c.start, in: tv) }
        return
      }
      let items = parent.suggest(c.query)
      if i < items.count {
        insert(items[i].title, start: c.start, in: tv)
      } else if i == items.count, LinkCompletion.showsCreate(c.query, exists: parent.titleExists(c.query)) {
        let query = c.query
        let start = c.start
        c.active = false
        Task { [weak tv] in
          guard let title = await parent.onCreateLinked(query) else { return }
          // 建卡期间编辑器拆掉了、光标移走了或 [[词 被改了（继续打字、换了卡片）：不替换，免得写错位置
          guard let tv, tv.window != nil, !tv.hasMarkedText(), tv.selectedRange().length == 0,
            let open = CardLinkSyntax.openLink(in: tv.string, caret: tv.selectedRange().location), open.start == start, open.query == query
          else { return }
          insert(title, start: start, in: tv)
        }
      }
    }

    /// 换成 #标签（后面补空格）；光标恰好停在标签末尾（后面本来就是空白）时不再弹出这个 #
    private func insertTag(_ name: String, start: Int, in tv: NSTextView) {
      let c = parent.completion
      c.active = false
      guard let edit = CardTagSyntax.completionEdit(name, in: tv.string, start: start, caret: tv.selectedRange().location),
        tv.shouldChangeText(in: edit.range, replacementString: edit.text)
      else { return }
      c.dismissedStart = start
      tv.replaceCharacters(in: edit.range, with: edit.text)
      tv.didChangeText()
      tv.setSelectedRange(NSRange(location: edit.range.location + (edit.text as NSString).length, length: 0))
      c.active = false
    }

    private func insert(_ title: String, start: Int, in tv: NSTextView) {
      let c = parent.completion
      c.active = false
      guard let edit = CardLinkSyntax.completionEdit(title, in: tv.string, start: start, caret: tv.selectedRange().location),
        tv.shouldChangeText(in: edit.range, replacementString: edit.text)
      else { return }
      tv.replaceCharacters(in: edit.range, with: edit.text)
      tv.didChangeText()
      tv.setSelectedRange(NSRange(location: edit.range.location + (edit.text as NSString).length, length: 0))
      c.active = false
    }
  }
}

/// 随内容长高的 NSTextView：高度由 sizeThatFits 按宽度算，不在框内滚动（卡片正文、摘录的「我的想法」共用）
final class CardTextView: NSTextView {
  /// 正文样式的编辑器：不留内边距（与预览的文字对齐，编辑 / 预览切换时版面不跳），关掉自动替换；lines：最少几行高
  static func noteEditor(identifier: String, label: String, lines: Int) -> CardTextView {
    let tv = CardTextView(usingTextLayoutManager: false)
    tv.isRichText = false
    tv.importsGraphics = false
    tv.allowsUndo = true
    tv.drawsBackground = false
    tv.isVerticallyResizable = false
    tv.isHorizontallyResizable = false
    tv.textContainer?.widthTracksTextView = true
    tv.textContainer?.lineFragmentPadding = 0
    tv.textContainerInset = .zero
    tv.minHeight = (NoteType.naturalLineHeight(NoteType.bodySize) + NoteType.bodyLineSpacing) * CGFloat(lines)
    tv.isAutomaticQuoteSubstitutionEnabled = false
    tv.isAutomaticDashSubstitutionEnabled = false
    tv.isAutomaticTextReplacementEnabled = false
    tv.identifier = NSUserInterfaceItemIdentifier(identifier)
    tv.setAccessibilityLabel(label)
    return tv
  }

  var minHeight: CGFloat = 150
  var onFocusChange: (Bool) -> Void = { _ in }
  /// 输入法开始 / 结束组字。setMarkedText 不发 textDidChange（smoke-chain 实测），只靠 textDidChange 判断组字会漏掉
  var onComposingChange: (Bool) -> Void = { _ in }
  private var wantsFocusAtEnd = false

  func height(forWidth width: CGFloat) -> CGFloat {
    guard let lm = layoutManager, let tc = textContainer else { return minHeight }
    let inner = max(1, width - textContainerInset.width * 2)
    if tc.containerSize.width != inner || tc.containerSize.height < 1e6 {
      tc.containerSize = NSSize(width: inner, height: .greatestFiniteMagnitude)
    }
    lm.ensureLayout(for: tc)
    let h = max(minHeight, ceil(lm.usedRect(for: tc).height + textContainerInset.height * 2))
    // SwiftUI 也会拿别的宽度来量（试探性的提议）：量完把容器宽度放回当前宽度，否则文字按试探的宽度折行、和框的高度对不上
    let actual = bounds.width - textContainerInset.width * 2
    if bounds.width > 0, actual != inner {
      tc.containerSize = NSSize(width: max(1, actual), height: .greatestFiniteMagnitude)
    }
    return h
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? bounds.width : 400))
  }

  /// 焦点放进来、光标到末尾；还没进窗口时等进了再放。从阅读页切过来时，SwiftUI 拆掉旧页面会把焦点还给窗口：
  /// 随后再看几次（共约 0.6 秒），焦点落在窗口本身（谁也没拿）时再放一次，不抢用户已经点到别处的焦点
  func focusAtEnd(retries: Int = 4) {
    guard let window else {
      wantsFocusAtEnd = true
      return
    }
    wantsFocusAtEnd = false
    window.makeFirstResponder(self)
    let end = (string as NSString).length
    setSelectedRange(NSRange(location: end, length: 0))
    scrollRangeToVisible(NSRange(location: end, length: 0))
    guard retries > 0 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      guard let self, let w = self.window, w.firstResponder === w else { return }
      self.focusAtEnd(retries: retries - 1)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if wantsFocusAtEnd { DispatchQueue.main.async { [weak self] in self?.focusAtEnd() } }
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    onComposingChange(hasMarkedText())
  }

  override func unmarkText() {
    super.unmarkText()
    onComposingChange(hasMarkedText())
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { DispatchQueue.main.async { [weak self] in self?.onFocusChange(true) } }
    return ok
  }

  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { DispatchQueue.main.async { [weak self] in self?.onFocusChange(false) } }
    return ok
  }
}

extension NSTextView {
  /// 笔记正文样式：衬线 17pt、行高约 1.8；固定行高，含中文的行不被宋体撑高，与预览（SwiftUI Text）逐行对齐
  func applyNoteBodyStyle(ink: NSColor) {
    let para = NSMutableParagraphStyle()
    para.lineSpacing = NoteType.bodyLineSpacing
    para.minimumLineHeight = NoteType.naturalLineHeight(NoteType.bodySize)
    para.maximumLineHeight = para.minimumLineHeight
    let font = NoteType.bodyFont
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: para]
    self.font = font
    textColor = ink
    typingAttributes = attrs
    defaultParagraphStyle = para
    insertionPointColor = ink
    textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: (string as NSString).length))
  }

  /// 编辑态下的 [[标题]] 轻渲染：淡化两侧 [[ ]]，标题用强调色加细下划线，不改变字体和行高
  func applyWikiLinkHighlights(ink: NSColor, link: NSColor, bracket: NSColor) {
    guard let storage = textStorage else { return }
    let text = string
    let full = NSRange(location: 0, length: (text as NSString).length)
    storage.beginEditing()
    if full.length > 0 {
      storage.addAttribute(.foregroundColor, value: ink, range: full)
      storage.removeAttribute(.underlineStyle, range: full)
      storage.removeAttribute(.underlineColor, range: full)
      for match in text.matches(of: CardLinkSyntax.linkRegex()) {
        let outer = NSRange(match.range, in: text)
        let inner = NSRange(match.1.startIndex..<match.1.endIndex, in: text)
        guard outer.length >= 4, inner.length > 0 else { continue }
        let open = NSRange(location: outer.location, length: 2)
        let close = NSRange(location: outer.location + outer.length - 2, length: 2)
        storage.addAttribute(.foregroundColor, value: bracket, range: open)
        storage.addAttribute(.foregroundColor, value: bracket, range: close)
        storage.addAttribute(.foregroundColor, value: link, range: inner)
        storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: inner)
        storage.addAttribute(.underlineColor, value: link.withAlphaComponent(0.45), range: inner)
      }
    }
    storage.endEditing()
    var nextTyping = typingAttributes
    nextTyping[.foregroundColor] = ink
    nextTyping.removeValue(forKey: .underlineStyle)
    nextTyping.removeValue(forKey: .underlineColor)
    typingAttributes = nextTyping
  }
}

/// [[ 补全列表（视觉稿：链接到卡片 / 候选 / 「+ 以「词」新建卡片并链接」/ ↑↓ 选择 · ↩ 插入 · Esc 关闭）
struct LinkCompletionList: View {
  let completion: LinkCompletion
  let items: [CardRef]
  let titleExists: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let create = LinkCompletion.showsCreate(completion.query, exists: titleExists)
    VStack(alignment: .leading, spacing: 0) {
      Text("链接到卡片").font(.system(size: 11)).foregroundStyle(VersoPalette.faint(dark)).padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
      if items.isEmpty && !create {
        Text("还没有可以链接的卡片").font(.system(size: 12)).foregroundStyle(VersoPalette.faint(dark)).padding(8)
      }
      ForEach(Array(items.enumerated()), id: \.element.id) { i, card in
        row(i) { Text(Self.marked(card.title, completion.query, accent.color(dark: dark))).foregroundStyle(VersoPalette.ink(dark)) }
      }
      if create {
        row(items.count) { Text("+ 以「\(completion.query.trimmingCharacters(in: .whitespaces))」新建卡片并链接").foregroundStyle(VersoPalette.muted(dark)) }
      }
      Text("↑↓ 选择 · ↩ 插入 · Esc 关闭")
        .font(.system(size: 11))
        .foregroundStyle(VersoPalette.faint(dark))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .overlay(alignment: .top) { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) }
        .padding(.top, 4)
    }
    .frame(width: 300)
    .notePanel(padding: 6, radius: 10)
  }

  private func row(_ i: Int, @ViewBuilder label: () -> some View) -> some View {
    let dark = scheme == .dark
    return label()
      .font(.system(size: 13))
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background(i == completion.highlighted ? accent.softColor(dark: dark) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .contentShape(Rectangle())
      .onTapGesture { completion.pick(i) }
      .onHover { if $0 { completion.highlighted = i } }
  }

  /// 标题里命中的部分标成强调色、加粗
  static func marked(_ title: String, _ query: String, _ color: Color) -> AttributedString {
    var a = AttributedString(title)
    let q = query.trimmingCharacters(in: .whitespaces)
    if !q.isEmpty, let r = a.range(of: q, options: .caseInsensitive) {
      a[r].foregroundColor = color
      a[r].font = .system(size: 13, weight: .semibold)
    }
    return a
  }
}

/// # 标签补全列表：已有标签（命中部分强调色）+ 右侧用到它的卡片数；没有候选时外面不显示它
struct TagCompletionList: View {
  static let width: CGFloat = 240
  let completion: LinkCompletion
  let items: [CardTagSyntax.Usage]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      Text("标签").font(.system(size: 11)).foregroundStyle(VersoPalette.faint(dark)).padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
      ForEach(Array(items.enumerated()), id: \.element.name) { i, tag in
        HStack(spacing: 8) {
          Text(LinkCompletionList.marked("#" + tag.name, completion.query, accent.color(dark: dark))).foregroundStyle(VersoPalette.ink(dark))
          Spacer(minLength: 4)
          Text("\(tag.count)").font(.system(size: 11)).foregroundStyle(VersoPalette.faint(dark))
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(i == completion.highlighted ? accent.softColor(dark: dark) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { completion.pick(i) }
        .onHover { if $0 { completion.highlighted = i } }
      }
      Text("↑↓ 选择 · ↩ 插入 · Esc 关闭")
        .font(.system(size: 11))
        .foregroundStyle(VersoPalette.faint(dark))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .overlay(alignment: .top) { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) }
        .padding(.top, 4)
    }
    .frame(width: Self.width)
    .notePanel(padding: 6, radius: 10)
  }
}
