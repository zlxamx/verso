// 存下网页：粘贴一个链接，回车。

import SwiftUI
import VersoModels

struct SavePageSheet: View {
  let app: AppStore
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  @State private var url = ""
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("存下网页").font(.headline).padding(.horizontal, 20).padding(.vertical, 14)
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        TextField("网址", text: $url, prompt: Text("粘贴文章链接"))
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .disabled(saving)
          .onSubmit(save)
          .onChange(of: url) { error = nil }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        Text("正文会存到本机，可以翻译和划线，公众号文章也行。以后在列表里直接按 ⌘V 更快。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(20)
      Divider()
      HStack(spacing: 10) {
        Spacer()
        Button("取消") { dismiss() }.buttonStyle(.verso(.secondary, size: .md)).keyboardShortcut(.cancelAction).disabled(saving)
        Button(saving ? "正在存…" : "存下", action: save)
          .buttonStyle(.verso(.primary, size: .md))
          .keyboardShortcut(.defaultAction)
          .disabled(saving || url.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
    }
    .frame(width: 460)
    .interactiveDismissDisabled(saving)
    .onAppear { focused = true }
  }

  private func save() {
    guard !saving, !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    saving = true
    error = nil
    Task {
      let e = await app.savePage(url)
      saving = false
      if let e { error = e.message } else { dismiss() }
    }
  }
}
