import { binaryFile } from './reply-files.mjs'
import { chineseText } from './provider-errors.mjs'
export { contextLimitError, providerError, retryableError } from './provider-errors.mjs'

const isolatedFetch = (input, init) => fetch(input, { ...init, redirect: 'error' })
const protectedFields = new Set(['model', 'messages', 'input', 'contents', 'system', 'systemInstruction',
  'system_instruction', 'instructions', 'stream', 'stream_options', 'tools', 'store', 'background',
  'previous_response_id', 'conversation', '__proto__', 'constructor', 'prototype'])

function customFields(json) {
  if (!json) return {}
  const fields = JSON.parse(json)
  if (!fields || typeof fields !== 'object' || Array.isArray(fields)) throw new Error('Custom parameters must be a JSON object')
  for (const key of Object.keys(fields)) {
    if (protectedFields.has(key)) throw new Error('A reserved request field cannot be overridden')
  }
  return fields
}

function quota(response) {
  const read = name => {
    const raw = response.headers.get(name)
    if (raw === null || !/^\d+$/.test(raw)) return undefined
    const value = Number(raw)
    return Number.isSafeInteger(value) ? value : undefined
  }
  return {
    remainingRequests: read('x-ratelimit-remaining-requests') ?? read('anthropic-ratelimit-requests-remaining'),
    remainingTokens: read('x-ratelimit-remaining-tokens') ?? read('anthropic-ratelimit-tokens-remaining'),
    statusCode: response.status
  }
}

async function prepareStream(profile, model, messages, signal, includeUsage = false, text = chineseText, reasoning, generation, onResponse) {
  const { kind, baseURL, apiKey } = profile
  if (kind !== 'openai-compatible' && !apiKey) throw new Error(text('请先填写 API Key。', 'Enter an API key first.', 'API キーを入力してください。'))
  const extras = customFields(generation?.customJSON)
  const [{ streamText }, { compatibleNamespace, reasoningParameters }] = await Promise.all([
    import('@cherrystudio/ai-core'), import('./model-settings.mjs')
  ])
  signal.throwIfAborted()
  const hasExtras = Object.keys(extras).length > 0
  const settings = { baseURL, apiKey, fetch: async (input, init) => {
    let configured = init
    if (hasExtras && init?.method?.toUpperCase() === 'POST' && typeof init.body === 'string') {
      configured = { ...init, body: JSON.stringify({ ...JSON.parse(init.body), ...extras }) }
    }
    const response = await isolatedFetch(input, configured)
    onResponse?.(quota(response))
    return response
  } }
  if (kind === 'openai-compatible') {
    settings.name = compatibleNamespace
    settings.includeUsage = includeUsage
  }

  return streamText(kind, settings, {
    model,
    messages,
    system: generation?.system || undefined,
    temperature: generation?.temperature,
    topP: generation?.topP,
    maxOutputTokens: generation?.maxOutputTokens,
    stopSequences: generation?.stopSequences,
    ...(kind === 'google' && /(?:^|-)image(?:-|$)/i.test(model)
      ? { providerOptions: { google: { responseModalities: ['TEXT', 'IMAGE'] } } }
      : reasoningParameters(profile, model, reasoning)),
    includeRawChunks: kind === 'openai-compatible',
    abortSignal: signal,
    maxRetries: 0,
    onError: () => {}
  })
}

export function reasoningHints(entry, kind) {
  const parameters = Array.isArray(entry.supported_parameters) ? entry.supported_parameters : []
  const parameter = parameters.includes('reasoning_effort') ? 'reasoning_effort'
    : parameters.includes('reasoning') ? 'reasoning' : undefined
  const support = kind === 'google' ? entry.thinking : entry.reasoning
  const levels = entry.supported_reasoning_efforts ?? support?.supported_efforts ?? support?.efforts ?? entry.thinkingLevels
  const efforts = Array.isArray(levels)
    ? levels.filter(level => typeof level === 'string').slice(0, 32).map(level => level.toLowerCase()) : undefined
  if (support === false || support?.supported === false) return { enabled: false }
  if (efforts || parameter || support === true || support?.supported === true) return { enabled: true, efforts, parameter }
}

