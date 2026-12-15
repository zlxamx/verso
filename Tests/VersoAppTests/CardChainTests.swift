// N4-02 思维链连读的展开规则（VersoModels.CardChain，纯函数）：顺序、去重、环、悬空链接、代码里的 [[ ]]、层数和张数上限、继续展开。

import Foundation
import Testing
import VersoModels

struct CardChainTests {
  /// 标题即 id 的字母（A=1、B=2……），正文给出链
  private func cards(_ bodies: [String: String]) -> [Card] {
    bodies.map { title, body in
      Card(id: Int64(title.unicodeScalars.first!.value - 64), title: title, body: body, createdAt: 0, updatedAt: 0)
    }
  }

  private func id(_ t: String) -> Int64 { Int64(t.unicodeScalars.first!.value - 64) }

  private func order(_ w: CardChain.Walk) -> String {
    String(w.steps.map { Character(Unicode.Scalar(UInt8($0.cardId + 64))) })
  }

  @Test("按正文里出现的顺序深度优先：A → B → C，再回到 A 的下一个链接")
  func depthFirstInBodyOrder() {
    let links = CardChain.links(of: cards(["A": "先 [[B]]，再 [[D]]", "B": "接着 [[C]]", "C": "", "D": ""]))
    let w = CardChain.start(id("A"), links: links)
    #expect(order(w) == "ABCD")
    #expect(w.steps.map(\.depth) == [0, 1, 2, 1])
    #expect(w.steps.map(\.via) == [nil, id("A"), id("B"), id("A")])
    #expect(w.hidden == 0)
    #expect(w.total == 4)
  }

  @Test("读过的跳过、环路跳过、自链跳过；重复链接只读一次")
  func dedupAndCycles() {
    let links = CardChain.links(of: cards([
      "A": "[[B]] [[A]] [[B]] [[C]]", "B": "回到 [[A]]，去 [[C]]", "C": "又回 [[B]] 和 [[A]]",
    ]))
    let w = CardChain.start(id("A"), links: links)
    #expect(order(w) == "ABC")
    #expect(w.steps.map(\.via) == [nil, id("A"), id("B")])
    #expect(w.total == 3)
  }

  @Test("悬空链接、代码里的 [[ ]] 不算；标题不区分大小写、去首尾空白")
  func danglingAndCode() {
    let all = cards([
      "A": "[[没有这张]] `[[B]]` [[ c ]]\n\n```\n[[D]]\n```\n最后 [[d]]", "B": "", "C": "", "D": "",
    ])
    let links = CardChain.links(of: all)
    #expect(links[id("A")] == [id("C"), id("D")])
    #expect(order(CardChain.start(id("A"), links: links)) == "ACD")
  }

  @Test("没有出链：只有起点，total 为 1（不显示提示条）")
  func noLinks() {
    let w = CardChain.start(id("A"), links: CardChain.links(of: cards(["A": "没有链接", "B": "[[A]]"])))
    #expect(order(w) == "A")
    #expect(w.total == 1)
  }

  @Test("层数上限：离起点最多 4 跳，更深的留到继续展开")
  func depthLimit() {
    // A → B → C → D → E → F → G 一条直线，另有 A → H
    let links = CardChain.links(of: cards([
      "A": "[[B]] [[H]]", "B": "[[C]]", "C": "[[D]]", "D": "[[E]]", "E": "[[F]]", "F": "[[G]]", "G": "", "H": "",
    ]))
    let w = CardChain.start(id("A"), links: links)
    #expect(order(w) == "ABCDEH")
    #expect(w.steps.map(\.depth).max() == 4)
    #expect(w.hidden == 2)
    #expect(w.total == 8)
    let more = CardChain.more(w, links: links)
    #expect(order(more) == "ABCDEHFG")
    #expect(more.steps.last?.via == id("F"))
    #expect(more.hidden == 0)
  }

  @Test("张数上限：一次最多 12 张（含起点），继续展开接着往下走、已读的顺序不变")
  func cardLimitAndContinue() {
    // A 链到 B…P（15 张），P 再链到 Q
    let letters = (66...80).map { String(Character(Unicode.Scalar(UInt8($0)))) }  // B…P
    var bodies = ["A": letters.map { "[[\($0)]]" }.joined(separator: " "), "Q": ""]
    for l in letters { bodies[l] = "" }
    bodies["P"] = "[[Q]] [[A]]"
    let links = CardChain.links(of: cards(bodies))
    let w = CardChain.start(id("A"), links: links)
    #expect(w.steps.count == 12)
    #expect(order(w) == "ABCDEFGHIJKL")
    #expect(w.hidden == 5)
    #expect(w.total == 17)
    let more = CardChain.more(w, links: links)
    #expect(order(more) == "ABCDEFGHIJKLMNOPQ")
    #expect(more.hidden == 0)
    #expect(more.total == 17)
    #expect(more.steps.last?.depth == 2)
    // 没有剩下的时候再展开也不变
    let again = CardChain.more(more, links: links)
    #expect(again.steps == more.steps && again.hidden == 0)
  }

  @Test("继续展开时先接上被层数截下的那支，再走栈里剩下的")
  func continueOrder() {
    // A → B → C → D → E → F（F 在第 5 跳被截下），A 还链到 G…Q 共 11 张
    let tail = (71...81).map { String(Character(Unicode.Scalar(UInt8($0)))) }  // G…Q
    var bodies = ["A": "[[B]] " + tail.map { "[[\($0)]]" }.joined(separator: " "), "B": "[[C]]", "C": "[[D]]", "D": "[[E]]", "E": "[[F]]", "F": ""]
    for l in tail { bodies[l] = "" }
    let links = CardChain.links(of: cards(bodies))
    let w = CardChain.start(id("A"), links: links)
    #expect(order(w) == "ABCDEGHIJKLM")
    #expect(w.hidden == 5)
    let more = CardChain.more(w, links: links)
    #expect(order(more) == "ABCDEGHIJKLMFNOPQ")
  }

  @Test("提示条的简短名称：第一个分句，过长截断")
  func shortNames() {
    #expect(CardChain.shortName("用自己的话复述，才算真的懂") == "用自己的话复述")
    #expect(CardChain.shortName("主动回忆胜过反复重读") == "主动回忆胜过反复…")
    #expect(CardChain.shortName("间隔重复让记忆") == "间隔重复让记忆")
    #expect(CardChain.shortName("一二三四五六七八九") == "一二三四五六七八…")
    #expect(CardChain.shortName("Notes: why") == "Notes")
    #expect(CardChain.shortName("，开头就是逗号") == "开头就是逗号")
  }
}
