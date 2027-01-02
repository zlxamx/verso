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

  /**
   * 正在读书时是这本书的图片地址开头（verso-reader://app/book/<id>/），读文章时为空。
   * 书的内容不可信：图片只能取自这本书，其他会去取东西的属性一律去掉。Swift 解析时已经去过一遍，这里不靠它
   */
  var bookImages = ''
  function isBookImage(src) {
    // 路径里有 .. 的会被浏览器折算到别的地址去
    return src.indexOf(bookImages) === 0 && !/[?#\\]|\/(?:\.|%2e){1,2}(?:\/|$)/i.test(src)
  }

  DOMPurify.addHook('afterSanitizeAttributes', function (node) {
    if (bookImages) {
      ;['srcset', 'poster', 'background', 'xlink:href'].forEach(function (name) { node.removeAttribute(name) })
      if (node.hasAttribute('src') && !(node.tagName === 'IMG' && isBookImage(node.getAttribute('src')))) node.removeAttribute('src')
    }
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
    if (bookImages) {
      return DOMPurify.sanitize(html, {
        ADD_ATTR: ['data-block-id', 'data-verso-lead', 'data-verso-anchor', 'referrerpolicy', 'loading', 'target'],
        FORBID_TAGS: ['style', 'iframe', 'form', 'input', 'button', 'label', 'object', 'embed', 'svg', 'video', 'audio', 'source', 'picture', 'link', 'base', 'meta'],
        ADD_FORBID_CONTENTS: ['button'],
        FORBID_ATTR: ['style', 'class', 'id'],
        ALLOWED_URI_REGEXP: /^(?:https?:\/\/|verso-reader:\/\/app\/book\/)/i
      })
    }
    return DOMPurify.sanitize(html, {
      ADD_ATTR: ['data-block-id', 'data-verso-lead', 'data-verso-mermaid', 'referrerpolicy', 'loading', 'target'],
      // label：点它里面的文字，浏览器会替用户去点里面的第一个按钮（译文的「重试」）
      FORBID_TAGS: ['style', 'iframe', 'form', 'input', 'button', 'label', 'object', 'embed'],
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

  var ORIG_MEDIA = 'img, picture, video, audio, iframe'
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
  var hlItems = new Map() // String(excerptId) -> setHighlights 传入的项（scrollToHighlight 找段落用）
  var zhPlans = [] // N3-02：译文侧高亮 [{ it, ids: 覆盖的段落 id（文中先后）}]，译文重画后按它补画
  var zhPlanIds = new Set()
  var selTimer = 0
  var selScrollTimer = 0
  var selScrolling = false
  var selReported = false
  // 文末导航和阅读位置：loadArticle 带了 nav / track 才有
  var nav = null
  var endNav = null // 正文后面的 <nav>，第一次用到时建
  var posOn = false
  var posHashes = {} // blockId -> 段落内容 hash
  var posBaseY = 0 // 上次上报（或程序滚动）停在哪；离它不远就是没动过
  var posDone = false // 这次打开已经读到末尾，不再上报
  var posTimer = 0
  var posTarget = null // 刚恢复的位置：图片、译文撑开正文时跟着修正，用户一动手就作废
  var posTargetTimer = 0
  var posHeight = 0 // 上次看到的正文高度
  var posReported = false // 这次打开滚动过、报过
  var posObserver = null
  // 专注模式（Mac 端 setFocus 才会开）
  var focusOn = false
  var focusPadded = false // 页面顶上多留了 FOCUS_TOP（html 带 .verso-focus）
  var focusHold = null // 刚进入 / 退出：窗口尺寸变完之前，盯住正在读的那一段
  var focusHoldTimer = 0
  // 读书（loadArticle 带了 book 才有）
  var bookSettleTimer = 0
  var note = null // 就地弹出的注释 { url, link, node }（右边放不下时）
  var noteLink = null // 最近点的书内链接，注释贴着它放
  var margin = null // 正文右边的旁注，盖在页面上、跟着正文滚；第一次用到时建
  var marginOn = false
  var marginRaf = 0
  var sideNotes = [] // 旁边开着的注释，同 note
  var thoughts = [] // 旁边的想法 { id, node }
  var side = { width: 0, target: 0, on: true } // 右边的笔记抽屉多宽；网页还没跟着变窄（变宽）时先不挪正文
  // 正文查找（App 调 find 才有）：{ terms, hits: [Range], at, top: 跳到的那一处停在屏幕多高，用户一动手就作废 }
  var finding = null
  var findTimer = 0
  // 双页（书、版式选了「双页」才有）。pg 不为空 = 正在按页显示，见「书：双页」
  var flow = null
  var pagedWanted = false
  var pg = null
  // 手机读书才有（setAppearance 的 topInset / pageBox）：顶上被状态栏盖住多高；按页显示时四周留多少 { side, top, bottom }
  var topInset = 0
  var pageBox = null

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

  /**
   * App 自己画的按钮 → 点了做什么。按节点本身认，不看属性：正文里的标签、属性、class 都来自订阅源，
   * 抄得再像也不是这里登记过的节点。新加会触发动作的按钮一律用 onTap 登记，不要在点击处理里按选择器找。
   */
  var tapActions = new WeakMap()
  function onTap(node, action) {
    tapActions.set(node, action)
  }
  /** 正文图片换成代理地址之前的 { src, srcset }，同样只认自己记的 */
  var proxiedImages = new WeakMap()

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
      onTap(btn, function () {
        if (btn.disabled) return
        btn.disabled = true
        btn.textContent = '正在重新翻译这一段…'
        post({ type: 'retryBlock', blockId: node.getAttribute('data-verso-for') })
      })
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

  /** 还原 fillWithTranslation 藏起来的原文 */
  function unwrapOriginal(el) {
    var spans = el.querySelectorAll('[data-verso-orig]')
    for (var i = 0; i < spans.length; i++) spans[i].replaceWith.apply(spans[i], Array.from(spans[i].childNodes))
  }

  /** 只看译文：藏起 el 里的原文文字（图片、音视频留着），译文放到第一段文字的位置，直接用 el 自己的排版 */
  function fillWithTranslation(el, node) {
    var first = null
    function wrap(parent) {
      var run = null
      Array.from(parent.childNodes).forEach(function (c) {
        if (c === node) return
        if (c.nodeType === 1 && (c.matches(ORIG_MEDIA) || c.querySelector(ORIG_MEDIA))) {
          run = null
          if (!c.matches(ORIG_MEDIA)) wrap(c)
          return
        }
        if (!run) {
          // 开头的空白和 <br> 不藏：有的文章靠它们隔开段落
          if (c.nodeType === 3 ? !c.nodeValue.trim() : c.nodeName === 'BR') return
          run = document.createElement('span')
          run.setAttribute('data-verso-orig', '')
          parent.insertBefore(run, c)
          if (!first) first = run
        }
        run.appendChild(c)
      })
    }
    wrap(el)
    // 文字在图片的链接里时，译文放到链接外面
    while (first && first.parentNode !== el) first = first.parentNode
    el.insertBefore(node, first)
  }

  function placeAll() {
    refindSoon()
    inserted.forEach(function (rec, id) {
      var el = blockEl(id)
      if (el) place(el, rec.node, rec.key.indexOf('done:') === 0)
    })
  }

  /** 译文节点放哪：只看译文且已译好时住进原文元素里；否则跟在原文后面（列表项、单元格等放在里面末尾） */
  function place(el, node, done) {
    unwrapOriginal(el)
    if (done && currentMode === 'zh') fillWithTranslation(el, node)
    else if (pg && pg.facing) el.insertBefore(node, el.firstChild) // 浮到右页，和原文顶对齐
    else if (INSIDE[el.tagName]) el.appendChild(node)
    else el.insertAdjacentElement('afterend', node)
  }

  function apply(id, b) {
    var el = blockEl(id)
    if (!el) return
    refindSoon()
    var key = stateKey(b)
    var prev = inserted.get(id)
    if (b && b.status === 'done') el.setAttribute('data-verso-has-zh', '')
    else el.removeAttribute('data-verso-has-zh')
    if (prev && prev.key === key) return
    // 只有已译的内容变了（新译好、整段重写，或原来译好的被换掉）才要补画译文侧高亮
    var touchesDone = key.indexOf('done:') === 0 || (!!prev && prev.key.indexOf('done:') === 0)
    if (key === 'none') {
      if (prev) prev.node.remove()
      unwrapOriginal(el)
      inserted.delete(id)
      syncIndent()
      if (prev && touchesDone && zhPlanIds.has(id)) repaintTranslations()
      return
    }
    var node = prev ? prev.node : document.createElement('div')
    node.setAttribute('data-verso-for', id)
    node.lang = 'zh-CN'
    render(node, b, /^H[1-6]$/.test(el.tagName))
    var done = b.status === 'done'
    if (!prev || (prev.key.indexOf('done:') === 0) !== done) place(el, node, done)
    inserted.set(id, { node: node, key: key })
    if (inserted.size === 1) syncIndent()
    // 译文整段重写（流式、重试、重新翻译）会冲掉译文侧的高亮：涉及的段落补画
    if (touchesDone && zhPlanIds.has(id)) repaintTranslations()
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
  /** 正文从视口的哪里算起：专注时网页往上多伸了 52px（原来顶栏的位置），两种状态下「读到哪」要一致 */
  function viewTop() {
    return focusPadded ? FOCUS_TOP : topInset
  }
  /** 视口顶部第一个可见段落 */
  function topAnchor() {
    var top = viewTop()
    var els = root.querySelectorAll('[data-block-id]')
    for (var i = 0; i < els.length; i++) {
      var id = els[i].getAttribute('data-block-id')
      var rep = representative(id)
      var r = rep && boxOf(rep)
      if (r && r.bottom > top + (pg ? 1 : 0)) return { id: id, top: r.top }
    }
    return null
  }

  /** 从中间开始翻译时，上面的译文插进来不推走正在读的那段。书一直这样；文章要 loadArticle 带 steady，不带时不管，和原来一样 */
  var steady = false
  var readingHold = null
  function keepReading(change) {
    if (pg) return repage(change, true)
    var y = scrollTop()
    // 没滚动过就一直对着最初那个位置：滚动只能停在整像素上，每次重新量会越差越多
    if (!readingHold || Math.abs(readingHold.y - y) > 1) readingHold = steady && !posTarget && y > 0 ? topAnchor() : null
    change()
    var rep = readingHold && representative(readingHold.id)
    if (!rep) return
    window.scrollBy(0, rep.getBoundingClientRect().top - readingHold.top)
    readingHold.y = scrollTop()
    // 不是用户滚的，不算读到这儿
    posBaseY += readingHold.y - y
  }

  function setModeClass(mode) {
    currentMode = mode || 'bilingual'
    // 头部也跟着切：只看原文时不显示标题译文，只看译文时标题换成译文
    ;[root, header].forEach(function (n) {
      n.classList.toggle('verso-hide-zh', currentMode === 'original')
      n.classList.toggle('verso-only-zh', currentMode === 'zh')
    })
    syncIndent()
  }

  /** 书：对照着看时一段原文一段译文，不缩进；其余像书 */
  function syncIndent() {
    var html = document.documentElement
    html.classList.toggle('verso-indent', !!bookImages && !(currentMode === 'bilingual' && inserted.size > 0))
    html.classList.toggle('verso-cjk', !!bookImages && (/^zh/.test(root.lang) || currentMode === 'zh'))
  }

  function setAppearance(a) {
    var s = document.documentElement.style
    if (a.font) s.setProperty('--reader-font', a.font === 'serif' ? 'var(--font-serif)' : 'var(--font-sans)')
    if (a.fontSize) s.setProperty('--reader-font-size', a.fontSize + 'px')
    var lines = a.bookTheme ? { compact: '1.6', normal: '1.85', relaxed: '2.1' } : { compact: '1.62', normal: '1.72', relaxed: '1.88' }
    if (a.lineHeight) s.setProperty('--reader-line-height', lines[a.lineHeight] || lines.normal)
    document.documentElement.setAttribute('data-book-theme', a.bookTheme || '')
    document.documentElement.setAttribute('data-book-indent', a.bookIndent ? 'on' : 'off')
    if (a.accent) document.documentElement.setAttribute('data-accent', a.accent)
    document.documentElement.setAttribute('data-zh-quote', a.quoteStyle === false ? 'off' : 'on')
    document.documentElement.setAttribute('data-reduce-motion', a.reduceMotion ? 'on' : 'off')
    pagedWanted = !!a.paged
    topInset = a.topInset || 0
    pageBox = a.pageBox || null
    if (!pg) syncFloats()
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

  function scrollToHeading(heading) {
    var y = heading.getBoundingClientRect().top + (window.scrollY || document.documentElement.scrollTop || 0) - 24 - viewTop()
    var smooth = document.documentElement.getAttribute('data-reduce-motion') !== 'on'
    window.scrollTo({ top: Math.max(0, Math.round(y)), behavior: smooth ? 'smooth' : 'auto' })
  }

  function buildToc() {
    if (!tocWrap || !root) return
    tocItems = []
    tocActiveIdx = -1
    tocMinimap.textContent = ''
    tocPopover.textContent = ''
    // 书有自己的目录（App 画的）
    if (bookImages) {
      tocWrap.hidden = true
      return
    }
    var nodes = root.querySelectorAll('h1, h2, h3')
    for (var i = 0; i < nodes.length; i++) {
      var h = nodes[i]
      var target = (currentMode === 'zh' && doneZh(h.getAttribute('data-block-id'))) || h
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
      onTap(btn, scrollToHeading.bind(null, item.el))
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

  function makeFeedIcon(url, title) {
    if (!url || !/^https?:\/\//i.test(url)) return makeFeedFallback(title)
    var icon = el('img', 'verso-meta-icon')
    icon.setAttribute('src', url)
    icon.setAttribute('alt', '')
    icon.setAttribute('referrerpolicy', 'no-referrer')
    icon.onerror = function () { icon.replaceWith(makeFeedFallback(title)) }
    return icon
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
    var y = scrollTop()
    // 有文末导航时百分比只算正文，不把导航卡片算进去
    var max = nav || bookImages ? contentMax() : (document.documentElement.scrollHeight || 0) - (window.innerHeight || 0)
    var sticky = y > 88
    var part = (y / max) * 100
    // 书往下取整，和书架上的百分比一致；到底了才是 100
    var pct = max > 4 ? Math.min(100, Math.max(0, !bookImages ? Math.round(part) : y >= max - 1 ? 100 : Math.floor(part))) : 100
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
    refindSoon()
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
    // 书的一章只要章名
    if (bookImages) return
    if (h.titleZh) {
      var zh = el('div', 'verso-title-zh', h.titleZh)
      zh.lang = 'zh-CN'
      header.appendChild(zh)
    }
    var meta = el('div', 'verso-meta')
    if (h.feedTitle) {
      var feed = el('button', 'verso-meta-feed')
      feed.type = 'button'
      onTap(feed, function () { post({ type: 'openFeed', feedId: h.feedId }) })
      feed.title = '查看「' + h.feedTitle + '」的全部文章'
      feed.appendChild(makeFeedIcon(h.feedIcon, h.feedTitle))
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
      onTap(openBtn, function () { post({ type: 'openAudio' }) })
      audioCard.appendChild(openBtn)
      header.appendChild(audioCard)
    }
    if (h.summaryOnly) {
      var box = el('div', 'verso-summary-only')
      box.appendChild(el('span', null, '这篇只提供了摘要。'))
      var btn = el('button', null, '抓取全文')
      btn.type = 'button'
      onTap(btn, function () { post({ type: 'fetchFullText' }) })
      box.appendChild(btn)
      header.appendChild(box)
    }
  }

  // ---------- 文末导航（在正文容器外面，不参与切段、划线和字数；打印和导出时隐藏） ----------

  function navLink(cls, label, link) {
    var b = el('button', cls)
    b.type = 'button'
    onTap(b, function () { post({ type: 'openNeighbor', articleId: articleId, targetId: link.id }) })
    var text = el('span', 'verso-end-text')
    var top = el('span', 'verso-end-label', label)
    if (link.feedTitle) {
      top.className += ' verso-end-from'
      top.appendChild(makeFeedIcon(link.feedIcon, link.feedTitle))
      top.appendChild(el('span', 'verso-end-feed', link.feedTitle))
    }
    text.appendChild(top)
    text.appendChild(el('span', 'verso-end-title', link.title))
    if (link.time) text.appendChild(el('span', 'verso-end-label', link.time))
    b.appendChild(text)
    return b
  }

  /** 到头了：专注时读到列表最后一篇，或书读完了 */
  function endOfList(title, text, action) {
    var box = el('div', 'verso-end-last')
    box.appendChild(el('h2', null, title))
    box.appendChild(el('p', null, text))
    var back = el('button', null, action)
    back.type = 'button'
    onTap(back, function () { post({ type: 'backToList' }) })
    box.appendChild(back)
    return box
  }

  function setNav(n) {
    if (!n && !nav) return
    nav = n || null
    if (!endNav) {
      endNav = el('nav')
      endNav.id = 'verso-end'
      endNav.setAttribute('data-print', 'hide')
      root.parentNode.appendChild(endNav)
    }
    endNav.textContent = ''
    endNav.hidden = !nav
    var unit = (nav && nav.unit) || '篇'
    endNav.setAttribute('aria-label', '上一' + unit + '和下一' + unit)
    endNav.classList.toggle('verso-end-finished', !!(nav && nav.finished))
    if (nav && nav.lastOf) {
      endNav.appendChild(endOfList('后面没有了', '这是“' + nav.lastOf + '”列表的最后一篇。', '回到列表'))
    } else if (nav) {
      if (nav.finished) endNav.appendChild(endOfList(nav.finished.title, nav.finished.text, nav.finished.action))
      if (nav.prev) endNav.appendChild(navLink('verso-end-prev', '上一' + unit, nav.prev))
      if (nav.next) {
        var next = navLink('verso-end-next', '下一' + unit, nav.next)
        next.appendChild(makeSvg([['path', { d: 'm9 6 6 6-6 6' }]], 'verso-end-arrow'))
        endNav.appendChild(next)
      }
    }
    updateScrollbar()
  }

  // ---------- 阅读位置 ----------

  var POS_IDLE_MS = 400
  var POS_SETTLE_MS = 3000
  var POS_MOVED_PX = 4
  var POS_END_PX = 24
  var POS_GAP_PX = 40

  function scrollTop() {
    if (pg) return pg.view * pg.height
    return window.scrollY || document.documentElement.scrollTop || 0
  }
  /** 滚到多少时正文末尾露出来；不超过 0 = 一屏就放得下 */
  function contentMax() {
    if (pg) return pg.endView * pg.height
    return root.getBoundingClientRect().bottom + scrollTop() - (window.innerHeight || 0)
  }

  function bodyHeight() {
    return boxOf(root).height
  }
  function positionMoved() {
    // 导出 PDF 时临时换了排版，不算
    if (!posOn || posDone || posTarget || document.documentElement.classList.contains('verso-print')) return false
    // 报过以后正文又被撑开：滚动距离没变，眼前的内容变了
    return Math.abs(scrollTop() - posBaseY) > POS_MOVED_PX || (posReported && scrollTop() > POS_MOVED_PX && bodyHeight() !== posHeight)
  }

  /** 屏幕顶部是哪一段的哪个位置，外加百分比 */
  function currentPosition() {
    var max = contentMax()
    var y = scrollTop()
    var top = viewTop()
    var out = { percent: max > 0 ? Math.min(100, Math.max(0, (y / max) * 100)) : 100, id: null, blockHash: null, blockOffset: 0 }
    if (pg) {
      var at = pageSpot()
      out.id = at.id
      out.blockHash = at.blockHash
      out.blockOffset = at.blockOffset
      return out
    }
    var els = root.querySelectorAll('[data-block-id]')
    var prev = null
    for (var i = 0; i < els.length; i++) {
      var id = els[i].getAttribute('data-block-id')
      var rep = representative(id)
      if (!rep) continue
      var r = rep.getBoundingClientRect()
      if (r.bottom <= top) {
        prev = id
        continue
      }
      // 屏幕顶上是两段之间的图或空隙：记成上一段的末尾，恢复时宁可往回一点，也不把图跳过去
      if (r.top - top > POS_GAP_PX && prev) {
        out.id = prev
        out.blockHash = posHashes[prev] || null
        out.blockOffset = 1
      } else if (r.top - top <= POS_GAP_PX) {
        out.id = id
        out.blockHash = posHashes[id] || null
        // 书：段落上面露着空隙时记成负的，章的开头、返回时才能一点不差
        out.blockOffset = r.height > 0 ? Math.min(1, Math.max(bookImages ? -4 : 0, (top - r.top) / r.height)) : 0
      }
      return out
    }
    return out
  }

  /** 有值得存的新位置就返回消息；没动过、放得下一屏、已读完返回 null */
  function takePosition() {
    clearTimeout(posTimer)
    posTimer = 0
    if (!positionMoved() || (window.innerHeight || 0) < 100) return null
    var max = contentMax()
    if (max <= POS_MOVED_PX) return null
    var p = currentPosition()
    posBaseY = scrollTop()
    posHeight = bodyHeight()
    posReported = true
    var end = posBaseY >= max - POS_END_PX
    // 书读到章末还接着记：翻回去看，位置跟着走
    posDone = end && !bookImages
    return positionMessage(p, end)
  }
  function positionMessage(p, end) {
    return { type: 'readingPosition', articleId: articleId, end: end, percent: p.percent, blockHash: p.blockHash, blockOffset: p.blockOffset }
  }
  /** 书：停了一会儿，末尾就在眼前（这一章一屏放得下、窗口变大后露出了末尾）也算读到章末 */
  function settleBook() {
    if (!posOn || (window.innerHeight || 0) < 100) return
    var end = scrollTop() >= contentMax() - POS_END_PX
    // 双页重新排过版：同一处的百分比变了，也报一次
    if (!end && !(pg && pg.relaid)) return
    if (pg) pg.relaid = false
    var msg = positionMessage(currentPosition(), end)
    msg.settled = true
    post(msg)
  }
  function reportPosition() {
    var msg = takePosition()
    if (msg) post(msg)
  }
  function schedulePosition() {
    if (!posOn || posDone) return
    clearTimeout(posTimer)
    posTimer = setTimeout(reportPosition, POS_IDLE_MS)
  }

  /** 先按段落内容找（同样内容的有几段时取离百分比最近的），找不到再按百分比；重载正文时退回原来的滚动距离 */
  function targetTop(t) {
    var max = Math.max(0, contentMax())
    var guess = (Math.min(100, Math.max(0, t.percent || 0)) / 100) * max
    var best = null
    if (t.blockHash) {
      var els = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < els.length; i++) {
        var id = els[i].getAttribute('data-block-id')
        // id 只在换版面时有：就是那一段，不用再在同样内容的几段里猜
        if (t.id ? id !== t.id : posHashes[id] !== t.blockHash) continue
        var rep = representative(id)
        if (!rep) continue
        if (pg && t.blockOffset >= 1) rep = contentAfter(els[i]) || rep
        var r = boxOf(rep)
        var y = r.top - viewTop() + scrollTop() + r.height * (pg ? (t.blockOffset >= 1 ? 0 : Math.max(0, t.blockOffset || 0)) : t.blockOffset || 0)
        if (best === null || Math.abs(y - guess) < Math.abs(best - guess)) best = y
      }
    }
    if (best === null) best = t.keepY != null ? t.keepY : guess
    return Math.max(0, Math.round(best))
  }
  function applyTarget() {
    posHeight = bodyHeight()
    moveTo(targetTop(posTarget))
    posBaseY = scrollTop()
  }
  function endRestore() {
    if (finding) finding.top = null
    if (!posTarget) return
    // 正文换过：百分比变了，按新正文重新报一次
    var changed = posTarget.keepY != null
    posTarget = null
    clearTimeout(posTargetTimer)
    posBaseY = changed ? -Infinity : scrollTop()
    if (changed) schedulePosition()
  }
  function beginRestore(t) {
    posTarget = t
    applyTarget()
    posTargetTimer = setTimeout(function () {
      endRestore()
      if (bookImages) return
      // 窗口变大、字号变小后，停在原处时末尾已经露出来（甚至一屏就放得下）：算读完，免得「读到 80%」一直留着
      if (posDone || (window.innerHeight || 0) < 100 || scrollTop() < contentMax() - POS_END_PX) return
      posDone = true
      post({ type: 'readingPosition', articleId: articleId, end: true, percent: 100, blockHash: null, blockOffset: 0 })
    }, POS_SETTLE_MS)
  }
  /** 停在 y 不算用户读到这儿（程序滚动、刚清掉位置）：从这里再滚动才记 */
  function ignorePositionAt(y) {
    clearTimeout(posTimer)
    posTimer = 0
    posBaseY = y
    posReported = false
  }
  /** 图片载入、译文插入让正文变高：恢复中的跟着修正；已经滚动过的，眼前换了内容，按新布局重报 */
  function onBodyResize() {
    scheduleMargin()
    if (!posOn) return
    // 开始观察时会先回调一次，那时入场动画还没走完，坐标是偏的：高度没变就不动
    if (bodyHeight() === posHeight) return
    if (pg) return repage(null, true)
    if (focusHold) return holdSpot()
    if (finding && finding.top != null) return keepHit()
    if (posTarget) applyTarget()
    else if (positionMoved()) schedulePosition()
  }
  ;['wheel', 'mousedown', 'keydown', 'touchstart'].forEach(function (name) {
    window.addEventListener(name, endRestore, { capture: true, passive: true })
  })

  // ---------- 专注模式：进入、退出时正在读的那一段在屏幕上不动 ----------
  // 顶栏收起后网页的上沿往上移 52px，两边的栏收起后变宽，窄窗口里还会重新换行。网页的下沿一直贴着窗口底，
  // 所以视口高了多少，同一处文字离视口顶就该远多少。App 先调 setFocus 再改布局，改布局时网页收到 resize，再对一次。

  var FOCUS_TOP = 52
  // 布局什么时候变不一定：退出时要重建侧栏和列表，可能要好几百毫秒。等到第一次 resize，再稳定一会儿才算完
  var FOCUS_WAIT_MS = 3000
  var FOCUS_SETTLE_MS = 300

  /** 盯住哪里：屏幕上第一个露出开头的段落；没有就取占着屏幕的那段，按段内比例 */
  function readingSpot() {
    var top = viewTop()
    var h = window.innerHeight || 0
    var spot = { id: null, part: 0, y: root.getBoundingClientRect().top }
    var els = root.querySelectorAll('[data-block-id]')
    for (var i = 0; i < els.length; i++) {
      var id = els[i].getAttribute('data-block-id')
      var rep = representative(id)
      if (!rep) continue
      var r = rep.getBoundingClientRect()
      if (r.bottom <= top) continue
      if (r.top >= h) break
      if (r.top >= top) return { id: id, part: 0, y: r.top }
      spot = { id: id, part: r.height > 0 ? (top - r.top) / r.height : 0, y: top }
    }
    return spot
  }
  function setFocusPad(on) {
    focusPadded = on
    document.documentElement.classList.toggle('verso-focus', on)
  }
  function holdSpot() {
    if (!focusHold) return
    // 退出时等视口真的变矮了再收回顶上的留白，免得先往上跳一下
    if (!focusOn && focusPadded && (focusHold.done || (window.innerHeight || 0) < focusHold.height)) setFocusPad(false)
    var rep = (focusHold.id && representative(focusHold.id)) || root
    var r = rep.getBoundingClientRect()
    var want = focusHold.y + (window.innerHeight || 0) - focusHold.height
    // 滚动距离只认整数，自己取整，免得每次都往一个方向少一点
    var y = Math.max(0, Math.round(scrollTop() + r.top + r.height * focusHold.part - want))
    // 文末的导航去掉后下面不够长：垫着，免得正文被拽下来；换文章时去掉
    if (y > (document.documentElement.scrollHeight || 0) - (window.innerHeight || 0)) page.style.minHeight = Math.ceil(y + (window.innerHeight || 0)) + 'px'
    // 不是用户滚的，不算读到这儿（followScroll 也靠它认出这一下）
    posBaseY = y
    window.scrollTo(0, y)
    posBaseY = focusHold.scrolled ? -Infinity : scrollTop()
    posHeight = bodyHeight()
  }
  /** 布局还没变，用户又滚了（触控板的惯性、刚按了空格）：改盯滚到的地方。滚过的位置等布局稳了照样上报 */
  function followScroll() {
    if (!focusHold || focusHold.resized || window.innerHeight !== focusHold.height || Math.abs(scrollTop() - posBaseY) <= POS_MOVED_PX) return
    var spot = readingSpot()
    focusHold.id = spot.id
    focusHold.part = spot.part
    focusHold.y = spot.y
    focusHold.scrolled = true
  }
  /** 用户动手了：布局已经变过就不再对位；还没变的，等它变完 */
  function userTookOver() {
    if (focusHold && focusHold.resized) endHold()
  }
  function endHold() {
    if (!focusHold) return
    clearTimeout(focusHoldTimer)
    if (focusPadded !== focusOn) {
      focusHold.done = true
      holdSpot()
    }
    focusHold = null
  }
  function setFocus(on, n) {
    endHold()
    if (pg) {
      // 按页显示时没有滚动可对：等网页真的变高（变矮）了再改顶上的留白，版面就不会跳
      focusOn = on
      setNav(n)
      clearTimeout(focusHoldTimer)
      focusHoldTimer = setTimeout(syncFocusPad, FOCUS_WAIT_MS)
      return
    }
    // 正文栏不在窗口里（速览）时没有版面，不用对
    var visible = articleId != null && (window.innerHeight || 0) >= 100
    if (visible) {
      if (!posTarget) reportPosition()
      var spot = readingSpot()
      focusHold = { id: spot.id, part: spot.part, y: spot.y, height: window.innerHeight, resized: false, scrolled: false, done: false }
      focusHoldTimer = setTimeout(endHold, FOCUS_WAIT_MS)
    }
    focusOn = on
    if (bookImages) layoutMargin()
    setNav(n)
    if (on || !visible) setFocusPad(on)
    holdSpot()
    reportScrollProgress(false)
  }
  window.addEventListener('resize', function () {
    if (!focusHold) return
    focusHold.resized = true
    holdSpot()
    if (focusHold.scrolled) schedulePosition()
    clearTimeout(focusHoldTimer)
    focusHoldTimer = setTimeout(endHold, FOCUS_SETTLE_MS)
  })
  ;['wheel', 'mousedown', 'keydown', 'touchstart'].forEach(function (name) {
    window.addEventListener(name, userTookOver, { capture: true, passive: true })
  })

  // ---------- 摘录：原文纯文本、选区上报、高亮（N1-02，设计方案 §3.1 / §3.3） ----------

  var HL_COLORS = { yellow: 1, green: 1, blue: 1, pink: 1 }
  var CONTEXT_CHARS = 32
  var SEL_DEBOUNCE_MS = 150
  var SEL_SCROLL_IDLE_MS = 200
  var XHTML_NS = 'http://www.w3.org/1999/xhtml'
  /** 这些元素的边界算一个空白（段与段之间、<br> 两侧），和段内空白一起折叠 */
  var TEXT_BOUNDARY_TAGS = {
    ADDRESS: 1, ARTICLE: 1, ASIDE: 1, BLOCKQUOTE: 1, BR: 1, DD: 1, DETAILS: 1, DIV: 1, DL: 1, DT: 1, FIGCAPTION: 1, FIGURE: 1,
    FOOTER: 1, H1: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1, HEADER: 1, HR: 1, LI: 1, MAIN: 1, NAV: 1, OL: 1, P: 1, PRE: 1,
    SECTION: 1, SUMMARY: 1, TABLE: 1, TBODY: 1, TD: 1, TFOOT: 1, TH: 1, THEAD: 1, TR: 1, UL: 1
  }
  var TEXT_SKIP_TAGS = { SCRIPT: 1, STYLE: 1, TEMPLATE: 1, TEXTAREA: 1, SELECT: 1, BUTTON: 1, NOSCRIPT: 1 }
  var WS_RE = /\s/

  function normText(s) {
    return String(s || '').replace(/\s+/g, ' ').trim()
  }

  /** 书里的注释号：划线时不带进摘录（不然成了「大干1」） */
  function isNoteMark(n) {
    return !!bookImages && n.tagName === 'A' && /^https:\/\/verso-book\.invalid\/\d+\?note/.test(n.getAttribute('href') || '')
  }
  /** 不算「原文」的子树：译文节点、KaTeX、mermaid（源码和渲染结果）、批注标记、SVG/MathML */
  function skipForText(n) {
    if (n.namespaceURI && n.namespaceURI !== XHTML_NS) return true
    if (isNoteMark(n)) return true
    if (TEXT_SKIP_TAGS[n.tagName]) return true
    if (n.hasAttribute('data-verso-for') || n.hasAttribute('data-verso-mermaid') || n.hasAttribute('data-verso-mermaid-holder')) return true
    var cl = n.classList
    return cl.contains('katex') || cl.contains('katex-display') || cl.contains('verso-mermaid-source') || cl.contains('verso-hl-note')
  }

  /**
   * 正文原文的规范化纯文本（§3.1「段落原文纯文本」）：跳过译文等子树，空白（含块边界、<br>）折叠成一个空格，首尾不留空白。
   * 返回整篇文本 text；每个字符在 DOM 里的位置 mapNode/mapOff（块边界补出的空格为 -1）；
   * 每段的 { id, el, start, end }：text.slice(start, end) 就是该段的原文纯文本，段内偏移 = 全文下标 - start（UTF-16 单位）。
   */
  function buildText(container) {
    var chars = []
    var nodes = []
    var mapNode = []
    var mapOff = []
    var blocks = {}
    var blockList = []
    var waiting = []
    var pending = false
    var pendNode = -1
    var pendOff = -1

    function boundary() {
      pending = true
      pendNode = -1
    }
    function text(tn) {
      var s = tn.nodeValue || ''
      var ni = -1
      for (var k = 0; k < s.length; k++) {
        var ch = s.charAt(k)
        if (WS_RE.test(ch)) {
          if (!pending) {
            pending = true
            if (ni < 0) ni = nodes.push(tn) - 1
            pendNode = ni
            pendOff = k
          }
          continue
        }
        if (ni < 0) ni = nodes.push(tn) - 1
        if (pending && chars.length) {
          chars.push(' ')
          mapNode.push(pendNode)
          mapOff.push(pendNode < 0 ? -1 : pendOff)
        }
        pending = false
        pendNode = -1
        if (waiting.length) {
          for (var w = 0; w < waiting.length; w++) if (waiting[w].start < 0) waiting[w].start = chars.length
          waiting.length = 0
        }
        chars.push(ch)
        mapNode.push(ni)
        mapOff.push(k)
      }
    }
    function walk(parent) {
      for (var c = parent.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 3) {
          text(c)
          continue
        }
        if (c.nodeType !== 1) continue
        var id = c.getAttribute('data-block-id')
        var isBoundary = !!id || TEXT_BOUNDARY_TAGS[c.tagName] === 1
        if (isBoundary) boundary()
        var rec = null
        if (id && !blocks[id]) {
          rec = { id: id, el: c, start: -1, end: -1 }
          blocks[id] = rec
          blockList.push(rec)
          waiting.push(rec)
        }
        if (!skipForText(c)) walk(c)
        if (rec) {
          if (rec.start < 0) rec.start = chars.length
          rec.end = chars.length
        }
        if (isBoundary) boundary()
      }
    }
    walk(container)
    var real = []
    for (var i = 0; i < mapNode.length; i++) if (mapNode[i] >= 0) real.push(i)
    return { text: chars.join(''), nodes: nodes, mapNode: mapNode, mapOff: mapOff, real: real, blocks: blocks, blockList: blockList }
  }

  /** 包含第 i 个字符的最内层段落 */
  function blockAt(m, i) {
    var hit = null
    for (var k = 0; k < m.blockList.length; k++) {
      var b = m.blockList[k]
      if (b.start <= i && i < b.end) hit = b
    }
    return hit
  }

  /** DOM 位置 (container, offset) 之后（含）的第一个字符的全文下标；没有则为 text.length */
  function pointIndex(m, container, offset) {
    var r = document.createRange()
    r.setStart(container, offset)
    r.collapse(true)
    var lo = 0
    var hi = m.real.length
    while (lo < hi) {
      var mid = (lo + hi) >> 1
      var i = m.real[mid]
      if (r.comparePoint(m.nodes[m.mapNode[i]], m.mapOff[i]) >= 0) hi = mid
      else lo = mid + 1
    }
    return lo < m.real.length ? m.real[lo] : m.text.length
  }

  /** 截取上下文时不切开代理对 */
  function contextBefore(text, i) {
    var s = text.slice(Math.max(0, i - CONTEXT_CHARS), i)
    return /^[\uDC00-\uDFFF]/.test(s) ? s.slice(1) : s
  }
  function contextAfter(text, i) {
    var s = text.slice(i, i + CONTEXT_CHARS)
    return /[\uD800-\uDBFF]$/.test(s) ? s.slice(0, -1) : s
  }

  /** 只看译文模式下，已有译文的原文段落看不见（CSS 隐藏或字号为 0） */
  function hiddenOriginalAt(m, i) {
    if (!root.classList.contains('verso-only-zh')) return false
    var b = blockAt(m, i)
    return !!b && b.el.hasAttribute('data-verso-has-zh')
  }

  function nodeElement(n) {
    return n && (n.nodeType === 1 ? n : n.parentElement)
  }
  /** 文章头部、目录刻度、滚动条、按钮上的选区不上报 */
  function blockedForSelection(n) {
    var e = nodeElement(n)
    return !e || !!e.closest('#verso-header, #verso-toc, #verso-scrollbar, #verso-note, #verso-margin, button')
  }

  /** 译文节点里的文字（range 给出时只取选中的部分）；跳过 KaTeX、按钮 */
  function zhTextOf(zh, range) {
    var piece = ''
    var walker = document.createTreeWalker(zh, 4)
    for (var tn = walker.nextNode(); tn; tn = walker.nextNode()) {
      var pe = tn.parentElement
      if (pe && pe !== zh && pe.closest('.katex, button')) continue
      var mark = pe && pe.closest('a')
      if (mark && isNoteMark(mark)) continue
      if (range && !range.intersectsNode(tn)) continue
      var s = tn.nodeValue || ''
      var from = range && tn === range.startContainer ? range.startOffset : 0
      var to = range && tn === range.endContainer ? range.endOffset : s.length
      piece += s.slice(from, to)
    }
    return piece
  }

  /** 已译好的译文节点 */
  function doneZh(id) {
    var rec = inserted.get(id)
    return rec && rec.key.indexOf('done:') === 0 ? rec.node : null
  }

  /** 选区里的译文文字（只看原文模式下译文隐藏，不算）；跨段用换行分隔 */
  function translatedInRange(range) {
    if (root.classList.contains('verso-hide-zh')) return null
    var parts = []
    var ids = []
    var zhs = root.querySelectorAll('.verso-zh[data-verso-for]:not(.verso-zh-pending):not(.verso-zh-failed)')
    for (var i = 0; i < zhs.length; i++) {
      var zh = zhs[i]
      if (!range.intersectsNode(zh)) continue
      var piece = normText(zhTextOf(zh, range))
      if (piece) {
        parts.push(piece)
        ids.push(zh.getAttribute('data-verso-for'))
      }
    }
    var text = parts.join('\n')
    return text ? { text: text, ids: ids, startBlockId: ids[0], endBlockId: ids[ids.length - 1] } : null
  }

  /** 全文 [s, e) 覆盖的段落（文中先后；外层段落里还有被覆盖的内层段落时只留内层） */
  function blocksIn(m, s, e) {
    var hit = m.blockList.filter(function (b) { return b.start < e && b.end > s && b.end > b.start })
    return hit.filter(function (b) {
      return !hit.some(function (c) { return c !== b && b.el.contains(c.el) })
    })
  }

  /** 按覆盖到的段落切出原文，跨段用换行保留段落边界 */
  function quoteTextOf(m, s, e, covered) {
    if (!covered || covered.length <= 1) return m.text.slice(s, e)
    var parts = []
    for (var i = 0; i < covered.length; i++) {
      var b = covered[i]
      var bs = Math.max(s, b.start)
      var be = Math.min(e, b.end)
      if (be <= bs) continue
      var piece = m.text.slice(bs, be).trim()
      if (piece) parts.push(piece)
    }
    return parts.length ? parts.join('\n') : m.text.slice(s, e)
  }

  /** N3-02：划选原文时对应的译文 = 覆盖到的各段整段译文（跨段用换行分隔）；只看原文模式下不带 */
  function translationOfBlocks(list) {
    if (root.classList.contains('verso-hide-zh')) return null
    var parts = []
    list.forEach(function (b) {
      var zh = doneZh(b.id)
      var t = zh ? normText(zhTextOf(zh, null)) : ''
      if (t) parts.push(t)
    })
    return parts.length ? parts.join('\n') : null
  }

  /** N3-02：划选译文时对应的原文 = 起止段落的整段原文；段落没有原文字时为 null */
  function originalOfBlocks(m, startId, endId) {
    var sb = startId != null ? m.blocks[startId] : null
    var eb = endId != null ? m.blocks[endId] : sb
    if (!sb || !eb) return null
    var s = sb.start
    var e = Math.max(eb.end, sb.end)
    while (s < e && m.text.charAt(s) === ' ') s++
    while (e > s && m.text.charAt(e - 1) === ' ') e--
    if (e <= s) return null
    var b0 = blockAt(m, s)
    var b1 = blockAt(m, e - 1)
    return { s: s, e: e, sb: b0 || sb, eb: b1 || eb }
  }

  /** 选区是否是反向拖选（从下往上 / 从右往左，松手位置在选区开头） */
  function isBackwardSelection(sel) {
    if (!sel || !sel.anchorNode || !sel.focusNode) return false
    if (sel.anchorNode === sel.focusNode) return sel.anchorOffset > sel.focusOffset
    try {
      var r = document.createRange()
      r.setStart(sel.anchorNode, sel.anchorOffset)
      r.collapse(true)
      return r.comparePoint(sel.focusNode, sel.focusOffset) < 0
    } catch (e) {
      return false
    }
  }

  /** 选区停止位置所在行的矩形（视口 CSS 像素）：正向拖选取末行，反向拖选取首行，浮层贴着松手位置放 */
  function selectionAnchorRect(sel, range) {
    var r = null
    var backward = isBackwardSelection(sel)
    try {
      var rects = range.getClientRects ? range.getClientRects() : []
      if (backward) {
        for (var i = 0; i < rects.length && !r; i++) if (rects[i].width > 0 && rects[i].height > 0) r = rects[i]
        for (var j = 0; j < rects.length && !r; j++) if (rects[j].width > 0 || rects[j].height > 0) r = rects[j]
      } else {
        // 先找有宽有高的行：三击选整段时末尾常多一个落在下一段行首的零宽矩形，不能贴着它放
        for (var i = rects.length - 1; i >= 0 && !r; i--) if (rects[i].width > 0 && rects[i].height > 0) r = rects[i]
        for (var j = rects.length - 1; j >= 0 && !r; j--) if (rects[j].width > 0 || rects[j].height > 0) r = rects[j]
      }
      if (!r && range.getBoundingClientRect) r = range.getBoundingClientRect()
    } catch (e) {}
    return rectOf(r)
  }
  function rectOf(r) {
    return r ? { x: r.left, y: r.top, width: r.width, height: r.height } : { x: 0, y: 0, width: 0, height: 0 }
  }

  /** 当前选区的锚点负载（§3.1「保存摘录时」）；选区为空、不在正文里时返回 null */
  function selectionPayload() {
    if (!root) return null
    var sel = window.getSelection ? window.getSelection() : null
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null
    var range = sel.getRangeAt(0)
    if (blockedForSelection(range.startContainer) || blockedForSelection(range.endContainer)) return null
    if (!range.intersectsNode(root)) return null
    var m = buildText(root)
    var s = pointIndex(m, range.startContainer, range.startOffset)
    var e = pointIndex(m, range.endContainer, range.endOffset)
    // 去掉首尾空白；只看译文模式下首尾落在看不见的原文上的部分也去掉（选区只剩译文时走下面的译文分支）
    while (s < e && (m.text.charAt(s) === ' ' || hiddenOriginalAt(m, s))) s++
    while (e > s && (m.text.charAt(e - 1) === ' ' || hiddenOriginalAt(m, e - 1))) e--
    // 中间夹着看不见的原文（只看译文模式下已译的段落）：只取第一段连续可见的原文，不带上屏幕上看不到的字
    for (var h = s; h < e; h++) {
      if (hiddenOriginalAt(m, h)) {
        e = h
        while (e > s && m.text.charAt(e - 1) === ' ') e--
        break
      }
    }
    if (e > s) {
      var sb = blockAt(m, s)
      var eb = blockAt(m, e - 1)
      // N3-02：自动带上译文——选区拖过了这几段（每一段已译的）的译文就用选中的那部分，否则用覆盖到的段落的整段译文。
      // 对照模式下从 b0 原文拖到 b1 原文会穿过 b0 译文、碰不到 b1 译文：这时不能只拿 b0 的
      var covered = blocksIn(m, s, e)
      var coveredIds = covered.map(function (b) { return b.id })
      var picked = translatedInRange(range)
      if (picked && (coveredIds.indexOf(picked.startBlockId) < 0 || coveredIds.indexOf(picked.endBlockId) < 0)) picked = null
      if (picked && !covered.every(function (b) { return !doneZh(b.id) || picked.ids.indexOf(b.id) >= 0 })) picked = null
      return {
        rect: selectionAnchorRect(sel, range),
        quoteText: quoteTextOf(m, s, e, covered),
        quoteTranslated: picked ? picked.text : translationOfBlocks(covered),
        startBlockId: sb ? sb.id : null,
        startOffset: sb ? s - sb.start : null,
        endBlockId: eb ? eb.id : null,
        endOffset: eb ? e - eb.start : null,
        prefixText: contextBefore(m.text, s),
        suffixText: contextAfter(m.text, e),
        side: 'original'
      }
    }
    var zh = translatedInRange(range)
    if (!zh) return null
    // N3-02：只划在译文上——自动带上起止段落的整段原文（只看译文模式下原文看不见也带上）
    var orig = originalOfBlocks(m, zh.startBlockId, zh.endBlockId)
    if (orig) {
      return {
        rect: selectionAnchorRect(sel, range),
        quoteText: quoteTextOf(m, orig.s, orig.e, blocksIn(m, orig.s, orig.e)),
        quoteTranslated: zh.text,
        startBlockId: orig.sb.id,
        startOffset: orig.s - orig.sb.start,
        endBlockId: orig.eb.id,
        endOffset: orig.e - orig.eb.start,
        prefixText: contextBefore(m.text, orig.s),
        suffixText: contextAfter(m.text, orig.e),
        side: 'translation'
      }
    }
    return {
      rect: selectionAnchorRect(sel, range),
      quoteText: '',
      quoteTranslated: zh.text,
      startBlockId: zh.startBlockId,
      startOffset: null,
      endBlockId: zh.endBlockId,
      endOffset: null,
      prefixText: '',
      suffixText: '',
      side: 'translation'
    }
  }

  /** 选中的文字、一条高亮在眼前这一屏占多大一块（手机的操作条贴着它放）；拿不到矩形时 null */
  function highlightBounds(excerptId) {
    var marks = Array.prototype.filter.call(root.querySelectorAll('mark.verso-hl'), function (m) {
      return m.getAttribute('data-excerpt-id') === String(excerptId) && activeMark(m)
    })
    return visibleBounds(marks.reduce(function (all, m) { return all.concat(Array.from(m.getClientRects())) }, []))
  }
  function visibleBounds(rects) {
    var w = window.innerWidth || 0
    var h = window.innerHeight || 0
    var b = null
    for (var i = 0; i < rects.length; i++) {
      var r = rects[i]
      if (r.width < 1 || r.height < 1 || r.right <= 0 || r.left >= w || r.bottom <= 0 || r.top >= h) continue
      if (!b) b = { l: r.left, t: r.top, r: r.right, b: r.bottom }
      else b = { l: Math.min(b.l, r.left), t: Math.min(b.t, r.top), r: Math.max(b.r, r.right), b: Math.max(b.b, r.bottom) }
    }
    return b && { x: b.l, y: b.t, width: b.r - b.l, height: b.b - b.t }
  }

  /** 拷贝用：屏幕上看得到的文字，一段一行；不带注释号和想法圆点 */
  function selectedText() {
    var sel = window.getSelection ? window.getSelection() : null
    if (!sel || !sel.rangeCount || sel.isCollapsed) return ''
    var range = sel.getRangeAt(0)
    var box = el('div')
    box.appendChild(range.cloneContents())
    var unseen = ['.verso-hl-note', '[data-verso-hidden]', 'button']
    if (currentMode === 'zh') unseen.push('[data-verso-orig]')
    if (currentMode === 'original') unseen.push('.verso-zh')
    box.querySelectorAll(unseen.join(', ')).forEach(function (n) { n.remove() })
    box.querySelectorAll('a').forEach(function (n) { if (isNoteMark(n)) n.remove() })
    // 代码：缩进和空行都留着
    var code = function (n) {
      n.querySelectorAll('br').forEach(function (b) { b.replaceWith('\n') })
      n.querySelectorAll('div, p, li, tr').forEach(function (b) { if (!/\n$/.test(b.textContent)) b.append('\n') })
      return n.textContent.replace(/^(?:[^\S\n]*\n)+|\s+$/g, '')
    }
    var at = range.commonAncestorContainer
    if ((at.nodeType === 1 ? at : at.parentElement).closest('pre')) return code(box)
    // 排好的几段先换成记号，最后放回去
    var kept = []
    var keep = function (n, text) { n.textContent = '\uE000' + (kept.push(text) - 1) + '\uE001' }
    box.querySelectorAll('pre').forEach(function (n) { keep(n, code(n)) })
    var walk = document.createTreeWalker(box, 4)
    while (walk.nextNode()) walk.currentNode.nodeValue = walk.currentNode.nodeValue.replace(/[ \t\r\n\f]+/g, ' ')
    box.querySelectorAll('br, p, div, h1, h2, h3, h4, h5, h6, li, blockquote, figcaption, dt, dd, tr, pre').forEach(function (n) {
      n.before('\n')
      n.after('\n')
    })
    // 表格：一行一行，格子之间用制表符；格子里有好几段的是拿表格排版的，照平常的一段一行
    ;[box].concat(Array.from(box.querySelectorAll('tr'))).forEach(function (row) {
      var cells = Array.prototype.filter.call(row.children, function (n) { return n.tagName === 'TD' || n.tagName === 'TH' })
      if (cells.length < 2) return
      var lines = cells.map(function (n) { return n.textContent.split('\n').map(function (t) { return t.trim() }).filter(Boolean) })
      if (lines.some(function (l) { return l.length > 2 || /\uE000/.test(l.join()) })) return cells.forEach(function (n) { n.after('\n') })
      keep(row, lines.map(function (l) { return l.join(' ') }).join('\t'))
    })
    var text = box.textContent.split('\n').map(function (t) { return t.trim() }).filter(Boolean).join('\n')
    return text.replace(/\uE000(\d+)\uE001/g, function (all, k) { return k in kept ? kept[k] : all })
  }

  function selectionBounds() {
    var range = window.getSelection().getRangeAt(0)
    return visibleBounds(range.getClientRects ? range.getClientRects() : [])
  }

  function reportSelection() {
    clearTimeout(selTimer)
    selTimer = 0
    if (selScrolling) return
    // 还按着鼠标拖选：等松手再报，操作条不挡着正在选的字
    if (mouseHeld) return
    var p = null
    try {
      p = selectionPayload()
    } catch (e) {
      p = null
    }
    // 翻走了：选中的那句不在眼前，浮层不跟着
    if (p && pg && (p.rect.x < pg.left - 2 || p.rect.x > pg.left + pg.width + 2)) p = null
    if (p) {
      selReported = true
      var msg = { type: 'selectionChanged' }
      for (var k in p) msg[k] = p[k]
      msg.bounds = selectionBounds() || p.rect
      post(msg)
    } else if (selReported) {
      selReported = false
      post({ type: 'selectionCleared' })
    }
  }

  function onSelectionChange() {
    clearTimeout(selTimer)
    var sel = window.getSelection ? window.getSelection() : null
    if ((!sel || sel.isCollapsed) && selReported) {
      // 收起时立刻隐藏浮层，不等防抖
      selTimer = 0
      selReported = false
      post({ type: 'selectionCleared' })
      return
    }
    selTimer = setTimeout(reportSelection, SEL_DEBOUNCE_MS)
  }

  /** 换文章、清选区时：上一篇滚动留下的「滚动中」状态和计时器一起作废 */
  function clearSelScroll() {
    clearTimeout(selScrollTimer)
    selScrollTimer = 0
    selScrolling = false
  }

  /** 滚动开始时收起浮层，停下来且选区还在时重新上报 */
  function onScrollForSelection() {
    if (selReported) {
      selReported = false
      post({ type: 'selectionCleared' })
    }
    selScrolling = true
    clearTimeout(selTimer)
    selTimer = 0
    clearTimeout(selScrollTimer)
    selScrollTimer = setTimeout(function () {
      selScrolling = false
      reportSelection()
    }, SEL_SCROLL_IDLE_MS)
  }

  function commonPrefixLen(a, b) {
    var n = 0
    while (n < a.length && n < b.length && a.charAt(n) === b.charAt(n)) n++
    return n
  }
  function commonSuffixLen(a, b) {
    var n = 0
    while (n < a.length && n < b.length && a.charAt(a.length - 1 - n) === b.charAt(b.length - 1 - n)) n++
    return n
  }

  /** §3.1「渲染高亮时」的三步：段落 + 偏移校验 → 全文唯一匹配 → 多处按前后缀挑最像的；找不到返回 null */
  function locateQuote(m, it) {
    var q = normText(it.quoteText)
    if (!q) return null
    var sb = it.startBlockId != null ? m.blocks[it.startBlockId] : null
    var eb = it.endBlockId != null ? m.blocks[it.endBlockId] : null
    if (sb && eb && it.startOffset != null && it.endOffset != null) {
      var s0 = sb.start + it.startOffset
      var e0 = eb.start + it.endOffset
      if (it.startOffset >= 0 && s0 <= sb.end && e0 <= eb.end && e0 > s0 && m.text.slice(s0, e0) === q) return { s: s0, e: e0 }
    }
    var hits = []
    for (var from = 0, idx; (idx = m.text.indexOf(q, from)) !== -1; from = idx + 1) hits.push(idx)
    if (!hits.length) return null
    var best = hits[0]
    if (hits.length > 1) {
      var prefix = String(it.prefixText || '').replace(/\s+/g, ' ')
      var suffix = String(it.suffixText || '').replace(/\s+/g, ' ')
      var bestScore = -1
      for (var k = 0; k < hits.length; k++) {
        var i = hits[k]
        var score =
          commonSuffixLen(m.text.slice(Math.max(0, i - prefix.length), i), prefix) +
          commonPrefixLen(m.text.slice(i + q.length, i + q.length + suffix.length), suffix)
        // 前后缀一样像时，落在原来那一段里的优先
        if (sb && sb.start <= i && i < sb.end) score += 0.5
        if (score > bestScore) {
          bestScore = score
          best = i
        }
      }
    }
    return { s: best, e: best + q.length }
  }

  function makeMark(it) {
    var mk = document.createElement('mark')
    mk.className = 'verso-hl verso-hl-' + (HL_COLORS[it.color] ? it.color : 'yellow')
    if (it.style === 'line' || it.style === 'wave') mk.className += ' verso-hl-' + it.style
    // 译文侧的高亮（N3-02）：原文显示时不上色、不可点（CSS），摘录只有译文时（solo）照常显示
    if (it.zhSide) mk.className += ' verso-hl-zh' + (it.zhSolo ? ' verso-hl-solo' : '')
    mk.setAttribute('data-excerpt-id', String(it.excerptId))
    return mk
  }

  function hlSelector(excerptId) {
    return 'mark.verso-hl[data-excerpt-id="' + CSS.escape(String(excerptId)) + '"]'
  }

  /** 去掉所有 <mark> 和批注标记，文本节点合并回原样 */
  function clearHighlightMarks() {
    if (!root) return
    var notes = root.querySelectorAll('.verso-hl-note')
    for (var i = 0; i < notes.length; i++) notes[i].remove()
    var marks = root.querySelectorAll('mark.verso-hl')
    var parents = []
    for (var j = 0; j < marks.length; j++) {
      var mk = marks[j]
      var p = mk.parentNode
      if (!p) continue
      while (mk.firstChild) p.insertBefore(mk.firstChild, mk)
      p.removeChild(mk)
      parents.push(p)
    }
    for (var k = 0; k < parents.length; k++) if (parents[k].isConnected) parents[k].normalize()
  }

  /** 只拆文本节点：每个被覆盖的文本节点按所有高亮的起止切开，重叠处嵌套 <mark> */
  function paintHighlights(m, located) {
    var perNode = new Map()
    function add(ni, from, to, it) {
      var list = perNode.get(ni)
      if (!list) perNode.set(ni, (list = []))
      list.push({ from: from, to: to, it: it })
    }
    for (var x = 0; x < located.length; x++) {
      var L = located[x]
      var cur = -1
      var from = 0
      var to = 0
      for (var i = L.s; i < L.e; i++) {
        var ni = m.mapNode[i]
        if (ni < 0) continue
        if (ni !== cur) {
          if (cur >= 0) add(cur, from, to, L.it)
          cur = ni
          from = m.mapOff[i]
        }
        to = m.mapOff[i] + 1
      }
      if (cur >= 0) add(cur, from, to, L.it)
    }
    perNode.forEach(function (segs, ni) {
      var node = m.nodes[ni]
      var s = node.nodeValue || ''
      var cuts = [0, s.length]
      segs.forEach(function (g) { cuts.push(g.from, g.to) })
      cuts.sort(function (a, b) { return a - b })
      var frag = document.createDocumentFragment()
      for (var k = 0; k + 1 < cuts.length; k++) {
        var a = cuts[k]
        var b = cuts[k + 1]
        if (a === b) continue
        var outer = document.createTextNode(s.slice(a, b))
        for (var j = segs.length - 1; j >= 0; j--) {
          if (segs[j].from <= a && segs[j].to >= b) {
            var mk = makeMark(segs[j].it)
            mk.appendChild(outer)
            outer = mk
          }
        }
        frag.appendChild(outer)
      }
      node.parentNode.replaceChild(frag, node)
    })
    for (var y = 0; y < located.length; y++) {
      var it = located[y].it
      if (!it.hasNote) continue
      var marks = Array.prototype.filter.call(root.querySelectorAll(hlSelector(it.excerptId)), function (mk) {
        return mk.classList.contains('verso-hl-zh') === !!it.zhSide
      })
      if (!marks.length) continue
      var note = el('span', 'verso-hl-note')
      note.setAttribute('data-excerpt-id', String(it.excerptId))
      note.setAttribute('aria-hidden', 'true')
      marks[marks.length - 1].appendChild(note)
    }
  }

  function setHighlights(items) {
    refindSoon()
    clearHighlightMarks()
    hlItems.clear()
    zhPlans = []
    zhPlanIds = new Set()
    var missing = []
    if (!root) return missing
    var m = buildText(root)
    var located = []
    ;(items || []).forEach(function (it) {
      if (!it || it.excerptId == null) return
      hlItems.set(String(it.excerptId), it)
      if (it.side === 'translation' || !normText(it.quoteText)) {
        // 划在译文上的摘录（2026-12-17）：只在译文上画、任何模式都显示（solo），原文侧不画。
        // 段落先按存下的整段原文找（抓全文后段落序号会变），找不到再用段落锚点；都没有算找不到原句
        var hitT = normText(it.quoteText) ? locateQuote(m, it) : null
        var listT = hitT ? blocksIn(m, hitT.s, hitT.e) : []
        var sb = listT.length ? listT[0] : it.startBlockId != null ? m.blocks[it.startBlockId] : null
        var eb = listT.length ? listT[listT.length - 1] : (it.endBlockId != null && m.blocks[it.endBlockId]) || sb
        if (!sb) missing.push(it.excerptId)
        else planTranslation(m, it, sb, eb, true)
        return
      }
      var hit = locateQuote(m, it)
      if (!hit) return missing.push(it.excerptId)
      located.push({ s: hit.s, e: hit.e, it: it })
      var list = blocksIn(m, hit.s, hit.e)
      if (list.length) planTranslation(m, it, list[0], list[list.length - 1], false)
    })
    paintHighlights(m, located)
    paintTranslations()
    setThoughts(items)
    // 想法的圆点可能让一行多出一个字的宽度
    if (pg) onBodyResize()
    return missing
  }

  /** 记下一条摘录在译文侧要画的段落（起止段落之间、文中先后） */
  function planTranslation(m, it, sb, eb, solo) {
    if (!normText(it.quoteTranslated)) return
    var i0 = m.blockList.indexOf(sb)
    var i1 = Math.max(i0, m.blockList.indexOf(eb))
    var ids = m.blockList.slice(i0, i1 + 1).map(function (b) { return b.id })
    ids.forEach(function (id) { zhPlanIds.add(id) })
    zhPlans.push({ it: Object.assign({}, it, { zhSide: true, zhSolo: solo }), ids: ids })
  }

  /** 几个译文节点的文字映射首尾相接（中间补一个空格），供 paintHighlights 用 */
  function joinMaps(maps) {
    var out = { text: '', nodes: [], mapNode: [], mapOff: [] }
    maps.forEach(function (mp) {
      if (!mp.text) return
      if (out.text) {
        out.text += ' '
        out.mapNode.push(-1)
        out.mapOff.push(-1)
      }
      var base = out.nodes.length
      out.text += mp.text
      out.nodes = out.nodes.concat(mp.nodes)
      for (var i = 0; i < mp.mapNode.length; i++) {
        out.mapNode.push(mp.mapNode[i] < 0 ? -1 : mp.mapNode[i] + base)
        out.mapOff.push(mp.mapOff[i])
      }
    })
    return out
  }

  /** N3-02：译文侧的行内高亮——在对应段落的已译节点里找 quoteTranslated（找不到就不画，不算「找不到原句」） */
  function paintTranslations() {
    zhPlans.forEach(function (p) {
      var q = normText(p.it.quoteTranslated)
      var nodes = p.ids.map(doneZh).filter(Boolean)
      if (!q || !nodes.length) return
      // 每条单独建映射：前一条画完后文本节点已被拆开
      var m = joinMaps(nodes.map(buildText))
      var i = m.text.indexOf(q)
      if (i >= 0) return paintHighlights(m, [{ s: i, e: i + q.length, it: p.it }])
      // 整串对不上：存的时候中间某段还没译（拼出来的译文少了这段）。逐段画出整段都在摘录译文里的那几段
      if (nodes.length < 2) return
      nodes.forEach(function (n) {
        var one = buildText(n)
        if (one.text && q.indexOf(one.text) >= 0) paintHighlights(one, [{ s: 0, e: one.text.length, it: p.it }])
      })
    })
  }

  /** 去掉译文侧的高亮再按 zhPlans 重画（译文节点重写之后） */
  function repaintTranslations() {
    if (!root || !zhPlans.length) return
    var zhMarks = root.querySelectorAll('[data-verso-for] mark.verso-hl, [data-verso-for] .verso-hl-note')
    var parents = []
    for (var j = 0; j < zhMarks.length; j++) {
      var mk = zhMarks[j]
      var p = mk.parentNode
      if (!p) continue
      if (mk.tagName === 'MARK') while (mk.firstChild) p.insertBefore(mk.firstChild, mk)
      p.removeChild(mk)
      parents.push(p)
    }
    for (var k = 0; k < parents.length; k++) if (parents[k].isConnected) parents[k].normalize()
    paintTranslations()
  }

  function pulse(targets, cls) {
    targets.forEach(function (t) {
      t.classList.remove(cls)
      void t.offsetWidth
      t.classList.add(cls)
      setTimeout(function () { t.classList.remove(cls) }, 1600)
    })
  }

  function scrollToHighlight(excerptId) {
    if (!root) return false
    var key = String(excerptId)
    var all = Array.prototype.filter.call(root.querySelectorAll(hlSelector(key)), displayed)
    // 只看译文模式下优先译文侧的高亮；原文显示时译文侧的只作对照（不上色），不算
    var onlyZh = root.classList.contains('verso-only-zh')
    var zhSide = all.filter(function (mk) { return mk.classList.contains('verso-hl-zh') })
    var targets = onlyZh && zhSide.length ? zhSide : all.filter(activeMark)
    var cls = 'verso-hl-pulse'
    if (!targets.length) {
      // 只有段落锚点（划在译文上、或原文模式下高亮看不见）：滚到该段
      var it = hlItems.get(key)
      var rep = it && it.startBlockId != null ? representative(it.startBlockId) : null
      if (!rep) return false
      targets = [rep]
      cls = 'verso-block-pulse'
    }
    if (pg) {
      peek(targets[0])
      pulse(targets, cls)
      return true
    }
    var top = targets[0].getBoundingClientRect().top
    var bottom = targets[targets.length - 1].getBoundingClientRect().bottom
    glance((top + bottom) / 2, document.documentElement.getAttribute('data-reduce-motion') !== 'on')
    pulse(targets, cls)
    return true
  }

  /** 把屏幕上 middle 这个高度滚到中间。跳去看一眼，不改「读到哪」；跳之前还没报的先报掉 */
  function glance(middle, smooth) {
    var y = Math.max(0, Math.round((window.scrollY || document.documentElement.scrollTop || 0) + middle - (window.innerHeight || 0) / 2))
    endHold()
    endRestore()
    reportPosition()
    ignorePositionAt(Math.min(y, (document.documentElement.scrollHeight || 0) - (window.innerHeight || 0)))
    window.scrollTo({ top: y, behavior: smooth ? 'smooth' : 'auto' })
  }

  // ---------- 正文查找 ----------
  // 用 CSS 自定义高亮画，不改正文的结构：不影响划线、切段和阅读位置。Safari 17.2 以前没有这个接口，跳到哪一段就闪一下哪一段。

  var FIND_EDGE = 60

  /** 不分大小写、弯引号当直引号（同 ArticleSearch.bytes）。长度不变，下标才对得上 */
  function foldChar(ch) {
    if (ch === '\u2018' || ch === '\u2019') return "'"
    if (ch === '\u201c' || ch === '\u201d') return '"'
    var low = ch.toLowerCase()
    return low.length === 1 ? low : ch
  }

  /** 眼前这个模式下看得见的文字：标题、原文、译好的译文。段与段之间是换行，查找的词里不会有 */
  function visibleText() {
    var chars = []
    var nodes = []
    var offs = []
    function push(ch, node, off) {
      chars.push(ch)
      nodes.push(node)
      offs.push(off)
    }
    function boundary() {
      if (chars.length && chars[chars.length - 1] !== '\n') push('\n', null, 0)
    }
    function text(tn) {
      var v = tn.nodeValue || ''
      for (var k = 0; k < v.length; k++) {
        var ch = v.charAt(k)
        if (!WS_RE.test(ch)) push(foldChar(ch), tn, k)
        else if (chars.length && !WS_RE.test(chars[chars.length - 1])) push(' ', tn, k)
      }
    }
    function walk(parent) {
      for (var c = parent.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 3) text(c)
        if (c.nodeType !== 1) continue
        var zh = c.getAttribute('data-verso-for')
        var edge = zh != null || TEXT_BOUNDARY_TAGS[c.tagName] === 1
        if (edge) boundary()
        if (zh != null ? doneZh(zh) !== c : skipForText(c)) continue
        if (!displayed(c)) continue
        walk(c)
        if (edge) boundary()
      }
    }
    ;[header.querySelector('.verso-title'), header.querySelector('.verso-title-zh'), root].forEach(function (n) {
      if (!n || !displayed(n)) return
      walk(n)
      boundary()
    })
    return { text: chars.join(''), nodes: nodes, offs: offs }
  }

  function findHits(terms) {
    var m = visibleText()
    var spans = []
    terms.forEach(function (t) {
      for (var i = m.text.indexOf(t); i >= 0; i = m.text.indexOf(t, i + t.length)) spans.push([i, i + t.length - 1])
    })
    if (terms.length > 1) spans.sort(function (a, b) { return a[0] - b[0] || b[1] - a[1] })
    var end = -1
    var out = []
    spans.forEach(function (s) {
      if (s[0] <= end) return
      end = s[1]
      var r = document.createRange()
      r.setStart(m.nodes[s[0]], m.offs[s[0]])
      r.setEnd(m.nodes[s[1]], m.offs[s[1]] + 1)
      out.push(r)
    })
    return out
  }

  /** 从眼前往后数的第一处；后面没有就回到第一处 */
  function hitFromHere(hits) {
    for (var i = 0; i < hits.length; i++) if (boxOf(hits[i]).bottom > viewTop() + 1) return i
    return 0
  }

  function paintFind() {
    var reg = window.CSS && window.CSS.highlights
    if (reg && window.Highlight) {
      var all = new window.Highlight()
      var cur = new window.Highlight()
      cur.priority = 1
      if (finding) finding.hits.forEach(function (r, i) { (i === finding.at ? cur : all).add(r) })
      reg.set('verso-find', all)
      reg.set('verso-find-at', cur)
    }
    return findState()
  }
  function findState() {
    var n = finding ? finding.hits.length : 0
    return { at: n ? finding.at + 1 : 0, total: n }
  }

  function showHit() {
    var r = finding && finding.hits[finding.at]
    if (!r) return
    var holder = r.startContainer.parentElement
    if (pg) {
      if (!inView(r)) peek(r)
    } else {
      var box = r.getBoundingClientRect()
      if (box.top < viewTop() + FIND_EDGE || box.bottom > (window.innerHeight || 0) - FIND_EDGE) glance((box.top + box.bottom) / 2, false)
      // 长代码行、宽表格：横着也滚到看得见
      for (var p = holder; p && p !== root; p = p.parentElement) {
        if (p.scrollWidth <= p.clientWidth + 1 || getComputedStyle(p).overflowX === 'visible') continue
        var inner = p.getBoundingClientRect()
        box = r.getBoundingClientRect()
        if (box.left < inner.left || box.right > inner.right) p.scrollLeft += box.left - inner.left - inner.width / 2
        break
      }
      finding.top = r.getBoundingClientRect().top
    }
    if (!(window.CSS && window.CSS.highlights)) pulse([holder.closest('[data-block-id], [data-verso-for]') || holder], 'verso-block-pulse')
  }

  /** 跳过去以后，上面的图片才载入：跳到的那一处留在原位 */
  function keepHit() {
    posHeight = bodyHeight()
    var r = finding.hits[finding.at]
    // 换模式、译文到了以后，那一处可能藏起来了或换了节点：量不出位置，不滚
    if (!r || r.collapsed || !r.startContainer.isConnected || !r.getClientRects().length) return
    window.scrollBy(0, r.getBoundingClientRect().top - finding.top)
    ignorePositionAt(scrollTop())
  }

  /** words：空白分开的词各找各的（从文章搜索打开时）。jump：first 去第一处，here 从眼前往后找，不写就不动 */
  function startFind(text, words, jump) {
    clearTimeout(findTimer)
    var q = normText(text)
    var folded = Array.prototype.map.call(q, foldChar).join('')
    var terms = !folded ? [] : words ? folded.split(' ') : [folded]
    finding = terms.length ? { terms: terms, hits: findHits(terms), at: 0, top: null } : null
    if (!finding) return paintFind()
    if (jump !== 'first') finding.at = hitFromHere(finding.hits)
    if (jump) showHit()
    return paintFind()
  }

  function stepFind(delta) {
    var n = finding ? finding.hits.length : 0
    if (!n) return findState()
    finding.at = (finding.at + delta + n) % n
    showHit()
    return paintFind()
  }

  /** 正文的节点换了（译文到了、换模式、重画划线、换章）：重新找，不滚动 */
  function refindSoon() {
    if (!finding) return
    clearTimeout(findTimer)
    findTimer = setTimeout(function () {
      if (!finding) return
      var old = finding.hits[finding.at]
      var hits = findHits(finding.terms)
      var at = -1
      // 原来那一处还在就停在它上面
      if (old && !old.collapsed && old.startContainer.isConnected) {
        at = hits.findIndex(function (r) { return r.compareBoundaryPoints(0, old) >= 0 })
      }
      finding.hits = hits
      finding.at = at >= 0 ? at : hitFromHere(hits)
      // 不是原来那一处了：不再盯着原来的高度
      if (at < 0 || hits[at].compareBoundaryPoints(0, old) !== 0) finding.top = null
      var state = paintFind()
      post({ type: 'find', at: state.at, total: state.total })
    }, 60)
  }

  // ---------- 书：正文旁边的想法和注释 ----------
  // 右边够宽就放旁边、和那一行对齐，不挡正文；不够宽时注释就地弹出，想法只留一个圆点。

  var MARGIN_GAP = 32
  var MARGIN_EDGE = 20
  var MARGIN_MIN = 210
  var MARGIN_MAX = 260
  var MARGIN_SPACE = 12 // 挨着的两条至少隔这么远
  var MARGIN_LINE = 21
  var SIDE_WAIT_MS = 500

  /** 高亮在现在的模式下看得见、点得到（对照时译文侧的只作对照） */
  function activeMark(mk) {
    return displayed(mk) && (!mk.classList.contains('verso-hl-zh') || mk.classList.contains('verso-hl-solo') || root.classList.contains('verso-only-zh'))
  }

  /** 这个行内元素所在那一行的中线。注释号是上标，不能按它自己的高度算 */
  function lineCenter(node) {
    var rects = node.getClientRects()
    var r = (rects[0] && rects[0].height ? rects[0] : null) || node.getBoundingClientRect()
    var mid = r.top + r.height / 2
    var block = node.closest('p, li, h1, h2, h3, h4, h5, h6, dd, dt, td, blockquote, [data-block-id], [data-verso-for]')
    var lh = block ? parseFloat(window.getComputedStyle(block).lineHeight) : NaN
    if (!(lh > 0)) return mid
    var top = block.getBoundingClientRect().top + (parseFloat(window.getComputedStyle(block).paddingTop) || 0)
    return top + (Math.max(0, Math.floor((mid - top) / lh)) + 0.5) * lh
  }

  /** 注释号在哪。译文重画后换了节点，按地址再找 */
  function noteAnchor(n) {
    if (n.link && n.link.isConnected && displayed(n.link)) return n.link
    var all = root.querySelectorAll('a[href]')
    for (var i = 0; i < all.length; i++) if (all[i].getAttribute('href') === n.url && displayed(all[i])) return (n.link = all[i])
    return null
  }

  function scheduleMargin() {
    if (!bookImages || marginRaf) return
    var raf = window.requestAnimationFrame || function (fn) { return setTimeout(fn, 16) }
    marginRaf = raf(function () {
      marginRaf = 0
      layoutMargin()
    })
  }

  /** 按文中先后从上往下排：各自对齐那一行，挤在一起的往下让。专注时想法收起来，只留圆点 */
  function layoutMargin() {
    var box = root.getBoundingClientRect()
    var room = bookImages && !pg ? (window.innerWidth || 0) - box.right : 0
    var on = room >= MARGIN_GAP + MARGIN_MIN + MARGIN_EDGE
    if (on !== marginOn) {
      marginOn = on
      document.documentElement.classList.toggle('verso-margin-on', on)
      if (!on) closeSideNotes()
    }
    var quiet = on && focusOn
    document.documentElement.classList.toggle('verso-thoughts-off', quiet)
    if (!on || (!thoughts.length && !sideNotes.length)) return
    margin.style.left = box.right + MARGIN_GAP + 'px'
    margin.style.width = Math.min(MARGIN_MAX, room - MARGIN_GAP - MARGIN_EDGE) + 'px'
    var first = {}
    var marks = thoughts.length ? root.querySelectorAll('mark.verso-hl') : []
    for (var i = 0; i < marks.length; i++) {
      var id = marks[i].getAttribute('data-excerpt-id')
      if (!first[id] && activeMark(marks[i])) first[id] = marks[i]
    }
    var y = scrollTop()
    var list = []
    thoughts.forEach(function (t) {
      var at = quiet ? null : first[t.id]
      t.node.hidden = !at
      if (at) list.push({ node: t.node, y: lineCenter(at) + y - MARGIN_LINE / 2 })
    })
    sideNotes.forEach(function (n) {
      var at = noteAnchor(n)
      if (at) n.y = lineCenter(at) + y - MARGIN_LINE / 2
      list.push({ node: n.node, y: n.y || 0 })
    })
    list.sort(function (a, b) { return a.y - b.y })
    var bottom = -Infinity
    list.forEach(function (it) {
      var top = Math.max(it.y, bottom + MARGIN_SPACE)
      it.node.style.top = Math.round(top) + 'px'
      bottom = top + it.node.getBoundingClientRect().height
    })
  }

  function marginLayer() {
    if (!margin) {
      margin = el('div')
      margin.id = 'verso-margin'
      document.body.appendChild(margin)
    }
    return margin
  }

  function setThoughts(items) {
    thoughts.forEach(function (t) { t.node.remove() })
    thoughts = []
    if (!bookImages) return marginOn ? layoutMargin() : undefined
    ;(items || []).forEach(function (it) {
      var text = String((it && it.note) || '').trim()
      if (!text) return
      var b = el('button', 'verso-thought')
      b.type = 'button'
      b.setAttribute('aria-label', '想法：' + text)
      b.appendChild(el('span', 'verso-thought-dot verso-dot-' + (HL_COLORS[it.color] ? it.color : 'yellow')))
      b.appendChild(el('span', 'verso-thought-text', text))
      onTap(b, function () {
        var r = rectOf(b.getBoundingClientRect())
        post({ type: 'highlightClicked', excerptId: it.excerptId, rect: r, margin: r })
      })
      marginLayer().appendChild(b)
      thoughts.push({ id: String(it.excerptId), node: b })
    })
    layoutMargin()
  }

  /** 点了正文里的高亮：编辑它的面板放在旁边哪里。旁边放不下时没有 */
  function marginRect(excerptId, rect) {
    if (!marginOn) return undefined
    for (var i = 0; i < thoughts.length; i++) {
      if (thoughts[i].id === String(excerptId) && !thoughts[i].node.hidden) return rectOf(thoughts[i].node.getBoundingClientRect())
    }
    var box = root.getBoundingClientRect()
    var room = (window.innerWidth || 0) - box.right
    return { x: box.right + MARGIN_GAP, y: rect.y + (rect.height - MARGIN_LINE) / 2, width: Math.min(MARGIN_MAX, room - MARGIN_GAP - MARGIN_EDGE), height: MARGIN_LINE }
  }

  /** 内容和正文走同一套净化 */
  function noteNode(html, action, url) {
    var node = el('aside')
    node.setAttribute('role', 'note')
    node.setAttribute('aria-label', '注释')
    node.tabIndex = -1
    var body = el('div', 'verso-article verso-note-body')
    body.lang = root.lang
    body.innerHTML = sanitizeArticle(html)
    dressBook(body)
    node.appendChild(body)
    if (action) {
      var go = el('button', null, action)
      go.type = 'button'
      onTap(go, function () {
        hideNote()
        post({ type: 'openNote', url: url || '' })
      })
      node.appendChild(go)
    }
    return node
  }

  function showNote(html, action, url) {
    if (!bookImages) return
    var link = noteLink && (!url || noteLink.getAttribute('href') === url) ? noteLink : null
    var n = { url: url || '', link: link, node: noteNode(html, action, url) }
    layoutMargin()
    if (marginOn) {
      dropPopup()
      sideNotes = sideNotes.filter(function (o) {
        if (o.url !== n.url) return true
        o.node.remove()
        return false
      })
      n.node.className = 'verso-side-note'
      marginLayer().appendChild(n.node)
      sideNotes.push(n)
      markNoteLinks()
      layoutMargin()
    } else {
      hideNote()
      n.node.id = 'verso-note'
      document.body.appendChild(n.node)
      note = n
      placePopup()
    }
    n.node.focus({ preventScroll: true })
  }

  /** 贴着注释号放，默认在下面，下面放不下就到上面 */
  function placePopup() {
    var link = noteAnchor(note)
    // 注释号没了（那段正在重画）：已经放好的留在原处
    if (!link && note.node.style.top) return
    var at = link ? link.getBoundingClientRect() : { left: 0, top: 0, bottom: 0 }
    var box = note.node.getBoundingClientRect()
    var h = window.innerHeight || 0
    var y = at.bottom + 10
    if (y + box.height > h - 12 && at.top - 10 - box.height > viewTop()) y = at.top - 10 - box.height
    var x = Math.max(12, Math.min(at.left - 20, (window.innerWidth || 0) - box.width - 28))
    if (pg) {
      // 不出这一页；上下都放不下就往上让
      var left = pg.left + (pg.two && at.left > pg.left + pg.width / 2 ? pg.width - pg.page : 0)
      x = Math.max(left, Math.min(at.left - 20, left + pg.page - box.width))
      y = Math.max(viewTop() + 12, Math.min(y, h - 12 - box.height))
    }
    note.node.style.left = x + 'px'
    note.node.style.top = Math.round(y + (pg ? 0 : scrollTop())) + 'px'
  }

  /** 注释的译文，晚一点才到 */
  function setNoteTranslation(url, parts) {
    var n = note && note.url === url ? note : sideNotes.filter(function (o) { return o.url === url })[0]
    if (!n || !parts || !parts.length) return
    var old = n.node.querySelector('.verso-note-zh')
    if (old) old.remove()
    var zh = el('div', 'verso-note-zh')
    zh.lang = 'zh-CN'
    parts.forEach(function (html) {
      var p = el('p')
      p.innerHTML = sanitizeTranslation(html)
      // 开头的注释号原文里已经有了
      var no = p.firstElementChild
      if (no && no.tagName === 'A' && !normText(p.textContent.slice(0, p.textContent.indexOf(no.textContent))) && /^https:\/\/verso-book\.invalid\//.test(no.getAttribute('href') || '')) no.remove()
      zh.appendChild(p)
    })
    n.node.insertBefore(zh, n.node.querySelector('.verso-note-body').nextSibling)
    if (n === note) placePopup()
    else layoutMargin()
  }

  /** 旁边开着哪几条，正文里的号就标着 */
  function markNoteLinks() {
    var old = root.querySelectorAll('.verso-note-on')
    for (var i = 0; i < old.length; i++) old[i].classList.remove('verso-note-on')
    sideNotes.forEach(function (n) {
      var at = noteAnchor(n)
      if (at) at.classList.add('verso-note-on')
    })
  }
  function closeSideNotes(test) {
    var gone = sideNotes.filter(function (n) { return !test || test(n) })
    if (!gone.length) return
    sideNotes = sideNotes.filter(function (n) { return gone.indexOf(n) < 0 })
    gone.forEach(function (n) { n.node.remove() })
    markNoteLinks()
    if (!sideNotes.length) post({ type: 'noteClosed' })
    scheduleMargin()
  }
  function dropPopup() {
    if (!note) return
    note.node.remove()
    note = null
    post({ type: 'noteClosed' })
  }
  function hideNote() {
    dropPopup()
    closeSideNotes()
  }
  document.addEventListener(
    'mousedown',
    function (e) {
      if (note && !note.node.contains(e.target)) dropPopup()
    },
    true
  )
  // 双页：注释开着时上下滚交给网页。不是在滚一条长注释，就是想接着读：收起
  document.addEventListener(
    'wheel',
    function (e) {
      if (pg && note && !(note.node.contains(e.target) && note.node.scrollHeight > note.node.clientHeight + 1)) dropPopup()
    },
    { capture: true, passive: true }
  )
  /** 滚出屏幕就收起，免得 Esc 先去关一个看不见的东西 */
  function dropNoteOffscreen() {
    function off(n) {
      var r = n.node.getBoundingClientRect()
      return r.bottom < 0 || r.top > (window.innerHeight || 0)
    }
    if (note && off(note)) dropPopup()
    closeSideNotes(off)
  }
  function inNote(node) {
    return !!(note && note.node.contains(node)) || sideNotes.some(function (n) { return n.node.contains(node) })
  }

  /** 笔记抽屉开、关：网页会窄（宽）这么多，正文尽量停在原处（见 #verso-page 的 margin）。target = 变完以后网页多宽 */
  function setSide(width, target) {
    clearTimeout(side.timer)
    // 同时又拖了窗口的话等不到那个宽度：半秒后不管怎样都算数，免得正文一直偏着
    side = { width: width, target: target, on: false, timer: setTimeout(function () { applySide(true) }, SIDE_WAIT_MS) }
    applySide()
  }
  function applySide(force) {
    if (side.on) return
    var w = window.innerWidth || 0
    if (!force && (side.width ? w > side.target + 1 : w < side.target - 1)) return
    side.on = true
    clearTimeout(side.timer)
    document.documentElement.style.setProperty('--verso-side', side.width + 'px')
    if (bookImages) layoutMargin()
  }
  window.addEventListener('resize', function () {
    applySide()
    if ((pg || (pagedWanted && bookImages)) && articleId != null) {
      if (focusPadded !== focusOn) setFocusPad(focusOn)
      repage()
    } else syncFloats()
    if (bookImages) layoutMargin()
  })

  // ---------- 书：双页 ----------
  // 正文排成等高的多栏（CSS 多栏，一栏就是一页），整块往左移来翻页；窗口窄了每次只显示一栏。对照时一栏有两页宽，
  // 译文浮在右半边。换算都用「接起来的坐标」：第几栏 × 栏高 + 栏内的高度，这样位置、百分比和滚动版式是同一套算法。

  var PAGE_TWO_MIN = 1000 // 网页够这么宽才放两页
  var PAGE_SIDE = 72 // 两边至少留这么宽，放翻页按钮
  var PAGE_TOP = 40
  var PAGE_BOTTOM = 64
  // 卡片：正文左右留多宽，离窗口底边多远（那里放页码）
  var CARD_PAD = 72
  var CARD_BOTTOM = 36
  var LATER_MS = 400

  /** 一个元素从哪到哪。按页显示时是接起来的坐标，和滚动版式一样相对现在的位置算 */
  function boxOf(node) {
    if (!pg) return node.getBoundingClientRect()
    var rects = node.getClientRects()
    var at = flow.getBoundingClientRect()
    var off = viewTop() - scrollTop()
    function y(r, v) {
      return Math.floor((r.left - at.left + 1) / pg.step) * pg.height + v - at.top + off
    }
    if (!rects.length) return { top: off, bottom: off, height: 0 }
    var first = rects[0]
    var last = rects[rects.length - 1]
    var top = y(first, first.top)
    var bottom = y(last, last.bottom)
    return { top: top, bottom: bottom, height: bottom - top }
  }

  /** 眼前从哪一段的哪里开始。版面变来变去都对着最初这一处，不会越挪越远；翻页后重新量 */
  function pageSpot() {
    if (pg.keep && pg.keep.view === pg.view) return pg.keep
    var top = viewTop()
    var out = { view: pg.view, id: null, blockHash: null, blockOffset: 0 }
    var prev = null
    var els = root.querySelectorAll('[data-block-id], img')
    for (var i = 0; i < els.length; i++) {
      var id = els[i].getAttribute('data-block-id')
      var rep = id ? representative(id) : els[i]
      if (!rep) continue
      var r = boxOf(rep)
      if (r.bottom <= top + 1) {
        if (id) prev = id
        continue
      }
      // 开头是图：记成上一段的末尾，回来时去它后面的那样东西
      var image = !id && !!prev
      if (!id && !prev) continue
      out.id = image ? prev : id
      out.blockHash = posHashes[out.id] || null
      // 章的开头：章名也要露出来
      out.blockOffset = image ? 1 : pg.view === 0 ? -4 : r.height > 0 ? Math.max(0, (top - r.top) / r.height) : 0
      break
    }
    return (pg.keep = out)
  }

  /** 这一段后面的图或下一段 */
  function contentAfter(block) {
    var els = root.querySelectorAll('[data-block-id], img')
    for (var i = Array.prototype.indexOf.call(els, block) + 1; i > 0 && i < els.length; i++) {
      if (!block.contains(els[i]) && displayed(els[i])) return els[i]
    }
    return null
  }

  function moveTo(y) {
    if (!pg) return window.scrollTo(0, y)
    // 多算半行：正好在页首的那一行别因为零头算到上一页
    showView(Math.floor((y + pg.line / 2) / pg.height), false)
  }

  function showView(view, animate) {
    view = Math.max(0, Math.min(pg.last, Math.floor(view / pg.per) * pg.per))
    var changed = view !== pg.view
    pg.view = view
    flow.classList.toggle('verso-turning', animate)
    flow.style.transform = 'translateX(' + -view * pg.step + 'px)'
    reportPages()
    reportScrollProgress(false)
    if (!changed) return
    dropPopup()
    onScrollForSelection()
    schedulePosition()
  }

  function turnPage(up, held) {
    if (!pg) return
    endRestore()
    if (up && pg.held) {
      // 为了让正在读的不动，前面留了空：先排回正常的样子，上一页才接得上
      var at = pageSpot()
      repage()
      var y = targetTop(at)
      pg.keep = null
      if (y > scrollTop() + pg.line) return showView(pg.view, false)
    }
    var to = pg.view + (up ? -pg.per : pg.per)
    if (to >= 0 && to <= pg.last) showView(to, true)
    else if (!held) post({ type: 'pageEdge', articleId: articleId, up: !!up })
  }

  /** 手机：版面跟着手指走；松手时 turn 为 -1 / 1 就翻，0 弹回去 */
  function dragPage(dx) {
    if (!pg) return
    dropPopup()
    // 到头了拖不动那么多
    if ((dx > 0 && pg.view === 0) || (dx < 0 && pg.view >= pg.last)) dx *= 0.35
    flow.classList.remove('verso-turning')
    flow.style.transform = 'translateX(' + (dx - pg.view * pg.step) + 'px)'
  }
  function releaseDrag(turn) {
    if (!pg) return
    var view = pg.view
    if (turn) turnPage(turn < 0, false)
    if (pg.view === view) showView(view, true)
  }

  /** 手机：点的地方是不是要网页自己处理的（链接、高亮、图、注释、按钮） */
  function tapsControl(x, y) {
    var t = document.elementFromPoint(x, y)
    if (!t) return false
    if (t.closest('a[href], button, img, summary, #verso-note')) return true
    return !!highlightTarget(t, x, y)
  }

  /** 跳去看一处（摘录、小节、书内链接）：不算读到那儿 */
  function peek(node) {
    endRestore()
    reportPosition()
    var y = boxOf(node).top - viewTop() + scrollTop()
    moveTo(y)
    ignorePositionAt(scrollTop())
  }

  /** 旁白、查找会自己把后面的页滚出来（page 是 overflow: hidden，脚本和系统仍能滚）：换成翻到那一页。拖选时不跟 */
  var mouseHeld = false
  document.addEventListener('mousedown', function (e) { mouseHeld = e.button === 0 }, true)
  function mouseReleased() {
    if (!mouseHeld) return
    mouseHeld = false
    onSelectionChange()
  }
  document.addEventListener('mouseup', mouseReleased, true)
  // 拖着选中的文字放到别处：没有 mouseup
  document.addEventListener('dragend', mouseReleased, true)
  function followReveal() {
    var dx = page.scrollLeft
    if (!dx && !page.scrollTop) return
    page.scrollLeft = 0
    page.scrollTop = 0
    if (!dx || mouseHeld) return
    showView(pg.view + (dx > 0 ? Math.floor((dx + pg.width - 1) / pg.step) : Math.floor((dx + 1) / pg.step)), false)
  }

  function reportPages() {
    // 对照时一栏是左右两页
    var n = pg.facing ? 2 : 1
    var msg = {
      type: 'pages', first: pg.view * n + 1, last: Math.min(pg.view + pg.per, pg.count) * n, total: pg.count * n,
      left: pg.left, right: (window.innerWidth || 0) - pg.left - pg.width
    }
    var key = JSON.stringify(msg)
    if (key === pg.reported) return
    pg.reported = key
    post(msg)
  }

  // 译文一段段到，每排一次长章要几十毫秒：眼前看不到的攒着一起排，翻页才不会顿
  var later = new Set()
  var laterTimer = 0
  function applyLater(id) {
    var rep = representative(id)
    if (rep && spansView(rep)) return false
    later.add(id)
    if (!laterTimer) laterTimer = setTimeout(function () { repage(null, true) }, LATER_MS)
    return true
  }
  function takeLater() {
    clearTimeout(laterTimer)
    laterTimer = 0
    var ids = Array.from(later)
    later.clear()
    return ids
  }

  function syncFocusPad() {
    if (!pg || focusPadded === focusOn) return
    setFocusPad(focusOn)
    repage()
  }

  /** 会改变版面的事都从这里走：改完停在原来读的那一段。hold = 前面的内容变了也不许动眼前的（译文陆续到达、图片载入） */
  function repage(change, hold) {
    var was = !!pg
    var ids = takeLater()
    if (ids.length) {
      var more = change
      change = function () {
        ids.forEach(function (id) { apply(id, blocks[id]) })
        if (more) more()
      }
    }
    // 改窗口大小时也走这里：太矮（窗口收起来了）先不管
    if ((window.innerHeight || 0) < 100) return change && change()
    if (!was) endHold()
    var target = posTarget
    var at = target || (pg ? pageSpot() : currentPosition())
    var before = currentPosition().percent
    var moved = positionMoved()
    if (change) change()
    layoutPages(hold && !target && was && pg.view > 0 ? at : null)
    if (!pg && !was) return
    var y = targetTop(Object.assign({ percent: before }, at))
    moveTo(y)
    if (pg) pg.keep = target ? null : Object.assign({}, at, { view: pg.view })
    posHeight = bodyHeight()
    // 不是用户翻的；但百分比变了，读过的要按新版面再报一次
    posBaseY = moved || (posReported && !target) ? -Infinity : scrollTop()
    if (moved || (posReported && !target)) schedulePosition()
    else if (posOn && pg && !target) {
      pg.relaid = true
      clearTimeout(bookSettleTimer)
      bookSettleTimer = setTimeout(settleBook, POS_SETTLE_MS)
    }
    reportScrollProgress(false)
    if (!pg) layoutMargin()
    if (!note) return
    if (pg && (!note.link || !note.link.isConnected || !inView(note.link))) dropPopup()
    else placePopup()
  }

  /** 有一部分在眼前 */
  function spansView(node) {
    var r = boxOf(node)
    return r.bottom > viewTop() + 1 && r.top < viewTop() + pg.per * pg.height
  }
  function inView(node) {
    var r = boxOf(node)
    return r.top >= viewTop() - 1 && r.top < viewTop() + pg.per * pg.height
  }

  /** 按现在的窗口、字号、译文排一遍。hold：这一段的这一行要正好在页首 */
  function layoutPages(hold) {
    var html = document.documentElement
    if (!pagedWanted || !bookImages) {
      if (!pg) return
      pg = null
      ;['verso-paged', 'verso-two', 'verso-facing'].forEach(function (c) { html.classList.remove(c) })
      flow.style.transform = ''
      flow.classList.remove('verso-turning')
      clearPins()
      placeAll()
      post({ type: 'pages', total: 0 })
      return
    }
    if (!flow) {
      // 第一次按页显示时才包这一层，外壳和文章共用、不用改
      flow = el('div')
      flow.id = 'verso-flow'
      while (page.firstChild) flow.appendChild(page.firstChild)
      page.appendChild(flow)
    }
    if (marginOn) closeSideNotes()
    var style = window.getComputedStyle(root)
    var font = parseFloat(style.fontSize) || 16
    var line = parseFloat(style.lineHeight) || font * 1.72
    var width = window.innerWidth || 0
    var p = pg || { view: 0, keep: null, reported: '' }
    var bilingual = currentMode === 'bilingual' && inserted.size > 0
    p.two = width >= PAGE_TWO_MIN
    p.line = line
    var box = pageBox && !p.two ? pageBox : { side: PAGE_SIDE, top: PAGE_TOP, bottom: PAGE_BOTTOM }
    p.gap = p.two ? Math.round(Math.min(96, width / 15)) : PAGE_SIDE
    // 一行正好排满整数个字，两端对齐才不用拉开字距
    p.page = Math.max(1, Math.floor(Math.min(p.two ? Math.max(540, font * 28) : Math.max(660, font * 34), p.two ? (width - PAGE_SIDE * 2 - p.gap) / 2 : width - box.side * 2) / font)) * font
    // 手机上一页正好一屏宽，跟着手指拖的时候看得到下一页
    if (box === pageBox) p.gap = width - p.page
    p.width = p.two ? p.page * 2 + p.gap : p.page
    // 手机上不取整：差半个像素栏就窄 1px，每翻一页偏 1px，越往后越歪
    p.left = box === pageBox ? (width - p.width) / 2 : Math.round((width - p.width) / 2)
    p.height = Math.max(3, Math.floor(((window.innerHeight || 0) - viewTop() - box.top - box.bottom) / line)) * line
    var facing = p.two && bilingual
    var turned = facing !== !!p.facing
    p.facing = facing
    p.per = p.two && !facing ? 2 : 1
    p.step = (facing ? p.width : p.page) + p.gap
    pg = p
    var set = { 'verso-paged': true, 'verso-two': p.two, 'verso-facing': facing }
    for (var c in set) html.classList.toggle(c, set[c])
    var vars = {
      page: p.page, gap: p.gap, view: p.width, left: p.left, top: viewTop() + box.top, height: p.height, line: line,
      'card-top': viewTop() + 2, 'card-left': Math.max(8, p.left - CARD_PAD), 'card-width': Math.min(width - 16, p.width + CARD_PAD * 2),
      'card-height': (window.innerHeight || 0) - viewTop() - 2 - CARD_BOTTOM
    }
    for (var v in vars) html.style.setProperty('--pg-' + v, vars[v] + 'px')
    if (turned) placeAll()
    clearPins()
    syncFloats()
    tidyBlocks()
    keepHeadings(null)
    p.held = !!hold && holdLine(hold)
    var end = boxOf(root).bottom - viewTop() + scrollTop()
    var all = endNav && !endNav.hidden ? boxOf(endNav).bottom - viewTop() + scrollTop() : end
    var pages = function (y) { return Math.max(1, Math.ceil((y - 1) / p.height)) }
    p.count = Math.max(pages(all), pages(end))
    p.last = Math.floor((p.count - 1) / p.per) * p.per
    html.style.setProperty('--pg-all', (p.count + p.per) * p.step + 'px')
    p.endView = Math.floor((pages(end) - 1) / p.per) * p.per
  }

  function clearPins() {
    var old = flow.querySelectorAll('[data-verso-pin], [data-verso-gap]')
    for (var i = 0; i < old.length; i++) old[i].hasAttribute('data-verso-gap') ? old[i].remove() : old[i].removeAttribute('data-verso-pin')
  }

  /** 书：一章刚放进来时收拾一遍。书自带的颜色、图宽（BookStyle.swift 写成属性）在这里落到元素上 */
  function dressBook(box) {
    var ps = box.querySelectorAll('p, div')
    for (var j = 0; j < ps.length; j++) {
      // 段首自带空格的不再缩进；夹着长网址的不两端对齐，不然字距会被拉得很开
      var lead = /^\s*/.exec(ps[j].textContent)[0].replace(/[^\u3000\u00a0]/g, '')
      ps[j].toggleAttribute('data-verso-flush', !!lead)
      if (lead) ps[j].style.setProperty('--book-lead', lead.replace(/\u00a0/g, '').length)
      ps[j].toggleAttribute('data-verso-ragged', /[!-~]{25}/.test(ps[j].textContent))
    }
    var colored = box.querySelectorAll('[data-verso-color]')
    for (var c = 0; c < colored.length; c++) {
      var color = colored[c].getAttribute('data-verso-color')
      if (/^[0-9a-f]{6}$/.test(color)) colored[c].style.setProperty('--book-color', '#' + color)
    }
    ;[['fill', '--book-fill'], ['line', '--book-line']].forEach(function (k) {
      var els = box.querySelectorAll('[data-verso-' + k[0] + ']')
      for (var n = 0; n < els.length; n++) {
        var v = els[n].getAttribute('data-verso-' + k[0])
        if (/^[0-9a-f]{6}$/.test(v)) els[n].style.setProperty(k[1], '#' + v)
      }
    })
    // 一段一段各画各的框，挨着又一样的连成一块
    var boxed = box.querySelectorAll('[data-verso-fill], [data-verso-border]')
    var look = function (n) { return n && ['tagName', 'fill', 'border', 'line', 'float'].map(function (k) { return k === 'tagName' ? n.tagName : n.getAttribute('data-verso-' + k) }).join() }
    for (var b = 0; b < boxed.length; b++) {
      var next = boxed[b].nextElementSibling
      if (boxed[b].tagName !== 'P' || look(boxed[b]) !== look(next)) continue
      boxed[b].setAttribute('data-verso-more', '')
      next.setAttribute('data-verso-joined', '')
    }
    var sized = box.querySelectorAll('[data-verso-width]')
    for (var s = 0; s < sized.length; s++) {
      var w = Number(sized[s].getAttribute('data-verso-width'))
      if (w >= 5 && w <= 100) sized[s].style.setProperty('--book-width', w + '%')
    }
    var imgs = box.querySelectorAll('img')
    for (var i = 0; i < imgs.length; i++) {
      // 只有一边是字的：大图是插图，不是字里的小图
      if (imgs[i].getAttribute('data-verso-inline') === '1' && !imgs[i].hasAttribute('data-verso-note')) {
        imgs[i].addEventListener('load', function () {
          if (this.naturalHeight > 80) this.removeAttribute('data-verso-inline')
        })
      }
    }
  }

  /** 图旁边放不下几个字的（手机、字号大）：不环绕，改成上下排 */
  function syncFloats() {
    var width = pg ? pg.page : root ? root.clientWidth : 0
    var font = root ? parseFloat(window.getComputedStyle(root).fontSize) || 16 : 16
    document.documentElement.classList.toggle('verso-stack', !!bookImages && width > 0 && width * 0.55 < font * 8)
  }

  function tidyBlocks() {
    var imgs = root.querySelectorAll('img[loading="lazy"]')
    // 后面几页的图到眼前才载入的话，页数会一路变
    for (var i = 0; i < imgs.length; i++) imgs[i].setAttribute('loading', 'eager')
    var tables = root.querySelectorAll('table')
    for (var k = 0; k < tables.length; k++) {
      tables[k].removeAttribute('data-verso-tight')
      // 时间、编号这类短的不折行
      var cells = tables[k].querySelectorAll('td, th')
      for (var n = 0; n < cells.length; n++) cells[n].toggleAttribute('data-verso-short', cells[n].textContent.trim().length <= 8)
      if (tables[k].offsetWidth > pg.page + 1) tables[k].setAttribute('data-verso-tight', '')
    }
  }

  /** 标题不单独留在页底：后面的内容在下一页时，标题也过去（WebKit 不认 break-after: avoid） */
  function keepHeadings(after) {
    var hs = root.querySelectorAll('h1, h2, h3, h4, h5, h6')
    for (var i = 0; i < hs.length; i++) {
      var h = hs[i]
      if (after && !(after.compareDocumentPosition(h) & 4)) continue
      var next = h.nextElementSibling
      while (next && (next.hasAttribute('data-verso-for') || !displayed(next))) next = next.nextElementSibling
      if (!next || !displayed(h)) continue
      if (pageOf(boxOf(h).top) === pageOf(boxOf(next).top)) continue
      // 几个标题连着的，从第一个开始一起走
      while (h.previousElementSibling && /^H[1-6]$/.test(h.previousElementSibling.tagName)) h = h.previousElementSibling
      if ((boxOf(h).top - viewTop() + scrollTop()) % pg.height > 1) h.setAttribute('data-verso-pin', '')
    }
  }
  function pageOf(top) {
    return Math.floor((top - viewTop() + scrollTop() + 1) / pg.height)
  }

  /** 在正在读的那段前面垫一截空白，让眼前这一行仍在页首。不用垫时返回 false */
  function holdLine(at) {
    var block = at.id && blockEl(at.id)
    var rep = block && (at.blockOffset >= 1 ? contentAfter(block) : representative(at.id))
    if (!rep || rep.closest('table')) return false
    var part = at.blockOffset >= 1 ? 0 : Math.max(0, at.blockOffset)
    var span = pg.height * pg.per
    var where = function () {
      var r = boxOf(rep)
      var y = r.top - viewTop() + scrollTop() + r.height * part
      return ((y % span) + span) % span
    }
    var y = where()
    if (y < 2 || span - y < 2) return false
    var gap = el('div')
    gap.setAttribute('data-verso-gap', '')
    gap.setAttribute('aria-hidden', 'true')
    rep.parentNode.insertBefore(gap, rep)
    // 少垫 1px：差一点点时这一行会被挤到下一页，而不是把上一行也带过来
    gap.style.height = span - where() - 1 + 'px'
    var pins = root.querySelectorAll('[data-verso-pin]')
    for (var i = 0; i < pins.length; i++) if (gap.compareDocumentPosition(pins[i]) & 4) pins[i].removeAttribute('data-verso-pin')
    keepHeadings(gap)
    return true
  }

  // ---------- 事件 ----------

  /** 取高亮元素在点击位置 (x, y) 所在行的矩形，让面板贴着点击处弹出 */
  function rectAtPoint(el, x, y) {
    var rects = el.getClientRects ? el.getClientRects() : []
    var hasPoint = typeof x === 'number' && typeof y === 'number' && (x !== 0 || y !== 0)
    var best = null
    var bestDist = Infinity
    for (var i = 0; i < rects.length; i++) {
      var r = rects[i]
      if (r.width <= 0 && r.height <= 0) continue
      if (hasPoint) {
        if (x >= r.left - 2 && x <= r.right + 2 && y >= r.top - 2 && y <= r.bottom + 2) {
          return { x: x, y: r.top, width: 0, height: r.height }
        }
        var dy = y < r.top ? r.top - y : y > r.bottom ? y - r.bottom : 0
        var dx = x < r.left ? r.left - x : x > r.right ? x - r.right : 0
        var d = dy * 10 + dx
        if (d < bestDist) {
          bestDist = d
          best = r
        }
      } else if (!best) {
        best = r
      }
    }
    if (best) return hasPoint ? { x: Math.min(Math.max(x, best.left), best.right), y: best.top, width: 0, height: best.height } : rectOf(best)
    var box = el.getBoundingClientRect ? el.getBoundingClientRect() : null
    if (hasPoint && box && box.height > 0) return { x: x, y: box.top, width: 0, height: box.height }
    return rectOf(box)
  }

  /**
   * 点击 / 右键落在哪条已有高亮上：{ excerptId, rect }（rect 是点击处所在行的矩形，面板贴着点击处放）。
   * 不在高亮上、在链接里（按链接处理）、对照模式下的译文侧高亮（只作对照，CSS 已不可点；脚本、无障碍点击也不认）返回 null
   */
  function highlightTarget(t, x, y) {
    if (!t || !t.closest || !root) return null
    if (t.closest('a[href]')) return null
    var hl = t.closest('mark.verso-hl')
    if (!hl || !root.contains(hl)) return null
    var side = hl.classList.contains('verso-hl-zh')
    if (side && !hl.classList.contains('verso-hl-solo') && !root.classList.contains('verso-only-zh')) return null
    var hid = hl.getAttribute('data-excerpt-id')
    return { excerptId: Number(hid), rect: rectAtPoint(hl, x, y) }
  }

  function sameRange(a, b) {
    try {
      return a.compareBoundaryPoints(Range.START_TO_START, b) === 0 && a.compareBoundaryPoints(Range.END_TO_END, b) === 0
    } catch (e) {
      return false
    }
  }

  /** 点 (x, y) 落在选区的某个矩形里（容差 2px）；拿不到矩形的环境（jsdom）按落在里面算 */
  function pointInRange(range, x, y) {
    if (!range.getClientRects) return true
    var rects = range.getClientRects()
    for (var i = 0; i < rects.length; i++) {
      var r = rects[i]
      if (x >= r.left - 2 && x <= r.right + 2 && y >= r.top - 2 && y <= r.bottom + 2) return true
    }
    return false
  }

  // N6-03：在高亮上右键 → 不出 WebKit 的菜单，把 excerptId 和位置交给 Swift 弹原生菜单；不在高亮上的右键照旧。
  // 按下鼠标时记下选区：右键落在自己选中的文字里时 WebKit 不改选区，这时保留默认菜单（拷贝选中的文字）；
  // 否则 WebKit 在派发 contextmenu 之前已经把右键处的词选中了，清掉它，免得弹出划词浮层。
  // 选区没变不一定是落在选区里：在想法圆点、标点、空白上右键时 WebKit 选不到词，别处的旧选区原样留着，所以还要看坐标。
  var selAtMouseDown = null
  document.addEventListener(
    'mousedown',
    function () {
      var sel = window.getSelection ? window.getSelection() : null
      selAtMouseDown = sel && sel.rangeCount && !sel.isCollapsed ? sel.getRangeAt(0).cloneRange() : null
    },
    true
  )
  document.addEventListener(
    'contextmenu',
    function (e) {
      // 只用这一次右键按下时记的（没有按下就派发的 contextmenu 不拿上一次的）
      var before = selAtMouseDown
      selAtMouseDown = null
      var hit = highlightTarget(e.target, e.clientX, e.clientY)
      if (!hit) return
      var sel = window.getSelection ? window.getSelection() : null
      if (before && sel && sel.rangeCount && !sel.isCollapsed) {
        var range = sel.getRangeAt(0)
        if (sameRange(before, range) && pointInRange(range, e.clientX, e.clientY)) return
      }
      e.preventDefault()
      clearTimeout(selTimer)
      selTimer = 0
      if (sel) sel.removeAllRanges()
      if (selReported) {
        selReported = false
        post({ type: 'selectionCleared' })
      }
      post({ type: 'highlightContextMenu', excerptId: hit.excerptId, x: e.clientX, y: e.clientY, rect: hit.rect })
    },
    true
  )

  document.addEventListener(
    'click',
    function (e) {
      var t = e.target
      for (var n = t; n; n = n.parentElement) {
        var action = tapActions.get(n)
        if (!action) continue
        e.preventDefault()
        action()
        return
      }
      var a = t.closest && t.closest('a[href]')
      // 点已有高亮（链接里的高亮仍按链接处理；拖选结束时的 click 不算）
      var hit = highlightTarget(t, e.clientX, e.clientY)
      if (hit) {
        var cur = window.getSelection ? window.getSelection() : null
        if (!cur || cur.isCollapsed) {
          post({ type: 'highlightClicked', excerptId: hit.excerptId, rect: hit.rect, bounds: highlightBounds(hit.excerptId) || undefined, margin: marginRect(hit.excerptId, hit.rect) })
          return
        }
      }
      var img = t.tagName === 'IMG' ? t : null
      // 书：注释写在小图标的 alt 里
      if (img && bookImages && img.hasAttribute('data-verso-note')) {
        e.preventDefault()
        noteLink = img
        var tip = el('p', null, img.getAttribute('alt') || '')
        showNote(tip.outerHTML, '', '')
        post({ type: 'noteOpened' })
        return
      }
      // 字里的小图不用放大看；在链接里的按链接处理
      if (img && img.hasAttribute('data-verso-inline')) img = null
      // 与 Reader.tsx 相同：普通链接里的图片照旧去浏览器；没有链接或链接指向原图文件时打开预览
      var linkHref = a ? a.getAttribute('href') : null
      if (img && (!a || isImageLink(linkHref))) {
        e.preventDefault()
        var orig = proxiedImages.get(img)
        post({
          type: 'openImage',
          src: orig ? orig.src : img.currentSrc || img.getAttribute('src') || '',
          srcset: (orig ? orig.srcset : img.getAttribute('srcset')) || '',
          linkHref: linkHref
        })
        return
      }
      if (a) {
        e.preventDefault()
        var href = a.getAttribute('href') || ''
        // 书内链接（BookLink）：跳到哪、是不是注释由 Swift 判断
        if (bookImages && href.indexOf('https://verso-book.invalid/') === 0) {
          // 再点一下已经开着的：收起
          if (sideNotes.some(function (n) { return n.link === a })) return closeSideNotes(function (n) { return n.link === a })
          if (!inNote(a)) noteLink = a
          post({ type: 'bookLink', url: href, rect: rectOf(a.getBoundingClientRect()) })
          return
        }
        if (/^https?:\/\//i.test(href)) post({ type: 'openLink', url: href })
      }
    },
    true
  )

  // ---------- 对 Swift 暴露的接口 ----------

  window.VersoReader = {
    /**
     * 可选字段（不带 = 关闭）：
     * nav 文末的上一篇 / 下一篇；track 记录阅读位置，配 blockHashes（段落 id → 内容 hash）；restore 上次的位置；
     * reload = 同一篇换了正文（抓到全文、刷新），停在原来读到的地方；
     * steady = 眼前这段不被上面后到的译文推走（书总是这样）；
     * book = 书的 id：读的是书里的一章，这时 articleId 是章的 id。读到章末不停止上报；nav.unit 换掉「篇」字，nav.finished 是读完
     */
    loadArticle: function (a) {
      // 换文章前先把上一篇还没报的位置报掉
      var moved = positionMoved()
      var keep = null
      if (posOn && articleId === a.articleId && (a.reload || moved) && scrollTop() > POS_MOVED_PX) {
        keep = posTarget || currentPosition()
        keep = { percent: keep.percent, blockHash: keep.blockHash, blockOffset: keep.blockOffset, keepY: scrollTop() }
      }
      reportPosition()
      endHold()
      if (finding) finding.top = null
      page.style.minHeight = ''
      if (posDone && !a.reload) keep = null
      // 网页里就是这篇：以现在的位置为准，不回到库里存的（停在开头的继续停在开头）
      var restore = a.reload && articleId === a.articleId ? keep : keep || a.restore
      posTarget = null
      clearTimeout(posTargetTimer)
      clearTimeout(bookSettleTimer)
      hideNote()
      setThoughts([])
      articleGen++
      var gen = articleGen
      articleId = a.articleId
      running = !!a.running
      blocks = a.blocks || {}
      inserted.clear()
      mermaidItems = []
      hlItems.clear()
      zhPlans = []
      zhPlanIds = new Set()
      clearTimeout(selTimer)
      selTimer = 0
      clearSelScroll()
      if (selReported) {
        selReported = false
        post({ type: 'selectionCleared' })
      }
      readingHold = null
      bookImages = a.book != null ? 'verso-reader://app/book/' + Number(a.book) + '/' : ''
      steady = !!bookImages || !!a.steady
      document.documentElement.classList.toggle('verso-book', !!bookImages)
      renderHeader(a.header)
      root.innerHTML = sanitizeArticle(a.segmentedHtml || '')
      root.lang = a.lang || 'en'
      if (bookImages) dressBook(root)
      syncFloats()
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
      posOn = !!a.track
      posHashes = a.blockHashes || {}
      posDone = false
      posReported = false
      setNav(a.nav)
      takeLater()
      if (pg) pg.view = 0
      if (pg) pg.keep = null
      if (pg || (pagedWanted && bookImages)) {
        layoutPages()
        moveTo(0)
      }
      posBaseY = scrollTop()
      posHeight = bodyHeight()
      if (posOn && !posObserver && window.ResizeObserver) {
        posObserver = new window.ResizeObserver(onBodyResize)
        posObserver.observe(root)
        // 窗口被完全遮住时 WebKit 不派发 ResizeObserver，图片载入另外听
        root.addEventListener('load', onBodyResize, true)
      }
      if (posOn && restore) beginRestore(restore)
      if (posOn && bookImages) bookSettleTimer = setTimeout(settleBook, POS_SETTLE_MS)
      // 书不放入场动画：动画里坐标是偏的，图片这时载入会让恢复的位置差几个像素
      if (page && !bookImages && document.documentElement.getAttribute('data-reduce-motion') !== 'on') {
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
      if (pg && applyLater(id)) return
      var at = steady && blockEl(id)
      // 只有在视口上面的才会推动正文
      if (at && (pg || at.getBoundingClientRect().top < viewTop())) keepReading(function () { apply(id, block) })
      else apply(id, block)
      var targetEl = blockEl(id)
      if (targetEl && /^H[1-3]$/.test(targetEl.tagName)) buildToc()
      scheduleMargin()
    },

    /** 开始翻译时给所有待翻段落显示骨架，停止时清掉 */
    setRunning: function (isRunning) {
      running = !!isRunning
      keepReading(function () {
        var els = root.querySelectorAll('[data-block-id]')
        for (var i = 0; i < els.length; i++) {
          var id = els[i].getAttribute('data-block-id')
          apply(id, blocks[id])
        }
      })
    },

    /** 标题译文到了（S3 起）：只重画头部，不动正文 */
    setTitleZh: function (text) {
      if (!headerData) return
      headerData.titleZh = text || null
      // 头部变高，正文自己的高度没变：恢复中的位置不会自动修正，这里补一次
      if (steady) keepReading(function () { renderHeader(headerData) })
      else renderHeader(headerData)
      if (steady && posTarget) applyTarget()
    },

    setMode: function (mode) {
      if (finding) finding.top = null
      if (pg) {
        repage(function () {
          setModeClass(mode)
          placeAll()
        }, true)
        return pg.keep && pg.keep.id
      }
      var anchor = topAnchor()
      setModeClass(mode)
      placeAll()
      buildToc()
      if (anchor) {
        var rep = representative(anchor.id)
        if (rep) window.scrollBy(0, rep.getBoundingClientRect().top - anchor.top)
      }
      updateTocActive(true)
      scheduleMargin()
      return anchor ? anchor.id : null
    },

    /** paged：书按页显示（双页，窄了是单页）；文章不带。topInset、pageBox 只有手机读书带 */
    setAppearance: function (a) {
      if (bookImages && articleId != null && (pg || a.paged)) repage(function () { setAppearance(a) })
      else setAppearance(a)
    },

    visibleBlockIds: function () {
      var out = []
      var top = pg ? viewTop() + 1 : 0
      var h = pg ? viewTop() + pg.per * pg.height : window.innerHeight
      var els = root.querySelectorAll('[data-block-id]')
      for (var i = 0; i < els.length; i++) {
        var id = els[i].getAttribute('data-block-id')
        var rep = representative(id)
        if (!rep) continue
        var r = boxOf(rep)
        if (r.bottom > top && r.top < h) out.push(id)
        else if (out.length) break
      }
      return out
    },

    /** 列表变了：换文末的上一篇 / 下一篇；null = 去掉 */
    setNav: function (n) {
      setNav(n)
      reportScrollProgress(false)
    },

    /** 进入 / 退出专注，同时换文末内容；要在 App 改布局之前调 */
    setFocus: function (on, n) {
      setFocus(!!on, n)
    },

    /** 退出 App 前取还没上报的阅读位置；没有返回 null */
    takePosition: function () {
      return takePosition()
    },

    /** 书：现在停在哪，不管动没动过（跳走之前记下来、跳到以后存下来） */
    position: function () {
      if (articleId == null || (window.innerHeight || 0) < 100) return null
      return positionMessage(currentPosition(), scrollTop() >= contentMax() - POS_END_PX)
    },

    /** 书：在这一章里回到一处（同 loadArticle 的 restore）；null = 章的开头。是程序滚动，不上报 */
    goTo: function (t) {
      endRestore()
      if (t) return beginRestore(t)
      moveTo(0)
      ignorePositionAt(0)
    },

    /** 书：章末的「下一章」已经整个露出来，再按空格就换章 */
    atEnd: function () {
      if (!endNav || endNav.hidden) return false
      return endNav.getBoundingClientRect().bottom <= (window.innerHeight || 0) + 1
    },

    /** 书：在刚点的注释号旁边放出注释（右边够宽放旁边，不够就地弹出）。action 是底下那个按钮的字，点了发 openNote；都收起时发 noteClosed */
    showNote: function (html, action, url) {
      showNote(html, action, url)
    },
    /** 书：注释的译文到了，一段一项 */
    setNoteTranslation: function (url, parts) {
      setNoteTranslation(url, parts)
    },
    /** 书：右边开（width > 0）、关（0）笔记抽屉；要在 App 改布局之前调 */
    setSide: function (width, target) {
      setSide(width, target)
    },
    hideNote: function () {
      hideNote()
    },

    /** 手动标为已读：现在停的位置作废 */
    forgetPosition: function () {
      endRestore()
      ignorePositionAt(scrollTop())
    },

    /** 书、双页：翻一页。到头了发 pageEdge，换不换章由 App 定；held = 按住不放，到头就停 */
    turnPage: function (up, held) {
      turnPage(up, held)
    },

    /** 手机读书：跟着手指拖、松手，点的地方归不归网页管 */
    dragPage: function (dx) {
      dragPage(dx)
    },
    releaseDrag: function (turn) {
      releaseDrag(turn)
    },
    tapsControl: function (x, y) {
      return tapsControl(x, y)
    },

    scrollPage: function (dir) {
      userTookOver()
      endRestore()
      var smooth = document.documentElement.getAttribute('data-reduce-motion') !== 'on'
      window.scrollBy({ top: (dir === 'up' ? -1 : 1) * Math.round(window.innerHeight * 0.82), behavior: smooth ? 'smooth' : 'auto' })
    },

    setPrintMode: function (on) {
      if (on) endRestore()
      document.documentElement.classList.toggle('verso-print', !!on)
      if (mermaidItems.length) return renderMermaidItems(articleGen)
    },

    /**
     * N1-02：按摘录锚点画高亮（loadArticle 之后、摘录变更之后由 Swift 调用；重复调用先清掉旧的）。
     * items: [{ excerptId, color, hasNote, note（书：放在旁边的想法）, quoteText, prefixText, suffixText, startBlockId, startOffset, endBlockId, endOffset }]
     * 返回未能定位的 excerptId 列表
     */
    setHighlights: function (items) {
      return setHighlights(items)
    },

    /** 滚到某条摘录（居中）并短暂脉冲提示；只有段落锚点时滚到该段。找不到返回 false */
    scrollToHighlight: function (excerptId) {
      return scrollToHighlight(excerptId)
    },

    /** 在正文里查找，返回 { at: 第几处（从 1 起，0 = 没有）, total }；text 为空 = 收起。正文变了会重新找，结果发 find 消息 */
    find: function (text, words, jump) {
      return startFind(text, words, jump)
    },
    findStep: function (delta) {
      return stepFind(delta)
    },

    /** 书：滚到章内的一处（BookTocEntry.anchor / BookLinkTarget.anchor）。是程序滚动，不算读到这儿。找不到返回 false */
    scrollToAnchor: function (anchor) {
      var target = null
      var all = root.querySelectorAll('[data-verso-anchor]')
      for (var i = 0; i < all.length && !target; i++) if (all[i].getAttribute('data-verso-anchor') === anchor) target = all[i]
      if (!target) return false
      endRestore()
      if (pg) {
        // 长段跨几页时去它自己那一页
        var own = target.closest('[data-block-id]')
        peek(displayed(target) || !own ? target : representative(own.getAttribute('data-block-id')) || target)
        return true
      }
      // 只看译文时原文藏着：改看它所在的那一段
      var block = target.closest('[data-block-id]')
      var rep = (block && representative(block.getAttribute('data-block-id'))) || target
      var y = Math.max(0, Math.round(rep.getBoundingClientRect().top + scrollTop() - viewTop() - 24))
      window.scrollTo(0, y)
      ignorePositionAt(scrollTop())
      return true
    },

    /** 保存摘录后清掉选区（Swift 已自行收起浮层，不再发 selectionCleared） */
    selectedText: selectedText,
    clearSelection: function () {
      clearTimeout(selTimer)
      selTimer = 0
      clearSelScroll()
      selReported = false
      var sel = window.getSelection ? window.getSelection() : null
      if (sel) sel.removeAllRanges()
    },

    /** 调试 / 测试用：当前选区会上报的负载（不防抖、不发消息） */
    selectionPayload: function () {
      return selectionPayload()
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

  var IMAGE_PROXY_PREFIX = 'verso-reader://app/image-proxy?url='

  /** 正文图片加载失败（如 CDN 拒绝空 Referer 返回 403）时，回退到本地 scheme 代理，复用原生 403 补 Referer 重试 */
  function onImageError(e) {
    var img = e.target
    if (!img || img.tagName !== 'IMG') return
    if (proxiedImages.has(img)) return
    var origSrc = img.currentSrc || img.getAttribute('src') || ''
    if (!/^https?:\/\//i.test(origSrc)) return
    proxiedImages.set(img, { src: origSrc, srcset: img.getAttribute('srcset') })
    img.removeAttribute('srcset')
    var pic = img.parentElement
    if (pic && pic.tagName === 'PICTURE') {
      var sources = pic.querySelectorAll('source[srcset]')
      for (var i = 0; i < sources.length; i++) sources[i].removeAttribute('srcset')
    }
    img.setAttribute('src', IMAGE_PROXY_PREFIX + encodeURIComponent(origSrc))
  }

  document.addEventListener('DOMContentLoaded', function () {
    page = document.getElementById('verso-page')
    root = document.getElementById('verso-article')
    header = document.getElementById('verso-header')
    if (root) root.addEventListener('error', onImageError, true)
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
        if (pg) return e.target === page ? followReveal() : undefined
        var target = e.target && e.target.classList ? e.target : document.documentElement
        if (target && target.classList) {
          target.classList.add('verso-scrolling')
          clearTimeout(scrollTimers.get(target))
          scrollTimers.set(target, setTimeout(function () { target.classList.remove('verso-scrolling') }, 800))
        }
        flashScrollbar()
        onScrollForSelection()
        followScroll()
        schedulePosition()
        if (!scrollRaf) {
          var raf = window.requestAnimationFrame || function (fn) { return setTimeout(fn, 16) }
          scrollRaf = raf(function () {
            scrollRaf = 0
            reportScrollProgress(false)
            updateTocActive(false)
            dropNoteOffscreen()
          })
        }
      },
      true
    )
    document.addEventListener('selectionchange', onSelectionChange)
    post({ type: 'ready' })
  })
})()
