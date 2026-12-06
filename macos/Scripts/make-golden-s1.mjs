// S1 的基准（契约 §8.1）：订阅源解析、入库 HTML 处理、网址、日期、OPML、游标、表结构、全文抽取、last_error JSON。
// 全部用 TS 版原始代码（src/）在 Node 里跑出来，Swift 测试逐字段比对。时区固定为 Asia/Shanghai（没有时区的日期按本地时间解析）。
import { readFile, readdir, writeFile, mkdir, rm, mkdtemp } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { tmpdir } from 'node:os'
import path from 'node:path'

process.env.TZ = 'Asia/Shanghai'

const here = path.dirname(fileURLToPath(import.meta.url))
const repo = path.resolve(here, '../..')
const src = (p) => import(path.join(repo, 'src', p))
const json = (v) => JSON.stringify(v, null, 2) + '\n'

/** 解析时用的固定「现在」（没有日期的条目用它） */
export const NOW = 1795000000000

/** 每个订阅源样本的抓取地址和 Content-Type（与 parse-and-refresh.test.ts 一致，新增的样本自拟） */
const FEEDS = {
  'sample-rss.xml': ['https://tech.example.com/rss.xml', 'application/rss+xml'],
  'sample-atom.xml': ['https://atom.example.com/atom.xml', 'application/atom+xml'],
  'sample-jsonfeed.json': ['https://json.example.com/feed.json', 'application/feed+json'],
  'sample-podcast.xml': ['https://pod.example.com/podcast.xml', 'application/rss+xml'],
  'rss1-rdf.xml': ['https://rdf.example.com/index.rdf', 'application/rdf+xml'],
  'edge-rss.xml': ['https://edge.example.com/feed', 'text/xml; charset=iso-8859-1'],
  'edge-atom.xml': ['https://edge-atom.example.com/feed.atom', null],
  'edge-jsonfeed.json': ['https://edge-json.example.com/feed.json', 'application/json'],
  'image-priority.xml': ['https://img.example.com/rss.xml', 'application/rss+xml'],
  'tracking-filter.xml': ['https://track.example.com/rss.xml', 'application/rss+xml'],
  'mixed-podcast.xml': ['https://mix.example.com/rss.xml', 'application/rss+xml'],
  'long-snippet.xml': ['https://snip.example.com/rss.xml', null],
  'podcast-120.xml': ['https://p.test/rss', 'application/rss+xml']
}

/** 同一份样本的变体：knownGuids 跳过、播客截断 */
const VARIANTS = [
  ['sample-rss.xml', 'known-guids', { knownGuids: ['rss-guid-1', 'https://tech.example.com/posts/second-post'] }],
  ['podcast-120.xml', 'keep-50', { maxPodcastItems: 50 }],
  ['sample-podcast.xml', 'keep-2', { maxPodcastItems: 2 }]
]

/** 解析失败的用例：[名字, body, contentType] */
const PARSE_ERRORS = [
  ['empty', '   \n  ', null],
  ['html-page', '<!DOCTYPE html><html><head><title>x</title></head><body>hi</body></html>', 'text/html'],
  ['broken-xml', '<rss version="2.0"><channel><title>x</title><item></channel></rss>', null],
  ['unknown-root', '<?xml version="1.0"?><foo><bar/></foo>', null],
  ['rss-version-1', '<rss version="1.0"><channel><title>x</title></channel></rss>', null],
  ['bad-json', '{"version": "https://jsonfeed.org/version/1.1", "items": [', 'application/json'],
  ['json-not-feed', '{"hello": "world"}', null],
  ['atom-bad-date', '<feed xmlns="http://www.w3.org/2005/Atom"><title>t</title><entry><title>e</title><id>1</id><published>not a date</published></entry></feed>', null],
  ['atom-link-without-attrs', '<feed xmlns="http://www.w3.org/2005/Atom"><title>t</title><link>https://x.example.com/</link></feed>', null],
  ['undefined-entity', '<rss version="2.0"><channel><title>A&nbsp;B</title></channel></rss>', null]
]

