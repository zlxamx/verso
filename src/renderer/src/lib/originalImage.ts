// 点开正文图片时，尽量找到比正文里显示的那张更大的版本（原图）。

const IMAGE_EXT_RE = /\.(?:jpe?g|png|webp|avif|gif)$/i

/** 链接是否直接指向一个图片文件（常见于 WordPress 等把正文图包在原图链接里的写法） */
function isImageLink(href: string | null): href is string {
  if (!href) return false
  try {
    const url = new URL(href)
    return (url.protocol === 'http:' || url.protocol === 'https:') && IMAGE_EXT_RE.test(url.pathname)
  } catch {
    return false
  }
}

/** srcset 里宽度（w）或倍率（x）最大的那一项 */
function largestSrcsetCandidate(srcset: string | null): string | null {
  if (!srcset) return null
  let best: string | null = null
  let bestSize = -1
  for (const part of srcset.split(',')) {
    const [url, descriptor = '1x'] = part.trim().split(/\s+/)
    if (!url) continue
    const size = Number.parseFloat(descriptor)
    if (Number.isFinite(size) && size > bestSize) {
      best = url
      bestSize = size
    }
  }
  return best
}

/**
 * src：预览要加载的图（原图链接 > srcset 最大项 > 正文里正在显示的那张）
 * fallback：src 加载失败时退回的、正文里正在显示的那张
 */
export function pickOriginalImage(img: Element): { src: string; fallback: string } | null {
  const shown = (img as HTMLImageElement).currentSrc || img.getAttribute('src')
  const linkHref = img.closest('a')?.getAttribute('href') ?? null
  const src = (isImageLink(linkHref) ? linkHref : null) ?? largestSrcsetCandidate(img.getAttribute('srcset')) ?? shown
  if (!src) return null
  return { src, fallback: shown || src }
}

/** 图片外面包着的链接是否指向图片文件：是的话点击应该打开预览，而不是去浏览器 */
export function isWrappedByImageLink(img: Element): boolean {
  return isImageLink(img.closest('a')?.getAttribute('href') ?? null)
}
