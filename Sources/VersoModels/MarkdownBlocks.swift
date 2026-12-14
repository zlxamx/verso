// 轻量级 Markdown 块级解析器（纯 Foundation，供更新日志等轻量渲染场景使用）。
// 块级结构（标题、段落、无序/有序/任务列表、引用、代码块、表格、分隔线）由本模块解析；
// 行内样式（加粗、斜体、删除线、行内代码、链接、裸 URL）交给 Foundation 的 AttributedString(markdown:) 处理。

import Foundation

public struct MarkdownListItem: Sendable, Equatable {
  public let text: String
  public let checked: Bool?
  public let children: [MarkdownBlock]

  public init(text: String, checked: Bool? = nil, children: [MarkdownBlock] = []) {
    self.text = text
    self.checked = checked
    self.children = children
  }
}

public enum MarkdownBlock: Sendable, Equatable {
  case heading(level: Int, text: String)
  case paragraph(String)
  case unorderedList([MarkdownListItem])
  case orderedList(start: Int, items: [MarkdownListItem])
  case blockquote([MarkdownBlock])
  case codeBlock(language: String?, code: String)
  case table(headers: [String], rows: [[String]])
  case thematicBreak
}

public enum MarkdownBlockParser {
  /// 将 Markdown 文本解析为块级节点数组。
  public static func parse(_ markdown: String) -> [MarkdownBlock] {
    let normalized = markdown
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    return parseLines(lines)
  }

  // MARK: - 核心块级扫描

  private static func parseLines(_ lines: [String]) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var i = 0
    let count = lines.count

    while i < count {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if trimmed.isEmpty {
        i += 1
        continue
      }

      // 1. 块级 HTML 注释（<!-- ... -->）
      if trimmed.hasPrefix("<!--") {
        if let nextIndex = skipBlockHTMLComment(lines, from: i) {
          i = nextIndex
          continue
        }
      }

      // 2. 围栏代码块（``` 或 ~~~）
      if let fence = parseFenceOpen(line) {
        let (code, nextIndex) = consumeCodeBlock(lines, from: i + 1, marker: fence.marker, length: fence.length)
        blocks.append(.codeBlock(language: fence.language, code: code))
        i = nextIndex
        continue
      }

      // 3. ATX 标题（# ~ ######）
      if let heading = parseATXHeading(line) {
        blocks.append(.heading(level: heading.level, text: cleanInlineHTML(heading.text)))
        i += 1
        continue
      }

      // 4. 水平分隔线（--- / *** / ___），必须在无序列表前判断
      if isThematicBreak(line) {
        blocks.append(.thematicBreak)
        i += 1
        continue
      }

      // 5. 引用块（> ...）
      if parseBlockquoteLine(line) != nil {
        let (quotedLines, nextIndex) = consumeBlockquote(lines, from: i)
        let inner = parseLines(quotedLines)
        if !inner.isEmpty {
          blocks.append(.blockquote(inner))
        }
        i = nextIndex
        continue
      }

      // 6. GFM 管道表格（表头 + 分隔行）
      if i + 1 < count, line.contains("|"), lines[i + 1].contains("|"),
        isTableDelimiterRow(lines[i + 1])
      {
        let (table, nextIndex) = consumeTable(lines, from: i)
        blocks.append(table)
        i = nextIndex
        continue
      }

      // 7. 无序列表（- / * / +）
      if parseUnorderedMarker(line) != nil {
        let (items, nextIndex) = consumeList(lines, from: i, ordered: false)
        if !items.isEmpty {
          blocks.append(.unorderedList(items))
        }
        i = nextIndex
        continue
      }

      // 8. 有序列表（1. / 1)）
      if let first = parseOrderedMarker(line) {
        let (items, nextIndex) = consumeList(lines, from: i, ordered: true)
        if !items.isEmpty {
          blocks.append(.orderedList(start: first.number, items: items))
        }
        i = nextIndex
        continue
      }

      // 9. 普通段落（同时检查 Setext 标题下划线 === / ---）
      let (block, nextIndex) = consumeParagraphOrSetext(lines, from: i)
      if let block {
        blocks.append(block)
      }
      i = nextIndex
    }

