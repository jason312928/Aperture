import { streamText } from '@cherrystudio/ai-core'

const isolatedFetch = (input, init) => fetch(input, { ...init, redirect: 'error' })
const chineseText = chinese => chinese

export function providerError(error, key = '', text = chineseText) {
  if (error?.name === 'TimeoutError') return text('连接超时，请检查 API 地址或稍后重试。', 'Connection timed out. Check the API URL or try again.', '接続がタイムアウトしました。API URL を確認するか、もう一度お試しください。')
  if (error?.statusCode === 401 || error?.statusCode === 403) return text('服务商拒绝了请求，请检查 API Key 和模型权限。', 'The provider rejected the request. Check the API key and model permissions.', 'プロバイダがリクエストを拒否しました。API キーとモデルの利用権限を確認してください。')
  if (error?.statusCode === 429) return text('请求达到服务商的限额，请检查额度或稍后重试。', 'The provider request limit was reached. Check your quota or try again.', 'プロバイダのリクエスト上限に達しました。使用枠を確認するか、もう一度お試しください。')
  if (error?.statusCode === 404) return text('服务商找不到该接口或模型，请检查 API URL 和模型 ID。', 'The provider could not find the endpoint or model. Check the API URL and model ID.', 'エンドポイントまたはモデルが見つかりません。API URL とモデル ID を確認してください。')
  const detail = String(error?.message || text('请求失败，请检查 API 设置。', 'The request failed. Check API Connections.', 'リクエストに失敗しました。API 接続の設定を確認してください。'))
  return (key ? detail.split(key).join('••••') : detail).slice(0, 450)
}

export function prepareStream(profile, model, messages, signal, includeUsage = false, text = chineseText) {
  const { kind, baseURL, apiKey } = profile
  if (kind !== 'openai-compatible' && !apiKey) throw new Error(text('请先填写 API Key。', 'Enter an API key first.', 'API キーを入力してください。'))
  const settings = { baseURL, apiKey, fetch: isolatedFetch }
  if (kind === 'openai-compatible') {
    settings.name = 'aperture-compatible'
    settings.includeUsage = includeUsage
  }

  return streamText(kind, settings, {
    model,
    messages,
    abortSignal: signal,
    maxRetries: 0,
    onError: () => {}
  })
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
      const capabilities = new Set([...(models.get(id) ?? []), ...modelCapabilities(entry, kind)])
      models.set(id, capabilities)
    }

    if (kind === 'google' && data.nextPageToken) url.searchParams.set('pageToken', data.nextPageToken)
    else if (kind === 'anthropic' && data.has_more && data.last_id) url.searchParams.set('after_id', data.last_id)
    else break
  }
  return [...models].map(([id, capabilities]) => ({ id, capabilities: [...capabilities] }))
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
  if (inputTokens == null && outputTokens == null && totalTokens == null) return undefined
  return { inputTokens, outputTokens, totalTokens }
}

async function* generationEvents(profile, model, messages, signal, includeUsage, text) {
  const result = await prepareStream(profile, model, messages, signal, includeUsage, text)
  for await (const part of result.fullStream) {
    if (part.type === 'text-delta' && part.text) yield { type: 'text', value: part.text }
    if (part.type === 'reasoning-delta' && part.text) yield { type: 'reasoning', value: part.text }
    if (part.type === 'error') throw part.error
    if (part.type === 'abort') signal.throwIfAborted()
    if (part.type === 'finish') {
      const usage = tokenUsage(part, profile.kind)
      if (usage) yield { type: 'usage', usage }
      if (part.finishReason === 'error') throw new Error(text('模型未能完成回复。', 'The model could not finish its reply.', 'モデルが回答を最後まで生成できませんでした。'))
    }
  }
  signal.throwIfAborted()
}

export async function* streamEvents(profile, model, messages, signal, trackUsage = false, text = chineseText) {
  const includeUsage = trackUsage && profile.kind === 'openai-compatible'
  let emitted = false
  try {
    for await (const event of generationEvents(profile, model, messages, signal, includeUsage, text)) {
      emitted = true
      yield event
    }
  } catch (error) {
    // Retry only when the endpoint explicitly rejects the optional field before streaming.
    const detail = error?.responseBody ?? error?.message ?? ''
    if (!includeUsage || emitted || signal.aborted || ![400, 422].includes(error?.statusCode) ||
        !/stream_options|include_usage/i.test(detail)) throw error
    yield* generationEvents(profile, model, messages, signal, false, text)
  }
}
