// 笔记页右栏的卡片（§4.3 模式 A；N2-01 ~ N2-03，N4-01 按改版稿 NotesV2.dc.html 的 card 场景重排）：
// 52pt 顶栏（有跳转历史时的返回 + 编辑 / 预览 + 导出 + 分享为图片 + 删除）；一个外层滚动容器里，居中 620pt 窄栏依次是标题、日期、正文（编辑态原生编辑器，
// 预览态 MarkdownView，[[标题]] 可点；两态同一衬线字体与行距）、「摘录 · N」、「被引用 · N」。预览里的链接由 .environment(\.openURL) 交给 NotesStore。

import SwiftUI
import VersoModels

struct CardEditorView: View {
  let app: AppStore
  let detail: CardDetail
  @State private var completion = LinkCompletion()
  /// 等着放焦点（新建、升级为卡片、切到编辑、标题回车后进正文末尾），放好后置回 false
  @State private var bodyFocusPending = false
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    VStack(spacing: 0) {
      CardTopBar(app: app, detail: detail)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          CardTitleArea(notes: notes) { bodyFocusPending = true }
          CardTitleProblem(notes: notes)
          CardMetaLine(notes: notes, detail: detail)
          Group {
            if notes.cardMode == .edit {
              CardBodyArea(notes: notes, completion: completion, focusPending: $bodyFocusPending)
            } else {
              CardPreviewBody(notes: notes, links: detail.links)
            }
          }
          .padding(.top, 26)
          .zIndex(1)
          if let p = notes.chainPreview, p.cardId == detail.id {
            ChainPromptBar(preview: p) { Task { await notes.openChain() } }.padding(.top, 34)
          }
          CardExcerptsSection(app: app, detail: detail).padding(.top, 44)
          if !detail.links.isEmpty { CardLinkedCardsSection(notes: notes, detail: detail).padding(.top, 36) }
          if !detail.backlinks.isEmpty { BacklinksSection(notes: notes, items: detail.backlinks).padding(.top, 36) }
        }
        .frame(maxWidth: NoteType.columnWidth, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 44)
        .padding(.bottom, 60)
        .frame(maxWidth: .infinity)
        .background(OverlayScrollEnforcer())
      }
    }
    .environment(\.openURL, OpenURLAction { url in notes.openCardLink(url) ? .handled : .systemAction })
    .onAppear(perform: applyFocus)
    .onChange(of: notes.pendingFocus) { _, _ in applyFocus() }
  }

  /// 新建、升级为卡片、切到编辑：光标进正文末尾
  private func applyFocus() {
    if notes.takeFocus(for: detail.id) == .bodyEnd { bodyFocusPending = true }
  }
}

/// 顶栏：回到摘录（刚从摘录升级来时）· 返回（只在有跳转历史时）· 编辑 / 预览 · 导出 Markdown · 分享为图片 · 删除。
/// 分享用 square.and.arrow.up（系统的「分享」图标）；导出 Markdown 原来也用它，改成 arrow.up.doc（导出成文件）区分开
private struct CardTopBar: View {
  let app: AppStore
  let detail: CardDetail
  @State private var linkingCard = false
  @State private var linkQuery = ""
  @State private var unusedNote = ""

  private var notes: NotesStore { app.notes }

