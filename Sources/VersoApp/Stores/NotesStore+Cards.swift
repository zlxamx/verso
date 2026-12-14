// 卡片模式 A（设计方案 §4.3、§4.4、§4.7；N2-01 ~ N2-04）：编辑 / 预览、标题与正文草稿、自动保存、改名撞名、
// 双链跳转与返回栈、悬空链接新建、新建空白卡片、随机重温、卡片内「关联已有摘录」。
//
// 保存规则：正文停顿 500ms 或失焦自动保存（用已存的标题，不会把还没确认的改名带进去）；标题在失焦、回车、⌘S、切到预览时提交，
// 提交时连同当前正文一起存。撞名 / 标题不合规时标题下面提示，正文照常自动保存；离开这张卡片时丢掉没成功的改名。

import Foundation
import VersoModels

extension NotesStore {
  enum CardMode: String { case edit, preview }

  enum TitleProblem: Equatable {
    /// 已有同名卡片（带上撞到的标题，「打开它」用）
    case duplicate(String)
    case invalid(String)
  }

  enum FocusTarget: Equatable {
    /// 标题全选（新建的空白卡片：直接打字就替换默认标题）
    case titleAll
    /// 正文末尾（写成卡片、悬空链接新建、切到编辑）
    case bodyEnd
  }

  struct PendingFocus: Equatable {
    let cardId: Int64
    let target: FocusTarget
  }

  /// 新建空白卡片的默认标题：「未命名卡片」，撞名时依次加 2、3……（标题要唯一且非空）
  static let untitledTitle = "未命名卡片"
  static let cardModeKey = "verso.notes.cardMode"

  /// 打开已有卡片时的模式：上次手动切换的那个，没切过是预览
  var preferredCardMode: CardMode {
    defaults.string(forKey: Self.cardModeKey).flatMap(CardMode.init(rawValue:)) ?? .preview
  }

  /// 正在编辑当前这张卡片（⌘S 可用）
  var isEditingCard: Bool { segment == .cards && cardMode == .edit && editingCardId != nil && editingCardId == selectedId }

  /// 卡片分段打开着一张卡片（⌘E 可用）
  var hasOpenCard: Bool { segment == .cards && cardDetail != nil && cardDetail?.id == selectedId }

  // MARK: - 打开

  /// 切到卡片分段打开这张卡片。editing：新建 / 写成卡片直接进编辑态；否则按上次的偏好。keepHistory：双链、反链、返回时保留返回栈
  func showCard(_ id: Int64, editing: Bool = false, focus: FocusTarget? = nil, keepHistory: Bool = false) async {
    if !keepHistory { backStack = [] }
    if selectedId != id || segment != .cards { leaveCard() }
    cardMode = editing ? .edit : preferredCardMode
    pendingFocus = focus.map { PendingFocus(cardId: id, target: $0) }
    await selectCard(id)
    if cardMode == .edit { await loadCardRefs() }
  }

  /// 视图接住焦点请求（只给一次）
  func takeFocus(for cardId: Int64) -> FocusTarget? {
    guard let f = pendingFocus, f.cardId == cardId else { return nil }
    pendingFocus = nil
    return f.target
  }

  /// 预览里点双链 / 卡片里点反链：当前这张进返回栈
  func followLink(to id: Int64) async {
    if segment == .cards, let current = selectedId, current != id { backStack.append(current) }
    await showCard(id, keepHistory: true)
  }

  /// 返回上一张（跳过已经删掉的）
  func goBack() async {
    while let id = backStack.popLast() {
      var exists = cards.contains { $0.id == id }
      if !exists, let service = noteService { exists = (try? await service.card(id)) != nil }
      if exists {
        await showCard(id, keepHistory: true)
        return
      }
    }
  }

  /// 预览里的链接：verso-card://id 跳过去，verso-card-new:标题 以这个标题新建卡片。返回是否认得这个链接
  @discardableResult
  func openCardLink(_ url: URL) -> Bool {
    switch CardLinkSyntax.target(of: url) {
    case .card(let id): Task { await followLink(to: id) }
    case .newCard(let title): Task { await createLinkedCard(titled: title) }
    case nil: return false
    }
    return true
  }

  /// 点悬空的 [[T]]：以 T 为标题新建卡片，进编辑态（当前这张进返回栈）；已经有了（别处刚建）就直接打开
  func createLinkedCard(titled title: String) async {
    guard let service = noteService else { return }
    do throws(VersoError) {
      await flushCardEdits()
      let card = try await service.createCard(title: title, body: "", excerptId: nil)
      if segment == .cards, let current = selectedId { backStack.append(current) }
      await showCard(card.id, editing: true, focus: .bodyEnd, keepHistory: true)
    } catch {
      if error.code == .duplicate, let id = try? await service.cardId(titled: title) {
        await followLink(to: id)
      } else {
        app?.show(error.message)
      }
    }
  }

