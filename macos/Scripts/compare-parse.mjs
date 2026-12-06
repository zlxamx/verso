// S1-06 真实数据补充：对 verso-tool fetch-corpus 抓下来的真实订阅源正文，用 TS 版 parseFeedContent 解析，
// 与 verso-tool parse-corpus 的 Swift 结果逐字段比对。  node Scripts/compare-parse.mjs .local/corpus .local/swift-parse.json
import { readFile, readdir } from 'node:fs/promises'
await import('./ts-hooks.mjs')
const { parseFeedContent } = await import('../../src/main/services/feeds/parser.ts')
const [dir, swiftFile] = process.argv.slice(2)
const NOW = 1795000000000
const swift = JSON.parse(await readFile(swiftFile, 'utf8'))
let feeds = 0, items = 0, diffs = 0
for (const f of (await readdir(dir)).filter((f) => f.endsWith('.meta.json')).sort()) {
  const id = f.replace('.meta.json', '')
  const meta = JSON.parse(await readFile(`${dir}/${f}`, 'utf8'))
  const body = await readFile(`${dir}/${id}.body`, 'utf8')
  let ts
  try { ts = await parseFeedContent(body, meta.finalUrl, meta.contentType ?? null, NOW) } catch (e) { ts = { error: { code: e.code ?? 'INTERNAL', message: e.message } } }
  const sw = swift[id]
  feeds++
  if (ts.error || sw.error) {
    const same = JSON.stringify(ts.error) === JSON.stringify(sw.error)
    if (!same) diffs++
    console.log(`${same ? '✓' : '✗'} ${meta.feedUrl}：两边都${same ? '' : '不'}一致地失败 TS=${JSON.stringify(ts.error)} Swift=${JSON.stringify(sw.error)}`)
    continue
  }
  // 对象键排序后再比（Swift 的 JSONEncoder 键顺序与 TS 对象不同，值才是要比的）
  const sortKeys = (x) => (x && typeof x === 'object' && !Array.isArray(x) ? Object.fromEntries(Object.keys(x).sort().map((k) => [k, sortKeys(x[k])])) : x === undefined ? null : x)
  const norm = (v) => JSON.stringify(sortKeys(v))
  let bad = 0
  for (const k of ['title', 'siteUrl', 'iconUrl', 'lastUpdatedAt']) if (norm(ts[k]) !== norm(sw[k])) { bad++; console.log(`  ✗ ${meta.feedUrl} ${k}: TS=${norm(ts[k])} Swift=${norm(sw[k])}`) }
  if (ts.items.length !== sw.items.length) { bad++; console.log(`  ✗ ${meta.feedUrl} 条目数 TS=${ts.items.length} Swift=${sw.items.length}`) }
  ts.items.forEach((t, i) => {
    items++
    const s = sw.items[i] ?? {}
    for (const k of Object.keys(t)) if (norm(t[k]) !== norm(s[k])) { bad++; if (bad <= 6) console.log(`  ✗ ${meta.feedUrl} #${i} ${k}: TS=${norm(t[k]).slice(0, 160)} | Swift=${norm(s[k]).slice(0, 160)}`) }
  })
  if (bad) diffs++
  console.log(`${bad ? '✗' : '✓'} ${meta.feedUrl}：${ts.items.length} 条${bad ? `，${bad} 处不同` : '，全部字段相同'}`)
}
console.log(`\n共 ${feeds} 个源、${items} 条，${diffs} 个源有差异`)
