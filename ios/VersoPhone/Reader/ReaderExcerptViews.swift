// 阅读页的摘录界面（M4，设计稿 Main.dc.html）：
// ExcerptOverlay —— 底栏位置浮出的摘录栏（+ 想法预览卡片）
// ExcerptBar —— 选中文字 / 点开已有高亮时替换底栏：四个颜色圆点 +「记想法 / 改想法」+ 分享（+ 已有高亮的删除）
// ThoughtPreviewCard —— 点开的高亮有想法时，底栏上方的预览卡片（点了进编辑）
// ThoughtSheet —— 记想法面板：引用（原文 3 行 / 译文 2 行）+「我的想法 · 自动保存」+ 输入框，右上角只有「完成」
// ExcerptDialogs —— 删除确认、出错提示
// 状态都在 ReaderExcerptStore（Notes/）。
import SwiftUI
import VersoModels

/// 摘录栏浮在系统底栏的位置（此时系统底栏没有项、不显示），有想法的高亮上方再加预览卡片
struct ExcerptOverlay: View {
  let excerpts: ReaderExcerptStore

  var body: some View {
    if let bar = excerpts.bar {
      VStack(spacing: 0) {
        if case .highlight(let e) = bar, e.hasThought, excerpts.editing == nil {
          ThoughtPreviewCard(note: e.note, action: excerpts.editHighlightThought)
        }
        ExcerptBar(excerpts: excerpts, bar: bar)
          .padding(.horizontal, 10)
          .frame(height: 56)
          .modifier(BarBackground())
          .padding(.horizontal, 12)
          .padding(.bottom, 4)
      }
      .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}

/// iOS 26 用 Liquid Glass，和系统底栏一样；更早的用材质
private struct BarBackground: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content.glassEffect(.regular.interactive(), in: .capsule)
    } else {
      content.background(.bar, in: Capsule()).shadow(color: .black.opacity(0.1), radius: 10, y: 4)
    }
  }
}

struct ExcerptBar: View {
  let excerpts: ReaderExcerptStore
  let bar: ReaderExcerptStore.Bar
  @Environment(\.colorScheme) private var scheme

  private var current: Excerpt? {
    if case .highlight(let e) = bar { return e }
    return nil
  }

  var body: some View {
    HStack(spacing: 2) {
      ForEach(HighlightColor.allCases, id: \.self) { c in
        ColorDot(color: c, selected: current?.color == c, dark: scheme == .dark) {
          Task { await excerpts.pickColor(c) }
        }
      }
      Divider().frame(height: 24).padding(.horizontal, 4)
      Button {
        Task { await excerpts.openThought() }
      } label: {
        let label = Label(current?.hasThought == true ? "改想法" : "记想法", systemImage: "pencil")
          .font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
        // 320pt 宽的屏放不下文字时只留图标
        ViewThatFits(in: .horizontal) {
          label.fixedSize()
          label.labelStyle(.iconOnly)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Capsule().fill(Color.accentColor))
        .foregroundStyle(Color(.onAccent))
      }
      .buttonStyle(.plain)
      Spacer(minLength: 0)
      BarIcon(symbol: "square.and.arrow.up", label: "分享划线", color: .accentColor, action: excerpts.openShare)
      if current != nil {
        BarIcon(symbol: "trash", label: "删除", color: .red) { Task { await excerpts.requestDelete() } }
      }
    }
    .disabled(excerpts.busy)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("摘录")
  }
}

