import Foundation
import Testing
import VersoModels
@testable import VersoBooks

@Suite("TXT 解析")
struct TextBookTests {
  static let simplified = "他说，这里的人都知道潮水什么时候来，什么时候去。\n我们就在这里等着，看着天一点一点黑下来。\n"
  static let traditional = "他說，這裡的人都知道潮水什麼時候來，什麼時候去。\n我們就在這裡等著，看著天一點一點黑下來。\n"

  @Test("识别编码：UTF-8 / UTF-16 / GB18030 / Big5，有没有 BOM 都行")
  func encodings() {
    func check(_ s: String, _ n: TextDecoding.Name, bom: [UInt8] = []) {
      let d = Data(bom) + s.data(using: n.encoding)!
      #expect(TextDecoding.detect(d) == n, "\(n)")
      #expect(TextDecoding.decode(d, n).text == s)
    }
    check(Self.simplified, .utf8)
    check(Self.simplified, .utf8, bom: [0xef, 0xbb, 0xbf])
    check(Self.simplified, .utf16le, bom: [0xff, 0xfe])
    check(Self.simplified, .utf16be, bom: [0xfe, 0xff])
    check("Chapter 1\n" + Self.simplified, .utf16le)
    check("Chapter 1\n" + Self.simplified, .utf16be)
    // 段首的全角空格（U+3000）比换行多，不能因此认反
    let indented = String(repeating: "　　退潮以后，滩上留着一条船。\n", count: 40)
    check(indented, .utf16le)
    check(indented, .utf16be)
    check(Self.simplified, .gb18030)
    check(Self.traditional, .gb18030)
    check(Self.traditional, .big5)
  }

  @Test("混进几个坏字节：只影响那一行，并报出来")
  func badBytes() {
    var d = text(Self.simplified, 30).data(using: TextDecoding.gb18030)!
    d.insert(0xff, at: 4)
    let n = TextDecoding.detect(d)
    let r = TextDecoding.decode(d, n)
    #expect(n == .gb18030 && r.badLines == 1 && r.text.contains("我们就在这里"))
    #expect(TextDecoding.decode(Data("a\r\nb\rc".utf8), .utf8).text == "a\nb\nc")
  }

  @Test("按章节标题分：分卷、楔子、开头抄的目录不重复")
  func headings() throws {
    let t = "长夜行船\n作者：顾南\n第一章 出发\n第二章 渡口\n\n楔子\n风起。\n第一卷 南方\n第一章 出发\n　　正文一。第三章里说过的话。\n第二章 渡口\n正文二。\n第二卷 北方\n第三章 盐\n正文三。"
    let b = TextBook(t)
    let s = try b.build()
    #expect(s.split == .headings)
    #expect(s.chapters.map(\.title) == ["开头", "楔子", "第一章 出发", "第二章 渡口", "第三章 盐"])
    #expect(s.toc.filter(\.isPart).map(\.title) == ["第一卷 南方", "第二卷 北方"])
    #expect(s.toc.filter { !$0.isPart }.map(\.level) == [0, 0, 1, 1, 1])
    let src = try JSONDecoder().decode(TextSource.self, from: Data(s.chapters[2].source.utf8))
    #expect(b.html(src) == "<h1>第一卷 南方</h1><h2>第一章 出发</h2><p>正文一。第三章里说过的话。</p>")
    let total = TextCount(t).chars
    #expect(s.chapters.reduce(0) { $0 + $1.charCount } == total)
  }

  @Test("找不到标题按长度分，不拆开段落，不把正文画成标题")
  func byLength() throws {
    let t = (0..<400).map { "　　这是第\($0)段，\(text("字", 80))。" }.joined(separator: "\n")
    let b = TextBook(t)
    let s = try b.build()
    #expect(s.split == .length && s.chapters.count == 6)
    #expect(s.chapters[0].title == "第 1 段")
    #expect(s.chapters.reduce(0) { $0 + $1.charCount } == TextCount(t).chars)
  }

  @Test("英文公版书：折行的段落接回去")
  func wrapped() throws {
    let para = "The tide went out a long way that morning and nobody in the\nvillage could remember having seen the old stones before that day\nand so they walked out together."
    let t = "CHAPTER I.\n\n" + (0..<20).map { _ in para }.joined(separator: "\n\n") + "\n\nCHAPTER II.\n\n" + para
    let b = TextBook(t)
    let s = try b.build()
    #expect(b.wrapped && s.chapters.map(\.title) == ["CHAPTER I.", "CHAPTER II."])
    let src = try JSONDecoder().decode(TextSource.self, from: Data(s.chapters[1].source.utf8))
    #expect(b.html(src).components(separatedBy: "<p>").count == 2)
    #expect(b.html(src).contains("in the village could"))
  }

  @Test("书名和作者从文件名、开头几行认；空文件说清楚")
  func metadata() {
    func m(_ n: String, _ l: String = "") -> String {
      let r = TextBook.metadata(fileName: n, lines: l.split(separator: "\n"))
      return "\(r.title)|\(r.author)"
    }
    #expect(m("《旧城故事》作者：陆青.txt") == "旧城故事|陆青")
    #expect(m("雨夜札记.txt", "雨夜札记\n作者：许临川") == "雨夜札记|许临川")
    #expect(m("a.b.txt") == "a.b|")
    #expect(throws: VersoError.self) { try TextBook(" \n　\n").build() }
  }
}
