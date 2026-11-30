<p align="center">
  <img src="docs/assets/banner.webp" alt="Verso" width="100%">
</p>

<h1 align="center">Verso</h1>

<p align="center">
  一个 macOS 本地 RSS 阅读器。用你自己的 DeepSeek API Key，把英文文章一键翻成双语对照。
</p>

<p align="center">
  <img src="build/icon.png" alt="Verso 图标" width="96">
</p>

## 特点

- **完全本地**：没有账号、没有服务器、不做同步。订阅和文章都存在本机的 SQLite 数据库里。
- **双语对照翻译**：打开英文文章后手动点「翻译」，每段原文下面紧跟中文译文；逐批出现、可以取消、单段重试，翻译结果缓存在本地，不会重复花钱。
- **自带 Key**：使用你自己的 DeepSeek API Key（也可以改 Base URL 和模型），Key 通过 macOS 钥匙串加密保存，界面层拿不到明文。
- **网页全文抓取**：RSS 只给摘要的源，可以设为「总是抓全文」。
- **播客播放**：列表封面带播放按钮，正文顶部有内嵌播放器，侧栏底部有常驻的迷你播放器，接入 macOS「正在播放」和键盘媒体键。
- **常规功能齐全**：三栏阅读、文件夹、未读数、星标、一键全部已读、定时刷新、OPML 导入导出、深色模式、图片预览。

## 安装

适用于 Apple Silicon（M 系列芯片）的 Mac。

**直接下载**：到 [Releases](https://github.com/zlxamx/verso/releases/latest) 下载最新的 `Verso-<版本>-arm64.dmg`，打开后把 Verso 拖进「应用程序」。

**从源码构建**：

```bash
git clone https://github.com/zlxamx/verso.git
cd verso
npm install
npm run build:mac
```

构建完成后，`dist/` 下会生成 `Verso-<版本>-arm64.dmg`，打开后把 Verso 拖进「应用程序」即可。

安装包只做了 ad-hoc 签名，没有经过 Apple 公证，第一次打开时 macOS 可能会拦截。可以在「应用程序」里右键 Verso 选择「打开」，或者执行：

```bash
xattr -dr com.apple.quarantine /Applications/Verso.app
```

## 开发

```bash
npm run dev        # 启动开发版
npm test           # 运行测试
npm run typecheck  # 类型检查
```

技术栈：Electron（electron-vite / electron-builder）、TypeScript、React、Tailwind CSS、SQLite（`node:sqlite`）、`rss-parser`、`@mozilla/readability` + `linkedom`、Vitest。

产品方案和接口约定见 [`docs/方案.md`](docs/方案.md) 与 [`docs/接口与验收.md`](docs/接口与验收.md)。

## 许可证

[AGPL-3.0](LICENSE)
