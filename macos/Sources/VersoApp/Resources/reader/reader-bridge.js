// 阅读页桥接（契约 §4）：Swift 通过 callAsyncJavaScript 调用全局 VersoReader；
// 页面通过 webkit.messageHandlers.verso.postMessage 通知 Swift。
// 净化规则与 src/renderer/src/lib/sanitize.ts 相同；译文插入规则与 BilingualBody.tsx 相同。
;(function () {
  'use strict'

  // ---------- 净化 ----------

  /** 与 src/shared/srcset.ts 的 parseSrcset 相同：地址读到空白为止，逗号只在描述符之后才分隔 */
  function parseSrcset(srcset) {
    var out = []
    var i = 0
    while (i < srcset.length) {
      while (i < srcset.length && /[\s,]/.test(srcset.charAt(i))) i++
      if (i >= srcset.length) break
      var end = i
      while (end < srcset.length && !/\s/.test(srcset.charAt(end))) end++
      var url = srcset.slice(i, end)
      i = end
      var descriptor = ''
      if (url.endsWith(',')) {
        url = url.replace(/,+$/, '')
      } else {
        var comma = srcset.indexOf(',', i)
        var stop = comma === -1 ? srcset.length : comma
        descriptor = srcset.slice(i, stop).trim()
        i = stop + 1
      }
      if (url) out.push({ url: url, descriptor: descriptor })
    }
    return out
  }
  function isBrokenSrcset(srcset) {
    return parseSrcset(srcset).filter(function (c) { return !c.descriptor }).length > 1
  }

  DOMPurify.addHook('afterSanitizeAttributes', function (node) {
    if (node.tagName === 'A') {
      var href = node.getAttribute('href') || ''
      if (!/^https?:\/\//i.test(href)) node.removeAttribute('href')
      node.setAttribute('rel', 'noreferrer noopener')
      node.setAttribute('target', '_blank')
    }
    if (node.tagName === 'IMG') {
      node.setAttribute('referrerpolicy', 'no-referrer')
      node.setAttribute('loading', 'lazy')
    }
    if ((node.tagName === 'IMG' || node.tagName === 'SOURCE') && isBrokenSrcset(node.getAttribute('srcset') || '')) {
      node.removeAttribute('srcset')
    }
  })

  function sanitizeArticle(html) {
    return DOMPurify.sanitize(html, {
      ADD_ATTR: ['data-block-id', 'data-verso-lead', 'referrerpolicy', 'loading', 'target'],
      FORBID_TAGS: ['style', 'iframe', 'form', 'input', 'button', 'object', 'embed'],
      ADD_FORBID_CONTENTS: ['button'],
      FORBID_ATTR: ['style', 'class', 'id']
    })
  }
  function sanitizeTranslation(html) {
    return DOMPurify.sanitize(html, {
      ALLOWED_TAGS: ['a', 'strong', 'em', 'code', 'sup', 'sub'],
      ALLOWED_ATTR: ['href', 'rel', 'target']
    })
  }

  // ---------- 状态 ----------

  var INSIDE = { LI: 1, TD: 1, TH: 1, DT: 1, DD: 1 }
  var root = null
  var articleId = null
  var running = false
  var blocks = {}
  var inserted = new Map() // blockId -> { node, key }

  function post(msg) {
    try {
      window.webkit.messageHandlers.verso.postMessage(msg)
    } catch (e) {}
  }

  function stateKey(b) {
    if (!b) return 'none'
    if (b.status === 'done') return 'done:' + (b.html || '')
    if (b.status === 'failed') return 'failed:' + ((b.error && b.error.message) || '')
    if (b.status === 'pending' && running) return 'pending'
    return 'none'
  }

  function render(node, b, heading) {
    var cls = ['verso-zh']
    if (heading) cls.push('verso-zh-heading')
    if (b.status === 'failed') cls.push('verso-zh-failed')
    if (b.status === 'pending') cls.push('verso-zh-pending')
    node.className = cls.join(' ')
    node.removeAttribute('role')
    node.removeAttribute('aria-label')
    if (b.status === 'done') {
      node.innerHTML = sanitizeTranslation(b.html || '')
    } else if (b.status === 'failed') {
      node.textContent = ''
      var msg = document.createElement('span')
      msg.textContent = '此段翻译失败（' + ((b.error && b.error.message) || '未知错误') + '）'
      var btn = document.createElement('button')
      btn.type = 'button'
      btn.textContent = '重试'
      btn.setAttribute('data-verso-retry', '')
      node.append(msg, btn)
    } else if (b.status === 'pending' && running) {
      node.setAttribute('role', 'status')
      node.setAttribute('aria-label', '等待翻译')
      node.innerHTML = '<span></span><span></span>'
    }
  }

  function blockEl(id) {
    return root.querySelector('[data-block-id="' + CSS.escape(id) + '"]')
  }

  function apply(id, b) {
    var el = blockEl(id)
    if (!el) return
    var key = stateKey(b)
    var prev = inserted.get(id)
    if (b && b.status === 'done') el.setAttribute('data-verso-has-zh', '')
    else el.removeAttribute('data-verso-has-zh')
    if (prev && prev.key === key) return
    if (key === 'none') {
      if (prev) prev.node.remove()
      inserted.delete(id)
      return
    }
    var node = prev ? prev.node : document.createElement('div')
    node.setAttribute('data-verso-for', id)
    node.lang = 'zh-CN'
    render(node, b, /^H[1-6]$/.test(el.tagName))
    if (!prev) {
      if (INSIDE[el.tagName]) el.appendChild(node)
      else el.insertAdjacentElement('afterend', node)
    }
    inserted.set(id, { node: node, key: key })
  }

  // ---------- 滚动锚点 ----------

  function displayed(el) {
    return !!el && el.getClientRects().length > 0
  }
  /** 某段在屏幕上的「代表」：原文显示时用原文，否则用译文节点 */
  function representative(id) {
    var el = blockEl(id)
    if (displayed(el)) return el
    var zh = inserted.get(id)
    return zh && displayed(zh.node) ? zh.node : null
  }
  /** 视口顶部第一个可见段落 */
  function topAnchor() {
    var els = root.querySelectorAll('[data-block-id]')
    for (var i = 0; i < els.length; i++) {
      var id = els[i].getAttribute('data-block-id')
      var rep = representative(id)
      if (rep && rep.getBoundingClientRect().bottom > 0) return { id: id, top: rep.getBoundingClientRect().top }
    }
    return null
  }

  function setModeClass(mode) {
    root.classList.toggle('verso-hide-zh', mode === 'original')
    root.classList.toggle('verso-only-zh', mode === 'zh')
  }

  // ---------- 事件 ----------

  document.addEventListener(
    'click',
    function (e) {
      var t = e.target
      var retry = t.closest && t.closest('[data-verso-retry]')
      if (retry) {
        e.preventDefault()
        var holder = retry.closest('[data-verso-for]')
        if (holder && !retry.disabled) {
          retry.disabled = true
          retry.textContent = '正在重新翻译这一段…'
          post({ type: 'retryBlock', blockId: holder.getAttribute('data-verso-for') })
        }
        return
      }
      var a = t.closest && t.closest('a[href]')
      var img = t.tagName === 'IMG' ? t : null
      if (img && !a) {
        e.preventDefault()
        post({ type: 'openImage', src: img.currentSrc || img.src, srcset: img.getAttribute('srcset') || '', linkHref: null })
        return
      }
      if (a) {
        e.preventDefault()
        var href = a.getAttribute('href') || ''
        if (/^https?:\/\//i.test(href)) post({ type: 'openLink', url: href })
      }
    },
    true
  )

  // ---------- 对 Swift 暴露的接口 ----------

  window.VersoReader = {
    loadArticle: function (a) {
      articleId = a.articleId
      running = !!a.running
      blocks = a.blocks || {}
      inserted.clear()
      root.innerHTML = sanitizeArticle(a.segmentedHtml || '')
      root.lang = a.lang || 'en'
      setModeClass(a.mode || 'bilingual')
      var ids = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < ids.length; i++) {
        var id = ids[i].getAttribute('data-block-id')
        apply(id, blocks[id])
      }
      window.scrollTo(0, 0)
      return ids.length
    },

    applyBlock: function (id, block, isRunning) {
      running = !!isRunning
      blocks[id] = block
      apply(id, block)
    },

    setRunning: function (isRunning) {
      running = !!isRunning
      inserted.forEach(function (_, id) {
        apply(id, blocks[id])
      })
    },

    setMode: function (mode) {
      var anchor = topAnchor()
      setModeClass(mode)
      if (anchor) {
        var rep = representative(anchor.id)
        if (rep) window.scrollBy(0, rep.getBoundingClientRect().top - anchor.top)
      }
      return anchor ? anchor.id : null
    },

    setAppearance: function (a) {
      var s = document.documentElement.style
      if (a.font) s.setProperty('--reader-font', a.font === 'serif' ? 'var(--font-serif)' : 'var(--font-sans)')
      if (a.fontSize) s.setProperty('--reader-font-size', a.fontSize + 'px')
      if (a.lineHeight) s.setProperty('--reader-line-height', { compact: '1.6', normal: '1.75', relaxed: '1.9' }[a.lineHeight] || '1.75')
      if (a.accent) s.setProperty('--color-accent', a.accent)
      document.documentElement.setAttribute('data-zh-quote', a.quoteStyle === false ? 'off' : 'on')
      document.documentElement.setAttribute('data-reduce-motion', a.reduceMotion ? 'on' : 'off')
    },

    visibleBlockIds: function () {
      var out = []
      var h = window.innerHeight
      var els = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < els.length; i++) {
        var id = els[i].getAttribute('data-block-id')
        var rep = representative(id)
        if (!rep) continue
        var r = rep.getBoundingClientRect()
        if (r.bottom > 0 && r.top < h) out.push(id)
        else if (out.length) break
      }
      return out
    },

    scrollPage: function (dir) {
      window.scrollBy({ top: (dir === 'up' ? -1 : 1) * window.innerHeight * 0.85, behavior: 'smooth' })
    },

    setPrintMode: function (on) {
      document.documentElement.classList.toggle('verso-print', !!on)
    },

    /** 调试 / 验收用：视口顶部第一个可见段落及其位置 */
    anchor: function () {
      return topAnchor()
    },
    anchorTopOf: function (id) {
      var rep = representative(id)
      return rep ? rep.getBoundingClientRect().top : null
    }
  }

  document.addEventListener('DOMContentLoaded', function () {
    root = document.getElementById('verso-article')
    post({ type: 'ready' })
  })
})()
