import { Readability } from '@mozilla/readability'
import { parseHTML } from 'linkedom'
import { VersoFailure } from '@shared/errors'
import type { MainDeps } from '../../deps'
import { countWords, htmlToPlainText, resolveRelativeUrls } from './html'
import { fetchText } from './http'
import { extractFirstHtmlImage } from './parser'

export const FULLTEXT_FAILED_MESSAGE = '没能抓取到全文，可能需要登录或付费。可以在浏览器中打开原文。'

/**
 * 全文替换正文后的列表缩略图。
 * 旧缩略图取自旧正文（feed 里的相对路径可能按文章地址补错，如 bitsflow.org）时，改用全文里的第一张图，
 * 全文的地址按网页实际位置补全，更可靠；来自 media:thumbnail 等标签的缩略图不在旧正文里，保留不动。
 */
export function coverAfterFullText(oldCover: string | null, oldHtml: string, newHtml: string): string | null {
  if (oldCover && !oldHtml.includes(oldCover)) return oldCover
  return extractFirstHtmlImage(newHtml, null) ?? oldCover
}

export interface ExtractedFullText {
  contentHtml: string
  wordCount: number
}

function ensureHtmlDocument(rawHtml: string): string {
  const lower = rawHtml.slice(0, 512).toLowerCase()
  if (lower.includes('<html') && lower.includes('<body')) {
    return rawHtml
  }
  return `<!doctype html><html><head><meta charset="utf-8"></head><body>${rawHtml}</body></html>`
}

/** 抓取文章原文网页并用 Readability 提取正文，补全相对路径 */
export async function extractArticleFullText(
  deps: MainDeps,
  articleUrl: string | null,
  existingContentHtml: string
): Promise<ExtractedFullText> {
  if (!articleUrl || !/^https?:\/\//i.test(articleUrl)) {
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, 'article url is missing or invalid')
  }

  let res: Awaited<ReturnType<typeof fetchText>>
  try {
    res = await fetchText(deps.fetch, articleUrl, {
      accept: 'text/html, application/xhtml+xml;q=0.9, */*;q=0.8'
    })
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err)
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, detail)
  }

  if (res.status < 200 || res.status >= 300 || !res.body.trim()) {
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, `HTTP ${res.status}`)
  }

  let parsedContent: string | null | undefined
  try {
    const { document } = parseHTML(ensureHtmlDocument(res.body))
    const reader = new Readability(document)
    const parsed = reader.parse()
    parsedContent = parsed?.content
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err)
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, detail)
  }

  if (!parsedContent) {
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, 'readability returned empty content')
  }

  const baseUrl = res.url || articleUrl
  const contentHtml = resolveRelativeUrls(parsedContent, baseUrl)
  const newPlain = htmlToPlainText(contentHtml)
  const oldPlain = htmlToPlainText(existingContentHtml)

  if (!newPlain || (oldPlain.length > 0 && newPlain.length < oldPlain.length)) {
    throw new VersoFailure('FULLTEXT_FAILED', FULLTEXT_FAILED_MESSAGE, 'extracted text is shorter than existing content')
  }

  const wordCount = countWords(contentHtml)
  return { contentHtml, wordCount }
}