private struct BarIcon: View {
  let symbol: String
  let label: String
  let color: Color
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 17))
        .foregroundStyle(color)
        .frame(width: 40, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

private struct ColorDot: View {
  let color: HighlightColor
  let selected: Bool
  let dark: Bool
  let action: () -> Void

  var body: some View {
    let fill = HighlightPalette.dot(color, dark: dark)
    Button(action: action) {
      Circle()
        .fill(fill)
        .frame(width: 22, height: 22)
        .padding(3)
        .overlay(Circle().strokeBorder(selected ? fill : .clear, lineWidth: 2))
        .frame(width: 34, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(HighlightPalette.name(color))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// 点开的高亮有想法时，底栏上方的想法预览（点了进编辑）
struct ThoughtPreviewCard: View {
  let note: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 4) {
        Text("我的想法 · 点按编辑").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Text(note).font(.system(size: 15)).lineSpacing(3).lineLimit(2).foregroundStyle(.primary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .background(RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemGroupedBackground)))
      .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 12)
    .padding(.bottom, 8)
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }
}

/// 记想法面板
struct ThoughtSheet: View {
  @Bindable var excerpts: ReaderExcerptStore
  let excerpt: Excerpt
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          QuoteBlock(main: excerpt.phoneMainQuote, sub: excerpt.phoneSubQuote)
          HStack {
            Text("我的想法").fontWeight(.medium)
            Spacer()
            Text("自动保存")
          }
          .font(.footnote)
          .foregroundStyle(.secondary)
          .padding(.top, 16)
          .padding(.bottom, 6)
          TextField("我的想法", text: $excerpts.thought, prompt: Text("写下想法…"), axis: .vertical)
            .labelsHidden()
            .lineLimit(4...)
            .focused($focused)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .systemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(uiColor: .separator)))
            .accessibilityIdentifier("thought-field")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
      }
      .scrollDismissesKeyboard(.never)
      .navigationTitle("记想法")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { excerpts.finishThought() }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .onChange(of: excerpts.thought) { _, t in excerpts.thoughtEdited(t) }
    .onAppear { focused = true }
  }
}

/// 引用：主引文最多 3 行，另一侧最多 2 行
private struct QuoteBlock: View {
  let main: String
  let sub: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(main).font(.system(size: 15)).lineSpacing(4).lineLimit(3)
      if let sub {
        Text(sub).font(.system(size: 14)).lineSpacing(4).lineLimit(2).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .secondarySystemFill)))
  }
}

/// 删除确认与出错提示；阅读页、笔记列表共用文案（按是否有想法 / 是否已关联卡片区分）
struct ExcerptDeleteConfirm: ViewModifier {
  @Binding var target: Excerpt?
  /// 收到的是弹框时的那条（点按钮时 target 已被系统置回 nil）
  let confirm: (Excerpt) -> Void

  static func message(for e: Excerpt) -> String {
    switch (e.hasThought, !e.cards.isEmpty) {
    case (true, true): "写过的想法会一起删除，所在卡片里也会去掉它。"
    case (false, true): "这条摘录已关联卡片，删除后所在卡片里也会去掉它。"
    default: "写过的想法会一起删除。"
    }
  }

  func body(content: Content) -> some View {
    content.alert(
      "删除这条摘录？", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target
    ) { e in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) { confirm(e) }
    } message: { e in
      Text(Self.message(for: e))
    }
  }
}

struct ExcerptDialogs: ViewModifier {
  @Bindable var excerpts: ReaderExcerptStore

  func body(content: Content) -> some View {
    content
      .modifier(ExcerptDeleteConfirm(target: $excerpts.confirmingDelete) { e in Task { await excerpts.confirmDelete(e) } })
      .alert(
        "没能保存摘录", isPresented: Binding(get: { excerpts.errorMessage != nil }, set: { if !$0 { excerpts.errorMessage = nil } })
      ) {
        Button("好", role: .cancel) {}
      } message: {
        Text(excerpts.errorMessage ?? "")
      }
      .sheet(
        item: Binding(
          get: { excerpts.editing },
          set: { if $0 == nil, excerpts.editing != nil { excerpts.finishThought() } }
        ),
        onDismiss: { excerpts.finishThought() }
      ) { e in
        ThoughtSheet(excerpts: excerpts, excerpt: e)
      }
      .sheet(item: $excerpts.sharing) { ExcerptShareSheet(excerpt: $0) }
      .onChange(of: excerpts.reader.clickedHighlight?.excerptId) { _, _ in
        let click = excerpts.reader.clickedHighlight
        Task { await excerpts.highlightChanged(click) }
      }
  }
}