function modelCapabilities(entry, kind) {
  const capabilities = []
  if (kind === 'google') {
    if (entry.thinking === true) capabilities.push('reasoning')
    return capabilities
  }
  if (kind === 'anthropic') {
    const support = entry.capabilities
    if (support?.image_input?.supported === true) capabilities.push('imageInput')
    if (support?.thinking?.supported === true) capabilities.push('reasoning')
    if (support?.server_tools?.web_search?.supported === true) capabilities.push('webSearch')
    return capabilities
  }

  const inputs = Array.isArray(entry.architecture?.input_modalities) ? entry.architecture.input_modalities : []
  const parameters = Array.isArray(entry.supported_parameters) ? entry.supported_parameters : []
  if (inputs.includes('image')) capabilities.push('imageInput')
  if (inputs.includes('video')) capabilities.push('videoInput')
  if (entry.reasoning === true || (entry.reasoning && typeof entry.reasoning === 'object' && !Array.isArray(entry.reasoning)) ||
      parameters.includes('reasoning') || parameters.includes('reasoning_effort') || parameters.includes('include_reasoning')) {
    capabilities.push('reasoning')
  }
  if (parameters.includes('tools')) capabilities.push('tools')
  if (parameters.includes('web_search_options')) capabilities.push('webSearch')
  return capabilities
}

