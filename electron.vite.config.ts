import { resolve } from 'node:path'
import { defineConfig } from 'electron-vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'

const shared = { '@shared': resolve('src/shared') }

export default defineConfig({
  main: {
    resolve: { alias: shared },
    // 将纯 JS 运行时依赖打包并做 Tree-shaking，避免把上百个 node_modules 文件塞进 app.asar
    build: {
      externalizeDeps: false,
      minify: true,
      rollupOptions: {
        output: {
          format: 'cjs',
          entryFileNames: '[name].cjs'
        }
      }
    }
  },
  preload: {
    resolve: { alias: shared },
    // sandbox: true 的预加载脚本只能是 CommonJS
    build: {
      externalizeDeps: false,
      minify: true,
      rollupOptions: { output: { format: 'cjs', entryFileNames: '[name].cjs' } }
    }
  },
  renderer: {
    resolve: { alias: { ...shared, '@renderer': resolve('src/renderer/src') } },
    plugins: [react(), tailwindcss()]
  }
})