/** 入库 HTML 处理的额外用例：[名字, rawHtml, baseUrl, snippetFallback, needImage] */
const HTML_CASES = [
  ['relative-urls', '<p><a href="../a">a</a> <img src="img/b.png"> <video poster="/p.jpg" src="v.mp4"></video><a href="mailto:x@y.z">m</a><a href="#t">t</a><a href="javascript:void(0)">j</a></p>', 'https://blog.example.com/posts/x/', null, true],
  ['srcset-commas', '<img src="a.jpg" srcset="https://substackcdn.com/image/fetch/$s_!x!,w_424,c_limit/a.jpg 424w, /b.jpg 2x, c.jpg">', 'https://s.example.com/p/1', null, true],
  ['no-base', '<p><img src="/rel.png"> body</p>', null, null, true],
  ['invalid-base', '<p><img src="/rel.png"> body</p>', 'not a url', null, true],
  ['empty-with-fallback', '', 'https://x.example.com/', '<b>Fallback</b> &amp; summary text', true],
  ['empty-no-fallback', '', 'https://x.example.com/', null, true],
  ['entities', '<p>Tom &amp; Jerry &lt;3 &quot;q&quot; &#169; &nbsp;nbsp&nbsp; &hellip; it\'s</p>', 'https://x.example.com/', null, false],
  ['cjk-count', '<p>中文混排 English words here，还有标点。</p><p>第二段 second</p>', 'https://x.example.com/', null, false],
  ['tiny-images', '<img src="/t1.png" width="1" height="1"><img src="/t2.png" style="width:0px;height:0px"><img src="/a.gif"><img src="data:image/png;base64,AA"><img src="/real.jpg">', 'https://x.example.com/', null, true],
  ['need-image-false', '<img src="/real.jpg"><p>t</p>', 'https://x.example.com/', null, false],
  ['emoji-200', `<p>${'x'.repeat(198)}😀😀 tail</p>`, 'https://x.example.com/', null, false],
  ['whitespace-collapse', '<p>  a \n\n b\t c  </p>\n<div> d </div>', 'https://x.example.com/', null, false],
  ['script-style', '<p>keep</p><script>var x = "<b>"</script><style>p{}</style>', 'https://x.example.com/', null, false],
  ['unclosed', '<p>one<p>two<ul><li>three<li>four</ul><table><tr><td>cell</td></tr></table>', 'https://x.example.com/', null, false],
  ['attributes', '<p class="a" data-x=\'1"2\' hidden>attr</p><input disabled value="v"><br/><hr>', 'https://x.example.com/', null, false],
  ['unicode-url', '<a href="/路径/ü?q=a b">u</a><img src="https://例子.测试/图.png">', 'https://x.example.com/dir/', null, true]
]

const PLAIN_TO_HTML = ['', 'one line', 'a\nb', 'p1\n\np2\n\n\n\np3', '  spaced  \n\n  ', '<tag> & "q" \'s', 'x\r\n\r\ny']

