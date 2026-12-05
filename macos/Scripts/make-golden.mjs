// 用 TS 版原始代码（Node 直接跑 .ts，不经过打包）生成基准文件，Swift 测试逐字节比对（契约 §8.1）。
//   make golden                         → 写 macos/Tests/Golden/ 下全部基准（提交进仓库）；S1 部分见 make-golden-s1.mjs
//   node Scripts/make-golden.mjs --db <rss.db> --out <file>
//                                       → 只读打开真实库副本，对每篇文章正文切段，写一个本地基准文件（不提交）
import { readFile, readdir, writeFile, mkdir, rm } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import path from 'node:path'
import { parseHTML } from 'linkedom'
import { Readability } from '@mozilla/readability'
import { goldenS1 } from './make-golden-s1.mjs'

// src/ 下的 TS 要在注册钩子之后才能 import（静态 import 会先于钩子解析）
await import('./ts-hooks.mjs')
const { restoreTranslation, segment } = await import('../../src/main/services/translation/segmenter.ts')
const { buildMessages, buildTitleMessages } = await import('../../src/main/services/translation/prompt.ts')
const { chat } = await import('../../src/main/services/translation/deepseek.ts')

const here = path.dirname(fileURLToPath(import.meta.url))
const repo = path.resolve(here, '../..')
const goldenDir = path.resolve(here, '../Tests/Golden')

// 与 src/main/services/feeds/fulltext.ts 相同（那个文件依赖 @shared 别名，不能直接 import）
function ensureHtmlDocument(rawHtml) {
  const lower = rawHtml.slice(0, 512).toLowerCase()
  if (lower.includes('<html') && lower.includes('<body')) return rawHtml
  return `<!doctype html><html><head><meta charset="utf-8"></head><body>${rawHtml}</body></html>`
}

function readabilityTS(html) {
  const { document } = parseHTML(ensureHtmlDocument(html))
  const parsed = new Readability(document).parse()
  if (!parsed?.content) return null
  return { title: parsed.title ?? null, contentHtml: parsed.content }
}

// segmenter.test.ts 里的内联用例（逐字复制）
const INLINE_SEGMENT = {
  'inline-01-heading-paragraphs': '<h2>Intro here</h2><p>First paragraph text.</p><p>Second paragraph text.</p>',
  'inline-02-blockquote-p': '<blockquote><p>Quoted one.</p><p>Quoted two.</p></blockquote>',
  'inline-03-nested-list': '<ul><li>Parent item text<ul><li>Child item one</li><li>Child item two</li></ul></li></ul>',
  'inline-04-div-br': '<div>First paragraph of an old blog.<br>Same paragraph.<br><br>Second paragraph here.</div>',
  'inline-04-div-single': '<div>A div without double breaks is one block.</div>',
  'inline-04b-macrumors': [
    'Lead paragraph about a new project.\n<br/>\n\n<br/>\n<img src="a.jpg" />\n<br/>\n',
    'Second paragraph with a <a href="https://x.com/a">link</a> inside.<br/>\n\n<br/>\n',
    '<div class="center-wrap"><blockquote class="twitter-tweet"><a href="https://twitter.com/x"></a></blockquote></div>\n<br/>\n\n<br/>\n',
    'Third paragraph after the embed.<br/>\n'
  ].join(''),
  'inline-05-code': '<p>Call <code>rotate()</code> first.</p><pre><code>q = rotate(q)\n</code></pre>',
  'inline-06-cjk': '<p>这一段主要是中文内容，只夹了一个 API 词。</p><p>This one is English.</p>',
  'inline-07-skips': '<p><img src="a.png"></p><p>2026</p><p>Ok.</p><p>A real sentence here.</p>',
  'inline-08-bare-text': 'Just some plain text in a feed.<script>alert(1)</script>',
  'inline-09-inline-format': '<p>See <a href="https://x.com/a" class="c">this <b>bold</b> link</a> and <span style="x">plain</span> <i>it</i>.</p>',
  'inline-10-hash-a': '<p>Same text here.</p>',
  'inline-10-hash-b': '<div><p>Same text here.</p></div>',
  'inline-11-structure':
    '<h2>T</h2><p>A <a href="https://x.com">b</a></p><ul><li>Lead text<ul><li>Child</li></ul></li></ul><pre><code>x</code></pre>' +
    'Loose text one.<br><br>Loose <b>two</b>.<div><p>In div</p></div>',
  'inline-12-empty': '',
  'inline-13-whitespace-only': '  \n\t ',
  'inline-14-entities': '<p>Tom &amp; Jerry &lt;3 &quot;quotes&quot; &#169; &nbsp;nbsp&nbsp; &hellip;</p>',
  'inline-15-lone-surrogate-free-emoji': '<p>Family 👨‍👩‍👧 and flags 🇨🇳🇺🇸 in text.</p>',
  // segmenter.test.ts 的「shouldSkip 规则」：过短、纯网址、纯时间跳过，普通句子不跳过（S3-23）
  'inline-16-skip-rules': '<p>abc</p><p>https://example.com/x</p><p>12:30 — 14:00</p><p>Hello world</p>'
}

