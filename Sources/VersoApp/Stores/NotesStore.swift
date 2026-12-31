// 笔记页（N1-04，设计方案 §4）：两段「摘录 / 卡片」、只搜当前分段、选中项、处理后的流转与撤销、删除分级。
// 列表在这里预先映射成值类型行（NoteListRows 只接收值）；订阅 NoteService.observe()，任何笔记写入后重读当前列表。
// 卡片的编辑 / 预览、标题与正文草稿、自动保存、返回栈、新建与随机重温在 NotesStore+Cards.swift（N2-01 ~ N2-04）。

import Foundation
import VersoModels

@MainActor
@Observable
final class NotesStore {
  weak var app: AppStore?
  private let service: (any NoteService)?

  // MARK: 列表
  private(set) var segment: NoteSegment = .excerpts
  /// 搜索框文字（改动后防抖重查）
  var query = "" {
    didSet { if query != oldValue { scheduleSearch() } }
  }
  private(set) var totals = NoteTotals(cards: 0, excerpts: 0)
  /// 当前分段的摘录（摘录分段）
  private(set) var excerpts: [Excerpt] = []
  private(set) var excerptRows: [ExcerptRowModel] = []
  /// 摘录列表显示的行：同一本书的摘录合成一行（NotesStore+Books.swift）；没有书摘录时就是 excerptRows
  private(set) var listItems: [NoteListItem] = []
  /// 有书的摘录才出现「全部 / 文章 / 书」
  private(set) var hasBookExcerpts = false
  private(set) var sourceFilter: NoteSourceFilter = .all
  /// 当前分段的卡片（卡片分段）
  private(set) var cards: [CardSummary] = []
  private(set) var cardRows: [CardRowModel] = []
  private(set) var loadedOnce = false
  private(set) var error: String?
  /// 最近一次查询用的搜索词（空状态「没有找到「…」」用，避免打字过程中文案闪动）
  private(set) var searchedQuery = ""

  // MARK: 选中
  /// 摘录分段里是摘录 id，卡片分段里是卡片 id
  private(set) var selectedId: Int64?
  /// 列表里停着的那本书（键盘移动到它，或刚从它的笔记回来）；与 selectedId 不同时有
  private(set) var focusedBook: String?
  /// 选中项在列表里的位置：它从列表里消失（删除）后，选同一位置上的那条（= 下一条，没有就上一条）
  @ObservationIgnored private var selectedIndex = 0
  /// 撤销后要选回的那条：等它真的出现在列表里（之前开始的重读可能还是旧数据）
  @ObservationIgnored private var wantedId: Int64?
  /// 卡片分段里选中卡片的详情
  var cardDetail: CardDetail?
  @ObservationIgnored var detailSeq = 0

  // MARK: 一本书的笔记（逻辑在 NotesStore+Books.swift）
  /// 打开着的一本书：这时 excerpts 是它的摘录，按章排好
  private(set) var openedBook: OpenedBook?
  @ObservationIgnored private(set) var listReturn = NotesListReturn()
  /// 书架上的书，按 uid（封面、进度）
  @ObservationIgnored private var library: [String: Book] = [:]
  /// 取书架和目录（AppStore 接上；测试不接时只有摘录里的快照）
  @ObservationIgnored var bookService: (any BookService)?
  /// 正看着的章（左栏标出）
  var activeChapter: Int?
  var bookScroll: BookScrollRequest?
  @ObservationIgnored var bookScrollSeq = 0
  @ObservationIgnored var bookJumpedAt = ContinuousClock.now
  /// 请列表滚到这一行（键盘移动、从书里回来）
  var listScroll: NoteListItem.ID?
  /// 列表的行读出来以后才滚得过去：之前是 nil，读出来时变成 listScroll
  var readyListScroll: NoteListItem.ID? { listItems.isEmpty ? nil : listScroll }
  var readyBookScroll: BookScrollRequest? { openedBook?.items.isEmpty == false ? bookScroll : nil }
  /// 请「我的想法」接过键盘焦点
  var focusThought = false

  // MARK: 卡片编辑（N2-01 ~ N2-04，逻辑在 NotesStore+Cards.swift）
  var cardMode: CardMode = .preview
  /// 「上次的偏好」存在这里（测试传独立的 UserDefaults）
  @ObservationIgnored let defaults: UserDefaults
  /// 笔记页摘录的语言显示偏好（有译文时生效：对照 / 译文 / 原文）
  private(set) var excerptLanguage: ExcerptLanguageMode = .bilingual
  static let excerptLanguageKey = "verso.notes.excerptLanguage"
  /// 标题、正文草稿属于哪张卡片
  var editingCardId: Int64?
  var titleDraft = ""
  var bodyDraft = ""
  /// 最近一次存进库的标题、正文
  var savedTitle = ""
  var savedBody = ""
  /// 改名没成功的原因（撞名 / 标题不合规），显示在标题下面
  var titleProblem: TitleProblem?
  /// 这次打开后在标题框里打过字：标题固定下来，存正文时不再跟着正文改（清空标题提交后复位）
  @ObservationIgnored var titleTouched = false
  /// 这张卡片在这次打开期间自动保存过（顶部小字「已自动保存」）
  var cardSaved = false
  @ObservationIgnored let cardSaver = Debouncer()
  @ObservationIgnored var cardSavesInFlight = 0
  /// 每存完一次 +1：存之前开始读的详情回来时不拿它覆盖草稿
  @ObservationIgnored var cardSaveGen = 0
  /// 离开卡片时发出、还没写完的保存数（退出前要等它们写完）
  @ObservationIgnored var leavingSaves = 0
  /// 最后一次离开卡片时发出的保存（多次离开串成一条链）：读下一张卡片前先等它
  @ObservationIgnored var leavingTask: Task<Void, Never>?
  /// 卡片写入队列的队尾（persistCard 按顺序一次写一个）
  @ObservationIgnored var cardWriteTail: Task<Void, Never>?
  /// 正在提交的改名（同一标题重复提交时等它）
  @ObservationIgnored var titleCommit: (cardId: Int64, title: String, task: Task<Void, Never>)?
  /// 点双链、反链跳过来之前的卡片（返回按钮只在这里不空时出现）
  var backStack: [Int64] = []
  /// 刚从摘录升级来、还停在上面的卡片：顶栏「← 回到摘录」；什么都没写就离开时撤掉（离开这张卡片时清掉）
  var upgradeOrigin: UpgradeOrigin?
  /// 正在升级（建卡、打开）：按钮置灰，连点只建一张
  private(set) var upgrading = false
  /// 当前 Toast 的撤销属于哪次升级（空卡撤销只清自己那次的）
  @ObservationIgnored private var upgradeUndoCardId: Int64?
  /// 已经撤掉的升级（撤销和空卡撤销撞在一起时不重复删）
  @ObservationIgnored private var revertedUpgrades: Set<Int64> = []
  /// 等视图接住的焦点请求（新建卡片进标题、升级为卡片进正文末尾）
  var pendingFocus: PendingFocus?
  /// [[ 补全用的全部卡片标题，补全弹出时读一次
  var cardRefs: [CardRef] = []
  /// # 补全用的全库标签（不含正在编辑的这张），补全弹出、进编辑态时读一次（N6-01，NotesStore+Tags.swift）
  var tagPool: [CardTagSyntax.Usage] = []
  /// 全部卡片的标签，按正文缓存（补全每次弹出都要全库的标签）
  @ObservationIgnored let tagIndex = CardTagIndex()
  /// # 标签池加载序号：并发乱序返回时丢弃旧快照，不回滚 tagIndex 也不覆盖 tagPool
  @ObservationIgnored var tagPoolSeq = 0
  /// 预览里点击双链 / 标签启动的导航任务：连点时取消上一次，避免旧任务覆盖新筛选或跳转
  @ObservationIgnored var cardLinkTask: Task<Void, Never>?

