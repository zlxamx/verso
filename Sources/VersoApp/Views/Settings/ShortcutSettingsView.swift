// 快捷键设置：10 个单键操作可改（点按钮后按下新键，Esc 取消）；只接受不带修饰键的字母、数字、符号，
// 和其他操作重复时拒绝并提示。空格 / Esc / Enter 和菜单里的 ⌘ 组合键固定，只列出来不能改。

import AppKit
import SwiftUI
import VersoModels

struct ShortcutSettingsView: View {
  let app: AppStore
  @State private var recording: ShortcutAction?
  @State private var message: String?
  @State private var monitor: Any?

  private static let fixed: [(String, String)] = [
    ("正文向下 / 向上翻页", "空格 / ⇧空格"),
    ("退出速览 / 专注，关闭图片", "Esc"),
    ("专注时显示工具栏", "Tab"),
    ("速览里打开选中文章", "Enter"),
    ("添加订阅", "⌘N"),
    ("导入书", "⌘O"),
    ("切换到订阅 / 书架", "⌘1 / ⌘2"),
    ("导出 PDF", "⇧⌘E"),
    ("收起 / 展开侧栏", "⌃⌘S"),
    ("生成诊断快照", "⇧⌘D"),
    ("打开设置", "⌘,")
  ]

  /// 换章和专注跟着上面改过的键走
  private var book: [(String, String)] {
    let s = app.settings
    return [
      ("下一章 / 上一章", "\(s.shortcutKey(.next).uppercased()) / \(s.shortcutKey(.previous).uppercased())"),
      ("翻页，章末换到下一章", "空格"),
      ("目录", BookReaderStore.tocKey.uppercased()),
      ("在目录里选 / 打开", "↑↓ / Enter"),
      ("专注阅读", s.shortcutKey(.toggleFocus).uppercased()),
      ("依次收起浮层、目录、专注", "Esc"),
    ]
  }

  var body: some View {
    Form {
      Section {
        ForEach(ShortcutAction.allCases, id: \.self) { action in
          LabeledContent(action.title) { recorderButton(action) }
        }
      } header: {
        Text("单键快捷键")
      } footer: {
        footer
      }
      Section("读书时") {
        ForEach(book, id: \.0) { title, key in
          LabeledContent(title) { Text(key).foregroundStyle(.secondary) }
        }
      }
      Section("固定快捷键") {
        ForEach(Self.fixed, id: \.0) { title, key in
          LabeledContent(title) { Text(key).foregroundStyle(.secondary) }
        }
      }
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
    .onDisappear { stopRecording() }
  }

  private var footer: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(message ?? "点按键位后按下新键，Esc 取消。在输入框里打字时不会触发。")
        .foregroundStyle(message == nil ? Color.secondary : Color.red)
      Spacer()
      Button("恢复默认") {
        stopRecording()
        message = nil
        app.updateSettings { $0.shortcuts = [:] }
      }
      .disabled(app.settings.shortcuts.isEmpty)
    }
    .font(.callout)
  }

  private func recorderButton(_ action: ShortcutAction) -> some View {
    let isRecording = recording == action
    return Button {
      isRecording ? stopRecording() : startRecording(action)
    } label: {
      Text(isRecording ? "按下新键…" : app.settings.shortcutKey(action).uppercased())
        .font(.system(.body, design: .monospaced))
        .frame(minWidth: 72)
    }
    .buttonStyle(.bordered)
    .tint(isRecording ? .accentColor : nil)
  }

  private func startRecording(_ action: ShortcutAction) {
    stopRecording()
    recording = action
    message = nil
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { handle(e) }
      return nil
    }
  }

  private func stopRecording() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    recording = nil
  }

  private func handle(_ e: NSEvent) {
    guard let action = recording else { return }
    if e.keyCode == 53 { return stopRecording() }   // Esc
    let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
    let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
    guard mods.isEmpty, ShortcutAction.isAllowedKey(key) else {
      message = "只能用不带修饰键的字母、数字或符号。"
      return
    }
    if key == BookReaderStore.tocKey, [.next, .previous, .toggleFocus].contains(action) {
      message = "「\(key.uppercased())」读书时用来打开目录。"
      return
    }
    if let other = ShortcutAction.allCases.first(where: { $0 != action && app.settings.shortcutKey($0) == key }) {
      message = "「\(key.uppercased())」已被「\(other.title)」使用。"
      return
    }
    stopRecording()
    message = nil
    app.updateSettings { s in
      s.shortcuts[action] = key == action.defaultKey ? nil : key
    }
  }
}
