export interface SrcsetCandidate {
  url: string
  /** 宽度/像素密度描述符，如 "424w"、"2x"；没有时为空串 */
  descriptor: string
}

/**
 * 按 HTML 规范拆 srcset：地址一直读到空白为止（地址里可以有逗号，如 Substack 的
 * `.../fetch/$s_!x!,w_424,c_limit/...`），逗号只在描述符之后才是候选分隔符。
 */
export function parseSrcset(srcset: string): SrcsetCandidate[] {
  const candidates: SrcsetCandidate[] = []
  let i = 0
  while (i < srcset.length) {
    while (i < srcset.length && /[\s,]/.test(srcset.charAt(i))) i++
    if (i >= srcset.length) break
    let end = i
    while (end < srcset.length && !/\s/.test(srcset.charAt(end))) end++
    let url = srcset.slice(i, end)
    i = end
    let descriptor = ''
    if (url.endsWith(',')) {
      url = url.replace(/,+$/, '')
    } else {
      const comma = srcset.indexOf(',', i)
      const stop = comma === -1 ? srcset.length : comma
      descriptor = srcset.slice(i, stop).trim()
      i = stop + 1
    }
    if (url) candidates.push({ url, descriptor })
  }
  return candidates
}

/**
 * 旧版本按逗号硬切 srcset，把 Substack 这类带逗号的地址切成了多段存进库里。
 * 合法的 srcset 最多只有一个不带描述符的候选，多于一个就是被切坏的。
 */
export function isBrokenSrcset(srcset: string): boolean {
  return parseSrcset(srcset).filter((c) => !c.descriptor).length > 1
}