const URL_CASES = [
  ['https://example.com'], ['HTTP://Example.COM:443/a/../b c?q=ä#x'], ['https://example.com:443/'], ['http://example.com:80'],
  ['../img.png', 'https://ex.com/a/b/c'], ['//cdn.x.com/a', 'http://y.com/'], ['?q=1', 'https://a.com/p/x?y#z'], ['#f', 'https://a.com/p'],
  ['', 'https://a.com/p?q#h'], ['/abs/./x/../y', 'https://a.com/p/q'], ['javascript:alert(1)'], ['mailto:a@b.c'], ['data:text/plain,hi'],
  ['https://bücher.de/über'], ['http://0x7f.1/'], ['http://192.168.0.257/'], ['http://[::1]:8080/'], ['http://[2001:db8:0:0:0:0:2:1]/'],
  ['foo'], ['foo', 'https://a.com/b/'], ['https://a.com/p?x y\'z'], ['http://a b.com/'], ['https://user:pa ss@a.com/'],
  ['  https://a.com/\t\nx  '], ['https:\\\\a.com\\b\\c'], ['https://a.com/%2e%2E/b'], ['https://a.com/a%zz'], ['https://a.com:65536/'],
  ['https://a.com:0080/'], ['file:///Users/x/a b.txt'], ['urn:uuid:atom-entry-1'], ['tag:edge,2026:1'], ['https://a.com/p?q=1 2#frag ment'],
  ['https://EXAMPLE.com./'], ['https://a.com/😀?😀#😀'], ['relative/path.html', 'https://edge.example.com/feed'],
  ['/2026/11/second?ref=rss&x=1', 'https://rdf.example.com/'], ['https://edge.example.com/a b/ü?q=1 2#frag'],
  ['http://Edge.Example.COM:80/blog/../'], ['https://例子.测试/图.png'], ['/路径/ü?q=a b', 'https://x.example.com/dir/'],
  ['https://a.com/a/b', 'not a url'], ['wss://h.com:443/x'], ['ftp://h.com:21/x'], ['HTTPS://A.COM/%7Efoo'], ['https://a.com/?%41'],
  ['https://a..com/'], ['https://-a.com/'], ['https://a_b.com/'], ['https://a.com/<>"`{}|^'], ['http://1.2.3/'], ['http://4294967295/'],
  ['http://4294967296/'], ['https://a.com#'], ['https://a.com?'], ['https://a.com/?#'], ['sc://ñ.com/x'], ['https://xn--bcher-kva.de/']
]

const NORMALIZE_CASES = ['example.com', '  https://Example.com/feed  ', 'http://localhost:8080/rss', 'ftp://x.com/', 'nodot', '', '   ', 'https://', 'example.com/rss?x=1#h', 'HTTPS://[::1]/', 'mailto:x@y.z', 'https://例子.测试/rss']

const DATE_CASES = [
  'Mon, 23 Nov 2026 10:00:00 GMT', 'Mon, 23 Nov 2026 10:00:00 +0800', 'Mon, 23 Nov 2026 10:00 EST', '23 Nov 2026 10:00:00 PDT',
  '2026-11-24T12:00:00Z', '2026-11-24T12:00:00', '2026-11-24', '2026-11-24 12:00:00', '2026-11-24T12:00:00.123+05:30',
  'Tue, 1 Dec 2026 9:05:03 -0000', 'Wed, 02 Dec 2026 16:00:00 UT', 'November 23, 2026', '2026/11/23 10:00', 'Mon, 23 Nov 2026 10:00:00 Z',
  'garbage', 'Thu, 31 Feb 2026 10:00:00 GMT', '2026-02-31', 'Sat, 21 Nov 26 08:00:00 GMT', '1 Jan 2026', '2026-11-24T12:00:00.1234567Z',
  'Mon, 23 Nov 2026 10:00:00 CEST', 'Tue, 24 Nov 2026 9:05 EST', '2026-11-20T08:30:00+09:00', '2026-11-19', '2026-11-22T10:00:00',
  'yesterday-ish', 'not a date', '2026-11-20T10:00:00-05:00', 'Mon, 23 Nov 2026 10:00:00 +0000', 'Fri, 4 Dec 2026 12:00:00 PST',
  '2026-11-24T12:00Z', '2026-11', '2026', '+002026-11-24T00:00:00Z', 'Mon Nov 23 2026 10:00:00 GMT+0800 (China Standard Time)',
  '11/23/2026', 'Nov 23 2026 10:00 PM', '2026-11-24T24:00:00Z', '2026-11-24T25:00:00Z', 'Tue, 24 Nov 2026 10:00:00 +08:00',
  'Sun, 6 Dec 2026 00:00:00 -0500', ' Mon, 23 Nov 2026 10:00:00 GMT ', '23 November 2026', 'Mon, 23 Nov 2026', '2026-11-24T12:00:00.5Z',
  'Thu, 01 Jan 1970 00:00:00 GMT', 'Wed, 31 Dec 1969 23:59:59 GMT', '1999-12-31T23:59:59.999Z', 'Mon, 23 Nov 99 10:00:00 GMT', 'Mon, 23 Nov 49 10:00:00 GMT'
]
const UTC_STRING_MS = [0, 1764000000000, 1795000000000, -1, 1767196800000, 253402300799999]

