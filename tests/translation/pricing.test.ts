import { describe, expect, it } from 'vitest'
import { estimateCost, isDeepSeekPeak } from '../../src/main/services/translation/pricing'

// 北京时间 → 毫秒
const bj = (iso: string): number => Date.parse(`${iso}+08:00`)
const PRICE = { inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4 }

describe('DeepSeek 峰谷定价', () => {
  it('工作日 9–12、14–18 点（北京时间）是高峰，其余是非高峰', () => {
    // 2026-11-30 是周一
    expect(isDeepSeekPeak(bj('2026-11-30T09:00:00'))).toBe(true)
    expect(isDeepSeekPeak(bj('2026-11-30T11:59:59'))).toBe(true)
    expect(isDeepSeekPeak(bj('2026-11-30T12:00:00'))).toBe(false)
    expect(isDeepSeekPeak(bj('2026-11-30T13:30:00'))).toBe(false)
    expect(isDeepSeekPeak(bj('2026-11-30T14:00:00'))).toBe(true)
    expect(isDeepSeekPeak(bj('2026-11-30T18:00:00'))).toBe(false)
    expect(isDeepSeekPeak(bj('2026-11-30T08:59:59'))).toBe(false)
    // 周六、周日全天非高峰
    expect(isDeepSeekPeak(bj('2026-11-28T10:00:00'))).toBe(false)
    expect(isDeepSeekPeak(bj('2026-11-29T15:00:00'))).toBe(false)
  })

  it('按每条记录所在时段分别计价', () => {
    const rows = [
      { input: 1_000_000, output: 1_000_000, at: bj('2026-11-30T10:00:00') }, // 高峰 2 + 8
      { input: 1_000_000, output: 1_000_000, at: bj('2026-11-30T20:00:00') } // 非高峰 1 + 4
    ]
    expect(estimateCost(rows, PRICE)).toBe(15)
  })

  it('有单价没填时不估算', () => {
    expect(estimateCost([], { ...PRICE, offPeakInputPerM: null })).toBeNull()
  })
})
