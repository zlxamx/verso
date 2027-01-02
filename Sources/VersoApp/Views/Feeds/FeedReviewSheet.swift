// 整理订阅的面板。从文件菜单、「+」菜单打开。

import SwiftUI
import VersoModels

struct FeedReviewSheet: View {
  let app: AppStore
  @State private var store: FeedReviewStore
  @State private var confirming = false
  @Environment(\.dismiss) private var dismiss

  init(app: AppStore) {
    self.app = app
    _store = State(initialValue: FeedReviewStore(app: app))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text("整理订阅").font(.headline)
        Text(period).font(.caption).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      Divider()
      list
      Divider()
      footer
    }
    .frame(width: 560, height: 600)
    .interactiveDismissDisabled(store.working)
    .onAppear { store.refresh(app.tree.feeds) }
    .alert("取消 \(store.selected.count) 个订阅", isPresented: $confirming) {
      Button("保留", role: .cancel) {}
      Button("取消订阅", role: .destructive, action: unsubscribe)
    } message: {
      Text("这些源的文章、星标和译文会一并删除，不能撤销；划线和想法会留在笔记里。想留个底，可以先在文件菜单里导出 OPML。")
    }
  }

  private var period: String {
    guard store.recordsShort else { return "最近 \(FeedReviewStore.days) 天，每个订阅来了多少、在这台 Mac 上读了多少。" }
    let day = Date(timeIntervalSince1970: Double(store.since) / 1000).formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
    return "从 \(day) 算起，每个订阅来了多少、在这台 Mac 上读了多少。更早没有阅读记录，那时读过的看不出来。"
  }

  private var list: some View {
    List {
      ForEach(FeedReviewRow.Group.allCases, id: \.self) { group in
        let rows = store.rows(in: group)
        if !rows.isEmpty {
          Section {
            ForEach(rows) { row in
              FeedReviewRowView(row: row, selected: store.selected.contains(row.id)) { on in
                if on { store.selected.insert(row.id) } else { store.selected.remove(row.id) }
              }
            }
          } header: {
            FeedReviewHeader(title: "\(group.title)（\(rows.count)）", canSelectAll: group == .neverOpened, all: store.selected.isSuperset(of: rows.map(\.id))) {
              store.toggleAll(in: group)
            }
          }
        }
      }
    }
    .listStyle(.inset)
    .disabled(store.working)
    .overlay {
      if store.loaded, store.rows.isEmpty { ContentUnavailableView("没有订阅", systemImage: "tray") }
    }
  }

  private var footer: some View {
    HStack(spacing: 10) {
      if let e = store.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
      Spacer()
      Button("完成") { dismiss() }.buttonStyle(.verso(.secondary, size: .md)).keyboardShortcut(.cancelAction).disabled(store.working)
      Button(store.working ? "正在取消…" : store.selected.isEmpty ? "取消订阅" : "取消订阅 \(store.selected.count) 个…") { confirming = true }
        .buttonStyle(.verso(.primary, size: .md))
        .disabled(store.selected.isEmpty || store.working)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private func unsubscribe() {
    Task {
      let n = await store.unsubscribeSelected()
      if n > 0 { app.show("已取消 \(n) 个订阅") }
    }
  }
}

private struct FeedReviewHeader: View {
  let title: String
  let canSelectAll: Bool
  let all: Bool
  let toggle: () -> Void

  var body: some View {
    HStack {
      Text(title)
      Spacer()
      if canSelectAll { Button(all ? "全不选" : "全选", action: toggle).buttonStyle(.link).font(.caption) }
    }
  }
}

private struct FeedReviewRowView: View {
  let row: FeedReviewRow
  let selected: Bool
  let select: (Bool) -> Void

  var body: some View {
    Toggle(isOn: Binding(get: { selected }, set: select)) {
      HStack(spacing: 10) {
        FeedIcon(title: row.title, iconURL: row.iconURL, size: 18)
        VStack(alignment: .leading, spacing: 2) {
          Text(row.title).lineLimit(1)
          Text(row.detail).font(.caption).foregroundStyle(.secondary)
          if let e = row.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(1) }
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .toggleStyle(.checkbox)
    .padding(.vertical, 3)
  }
}