  // MARK: 思维链连读（N4-02，逻辑在 NotesStore+Chain.swift）
  /// 当前卡片的连读提示条；能展开出至少 1 张别的卡片时才有
  var chainPreview: ChainPreview?
  /// 打开着的连读页（右栏显示它而不是卡片）
  var chain: ChainReading?
  @ObservationIgnored var chainSeq = 0
  /// 打开 / 关掉连读页时 +1：关掉以后，还没回来的「打开连读」「继续展开」作废
  @ObservationIgnored var chainOpenSeq = 0
  /// 卡片顶栏「分享为图片」每点一次 +1：连点时只有最后一次打开面板
  @ObservationIgnored var cardShareSeq = 0
  /// 全部卡片的出链，按正文缓存（提示条和连读共用）
  @ObservationIgnored let chainIndex = CardChainIndex()

  // MARK: 想法草稿（右栏「我的想法」）：放在这里而不是视图里，删除分级、关联卡片要看到还没存的内容
  /// 正在编辑的想法（可能还没存）
  private(set) var noteDraft = ""
  /// 草稿属于哪条摘录
  private(set) var noteDraftId: Int64?
  /// 这条摘录的想法自动保存过
  private(set) var noteSaved = false
  /// 「我的想法」里输入法正在组字（拼音还没上屏，不算草稿）：这时不显示占位文字
  var noteComposing = false
  var showsNotePlaceholder: Bool { noteDraft.isEmpty && !noteComposing }
  @ObservationIgnored let noteSaver = Debouncer()
  @ObservationIgnored private var noteSavesInFlight = 0

  // MARK: 右键菜单（N6-03，逻辑在 NotesStore+Menus.swift）
  /// 摘录行菜单里要借顶栏弹出框完成的操作（升级为卡片、关联卡片…）：先选中那一条，等它的顶栏接住
  var excerptToolbarRequest: ExcerptToolbarRequest?
  /// 卡片分段里能「从这里连读」的卡片（正文里有指向别的卡片的链接）：卡片行菜单据此决定出不出现这一项
  var chainableIds: Set<Int64> = []
  @ObservationIgnored var chainableSeq = 0
  /// 卡片行菜单「删除…」每点一次 +1：读卡片期间又点了一次，只有最后一次弹确认框
  @ObservationIgnored var deleteCardSeq = 0

  /// 最近一次可撤销的操作（Toast「撤销」按钮调用 undo()）
  private(set) var pendingUndo: UndoEntry?

  @ObservationIgnored var searchTask: Task<Void, Never>?
  @ObservationIgnored private var reloadSeq = 0
  /// 已经上屏的那次重读的序号：比它新的结果都上屏（写操作之后的每次重读拿到的都是新数据），比它旧的丢掉
  @ObservationIgnored private var appliedSeq = 0

  struct UndoEntry {
    let message: String
    /// 撤销；返回撤销后要重新选中的摘录 / 卡片
    let run: () async throws(VersoError) -> Int64?
  }

  init(service: (any NoteService)?, defaults: UserDefaults = .standard) {
    self.service = service
    self.defaults = defaults
    self.excerptLanguage = defaults.string(forKey: Self.excerptLanguageKey).flatMap(ExcerptLanguageMode.init) ?? .bilingual
  }

  func setExcerptLanguage(_ mode: ExcerptLanguageMode) {
    guard excerptLanguage != mode else { return }
    excerptLanguage = mode
    defaults.set(mode.rawValue, forKey: Self.excerptLanguageKey)
  }

  var noteService: (any NoteService)? { service }

  var isExcerptSegment: Bool { segment != .cards }

  var selectedExcerpt: Excerpt? {
    guard isExcerptSegment, let selectedId else { return nil }
    return excerpts.first { $0.id == selectedId }
  }

  /// 搜索框占位符带当前分段的总数（§4.2）
  var placeholder: String { openedBook == nil ? Self.placeholder(segment, totals) : "在这本书的笔记中搜索" }

  static func placeholder(_ segment: NoteSegment, _ t: NoteTotals) -> String {
    switch segment {
    case .cards: "在 \(t.cards) 张卡片中搜索"
    case .excerpts: "在 \(t.excerpts) 条摘录中搜索"
    }
  }

