import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { createInterface } from 'node:readline'
import { test } from 'node:test'
import { publicWebURL } from '../../server/web-search.mjs'
import { contextLimitError, retryableError } from '../../server/providers.mjs'
import { fixture } from './mock-provider.mjs'

test('web URLs reject local, credential-bearing and non-web addresses', () => {
  assert.equal(publicWebURL('https://example.com/path#heading')?.href, 'https://example.com/path')
  assert.equal(publicWebURL('https://8.8.8.8/')?.href, 'https://8.8.8.8/')
  for (const link of ['file:///etc/hosts', 'http://127.0.0.1', 'http://2130706433',
    'http://[::1]', 'http://[::ffff:7f00:1]', 'http://192.168.4.1', 'http://user@example.org',
    'https://example.org:3443', 'http://host.internal']) assert.equal(publicWebURL(link), undefined)
})

test('retry only transient failures and identify context limits', () => {
  assert.equal(retryableError({ cause: { code: 'ECONNRESET' } }), true)
  assert.equal(retryableError({ statusCode: 429 }), false)
  assert.equal(contextLimitError({ statusCode: 400, responseBody: 'maximum context length exceeded' }), true)
  assert.equal(contextLimitError({ statusCode: 400, responseBody: 'invalid temperature' }), false)
})

test('worker passes generation settings, search citations, token counts and usage', { timeout: 15_000 }, async t => {
  const local = await fixture()
  t.after(() => local.close())
  const worker = spawn(process.execPath, [new URL('../../server/worker.mjs', import.meta.url).pathname])
  t.after(() => worker.kill())
  const events = createInterface({ input: worker.stdout })
  const connection = { kind: 'openai-compatible', baseURL: local.address + '/v1', apiKey: '' }
  const messages = [{ role: 'user', content: 'Find documented evidence.' }]
  const run = async (body, attachments = []) => {
    const data = []
    const listener = line => {
      const event = JSON.parse(line)
      if (event.id !== body.id) return
      data.push(event)
      if (event.type === 'done' || event.type === 'error') events.emit(body.id)
    }
    events.on('line', listener)
    try {
      const done = once(events, body.id)
      worker.stdin.write(JSON.stringify({ profile: connection, model: 'fixture-model', messages, ...body }) + '\n')
      for (const bytes of attachments) {
        // Deliberately split payloads between writes, including bytes that look like protocol delimiters.
        worker.stdin.write(bytes.subarray(0, 2))
        worker.stdin.write(bytes.subarray(2))
      }
      await done
      return data
    } finally { events.off('line', listener) }
  }
  const chat = await run({
    id: 'chat', operation: 'chat', options: {
      search: { engine: 'searxng', endpoint: local.address },
      generation: { temperature: 0.4, topP: 0.85, maxOutputTokens: 321, stopSequences: ['END'],
        system: 'System instruction', customJSON: '{"seed":73}' }
    }
  })
  assert.equal(chat.at(-1).type, 'done', JSON.stringify(chat))
  assert.equal(chat[0].type, 'searching')
  assert.deepEqual(chat.find(event => event.type === 'sources').sources.map(source => source.title), ['Reference & guide'])
  assert.match(chat.find(event => event.type === 'text').value, /evidence \[1\]/)
  const usage = chat.find(event => event.type === 'usage').usage
  assert.equal(usage.inputTokens, 80)
  assert.equal(usage.cacheReadTokens, 15)
  assert.equal(usage.reasoningTokens, 9)
  assert.equal(chat.find(event => event.type === 'telemetry').telemetry.remainingRequests, 28)
  const transmitted = local.calls.find(call => call.path?.endsWith('completions')).body
  assert.equal(transmitted.temperature, 0.4)
  assert.equal(transmitted.top_p, 0.85)
  assert.deepEqual(transmitted.stop, ['END'])
  assert.equal(transmitted.seed, 73)
  assert.equal(transmitted.max_tokens ?? transmitted.max_completion_tokens, 321)
  assert.equal(transmitted.messages[0].content, 'System instruction')
  const fileReply = await run({ id: 'workbook', operation: 'chat', model: 'mock-reply-file',
    messages: [{ role: 'user', content: '给我生成一个第一行只有一个1的excel' }] })
  assert.equal(fileReply.at(-1).type, 'done', JSON.stringify(fileReply))
  assert.deepEqual(JSON.parse(fileReply.find(e => e.type === 'file').value), { name: '1.xlsx', rows: [[1]] })
  assert.equal(fileReply.some(e => e.type === 'text'), false)
  assert.match(local.calls.at(-1).body.messages[0].content, /aperture-file/)
  const image = Buffer.from([0, 10, 255, 13, 65])
  const pdf = Buffer.from('%PDF-1.4\nFixture')
  const binaryMessages = [{ role: 'user', parts: [
    { type: 'text', text: 'Inspect the attachments.' },
    { type: 'image', mediaType: 'image/png', byteLength: image.length },
    { type: 'file', mediaType: 'application/pdf', filename: 'fixture.pdf', byteLength: pdf.length }
  ] }]
  const [count, settings] = await Promise.all([
    run({ id: 'tokens', operation: 'countTokens', profile: { ...connection, kind: 'openai' }, messages: binaryMessages }, [image, pdf]),
    run({ id: 'settings', operation: 'modelSettings' })
  ])
  assert.equal(count.at(-1).count, 42)
  assert.equal(settings.at(-1).type, 'done')
  const tokenRequest = local.calls.find(call => call.path?.endsWith('input_tokens')).body
  assert.equal(tokenRequest.input[0].content[1].image_url, 'data:image/png;base64,' + image.toString('base64'))
  assert.equal(tokenRequest.input[0].content[2].file_data, 'data:application/pdf;base64,' + pdf.toString('base64'))

  const attachedChat = await run({ id: 'binary-chat', operation: 'chat', messages: binaryMessages.slice().map(message => ({
    ...message, parts: message.parts.slice(0, 2)
  })) }, [image])
  assert.equal(attachedChat.at(-1).type, 'done', JSON.stringify(attachedChat))
  const chatRequest = local.calls.findLast(call => call.path?.endsWith('completions')).body
  assert.equal(chatRequest.messages[0].content[1].image_url.url, 'data:image/png;base64,' + image.toString('base64'))
})
