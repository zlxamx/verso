// 笔记页右栏的卡片（§4.3 模式 A，视觉稿 Notes.dc.html 的 card / edit 场景；N2-01 ~ N2-03）：
// 52pt 顶栏（有跳转历史时的返回 + 编辑 / 预览 + 删除）；一个外层滚动容器里依次是标题、创建 / 保存时间、正文（编辑态原生编辑器，
// 预览态 MarkdownView，[[标题]] 可点）、「摘录 · N」、反向链接。预览里的链接由 .environment(\.openURL) 交给 NotesStore。

import SwiftUI
import VersoModels

struct CardEditorView: View {
  let app: AppStore
  let detail: CardDetail
  @State private var completion = LinkCompletion()
  /// 等着放焦点（新建卡片进标题；写成卡片、切到编辑、标题回车后进正文末尾），放好后置回 false
  @State private var titleFocusPending = false
  @State private var bodyFocusPending = false
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    VStack(spacing: 0) {
      CardTopBar(app: app, detail: detail)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          if notes.cardMode == .edit {
            CardTitleField(notes: notes, focusPending: $titleFocusPending) { bodyFocusPending = true }
          } else {
            Text(notes.titleDraft)
              .font(.system(size: 26, weight: .semibold))
              .foregroundStyle(VersoPalette.ink(scheme == .dark))
              .textSelection(.enabled)
              .padding(.bottom, 5)
          }
          CardTitleProblem(notes: notes)
          CardMetaLine(notes: notes, detail: detail)
          Group {
            if notes.cardMode == .edit {
              CardBodyArea(notes: notes, completion: completion, focusPending: $bodyFocusPending)
            } else {
              CardPreviewBody(notes: notes, links: detail.links)
            }
          }
          .padding(.top, 16)
          .zIndex(1)
          CardExcerptsSection(app: app, detail: detail).padding(.top, 30)
          if !detail.backlinks.isEmpty { BacklinksSection(notes: notes, items: detail.backlinks).padding(.top, 26) }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity)
        .background(OverlayScrollEnforcer())
      }
    }
    .environment(\.openURL, OpenURLAction { url in notes.openCardLink(url) ? .handled : .systemAction })
    .onAppear(perform: applyFocus)
    .onChange(of: notes.pendingFocus) { _, _ in applyFocus() }
  }

  /// 新建卡片进标题（全选），写成卡片、切到编辑进正文末尾
  private func applyFocus() {
    switch notes.takeFocus(for: detail.id) {
    case .titleAll: titleFocusPending = true
    case .bodyEnd: bodyFocusPending = true
    case nil: break
    }
  }
}

/// 顶栏：返回（只在有跳转历史时）· 编辑 / 预览 · 导出 Markdown · 删除
private struct CardTopBar: View {
  let app: AppStore
  let detail: CardDetail

  private var notes: NotesStore { app.notes }

