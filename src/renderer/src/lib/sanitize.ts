import DOMPurify from 'dompurify'

// 所有来自订阅源的 HTML（正文、节目简介、译文）渲染前必须经过这里。

const purifier = DOMPurify(window)

purifier.addHook('afterSanitizeAttributes', (node) => {
  if (node.tagName === 'A') {
    const href = node.getAttribute('href') ?? ''
    if (!/^https?:\/\//i.test(href)) node.removeAttribute('href')
    node.setAttribute('rel', 'noreferrer noopener')
    node.setAttribute('target', '_blank') // 主进程会拦截并交给系统浏览器
  }
  if (node.tagName === 'IMG') {
    node.setAttribute('referrerpolicy', 'no-referrer') // 绕过大部分防盗链
    node.setAttribute('loading', 'lazy')
  }
})

/** 正文：保留常见排版标签和 Verso 自己的切段标记 */
export function sanitizeArticle(html: string): string {
  return purifier.sanitize(html, {
    ADD_ATTR: ['data-block-id', 'data-verso-lead', 'referrerpolicy', 'loading', 'target'],
    FORBID_TAGS: ['style', 'iframe', 'form', 'input', 'button', 'object', 'embed'],
    FORBID_ATTR: ['style', 'class', 'id']
  })
}

/** 译文：只允许 a / strong / em / code / sup / sub */
export function sanitizeTranslation(html: string): string {
  return purifier.sanitize(html, {
    ALLOWED_TAGS: ['a', 'strong', 'em', 'code', 'sup', 'sub'],
    ALLOWED_ATTR: ['href', 'rel', 'target']
  })
}
