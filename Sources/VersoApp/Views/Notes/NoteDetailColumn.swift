// 笔记页右栏（§4.3）：摘录分段选中摘录时是「处理摘录」（ExcerptDetailView），卡片分段是卡片的编辑 / 预览（CardEditorView）。
// 删除确认框（§4.5）挂在这里。

import SwiftUI
import VersoModels

struct NoteDetailColumn: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    Group {
      if let book = notes.openedBook {
        BookNotesDetail(app: app, book: book).id(book.uid)
      } else if let e = notes.selectedExcerpt {
        // 换一条摘录就整个重建（顶栏弹出框里的表单不会带到下一条）
        ExcerptDetailView(app: app, excerpt: e).id(e.id)
      } else if notes.segment == .cards, let c = notes.chain {
        CardChainView(notes: notes, chain: c)
      } else if notes.segment == .cards, let d = notes.cardDetail, d.id == notes.selectedId {
        // 换一张卡片就整个重建（补全、焦点请求等状态不带到下一张）
        CardEditorView(app: app, detail: d).id(d.id)
      } else {
        VStack(spacing: 0) {
          Color.clear.frame(height: 52).background(WindowDragArea())
          PlaceholderView(systemImage: "note.text", text: placeholder)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(NoteColors.detail(scheme == .dark))
    .alert(alertTitle, isPresented: confirming, presenting: notes.confirmingDelete) { _ in
      Button("删除", role: .destructive) { notes.confirmDeleteTapped() }
      Button("取消", role: .cancel) { notes.cancelDelete() }
    } message: { level in
      Text(NotesStore.confirmText(level).message)
    }
  }

  private var placeholder: String {
    if !notes.isExcerptSegment { return "选择一张卡片" }
    // 停在一本书上，或列表里只有书
    let onlyBooks = !notes.listItems.isEmpty && notes.listItems.allSatisfy { if case .book = $0 { true } else { false } }
    return notes.focusedBook != nil || onlyBooks ? "打开一本书，看它的笔记" : "选择一条摘录"
  }

  private var confirming: Binding<Bool> {
    Binding(get: { notes.confirmingDelete != nil }, set: { if !$0 { notes.cancelDelete() } })
  }

  private var alertTitle: String { notes.confirmingDelete.map { NotesStore.confirmText($0).title } ?? "" }
}

/// 摘录、卡片的日期：今天 14:32 / 昨天 / 12 月 9 日 / 2025 年 3 月 1 日
enum NoteDate {
  static func short(_ ts: EpochMillis, withTime: Bool = false) -> String {
    let d = Date(timeIntervalSince1970: Double(ts) / 1000)
    let cal = Calendar.current
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
    if cal.isDateInToday(d) {
      return withTime ? String(format: "今天 %02d:%02d", c.hour ?? 0, c.minute ?? 0) : "今天"
    }
    if cal.isDateInYesterday(d) { return "昨天" }
    if c.year == cal.component(.year, from: Date()) { return "\(c.month ?? 0) 月 \(c.day ?? 0) 日" }
    return "\(c.year ?? 0) 年 \(c.month ?? 0) 月 \(c.day ?? 0) 日"
  }
}