const DURATION_CASES = ['3930', '1:05:30', '42:15', '360', '61.6', ' 7 ', '', '1:', ':5', '1:2:3:4', 'abc', '-5', '1e2', '0x10', '01:02', '1.5:30', null]

const CURSOR_CASES = [[1733400000000, 42], [0, 1], [1795000000000, 999999], [-1, 5], [1, 9007199254740991]]

const LAST_ERRORS = [
  ['FEED_NOT_FOUND', '无法访问该订阅源（HTTP 404），请检查地址。', '404 https://bad.example.com/nope.xml'],
  ['NETWORK', '网络连接失败，请检查网络或代理设置。', 'TypeError: fetch failed: ECONNRESET'],
  ['FEED_PARSE', '无法解析该订阅源的 XML 格式。', 'Unexpected close tag\nLine: 0\nColumn: 66\nChar: >'],
  ['TIMEOUT', '请求超时，请检查网络或代理后重试。', undefined],
  ['INTERNAL', '出了点问题，请重试。', 'Error: "quoted" \\ back \t tab \u0001 ctl   ls 😀']
]

export async function goldenS1(goldenDir) {
  const { parseFeedContent, parseDurationSeconds } = await src('main/services/feeds/parser.ts')
  const { processArticleHtml, htmlToPlainText, plainTextToHtml } = await src('main/services/feeds/html.ts')
  const { normalizeHttpUrl, resolveAbsoluteUrl } = await src('main/services/feeds/http.ts')
  const { extractHtmlLinks } = await src('main/services/feeds/discover.ts')
  const { extractArticleFullText, coverAfterFullText } = await src('main/services/feeds/fulltext.ts')
  const { parseOpmlXml, serializeOpmlXml } = await src('main/services/feeds/opml.ts')
  const { openDb } = await src('main/db/client.ts')
  const { VersoFailure, toVersoError } = await src('shared/errors.ts')

  const dirs = ['parser', 'html', 'url', 'date', 'opml', 'schema', 'fulltext', 'misc']
  for (const d of dirs) {
    await rm(path.join(goldenDir, d), { recursive: true, force: true })
    await mkdir(path.join(goldenDir, d), { recursive: true })
  }
  const write = (rel, v) => writeFile(path.join(goldenDir, rel), typeof v === 'string' ? v : json(v))
  const errOf = (e) => ({ code: e.code ?? 'INTERNAL', message: e.message })

  // ---- 订阅源解析（S1-06 / S1-07）
  const fixtureFile = async (name) => {
    for (const dir of [path.join(repo, 'tests/fixtures/feeds'), path.join(here, '../Tests/Fixtures/feeds')]) {
      try { return await readFile(path.join(dir, name), 'utf8') } catch {}
    }
    throw new Error(`找不到样本 ${name}`)
  }
  const parseCase = async (name, file, body, feedUrl, contentType, options) => {
    const input = { file, feedUrl, contentType, now: NOW, options }
    const opts = options ? { ...options, knownGuids: options.knownGuids ? new Set(options.knownGuids) : undefined } : undefined
    try {
      await write(`parser/${name}.json`, { input, body: file ? undefined : body, output: await parseFeedContent(body, feedUrl, contentType, NOW, opts) })
    } catch (e) {
      await write(`parser/${name}.json`, { input, body: file ? undefined : body, error: errOf(e) })
    }
  }
  for (const [file, [feedUrl, ct]] of Object.entries(FEEDS)) {
    await parseCase(file.replace(/\.\w+$/, ''), file, await fixtureFile(file), feedUrl, ct, null)
  }
  for (const [file, tag, options] of VARIANTS) {
    const [feedUrl, ct] = FEEDS[file]
    await parseCase(`${file.replace(/\.\w+$/, '')}--${tag}`, file, await fixtureFile(file), feedUrl, ct, options)
  }
  for (const [name, body, ct] of PARSE_ERRORS) await parseCase(`error-${name}`, null, body, 'https://err.example.com/feed', ct, null)
  await write('parser/duration.json', DURATION_CASES.map((s) => ({ input: s, output: parseDurationSeconds(s) })))

  // ---- 入库 HTML 处理（S1-08）
  const htmlCases = HTML_CASES.map(([name, rawHtml, baseUrl, snippetFallback, needImage]) => ({ name, rawHtml, baseUrl, snippetFallback, needImage }))
  const articles = path.join(here, '../Tests/Fixtures/articles')
  for (const f of (await readdir(articles)).filter((f) => f.endsWith('.html')).sort()) {
    htmlCases.push({ name: `article-${f.replace(/\.html$/, '')}`, rawHtml: await readFile(path.join(articles, f), 'utf8'), baseUrl: 'https://blog.example.com/posts/x/', snippetFallback: null, needImage: true })
  }
  for (const c of htmlCases) {
    await write(`html/${c.name}.json`, { input: { rawHtml: c.rawHtml, baseUrl: c.baseUrl, snippetFallback: c.snippetFallback, needImage: c.needImage }, output: processArticleHtml(c.rawHtml, c.baseUrl, { snippetFallback: c.snippetFallback, needImage: c.needImage }) })
  }
  await write('html/_plain-text-to-html.json', PLAIN_TO_HTML.map((s) => ({ input: s, output: plainTextToHtml(s) })))
  await write('html/_html-to-plain-text.json', htmlCases.map((c) => ({ input: c.rawHtml, output: htmlToPlainText(c.rawHtml) })))
  const site = await readFile(path.join(repo, 'tests/fixtures/feeds/sample-site.html'), 'utf8')
  await write('html/_extract-html-links.json', [
    [site, 'https://site.example.com/'],
    ['<html><head><link rel=icon href=/favicon.png></head></html>', 'https://a.test/'],
    ['<link rel="Alternate  feed" type="application/RSS+XML; charset=utf-8" href="/a.xml"><link rel="alternate" type="application/rss+xml" href="/a.xml"><link rel="shortcut icon" href="//cdn/x.ico"><link rel="alternate" type="text/html" href="/x"><link rel="alternate" type="application/atom+xml" href="javascript:x">', 'https://b.test/blog/'],
    ['<link rel="icon" href="">', 'https://c.test/']
  ].map(([html, pageUrl]) => ({ input: { html, pageUrl }, output: extractHtmlLinks(html, pageUrl) })))
  await write('html/_cover-after-fulltext.json', [
    ['https://a/old.jpg', '<img src="https://a/old.jpg">', '<p>x</p><img src="https://b/new.jpg">'],
    ['https://a/thumb.jpg', '<p>no img</p>', '<img src="https://b/new.jpg">'],
    [null, '', '<img src="https://b/new.jpg">'],
    ['https://a/old.jpg', '<img src="https://a/old.jpg">', '<p>none</p>'],
    [null, '', '<img src="/relative.jpg"><img src="https://b/abs.jpg">']
  ].map(([oldCover, oldHtml, newHtml]) => ({ input: { oldCover, oldHtml, newHtml }, output: coverAfterFullText(oldCover, oldHtml, newHtml) })))

  // ---- 网址（WHATWG URL；normalizeHttpUrl / resolveAbsoluteUrl）
  const fields = (u) => ({ href: u.href, protocol: u.protocol, username: u.username, password: u.password, host: u.host, hostname: u.hostname, port: u.port, pathname: u.pathname, search: u.search, hash: u.hash, origin: u.origin })
  await write('url/whatwg.json', URL_CASES.map(([input, base]) => {
    let output = null
    try { output = fields(base === undefined ? new URL(input) : new URL(input, base)) } catch {}
    return { input, base: base ?? null, output }
  }))
  await write('url/resolve.json', URL_CASES.map(([input, base]) => ({ input, base: base ?? null, output: resolveAbsoluteUrl(input, base ?? null) })))
  await write('url/normalize.json', NORMALIZE_CASES.map((input) => {
    try { return { input, output: normalizeHttpUrl(input) } } catch (e) { return { input, error: errOf(e) } }
  }))

  // ---- 日期（V8 Date.parse，Asia/Shanghai）
  await write('date/parse.json', DATE_CASES.map((input) => {
    const t = Date.parse(input)
    return { input, output: Number.isNaN(t) ? null : t, iso: Number.isNaN(t) ? null : new Date(t).toISOString() }
  }))
  await write('date/utc-string.json', UTC_STRING_MS.map((ms) => ({ input: ms, output: new Date(ms).toUTCString() })))

  // ---- OPML（S1-18）
  const opmlFolders = [{ id: 1, name: 'Tech & <News>', sort_order: 0 }, { id: 2, name: 'Empty', sort_order: 1 }, { id: 3, name: "Bob's \"Pods\"", sort_order: 2 }]
  const opmlFeeds = [
    { id: 1, folder_id: 1, title: 'A & B', feed_url: 'https://a.example.com/rss?x=1&y=2', site_url: 'https://a.example.com/' },
    { id: 2, folder_id: 3, title: 'Pod <1>', feed_url: 'https://p.example.com/feed', site_url: null },
    { id: 3, folder_id: null, title: '无文件夹', feed_url: 'https://c.example.com/atom.xml', site_url: 'https://c.example.com/' },
    { id: 4, folder_id: 1, title: "It's", feed_url: 'https://d.example.com/feed.json', site_url: null }
  ]
  await write('opml/export.opml', serializeOpmlXml(opmlFolders, opmlFeeds, 1764000000000))
  await write('opml/export-input.json', { folders: opmlFolders, feeds: opmlFeeds, now: 1764000000000 })
  const sampleOpml = await readFile(path.join(repo, 'tests/fixtures/feeds/sample.opml'), 'utf8')
  await write('opml/parse-sample.json', { output: parseOpmlXml(sampleOpml) })
  await write('opml/parse-export.json', { output: parseOpmlXml(serializeOpmlXml(opmlFolders, opmlFeeds, 1764000000000)) })

  // ---- 表结构（S1-01）
  const tmp = await mkdtemp(path.join(tmpdir(), 'verso-golden-'))
  const db = openDb(path.join(tmp, 'new.db'))
  await write('schema/schema.json', {
    userVersion: db.prepare('PRAGMA user_version').get().user_version,
    objects: db.prepare("SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name").all().map((r) => ({ ...r }))
  })
  db.close()
  await rm(tmp, { recursive: true, force: true })

  // ---- 全文抽取（S1-19 的抽取部分）
  const article = await readFile(path.join(repo, 'tests/fixtures/feeds/sample-article.html'), 'utf8')
  const paywall = await readFile(path.join(repo, 'tests/fixtures/feeds/sample-paywall.html'), 'utf8')
  const fullCases = [
    ['article', article, 'https://example.com/posts/1', '<p>short</p>'],
    ['article-redirected', article, 'https://final.example.com/a/b/', ''],
    ['paywall', paywall, 'https://example.com/paywalled', '<p>teaser</p>'],
    ['longer-existing', article, 'https://example.com/posts/1', `<p>${'word '.repeat(2000)}</p>`]
  ]
  for (const [name, html, finalUrl, existing] of fullCases) {
    const deps = { fetch: async () => { const r = new Response(html, { status: 200 }); Object.defineProperty(r, 'url', { value: finalUrl }); return r }, now: () => NOW }
    let result
    try { result = { output: await extractArticleFullText(deps, 'https://example.com/original', existing) } } catch (e) { result = { error: { ...errOf(e), detail: e.detail ?? null } } }
    await write(`fulltext/${name}.json`, { input: { html, finalUrl, existingHtml: existing }, ...result })
  }

  // ---- 其他：游标、last_error JSON
  await write('misc/cursor.json', CURSOR_CASES.map(([p, i]) => ({ input: { p, i }, output: Buffer.from(JSON.stringify({ p, i }), 'utf-8').toString('base64url') })))
  await write('misc/last-error.json', LAST_ERRORS.map(([code, message, detail]) => ({ input: { code, message, detail: detail ?? null }, output: JSON.stringify(toVersoError(new VersoFailure(code, message, detail))) })))
  console.log(`S1 基准：parser ${Object.keys(FEEDS).length + VARIANTS.length + PARSE_ERRORS.length}，html ${htmlCases.length}，url ${URL_CASES.length}，date ${DATE_CASES.length}`)
}
