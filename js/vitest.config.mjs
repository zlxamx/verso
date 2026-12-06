// reader-bridge.js 的 Vitest 配置（S2-08 / S3-22）：
//   npx vitest run --config js/vitest.config.mjs
import { fileURLToPath } from 'node:url'
import { defineConfig } from 'vitest/config'

export default defineConfig({
  root: fileURLToPath(new URL('.', import.meta.url)),
  test: { include: ['**/*.test.mjs'], environment: 'node' }
})
