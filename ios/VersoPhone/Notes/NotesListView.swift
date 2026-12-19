// 笔记列表（M4，设计稿 Notes.dc.html）。入口 NotesListView()（订阅源页的「笔记」）；点一条 → Route.reader(articleId:excerptId:)，
// 阅读页画好高亮后滚到那一句。大标题「笔记」、搜索摘录和想法、筛选「全部 / 有想法」、左滑分享 / 删除（有想法的先确认）。第一版不做卡片。
import SwiftUI
import VersoModels

struct NotesListView: View {
  @Environment(PhoneEnvironment.self) private var env
  @State private var store: NotesListStore?

  var body: some View {
    Group {
      if let store {
        NotesListScreen(store: store)
      } else {
        List {}.listStyle(.plain)
      }
    }
    .navigationTitle("笔记")
    .navigationBarTitleDisplayMode(.large)
    .onAppear {
      if store == nil { store = NotesListStore(service: env.notes) }
    }
  }
}

struct NotesListScreen: View {
  @Bindable var store: NotesListStore

  var body: some View {
    List {
      Section {
        ForEach(store.rows) { row in
          NoteRowLink(row: row)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button {
                Task { await store.requestDelete(row.id) }
              } label: {
                Label("删除", systemImage: "trash")
              }
              .tint(.red)
              Button {
                store.sharing = store.excerpt(row.id)
              } label: {
                Label("分享", systemImage: "square.and.arrow.up")
              }
              .tint(.accentColor)
            }
        }
      } header: {
        NotesListHeader(store: store)
      }
    }
    .listStyle(.plain)
    .overlay { if store.loaded && store.rows.isEmpty { NotesEmptyView(store: store) } }
    .searchable(text: $store.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索摘录和想法")
    .task(id: store.query) {
      if store.loaded { try? await Task.sleep(for: .milliseconds(200)) }
      guard !Task.isCancelled else { return }
      await store.reload()
    }
    .task { await store.observe() }
    .modifier(ExcerptDeleteConfirm(target: $store.confirmingDelete) { e in Task { await store.confirmDelete(e) } })
    .sheet(item: $store.sharing) { ExcerptShareSheet(excerpt: $0) }
    .alert("出错了", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
      Button("好", role: .cancel) {}
    } message: {
      Text(store.errorMessage ?? "")
    }
  }
}

/// 筛选「全部 / 有想法」+ 计数
private struct NotesListHeader: View {
  @Bindable var store: NotesListStore

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("筛选", selection: $store.onlyThoughts) {
        Text("全部").tag(false)
        Text("有想法").tag(true)
      }
      .pickerStyle(.segmented)
      Text(store.summary).font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel))
    }
    .textCase(nil)
    .padding(.vertical, 6)
  }
}

/// 点一条回到原文那一句（文章已删除的不能点）。用按钮而不是 NavigationLink：设计稿没有右侧箭头
private struct NoteRowLink: View {
  let row: NoteRowModel
  @Environment(Router.self) private var router

  var body: some View {
    if let articleId = row.articleId {
      Button {
        router.push(.reader(articleId: articleId, excerptId: row.id))
      } label: {
        NoteRow(row: row).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    } else {
      NoteRow(row: row)
    }
  }
}

struct NoteRow: View, Equatable {
  let row: NoteRowModel
  @Environment(\.colorScheme) private var scheme

  static func == (a: Self, b: Self) -> Bool { a.row == b.row }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Circle()
        .fill(HighlightPalette.dot(row.color, dark: scheme == .dark))
        .frame(width: 8, height: 8)
        .padding(.top, 8)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
        Text(row.quote).font(.system(size: 16)).lineSpacing(4).lineLimit(3)
        if let sub = row.sub {
          Text(sub).font(.system(size: 14)).lineSpacing(3).lineLimit(2).foregroundStyle(.secondary).padding(.top, 4)
        }
        if let thought = row.thought { ThoughtBlock(text: thought).padding(.top, 10) }
        HStack(spacing: 6) {
          Text(row.source).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 6)
          Text(row.time).layoutPriority(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 8)
      }
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .combine)
  }
}

private struct ThoughtBlock: View {
  let text: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "pencil").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
      Text(text).font(.system(size: 14)).lineSpacing(3)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemFill)))
  }
}

private struct NotesEmptyView: View {
  let store: NotesListStore

  var body: some View {
    if store.isSearching {
      ContentUnavailableView.search(text: store.query)
    } else if store.onlyThoughts {
      ContentUnavailableView("还没有写过想法", systemImage: "pencil", description: Text("在阅读页点开一条高亮，选「记想法」。"))
    } else {
      ContentUnavailableView("还没有摘录", systemImage: "highlighter", description: Text("读文章时选中打动你的句子，高亮或写下一句回应。"))
    }
  }
}