export async function listModels(profile, cancellation, text = chineseText) {
  const { kind, baseURL, apiKey } = profile
  const headers = { Accept: 'application/json' }
  if (kind !== 'openai-compatible' && !apiKey) throw new Error(text('请先填写 API Key。', 'Enter an API key first.', 'API キーを入力してください。'))
  if (kind === 'anthropic') {
    headers['x-api-key'] = apiKey
    headers['anthropic-version'] = '2023-06-01'
  } else if (kind === 'google') {
    headers['x-goog-api-key'] = apiKey
  } else if (apiKey) {
    headers.Authorization = `Bearer ${apiKey}`
  }

  const url = new URL(`${baseURL}/models`)
  const models = new Map()
  const timeout = AbortSignal.timeout(15000)
  const signal = cancellation ? AbortSignal.any([timeout, cancellation]) : timeout
  // Gemini and Anthropic return a server-provided cursor. Each page stays on the configured URL.
  for (let page = 0; page < 20; page += 1) {
    const response = await isolatedFetch(url, { headers, signal })
    if (!response.ok) {
      const error = new Error(text('服务商无法列出模型，可手动输入模型 ID。', 'The provider could not list models. You can enter an ID manually.', 'プロバイダからモデル一覧を取得できませんでした。ID を手動で入力できます。'))
      error.statusCode = response.status
      throw error
    }
    const data = await response.json()
    const entries = kind === 'google' ? data.models : data.data
    if (!Array.isArray(entries)) throw new Error(text('服务商返回了无法识别的模型列表，可手动输入模型 ID。', 'The provider returned an unrecognized model list. You can enter an ID manually.', 'プロバイダから受け取ったモデル一覧を読み取れませんでした。ID を手動で入力できます。'))
    for (const entry of entries) {
      if (!entry || typeof entry !== 'object') continue
      if (kind === 'google' && (!Array.isArray(entry.supportedGenerationMethods) ||
        !entry.supportedGenerationMethods.includes('generateContent'))) continue
      const rawID = kind === 'google' ? entry.name : entry.id
      if (typeof rawID !== 'string') continue
      const id = (kind === 'google' ? rawID.replace(/^models\//, '') : rawID).trim()
      if (!id || id.length > 200) continue
      const previous = models.get(id)
      const capabilities = new Set([...(previous?.capabilities ?? []), ...modelCapabilities(entry, kind)])
      const contextWindow = [entry.inputTokenLimit, entry.max_input_tokens, entry.context_length, entry.context_window]
        .find(value => Number.isSafeInteger(value) && value > 0) ?? previous?.contextWindow
      const hints = reasoningHints(entry, kind) ?? previous?.reasoningHints
      if (hints?.enabled) capabilities.add('reasoning')
      if (hints?.enabled === false) capabilities.delete('reasoning')
      models.set(id, { id, capabilities: [...capabilities], contextWindow, reasoningHints: hints })
    }

    if (kind === 'google' && data.nextPageToken) url.searchParams.set('pageToken', data.nextPageToken)
    else if (kind === 'anthropic' && data.has_more && data.last_id) url.searchParams.set('after_id', data.last_id)
    else break
  }
  return [...models.values()]
    .sort((a, b) => a.id.localeCompare(b.id))
}

function tokenUsage(part, kind) {
  const count = value => Number.isSafeInteger(value) && value >= 0 ? value : undefined
  const usage = part.totalUsage
  const compatible = kind === 'openai-compatible'
  // The compatible adapter fills missing input/output fields with zero when a usage object exists.
  const inputTokens = count(compatible ? usage.raw?.prompt_tokens : usage.inputTokens)
  const outputTokens = count(compatible ? usage.raw?.completion_tokens : usage.outputTokens)
  const reportedTotal = count(compatible ? usage.raw?.total_tokens : undefined)
  const totalTokens = reportedTotal ?? (inputTokens != null && outputTokens != null
    ? count(inputTokens + outputTokens) : undefined)
  const cacheReadTokens = count(usage.raw?.prompt_tokens_details?.cached_tokens ?? usage.inputTokenDetails?.cacheReadTokens)
  const cacheWriteTokens = count(usage.raw?.prompt_tokens_details?.cache_write_tokens ?? usage.inputTokenDetails?.cacheWriteTokens)
  const reasoningTokens = count(usage.raw?.completion_tokens_details?.reasoning_tokens ?? usage.outputTokenDetails?.reasoningTokens)
  const reportedCost = usage.raw?.cost
  const costUSD = kind === 'openai-compatible' && typeof reportedCost === 'number' &&
    Number.isFinite(reportedCost) && reportedCost >= 0 ? reportedCost : undefined
  if ([inputTokens, outputTokens, totalTokens, cacheReadTokens, cacheWriteTokens, reasoningTokens, costUSD]
    .every(value => value == null)) return undefined
  return { inputTokens, outputTokens, totalTokens, cacheReadTokens, cacheWriteTokens, reasoningTokens, costUSD }
}

async function* generationEvents(profile, model, messages, signal, includeUsage, text, reasoning, generation, onResponse) {
  const result = await prepareStream(profile, model, messages, signal, includeUsage, text, reasoning, generation, onResponse)
  let inThinkingBlock = false
  let tagBuffer = ''

  function splitTextEvents(value) {
    if (profile.kind !== 'openai-compatible' || !value) return [{ type: 'text', value }]
    tagBuffer += value
    const events = []
    while (tagBuffer) {
      if (!inThinkingBlock) {
        const start = tagBuffer.indexOf('<think>')
        if (start >= 0) {
          if (start > 0) events.push({ type: 'text', value: tagBuffer.slice(0, start) })
          tagBuffer = tagBuffer.slice(start + 7)
          inThinkingBlock = true
          continue
        }
        const keep = ['<', '<t', '<th', '<thi', '<thin', '<think'].find(value => tagBuffer.endsWith(value))
        const stable = keep ? tagBuffer.slice(0, -keep.length) : tagBuffer
        if (stable) events.push({ type: 'text', value: stable })
        tagBuffer = keep ?? ''
        break
      }

      const end = tagBuffer.indexOf('</think>')
      if (end >= 0) {
        if (end > 0) events.push({ type: 'reasoning', value: tagBuffer.slice(0, end) })
        tagBuffer = tagBuffer.slice(end + 8)
        inThinkingBlock = false
        continue
      }
      const keep = ['<', '</', '</t', '</th', '</thi', '</thin', '</think'].find(value => tagBuffer.endsWith(value))
      const stable = keep ? tagBuffer.slice(0, -keep.length) : tagBuffer
      if (stable) events.push({ type: 'reasoning', value: stable })
      tagBuffer = keep ?? ''
      break
    }
    return events
  }

  let fileIndex = 0
  for await (const part of result.fullStream) {
    if (part.type === 'file') yield binaryFile(part.file.mediaType, part.file.base64, ++fileIndex)
    if (part.type === 'raw') {
      const images = part.rawValue?.choices?.[0]?.delta?.images
      if (Array.isArray(images)) for (const image of images) {
        const url = image?.image_url?.url
        if (typeof url !== 'string') continue
        const match = /^data:(image\/[a-z]+);base64,/.exec(url)
        if (match) yield binaryFile(match[1], url.slice(match[0].length), ++fileIndex)
        else if (/^https:\/\//.test(url)) yield { type: 'text', value: url }
      }
    }
    if (part.type === 'text-delta' && part.text) {
      for (const event of splitTextEvents(part.text)) if (event.value) yield event
    }
    if (part.type === 'reasoning-delta' && part.text) yield { type: 'reasoning', value: part.text }
    if (part.type === 'error') throw part.error
    if (part.type === 'abort') signal.throwIfAborted()
    if (part.type === 'finish') {
      const usage = tokenUsage(part, profile.kind)
      if (usage) yield { type: 'usage', usage }
      if (part.finishReason === 'error') throw new Error(text('模型未能完成回复。', 'The model could not finish its reply.', 'モデルが回答を最後まで生成できませんでした。'))
    }
  }
  if (tagBuffer) yield { type: inThinkingBlock ? 'reasoning' : 'text', value: tagBuffer }
  signal.throwIfAborted()
}

// Dedicated image models use the Images API, not chat/completions. Never fetch
// returned URLs on the user's behalf or forward the provider key to a CDN.
async function* imageEvents(profile, model, messages, signal, text, onResponse) {
  const last = messages.findLast(message => message.role === 'user')?.content
  const parts = Array.isArray(last) ? last : [{ type: 'text', text: last }]
  if (parts.some(p => p.type === 'file')) throw new Error(text('图片模型只接受文字和图片。', 'Image models accept only text and images.', '画像モデルはテキストと画像のみ対応します。'))
  const prompt = parts.filter(p => p.type === 'text').map(p => p.text).join('\n')
  const images = parts.filter(p => p.type === 'image')
  const headers = profile.apiKey ? { Authorization: 'Bearer ' + profile.apiKey } : {}
  let body
  if (images.length) {
    body = new FormData()
    body.set('model', model)
    body.set('prompt', prompt)
    for (const [i, part] of images.entries()) {
      body.append(images.length > 1 ? 'image[]' : 'image', new Blob([part.image], { type: part.mediaType }), 'image-' + i + '.' + part.mediaType.split('/')[1])
    }
  } else {
    headers['Content-Type'] = 'application/json'
    body = JSON.stringify({ model, prompt })
  }
  const endpoint = images.length ? 'edits' : 'generations'
  const response = await isolatedFetch(profile.baseURL.replace(/\/$/, '') + '/images/' + endpoint, { method: 'POST', headers, body, signal })
  onResponse?.(quota(response))
  const result = await response.json().catch(() => ({}))
  if (!response.ok) throw Object.assign(new Error(result.error?.message || 'Images API HTTP ' + response.status), { statusCode: response.status })
  let index = 0
  for (const item of result.data ?? []) {
    if (item.b64_json) {
      const type = item.b64_json.startsWith('/9j/') ? 'image/jpeg' : item.b64_json.startsWith('UklGR') ? 'image/webp' : 'image/png'
      yield binaryFile(type, item.b64_json, ++index)
    } else if (typeof item.url === 'string' && /^https:\/\//.test(item.url)) yield { type: 'text', value: item.url }
  }
}

export async function* streamEvents(profile, model, messages, signal, trackUsage = false, text = chineseText, reasoning, generation, onResponse) {
  if (trackUsage && ['openai', 'openai-compatible'].includes(profile.kind) && /^gpt-image(?:-|$)/i.test(model)) {
    yield* imageEvents(profile, model, messages, signal, text, onResponse)
    return
  }
  const includeUsage = trackUsage && profile.kind === 'openai-compatible'
  let emitted = false
  try {
    for await (const event of generationEvents(profile, model, messages, signal, includeUsage, text, reasoning, generation, onResponse)) {
      emitted = true
      yield event
    }
  } catch (error) {
    // Retry only when the endpoint explicitly rejects the optional field before streaming.
    const detail = error?.responseBody ?? error?.message ?? ''
    if (!includeUsage || emitted || signal.aborted || ![400, 422].includes(error?.statusCode) ||
        !/stream_options|include_usage/i.test(detail)) throw error
    yield* generationEvents(profile, model, messages, signal, false, text, reasoning, generation, onResponse)
  }
}
