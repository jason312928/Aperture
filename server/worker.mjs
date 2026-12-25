import { fileOptions, replyFiles } from './reply-files.mjs'
import { once } from 'node:events'
import { Console } from 'node:console'
import { contextLimitError, providerError, retryableError } from './provider-errors.mjs'
import { readRequests } from './worker-input.mjs'

globalThis.console = new Console({ stdout: process.stderr, stderr: process.stderr })
const jobs = new Map()

async function send(id, type, payload = {}) {
  if (!process.stdout.write(JSON.stringify({ id, type, ...payload }) + '\n')) {
    await once(process.stdout, 'drain')
  }
}

function modelMessages(messages) {
  return messages.map(({ role, content, parts }) => {
    if (!parts) return { role, content }
    return {
      role,
      content: parts.map(({ type, text, data, mediaType, filename }) => {
        if (type === 'text') return { type, text }
        const bytes = Buffer.isBuffer(data) ? data : Buffer.from(data, 'base64')
        return type === 'image' ? { type, image: bytes, mediaType } : { type, data: bytes, mediaType, filename }
      })
    }
  })
}

async function run({ id, operation, profile, model, messages, language, reasoning, options }, controller) {
  const text = (chinese, english, japanese) => {
    if (language === 'en') return english
    if (language === 'ja') return japanese
    return chinese
  }
  const timeout = AbortSignal.timeout(['verify', 'countTokens'].includes(operation) ? 25_000 : 300_000)
  const signal = AbortSignal.any([controller.signal, timeout])
  let telemetry
  try {
    if (operation === 'modelSettings') {
      const { modelSettings } = await import('./model-settings.mjs')
      signal.throwIfAborted()
      await send(id, 'done', { modelSettings: modelSettings(profile, model) })
      return
    }
    if (operation === 'models') {
      const { listModels } = await import('./providers.mjs')
      signal.throwIfAborted()
      const models = await listModels(profile, controller.signal, text)
      await send(id, 'done', { models })
      return
    }
    if (operation === 'countTokens') {
      const { countTokens } = await import('./token-count.mjs')
      signal.throwIfAborted()
      const count = await countTokens(profile, model, messages, options?.generation?.system, signal)
      await send(id, 'done', { count })
      return
    }
    if (operation !== 'verify' && operation !== 'chat') throw new Error(text('无法识别的 AI Core 请求。', 'Unrecognized AI Core request.', 'AI Core で未対応のリクエストです。'))
    const verifying = operation === 'verify'
    const history = verifying ? [{ role: 'user', content: 'Reply with only OK.' }] : modelMessages(messages)
    let sources = options?.priorSources ?? []
    if (options?.search && !sources.length) {
      await send(id, 'searching')
      const last = messages.findLast(message => message.role === 'user')
      const prompt = last?.content ?? (last?.parts ?? []).find(part => part.type === 'text')?.text ?? ''
      try {
        const { collectSources } = await import('./web-search.mjs')
        signal.throwIfAborted()
        sources = await collectSources(options.search, prompt, signal)
      } catch (error) {
        signal.throwIfAborted()
        throw new Error(text('没有取得可读取的网页。请检查链接或搜索服务设置。',
          'No readable web sources were returned. Check the link or search settings.',
          '読み取れるウェブソースがありません。リンクや検索設定を確認してください。'))
      }
      await send(id, 'sources', { sources })
    }
    if (sources.length) {
      const { sourceInstructions } = await import('./web-search.mjs')
      history.push({ role: 'user', content: sourceInstructions(sources) })
    }
    if (options?.continuation) {
      history.push({ role: 'assistant', content: options.continuation },
        { role: 'user', content: 'Continue your interrupted answer exactly where it ended. Output only the continuation, without repeating the text already shown.' })
    }
    const { streamEvents } = await import('./providers.mjs')
    signal.throwIfAborted()
    let hasOutput = false
    const generation = verifying || options?.allowsReplyFiles === false ? options?.generation : fileOptions(history, options?.generation)
    const events = streamEvents(profile, model, history, signal, !verifying, text, reasoning, generation, details => { telemetry = details })
    for await (const event of replyFiles(events)) {
      if (event.type === 'file') hasOutput = true
      if (event.type === 'text' && event.value.trim()) hasOutput = true
      if (verifying && hasOutput) break
      if (!verifying) await send(id, event.type, { value: event.value, usage: event.usage })
    }
    if (!hasOutput) throw new Error(verifying
      ? text('模型已连接，但没有返回文本。请检查模型 ID。', 'Connected, but the model returned no text. Check the model ID.', '接続できましたが、モデルからテキストが返されませんでした。モデル ID を確認してください。')
      : text('模型没有返回文本。请检查模型 ID，或重试。', 'The model returned no text. Check the model ID or try again.', 'モデルからテキストが返されませんでした。モデル ID を確認するか、もう一度お試しください。'))
    if (telemetry && !verifying) await send(id, 'telemetry', { telemetry })
    await send(id, 'done')
  } catch (error) {
    if (controller.signal.aborted) return
    let detail = providerError(error, profile?.apiKey, text)
    if (messages?.some(({ parts }) => parts?.some(({ type }) => type !== 'text')) &&
        [400, 415, 422].includes(error?.statusCode)) {
      const prefix = text('服务商未接受此请求。请检查所选模型是否支持图片或 PDF。',
        'The provider rejected the request. Check whether the model supports images or PDFs.', 'プロバイダがリクエストを拒否しました。モデルが画像や PDF に対応しているか確認してください。')
      detail = `${prefix} ${detail}`.slice(0, 450)
    }
    if (telemetry) await send(id, 'telemetry', { telemetry })
    const pdfRejected = [400, 415, 422].includes(error?.statusCode) &&
      messages?.some(m => m.parts?.some(p => p.mediaType === 'application/pdf')) &&
      /(?:pdf|file_data|file part|file input|input_file|type.?[ :=]+["']?file)/i.test(String(error.responseBody ?? error.message).slice(0, 4000))
    await send(id, 'error', { value: detail, pdfRejected, retryable: retryableError(error), contextLimit: contextLimitError(error) })
  } finally {
    controller.abort()
    jobs.delete(id)
  }
}

readRequests(process.stdin, request => {
  if (request.operation === 'cancel') {
    jobs.get(request.id)?.abort()
    return
  }
  const controller = new AbortController()
  jobs.set(request.id, controller)
  void run(request, controller)
}).catch(() => { process.exitCode = 1 }).finally(() => {
  for (const controller of jobs.values()) controller.abort()
  process.stdin.destroy()
})