  // MARK: - 新建、随机重温（N2-04）

  /// 新建空白卡片（中栏「+」、⇧⌘N、卡片列表为空时的按钮）：默认标题「未命名卡片」（撞名加序号），进编辑态、标题全选
  func newCard() async {
    guard let service = noteService else { return }
    await flushCardEdits()
    for n in 1...500 {
      let title = n == 1 ? Self.untitledTitle : "\(Self.untitledTitle) \(n)"
      do throws(VersoError) {
        let card = try await service.createCard(title: title, body: "", excerptId: nil)
        await showCard(card.id, editing: true, focus: .titleAll)
        return
      } catch {
        guard error.code == .duplicate else {
          app?.show(error.message)
          return
        }
      }
    }
  }

  /// 随机重温：随机打开一张（不是当前这张）
  func randomCard() async {
    guard let service = noteService else { return }
    let current = segment == .cards ? selectedId : nil
    let id: Int64?
    do throws(VersoError) {
      id = try await service.randomCardId(excluding: current)
    } catch {
      app?.show(error.message)
      return
    }
    guard let id else {
      app?.show(current == nil ? "还没有卡片" : "只有这一张卡片")
      return
    }
    await showCard(id)
  }

  // MARK: - 编辑 / 预览（⌘E）

  func toggleCardMode() async {
    await setCardMode(cardMode == .edit ? .preview : .edit)
  }

  /// 手动切换会记成偏好。切到预览前先提交标题（撞名就留在编辑态，标题下面有提示）、存掉正文，再重读详情让双链按最新正文解析
  func setCardMode(_ mode: CardMode) async {
    guard mode != cardMode, let id = editingCardId else { return }
    defaults.set(mode.rawValue, forKey: Self.cardModeKey)
    if mode == .preview {
      if titleIsDirty {
        await commitTitle()
        if titleProblem != nil { return }
      }
      await cardSaver.flush()
      cardMode = .preview
      await loadCardDetail()
    } else {
      cardMode = .edit
      pendingFocus = PendingFocus(cardId: id, target: .bodyEnd)
      await loadCardRefs()
    }
  }

  // MARK: - 草稿与保存

