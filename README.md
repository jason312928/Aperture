<p align="center">
  <img src="assets/aperture-readme.png" width="88" height="88" alt="Aperture 应用图标">
</p>

<h1 align="center">Aperture</h1>

<p align="center"><strong>原生 macOS 对话工作台</strong></p>

<p align="center">
  <strong>简体中文</strong> ·
  <a href="README.en.md">English</a> ·
  <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  macOS 15+ ·
  <a href="#隐私空间">隐私空间</a> ·
  <a href="#快速开始">安装与连接</a> ·
  <a href="#数据与隐私">数据与隐私</a> ·
  <a href="#从源码构建">源码构建</a>
</p>

连接自己的模型 API，在原生 macOS 窗口中阅读资料、整理长对话。敏感会话可以移入本机加密的隐私空间，用 Touch ID 解锁。

> 要使用隐私空间、联网搜索和上下文压缩，请[从当前 `main` 分支构建](#从源码构建)。[下载 v0.1.1](https://github.com/jason312928/Aperture/releases/tag/v0.1.1) 可使用模型连接、附件、流式回复、历史搜索和用量概览。

![Aperture 对话窗口，展示会话历史、文本附件和 Markdown 表格](assets/screenshots/conversation.webp)

*对话窗口。可以从侧栏找回历史，并在同一个窗口查看附件与表格。*

## 隐私空间

- **独立的加密历史**。点击侧栏的 Aperture 标志，用 Touch ID 解锁。隐私空间有独立的会话列表，聊天标题、消息、附件和用量记录均在本机加密保存。已有会话也可在普通历史和隐私空间之间移动。
- **自动锁定**。可随时手动锁定。关闭或最小化窗口、锁屏或休眠时也会自动锁定。更改已登记的指纹后，现有空间可能无法解锁。
- **连接级密钥保护**。可在「设置 → API 连接」为指定连接开启 Touch ID。验证后，后续请求可在最长 10 分钟内使用该密钥。默认密钥存储使用设备安全隔区，设备不支持时使用 macOS 登录钥匙串。

## 重点功能

| 功能 | 在 Aperture 中 |
| --- | --- |
| **整理和延续对话** | 搜索历史或查找当前对话，置顶常用会话，也可以归档暂时不用的会话。引用原文追问、修改后重发，或从某条消息开出分支。重新生成的回复保留为可切换的版本。 |
| **管理长对话上下文** | 查看上下文占用，按会话调整生成参数。可自动或手动压缩旧消息，并保留完整历史供回看。也可以将单条消息排除出后续请求的上下文。 |
| **连接模型与处理附件** | 从服务商预设或自定义 API 地址添加连接，批量导入模型。拖入或粘贴图片、PDF、纯文本，阅读支持 Markdown、表格、代码块和 LaTeX 的流式回复。 |
| **并行处理多个会话** | 在一个会话等待回复时继续使用其他会话。草稿自动保存，也可把同一会话里的下一条消息排入发送队列。 |
| **联网查找与引用** | 按会话开启联网，读取消息中的公开网页链接。配置搜索服务后也能按关键词检索，回复会列出所用来源。 |
| **用量、费用与模型对比** | 查看 Token 和请求明细，导出 CSV，设置模型单价和月度预算。用同一组提示批量比较多个模型的回复。 |

![Aperture 用量面板，展示 Token 汇总、请求统计和活动热力图](assets/screenshots/usage.webp)

*用量概览。两张截图均来自运行中的 v0.1.1，使用演示数据。*

## 快速开始

1. 使用 Apple 芯片的 Mac 可在本仓库的 **Releases** 中下载 macOS ZIP。解压后，将 **Aperture.app** 拖入「应用程序」并打开。Intel Mac 可参考下方的源码构建步骤。
2. 点击「连接 API」，或打开「设置 → API 连接」。选择服务商预设，或手动填写对应协议和 API 根地址，例如 `https://api.example.com/v1`。
3. 输入 API Key，再填写模型 ID，或点击「获取模型」从列表添加。点击「验证连接」，确认后保存设置。
4. 回到对话窗口，选择模型并发送第一条消息。可发送的附件类型取决于所选服务商和模型。

| 操作 | 快捷键 |
| --- | --- |
| 发送消息 | <kbd>Return</kbd> |
| 在输入框换行 | <kbd>Shift</kbd> + <kbd>Return</kbd> |
| 新建对话 | <kbd>⌘</kbd> + <kbd>N</kbd> |
| 打开设置 | <kbd>⌘</kbd> + <kbd>,</kbd> |

## 数据与隐私

- 普通会话、连接设置和附件存放在 `~/Library/Application Support/Aperture` 下。v0.1.1 使用 macOS 钥匙串保存 API Key。
- 发送消息时，当前请求所需的对话内容和附件会发往所选模型服务商。开启关键词搜索时，配置的搜索服务会收到本轮的查询词。

## 从源码构建

界面使用 SwiftUI 和 AppKit，PDF 由 PDFKit 处理。构建需要 macOS 15 或更高版本、支持 Swift 6 的 Xcode，以及 Node.js 22.13 或更高版本。应用包内置运行所需的 Node.js。

在仓库根目录运行以下命令。脚本会构建、在本机签名并打开应用，终端会打印应用包路径。

```sh
npm ci
./script/build_and_run.sh
```

只生成应用包可运行 `npm run package:mac`。使用 `swift test` 运行 Swift 测试。