    return blocks
  }

  // MARK: - 注释与行内 HTML 清理

  private static func skipBlockHTMLComment(_ lines: [String], from start: Int) -> Int? {
    // 单行注释后若还有正文，交由行内清理保留正文
    if lines[start].contains("-->") {
      let remaining = cleanInlineHTML(lines[start]).trimmingCharacters(in: .whitespaces)
      return remaining.isEmpty ? start + 1 : nil
    }
    var i = start + 1
    while i < lines.count {
      if lines[i].contains("-->") {
        return i + 1
      }
      i += 1
    }
    return lines.count
  }

  /// 清理行内 HTML 注释并把 `<br>` 换成换行，跳过反引号代码片段。
  static func cleanInlineHTML(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(text.count)
    let chars = Array(text)
    var i = 0
    let n = chars.count

    while i < n {
      // 跳过行内代码 `...`
      if chars[i] == "`" {
        var tickCount = 0
        while i + tickCount < n && chars[i + tickCount] == "`" { tickCount += 1 }
        let start = i
        i += tickCount
        var closed = false
        while i < n {
          if chars[i] == "`" {
            var closeTicks = 0
            while i + closeTicks < n && chars[i + closeTicks] == "`" { closeTicks += 1 }
            if closeTicks == tickCount {
              i += closeTicks
              closed = true
              break
            }
            i += closeTicks
          } else {
            i += 1
          }
        }
        if !closed { i = start + tickCount }
        result.append(contentsOf: chars[start..<i])
        continue
      }

      // 跳过行内 HTML 注释 <!-- ... -->
      if i + 3 < n && chars[i] == "<" && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
        var j = i + 4
        var foundEnd = false
        while j + 2 < n {
          if chars[j] == "-" && chars[j + 1] == "-" && chars[j + 2] == ">" {
            i = j + 3
            foundEnd = true
            break
          }
          j += 1
        }
        if foundEnd { continue }
      }

      // 替换 <br>, <br/>, <br />
      if chars[i] == "<", let end = matchBRTag(chars, at: i) {
        result.append("\n")
        i = end
        continue
      }

      result.append(chars[i])
      i += 1
    }

    return result
  }

  private static func matchBRTag(_ chars: [Character], at start: Int) -> Int? {
    let n = chars.count
    guard start + 3 < n,
      chars[start] == "<",
      chars[start + 1].lowercased() == "b",
      chars[start + 2].lowercased() == "r"
    else { return nil }
    var j = start + 3
    while j < n && (chars[j] == " " || chars[j] == "\t") { j += 1 }
    if j < n && chars[j] == "/" {
      j += 1
      while j < n && (chars[j] == " " || chars[j] == "\t") { j += 1 }
    }
    guard j < n && chars[j] == ">" else { return nil }
    return j + 1
  }

  // MARK: - 代码块

  private struct FenceOpen {
    let marker: Character
    let length: Int
    let language: String?
  }

  private static func parseFenceOpen(_ line: String) -> FenceOpen? {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard let first = rest.first, first == "`" || first == "~" else { return nil }
    let markerCount = rest.prefix(while: { $0 == first }).count
    guard markerCount >= 3 else { return nil }
    let info = String(rest.dropFirst(markerCount)).trimmingCharacters(in: .whitespaces)
    // 反引号围栏的 info 字符串不能包含反引号（避免误判行内代码）
    if first == "`" && info.contains("`") { return nil }
    let lang = info.split(whereSeparator: \.isWhitespace).first.map(String.init)
    return FenceOpen(marker: first, length: markerCount, language: lang?.isEmpty == true ? nil : lang)
  }

  private static func isFenceClose(_ line: String, marker: Character, minLength: Int) -> Bool {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return false }
    let rest = line.dropFirst(indent)
    let count = rest.prefix(while: { $0 == marker }).count
    guard count >= minLength else { return false }
    return rest.dropFirst(count).allSatisfy { $0 == " " || $0 == "\t" }
  }

  private static func consumeCodeBlock(_ lines: [String], from start: Int, marker: Character, length: Int) -> (String, Int) {
    var collected: [String] = []
    var i = start
    while i < lines.count {
      if isFenceClose(lines[i], marker: marker, minLength: length) {
        return (collected.joined(separator: "\n"), i + 1)
      }
      collected.append(lines[i])
      i += 1
    }
    return (collected.joined(separator: "\n"), lines.count)
  }

  // MARK: - 标题与分隔线

  private static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    let hashes = rest.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(hashes) else { return nil }
    let afterHashes = rest.dropFirst(hashes)
    // `#` 后必须为空白或行尾（避免把 `#tag` 当作标题）
    if let next = afterHashes.first, next != " " && next != "\t" {
      return nil
    }
    var title = String(afterHashes).trimmingCharacters(in: .whitespaces)
    // 去掉可选的行尾闭合 `##`（前面须有空白）
    if title.hasSuffix("#") {
      let stripped = title.reversed().drop(while: { $0 == "#" }).reversed()
      let candidate = String(stripped)
      if candidate.isEmpty || candidate.last == " " || candidate.last == "\t" {
        title = candidate.trimmingCharacters(in: .whitespaces)
      }
    }
    return (hashes, title)
  }

  private static func parseSetextUnderline(_ line: String) -> Int? {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return nil }
    let trimmed = line.dropFirst(indent).trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
    if trimmed.allSatisfy({ $0 == "-" }) { return 2 }
    return nil
  }

  private static func isThematicBreak(_ line: String) -> Bool {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return false }
    let rest = line.dropFirst(indent).filter { $0 != " " && $0 != "\t" }
    guard rest.count >= 3, let first = rest.first, first == "-" || first == "*" || first == "_" else {
      return false
    }
    return rest.allSatisfy { $0 == first }
  }

  // MARK: - 引用块

  private static func parseBlockquoteLine(_ line: String) -> String? {
    let indent = leadingSpaces(line)
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard rest.first == ">" else { return nil }
    var content = rest.dropFirst()
    if content.first == " " { content = content.dropFirst() }
    return String(content)
  }

  private static func consumeBlockquote(_ lines: [String], from start: Int) -> ([String], Int) {
    var quoted: [String] = []
    var i = start
    while i < lines.count, let content = parseBlockquoteLine(lines[i]) {
      quoted.append(content)
      i += 1
    }
    return (quoted, i)
  }

  // MARK: - 表格

  private static func isTableDelimiterRow(_ line: String) -> Bool {
    let cells = splitTableRow(line)
    guard !cells.isEmpty else { return false }
    return cells.allSatisfy { cell in
      let trimmed = cell.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { return false }
      var inner = trimmed[...]
      if inner.first == ":" { inner = inner.dropFirst() }
      if inner.last == ":" { inner = inner.dropLast() }
      return !inner.isEmpty && inner.allSatisfy { $0 == "-" }
    }
  }

  private static func splitTableRow(_ line: String) -> [String] {
    var trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("|") { trimmed.removeFirst() }
    if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }

    var cells: [String] = []
    var current = ""
    let chars = Array(trimmed)
    var i = 0
    while i < chars.count {
      if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
        current.append("|")
        i += 2
      } else if chars[i] == "|" {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
        i += 1
      } else {
        current.append(chars[i])
        i += 1
      }
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
  }

  private static func consumeTable(_ lines: [String], from start: Int) -> (MarkdownBlock, Int) {
    let headers = splitTableRow(lines[start]).map { cleanInlineHTML($0) }
    var rows: [[String]] = []
    var i = start + 2
    while i < lines.count {
      let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || !lines[i].contains("|") { break }
      if isBlockStarterIgnoringTable(lines[i]) { break }
      var cells = splitTableRow(lines[i]).map { cleanInlineHTML($0) }
      if cells.count < headers.count {
        cells.append(contentsOf: repeatElement("", count: headers.count - cells.count))
      } else if cells.count > headers.count {
        cells = Array(cells.prefix(headers.count))
      }
      rows.append(cells)
      i += 1
    }
    return (.table(headers: headers, rows: rows), i)
  }

  // MARK: - 列表（无序、有序、任务列表、嵌套列表）

  private struct UnorderedMarker {
    let indent: Int
    let contentIndent: Int
    let checked: Bool?
    let text: String
  }

  private struct OrderedMarker {
    let indent: Int
    let contentIndent: Int
    let number: Int
    let text: String
  }

  private static func parseUnorderedMarker(_ line: String) -> UnorderedMarker? {
    guard !isThematicBreak(line) else { return nil }
    let (indent, idx) = measureIndent(line)
    guard idx < line.endIndex else { return nil }
    let ch = line[idx]
    guard ch == "-" || ch == "*" || ch == "+" else { return nil }
    let afterMarker = line.index(after: idx)
    guard afterMarker < line.endIndex, line[afterMarker] == " " || line[afterMarker] == "\t" else {
      return nil
    }
    let textStart = line.index(after: afterMarker)
    var text = String(line[textStart...]).trimmingCharacters(in: .whitespaces)
    var checked: Bool?
    if text.hasPrefix("[ ] ") {
      checked = false
      text = String(text.dropFirst(4))
    } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
      checked = true
      text = String(text.dropFirst(4))
    } else if text == "[ ]" {
      checked = false
      text = ""
    } else if text == "[x]" || text == "[X]" {
      checked = true
      text = ""
    }
    return UnorderedMarker(indent: indent, contentIndent: indent + 2, checked: checked, text: text)
  }

  private static func parseOrderedMarker(_ line: String) -> OrderedMarker? {
    let (indent, idx) = measureIndent(line)
    guard idx < line.endIndex else { return nil }
    var j = idx
    var digits = 0
    while j < line.endIndex && line[j].isASCII && line[j].isNumber && digits < 9 {
      j = line.index(after: j)
      digits += 1
    }
    guard digits > 0, j < line.endIndex, line[j] == "." || line[j] == ")" else { return nil }
    let afterDelim = line.index(after: j)
    guard afterDelim < line.endIndex, line[afterDelim] == " " || line[afterDelim] == "\t" else {
      return nil
    }
    guard let number = Int(line[idx..<j]) else { return nil }
    let textStart = line.index(after: afterDelim)
    let text = String(line[textStart...]).trimmingCharacters(in: .whitespaces)
    return OrderedMarker(indent: indent, contentIndent: indent + digits + 2, number: number, text: text)
  }

  private static func consumeList(_ lines: [String], from start: Int, ordered: Bool) -> ([MarkdownListItem], Int) {
    let baseIndent = measureIndent(lines[start]).indent
    var items: [MarkdownListItem] = []
    var i = start

    while i < lines.count {
      let line = lines[i]
      let firstText: String
      let checked: Bool?
      let contentIndent: Int

      if ordered {
        guard let m = parseOrderedMarker(line), m.indent == baseIndent else { break }
        firstText = m.text
        checked = nil
        contentIndent = m.contentIndent
      } else {
        guard let m = parseUnorderedMarker(line), m.indent == baseIndent else { break }
        firstText = m.text
        checked = m.checked
        contentIndent = m.contentIndent
      }

      i += 1
      var subLines: [String] = []

      // 收集属于当前列表项的缩进子行与空行
      while i < lines.count {
        let next = lines[i]
        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)

        if nextTrimmed.isEmpty {
          // 向前窥视：空行之后是更深缩进（子块）还是同级列表项（松散列表）
          var peek = i
          while peek < lines.count && lines[peek].trimmingCharacters(in: .whitespaces).isEmpty {
            peek += 1
          }
          if peek >= lines.count {
            i = peek
            break
          }
          let peekIndent = measureIndent(lines[peek]).indent
          if peekIndent > baseIndent {
            while i < peek {
              subLines.append("")
              i += 1
            }
            continue
          }
          // 同级同类型列表项（松散列表）：消费空行并结束当前项，交给外层循环读取下一项
          if isSameListItem(lines[peek], ordered: ordered, baseIndent: baseIndent) {
            i = peek
            break
          }
          // 列表结束
          i = peek
          break
        }

        let nextIndent = measureIndent(next).indent
        if nextIndent > baseIndent {
          subLines.append(next)
          i += 1
          continue
        }

        // 缩进 <= baseIndent，结束当前项
        break
      }

      let item = buildListItem(firstText: firstText, checked: checked, subLines: subLines, fallbackDedents: contentIndent)
      items.append(item)

      // 若下一行不再是同级同类型列表项，则列表结束
      if i < lines.count && !isSameListItem(lines[i], ordered: ordered, baseIndent: baseIndent) {
        break
      }
    }

    return (items, i)
  }

  private static func isSameListItem(_ line: String, ordered: Bool, baseIndent: Int) -> Bool {
    if ordered {
      guard let m = parseOrderedMarker(line) else { return false }
      return m.indent == baseIndent
    } else {
      guard let m = parseUnorderedMarker(line) else { return false }
      return m.indent == baseIndent
    }
  }

  private static func buildListItem(
    firstText: String,
    checked: Bool?,
    subLines: [String],
    fallbackDedents: Int
  ) -> MarkdownListItem {
    guard !subLines.isEmpty else {
      return MarkdownListItem(text: cleanInlineHTML(firstText), checked: checked, children: [])
    }

    // 统一按子行最小非空缩进反缩进
    let minIndent = subLines
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      .map { measureIndent($0).indent }
      .min() ?? fallbackDedents
    let dedented = subLines.map { stripIndent($0, count: minIndent) }

    // 前导纯文本续行拼到当前项文本，遇到空行或子块起始行则转交子块解析
    var textLines = firstText.isEmpty ? [] : [firstText]
    var childStart = 0
    while childStart < dedented.count {
      let l = dedented[childStart]
      let t = l.trimmingCharacters(in: .whitespaces)
      if t.isEmpty {
        childStart += 1
        break
      }
      if isAnyBlockStarter(l, nextLine: childStart + 1 < dedented.count ? dedented[childStart + 1] : nil) {
        break
      }
      textLines.append(t)
      childStart += 1
    }

    let remaining = childStart < dedented.count ? Array(dedented[childStart...]) : []
    let children = remaining.isEmpty ? [] : parseLines(remaining)
    let joined = cleanInlineHTML(textLines.joined(separator: "\n"))
    return MarkdownListItem(text: joined, checked: checked, children: children)
  }

  // MARK: - 段落与 Setext 标题

  private static func consumeParagraphOrSetext(_ lines: [String], from start: Int) -> (MarkdownBlock?, Int) {
    var paraLines: [String] = []
    var i = start

    while i < lines.count {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty { break }

      // Setext 下划线（仅紧跟单行段落时生效）
      if paraLines.count == 1, let level = parseSetextUnderline(line) {
        let headingText = cleanInlineHTML(paraLines[0])
        return (.heading(level: level, text: headingText), i + 1)
      }

      // 段落开始后遇到其他块级元素，立即截断段落
      if !paraLines.isEmpty {
        let nextLine = i + 1 < lines.count ? lines[i + 1] : nil
        if trimmed.hasPrefix("<!--") || isAnyBlockStarter(line, nextLine: nextLine) {
          break
        }
      }

      paraLines.append(trimmed)
      i += 1
    }

    let joined = cleanInlineHTML(paraLines.joined(separator: "\n"))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if joined.isEmpty { return (nil, i) }
    return (.paragraph(joined), i)
  }

  // MARK: - 缩进与块起始判断工具

  private static func isAnyBlockStarter(_ line: String, nextLine: String?) -> Bool {
    if isBlockStarterIgnoringTable(line) { return true }
    if let nextLine, line.contains("|"), nextLine.contains("|"), isTableDelimiterRow(nextLine) {
      return true
    }
    return false
  }

  private static func isBlockStarterIgnoringTable(_ line: String) -> Bool {
    parseFenceOpen(line) != nil
      || parseATXHeading(line) != nil
      || isThematicBreak(line)
      || parseBlockquoteLine(line) != nil
      || parseUnorderedMarker(line) != nil
      || parseOrderedMarker(line) != nil
  }

  private static func leadingSpaces(_ line: String) -> Int {
    line.prefix(while: { $0 == " " }).count
  }

  private static func measureIndent(_ line: String) -> (indent: Int, index: String.Index) {
    var indent = 0
    var idx = line.startIndex
    while idx < line.endIndex {
      let ch = line[idx]
      if ch == " " {
        indent += 1
      } else if ch == "\t" {
        indent += 4
      } else {
        break
      }
      idx = line.index(after: idx)
    }
    return (indent, idx)
  }

  private static func stripIndent(_ line: String, count: Int) -> String {
    var remaining = count
    var idx = line.startIndex
    while idx < line.endIndex && remaining > 0 {
      let ch = line[idx]
      if ch == " " {
        remaining -= 1
      } else if ch == "\t" {
        remaining = max(0, remaining - 4)
      } else {
        break
      }
      idx = line.index(after: idx)
    }
    return String(line[idx...])
  }
}
