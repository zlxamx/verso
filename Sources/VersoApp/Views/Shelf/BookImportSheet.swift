// 导入窗口：逐本列出解析进度和结果，重复的选跳过或保留两份，读不了的写明原因；可以继续添加，确认后才放进书架。

import SwiftUI
import VersoModels

struct BookImportSheet: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var store: BookImportStore { app.shelf.importer }
  private var isDark: Bool { scheme == .dark }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("导入书").font(.system(size: 18, weight: .semibold)).foregroundStyle(VersoPalette.ink(isDark)).accessibilityAddTraits(.isHeader)
      Text("支持 EPUB 和 TXT，可以继续把文件拖到这里。")
        .font(.system(size: 13))
        .foregroundStyle(VersoPalette.muted(isDark))
        .padding(.top, 6)
        .padding(.bottom, 16)
      list
      footer.padding(.top, 22)
    }
    .padding(28)
    .frame(width: 560)
    .background(ShelfColors.card(isDark))
    .overlay { BookDropArea(onHover: { _ in }, onDrop: store.add) }
    .interactiveDismissDisabled()
  }

  @ViewBuilder private var list: some View {
    if store.rows.isEmpty {
      Text("还没有选文件").font(.system(size: 13)).foregroundStyle(VersoPalette.muted(isDark)).frame(maxWidth: .infinity, minHeight: 120)
    } else {
      ViewThatFits(in: .vertical) {
        rows
        ScrollView { rows.background(OverlayScrollEnforcer()) }
      }
      // 五行半：露出半行，看得出下面还有
      .frame(maxHeight: 368)
    }
  }

  private var rows: some View {
    VStack(spacing: 0) {
      Divider()
      ForEach(store.rows) { r in
        BookImportRowView(row: r, locked: store.importing != nil, onKeepBoth: { store.setKeepBoth(r.id, $0) }, onRemove: { store.remove(r.id) })
        Divider()
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Button { app.chooseBooks() } label: { Label("继续添加文件", systemImage: "plus") }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(accent.color(dark: isDark))
        .disabled(store.importing != nil)
      Spacer()
      Button("取消", action: store.cancel)
        .buttonStyle(.verso(.secondary))
        .keyboardShortcut(.cancelAction)
      Button(confirmTitle, action: store.confirm)
        .buttonStyle(.verso(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(!store.canImport)
    }
  }

  private var confirmTitle: String {
    if let p = store.importing { return "正在导入 \(min(p.done + 1, p.total))/\(p.total)" }
    if store.parsing { return "正在读取 \(store.rows.count { !$0.busy })/\(store.rows.count)" }
    return store.importCount > 0 ? "导入 \(store.importCount) 本" : "导入"
  }
}

private struct BookImportRowView: View {
  let row: BookImportRow
  let locked: Bool
  let onKeepBoth: (Bool) -> Void
  let onRemove: () -> Void
  @Environment(\.colorScheme) private var scheme

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(spacing: 14) {
      badge
      texts.frame(maxWidth: .infinity, alignment: .leading)
      if row.duplicate != nil, !row.failed { duplicatePicker }
      VersoIconButton(systemImage: "xmark", helpText: "不导入「\(row.title)」", size: 28, iconSize: 12, action: onRemove)
        .disabled(locked)
    }
    .padding(.vertical, 12)
    .frame(minHeight: 66)
  }

  private var badge: some View {
    Group {
      if row.busy {
        ProgressView().controlSize(.small)
      } else {
        Text(row.format.isEmpty ? "?" : row.format)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(VersoPalette.muted(isDark))
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .padding(.horizontal, 4)
      }
    }
    .frame(width: 46, height: 26)
    .background(VersoPalette.sel(isDark), in: .rect(cornerRadius: 6))
    .accessibilityHidden(row.busy)
  }

  private var texts: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(row.title).font(.system(size: 14, weight: .medium)).foregroundStyle(VersoPalette.ink(isDark)).lineLimit(1).help(row.url.lastPathComponent)
      Text(row.detail)
        .font(.system(size: 12))
        .foregroundStyle(row.failed ? VersoPalette.danger(isDark) : VersoPalette.muted(isDark))
        .fixedSize(horizontal: false, vertical: true)
      ForEach(row.warnings, id: \.self) { w in
        Text(w).font(.system(size: 12)).foregroundStyle(VersoPalette.muted(isDark)).fixedSize(horizontal: false, vertical: true)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var duplicatePicker: some View {
    Picker("已经有同一本", selection: Binding(get: { row.keepBoth }, set: onKeepBoth)) {
      Text("跳过").tag(false)
      Text("保留两份").tag(true)
    }
    .labelsHidden()
    .frame(width: 104)
    .disabled(locked)
  }
}
