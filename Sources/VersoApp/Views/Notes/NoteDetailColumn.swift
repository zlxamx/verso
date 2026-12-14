// 笔记页右栏（§4.3）：待整理 / 摘录分段选中摘录时是「处理摘录」（ExcerptDetailView），卡片分段是只读预览（CardPreviewView，Phase 1）。
// 删除确认框（§4.5）挂在这里。

import SwiftUI
import VersoModels

struct NoteDetailColumn: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    Group {
      if let e = notes.selectedExcerpt {
        ExcerptDetailView(app: app, excerpt: e)
      } else if notes.segment == .cards, let d = notes.cardDetail, d.id == notes.selectedId {
        CardPreviewView(app: app, detail: d)
      } else {
        VStack(spacing: 0) {
          Color.clear.frame(height: 52).background(WindowDragArea())
          PlaceholderView(systemImage: "note.text", text: notes.isExcerptSegment ? "选择一条摘录" : "选择一张卡片")
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(VersoPalette.bg(scheme == .dark))
    .alert(alertTitle, isPresented: confirming, presenting: notes.confirmingDelete) { _ in
      Button("删除", role: .destructive) { Task { await notes.confirmDelete() } }
      Button("取消", role: .cancel) { notes.cancelDelete() }
    } message: { level in
      Text(Self.split(Self.text(level)).message)
    }
  }

  private var confirming: Binding<Bool> {
    Binding(get: { notes.confirmingDelete != nil }, set: { if !$0 { notes.cancelDelete() } })
  }

  private var alertTitle: String { notes.confirmingDelete.map { Self.split(Self.text($0)).title } ?? "" }

  static func text(_ level: NotesStore.DeleteLevel) -> String {
    switch level {
    case .confirmCard(let title, let n): NotesStore.confirmCardText(title: title, excerptCount: n)
    default: NotesStore.confirmExcerptText
    }
  }

  /// 「删除这条摘录？你写的想法……」拆成确认框的标题（问句）和说明
  static func split(_ s: String) -> (title: String, message: String) {
    guard let r = s.firstIndex(of: "？") else { return (s, "") }
    return (String(s[...r]), String(s[s.index(after: r)...]))
  }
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

/// 摘录的来源行：订阅源图标 + 文章标题 + 「订阅源 · 日期」（原文章已删除时注明）
struct ExcerptSourceLine: View {
  let app: AppStore
  let excerpt: Excerpt
  var iconSize: CGFloat = 16
  var titleIsLink = true
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let feed = app.tree.feeds.first { $0.title == excerpt.feedTitle }
    HStack(spacing: 8) {
      FeedIcon(title: excerpt.feedTitle.isEmpty ? excerpt.sourceTitle : excerpt.feedTitle, iconURL: feed?.iconUrl.flatMap(URL.init(string:)), size: iconSize)
      Text(excerpt.sourceTitle.isEmpty ? "未命名文章" : excerpt.sourceTitle)
        .fontWeight(.medium)
        .foregroundStyle(titleIsLink ? accent.color(dark: dark) : VersoPalette.ink(dark))
        .lineLimit(1)
      Text(meta).foregroundStyle(VersoPalette.faint(dark)).lineLimit(1).layoutPriority(-1)
    }
    .font(.system(size: 12))
  }

  private var meta: String {
    var parts: [String] = []
    if !excerpt.feedTitle.isEmpty { parts.append(excerpt.feedTitle) }
    parts.append(NoteDate.short(excerpt.createdAt, withTime: titleIsLink))
    if excerpt.articleId == nil { parts.append("原文已删除") }
    return parts.joined(separator: " · ")
  }
}
