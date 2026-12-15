// 卡片标题可以不填（设计方案 §4.3、§4.7）：没填时取正文第一句当标题；标题是「自动的」时跟着正文走。
// 规则无状态：不在库里记「是不是自动标题」，靠 isAuto 按标题和正文判断。

public import Foundation

public enum CardTitle {
  /// 正文也为空时的标题（新建空白卡片也用它）；撞名时依次加「 2」「 3」……
  public static let untitled = "未命名卡片"
  /// 派生标题最多这么多个字符（超出截断并加「…」）
  public static let maxLength = 40

  private static let terminators: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]

  /// 正文的第一句当标题：截到第一个 。！？!?；; 或换行（不含句末标点），[[T]] 换成 T、去掉其余 [ ]，
  /// 去掉行首的 Markdown 标记（# > - * + 1.），连续空白合成一个空格、去首尾空白，超过 40 个字符截断加「…」。
  /// 前面的句子处理完是空的（空行、只有 # 的行）就取下一句；整篇都是空的返回 nil
  public static func derive(fromBody body: String) -> String? {
    for sentence in body.split(whereSeparator: { terminators.contains($0) || $0.isNewline }) {
      let t = clean(sentence)
      if t.isEmpty { continue }
      guard t.count > maxLength else { return t }
      return String(t.prefix(maxLength)).trimmingCharacters(in: .whitespaces) + "…"
    }
    return nil
  }

  /// 撞名时的第 n 个候选：n = 1 是 base 本身，之后是「base 2」「base 3」……
  public static func numbered(_ base: String, _ n: Int) -> String {
    n <= 1 ? base : "\(base) \(n)"
  }

  /// 没填标题时用的标题（撞名前）：按正文派生，正文为空就是「未命名卡片」
  public static func base(forBody body: String) -> String {
    derive(fromBody: body) ?? untitled
  }

  /// 标题是自动的（跟着正文走）：是「未命名卡片」「未命名卡片 N」，或去掉末尾的「 N」编号后（或本身）等于按正文派生的标题
  public static func isAuto(_ title: String, body: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = withoutNumber(t)
    if t == untitled || stripped == untitled { return true }
    guard let d = derive(fromBody: body) else { return false }
    return t == d || stripped == d
  }

  // MARK: - 内部

  /// 「标题 N」→「标题」；末尾没有「 N」时为 nil
  static func withoutNumber(_ title: String) -> String? {
    title.wholeMatch(of: #/(.+) [0-9]+/#).map { String($0.1) }
  }

  private static func clean(_ sentence: Substring) -> String {
    var s = sentence.replacing(CardLinkSyntax.linkRegex()) { $0.1 }
    s.removeAll { $0 == "[" || $0 == "]" }
    // 行首标记可以叠着出现（「> - 引用里的列表」）：标题 #、引用 > 后面空格可有可无，列表 - * + 1. 1) 后面要有空格
    s = s.replacing(#/^\s*(?:(?:#+|>)\s*|(?:[-*+]|[0-9]+[.)])\s+)+/#, with: "", maxReplacements: 1)
    return s.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces)
  }
}
