import Foundation
import Testing
import VersoModels

@Suite("更新日志 Markdown 块级解析")
struct MarkdownBlocksTests {
  @Test("典型 GitHub Release 说明（CRLF、标题、嵌套列表、链接与分隔线）")
  func typicalGitHubReleaseNotes() {
    let md = """
      ## 更新内容\r\n\r\n\
      ### 新功能\r\n\
      - **阅读体验**：优化标题层级与右侧目录刻度\r\n\
        - 支持点击刻度快速定位\r\n\
        - 滚动时实时高亮当前章节\r\n\
      - 支持 `KaTeX` 数学公式与 Mermaid 图表\r\n\r\n\
      ### 修复\r\n\
      1. 修复切换文章时偶发滚动位置偏移\r\n\
      2. 修复部分 RSS 源摘要抓取异常\r\n\r\n\
      ---\r\n\r\n\
      **Full Changelog**: https://github.com/zlxamx/verso/compare/v0.5.0...v0.6.0
      """

    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .heading(level: 2, text: "更新内容"),
      .heading(level: 3, text: "新功能"),
      .unorderedList([
        MarkdownListItem(
          text: "**阅读体验**：优化标题层级与右侧目录刻度",
          children: [
            .unorderedList([
              MarkdownListItem(text: "支持点击刻度快速定位"),
              MarkdownListItem(text: "滚动时实时高亮当前章节")
            ])
          ]
        ),
        MarkdownListItem(text: "支持 `KaTeX` 数学公式与 Mermaid 图表")
      ]),
      .heading(level: 3, text: "修复"),
      .orderedList(start: 1, items: [
        MarkdownListItem(text: "修复切换文章时偶发滚动位置偏移"),
        MarkdownListItem(text: "修复部分 RSS 源摘要抓取异常")
      ]),
      .thematicBreak,
      .paragraph("**Full Changelog**: https://github.com/zlxamx/verso/compare/v0.5.0...v0.6.0")
    ])
  }

  @Test("ATX 与 Setext 标题、闭合井号及非标题井号")
  func headings() {
    let md = """
      # 一级标题
      ## 二级标题 ##
      ###### 六级标题
      #tag 不是标题

      Setext 一级
      ===========

      Setext 二级
      -----------
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .heading(level: 1, text: "一级标题"),
      .heading(level: 2, text: "二级标题"),
      .heading(level: 6, text: "六级标题"),
      .paragraph("#tag 不是标题"),
      .heading(level: 1, text: "Setext 一级"),
      .heading(level: 2, text: "Setext 二级")
    ])
  }

  @Test("任务列表、自定义起始序号与松散列表")
  func taskAndLooseLists() {
    let md = """
      - [x] 已完成功能
      - [ ] 待办事项

      3. 第三步

      4. 第四步
         续行说明
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .unorderedList([
        MarkdownListItem(text: "已完成功能", checked: true),
        MarkdownListItem(text: "待办事项", checked: false)
      ]),
      .orderedList(start: 3, items: [
        MarkdownListItem(text: "第三步"),
        MarkdownListItem(text: "第四步\n续行说明")
      ])
    ])
  }

  @Test("代码块保留原始符号，不触发标题/注释/<br> 解析")
  func fencedCodeBlocks() {
    let md = """
      ```swift
      // <!-- 保留注释 -->
      # 保留井号
      let s = "<br>"
      ```

      ~~~bash
      make dmg
      ~~~
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .codeBlock(language: "swift", code: "// <!-- 保留注释 -->\n# 保留井号\nlet s = \"<br>\""),
      .codeBlock(language: "bash", code: "make dmg")
    ])
  }

  @Test("引用块嵌套列表与段落")
  func blockquotes() {
    let md = """
      > **注意**：本次更新包含数据库结构升级。
      >
      > - 首次启动会自动备份
      > - 支持回退旧版本
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .blockquote([
        .paragraph("**注意**：本次更新包含数据库结构升级。"),
        .unorderedList([
          MarkdownListItem(text: "首次启动会自动备份"),
          MarkdownListItem(text: "支持回退旧版本")
        ])
      ])
    ])
  }

  @Test("GFM 表格解析与转义竖线")
  func tables() {
    let md = """
      | 架构 | 安装包 | 说明 |
      | :--- | :---: | ---: |
      | arm64 | `Verso-arm64.zip` | Apple Silicon |
      | universal | `A \\| B` | 兼容 |
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .table(
        headers: ["架构", "安装包", "说明"],
        rows: [
          ["arm64", "`Verso-arm64.zip`", "Apple Silicon"],
          ["universal", "`A | B`", "兼容"]
        ]
      )
    ])
  }

  @Test("HTML 注释清理、<br> 换行与行内反引号保护")
  func htmlCleanup() {
    let md = """
      <!-- 多行注释
      会被忽略 -->
      <!-- 行首注释 -->保留正文<br/>第二行
      修复 `<br>` 与 `<!-- comment -->` 的显示
      """
    let blocks = MarkdownBlockParser.parse(md)
    #expect(blocks == [
      .paragraph("保留正文\n第二行\n修复 `<br>` 与 `<!-- comment -->` 的显示")
    ])
  }

  @Test("空输入与分隔线变体")
  func emptyAndThematicBreaks() {
    #expect(MarkdownBlockParser.parse("   \n\n  ").isEmpty)
    #expect(MarkdownBlockParser.parse("---\n\n* * *\n\n___") == [
      .thematicBreak,
      .thematicBreak,
      .thematicBreak
    ])
  }
}
