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

  DOMPurify.addHook('beforeSanitizeAttributes', function (node) {
    if (node.nodeType !== 1) return
    var tag = node.tagName
    if (tag === 'CODE' || tag === 'PRE' || tag === 'DIV') {
      var cls = node.getAttribute('class') || ''
      var lang = (node.getAttribute('data-lang') || '').trim().toLowerCase()
      if (lang === 'mermaid' || /(?:^|\s)(?:language-mermaid|lang-mermaid|mermaid)(?:\s|$)/i.test(cls)) {
        node.setAttribute('data-verso-mermaid', '1')
      }
    }
  })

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
      ADD_ATTR: ['data-block-id', 'data-verso-lead', 'data-verso-mermaid', 'referrerpolicy', 'loading', 'target'],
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
  var FALLBACK_PALETTE = ['#5b3fd1', '#c2410c', '#0b57b8', '#b4232c', '#374151', '#a16207', '#0f766e', '#7c2d12', '#1f3a5f', '#9d174d']
  var page = null
  var root = null
  var header = null
  var headerData = null
  var articleId = null
  var running = false
  var blocks = {}
  var inserted = new Map() // blockId -> { node, key }
  var lastSticky = false
  var lastPct = -1
  var scrollRaf = 0
  var scrollTimers = new WeakMap()
  var sbTrack = null
  var sbThumb = null
  var sbHideTimer = 0
  var sbDragging = false
  var sbDragStartY = 0
  var sbDragStartScroll = 0
  var currentMode = 'bilingual'
  var tocWrap = null
  var tocMinimap = null
  var tocPopover = null
  var tocItems = []
  var tocActiveIdx = -1
  var articleGen = 0
  var mermaidSeq = 0
  var mermaidItems = []
  var mermaidLoader = null
  var mermaidRenderChain = Promise.resolve()

  // ---------- 数学公式（KaTeX） ----------

  var MATH_SKIP_TAGS = {
    PRE: 1, CODE: 1, SCRIPT: 1, STYLE: 1, TEXTAREA: 1, NOSCRIPT: 1,
    KBD: 1, SAMP: 1, SVG: 1, MATH: 1, OPTION: 1
  }
  var MATH_HINT_RE = /\$|\\[([\]]/

  function isEscaped(text, idx) {
    var count = 0
    for (var i = idx - 1; i >= 0 && text.charAt(i) === '\\'; i--) count++
    return (count & 1) === 1
  }

  function findClosing(text, start, delim, allowNewline) {
    var i = start
    while (i < text.length) {
      var ch = text.charAt(i)
      if (!allowNewline && (ch === '\n' || ch === '\r')) return -1
      if (text.startsWith(delim, i) && !isEscaped(text, i)) return i
      i++
    }
    return -1
  }

  /**
   * 拆分一段文本里的 LaTeX 定界符：
   * - 块级：$$...$$、\[...\]（可跨行）
   * - 行内：\(...\)，以及保守版单 $...$（不跨行、首尾无空白、前非字母数字、后非字母数字下划线，避免误伤 $100-$200 / $HOME/$USER）
   */
  function splitMathSegments(text) {
    if (!text || !MATH_HINT_RE.test(text)) return null
    var out = []
    var bufStart = 0
    var i = 0
    var len = text.length
    var hasMath = false

    function flushPlain(end) {
      if (end > bufStart) out.push({ type: 'text', content: text.slice(bufStart, end) })
    }

    while (i < len) {
      var ch = text.charAt(i)
      if (ch === '\\' && !isEscaped(text, i) && i + 1 < len) {
        var next = text.charAt(i + 1)
        if (next === '(' || next === '[') {
          var close = next === '(' ? '\\)' : '\\]'
          var end = findClosing(text, i + 2, close, next === '[')
          if (end > i + 2) {
            var body = text.slice(i + 2, end)
            if (body.trim()) {
              flushPlain(i)
              out.push({ type: 'math', display: next === '[', content: body })
              hasMath = true
              i = end + 2
              bufStart = i
              continue
            }
          }
        }
        i++
        continue
      }

      if (ch === '$' && !isEscaped(text, i)) {
        // 块级 $$...$$
        if (text.charAt(i + 1) === '$') {
          var endDD = findClosing(text, i + 2, '$$', true)
          if (endDD > i + 2) {
            var bodyDD = text.slice(i + 2, endDD)
            if (bodyDD.trim()) {
              flushPlain(i)
              out.push({ type: 'math', display: true, content: bodyDD })
              hasMath = true
              i = endDD + 2
              bufStart = i
              continue
            }
          }
          i += 2
          continue
        }

        // 行内 $...$（保守边界）
        var prev = i > 0 ? text.charAt(i - 1) : ''
        var afterOpen = i + 1 < len ? text.charAt(i + 1) : ''
        if (!/[0-9A-Za-z]/.test(prev) && afterOpen && !/[\s$]/.test(afterOpen)) {
          var j = i + 1
          var matched = -1
          while (j < len) {
            var c = text.charAt(j)
            if (c === '\n' || c === '\r') break
            if (c === '$' && !isEscaped(text, j)) {
              // 不与 $$ 混配
              if (text.charAt(j + 1) === '$') break
              var beforeClose = text.charAt(j - 1)
              var afterClose = j + 1 < len ? text.charAt(j + 1) : ''
              if (!/\s/.test(beforeClose) && !/[0-9A-Za-z_]/.test(afterClose)) {
                matched = j
                break
              }
            }
            j++
          }
          if (matched > i + 1) {
            var bodyInline = text.slice(i + 1, matched)
            if (bodyInline.trim()) {
              flushPlain(i)
              out.push({ type: 'math', display: false, content: bodyInline })
              hasMath = true
              i = matched + 1
              bufStart = i
              continue
            }
          }
        }
      }
      i++
    }

    if (!hasMath) return null
    flushPlain(len)
    return out
  }

  function renderMathInContainer(container) {
    if (!container || !window.katex || typeof window.katex.renderToString !== 'function') return
    if (!MATH_HINT_RE.test(container.textContent || '')) return

    var textNodes = []
    function collect(node) {
      for (var c = node.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 3) {
          if (MATH_HINT_RE.test(c.nodeValue || '')) textNodes.push(c)
        } else if (c.nodeType === 1) {
          if (MATH_SKIP_TAGS[c.tagName]) continue
          if (c.hasAttribute('data-verso-mermaid')) continue
          if (c.classList && (c.classList.contains('katex') || c.classList.contains('verso-mermaid'))) continue
          collect(c)
        }
      }
    }
    collect(container)

    for (var i = 0; i < textNodes.length; i++) {
      var tn = textNodes[i]
      if (!tn.parentNode) continue
      var segments = splitMathSegments(tn.nodeValue || '')
      if (!segments) continue
      var frag = document.createDocumentFragment()
      for (var k = 0; k < segments.length; k++) {
        var seg = segments[k]
        if (seg.type === 'text') {
          frag.appendChild(document.createTextNode(seg.content))
        } else {
          try {
            var rendered = window.katex.renderToString(seg.content, {
              displayMode: seg.display,
              throwOnError: false,
              strict: 'ignore',
              trust: false
            })
            var wrap = document.createElement('span')
            wrap.innerHTML = rendered
            while (wrap.firstChild) frag.appendChild(wrap.firstChild)
          } catch (e) {
            frag.appendChild(document.createTextNode(seg.display ? '$$' + seg.content + '$$' : '$' + seg.content + '$'))
          }
        }
      }
      tn.parentNode.replaceChild(frag, tn)
    }
  }

  // ---------- Mermaid 图表 ----------

  var MERMAID_RENDER_TIMEOUT_MS = 8000
  var MERMAID_DIV_FORBID_SELECTOR = 'p,img,video,audio,table,ul,ol,h1,h2,h3,h4,h5,h6,a,blockquote,pre'

  function isDarkTheme() {
    if (document.documentElement.classList.contains('verso-print')) return false
    return !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches)
  }

  function cssVar(name, fallback) {
    try {
      var v = getComputedStyle(document.documentElement).getPropertyValue(name).trim()
      return v || fallback
    } catch (e) {
      return fallback
    }
  }

  function ensureMermaid() {
    if (window.mermaid && typeof window.mermaid.render === 'function') return Promise.resolve(window.mermaid)
    if (mermaidLoader) return mermaidLoader
    mermaidLoader = new Promise(function (resolve, reject) {
      if (!document.head) {
        reject(new Error('document.head unavailable'))
        return
      }
      var s = document.createElement('script')
      s.src = 'mermaid.min.js'
      s.onload = function () {
        if (window.mermaid && typeof window.mermaid.render === 'function') resolve(window.mermaid)
        else reject(new Error('mermaid global missing'))
      }
      s.onerror = function () {
        mermaidLoader = null
        reject(new Error('failed to load mermaid.min.js'))
      }
      document.head.appendChild(s)
    })
    return mermaidLoader
  }

  function configureMermaid(mermaid) {
    var dark = isDarkTheme()
    var bg = cssVar('--color-bg', dark ? '#1a1a1c' : '#ffffff')
    var surface = dark ? '#242429' : '#fafafa'
    var tint = cssVar('--color-code', dark ? '#222226' : '#f4f4f5')
    var border = dark ? '#45454d' : '#c8c8d0'
    var line = dark ? '#7e7e8a' : '#8a8a96'
    var ink = cssVar('--color-ink', dark ? '#eeeef0' : '#1a1a1a')
    var muted = cssVar('--color-muted', dark ? '#b0b0b8' : '#525252')
    var fontFamily = cssVar('--reader-font', "-apple-system, 'PingFang SC', system-ui, sans-serif")

    var themeCSS = [
      '.node rect, .node circle, .node ellipse { rx: 6px; ry: 6px; }',
      '.edgePaths .path, .flowchart-link { stroke-width: 1.3px; stroke-linecap: round; }',
      '.edgeLabel text { fill: ' + muted + '; }',
      '.edgeLabel rect { opacity: 1; rx: 4px; ry: 4px; }',
      '.marker path, .arrowheadPath { fill: ' + line + '; stroke: ' + line + '; }',
      '.cluster rect { rx: 8px; ry: 8px; stroke: ' + border + '; }'
    ].join('')

    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      suppressErrorRendering: true,
      theme: 'base',
      look: 'classic',
      fontFamily: fontFamily,
      themeCSS: themeCSS,
      themeVariables: {
        darkMode: dark,
        fontSize: '14px',
        background: bg,
        mainBkg: surface,
        primaryColor: surface,
        primaryTextColor: ink,
        primaryBorderColor: border,
        nodeBorder: border,
        nodeTextColor: ink,
        secondaryColor: tint,
        tertiaryColor: bg,
        lineColor: line,
        defaultLinkColor: line,
        textColor: ink,
        titleColor: ink,
        edgeLabelBackground: bg,
        clusterBkg: 'transparent',
        clusterBorder: border,
        actorBkg: surface,
        actorBorder: border,
        actorTextColor: ink,
        actorLineColor: line,
        signalColor: line,
        signalTextColor: muted,
        labelBoxBkgColor: bg,
        labelBoxBorderColor: border,
        labelTextColor: ink,
        loopTextColor: ink,
        activationBkgColor: tint,
        activationBorderColor: border,
        noteBkgColor: tint,
        noteBorderColor: border,
        noteTextColor: ink,
        pieTitleTextColor: ink,
        pieLegendTextColor: ink,
        pieSectionTextColor: dark ? '#111113' : '#1a1a1a',
        pieStrokeColor: bg,
        pieOuterStrokeColor: border
      },
      htmlLabels: false,
      flowchart: {
        htmlLabels: false,
        useMaxWidth: true,
        curve: 'basis',
        nodeSpacing: 28,
        rankSpacing: 36,
        padding: 12,
        wrappingWidth: 260
      },
      sequence: { useMaxWidth: true },
      gantt: { useMaxWidth: true },
      pie: { useMaxWidth: true }
    })
  }

  function collectMermaidItems(container) {
    var nodes = container.querySelectorAll('[data-verso-mermaid]')
    var items = []
    var seenSources = new Set()
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i]
      if (n.tagName === 'DIV' && n.querySelector(MERMAID_DIV_FORBID_SELECTOR)) continue
      var source = n.tagName === 'CODE' && n.parentElement && n.parentElement.tagName === 'PRE' ? n.parentElement : n
      if (seenSources.has(source)) continue
      seenSources.add(source)
      var text = (n.textContent || '').trim()
      if (!text) continue
      source.classList.add('verso-mermaid-source')
      var holder = document.createElement('div')
      holder.className = 'verso-mermaid'
      holder.setAttribute('data-verso-mermaid-holder', '1')
      holder.hidden = true
      if (source.parentNode) source.parentNode.insertBefore(holder, source)
      items.push({ source: source, holder: holder, text: text })
    }
    return items
  }

  function renderMermaidItems(gen) {
    if (!mermaidItems.length) return Promise.resolve()
    var snapshot = mermaidItems.slice()
    var run = mermaidRenderChain.then(function () {
      if (gen !== articleGen) return
      return ensureMermaid()
        .then(function (mermaid) {
          if (gen !== articleGen) return
          configureMermaid(mermaid)
          return snapshot.reduce(function (chain, item) {
            return chain.then(function () {
              if (gen !== articleGen || !item.holder.isConnected) return
              var id = 'verso-mmd-' + gen + '-' + (++mermaidSeq)
              var timer = 0
              var timeout = new Promise(function (_, reject) {
                timer = setTimeout(function () { reject(new Error('mermaid timeout')) }, MERMAID_RENDER_TIMEOUT_MS)
              })
              return Promise.race([Promise.resolve().then(function () { return mermaid.render(id, item.text) }), timeout])
                .then(function (res) {
                  clearTimeout(timer)
                  if (gen !== articleGen || !item.holder.isConnected) return
                  if (res && res.svg) {
                    item.holder.innerHTML = res.svg
                    item.holder.hidden = false
                    item.source.hidden = true
                  } else {
                    item.holder.hidden = true
                    item.source.hidden = false
                  }
                })
                .catch(function () {
                  clearTimeout(timer)
                  var leftover = document.getElementById('d' + id) || document.getElementById(id)
                  if (leftover && leftover.parentNode) leftover.parentNode.removeChild(leftover)
                  if (item.holder.isConnected) item.holder.hidden = true
                  if (item.source.isConnected) item.source.hidden = false
                })
            })
          }, Promise.resolve())
        })
        .catch(function () {
          snapshot.forEach(function (item) {
            if (item.holder.isConnected) item.holder.hidden = true
            if (item.source.isConnected) item.source.hidden = false
          })
        })
        .then(function () {
          if (gen === articleGen) updateScrollbar()
        })
    })
    mermaidRenderChain = run.catch(function () {})
    return run
  }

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
      renderMathInContainer(node)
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
    currentMode = mode || 'bilingual'
    // 头部也跟着切：只看原文时不显示标题译文，只看译文时标题换成译文
    ;[root, header].forEach(function (n) {
      n.classList.toggle('verso-hide-zh', currentMode === 'original')
      n.classList.toggle('verso-only-zh', currentMode === 'zh')
    })
  }

  // ---------- 右侧极简目录刻度（TOC Minimap） ----------

  function setupToc() {
    if (tocWrap || !document.body) return
    tocWrap = el('div', null)
    tocWrap.id = 'verso-toc'
    tocWrap.hidden = true
    tocWrap.setAttribute('data-print', 'hide')
    tocMinimap = el('div', null)
    tocMinimap.id = 'verso-toc-minimap'
    tocMinimap.setAttribute('aria-label', '文章大纲')
    tocPopover = el('nav', null)
    tocPopover.id = 'verso-toc-popover'
    tocPopover.setAttribute('aria-label', '目录跳转')
    tocWrap.appendChild(tocMinimap)
    tocWrap.appendChild(tocPopover)
    document.body.appendChild(tocWrap)
  }

  function updateTocActive(force) {
    if (!tocWrap || tocWrap.hidden || !tocItems.length) return
    var active = 0
    for (var i = 0; i < tocItems.length; i++) {
      var target = tocItems[i].el
      if (target && target.getBoundingClientRect().top <= 108) active = i
    }
    if (!force && active === tocActiveIdx) return
    tocActiveIdx = active
    var ticks = tocMinimap.children
    for (var j = 0; j < ticks.length; j++) {
      ticks[j].classList.toggle('active', j === active)
    }
    var btns = tocPopover.querySelectorAll('.verso-toc-item')
    for (var k = 0; k < btns.length; k++) {
      btns[k].classList.toggle('active', k === active)
    }
  }

  function buildToc() {
    if (!tocWrap || !root) return
    tocItems = []
    tocActiveIdx = -1
    tocMinimap.textContent = ''
    tocPopover.textContent = ''
    var nodes = root.querySelectorAll('h1, h2, h3')
    for (var i = 0; i < nodes.length; i++) {
      var h = nodes[i]
      var next = h.nextElementSibling
      var zhHeading =
        next &&
        next.classList &&
        next.classList.contains('verso-zh-heading') &&
        !next.classList.contains('verso-zh-pending') &&
        !next.classList.contains('verso-zh-failed')
          ? next
          : null
      var useZh = currentMode === 'zh' && !!zhHeading
      var target = useZh ? zhHeading : h
      var text = (target.textContent || '').replace(/\s+/g, ' ').trim()
      if (!text) continue
      var level = h.tagName === 'H1' ? 'l1' : h.tagName === 'H2' ? 'l2' : 'l3'
      tocItems.push({ el: target, text: text, level: level })
    }
    if (tocItems.length < 2) {
      tocWrap.hidden = true
      return
    }
    tocWrap.hidden = false
    tocPopover.appendChild(el('div', 'verso-toc-title', '目录大纲'))
    for (var j = 0; j < tocItems.length; j++) {
      var item = tocItems[j]
      tocMinimap.appendChild(el('div', 'verso-toc-tick ' + item.level))
      var btn = el('button', 'verso-toc-item ' + item.level, item.text)
      btn.type = 'button'
      btn.setAttribute('data-verso-toc-idx', String(j))
      tocPopover.appendChild(btn)
    }
    updateTocActive(true)
  }

  // ---------- 文章头部 ----------

  /** 与 src/renderer/src/lib/originalImage.ts 的 isImageLink 相同 */
  function isImageLink(href) {
    if (!href) return false
    try {
      var u = new URL(href)
      return (u.protocol === 'http:' || u.protocol === 'https:') && /\.(?:jpe?g|png|webp|avif|gif)$/i.test(u.pathname)
    } catch (e) {
      return false
    }
  }

  function el(tag, cls, text) {
    var n = document.createElement(tag)
    if (cls) n.className = cls
    if (text != null) n.textContent = text
    return n
  }

  function makeSvg(paths, cls) {
    var ns = 'http://www.w3.org/2000/svg'
    var svg = document.createElementNS(ns, 'svg')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('fill', 'none')
    svg.setAttribute('stroke', 'currentColor')
    svg.setAttribute('stroke-width', '2')
    svg.setAttribute('stroke-linecap', 'round')
    svg.setAttribute('stroke-linejoin', 'round')
    svg.setAttribute('aria-hidden', 'true')
    if (cls) svg.setAttribute('class', cls)
    for (var i = 0; i < paths.length; i++) {
      var p = document.createElementNS(ns, paths[i][0])
      var attrs = paths[i][1]
      for (var k in attrs) p.setAttribute(k, attrs[k])
      svg.appendChild(p)
    }
    return svg
  }

  function feedFallbackColor(seed) {
    var h = 0
    for (var i = 0; i < seed.length; i++) h = ((h * 31) + seed.charCodeAt(i)) >>> 0
    return FALLBACK_PALETTE[h % FALLBACK_PALETTE.length]
  }

  function makeFeedFallback(title) {
    var trimmed = (title || '').trim()
    var letter = trimmed ? Array.from(trimmed)[0].toUpperCase() : '?'
    var badge = el('span', 'verso-meta-fallback', letter)
    badge.style.backgroundColor = feedFallbackColor(title || '')
    badge.setAttribute('aria-hidden', 'true')
    return badge
  }

  function updateScrollbar() {
    if (!sbTrack || !sbThumb) return
    var vh = window.innerHeight || 0
    var sh = document.documentElement.scrollHeight || 0
    if (sh <= vh + 4 || vh <= 16) {
      sbTrack.classList.remove('verso-sb-visible')
      sbThumb.style.height = '0px'
      return
    }
    var trackH = Math.max(24, vh - 8)
    var thumbH = Math.max(24, Math.min(trackH, Math.round((vh / sh) * trackH)))
    var maxScroll = sh - vh
    var y = window.scrollY || document.documentElement.scrollTop || 0
    var ratio = maxScroll > 0 ? Math.min(1, Math.max(0, y / maxScroll)) : 0
    var top = Math.round(ratio * (trackH - thumbH))
    sbThumb.style.height = thumbH + 'px'
    sbThumb.style.transform = 'translateY(' + top + 'px)'
  }

  function flashScrollbar() {
    if (!sbTrack) return
    updateScrollbar()
    var vh = window.innerHeight || 0
    var sh = document.documentElement.scrollHeight || 0
    if (sh <= vh + 4) return
    sbTrack.classList.add('verso-sb-visible')
    clearTimeout(sbHideTimer)
    sbHideTimer = setTimeout(function () {
      if (!sbDragging && sbTrack) sbTrack.classList.remove('verso-sb-visible')
    }, 850)
  }

  function setupScrollbar() {
    if (sbTrack || !document.body) return
    sbTrack = el('div', null)
    sbTrack.id = 'verso-scrollbar'
    sbTrack.setAttribute('aria-hidden', 'true')
    sbThumb = el('div', null)
    sbThumb.id = 'verso-scrollbar-thumb'
    sbTrack.appendChild(sbThumb)
    document.body.appendChild(sbTrack)

    sbThumb.addEventListener('pointerdown', function (e) {
      if (e.button !== 0) return
      e.preventDefault()
      sbDragging = true
      sbDragStartY = e.clientY
      sbDragStartScroll = window.scrollY || document.documentElement.scrollTop || 0
      sbTrack.classList.add('verso-sb-dragging')
      if (sbThumb.setPointerCapture) sbThumb.setPointerCapture(e.pointerId)
    })
    sbThumb.addEventListener('pointermove', function (e) {
      if (!sbDragging) return
      var vh = window.innerHeight || 0
      var sh = document.documentElement.scrollHeight || 0
      var trackH = Math.max(24, vh - 8)
      var thumbH = Math.max(24, Math.min(trackH, Math.round((vh / sh) * trackH)))
      var travel = Math.max(1, trackH - thumbH)
      var maxScroll = Math.max(0, sh - vh)
      var delta = e.clientY - sbDragStartY
      window.scrollTo(0, Math.min(maxScroll, Math.max(0, sbDragStartScroll + (delta / travel) * maxScroll)))
    })
    function endDrag(e) {
      if (!sbDragging) return
      sbDragging = false
      sbTrack.classList.remove('verso-sb-dragging')
      if (sbThumb.releasePointerCapture) {
        try { sbThumb.releasePointerCapture(e.pointerId) } catch (err) {}
      }
      flashScrollbar()
    }
    sbThumb.addEventListener('pointerup', endDrag)
    sbThumb.addEventListener('pointercancel', endDrag)

    document.addEventListener('mousemove', function (e) {
      if (window.innerWidth - e.clientX <= 22) flashScrollbar()
    })
    window.addEventListener('resize', updateScrollbar)
  }

  function reportScrollProgress(force) {
    var y = window.scrollY || document.documentElement.scrollTop || 0
    var max = (document.documentElement.scrollHeight || 0) - (window.innerHeight || 0)
    var sticky = y > 88
    var pct = max > 4 ? Math.min(100, Math.max(0, Math.round((y / max) * 100))) : 100
    if (force || sticky !== lastSticky || pct !== lastPct) {
      lastSticky = sticky
      lastPct = pct
      post({ type: 'scrollProgress', sticky: sticky, percent: pct })
    }
  }

  /** 标题、源、作者、时间：全部用 textContent，不拼 HTML */
  function renderHeader(h) {
    headerData = h || null
    header.textContent = ''
    if (!h) return
    if (h.title) {
      var h1 = el('h1', 'verso-title')
      if (h.url && /^https?:\/\//i.test(h.url)) {
        var link = el('a', null, h.title)
        link.setAttribute('href', h.url)
        h1.appendChild(link)
      } else {
        h1.textContent = h.title
      }
      header.appendChild(h1)
    }
    if (h.titleZh) {
      var zh = el('div', 'verso-title-zh', h.titleZh)
      zh.lang = 'zh-CN'
      header.appendChild(zh)
    }
    var meta = el('div', 'verso-meta')
    if (h.feedTitle) {
      var feed = el('button', 'verso-meta-feed')
      feed.type = 'button'
      feed.setAttribute('data-verso-action', 'feed')
      feed.setAttribute('data-feed-id', String(h.feedId))
      feed.title = '查看「' + h.feedTitle + '」的全部文章'
      if (h.feedIcon && /^https?:\/\//i.test(h.feedIcon)) {
        var icon = el('img', 'verso-meta-icon')
        icon.setAttribute('src', h.feedIcon)
        icon.setAttribute('alt', '')
        icon.setAttribute('referrerpolicy', 'no-referrer')
        icon.onerror = function () { icon.replaceWith(makeFeedFallback(h.feedTitle)) }
        feed.appendChild(icon)
      } else {
        feed.appendChild(makeFeedFallback(h.feedTitle))
      }
      feed.appendChild(el('span', 'verso-meta-feed-name', h.feedTitle))
      meta.appendChild(feed)
    }
    if (h.author) {
      var authorWrap = el('span', 'verso-meta-item verso-meta-author')
      authorWrap.appendChild(makeSvg([
        ['path', { d: 'M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2' }],
        ['circle', { cx: '12', cy: '7', r: '4' }]
      ], 'verso-meta-svg'))
      authorWrap.appendChild(el('span', null, h.author))
      meta.appendChild(authorWrap)
    }
    var date = el('span', 'verso-meta-item verso-meta-date')
    if (h.dateTitle) date.title = h.dateTitle
    date.appendChild(makeSvg([
      ['rect', { x: '3', y: '4', width: '18', height: '18', rx: '2' }],
      ['path', { d: 'M16 2v4M8 2v4M3 10h18' }]
    ], 'verso-meta-svg'))
    date.appendChild(el('span', null, h.dateText))
    meta.appendChild(date)
    if (h.readingText) {
      var reading = el('span', 'verso-meta-item verso-meta-reading')
      reading.appendChild(makeSvg([
        ['circle', { cx: '12', cy: '12', r: '10' }],
        ['polyline', { points: '12 6 12 12 16 14' }]
      ], 'verso-meta-svg'))
      reading.appendChild(el('span', null, h.readingText))
      meta.appendChild(reading)
    }
    header.appendChild(meta)
    if (h.audioUrl && /^https?:\/\//i.test(h.audioUrl)) {
      var audioCard = el('div', 'verso-audio-card')
      audioCard.setAttribute('data-print', 'hide')
      var info = el('div', 'verso-audio-info')
      var badge = el('span', 'verso-audio-icon')
      badge.appendChild(makeSvg([
        ['path', { d: 'M9 18V5l12-2v13' }],
        ['circle', { cx: '6', cy: '18', r: '3' }],
        ['circle', { cx: '18', cy: '16', r: '3' }]
      ], 'verso-meta-svg'))
      info.appendChild(badge)
      var textCol = el('div', null)
      textCol.appendChild(el('div', 'verso-audio-title', '播客音频'))
      if (h.audioDuration) textCol.appendChild(el('div', 'verso-audio-sub', h.audioDuration))
      info.appendChild(textCol)
      audioCard.appendChild(info)
      var openBtn = el('button', null, '打开音频')
      openBtn.type = 'button'
      openBtn.setAttribute('data-verso-action', 'audio')
      audioCard.appendChild(openBtn)
      header.appendChild(audioCard)
    }
    if (h.summaryOnly) {
      var box = el('div', 'verso-summary-only')
      box.appendChild(el('span', null, '这篇只提供了摘要。'))
      var btn = el('button', null, '抓取全文')
      btn.type = 'button'
      btn.setAttribute('data-verso-action', 'fulltext')
      box.appendChild(btn)
      header.appendChild(box)
    }
  }

  // ---------- 事件 ----------

  document.addEventListener(
    'click',
    function (e) {
      var t = e.target
      var tocBtn = t.closest && t.closest('[data-verso-toc-idx]')
      if (tocBtn) {
        e.preventDefault()
        var idx = Number(tocBtn.getAttribute('data-verso-toc-idx'))
        var item = tocItems[idx]
        if (item && item.el) {
          var y = item.el.getBoundingClientRect().top + (window.scrollY || document.documentElement.scrollTop || 0) - 24
          var smooth = document.documentElement.getAttribute('data-reduce-motion') !== 'on'
          window.scrollTo({ top: Math.max(0, Math.round(y)), behavior: smooth ? 'smooth' : 'auto' })
        }
        return
      }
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
      var action = t.closest && t.closest('[data-verso-action]')
      if (action) {
        e.preventDefault()
        var kind = action.getAttribute('data-verso-action')
        if (kind === 'feed') post({ type: 'openFeed', feedId: Number(action.getAttribute('data-feed-id')) })
        else if (kind === 'fulltext') post({ type: 'fetchFullText' })
        else if (kind === 'audio') post({ type: 'openAudio' })
        return
      }
      var a = t.closest && t.closest('a[href]')
      var img = t.tagName === 'IMG' ? t : null
      // 与 Reader.tsx 相同：普通链接里的图片照旧去浏览器；没有链接或链接指向原图文件时打开预览
      var linkHref = a ? a.getAttribute('href') : null
      if (img && (!a || isImageLink(linkHref))) {
        e.preventDefault()
        post({ type: 'openImage', src: img.currentSrc || img.getAttribute('src') || '', srcset: img.getAttribute('srcset') || '', linkHref: linkHref })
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
      articleGen++
      var gen = articleGen
      articleId = a.articleId
      running = !!a.running
      blocks = a.blocks || {}
      inserted.clear()
      mermaidItems = []
      renderHeader(a.header)
      root.innerHTML = sanitizeArticle(a.segmentedHtml || '')
      root.lang = a.lang || 'en'
      setModeClass(a.mode || 'bilingual')
      mermaidItems = collectMermaidItems(root)
      renderMathInContainer(root)
      var ids = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < ids.length; i++) {
        var id = ids[i].getAttribute('data-block-id')
        apply(id, blocks[id])
      }
      buildToc()
      if (mermaidItems.length) renderMermaidItems(gen)
      window.scrollTo(0, 0)
      if (page && document.documentElement.getAttribute('data-reduce-motion') !== 'on') {
        page.classList.remove('verso-page-enter')
        void page.offsetWidth
        page.classList.add('verso-page-enter')
      }
      reportScrollProgress(true)
      updateScrollbar()
      updateTocActive(true)
      return ids.length
    },

    applyBlock: function (id, block, isRunning) {
      running = !!isRunning
      blocks[id] = block
      apply(id, block)
      var targetEl = blockEl(id)
      if (targetEl && /^H[1-3]$/.test(targetEl.tagName)) buildToc()
    },

    /** 开始翻译时给所有待翻段落显示骨架，停止时清掉 */
    setRunning: function (isRunning) {
      running = !!isRunning
      var els = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < els.length; i++) {
        var id = els[i].getAttribute('data-block-id')
        apply(id, blocks[id])
      }
    },

    /** 标题译文到了（S3 起）：只重画头部，不动正文 */
    setTitleZh: function (text) {
      if (!headerData) return
      headerData.titleZh = text || null
      renderHeader(headerData)
    },

    setMode: function (mode) {
      var anchor = topAnchor()
      setModeClass(mode)
      buildToc()
      if (anchor) {
        var rep = representative(anchor.id)
        if (rep) window.scrollBy(0, rep.getBoundingClientRect().top - anchor.top)
      }
      updateTocActive(true)
      return anchor ? anchor.id : null
    },

    setAppearance: function (a) {
      var s = document.documentElement.style
      if (a.font) s.setProperty('--reader-font', a.font === 'serif' ? 'var(--font-serif)' : 'var(--font-sans)')
      if (a.fontSize) s.setProperty('--reader-font-size', a.fontSize + 'px')
      if (a.lineHeight) s.setProperty('--reader-line-height', { compact: '1.62', normal: '1.72', relaxed: '1.88' }[a.lineHeight] || '1.72')
      if (a.accent) document.documentElement.setAttribute('data-accent', a.accent)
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
      var smooth = document.documentElement.getAttribute('data-reduce-motion') !== 'on'
      window.scrollBy({ top: (dir === 'up' ? -1 : 1) * Math.round(window.innerHeight * 0.82), behavior: smooth ? 'smooth' : 'auto' })
    },

    setPrintMode: function (on) {
      document.documentElement.classList.toggle('verso-print', !!on)
      if (mermaidItems.length) return renderMermaidItems(articleGen)
    },

    /** 测试辅助：等待当前文章的 Mermaid 渲染完成 */
    whenMermaidReady: function () {
      return mermaidRenderChain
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
    page = document.getElementById('verso-page')
    root = document.getElementById('verso-article')
    header = document.getElementById('verso-header')
    setupScrollbar()
    setupToc()
    if (window.matchMedia) {
      var darkMq = window.matchMedia('(prefers-color-scheme: dark)')
      var onThemeChange = function () {
        if (mermaidItems.length && !document.documentElement.classList.contains('verso-print')) {
          renderMermaidItems(articleGen)
        }
      }
      if (darkMq.addEventListener) darkMq.addEventListener('change', onThemeChange)
      else if (darkMq.addListener) darkMq.addListener(onThemeChange)
    }
    document.addEventListener(
      'scroll',
      function (e) {
        var target = e.target && e.target.classList ? e.target : document.documentElement
        if (target && target.classList) {
          target.classList.add('verso-scrolling')
          clearTimeout(scrollTimers.get(target))
          scrollTimers.set(target, setTimeout(function () { target.classList.remove('verso-scrolling') }, 800))
        }
        flashScrollbar()
        if (!scrollRaf) {
          var raf = window.requestAnimationFrame || function (fn) { return setTimeout(fn, 16) }
          scrollRaf = raf(function () {
            scrollRaf = 0
            reportScrollProgress(false)
            updateTocActive(false)
          })
        }
      },
      true
    )
    post({ type: 'ready' })
  })
})()
