// 导入 / 导出 OPML（订阅源页和设置页共用）：系统文件选择器 → LiveOPMLService.importFile（解析与入库复用核心模块），
// 导入时显示进度，可取消；导完弹出结果（导入 / 跳过几个），刷新由导入服务自动开始，失败的源在订阅源页标红。
import SwiftUI
import UniformTypeIdentifiers
import VersoModels
import VersoStorage

extension UTType {
  /// 没有 App 声明 .opml 类型，系统给它的是动态类型；带 conformingTo: .xml 生成的动态类型和「文件」里的对不上（文件变灰）
  nonisolated static let opml = UTType(filenameExtension: "opml") ?? .xml
}

extension View {
  /// onMessage：取消导入时的简短提示（结果和失败原因用提示框显示）
  func opmlImporter(isPresented: Binding<Bool>, onMessage: @escaping (String) -> Void = { _ in }) -> some View {
    modifier(OPMLImportModifier(isPresented: isPresented, onMessage: onMessage))
  }
}

private struct OPMLImportModifier: ViewModifier {
  @Binding var isPresented: Bool
  let onMessage: (String) -> Void
  @Environment(PhoneEnvironment.self) private var env
  @State private var task: Task<Void, Never>?
  @State private var progress: (done: Int, total: Int)?
  /// 结果或失败原因：(标题, 正文)
  @State private var alert: (title: String, message: String)?

  func body(content: Content) -> some View {
    content
      .fileImporter(isPresented: $isPresented, allowedContentTypes: [.opml, .xml, .data]) { picked in
        switch picked {
        case .success(let url):
          start(url)
        case .failure(let error):
          if (error as? CocoaError)?.code == .userCancelled || error is CancellationError { return }
          VersoLog.error("app", "选择 OPML 文件失败：\(error.localizedDescription)")
          alert = ("导入失败", error.localizedDescription)
        }
      }
      .overlay { if progress != nil { progressCard } }
      .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
        Button("好", role: .cancel) {}
      } message: {
        Text(alert?.message ?? "")
      }
      .task {
        for await e in env.events.stream() {
          if case .opmlProgress(let done, let total) = e, task != nil { progress = (done, total) }
        }
      }
  }

  private var progressCard: some View {
    VStack(spacing: 12) {
      ProgressView(value: Double(progress?.done ?? 0), total: Double(max(progress?.total ?? 1, 1)))
      Text(progress.map { $0.total > 0 ? "正在导入 \($0.done)/\($0.total)" : "正在读取文件…" } ?? "")
        .font(.subheadline).monospacedDigit()
      Button("取消导入", role: .cancel) { task?.cancel() }
    }
    .padding(20)
    .frame(width: 260)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private func start(_ url: URL) {
    guard let kit = env.kit, task == nil else { return }
    progress = (0, 0)
    task = Task {
      let scoped = url.startAccessingSecurityScopedResource()
      defer {
        if scoped { url.stopAccessingSecurityScopedResource() }
        task = nil
        progress = nil
      }
      do throws(VersoError) {
        let r = try await kit.opml.importFile(url)
        VersoLog.info("app", "导入 OPML：\(r.feeds) 个订阅、\(r.folders) 个文件夹、跳过 \(r.skipped)")
        alert = ("导入完成", FeedsMapper.importSummary(r))
      } catch where error.code == .cancelled {
        onMessage("已取消导入，已导入的 \(progress?.done ?? 0) 个订阅保留")
      } catch {
        VersoLog.error("app", "导入 OPML 失败：\(error.message) \(error.detail ?? "")")
        alert = ("导入失败", error.message)
      }
    }
  }
}

/// 导出用的文件（fileExporter 需要 FileDocument）
nonisolated struct OPMLDocument: FileDocument {
  static let readableContentTypes: [UTType] = [.opml]
  let xml: String

  init(xml: String) { self.xml = xml }
  init(configuration: ReadConfiguration) throws {
    xml = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(xml.utf8))
  }
}
