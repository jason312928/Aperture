import { createInterface } from 'node:readline'
import { once } from 'node:events'
import { Console } from 'node:console'

globalThis.console = new Console({ stdout: process.stderr, stderr: process.stderr })
const { listModels, providerError, streamEvents } = await import('./providers.mjs')

const input = createInterface({ input: process.stdin, crlfDelay: Infinity })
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
        const bytes = Buffer.from(data, 'base64')
        return type === 'image' ? { type, image: bytes, mediaType } : { type, data: bytes, mediaType, filename }
      })
    }
  })
}

async function run({ id, operation, profile, model, messages, language }, controller) {
  const text = (chinese, english, japanese) => {
    if (language === 'en') return english
    if (language === 'ja') return japanese
    return chinese
  }
  const timeout = AbortSignal.timeout(operation === 'verify' ? 25_000 : 300_000)
  const signal = AbortSignal.any([controller.signal, timeout])
  try {
    if (operation === 'models') {
      const models = await listModels(profile, controller.signal, text)
      await send(id, 'done', { models })
      return
    }
    if (operation !== 'verify' && operation !== 'chat') throw new Error(text('无法识别的 AI Core 请求。', 'Unrecognized AI Core request.', 'AI Core で未対応のリクエストです。'))
    const verifying = operation === 'verify'
    const history = verifying ? [{ role: 'user', content: 'Reply with only OK.' }] : modelMessages(messages)
    let hasText = false
    for await (const event of streamEvents(profile, model, history, signal, !verifying, text)) {
      if (event.type === 'text' && event.value.trim()) hasText = true
      if (verifying && hasText) break
      if (!verifying) await send(id, event.type, { value: event.value, usage: event.usage })
    }
    if (!hasText) throw new Error(verifying
      ? text('模型已连接，但没有返回文本。请检查模型 ID。', 'Connected, but the model returned no text. Check the model ID.', '接続できましたが、モデルからテキストが返されませんでした。モデル ID を確認してください。')
      : text('模型没有返回文本。请检查模型 ID，或重试。', 'The model returned no text. Check the model ID or try again.', 'モデルからテキストが返されませんでした。モデル ID を確認するか、もう一度お試しください。'))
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
    await send(id, 'error', { value: detail })
  } finally {
    controller.abort()
    jobs.delete(id)
  }
}

input.on('line', (line) => {
  const request = JSON.parse(line)
  if (request.operation === 'cancel') {
    jobs.get(request.id)?.abort()
    return
  }
  const controller = new AbortController()
  jobs.set(request.id, controller)
  void run(request, controller)
})
input.on('close', () => {
  for (const controller of jobs.values()) controller.abort()
  process.exit(0)
})
