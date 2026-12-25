<p align="center">
  <img src="assets/aperture-readme.png" width="88" height="88" alt="Aperture app icon">
</p>

<h1 align="center">Aperture</h1>

<p align="center"><strong>A native chat workspace for macOS</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <strong>English</strong> ·
  <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  macOS 15+ ·
  <a href="#private-space">Private Space</a> ·
  <a href="#getting-started">Install and connect</a> ·
  <a href="#data-and-privacy">Data and privacy</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

Bring your own model API connections to a native Mac workspace for reading documents and working through long conversations. Move sensitive chats into Private Space and unlock them with Touch ID.

> [Build from the current `main` branch](#build-from-source) for Private Space, web search, and context compaction. The [v0.1.1 download](https://github.com/jason312928/Aperture/releases/tag/v0.1.1) supports model connections, attachments, streaming replies, history search, and a usage overview.

![Aperture conversation window with chat history, a text attachment, and a Markdown table](assets/screenshots/conversation.webp)

*The conversation window keeps history, attachments, and formatted replies in view.*

## Private Space

- **Separate, encrypted history.** Click the Aperture mark in the sidebar and unlock with Touch ID. Private Space has its own conversation list. Titles, messages, attachments, and usage records are encrypted on your Mac. You can move existing conversations between regular history and Private Space.
- **Automatic locking.** Lock Private Space yourself at any time. It also locks when you close or minimize the window, lock your screen, or put your Mac to sleep. Changing enrolled fingerprints can prevent you from unlocking an existing space.
- **Per-connection key protection.** Turn on Touch ID for individual connections in **Settings → API Connections**. After authentication, the key is available for requests for up to 10 minutes. Default key storage uses the Secure Enclave on supported Macs and the macOS login Keychain on other Macs.

## Key features

| Feature | What you can do |
| --- | --- |
| **Organize and continue conversations** | Search chat history or find text in the current conversation. Pin or archive chats, quote a passage in a follow-up, edit and resend a message, or branch from any message. Switch between saved versions of a regenerated reply. |
| **Manage long conversations** | Check context usage and adjust generation settings per conversation. Automatically or manually compact earlier messages while keeping the full transcript available. Exclude individual messages from the context sent with later requests. |
| **Connect models and work with files** | Use provider presets or a custom API base URL and import multiple models at once. Drag or paste images, PDFs, and text into the composer. Stream replies with Markdown, tables, code blocks, and LaTeX. |
| **Keep several chats moving** | Use another conversation while a reply is streaming. Drafts save automatically, and you can queue the next message in the same conversation. |
| **Find and cite web sources** | Enable web sources per conversation to read public links in the message. Configure a search provider to search by keyword and see the sources used in the reply. |
| **Track usage and compare models** | Review token and request details, export CSV, and set model rates and a monthly budget. Send the same set of prompts to several models to compare their replies. |

![Aperture usage panel showing token totals, request counts, and an activity heatmap](assets/screenshots/usage.webp)

*The usage overview. Both screenshots show v0.1.1 running with sample data.*

## Getting started

1. On a Mac with Apple silicon, download the macOS ZIP from this repository’s **Releases**. Unzip it, drag **Aperture.app** into Applications, and open it. For Intel Macs, see the build instructions below.
2. Choose **Connect API** or open **Settings → API Connections**. Pick a provider preset or enter the protocol and API base URL, such as `https://api.example.com/v1`.
3. Enter your API key and add a model ID, or choose **Fetch models** to add one from the list. Select **Verify connection**, then save.
4. Return to the conversation, select a model, and send your first message. Supported attachments depend on the provider and model you select.

| Action | Shortcut |
| --- | --- |
| Send a message | <kbd>Return</kbd> |
| Insert a line break | <kbd>Shift</kbd> + <kbd>Return</kbd> |
| Start a conversation | <kbd>⌘</kbd> + <kbd>N</kbd> |
| Open settings | <kbd>⌘</kbd> + <kbd>,</kbd> |

## Data and privacy

- Regular conversations, connection settings, and attachments are stored under `~/Library/Application Support/Aperture`. The v0.1.1 release uses the macOS Keychain to store API keys.
- When you send a message, the conversation content and attachments needed for the request go to the selected model provider. If keyword search is enabled, the configured search provider receives that turn’s query.

## Build from source

The interface uses SwiftUI and AppKit, with PDFKit for PDFs. Building requires macOS 15 or later, Xcode with Swift 6 support, and Node.js 22.13 or later. The packaged app includes its Node.js runtime.

Run the following commands from the repository root. The script builds, locally signs, and opens the app, and prints the path to the bundle.

```sh
npm ci
./script/build_and_run.sh
```

Run `npm run package:mac` to package the app without opening it. Run `swift test` to run the Swift tests.
