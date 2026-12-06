// tests/feeds/srcset.test.ts、tests/reader/original-image.test.ts 的移植（初稿出自 Gemini）。
import Testing
import VersoDOM

private let substack =
  "https://substackcdn.com/image/fetch/$s_!sMjl!,w_424,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg 424w, "
  + "https://substackcdn.com/image/fetch/$s_!sMjl!,w_848,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg 848w"

@Suite("srcset")
struct SrcsetTests {
  @Test("地址里带逗号时不切开")
  func keepsCommasInsideUrl() {
    #expect(
      SrcsetParser.parse(substack) == [
        SrcsetCandidate(
          url:
            "https://substackcdn.com/image/fetch/$s_!sMjl!,w_424,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg",
          descriptor: "424w"
        ),
        SrcsetCandidate(
          url:
            "https://substackcdn.com/image/fetch/$s_!sMjl!,w_848,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg",
          descriptor: "848w"
        ),
      ]
    )
  }

  @Test("补全相对路径时保留 Substack 地址原样")
  func resolveKeepsSubstack() async throws {
    // resolveRelativeUrls 与 processArticleHtml 用同一个 rewriteRootUrls（在 JavaScriptCore 里跑原版 html.ts）
    let html = #"<picture><source srcset="\#(substack)"><img src="a.jpg" srcset="small.jpg 1x,big.jpg 2x"></picture>"#
    let out = try await testWorker.processArticles([
      HTMLProcessInput(rawHtml: html, baseUrl: "https://x.substack.com/p/post", snippetFallback: nil, needImage: false)
    ])[0].contentHtml
    #expect(out.contains(#"srcset="\#(substack)""#))
    #expect(out.contains(#"srcset="https://x.substack.com/p/small.jpg 1x, https://x.substack.com/p/big.jpg 2x""#))
  }

  @Test("识别旧版本切坏的 srcset")
  func detectsBrokenSrcset() {
    let broken =
      "https://substackcdn.com/image/fetch/$s_!sMjl!, https://x.substack.com/p/w_424, https://x.substack.com/p/c_limit, https://x.substack.com/p/f_webp/https%3A%2F%2Fs3.example%2Fa.jpeg 424w"
    #expect(SrcsetParser.isBroken(broken) == true)
    #expect(SrcsetParser.isBroken(substack) == false)
    #expect(SrcsetParser.isBroken("a.jpg") == false)
    #expect(SrcsetParser.isBroken("") == false)
  }
}

@Suite("pickOriginalImage")
struct OriginalImageTests {
  @Test("图片包在原图链接里时用链接地址")
  func usesEnclosingImageLink() throws {
    let linkHref = "https://ex.com/full.jpg"
    let result = try #require(
      SrcsetParser.pickOriginalImage(
        src: "https://ex.com/full-1024x768.jpg",
        srcset: nil,
        linkHref: linkHref
      )
    )
    #expect(result.src == "https://ex.com/full.jpg")
    #expect(result.fallback == "https://ex.com/full-1024x768.jpg")
    #expect(SrcsetParser.isWrappedByImageLink(linkHref: linkHref) == true)
  }

  @Test("链接不是图片文件时不用它，改用 srcset 里最大的一张")
  func ignoresNonImageLinkAndPicksLargestWidth() {
    let linkHref = "https://ex.com/post"
    let result = SrcsetParser.pickOriginalImage(
      src: "https://ex.com/s.jpg",
      srcset: "https://ex.com/s.jpg 300w, https://ex.com/l.jpg 2048w, https://ex.com/m.jpg 1024w",
      linkHref: linkHref
    )
    #expect(result?.src == "https://ex.com/l.jpg")
    #expect(SrcsetParser.isWrappedByImageLink(linkHref: linkHref) == false)
  }

  @Test("srcset 用倍率描述时取倍率最大的")
  func picksLargestDensityDescriptor() {
    let result = SrcsetParser.pickOriginalImage(
      src: "https://ex.com/a.png",
      srcset: "https://ex.com/a.png 1x, https://ex.com/a@3x.png 3x, https://ex.com/a@2x.png 2x",
      linkHref: nil
    )
    #expect(result?.src == "https://ex.com/a@3x.png")
  }

  @Test("没有更大的版本时就用正文里那张")
  func fallsBackToShownImage() throws {
    let result = try #require(
      SrcsetParser.pickOriginalImage(
        src: "https://ex.com/a.webp",
        srcset: nil,
        linkHref: nil
      )
    )
    #expect(result.src == "https://ex.com/a.webp")
    #expect(result.fallback == "https://ex.com/a.webp")
  }

  @Test("没有任何地址时返回 null")
  func returnsNilWhenNoUrlAvailable() {
    #expect(SrcsetParser.pickOriginalImage(src: nil, srcset: nil, linkHref: nil) == nil)
  }
}
