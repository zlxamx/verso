// 翻译提示词（docs/方案.md §4.4）。system 固定不变，便于命中 DeepSeek 的前缀缓存。

import type { Settings } from '@shared/api'
import type { ChatMessage } from './deepseek'

const RULES_COMMON = `规则：
1. 原样保留输入里的 <a data-i>、<strong>、<em>、<code>、<sup>、<sub> 标签，不增不删；<code> 里的内容不翻。
2. 按输入的 id 逐条返回，不合并、不遗漏、不拆分。
3. 只输出 json：{"translations":[{"id":"b0","text":"译文"}]}`

const SYSTEM: Record<Settings['translationStyle'], string> = {
  fluent: `你是专业的英译中译者。把用户给出的英文段落翻成自然、准确、流畅的简体中文，读起来像中文作者写的，避免翻译腔。产品名、人名、代码、数字保持原样或用通用译法。
${RULES_COMMON}`,
  literal: `你是严谨的英译中技术译者。把用户给出的英文段落忠实地翻成简体中文，句意和信息不增不减；专业术语首次出现时保留英文（如"旋转位置编码（RoPE）"），代码、产品名、数字保持原样。
${RULES_COMMON}`
}

export interface PromptItem {
  id: string
  text: string
}

export function buildMessages(style: Settings['translationStyle'], title: string, prevContext: string | null, items: PromptItem[]): ChatMessage[] {
  const user = [
    `文章标题：${title}`,
    prevContext ? `上文（仅供参考，不要翻译）：${prevContext}` : null,
    `需要翻译的段落：${JSON.stringify(items)}`
  ]
    .filter(Boolean)
    .join('\n')
  return [
    { role: 'system', content: SYSTEM[style] },
    { role: 'user', content: user }
  ]
}

/** 列表里批量翻标题：没有正文上下文，每条是一篇独立文章的标题 */
export function buildTitleMessages(style: Settings['translationStyle'], items: PromptItem[]): ChatMessage[] {
  return [
    { role: 'system', content: SYSTEM[style] },
    { role: 'user', content: `下面每一条都是一篇独立文章的标题，逐条翻成简洁的中文标题。\n需要翻译的段落：${JSON.stringify(items)}` }
  ]
}

/** 粗略估算 token：英文约 4 个字符 1 个 token */
export const estimateTokens = (text: string): number => Math.ceil(text.length / 4)
export const SYSTEM_TOKENS = 220
export const PER_BATCH_OVERHEAD = 60
/** 中文译文 token 数 ≈ 英文原文 token 数 × 1.2 */
export const OUTPUT_RATIO = 1.2