  private var trimmedTitleDraft: String { titleDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
  var titleIsDirty: Bool { trimmedTitleDraft != savedTitle }

  /// 详情读回来以后：换了卡片就载入它的标题和正文；同一张且没有待存的改动时，跟着库里的刷新（别的卡改名会同步改写本卡正文）
  func syncCardDraft(fresh: Bool) {
    guard let d = cardDetail else { return }
    if editingCardId != d.id {
      leaveCard()
      editingCardId = d.id
      titleDraft = d.card.title
      bodyDraft = d.card.body
      savedTitle = d.card.title
      savedBody = d.card.body
      titleProblem = nil
      cardSaved = false
      return
    }
    guard fresh, !cardSaver.hasPending, cardSavesInFlight == 0 else { return }
    if bodyDraft == savedBody { bodyDraft = d.card.body }
    if titleDraft == savedTitle { titleDraft = d.card.title }
    savedTitle = d.card.title
    savedBody = d.card.body
  }

  func titleEdited(_ text: String) {
    guard text != titleDraft else { return }
    titleDraft = text
    titleProblem = nil
  }

  /// 正文改了：停顿 500ms 自动保存；删回已保存的内容就丢掉排队的保存
  func bodyEdited(_ text: String) {
    guard let id = editingCardId, text != bodyDraft else { return }
    bodyDraft = text
    if text == savedBody { return cardSaver.cancel() }
    scheduleBodySave(id, text)
  }

  private func scheduleBodySave(_ id: Int64, _ body: String) {
    let fallbackTitle = savedTitle
    cardSaver.schedule { [weak self] in
      guard let self else { return }
      // 用存的那一刻已确认的标题（中途提交过改名就用新标题，不会把它改回去）
      let title = self.editingCardId == id ? self.savedTitle : fallbackTitle
      if let error = await self.persistCard(id, title: title, body: body) { self.app?.show(error.message) }
    }
  }

  /// 正文失焦：立即存
  func bodyBlurred() {
    cardSaver.flushSoon()
  }

  /// 提交标题（失焦、回车、⌘S、切到预览）：连同当前正文一起存；撞名或不合规时在标题下面提示
  func commitTitle() async {
    guard let id = editingCardId else { return }
    let t = trimmedTitleDraft
    guard t != savedTitle else {
      if titleDraft != savedTitle { titleDraft = savedTitle }
      titleProblem = nil
      return
    }
    cardSaver.cancel()
    let body = bodyDraft
    if let error = await persistCard(id, title: t, body: body) {
      titleProblem = error.code == .duplicate ? .duplicate(t) : .invalid(error.message)
      // 整次保存没成功：正文的改动照常自动保存
      if editingCardId == id, bodyDraft != savedBody { scheduleBodySave(id, bodyDraft) }
      return
    }
    titleProblem = nil
    await reload()
  }

  /// ⌘S：立即保存（标题改了就连同提交）
  func saveCardNow() async {
    guard let id = editingCardId else { return }
    if titleIsDirty { return await commitTitle() }
    cardSaver.cancel()
    guard bodyDraft != savedBody else { return }
    if let error = await persistCard(id, title: savedTitle, body: bodyDraft) { app?.show(error.message) }
  }

  /// 存一次；成功后更新「已存」的标题和正文（服务可能改写正文：改名时本卡里的 [[旧标题]] 也会同步）
  func persistCard(_ id: Int64, title: String, body: String) async -> VersoError? {
    guard let service = noteService else { return nil }
    cardSavesInFlight += 1
    defer { cardSavesInFlight -= 1 }
    let card: Card
    do throws(VersoError) { card = try await service.saveCard(id, title: title, body: body) } catch { return error }
    cardSaveGen += 1
    guard editingCardId == id else { return nil }
    if bodyDraft == body { bodyDraft = card.body }
    if trimmedTitleDraft == card.title { titleDraft = card.title }
    savedTitle = card.title
    savedBody = card.body
    cardSaved = true
    if cardDetail?.id == id { cardDetail?.card = card }
    return nil
  }

  /// 存掉排队的正文和已改的标题（离开笔记页、新建卡片前），不换卡片
  func flushCardEdits() async {
    await cardSaver.flush()
    if editingCardId != nil, titleIsDirty, titleProblem == nil { await commitTitle() }
  }

  /// 离开这张卡片（换卡片、换分段）：排队的正文照存；改了的标题试着提交，之前就没成功的（撞名、不合规）丢掉
  func leaveCard() {
    guard let id = editingCardId else { return }
    let title = trimmedTitleDraft
    let renamed = titleIsDirty && titleProblem == nil ? title : nil
    let body = bodyDraft
    editingCardId = nil
    titleProblem = nil
    // 只作废给这张卡片的焦点请求（要打开的那张的请求可能已经排上了）
    if pendingFocus?.cardId == id { pendingFocus = nil }
    leavingSaves += 1
    Task {
      defer { leavingSaves -= 1 }
      await cardSaver.flush()
      guard let renamed else { return }
      if let error = await persistCard(id, title: renamed, body: body) { app?.show("标题没有改成「\(renamed)」：\(error.message)") }
    }
  }

  /// 要删的卡片：排队的保存作废
  func dropCardEdits() {
    cardSaver.cancel()
    editingCardId = nil
    titleProblem = nil
  }

  // MARK: - [[ 补全、关联已有摘录

  func loadCardRefs() async {
    guard let service = noteService, let all = try? await service.cards() else { return }
    cardRefs = all.map { CardRef(id: $0.id, title: $0.title) }
  }

  func linkSuggestions(_ query: String) -> [CardRef] {
    CardLinkSyntax.suggestions(query, in: cardRefs, excluding: editingCardId)
  }

  /// 补全里的「+ 以「词」新建卡片并链接」：建一张空白卡片（不跳过去），返回它的标题
  func createCardForLink(_ title: String) async -> String? {
    guard let service = noteService else { return nil }
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    do throws(VersoError) {
      let card = try await service.createCard(title: t, body: "", excerptId: nil)
      cardRefs.append(CardRef(id: card.id, title: card.title))
      return card.title
    } catch {
      if error.code == .duplicate { return t }
      app?.show(error.message)
      return nil
    }
  }

  /// 「+ 关联已有摘录」的选择器：搜全部摘录，去掉已经挂在这张卡片下的
  func searchExcerptsForCard(_ q: String) async -> [Excerpt] {
    guard let service = noteService, let cardId = cardDetail?.id, let hits = try? await service.search(.excerpts, q) else { return [] }
    return hits.compactMap { if case .excerpt(let e) = $0, !e.cards.contains(where: { $0.id == cardId }) { e } else { nil } }
  }

  /// 把选中的摘录挂进当前卡片（与「关联卡片」同一套：摘录变已整理，Toast 可撤销）
  func linkExcerptToCurrentCard(_ e: Excerpt) async {
    guard let d = cardDetail else { return }
    await link(e, to: CardRef(id: d.id, title: d.card.title))
  }
}
