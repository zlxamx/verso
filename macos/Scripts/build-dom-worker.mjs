// 用 esbuild 把 linkedom + @mozilla/readability + 现有 segmenter.ts 打包成 JavaScriptCore 能跑的 dom-worker.js。
// 运行：make dom-worker（需要 Node；产物提交进仓库，平时不用跑）。
import { build } from 'esbuild'
import { readFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const here = path.dirname(fileURLToPath(import.meta.url))
const repo = path.resolve(here, '../..')
const out = path.resolve(here, '../Sources/VersoDOM/Resources/dom-worker.js')

// segmenter.ts 里唯一依赖 Node 的地方：hashOf 用 node:crypto 算 sha256。打包时换成原样返回输入，hash 交给 Swift 算。
const HASH_ORIGINAL = "return createHash('sha256').update(s).digest('hex').slice(0, 16)"
const IMPORT_ORIGINAL = "import { createHash } from 'node:crypto'\n"

const ATOB_POLYFILL = `if (typeof globalThis.atob !== 'function') {
  globalThis.atob = function (input) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var str = String(input).replace(/[\\t\\n\\f\\r ]+/g, '').replace(/=+$/, '');
    var out = '', bc = 0, bs = 0, buffer, idx = 0;
    while ((buffer = str.charAt(idx++))) {
      buffer = chars.indexOf(buffer);
      if (buffer === -1) throw new Error('atob: invalid character');
      bs = bc % 4 ? bs * 64 + buffer : buffer;
      if (bc++ % 4) out += String.fromCharCode(255 & (bs >> ((-2 * bc) & 6)));
    }
    return out;
  };
}`

// JavaScriptCore 没有 URL。用 Swift 的 WHATWGURL（与 Node 的 new URL 逐字节相同）实现：DOMWorker 注入原生函数
// __versoParseURL(input, base|null) → {href, protocol, …} | null。html.ts、http.ts、Readability 都用到 new URL。
const URL_SHIM = `if (typeof globalThis.URL !== 'function' && typeof globalThis.__versoParseURL === 'function') {
  var __versoNativeParse = globalThis.__versoParseURL;
  globalThis.URL = class URL {
    constructor(input, base) {
      var r = __versoNativeParse(String(input), base === undefined ? null : String(base));
      if (!r) throw new TypeError('Invalid URL');
      this.href = r.href; this.protocol = r.protocol; this.username = r.username; this.password = r.password;
      this.host = r.host; this.hostname = r.hostname; this.port = r.port; this.pathname = r.pathname;
      this.search = r.search; this.hash = r.hash; this.origin = r.origin;
    }
    toString() { return this.href; }
    toJSON() { return this.href; }
  };
}`

const segmenterPatch = {
  name: 'segmenter-hash-input',
  setup(b) {
    b.onLoad({ filter: /translation[\\/]segmenter\.ts$/ }, async (args) => {
      let src = await readFile(args.path, 'utf8')
      if (!src.includes(HASH_ORIGINAL) || !src.includes(IMPORT_ORIGINAL)) {
        throw new Error('segmenter.ts 的 hashOf 或 node:crypto 导入变了，请同步更新 build-dom-worker.mjs')
      }
      src = src.replace(IMPORT_ORIGINAL, '').replace(HASH_ORIGINAL, 'return s')
      return { contents: src, loader: 'ts' }
    })
    // 任何其他 node: 内置模块都不允许进包
    b.onResolve({ filter: /^node:/ }, (args) => ({ errors: [{ text: `dom-worker 不能依赖 ${args.path}` }] }))
  }
}

const result = await build({
  entryPoints: [path.join(here, 'dom-worker-entry.ts')],
  bundle: true,
  format: 'iife',
  platform: 'neutral',
  mainFields: ['module', 'main'],
  target: 'safari18',
  outfile: out,
  minify: false,
  legalComments: 'eof',
  charset: 'utf8',
  nodePaths: [path.join(repo, 'node_modules')],
  alias: { '@shared': path.join(repo, 'src/shared') },
  plugins: [segmenterPatch],
  logLevel: 'warning',
  metafile: true,
  banner: {
    js: [
      '// 由 macos/Scripts/build-dom-worker.mjs 生成，不要手改。源码：src/main/services/translation/segmenter.ts、feeds/html.ts、feeds/http.ts + linkedom + @mozilla/readability',
      // JavaScriptCore 没有 atob；entities 库初始化时要用它解码实体表。纯计算，不引入任何外部能力。
      ATOB_POLYFILL,
      URL_SHIM
    ].join('\n')
  }
})

const inputs = Object.keys(result.metafile.inputs)
const bad = inputs.filter((p) => /node_modules\/(canvas|jsdom)\//.test(p))
if (bad.length) throw new Error(`意外的依赖：${bad.join(', ')}`)
const bytes = result.metafile.outputs[Object.keys(result.metafile.outputs)[0]].bytes
console.log(`dom-worker.js ${(bytes / 1024).toFixed(0)} KB，${inputs.length} 个输入文件 → ${path.relative(process.cwd(), out)}`)
