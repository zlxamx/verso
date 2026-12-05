import SwiftUI
import VersoModels
import VersoStorage

/// S0-01（中文输入）、S0-02（钥匙串不弹框）、S0-08（填 Key）用的设置面板
struct SettingsSheet: View {
  let secrets: any SecretStoring
  @Environment(\.dismiss) private var dismiss
  @State private var keyInput = ""
  @State private var keyStatus = ""
  @State private var imeTest = ""

  var body: some View {
    Form {
      Section("DeepSeek API Key（存在钥匙串，不会显示明文）") {
        SecureField("sk-…", text: $keyInput)
        HStack {
          Button("保存") { save() }.disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
          Button("清除") { clear() }
          Button("重新读取") { readKey() }.help("从钥匙串读一次，用来检查是否弹授权框")
          Spacer()
          Text(keyStatus).foregroundStyle(.secondary).textSelection(.enabled)
        }
      }
      Section("输入法测试（S0-01）") {
        TextField("在这里用中文输入法打几个字", text: $imeTest)
        Text(imeTest.isEmpty ? " " : "你输入了 \(imeTest.count) 个字符").foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 520)
    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    .onAppear(perform: readKey)
  }

  private func readKey() {
    do {
      let key = try secrets.read()
      keyStatus = key.map { "已保存：\(maskApiKey($0))" } ?? "还没有保存 Key"
    } catch {
      keyStatus = "读取失败：\(error.message)"
    }
  }

  private func save() {
    do {
      try secrets.write(keyInput)
      keyInput = ""
      readKey()
    } catch {
      keyStatus = "保存失败：\(error.message)"
    }
  }

  private func clear() {
    do {
      try secrets.delete()
      readKey()
    } catch {
      keyStatus = "清除失败：\(error.message)"
    }
  }
}