const BLOCK = { source: 'See <a data-i="0">this <strong>bold</strong> link</a>.', links: ['https://x.com/a'] }
const RESTORE = {
  'ok-links': ['看看<a data-i="0">这个<strong>加粗</strong>链接</a>。', BLOCK],
  'missing-tag': ['看看这个<strong>加粗</strong>链接。', BLOCK],
  'bad-tag': ['<img src=x onerror=alert(1)>看<a data-i="0">这个<strong>加粗</strong>链接</a> &lt;b&gt;', BLOCK],
  'non-http-link': ['点<a data-i="0">这里</a>', { source: 'Click <a data-i="0">here</a>', links: ['javascript:alert(1)'] }],
  'extra-tag': ['看看<a data-i="0">这个<strong>加粗</strong>链接</a>和<em>多余</em>。', BLOCK],
  'swapped-links': [
    '先<a data-i="1">第二</a>后<a data-i="0">第一</a>',
    { source: '<a data-i="0">first</a> then <a data-i="1">second</a>', links: ['https://a.example/1', 'https://b.example/2'] }
  ],
  'missing-link-index': ['<a data-i="5">越界</a>', { source: '<a data-i="0">x</a>', links: ['https://a.example/'] }],
  'attrs-stripped': ['<strong class="x" style="color:red">加粗</strong>', { source: '<strong>bold</strong>', links: [] }],
  'whitespace': ['  多余   空白\n换行  ', { source: 'extra space', links: [] }],
  'entities': ['A &amp; B &lt;tag&gt; “引号”', { source: 'A &amp; B', links: [] }],
  'code-sup-sub': ['调用<code>f()</code>，x<sub>i</sub>，e=mc<sup>2</sup>', { source: 'Call <code>f()</code>, x<sub>i</sub>, e=mc<sup>2</sup>', links: [] }]
}

const json = (v) => JSON.stringify(v, null, 2) + '\n'

