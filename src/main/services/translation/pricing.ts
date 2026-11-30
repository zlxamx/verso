import type { Price } from '@shared/api'

/**
 * DeepSeek 高峰时段：北京时间周一至周五 9:00–12:00、14:00–18:00（UTC 01–04、06–10），其余为非高峰（半价）。
 * 官网另说明中国法定节假日全天按非高峰计，这里不维护节假日表，节假日按工作日估算。
 */
export function isDeepSeekPeak(ms: number): boolean {
  const bj = new Date(ms + 8 * 3600_000) // 用 UTC 字段读出北京时间
  const day = bj.getUTCDay()
  if (day === 0 || day === 6) return false
  const h = bj.getUTCHours()
  return (h >= 9 && h < 12) || (h >= 14 && h < 18)
}

/** 按每条用量记录所在时段分别计价；任一单价未填时返回 null */
export function estimateCost(rows: { input: number; output: number; at: number }[], price: Price): number | null {
  const { inputPerM, outputPerM, offPeakInputPerM, offPeakOutputPerM } = price
  if (inputPerM === null || outputPerM === null || offPeakInputPerM === null || offPeakOutputPerM === null) return null
  let total = 0
  for (const r of rows) {
    const peak = isDeepSeekPeak(r.at)
    total += r.input * (peak ? inputPerM : offPeakInputPerM) + r.output * (peak ? outputPerM : offPeakOutputPerM)
  }
  return Math.round((total / 1e6) * 100) / 100
}
