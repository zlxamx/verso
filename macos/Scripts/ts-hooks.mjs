// 让 Node 直接 import src/ 下的 TS：@shared/* 别名 → src/shared/*.ts；不带扩展名的相对导入补 .ts。
// .ts 用 esbuild 去掉类型（Node 自带的类型擦除不支持构造函数参数属性，opml.ts / articles.ts 里有），只去类型不改语义。
// 用法：import './ts-hooks.mjs' 必须在 import 任何 src/ 模块之前（make-golden.mjs 用动态 import 保证顺序）。
import { registerHooks } from 'node:module'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { existsSync, readFileSync } from 'node:fs'
import { transformSync } from 'esbuild'
import path from 'node:path'

const here = path.dirname(fileURLToPath(import.meta.url))
const shared = path.resolve(here, '../../src/shared')

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.startsWith('@shared/')) {
      return nextResolve(pathToFileURL(path.join(shared, specifier.slice('@shared/'.length) + '.ts')).href, context)
    }
    if ((specifier.startsWith('./') || specifier.startsWith('../')) && !path.extname(specifier) && context.parentURL?.endsWith('.ts')) {
      const candidate = path.resolve(path.dirname(fileURLToPath(context.parentURL)), specifier + '.ts')
      if (existsSync(candidate)) return nextResolve(pathToFileURL(candidate).href, context)
    }
    return nextResolve(specifier, context)
  },
  load(url, context, nextLoad) {
    if (url.startsWith('file:') && url.endsWith('.ts')) {
      const source = readFileSync(fileURLToPath(url), 'utf8')
      const out = transformSync(source, { loader: 'ts', format: 'esm', target: 'esnext', sourcefile: fileURLToPath(url) })
      return { format: 'module', source: out.code, shortCircuit: true }
    }
    return nextLoad(url, context)
  }
})
