function base64(part) {
  return Buffer.isBuffer(part.data) ? part.data.toString('base64') : part.data
}

function fileData(part) {
  return 'data:' + part.mediaType + ';base64,' + base64(part)
}

function openAIContent(message) {
  if (message.role === 'assistant') return message.content ?? ''
  return (message.parts ?? [{ type: 'text', text: message.content }]).map(part => {
    if (part.type === 'image') return { type: 'input_image', image_url: fileData(part), detail: 'auto' }
    if (part.type === 'file') return { type: 'input_file', file_data: fileData(part), filename: part.filename }
    return { type: 'input_text', text: part.text }
  })
}

function anthropicContent(message) {
  if (!message.parts) return message.content
  return message.parts.map(part => {
    if (part.type === 'text') return { type: 'text', text: part.text }
    return { type: part.type === 'image' ? 'image' : 'document',
      source: { type: 'base64', media_type: part.mediaType, data: base64(part) } }
  })
}

function geminiContent(message) {
  return (message.parts ?? [{ type: 'text', text: message.content }]).map(part =>
    part.type === 'text' ? { text: part.text } : { inlineData: { mimeType: part.mediaType, data: base64(part) } })
}

export async function countTokens({ kind, baseURL, apiKey }, model, messages, system, signal) {
  const headers = { 'Content-Type': 'application/json' }
  let path, body, resultKey
  if (kind === 'openai') {
    path = '/responses/input_tokens'
    headers.Authorization = 'Bearer ' + apiKey
    body = { model, instructions: system, input: messages.map(message => ({ role: message.role, content: openAIContent(message) })) }
    resultKey = 'input_tokens'
  } else if (kind === 'anthropic') {
    path = '/messages/count_tokens'
    headers['x-api-key'] = apiKey
    headers['anthropic-version'] = '2023-06-01'
    body = { model, system, messages: messages.map(message => ({ role: message.role, content: anthropicContent(message) })) }
    resultKey = 'input_tokens'
  } else if (kind === 'google') {
    path = '/models/' + encodeURIComponent(model.replace(/^models\//, '')) + ':countTokens'
    headers['x-goog-api-key'] = apiKey
    body = { generateContentRequest: {
      model: 'models/' + model.replace(/^models\//, ''),
      systemInstruction: system ? { parts: [{ text: system }] } : undefined,
      contents: messages.map(message => ({
        role: message.role === 'assistant' ? 'model' : 'user', parts: geminiContent(message)
      }))
    } }
    resultKey = 'totalTokens'
  } else {
    return undefined
  }
  const response = await fetch(baseURL + path, { method: 'POST', redirect: 'error', headers, signal, body: JSON.stringify(body) })
  if (!response.ok) {
    await response.body?.cancel()
    if ([400, 404, 405, 415, 422, 501].includes(response.status)) return undefined
    const error = new Error('Token count request failed')
    error.statusCode = response.status
    throw error
  }
  const count = (await response.json())[resultKey]
  return Number.isSafeInteger(count) && count >= 0 ? count : undefined
}
