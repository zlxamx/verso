// 存下单个网页（粘贴链接）：从整页 HTML 里取标题、作者、日期、正文。一般网页用 Readability，公众号单独处理。
// 公众号有三种：图文（#js_content）、图片消息和短文字（正文在页面脚本的数据里，没有 #js_content）。

import { Readability } from '@mozilla/readability'
import { parseHTML } from 'linkedom'

export interface PageContent {
  /** ok 之外都是没取到：要验证、已删除、没有权限、要付费、没有正文 */
  status: 'ok' | 'blocked' | 'deleted' | 'private' | 'paid' | 'empty'
  title: string
  /** 站名 / 公众号名 */
  site: string
  author: string
  /** 毫秒；0 = 不知道 */
  publishedAt: number
  contentHtml: string
}

const none = (status: PageContent['status'], title = ''): PageContent => ({ status, title, site: '', author: '', publishedAt: 0, contentHtml: '' })
const squeeze = (s: string | null | undefined): string => (s ?? '').replace(/\s+/g, ' ').trim()

export function isWeChat(url: string): boolean {
  try {
    return new URL(url).hostname === 'mp.weixin.qq.com'
  } catch {
    return false
  }
}

export function extractPage(html: string, url: string): PageContent {
  return isWeChat(url) ? weChatPage(html, url) : webPage(html)
}

function meta(document: Document, ...names: string[]): string {
  for (const n of names) {
    const v = squeeze(document.querySelector(`meta[property="${n}"], meta[name="${n}"]`)?.getAttribute('content'))
    if (v) return v
  }
  return ''
}

function webPage(html: string): PageContent {
  const { document } = parseHTML(/<body[\s>]/i.test(html) ? html : `<!doctype html><html><head></head><body>${html}</body></html>`)
  const doc = document as unknown as Document
  const fallback = {
    title: meta(doc, 'og:title') || squeeze(doc.querySelector('title')?.textContent),
    site: meta(doc, 'og:site_name'),
    time: meta(doc, 'article:published_time', 'datePublished') || (doc.querySelector('article time[datetime], time[datetime]')?.getAttribute('datetime') ?? '')
  }
  const r = new Readability(doc).parse()
  if (!r?.content || !squeeze(r.textContent)) return none('empty', fallback.title)
  const time = Date.parse(r.publishedTime || fallback.time)
  return {
    status: 'ok',
    title: squeeze(r.title) || fallback.title,
    site: squeeze(r.siteName) || fallback.site,
    author: squeeze(r.byline),
    publishedAt: Number.isFinite(time) ? time : 0,
    contentHtml: r.content
  }
}

// ---------- 公众号 ----------

/** 页面脚本里 key: '…' 的值（微信把特殊字符写成 \x0a 这样） */
function scriptString(html: string, key: string): string {
  const m = new RegExp(`\\b${key}\\s*[:=]\\s*(?:window\\.\\w+\\s*=\\s*)?'((?:[^'\\\\\\n]|\\\\.)*)'`).exec(html)
  return m ? unescapeJs(m[1]) : ''
}
function unescapeJs(s: string): string {
  const named: Record<string, string> = { n: '\n', r: '', t: ' ' }
  return s.replace(/\\(?:x([0-9a-f]{2})|u([0-9a-f]{4})|([\s\S]))/gi, (_, x, u, c) => (x || u ? String.fromCharCode(parseInt(x || u, 16)) : (named[c] ?? c)))
}
const escapeAttr = (s: string): string => s.replace(/&(?!amp;)/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;')

/** 图片消息的图：只要每一项自己的 cdn_url（后面跟着 width），里面还嵌着水印图、分享封面 */
function weChatImages(html: string): string[] {
  const from = html.indexOf('picture_page_info_list')
  if (from < 0) return []
  const out = new Set<string>()
  for (const m of html.slice(from).matchAll(/cdn_url:\s*'([^']+)',\s*width:/g)) out.add(unescapeJs(m[1]).replace(/&amp;/g, '&'))
  return [...out].filter((u) => /^https?:\/\//.test(u))
}

function weChatPage(html: string, url: string): PageContent {
  if (new URL(url).pathname.includes('appmsgcaptcha')) return none('blocked')
  const { document } = parseHTML(html)
  const doc = document as unknown as Document
  const body = doc.querySelector('#js_content')
  const stamp = /\bct\s*=\s*"(\d{10})"/.exec(html)?.[1] ?? /\bori_create_time:\s*'(\d{10})'/.exec(html)?.[1]
  const page: PageContent = {
    status: 'ok',
    title: meta(doc, 'og:title') || squeeze(scriptString(html, 'msg_title')),
    site: squeeze(doc.querySelector('#js_name')?.textContent) || squeeze(scriptString(html, 'nick_name')),
    author: meta(doc, 'author'),
    publishedAt: stamp ? Number(stamp) * 1000 : 0,
    contentHtml: ''
  }
  if (body) {
    page.contentHtml = cleanWeChat(body)
    body.remove()
  } else {
    const text = scriptString(html, 'content_noencode')
    const paras = text.split(/\n+/).filter((l) => squeeze(l)).map((l) => `<p>${l}</p>`)
    page.contentHtml = paras.join('') + weChatImages(html).map((u) => `<p><img src="${escapeAttr(u)}"></p>`).join('')
    // 短文字没有标题，微信拿整段正文当标题
    const first = squeeze(text.replace(/<[^>]*>/g, '').split('\n').find((l) => squeeze(l)))
    if (first && page.title.length > first.length && squeeze(page.title.replace(/\\n/g, ' ')).startsWith(first)) page.title = first
    // 按完整字符截：切成半个的 emoji，Swift 那边解不了 JSON
    const chars = Array.from(page.title)
    if (chars.length > 60) page.title = chars.slice(0, 60).join('') + '…'
  }
  for (const n of Array.from(doc.querySelectorAll('script, style, template, noscript'))) n.remove()
  const around = squeeze(doc.documentElement?.textContent)
  const has = (...marks: string[]): boolean => marks.some((m) => around.includes(m))
  if (has('付费后阅读', '购买后阅读', '剩余内容需付费')) return none('paid', page.title)
  if (page.contentHtml) return page
  if (has('环境异常', '访问过于频繁', '完成验证')) return none('blocked')
  if (has('已被发布者删除', '该内容已删除', '文章已被删除')) return none('deleted')
  if (has('仅部分用户可见', '仅对指定用户可见', '无权查看', '该内容仅限', '因违规无法查看', '该内容无法查看', '此内容已被屏蔽')) return none('private')
  return none('empty', page.title)
}

/** 图片换成真地址；去掉排版用的属性和看不见的东西。没有字也没有图时返回空 */
function cleanWeChat(root: Element): string {
  for (const n of Array.from(root.querySelectorAll('script, style, svg, iframe, mp-common-profile, mp-style-type, mpvoice'))) n.remove()
  const keep = new Set(['src', 'href', 'alt', 'colspan', 'rowspan'])
  for (const n of Array.from(root.querySelectorAll('*'))) {
    if (/display:\s*none/i.test(n.getAttribute('style') ?? '')) {
      n.remove()
      continue
    }
    if (n.tagName === 'IMG') {
      const src = n.getAttribute('data-src') || n.getAttribute('src') || ''
      if (!/^https?:\/\//.test(src)) {
        n.remove()
        continue
      }
      n.setAttribute('src', src)
    }
    for (const name of n.getAttributeNames()) if (!keep.has(name)) n.removeAttribute(name)
  }
  return squeeze(root.textContent) || root.querySelector('img') ? root.innerHTML : ''
}