  /// 列表为空时的文案（§4.6）；不空时为 nil
  var emptyText: String? {
    guard loadedOnce else { return nil }
    let isEmpty = isExcerptSegment ? (openedBook == nil ? listItems.isEmpty : excerpts.isEmpty) : cards.isEmpty
    guard isEmpty else { return nil }
    if isExcerptSegment, searchedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if openedBook != nil { return Self.emptyBookText }
      if sourceFilter == .articles { return Self.noArticleExcerptsText }
    }
    return Self.emptyText(segment, totals: totals, query: searchedQuery)
  }

  static let neverExcerptedText = "读文章时选中打动你的句子，高亮或写下一句回应。"
  static let noCardsText = "还没有卡片。用自己的话写下一个想法，或者从摘录开始。"

  static func emptyText(_ segment: NoteSegment, totals: NoteTotals, query: String) -> String {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !q.isEmpty { return "没有找到「\(q)」。" }
    switch segment {
    case .excerpts: return neverExcerptedText
    case .cards: return noCardsText
    }
  }

  // MARK: - 进入 / 订阅

  /// 切到笔记页时调用：重读总数和当前列表
  func activate() {
    Task { await reload() }
  }

  /// 收到 NoteService.observe() 推送的总数（AppStore.observeNotes 订阅）
  func applyTotals(_ t: NoteTotals) { totals = t }

  /// 还有没存完的想法、卡片正文或改了没提交的标题（退出时据此决定要不要等）
  var hasPendingSaves: Bool {
    noteSaver.isBusy || cardSaver.isBusy || leavingSaves > 0 || cardSavesInFlight > 0 || noteSavesInFlight > 0
      || (editingCardId != nil && titleIsDirty && titleProblem == nil)
  }

  /// 退出前（⌘Q）：排队的想法、卡片正文、改了的标题都存掉，并等已经发出的保存写完
  func flushBeforeQuit() async {
    // 刚升级来、还空着的卡片：和离开它时一样撤掉（leaveCard 发出的撤销计入 leavingSaves，下面等它做完）
    if let o = upgradeOrigin, o.cardId == editingCardId, o.startedBlank, isBlankCardDraft { leaveCard() }
    await noteSaver.settle()
    await flushCardEdits()
    await cardSaver.settle()
    while leavingSaves > 0 || cardSavesInFlight > 0 || noteSavesInFlight > 0 { try? await Task.sleep(for: .milliseconds(10)) }
  }

  // MARK: - 分段与搜索

  func setSegment(_ s: NoteSegment) async {
    guard s != segment else { return }
    resetForSegment(s)
    await reload()
  }

  /// 同步重置状态以切到新分段（setSegment 和 filterByTag 共用，避免先空查再改词产生竞态窗口）
  func resetForSegment(_ s: NoteSegment) {
    noteSaver.flushSoon()
    leaveCard()
    backStack = []
    exitChain()
    segment = s
    wantedId = nil
    query = ""
    searchTask?.cancel()
    selectedId = nil
    selectedIndex = 0
    cardDetail = nil
    clearBook()
    clearRows()
  }

  private func clearRows() {
    excerpts = []
    excerptRows = []
    listItems = []
    cards = []
    cardRows = []
    loadedOnce = false
  }

  private func scheduleSearch() {
    searchTask?.cancel()
    searchTask = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      await reload()
    }
  }

  /// 重读总数和当前分段（按搜索词）；选中项不在新列表里时按位置补选
  func reload() async {
    guard let service else { return }
    reloadSeq += 1
    let seq = reloadSeq
    let seg = segment
    let q = query
    let uid = openedBook?.uid
    var searchChanged = false
    do throws(VersoError) {
      let t = try await service.totals()
      let searching = !q.allSatisfy(\.isWhitespace)
      var hits = uid != nil && !searching ? [] : try await service.search(seg, q)
      var book: OpenedBook?
      if let uid { (book, hits) = try await loadBook(uid, hits, searching: searching, service) }
      if seg == .excerpts, uid == nil, hits.contains(where: \.isFromBook) { await loadLibrary() }
      guard seq > appliedSeq, seg == segment, uid == openedBook?.uid else { return }
      appliedSeq = seq
      totals = t
      searchChanged = q != searchedQuery
      searchedQuery = q
      if let book {
        openedBook = book
        // 还没标出章，或搜索后那一章没有符合的：标第一章（指定了摘录就标它那一章）
        if !book.chapters.contains(where: { $0.index == activeChapter }) {
          let wanted = book.chapters.first { $0.excerpts.contains { $0.id == wantedId } }
          activeChapter = (wanted ?? book.chapters.first)?.index
        }
      }
      apply(hits)
      error = nil
    } catch {
      guard seq > appliedSeq, seg == segment, uid == openedBook?.uid else { return }
      appliedSeq = seq
      self.error = error.message
    }
    loadedOnce = true
    if seg == .cards { Task { await refreshChainableIds() } }
    await reselect(searchChanged: searchChanged)
  }

  private func apply(_ hits: [NoteSearchHit]) {
    let now = EpochMillis(Date().timeIntervalSince1970 * 1000)
    excerpts = hits.compactMap { if case .excerpt(let e) = $0 { e } else { nil } }
    cards = hits.compactMap { if case .card(let c) = $0 { c } else { nil } }
    excerptRows = excerpts.map { ExcerptRowModel($0, now: now) }
    cardRows = cards.map { CardRowModel($0, now: now) }
    guard isExcerptSegment else { return }
    if openedBook == nil {
      let any = excerpts.contains { $0.book != nil }
      // 搜索时只看得到符合的：没搜到书不等于没有书的摘录
      if any { hasBookExcerpts = true } else if searchedQuery.allSatisfy(\.isWhitespace) { hasBookExcerpts = false }
      if !hasBookExcerpts { sourceFilter = .all }
      rebuildListItems()
    } else if !excerpts.isEmpty {
      hasBookExcerpts = true
    }
  }

  private func rebuildListItems() {
    listItems = NoteListItem.build(
      excerpts, rows: excerptRows, filter: sourceFilter, library: library, searching: !searchedQuery.allSatisfy(\.isWhitespace),
      now: EpochMillis(Date().timeIntervalSince1970 * 1000))
  }

  func setSourceFilter(_ f: NoteSourceFilter) async {
    guard f != sourceFilter, openedBook == nil, isExcerptSegment else { return }
    sourceFilter = f
    rebuildListItems()
    await reselect()
  }

  // MARK: - 一本书的笔记

  /// 书架上的书：封面、进度。读不到就只用摘录里的快照
  private func loadLibrary() async {
    guard let books = try? await bookService?.books() else { return }
    library = Dictionary(books.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
  }

  /// hits 是全库的搜索结果；返回这本书里符合的，按章排好
  private func loadBook(_ uid: String, _ hits: [NoteSearchHit], searching: Bool, _ service: any NoteService) async throws(VersoError)
    -> (OpenedBook, [NoteSearchHit])
  {
    let all = try await service.excerpts(forBook: uid)
    await loadLibrary()
    var b = OpenedBook(uid: uid)
    let live = library[uid]
    b.bookId = live?.id ?? all.first?.book?.bookId
    // 最后一条也删掉以后还停在这里：书名留着上一次的
    b.title = all.first?.book?.displayTitle ?? live?.title ?? openedBook?.title ?? ""
    b.author = all.first?.book?.author ?? live?.author ?? openedBook?.author ?? ""
    b.coverURL = live?.coverURL
    b.progress = live.flatMap(OpenedBook.progress(of:))
    b.total = all.count
    b.chapterTotal = BookNotesChapter.group(all).count
    if let live, let o = try? await bookService?.outline(live.id) { b.parts = OpenedBook.parts(o) }
    let found = Set(hits.compactMap { if case .excerpt(let e) = $0 { e.id } else { nil } })
    let shown = searching ? all.filter { found.contains($0.id) } : all
    b.chapters = BookNotesChapter.group(shown)
    b.items = BookNotesItem.flatten(b.chapters)
    b.loaded = true
    return (b, shown.map(NoteSearchHit.excerpt))
  }

  /// 切到这本书的笔记（还没读库）；页头先用列表里已有的内容
  func prepareBook(_ uid: String, returnTo: NotesListReturn, query q: String, excerptId: Int64?) {
    if segment != .excerpts { resetForSegment(.excerpts) }
    noteSaver.flushSoon()
    var b = OpenedBook(uid: uid)
    for case .book(let r) in listItems where r.uid == uid {
      b.title = r.title
      b.author = r.author
      b.coverURL = r.coverURL
      b.bookId = r.bookId
    }
    clearRows()
    clearBook()
    openedBook = b
    listReturn = returnTo
    query = q
    searchTask?.cancel()
    selectedId = excerptId
    wantedId = excerptId
    if let excerptId { scrollBook(to: .excerpt(excerptId), chapter: nil) }
  }

  private func clearBook() {
    openedBook = nil
    listReturn = NotesListReturn()
    focusedBook = nil
    activeChapter = nil
    bookScroll = nil
    listScroll = nil
    focusThought = false
  }

  func leaveBook() {
    noteSaver.flushSoon()
    clearBook()
    clearRows()
  }

  /// 回到列表：停在刚才那本书上，选中的摘录也恢复
  func returnToRow(book uid: String, excerptId: Int64?) {
    selectedId = nil
    selectedIndex = 0
    wantedId = nil
    if excerptId == nil { focusedBook = uid } else { selectedId = excerptId }
    listScroll = .book(uid)
  }

  /// 键盘停到一本书上（不打开）
  func focusBook(_ uid: String) {
    select(nil)
    focusedBook = uid
  }

  private var ids: [Int64] {
    guard isExcerptSegment else { return cards.map(\.id) }
    if openedBook != nil { return excerpts.map(\.id) }
    return listItems.compactMap { if case .excerpt(let r) = $0 { r.id } else { nil } }
  }

  /// 选中项还在：记下位置；不在了：选同一位置的那条（下一条，没有就上一条，都没有就空）。
  /// 一本书的笔记里可以什么都不选；停在一本书上时也不选摘录
  private func reselect(searchChanged: Bool = false) async {
    let ids = ids
    if let uid = focusedBook, wantedId == nil {
      if openedBook == nil, listItems.contains(where: { $0.id == .book(uid) }) { return await loadCardDetail() }
      focusedBook = nil
    }
    if openedBook != nil {
      if selectedId == nil, wantedId.map(ids.contains) != true { return }
      if searchChanged, let id = selectedId, !ids.contains(id) { return select(nil) }
    }
    if let w = wantedId, let i = ids.firstIndex(of: w) {
      selectedId = w
      selectedIndex = i
      wantedId = nil
    } else if let id = selectedId, let i = ids.firstIndex(of: id) {
      selectedIndex = i
    } else if ids.isEmpty {
      selectedId = nil
      selectedIndex = 0
    } else {
      let i = min(selectedId == nil ? 0 : selectedIndex, ids.count - 1)
      selectedId = ids[i]
      selectedIndex = i
    }
    syncDraft()
    await loadCardDetail()
  }

  func select(_ id: Int64?) {
    guard id != selectedId else { return }
    wantedId = nil
    focusedBook = nil
    if segment == .cards {
      // 从列表直接点开：没有返回历史，按上次的偏好打开
      leaveCard()
      backStack = []
      exitChain()
      cardMode = preferredCardMode
    }
    selectedId = id
    if let id, let i = ids.firstIndex(of: id) { selectedIndex = i }
    if openedBook != nil, let chapter = selectedExcerpt?.book?.chapterIndex { activeChapter = chapter }
    syncDraft()
    Task {
      await loadCardDetail()
      if segment == .cards, cardMode == .edit, let id, editingCardId == id { await loadTagPool() }
    }
  }

  /// 卡片详情：只认最后一次请求（写操作和 observe 推送会同时触发重读）
  func loadCardDetail() async {
    detailSeq += 1
    let seq = detailSeq
    guard segment == .cards, let id = selectedId, let service else {
      cardDetail = nil
      return
    }
    // 刚离开的卡片还在存（改名会同步改写这张里的 [[旧标题]]）：等它写完再读，免得读到旧正文、之后又存回去
    if leavingSaves > 0, let leaving = leavingTask {
      await leaving.value
      guard seq == detailSeq else { return }
    }
    let gen = cardSaveGen
    let d = try? await service.card(id)
    guard seq == detailSeq, segment == .cards, selectedId == id else { return }
    cardDetail = d
    syncCardDraft(fresh: gen == cardSaveGen)
    await refreshChainPreview(for: id)
  }

  // MARK: - 想法草稿

  /// 这条摘录眼下的想法：正在编辑的草稿优先，否则是库里存的
  func thought(of e: Excerpt) -> String { noteDraftId == e.id ? noteDraft : e.note }

  /// 升级为卡片的正文初值：按顺序取第一段非空的想法（想法升级为卡片时带过去接着写；卡片建成后摘录上的想法清空，§4.11 搬家）
  static func cardBodySeed(_ candidates: String...) -> String {
    for c in candidates {
      let t = c.trimmingCharacters(in: .whitespacesAndNewlines)
      if !t.isEmpty { return t }
    }
    return ""
  }

  /// 选中项换了：先把上一条没存的想法存掉，再载入这一条；同一条在外面被改了（关联时改想法、撤销）且没有待存的内容时跟着刷新
  private func syncDraft() {
    guard let e = selectedExcerpt else { return }
    if noteDraftId != e.id {
      noteSaver.flushSoon()
      noteDraftId = e.id
      noteDraft = e.note
      noteSaved = false
      noteComposing = false
    } else if !noteSaver.hasPending, noteSavesInFlight == 0, noteDraft != e.note {
      noteDraft = e.note
    }
  }

  /// 想法输入框改了：停顿 500ms 自动保存；删回已保存的内容就丢掉排队的保存
  func noteEdited(_ text: String) {
    guard let id = noteDraftId, text != noteDraft else { return }
    noteDraft = text
    // 有保存正在写时不算「删回」（库里马上就是那次写的内容）
    if noteSavesInFlight == 0, text == excerpts.first(where: { $0.id == id })?.note { return noteSaver.cancel() }
    noteSaver.schedule { [weak self] in _ = await self?.saveNote(id, text) }
  }

  /// 摘录带上还没存的想法（删除分级要按它判断）
  func withDraft(_ e: Excerpt) -> Excerpt {
    guard noteDraftId == e.id else { return e }
    var x = e
    x.note = noteDraft
    return x
  }

  /// 切到卡片分段并选中这张卡片（不管模式、焦点、返回栈：见 NotesStore+Cards.swift 的 showCard）
  func selectCard(_ id: Int64) async {
    if segment != .cards {
      await setSegment(.cards)
    } else if !query.isEmpty {
      query = ""
      searchTask?.cancel()
      await reload()
    }
    guard !Task.isCancelled else { return }
    if cards.contains(where: { $0.id == id }) == false { await reload() }
    guard !Task.isCancelled else { return }
    if selectedId != id { leaveCard() }
    selectedId = id
    if let i = ids.firstIndex(of: id) { selectedIndex = i }
    await loadCardDetail()
  }

  // MARK: - 处理摘录（§4.3）

  /// 把摘录挂进卡片（可顺手写想法）；摘录留在摘录列表里，行上的卡片数 +1
  func link(_ e: Excerpt, to card: CardRef, note: String? = nil) async {
    // 选择器里的想法是最终值，排队中的保存作废
    if noteDraftId == e.id, note != nil { noteSaver.cancel() }
    let newNote = note.flatMap { $0 == e.note ? nil : $0 }
    let done = await perform { (s: any NoteService) async throws(VersoError) in
      if let newNote { _ = try await s.updateExcerpt(e.id, ExcerptPatch(note: newNote)) }
      try await s.link(excerptId: e.id, cardId: card.id)
    }
    guard done else { return }
    if let newNote, noteDraftId == e.id { noteDraft = newNote }
    let wasInbox = e.status == .inbox
    let alreadyLinked = e.cards.contains { $0.id == card.id }
    offerUndo("已关联到『\(card.title)』") { [service] () async throws(VersoError) -> Int64? in
      guard let service else { return nil }
      if !alreadyLinked { try await service.unlink(excerptId: e.id, cardId: card.id) }
      if wasInbox { _ = try await service.updateExcerpt(e.id, ExcerptPatch(status: .inbox)) }
      if newNote != nil { _ = try await service.updateExcerpt(e.id, ExcerptPatch(note: e.note)) }
      return e.id
    }
    await reload()
  }

  func unlink(excerpt e: Excerpt, card: CardRef) async {
    let done = await perform { (s: any NoteService) async throws(VersoError) in try await s.unlink(excerptId: e.id, cardId: card.id) }
    guard done else { return }
    let status = e.status
    offerUndo("已解除与『\(card.title)』的关联") { [service] () async throws(VersoError) -> Int64? in
      guard let service else { return nil }
      try await service.link(excerptId: e.id, cardId: card.id)
      if status == .inbox { _ = try await service.updateExcerpt(e.id, ExcerptPatch(status: .inbox)) }
      return nil
    }
    await reload()
  }

  func setColor(_ e: Excerpt, _ color: HighlightColor) async {
    guard color != e.color else { return }
    _ = await perform { (s: any NoteService) async throws(VersoError) in _ = try await s.updateExcerpt(e.id, ExcerptPatch(color: color)) }
    await reload()
  }

  /// 想法自动保存
  func saveNote(_ excerptId: Int64, _ note: String) async -> Bool {
    noteSavesInFlight += 1
    defer { noteSavesInFlight -= 1 }
    let done = await perform { (s: any NoteService) async throws(VersoError) in _ = try await s.updateExcerpt(excerptId, ExcerptPatch(note: note)) }
    if done, let i = excerpts.firstIndex(where: { $0.id == excerptId }) { excerpts[i].note = note }
    if noteDraftId == excerptId { noteSaved = done }
    return done
  }

  /// 从摘录升级为卡片（没填标题按正文派生）：建好后切到卡片分段，打开新卡片的编辑态，光标在正文末尾（§4.3「关联、升级之后」）。
  /// §4.11 搬家，不复制：正文就是这条摘录的想法，建卡片、挂上、清空摘录的想法在服务层一个事务里完成。返回新卡片 id（没有笔记服务时 nil）
  @discardableResult
  func writeCard(from e: Excerpt, title: String, body: String) async throws(VersoError) -> Int64? {
    guard let service else { return nil }
    // 先把各处排队的想法存掉、等正在写的写完：清空之后不会再有旧想法写回去（失败时想法也已经存好，不丢）
    if let app { await app.settleThoughtSaves() } else { await noteSaver.settle() }
    let card = try await Self.withCardTitle(title, body: body) { t throws(VersoError) in
      try await service.writeCard(fromExcerpt: e.id, title: t, body: body)
    }
    if let app { app.thoughtMoved(e.id) } else { thoughtMoved(e.id) }
    await showCard(card.id, editing: true, focus: .bodyEnd)
    return card.id
  }

  // MARK: - 升级为卡片（2026-12-17 方案 A：不弹输入框，直接进卡片编辑页）

  struct UpgradeOrigin: Equatable {
    let cardId: Int64
    let excerptId: Int64
    /// 搬进卡片之前摘录上的想法（撤销时放回去）
    let thought: String
    /// 升级前已经挂在别的卡片下（撤销时不把状态改回 inbox）
    let wasLinked: Bool
    /// 建出来时就是空卡（没有想法、也没给标题）：只有这种卡片什么都没写就离开时才自动撤掉
    let startedBlank: Bool
    /// 书里的摘录：撤销、「回到摘录」时回到这本书的笔记
    let bookUid: String?
  }

  static let upgradedText = "已升级为卡片"
  static let blankUpgradeText = "卡片没写内容，已撤销这次升级"

  /// 「升级为卡片」：直接建卡片（正文 = 想法；标题不填按正文第一句），进卡片编辑页、光标在正文末尾。
  /// Toast 可撤销；空卡什么都没写就离开自动撤掉（leaveCard）；顶栏「← 回到摘录」回到这一条。
  /// title / body：关联选择器最后一行「以「词」为标题升级为卡片」传进来的标题和选择器里写的想法
  func upgradeToCard(_ e: Excerpt, title: String = "", body: String? = nil) async {
    // 双击、菜单和按钮连着点：只建一张
    guard !upgrading, let service else { return }
    upgrading = true
    defer { upgrading = false }
    // 先把各处排队的想法存掉（阅读页高亮面板、本文笔记抽屉的也算），再读这条摘录最新的想法和关联：
    // 列表里的那份可能是旧的，用它建卡会把刚存进库的新想法清掉
    if let app { await app.settleThoughtSaves() } else { await noteSaver.settle() }
    // 排队的草稿都已经存掉：库里的就是最新的（笔记页的草稿可能还是列表读出来的旧值）
    let fresh = (try? await service.excerpt(e.id)) ?? e
    let thought = fresh.note
    let text = body ?? Self.cardBodySeed(thought)
    let explicitTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let id: Int64
    do throws(VersoError) {
      guard let created = try await writeCard(from: fresh, title: title, body: text) else { return }
      id = created
    } catch {
      app?.show(error.code == .duplicate && explicitTitle ? "已有同名卡片「\(title.trimmingCharacters(in: .whitespacesAndNewlines))」" : error.message)
      return
    }
    let origin = UpgradeOrigin(
      cardId: id, excerptId: e.id, thought: thought, wasLinked: !fresh.cards.isEmpty,
      startedBlank: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !explicitTitle, bookUid: fresh.book?.uid)
    upgradeUndoCardId = id
    offerUndo(Self.upgradedText) { [weak self] () async throws(VersoError) -> Int64? in
      try await self?.revertUpgrade(origin)
      return origin.excerptId
    }
    if editingCardId == id {
      upgradeOrigin = origin
    } else if origin.startedBlank {
      // 卡片打开的过程中就离开了（换了卡片、分段）：离开时还没有 upgradeOrigin，这里补上空卡撤销
      discardBlankUpgrade(origin, requireEmptySavedBody: true)
    }
  }

  /// 撤销升级：不再编辑这张卡片，删掉它、想法放回摘录，回到摘录分段（undo 随后选中那一条）
  func revertUpgrade(_ o: UpgradeOrigin) async throws(VersoError) {
    if upgradeOrigin?.cardId == o.cardId { upgradeOrigin = nil }
    if upgradeUndoCardId == o.cardId { upgradeUndoCardId = nil }
    if editingCardId == o.cardId { dropCardEdits() }
    // 回到摘录后又在想法框里打了字：排队的保存作废、等在写的写完，否则它会覆盖放回去的想法
    if noteDraftId == o.excerptId {
      noteSaver.cancel()
      while noteSavesInFlight > 0 { try? await Task.sleep(for: .milliseconds(10)) }
    }
    try await revertUpgradeData(o)
    if noteDraftId == o.excerptId {
      noteDraft = o.thought
      noteSaved = false
    }
    if segment != .excerpts { showExcerpts(of: o) }
  }

  /// 切回摘录分段，停在升级前那一条上（书里的摘录回到那本书的笔记）；还没重读列表
  private func showExcerpts(of o: UpgradeOrigin) {
    resetForSegment(.excerpts)
    if let uid = o.bookUid { prepareBook(uid, returnTo: .init(), query: "", excerptId: o.excerptId) }
    selectedId = o.excerptId
    wantedId = o.excerptId
  }

  /// 删卡片、想法和状态放回摘录。同一次升级只做一次（撤销和空卡撤销撞在一起时不重复删）。
  /// waitForSaves：已经发出的正文 / 改名保存先写完再删，否则它们写到删掉的卡片上冒出报错（空卡撤销本身排在 leavingTask 里，不再等）
  private func revertUpgradeData(_ o: UpgradeOrigin, waitForSaves: Bool = true) async throws(VersoError) {
    guard let service, !revertedUpgrades.contains(o.cardId) else { return }
    if waitForSaves {
      await leavingTask?.value
      await cardWriteTail?.value
      while cardSavesInFlight > 0 { try? await Task.sleep(for: .milliseconds(10)) }
    }
    guard revertedUpgrades.insert(o.cardId).inserted else { return }
    try await service.deleteCard(o.cardId)
    _ = try await service.updateExcerpt(o.excerptId, ExcerptPatch(note: o.thought, status: o.wasLinked ? nil : .inbox))
  }

  /// 空卡离开时撤掉，不留空卡片（leaveCard 调用，已不再编辑它）。排进 leavingTask：回到摘录、撤销都会等它做完。
  /// 期间挂上了别的摘录、手动关联了卡片、或被别的卡片链接：它不算空，留着。
  /// requireEmptySavedBody：没经过编辑器判断草稿（卡片还没打开就离开了），按库里的正文判断
  func discardBlankUpgrade(_ o: UpgradeOrigin, requireEmptySavedBody: Bool = false) {
    leavingSaves += 1
    let prev = leavingTask
    leavingTask = Task {
      defer { leavingSaves -= 1 }
      await prev?.value
      guard let service, let d = try? await service.card(o.cardId), Self.isBareUpgrade(d, o),
        !requireEmptySavedBody || d.card.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return }
      // 只清这次升级的撤销（离开空卡 A 后马上升级了 B：B 的撤销留着）
      if upgradeUndoCardId == o.cardId {
        pendingUndo = nil
        upgradeUndoCardId = nil
      }
      do throws(VersoError) {
        try await revertUpgradeData(o, waitForSaves: false)
        app?.show(Self.blankUpgradeText)
      } catch {
        app?.show(error.message)
      }
    }
  }

  /// 卡片上只有升级时挂上的那条摘录，没有任何关联
  static func isBareUpgrade(_ d: CardDetail, _ o: UpgradeOrigin) -> Bool {
    d.excerpts.map(\.id) == [o.excerptId] && d.links.isEmpty && d.manualLinks.isEmpty && d.backlinks.isEmpty
  }

  /// 卡片顶栏「← 回到摘录」：离开这张卡片（正文照存；空卡在这里撤掉），回到摘录分段并选中升级前那一条
  func returnToExcerpt() async {
    guard let o = upgradeOrigin else { return }
    showExcerpts(of: o)
    // 等离开时的保存 / 空卡撤销做完再读列表，免得列表先显示一张马上要删的卡片
    await leavingTask?.value
    await reload()
  }

  /// 离开笔记页时：刚升级来的空卡还空着就撤掉，回来时停在那条摘录上；不是空卡就不再跟踪这次升级
  /// （回来以后清空正文重写、再离开，不该把卡片当成空卡撤掉）
  func leavePageDiscardingBlankUpgrade() {
    guard let o = upgradeOrigin else { return }
    guard o.cardId == editingCardId, o.startedBlank, isBlankCardDraft, let d = cardDetail, d.id == o.cardId, Self.isBareUpgrade(d, o)
    else {
      upgradeOrigin = nil
      return
    }
    showExcerpts(of: o)
  }

  /// 这条摘录的想法已经搬进卡片（库里已清空）：草稿、列表跟着清空，排队的保存作废
  func thoughtMoved(_ excerptId: Int64) {
    if noteDraftId == excerptId {
      noteSaver.cancel()
      noteDraft = ""
      noteSaved = false
      noteComposing = false
    }
    if let i = excerpts.firstIndex(where: { $0.id == excerptId }) {
      excerpts[i].note = ""
      excerptRows[i] = ExcerptRowModel(excerpts[i], now: EpochMillis(Date().timeIntervalSince1970 * 1000))
      if openedBook == nil { rebuildListItems() }
    }
  }

  /// 撞名时「打开它」
  func openCard(titled title: String) async {
    guard let service, let id = try? await service.cardId(titled: title) else { return }
    await showCard(id)
  }

  /// 关联选择器的搜索：只搜卡片
  func searchCards(_ q: String) async -> [CardSummary] {
    guard let service, let hits = try? await service.search(.cards, q) else { return [] }
    return hits.compactMap { if case .card(let c) = $0 { c } else { nil } }
  }

  // MARK: - 删除（§4.5）

  enum DeleteLevel: Equatable {
    /// 纯高亮：直接删，Toast 可撤销
    case immediate
    /// 带想法或已关联卡片的摘录：先确认
    case confirmExcerpt
    /// 卡片：先确认，写清不会连带删除什么
    case confirmCard(title: String, excerptCount: Int)
  }

  static func deleteLevel(_ e: Excerpt) -> DeleteLevel {
    e.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && e.cards.isEmpty ? .immediate : .confirmExcerpt
  }

  static func deleteLevel(_ c: CardDetail) -> DeleteLevel {
    .confirmCard(title: c.card.title, excerptCount: c.excerpts.count)
  }

  /// 确认框的标题（问句）和说明，分开给，不靠拆字符串（卡片标题里可能就有「？」）
  static func confirmText(_ level: DeleteLevel) -> (title: String, message: String) {
    switch level {
    case .confirmCard(let title, let n):
      ("删除卡片『\(title)』？", "挂在它下面的 \(n) 条摘录会保留；其他卡片里指向它的 [[链接]] 会变成未链接的文字。")
    default:
      ("删除这条摘录？", "你写的想法会一起删除，所在卡片里也会去掉它。")
    }
  }

  /// 等待确认的删除（视图据此弹确认框）
  var confirmingDelete: DeleteLevel?
  @ObservationIgnored private var confirmingTarget: Int64?

  /// 点删除：纯高亮直接删，其余先确认
  func requestDelete(_ e: Excerpt) async {
    let e = withDraft(e)
    switch Self.deleteLevel(e) {
    case .immediate: await deleteExcerpt(e)
    default:
      confirmingTarget = e.id
      confirmingDelete = .confirmExcerpt
    }
  }

  func requestDelete(_ c: CardDetail) {
    confirmingTarget = c.id
    confirmingDelete = Self.deleteLevel(c)
  }

  /// 确认框的「删除」按钮：先同步记下要删的是什么，再开任务去删。
  /// 不能在按钮里直接 `Task { await confirmDelete() }`：按钮一按确认框就关，关的时候 isPresented 的 setter 调 cancelDelete()
  /// 把目标清空，任务真正跑起来时已经什么都没了，删除悄悄不做（12-15 用户报「确认后删不掉」）
  func confirmDeleteTapped() {
    guard let pending = takeConfirmation() else { return }
    Task { await performConfirmedDelete(pending.level, pending.id) }
  }

  /// 确认框点了「删除」（测试和不经确认框的调用用这个）
  func confirmDelete() async {
    guard let pending = takeConfirmation() else { return }
    await performConfirmedDelete(pending.level, pending.id)
  }

  private func takeConfirmation() -> (level: DeleteLevel, id: Int64)? {
    guard let level = confirmingDelete, let id = confirmingTarget else { return nil }
    confirmingDelete = nil
    confirmingTarget = nil
    return (level, id)
  }

  private func performConfirmedDelete(_ level: DeleteLevel, _ id: Int64) async {
    switch level {
    case .confirmCard:
      // 要删的卡片还有排队的保存：先作废；删成功了才不再编辑它，删失败时编辑照常、没存的正文重新排上
      let editing = editingCardId == id
      if editing { cardSaver.cancel() }
      if await perform({ (s: any NoteService) async throws(VersoError) in try await s.deleteCard(id) }) {
        if editingCardId == id { dropCardEdits() }
        backStack.removeAll { $0 == id }
        app?.show("已删除卡片")
      } else if editing, editingCardId == id, bodyDraft != savedBody {
        scheduleBodySave(id, bodyDraft)
      }
      await reload()
    default:
      var target = excerpts.first { $0.id == id }
      if target == nil { target = try? await service?.excerpt(id) }
      if let target { await deleteExcerpt(withDraft(target)) }
    }
  }

  func cancelDelete() {
    confirmingDelete = nil
    confirmingTarget = nil
  }

  /// 删除摘录。纯高亮可撤销：用原锚点、颜色重新建一条（新 id）；原文章或书已删除时无法重建，不给撤销
  func deleteExcerpt(_ e: Excerpt) async {
    // 要删的这条还有排队的想法：不用再存
    if noteDraftId == e.id { noteSaver.cancel() }
    guard await perform({ (s: any NoteService) async throws(VersoError) in try await s.deleteExcerpt(e.id) }) else { return }
    if Self.deleteLevel(e) == .immediate, let source = e.source {
      let input = NewExcerpt(
        source: source, anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: e.note, color: e.color, blockIndex: e.book?.blockIndex, style: e.style)
      offerUndo("已删除高亮") { [service] () async throws(VersoError) -> Int64? in
        guard let service else { return nil }
        let restored = try await service.createExcerpt(input)
        if e.status == .archived { _ = try await service.updateExcerpt(restored.id, ExcerptPatch(status: .archived)) }
        return restored.id
      }
    } else {
      app?.show(Self.deleteLevel(e) == .immediate ? "已删除高亮" : "已删除摘录")
    }
    await reload()
  }

  // MARK: - 撤销

  private func offerUndo(_ message: String, run: @escaping () async throws(VersoError) -> Int64?) {
    pendingUndo = UndoEntry(message: message, run: run)
    app?.show(message, action: "撤销", duration: .seconds(8)) { [weak self] in
      Task { await self?.undo() }
    }
  }

  func undo() async {
    guard let u = pendingUndo else { return }
    pendingUndo = nil
    do throws(VersoError) {
      // 撤销返回的都是摘录 id；已经切到卡片分段时不拿它去选卡片
      if let id = try await u.run(), isExcerptSegment {
        wantedId = id
        focusedBook = nil
        // 打开着一本书时，撤销的可能是别处的摘录：不在这本书里就保持原来的选中
        if openedBook == nil { selectedId = id }
      }
    } catch {
      app?.show(error.message)
    }
    await reload()
    if openedBook != nil { wantedId = nil }
  }

  // MARK: - 跳回原文（§4.3 的三种情况；书里的摘录是「回到书里」）

  enum SourceJump: Equatable {
    /// 原文章还在库里：打开并滚到高亮处（找不到原句时打开文章并提示）
    case article(Int64)
    /// 原文章已删除，有原文链接：用默认浏览器打开
    case browser(URL)
    /// 原文章已删除，也没有原文链接：按钮置灰
    case unavailable
    /// 书里的摘录：打开那一章并滚到高亮处
    case book(Int64, chapterId: Int64)
    /// 书已删除
    case bookDeleted

    var available: Bool { self != .unavailable && self != .bookDeleted }
    /// 按钮、菜单上的字
    var title: String {
      switch self {
      case .browser: "在浏览器打开"
      case .book, .bookDeleted: "回到书里"
      case .article, .unavailable: "跳回原文"
      }
    }
    /// 来源那一行的悬停说明；跳不回去时说明原因
    var sourceHelp: String {
      switch self {
      case .article: "跳回原文"
      case .browser: "在浏览器打开原文"
      case .book: "回到书里"
      case .bookDeleted: OpenedBook.deletedText
      case .unavailable: NotesStore.unavailableHelp
      }
    }
  }

  static func sourceJump(_ e: Excerpt) -> SourceJump {
    if let b = e.book {
      guard let id = b.bookId, let chapterId = b.chapterId else { return .bookDeleted }
      return .book(id, chapterId: chapterId)
    }
    if let id = e.articleId { return .article(id) }
    if let s = e.sourceUrl, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") { return .browser(u) }
    return .unavailable
  }

  static let unavailableHelp = "原文章已删除，也没有原文链接"

  // MARK: - 内部

  /// 执行写操作；失败时提示并返回 false
  func perform(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard let service else { return false }
    do throws(VersoError) {
      try await op(service)
      return true
    } catch {
      app?.show(error.message)
      return false
    }
  }
}