  var body: some View {
    HStack(spacing: 8) {
      if !notes.backStack.isEmpty {
        VersoIconButton(systemImage: "chevron.left", helpText: "返回上一张卡片") { Task { await notes.goBack() } }
      }
      LightSegments(items: [(NotesStore.CardMode.edit, "编辑"), (.preview, "预览")], selection: notes.cardMode) { m in
        Task { await notes.setCardMode(m) }
      }
      .help("⌘E 切换编辑 / 预览")
      Spacer()
      VersoIconButton(systemImage: "square.and.arrow.up", helpText: "导出 Markdown…") {
        Task { await app.exportCardMarkdown(detail.id) }
      }
      .disabled(app.exportingMarkdown)
      VersoIconButton(systemImage: "trash", helpText: "删除卡片") { notes.requestDelete(detail) }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 编辑态标题：大号无边框，淡虚线下边。失焦、回车时提交（回车后进正文）
private struct CardTitleField: View {
  let notes: NotesStore
  @Binding var focusPending: Bool
  let onSubmit: () -> Void
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TextField("卡片标题", text: Binding(get: { notes.titleDraft }, set: { notes.titleEdited($0) }), prompt: Text("卡片标题"))
      .labelsHidden()
      .textFieldStyle(.plain)
      .font(.system(size: 26, weight: .semibold))
      .foregroundStyle(VersoPalette.ink(scheme == .dark))
      .focused($focused)
      .onSubmit {
        // 提交完再进正文：撞名 / 不合规时焦点留在标题上（失焦又会触发一次提交，commitTitle 会等同一次的结果）
        Task {
          await notes.commitTitle()
          if notes.titleProblem == nil { onSubmit() }
        }
      }
      .onChange(of: focused) { _, now in if !now { Task { await notes.commitTitle() } } }
      .onChange(of: focusPending) { _, _ in takeFocus() }
      .onAppear { DispatchQueue.main.async { takeFocus() } }
      .padding(.bottom, 4)
      .overlay(alignment: .bottom) {
        Line().stroke(VersoPalette.line(scheme == .dark), style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
      }
  }
}

extension CardTitleField {
  private func takeFocus() {
    guard focusPending else { return }
    focusPending = false
    focused = true
  }
}

/// 一条水平线（标题下的虚线）
nonisolated private struct Line: Shape {
  func path(in rect: CGRect) -> Path {
    Path { p in
      p.move(to: CGPoint(x: rect.minX, y: rect.midY))
      p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
    }
  }
}

/// 改名没成功：撞名时「已有同名卡片 · 打开它」，不合规时显示原因
private struct CardTitleProblem: View {
  let notes: NotesStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    switch notes.titleProblem {
    case .duplicate(let title):
      HStack(spacing: 6) {
        Text("已有同名卡片").foregroundStyle(VersoPalette.danger(dark))
        Button("打开它") { Task { await notes.openCard(titled: title) } }
          .buttonStyle(.plain)
          .foregroundStyle(accent.color(dark: dark))
      }
      .font(.system(size: 12))
      .padding(.top, 6)
    case .invalid(let message):
      Text(message).font(.system(size: 12)).foregroundStyle(VersoPalette.danger(dark)).padding(.top, 6)
    case nil:
      EmptyView()
    }
  }
}

/// 「创建于 12 月 2 日 · 已自动保存」（编辑态）/「创建于 … · 更新于 …」（预览态）
private struct CardMetaLine: View {
  let notes: NotesStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let created = "创建于 \(NoteDate.short(detail.card.createdAt))"
    let tail = notes.cardMode == .edit ? (notes.cardSaved ? "已自动保存" : "正在编辑") : "更新于\(NoteDate.short(detail.card.updatedAt))"
    Text("\(created) · \(tail)")
      .font(.system(size: 12))
      .foregroundStyle(VersoPalette.faint(scheme == .dark))
      .padding(.top, 6)
  }
}

/// 编辑态正文：原生编辑器 + 空时占位 + [[ 补全浮层
private struct CardBodyArea: View {
  let notes: NotesStore
  let completion: LinkCompletion
  @Binding var focusPending: Bool
  @State private var focused = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    CardBodyEditor(
      text: notes.bodyDraft, ink: VersoPalette.ink(dark), focusRequest: focusPending, onFocusHandled: { focusPending = false },
      completion: completion, suggest: notes.linkSuggestions, titleExists: notes.linkTitleExists,
      onChange: notes.bodyEdited,
      onFocusChange: { now in
        focused = now
        if !now { notes.bodyBlurred() }
      },
      onCompletionBegin: { Task { await notes.loadCardRefs() } },
      onCreateLinked: notes.createCardForLink
    )
    .overlay(alignment: .topLeading) {
      if notes.bodyDraft.isEmpty && !completion.composing {
        Text("用自己的话写下这个想法。输入 [[ 链接到其他卡片。")
          .font(.system(size: CardBodyEditor.fontSize))
          .foregroundStyle(VersoPalette.faint(dark))
          .padding(.horizontal, 14)
          .padding(.vertical, 12)
          .allowsHitTesting(false)
      }
    }
    .noteField(focused: focused, radius: 10)
    .overlay(alignment: .topLeading) {
      if completion.active {
        // 行尾输入 [[ 时不超出编辑器右边（列表宽 300）
        GeometryReader { g in
          LinkCompletionList(
            completion: completion, items: notes.linkSuggestions(completion.query), titleExists: notes.linkTitleExists(completion.query)
          )
          .offset(x: min(max(0, completion.caret.minX - 8), max(0, g.size.width - 300)), y: completion.caret.maxY + 6)
        }
      }
    }
  }
}

/// 预览态正文：Markdown，能解析的 [[标题]] 是链接，解析不到的淡色（点击以它为标题新建）
private struct CardPreviewBody: View {
  let notes: NotesStore
  let links: [CardRef]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    if notes.bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      Text("还没有正文。点「编辑」或按 ⌘E 写下你的想法。")
        .font(.system(size: 14))
        .foregroundStyle(VersoPalette.faint(dark))
    } else {
      MarkdownView(
        markdown: notes.bodyDraft,
        style: .card(links: links, ink: VersoPalette.ink(dark), link: accent.color(dark: dark), dangling: VersoPalette.faint(dark)))
    }
  }
}
