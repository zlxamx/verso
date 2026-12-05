// 文件夹选择器，支持选择已有文件夹或原地新建文件夹（初稿出自 Gemini）

import Foundation
import SwiftUI
import VersoModels

struct FolderPicker: View {
  @Binding var selection: Int64?
  let folders: [Folder]
  let folderService: any FolderService
  var disabled: Bool = false

  private enum PickerChoice: Hashable {
    case none
    case folder(Int64)
    case createNew
  }

  @FocusState private var isNameFocused: Bool

  @State private var extraFolders: [Folder] = []
  @State private var isCreating = false
  @State private var previousSelection: Int64?
  @State private var draftName = ""
  @State private var isSubmitting = false
  @State private var createError: String?

  init(
    selection: Binding<Int64?>,
    folders: [Folder],
    folderService: any FolderService,
    disabled: Bool = false
  ) {
    self._selection = selection
    self.folders = folders
    self.folderService = folderService
    self.disabled = disabled
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      menuPicker
      if isCreating {
        inlineCreatorSection
      }
    }
    .onChange(of: disabled) { _, isDisabled in
      if isDisabled && isCreating && !isSubmitting {
        cancelCreating()
      }
    }
  }

  private var allFolders: [Folder] {
    var seen = Set<Int64>()
    var merged: [Folder] = []
    for folder in folders + extraFolders {
      if seen.insert(folder.id).inserted {
        merged.append(folder)
      }
    }
    return merged
  }

  private var pickerBinding: Binding<PickerChoice> {
    Binding(
      get: {
        if isCreating {
          return .createNew
        }
        if let selection {
          return .folder(selection)
        }
        return .none
      },
      set: { newChoice in
        guard !isSubmitting else { return }
        switch newChoice {
        case .none:
          isCreating = false
          draftName = ""
          createError = nil
          selection = nil
        case .folder(let id):
          isCreating = false
          draftName = ""
          createError = nil
          selection = id
        case .createNew:
          previousSelection = selection
          draftName = ""
          createError = nil
          isCreating = true
        }
      }
    )
  }

  private var menuPicker: some View {
    Picker("文件夹", selection: pickerBinding) {
      Text("不放入文件夹")
        .tag(PickerChoice.none)

      if !allFolders.isEmpty {
        Divider()
        ForEach(allFolders) { folder in
          Text(folder.name)
            .tag(PickerChoice.folder(folder.id))
        }
      }

      Divider()
      Text("新建文件夹…")
        .tag(PickerChoice.createNew)
    }
    .pickerStyle(.menu)
    .labelsHidden()
    .frame(maxWidth: .infinity, alignment: .leading)
    .disabled(disabled || isSubmitting)
  }

  private var inlineCreatorSection: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        TextField("输入文件夹名称", text: $draftName)
          .textFieldStyle(.roundedBorder)
          .focused($isNameFocused)
          .disabled(disabled || isSubmitting)
          .onAppear {
            isNameFocused = true
          }
          .onChange(of: draftName) { _, _ in
            if createError != nil {
              createError = nil
            }
          }
          .onSubmit {
            Task { await submitCreate() }
          }

        Button("创建") {
          Task { await submitCreate() }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(disabled || isSubmitting)

        Button("取消") {
          cancelCreating()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(disabled || isSubmitting)
      }

      if let createError {
        Text(createError)
          .font(.caption)
          .foregroundStyle(Color.red)
      }
    }
  }

  private func cancelCreating() {
    guard !isSubmitting else { return }
    isCreating = false
    draftName = ""
    createError = nil
    selection = previousSelection
  }

  private func submitCreate() async {
    guard !isSubmitting, !disabled else { return }
    let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    isSubmitting = true
    createError = nil

    do {
      let created = try await folderService.create(trimmed)
      if !extraFolders.contains(where: { $0.id == created.id }) {
        extraFolders.append(created)
      }
      selection = created.id
      isCreating = false
      draftName = ""
      isSubmitting = false
    } catch {
      createError = error.message
      isSubmitting = false
    }
  }
}