/// 摘录列表行：高亮色竖线 + 划的那一侧（划原文显示原文、划译文显示译文）+ 想法 + 来源（左）与时间（右）+ 已关联卡片数
struct ExcerptRowModel: Identifiable, Equatable {
  let id: Int64
  let color: HighlightColor
  let quote: String
  let note: String
  let source: String
  let date: String
  let cardCount: Int

  init(_ e: Excerpt, now: EpochMillis) {
    id = e.id
    color = e.color
    quote = e.mainQuote.split(whereSeparator: \.isNewline).joined(separator: " ")
    note = e.note
    source = e.sourceNames.title.isEmpty ? "未命名文章" : e.sourceNames.title
    date = TimeText.relative(e.createdAt, now: now)
    cardCount = e.cards.count
  }
}

/// 卡片列表行：标题 + 正文前两行摘要（[[T]] 显示成 T）+ 只列不为零的「N 条摘录」「链接 N」，时间靠右
struct CardRowModel: Identifiable, Equatable {
  let id: Int64
  let title: String
  let preview: String
  let counts: [String]
  let date: String

  init(_ c: CardSummary, now: EpochMillis) {
    id = c.id
    title = c.title
    // 摘要在 200 字处截断，可能留下没闭合的 [[：只去掉截断留下的那半个，代码里成对的 [[ ]] 不动
    preview = CardLinkSyntax.plainSnippet(c.bodyPreview)
    counts = Self.counts(excerpts: c.excerptCount, links: c.linkCount)
    date = TimeText.relative(c.updatedAt, now: now)
  }

  static func counts(excerpts: Int, links: Int) -> [String] {
    (excerpts > 0 ? ["\(excerpts) 条摘录"] : []) + (links > 0 ? ["链接 \(links)"] : [])
  }
}

extension NoteSearchHit {
  fileprivate var isFromBook: Bool { if case .excerpt(let e) = self { e.book != nil } else { false } }
}