  var body: some View {
    HStack(spacing: 8) {
      if let o = notes.upgradeOrigin, o.cardId == detail.id {
        Button { Task { await notes.returnToExcerpt() } } label: { Label("回到摘录", systemImage: "chevron.left") }
          .buttonStyle(.verso(.ghost))
          .help("回到升级前的那条摘录")
      }
      if !notes.backStack.isEmpty {
        VersoIconButton(systemImage: "chevron.left", helpText: "返回上一张卡片") { Task { await notes.goBack() } }
      }
      LightSegments(items: [(NotesStore.CardMode.edit, "编辑"), (.preview, "预览")], selection: notes.cardMode) { m in
        Task { await notes.setCardMode(m) }
      }
      .help("⌘E 切换编辑 / 预览")
      Button {
        linkQuery = ""
        linkingCard = true
      } label: {
        Label("关联卡片", systemImage: "link")
      }
      .buttonStyle(.verso(.soft))
      .popover(isPresented: $linkingCard, arrowEdge: .bottom) {
        CardPickerPanel(
          search: notes.searchCardsToLink, query: $linkQuery, note: $unusedNote,
          showNote: false, writeRowVerb: "新建并关联",
          onLink: { target in
            linkingCard = false
            Task { await notes.linkCurrentCard(to: target.id, title: target.title) }
          },
          onWriteCard: { title in
            linkingCard = false
            Task { await notes.createAndLinkCurrentCard(titled: title) }
          },
          onCancel: { linkingCard = false }
        )
        .padding(4)
      }
      Spacer()
      VersoIconButton(systemImage: "arrow.up.doc", helpText: "导出 Markdown…") {
        Task { await app.exportCardMarkdown(detail.id) }
      }
      .disabled(app.exportingMarkdown)
      VersoIconButton(systemImage: "square.and.arrow.up", helpText: "分享为图片") { Task { await notes.shareCurrentCard() } }
      VersoIconButton(systemImage: "trash", helpText: "删除卡片") { notes.requestDelete(detail) }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 标题：编辑态是输入框（淡虚线下边），预览态是只读文字；同一字体、同一高度，切换时不跳
private struct CardTitleArea: View {
  let notes: NotesStore
  let onSubmit: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if notes.cardMode == .edit {
      CardTitleField(notes: notes, onSubmit: onSubmit)
    } else {
      Text(notes.titleDraft)
        .font(NoteType.serif(NoteType.titleSize, .semibold))
        .lineSpacing(NoteType.lineSpacing(NoteType.titleSize, 1.3, .semibold))
        .foregroundStyle(VersoPalette.ink(scheme == .dark))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 4)
    }
  }
}

/// 编辑态标题：大号无边框，淡虚线下边。失焦、回车时提交（回车后进正文）；清空后提交 = 按正文第一句重新派生。
/// 长标题和预览一样折行、同样的行距（切换编辑 / 预览时下面的正文不跳）；标题里不能有换行（粘贴进来的换成空格）
private struct CardTitleField: View {
  let notes: NotesStore
  let onSubmit: () -> Void
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TextField(
      "卡片标题", text: Binding(get: { notes.titleDraft }, set: { notes.titleEdited($0.components(separatedBy: .newlines).joined(separator: " ")) }),
      prompt: Text("不填就取正文第一句"), axis: .vertical
    )
      .labelsHidden()
      .textFieldStyle(.plain)
      .font(NoteType.serif(NoteType.titleSize, .semibold))
      .lineSpacing(NoteType.lineSpacing(NoteType.titleSize, 1.3, .semibold))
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
      .padding(.bottom, 4)
      .overlay(alignment: .bottom) {
        Line().stroke(VersoPalette.line(scheme == .dark), style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
      }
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

/// 「12 月 2 日 · 已自动保存」（编辑态）/「12 月 2 日 · 更新于今天」（预览态）；前面是创建日期
private struct CardMetaLine: View {
  let notes: NotesStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let created = NoteDate.short(detail.card.createdAt)
    let tail = notes.cardMode == .edit ? (notes.cardSaved ? "已自动保存" : "正在编辑") : "更新于\(NoteDate.short(detail.card.updatedAt))"
    Text("\(created) · \(tail)")
      .font(.system(size: 12))
      .foregroundStyle(NoteColors.faint(scheme == .dark))
      .help("创建于 \(created)")
      .padding(.top, 10)
  }
}

/// 编辑态正文：原生编辑器 + 空时占位 + [[ 补全浮层
private struct CardBodyArea: View {
  let notes: NotesStore
  let completion: LinkCompletion
  @Binding var focusPending: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    CardBodyEditor(
      text: notes.bodyDraft, ink: NoteColors.body(dark), linkColor: accent.color(dark: dark), bracketColor: NoteColors.faintest(dark),
      focusRequest: focusPending, onFocusHandled: { focusPending = false },
      completion: completion, suggest: notes.linkSuggestions, tagSuggest: notes.tagSuggestions, titleExists: notes.linkTitleExists,
      onChange: notes.bodyEdited,
      onFocusChange: { now in if !now { notes.bodyBlurred() } },
      onCompletionBegin: { kind in Task { kind == .link ? await notes.loadCardRefs() : await notes.loadTagPool() } },
      onCreateLinked: notes.createCardForLink
    )
    .overlay(alignment: .topLeading) {
      if notes.bodyDraft.isEmpty && !completion.composing {
        Text("用自己的话写下这个想法。输入 [[ 链接到其他卡片。")
          .font(NoteType.serif(NoteType.bodySize))
          .foregroundStyle(NoteColors.faint(dark))
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .topLeading) {
      if completion.active { CompletionOverlay(notes: notes, completion: completion) }
    }
  }
}

/// [[ / # 补全浮层：贴在光标下面，行尾输入时不超出编辑器右边；# 补全没有候选时不显示
private struct CompletionOverlay: View {
  let notes: NotesStore
  let completion: LinkCompletion

  var body: some View {
    GeometryReader { g in
      if completion.kind == .link {
        LinkCompletionList(
          completion: completion, items: notes.linkSuggestions(completion.query), titleExists: notes.linkTitleExists(completion.query)
        )
        .offset(x: x(width: 300, in: g.size.width), y: completion.caret.maxY + 6)
      } else {
        let tags = notes.tagSuggestions(completion.query, at: completion.start)
        if !tags.isEmpty {
          TagCompletionList(completion: completion, items: tags)
            .offset(x: x(width: TagCompletionList.width, in: g.size.width), y: completion.caret.maxY + 6)
        }
      }
    }
  }

  private func x(width: CGFloat, in available: CGFloat) -> CGFloat {
    min(max(0, completion.caret.minX - 8), max(0, available - width))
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
        .font(NoteType.serif(NoteType.bodySize))
        .foregroundStyle(NoteColors.faint(dark))
    } else {
      MarkdownView(
        markdown: notes.bodyDraft,
        style: .card(links: links, ink: NoteColors.body(dark), link: accent.color(dark: dark), dangling: NoteColors.faint(dark), tag: NoteColors.faint(dark)))
    }
  }
}