async function writeGolden() {
  for (const d of ['segment', 'restore', 'readability', 'prompts']) {
    await rm(path.join(goldenDir, d), { recursive: true, force: true })
    await mkdir(path.join(goldenDir, d), { recursive: true })
  }
  const articles = path.resolve(here, '../Tests/Fixtures/articles')
  const segInputs = { ...INLINE_SEGMENT }
  for (const f of (await readdir(articles)).filter((f) => f.endsWith('.html')).sort()) {
    segInputs[`article-${f.replace(/\.html$/, '')}`] = await readFile(path.join(articles, f), 'utf8')
  }
  for (const [name, input] of Object.entries(segInputs)) {
    await writeFile(path.join(goldenDir, 'segment', `${name}.json`), json({ input, output: segment(input) }))
  }
  for (const [name, [translated, block]] of Object.entries(RESTORE)) {
    const input = { translated, source: block.source, links: block.links }
    await writeFile(path.join(goldenDir, 'restore', `${name}.json`), json({ input, output: restoreTranslation(translated, block) }))
  }
  for (const f of ['sample-article.html', 'sample-paywall.html']) {
    const html = await readFile(path.join(repo, 'tests/fixtures/feeds', f), 'utf8')
    const input = { html, url: 'https://example.com/post' }
    await writeFile(path.join(goldenDir, 'readability', f.replace(/\.html$/, '.json')), json({ input, output: readabilityTS(html) }))
  }
  // 提示词：S0 先放一个覆盖转义规则的样例，S3 补齐全部批次（契约 §8.1 prompts/*.json）
  const items = [{ id: 'b0', text: 'See <a data-i="0">this</a> "quote" \\ back\nslash\ttab \u0001 / 中文 👋' }, { id: 'b1', text: 'Second' }]
  await writeFile(
    path.join(goldenDir, 'prompts', 's0-probe.json'),
    json({
      fluent: buildMessages('fluent', 'A "Title" / 标题', 'Prev text', items),
      literal: buildMessages('literal', 'T', null, items),
      titles: buildTitleMessages('fluent', items)
    })
  )
  // S3-04：用 TS 原版 chat() + 假 fetch 捕获完整请求 body，供 PromptGoldenTests 逐字节比对
  const captureBody = async (req) => {
    let captured = null
    const fakeFetch = async (_url, init) => {
      captured = init.body
      return new Response(
        JSON.stringify({ choices: [{ message: { content: '{"translations":[]}' } }], usage: { prompt_tokens: 0, completion_tokens: 0 } }),
        { status: 200, headers: { 'Content-Type': 'application/json' } }
      )
    }
    await chat(fakeFetch, { ...req, apiKey: 'sk-golden-dummy' })
    return captured
  }
  const bodySpecs = [
    {
      name: 'body-fluent',
      input: {
        kind: 'body',
        style: 'fluent',
        title: 'Understanding RoPE in Transformers',
        prevContext: 'Earlier we introduced positional encodings.',
        items: [
          { id: 't', text: 'Understanding RoPE in Transformers' },
          { id: 'b0', text: 'See <a data-i="0">this <strong>important</strong> paper</a> and call <code>rotate()</code>.' }
        ]
      },
      request: { baseUrl: 'https://api.deepseek.com', model: 'deepseek-flash', json: true, stream: true, maxTokens: null }
    },
    {
      name: 'body-literal',
      input: {
        kind: 'body',
        style: 'literal',
        title: 'Rotary Position Embedding',
        prevContext: null,
        items: [{ id: 'b0', text: 'Rotary Position Embedding (RoPE) encodes relative positions.' }]
      },
      request: { baseUrl: 'https://api.deepseek.com', model: 'deepseek-flash', json: true, stream: true, maxTokens: null }
    },
    {
      name: 'titles-fluent',
      input: {
        kind: 'titles',
        style: 'fluent',
        title: null,
        prevContext: null,
        items: [
          { id: '101', text: 'A Practical Guide to Swift Concurrency' },
          { id: '102', text: 'Why SQLite Scales Better Than You Think' }
        ]
      },
      request: { baseUrl: 'https://api.deepseek.com', model: 'deepseek-flash', json: true, stream: false, maxTokens: null }
    },
    {
      name: 'titles-literal',
      input: {
        kind: 'titles',
        style: 'literal',
        title: null,
        prevContext: null,
        items: [{ id: '201', text: 'Zero-Copy Parsing in Modern Compilers' }]
      },
      request: { baseUrl: 'https://api.deepseek.com', model: 'deepseek-chat', json: true, stream: false, maxTokens: null }
    },
    {
      name: 'test-connection',
      input: { kind: 'ping', style: null, title: null, prevContext: null, items: [] },
      request: { baseUrl: 'https://api.deepseek.com', model: 'deepseek-flash', json: false, stream: false, maxTokens: 1 }
    },
    {
      name: 'escapes',
      input: {
        kind: 'body',
        style: 'fluent',
        title: 'Quote "A" \\ Slash / 中文 👋',
        prevContext: 'Line1\nTab\tCtrl\u0001LS\u2028End',
        items: [{ id: 'b0', text: 'Text with "quotes", \\backslash, \nnewline, \ttab, \u0001ctrl, /slash, 中文, emoji 👋, and \u2028sep.' }]
      },
      request: { baseUrl: 'https://openrouter.ai/api/v1', model: 'deepseek/deepseek-chat', json: true, stream: true, maxTokens: null }
    }
  ]
  const bodies = []
  for (const spec of bodySpecs) {
    let messages
    if (spec.input.kind === 'body') {
      messages = buildMessages(spec.input.style, spec.input.title, spec.input.prevContext, spec.input.items)
    } else if (spec.input.kind === 'titles') {
      messages = buildTitleMessages(spec.input.style, spec.input.items)
    } else {
      messages = [{ role: 'user', content: 'ping' }]
    }
    const reqForChat = {
      baseUrl: spec.request.baseUrl,
      model: spec.request.model,
      messages,
      ...(spec.request.json ? { json: true } : {}),
      ...(spec.request.stream ? { stream: true } : {}),
      ...(spec.request.maxTokens != null ? { maxTokens: spec.request.maxTokens } : {})
    }
    const body = await captureBody(reqForChat)
    bodies.push({
      name: spec.name,
      input: spec.input,
      request: { ...spec.request, messages },
      body
    })
  }
  await writeFile(path.join(goldenDir, 'prompts', 'bodies.json'), json(bodies))
  console.log(`segment ${Object.keys(segInputs).length} 个，restore ${Object.keys(RESTORE).length} 个，readability 2 个，prompts/bodies ${bodies.length} 个 → ${path.relative(process.cwd(), goldenDir)}`)
  await goldenS1(goldenDir)
}

async function writeDbGolden(dbPath, outPath) {
  const { DatabaseSync } = await import('node:sqlite')
  const db = new DatabaseSync(dbPath, { readOnly: true })
  const rows = db
    .prepare(`SELECT a.id, COALESCE(b.content_html, a.content_html, '') AS html FROM articles a LEFT JOIN article_bodies b ON b.article_id = a.id ORDER BY a.id`)
    .all()
  const out = rows.map((r) => ({ id: r.id, ...segment(r.html) }))
  await writeFile(outPath, JSON.stringify(out))
  console.log(`${out.length} 篇文章，${out.reduce((n, a) => n + a.blocks.length, 0)} 个段落 → ${outPath}`)
}

const args = process.argv.slice(2)
const dbIdx = args.indexOf('--db')
const rIdx = args.indexOf('--readability')
if (rIdx >= 0) {
  // 对一个本地网页文件跑 TS 版 Readability，输出 JSON（用于和 verso-tool readability-file 对比）
  process.stdout.write(JSON.stringify(readabilityTS(await readFile(args[rIdx + 1], 'utf8'))))
} else if (dbIdx >= 0) await writeDbGolden(args[dbIdx + 1], args[args.indexOf('--out') + 1])
else await writeGolden()
