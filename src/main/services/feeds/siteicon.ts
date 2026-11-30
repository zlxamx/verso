import type { MainDeps } from '../../deps'
import { extractHtmlLinks } from './discover'
import { fetchText, resolveAbsoluteUrl } from './http'

/** 订阅源自身没带图标时，到站点找：先看首页 <link rel="icon">，再试 /favicon.ico；找不到返回 null，不抛异常 */
export async function findSiteIcon(deps: MainDeps, siteUrl: string): Promise<string | null> {
  try {
    const res = await fetchText(deps.fetch, siteUrl, { accept: 'text/html,*/*;q=0.8' })
    if (res.status >= 200 && res.status < 300) {
      const { iconUrl } = extractHtmlLinks(res.body, res.url || siteUrl)
      if (iconUrl) return iconUrl
    }
  } catch {
    // 首页打不开就继续试 /favicon.ico
  }

  const faviconUrl = resolveAbsoluteUrl('/favicon.ico', siteUrl)
  if (!faviconUrl) return null
  try {
    const res = await fetchText(deps.fetch, faviconUrl, { accept: 'image/*' })
    const type = res.headers.get('content-type') ?? ''
    if (res.status >= 200 && res.status < 300 && type.startsWith('image/')) return res.url || faviconUrl
  } catch {
    // 忽略
  }
  return null
}
