// 卡片模式 A（设计方案 §4.3、§4.4、§4.7；N2-01 ~ N2-04）：编辑 / 预览、标题与正文草稿、自动保存、改名撞名、
// 双链跳转与返回栈、悬空链接新建、新建空白卡片、随机重温、卡片内「关联已有摘录」。
//
// 保存规则：正文停顿 500ms 或失焦自动保存（用已存的标题，不会把还没确认的改名带进去）；标题在失焦、回车、⌘S、切到预览时提交，
// 提交时连同当前正文一起存。撞名 / 标题不合规时标题下面提示，正文照常自动保存；离开这张卡片时丢掉没成功的改名。
// 标题可以不填（CardTitle）：标题是自动的（按上次存的正文 isAuto）且这次没动过标题框时，每次存正文都按新正文重新派生标题；
// 清空标题后提交 = 按正文派生，之后又跟着正文走。派生的标题撞名时加「 2」「 3」……（withUniqueTitle，与「未命名卡片 N」共用）。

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
    /// 正文末尾（新建、升级为卡片、悬空链接新建、切到编辑）
    case bodyEnd
  }

  /// 写库时标题怎么定：在轮到写库的那一刻才算（persistCard）
  enum TitlePlan: Equatable {
    /// 就用这个标题（用户填的、已确认的）
    case fixed(String)
    /// 跟着正文走：库里的标题按库里的正文是自动的（CardTitle.isAuto）就按新正文重新派生，否则标题不动
    case follow
    /// 按新正文派生（用户把标题清空了）
    case derive
  }

  struct PendingFocus: Equatable {
    let cardId: Int64
    let target: FocusTarget
  }

  static let cardModeKey = "verso.notes.cardMode"

  /// 打开已有卡片时的模式：上次手动切换的那个，没切过是预览
  var preferredCardMode: CardMode {
    defaults.string(forKey: Self.cardModeKey).flatMap(CardMode.init(rawValue:)) ?? .preview
  }

  /// 正在编辑当前这张卡片（⌘S 可用）；连读页开着时编辑器看不见，不算
  var isEditingCard: Bool { segment == .cards && chain == nil && cardMode == .edit && editingCardId != nil && editingCardId == selectedId }

  /// 卡片分段打开着一张卡片（⌘E 可用）
  var hasOpenCard: Bool { segment == .cards && chain == nil && cardDetail != nil && cardDetail?.id == selectedId }

  // MARK: - 打开

  /// 切到卡片分段打开这张卡片。editing：新建 / 升级为卡片直接进编辑态；否则按上次的偏好。keepHistory：双链、反链、返回时保留返回栈
  func showCard(_ id: Int64, editing: Bool = false, focus: FocusTarget? = nil, keepHistory: Bool = false) async {
    if !keepHistory { backStack = [] }
    exitChain()
    if selectedId != id || segment != .cards { leaveCard() }
    cardMode = editing ? .edit : preferredCardMode
    pendingFocus = focus.map { PendingFocus(cardId: id, target: $0) }
    await selectCard(id)
    guard !Task.isCancelled else { return }
    if cardMode == .edit {
      await loadCardRefs()
      await loadTagPool()
    }
  }

  /// 视图接住焦点请求（只给一次）
  func takeFocus(for cardId: Int64) -> FocusTarget? {
    guard let f = pendingFocus, f.cardId == cardId else { return nil }
    pendingFocus = nil
    return f.target
  }

  /// 预览里点双链 / 卡片里点反链：当前这张进返回栈。目标已经删了（预览还没刷新）：提示并重读当前卡片，链接变成悬空
  func followLink(to id: Int64) async {
    guard await cardExists(id) else {
      guard !Task.isCancelled else { return }
      app?.show("这张卡片已经删除了")
      await loadCardDetail()
      return
    }
    guard !Task.isCancelled else { return }
    if segment == .cards, let current = selectedId, current != id { backStack.append(current) }
    await showCard(id, keepHistory: true)
  }

  /// 问库（列表可能还没刷新，不能只看 cards）
  private func cardExists(_ id: Int64) async -> Bool {
    guard let service = noteService else { return cards.contains { $0.id == id } }
    return (try? await service.card(id)) != nil
  }

  /// 返回上一张（跳过已经删掉的、和当前这张相同的：A → B → A 后删掉 B 时不原地空转）
  func goBack() async {
    while let id = backStack.popLast() {
      if id == selectedId, segment == .cards { continue }
      if await cardExists(id) {
        await showCard(id, keepHistory: true)
        return
      }
    }
  }

  /// 预览里的链接：verso-card://id 跳过去，verso-card-new:标题 以这个标题新建卡片，verso-tag:标签 按标签筛选。返回是否认得这个链接
  @discardableResult
  func openCardLink(_ url: URL) -> Bool {
    if let tag = CardTagSyntax.name(of: url) {
      cardLinkTask?.cancel()
      cardLinkTask = Task {
        guard !Task.isCancelled else { return }
        await filterByTag(tag)
      }
      return true
    }
    switch CardLinkSyntax.target(of: url) {
    case .card(let id):
      cardLinkTask?.cancel()
      cardLinkTask = Task {
        guard !Task.isCancelled else { return }
        await followLink(to: id)
      }
    case .newCard(let title):
      cardLinkTask?.cancel()
      cardLinkTask = Task {
        guard !Task.isCancelled else { return }
        await createLinkedCard(titled: title)
      }
    case nil: return false
    }
    return true
  }

  /// 点悬空的 [[T]]：以 T 为标题新建卡片，进编辑态（当前这张进返回栈）；已经有了（别处刚建）就直接打开
  func createLinkedCard(titled title: String) async {
    guard let service = noteService else { return }
    do throws(VersoError) {
      await flushCardEdits()
      guard !Task.isCancelled else { return }
      let card = try await service.createCard(title: title, body: "", excerptId: nil)
      guard !Task.isCancelled else { return }
      if segment == .cards, let current = selectedId { backStack.append(current) }
      await showCard(card.id, editing: true, focus: .bodyEnd, keepHistory: true)
    } catch {
      guard !Task.isCancelled else { return }
      if error.code == .duplicate, let id = try? await service.cardId(titled: title) {
        await followLink(to: id)
      } else {
        app?.show(error.message)
      }
    }
  }

  // MARK: - 新建、随机重温（N2-04）

  /// 新建空白卡片（中栏「+」、⇧⌘N、卡片列表为空时的按钮）：标题「未命名卡片」（撞名加序号，之后跟着正文走），进编辑态、光标在正文
  func newCard() async {
    guard let service = noteService else { return }
    await flushCardEdits()
    do throws(VersoError) {
      let card = try await Self.withUniqueTitle(CardTitle.untitled) { t throws(VersoError) in
        try await service.createCard(title: t, body: "", excerptId: nil)
      }
      await showCard(card.id, editing: true, focus: .bodyEnd)
    } catch {
      app?.show(error.message)
    }
  }

  /// 标题要唯一：base 撞名（不区分大小写；改名时服务不和这张自己比）时依次试「base 2」「base 3」……
  /// 新建空白卡片的「未命名卡片 N」、没填标题时派生的标题、跟着正文走的标题都用它
  static func withUniqueTitle<T>(_ base: String, _ attempt: (String) async throws(VersoError) -> T) async throws(VersoError) -> T {
    var n = 1
    while true {
      do throws(VersoError) {
        return try await attempt(CardTitle.numbered(base, n))
      } catch {
        guard error.code == .duplicate, n < 500 else { throw error }
        n += 1
      }
    }
  }

  /// 升级为卡片（§4.7 四个入口）：填了标题就用它（撞名照常抛 DUPLICATE，面板提示「已有同名卡片」）；
  /// 没填就按正文派生，正文也空就是「未命名卡片」，撞名加序号
  static func withCardTitle<T>(_ typed: String, body: String, _ attempt: (String) async throws(VersoError) -> T) async throws(VersoError) -> T {
    let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.isEmpty { return try await attempt(t) }
    return try await withUniqueTitle(CardTitle.base(forBody: body), attempt)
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

  /// 手动切换会记成偏好（切换成功才记）。切到预览前先提交标题（撞名就留在编辑态，标题下面有提示）、存掉正文，
  /// 再重读详情让双链按最新正文解析；这期间换了卡片就不再切（不把新卡片切成预览）
  func setCardMode(_ mode: CardMode) async {
    guard mode != cardMode, let id = editingCardId else { return }
    if mode == .preview {
      if titleIsDirty {
        await commitTitle()
        if titleProblem != nil { return }
      }
      await cardSaver.flush()
      guard editingCardId == id, segment == .cards, cardMode != .preview else { return }
      defaults.set(mode.rawValue, forKey: Self.cardModeKey)
      cardMode = .preview
      await loadCardDetail()
    } else {
      defaults.set(mode.rawValue, forKey: Self.cardModeKey)
      cardMode = .edit
      pendingFocus = PendingFocus(cardId: id, target: .bodyEnd)
      await loadCardRefs()
      await loadTagPool()
    }
  }

  // MARK: - 草稿与保存

  private var trimmedTitleDraft: String { titleDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
  var titleIsDirty: Bool { trimmedTitleDraft != savedTitle }
  /// 正文是空的、也没在标题框里打过字
  var isBlankCardDraft: Bool { bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !titleTouched }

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
      titleTouched = false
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
    titleTouched = true
    titleProblem = nil
    // 有没提交的改名：不再显示「已自动保存」
    if titleIsDirty { cardSaved = false }
  }

  /// 正文改了：停顿 500ms 自动保存；删回已保存的内容就丢掉排队的保存
  func bodyEdited(_ text: String) {
    guard let id = editingCardId, text != bodyDraft else { return }
    bodyDraft = text
    if text == savedBody { return cardSaver.cancel() }
    cardSaved = false
    scheduleBodySave(id, text)
  }

  func scheduleBodySave(_ id: Int64, _ body: String) {
    let plan = bodyTitlePlan(id)
    cardSaver.schedule { [weak self] in
      guard let self else { return }
      if let error = await self.persistCard(id, body: body, title: plan) { self.app?.show(error.message) }
    }
  }

  /// 存正文时的标题，在真正写库那一刻才定（前面排着的改名先写完；中途提交过改名就用新标题，不会把它改回去）：
  /// 这次动过标题框就用已确认的标题，否则跟着正文走。那时已经离开这张卡片了就按现在的判断
  func bodyTitlePlan(_ id: Int64) -> () -> TitlePlan {
    let fallback: TitlePlan = titleTouched ? .fixed(savedTitle) : .follow
    return { [weak self] in
      guard let self, self.editingCardId == id else { return fallback }
      return self.titleTouched ? .fixed(self.savedTitle) : .follow
    }
  }

  /// 正文失焦：立即存
  func bodyBlurred() {
    cardSaver.flushSoon()
  }

  /// 提交标题（失焦、回车、⌘S、切到预览）：连同当前正文一起存；撞名或不合规时在标题下面提示。
  /// 同一个标题正在提交（回车提交后焦点移走又触发一次）时不再存一遍，等那次的结果
  func commitTitle() async {
    guard let id = editingCardId else { return }
    let t = trimmedTitleDraft
    guard t != savedTitle else {
      if titleDraft != savedTitle { titleDraft = savedTitle }
      titleProblem = nil
      return
    }
    if let c = titleCommit, c.cardId == id, c.title == t { return await c.task.value }
    let task = Task { await self.performTitleCommit(id, t) }
    titleCommit = (id, t, task)
    await task.value
    if titleCommit?.task == task { titleCommit = nil }
  }

  /// t 为空（用户清空了标题）：按正文派生，成功后标题又跟着正文走
  private func performTitleCommit(_ id: Int64, _ t: String) async {
    cardSaver.cancel()
    let body = bodyDraft
    if let error = await persistCard(id, plan: t.isEmpty ? .derive : .fixed(t), body: body) {
      // 等结果期间已经换了卡片：提示不挂到别的卡片上
      guard editingCardId == id else { return }
      titleProblem = error.code == .duplicate ? .duplicate(t) : .invalid(error.message)
      // 整次保存没成功：正文的改动照常自动保存
      if bodyDraft != savedBody { scheduleBodySave(id, bodyDraft) }
      return
    }
    if editingCardId == id {
      titleProblem = nil
      if t.isEmpty, trimmedTitleDraft.isEmpty {
        titleDraft = savedTitle
        titleTouched = false
      }
    }
    await reload()
  }

  /// ⌘S：立即保存（标题改了就连同提交）
  func saveCardNow() async {
    guard let id = editingCardId else { return }
    if titleIsDirty { return await commitTitle() }
    cardSaver.cancel()
    guard bodyDraft != savedBody else { return }
    if let error = await persistCard(id, body: bodyDraft, title: bodyTitlePlan(id)) { app?.show(error.message) }
  }

  /// 存一次；成功后更新「已存」的标题和正文（服务可能改写正文：改名时本卡里的 [[旧标题]] 也会同步）
  func persistCard(_ id: Int64, plan: TitlePlan, body: String) async -> VersoError? {
    await persistCard(id, body: body) { plan }
  }

  /// 所有卡片写入排成一队，一次写完再写下一次：晚到的旧结果不会把「已存」的标题、正文改回去，
  /// 自动保存也不会抢在前面的改名之前用旧标题写库。title 在轮到它写库时才取
  func persistCard(_ id: Int64, body: String, title: @escaping () -> TitlePlan) async -> VersoError? {
    guard noteService != nil else { return nil }
    cardSavesInFlight += 1
    defer { cardSavesInFlight -= 1 }
    let prev = cardWriteTail
    let write = Task { () -> VersoError? in
      await prev?.value
      return await self.writeCard(id, title: title(), body: body)
    }
    cardWriteTail = Task { _ = await write.value }
    return await write.value
  }

  private func writeCard(_ id: Int64, title plan: TitlePlan, body: String) async -> VersoError? {
    guard let service = noteService else { return nil }
    let card: Card
    do throws(VersoError) { card = try await Self.save(id, plan: plan, body: body, in: service) } catch { return error }
    cardSaveGen += 1
    guard editingCardId == id else { return nil }
    if bodyDraft == body { bodyDraft = card.body }
    // 没动过标题框：标题框跟着库里的标题（跟着正文改了名）
    if !titleTouched || trimmedTitleDraft == card.title { titleDraft = card.title }
    savedTitle = card.title
    savedBody = card.body
    cardSaved = true
    if cardDetail?.id == id { cardDetail?.card = card }
    return nil
  }

  /// 按计划定标题后存。跟着正文走时看库里这张卡片现在的标题和正文（上一次存的），不看界面状态：离开后才写的保存也一样判断
  private static func save(_ id: Int64, plan: TitlePlan, body: String, in service: any NoteService) async throws(VersoError) -> Card {
    var plan = plan
    if plan == .follow {
      let stored = try await service.card(id).card
      plan = CardTitle.isAuto(stored.title, body: stored.body) ? .derive : .fixed(stored.title)
    }
    if case .fixed(let title) = plan { return try await service.saveCard(id, title: title, body: body) }
    return try await withUniqueTitle(CardTitle.base(forBody: body)) { t throws(VersoError) in
      try await service.saveCard(id, title: t, body: body)
    }
  }

  /// 存掉已改的标题和排队的正文（离开笔记页、新建卡片、导出前），不换卡片。标题和正文都改了时合成一次保存
  func flushCardEdits() async {
    if editingCardId != nil, titleIsDirty, titleProblem == nil { await commitTitle() }
    await cardSaver.flush()
  }

  /// 离开这张卡片（换卡片、换分段）：没存的正文照存；改了的标题连同正文一次提交（改名没成功时正文仍用原标题存），
  /// 之前就没成功的改名（撞名、不合规）丢掉。排队的保存当场从共用的 cardSaver 里取走，下一张卡片的编辑不会顶掉它。
  /// 读下一张卡片前先等这里写完（loadCardDetail）：改名会同步改写别的卡片里的 [[旧标题]]
  func leaveCard() {
    let origin = upgradeOrigin
    upgradeOrigin = nil
    guard let id = editingCardId else { return }
    // 升级来的空卡、什么都没写：撤掉这次升级（删卡片、想法放回摘录），不留空卡片。
    // 带着想法升级来的卡片不算：清空正文是要重写，不是不要这张卡
    if let origin, origin.cardId == id, origin.startedBlank, isBlankCardDraft {
      dropCardEdits()
      if pendingFocus?.cardId == id { pendingFocus = nil }
      discardBlankUpgrade(origin)
      return
    }
    let title = trimmedTitleDraft
    let renamed = titleIsDirty && titleProblem == nil ? title : nil
    let body = bodyDraft
    let bodyPlan = bodyTitlePlan(id)()
    let bodyDirty = cardSaver.hasPending || body != savedBody
    cardSaver.cancel()
    editingCardId = nil
    titleProblem = nil
    titleTouched = false
    // 只作废给这张卡片的焦点请求（要打开的那张的请求可能已经排上了）
    if pendingFocus?.cardId == id { pendingFocus = nil }
    guard renamed != nil || bodyDirty else { return }
    leavingSaves += 1
    let prev = leavingTask
    leavingTask = Task {
      defer { leavingSaves -= 1 }
      await prev?.value
      if let renamed {
        // 清空了标题：按正文派生
        guard let error = await persistCard(id, plan: renamed.isEmpty ? .derive : .fixed(renamed), body: body) else { return }
        app?.show("标题没有改成「\(renamed)」：\(error.message)")
        guard bodyDirty else { return }
      }
      if let error = await persistCard(id, plan: bodyPlan, body: body) { app?.show(error.message) }
    }
  }

  /// 卡片已删掉：不再编辑它（删除失败时不调用，编辑和保存照常）
  func dropCardEdits() {
    cardSaver.cancel()
    editingCardId = nil
    titleProblem = nil
    titleTouched = false
  }

  // MARK: - [[ 补全、关联已有摘录

  func loadCardRefs() async {
    guard let service = noteService, let all = try? await service.cards() else { return }
    cardRefs = all.map { CardRef(id: $0.id, title: $0.title) }
  }

  func linkSuggestions(_ query: String) -> [CardRef] {
    CardLinkSyntax.suggestions(query, in: cardRefs, excluding: editingCardId)
  }

  /// 已有同名卡片（含这张本身、不只看前 6 个候选）：补全不给「新建卡片并链接」
  func linkTitleExists(_ query: String) -> Bool {
    CardLinkSyntax.hasExactTitle(query, in: cardRefs)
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

  /// 把选中的摘录挂进当前卡片（与「关联卡片」同一套：Toast 可撤销）
  func linkExcerptToCurrentCard(_ e: Excerpt) async {
    guard let d = cardDetail else { return }
    await link(e, to: CardRef(id: d.id, title: d.card.title))
  }

  /// 卡片页顶栏「关联卡片」：搜其他卡片，排除当前卡片和已关联的卡片
  func searchCardsToLink(_ q: String) async -> [CardSummary] {
    guard let d = cardDetail else { return [] }
    let excluded = Set([d.id] + d.links.map(\.id))
    return await searchCards(q).filter { !excluded.contains($0.id) }
  }

  /// 卡片页顶栏「关联卡片」：建立独立于正文的手动关联，不改动正文内容
  func linkCurrentCard(to targetId: Int64, title: String) async {
    guard let service = noteService, let id = cardDetail?.id else { return }
    do throws(VersoError) {
      try await service.linkCards(from: id, to: targetId)
      await loadCardDetail()
      await reload()
      app?.show("已关联「\(title)」")
    } catch {
      app?.show(error.message)
    }
  }

  /// 卡片页顶栏「关联卡片」里「新建并关联」：建一张空卡并建立手动关联
  func createAndLinkCurrentCard(titled title: String) async {
    guard let service = noteService, let id = cardDetail?.id else { return }
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    do throws(VersoError) {
      let targetId: Int64
      let resolvedTitle: String
      if let existing = try await service.cardId(titled: t) {
        targetId = existing
        resolvedTitle = t
      } else {
        let created = try await service.createCard(title: t, body: "", excerptId: nil)
        cardRefs.append(CardRef(id: created.id, title: created.title))
        targetId = created.id
        resolvedTitle = created.title
      }
      try await service.linkCards(from: id, to: targetId)
      await loadCardDetail()
      await reload()
      app?.show("已关联「\(resolvedTitle)」")
    } catch {
      app?.show(error.message)
    }
  }

  /// 卡片页「已关联卡片」胶囊点 ×：解除手动关联
  func unlinkCurrentCard(from target: CardRef) async {
    guard let service = noteService, let id = cardDetail?.id else { return }
    do throws(VersoError) {
      try await service.unlinkCards(from: id, to: target.id)
      await loadCardDetail()
      await reload()
      app?.show("已解除与「\(target.title)」的关联")
    } catch {
      app?.show(error.message)
    }
  }
}
