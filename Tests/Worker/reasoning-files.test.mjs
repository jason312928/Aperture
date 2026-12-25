import test from 'node:test'
import assert from 'node:assert/strict'
import { modelSettings, reasoningParameters } from '../../server/model-settings.mjs'
import { reasoningHints, streamEvents } from '../../server/providers.mjs'
import { fileOptions, replyFiles } from '../../server/reply-files.mjs'
import { fixture } from './mock-provider.mjs'

const custom = { kind: 'openai-compatible', baseURL: 'https://example.com/v1' }
const high = { effort: 'high' }
test('unlisted families, aliases, vendor-specific dialects and explicit provider limits', () => {
  const router = { ...custom, baseURL: 'https://openrouter.ai/api/v1' }
  for (const id of ['google/gemini-helium', '~google/gemini-helium-latest', 'google/gemini-helium:batch']) {
    assert.deepEqual(modelSettings(router, id).efforts, ['low', 'medium', 'high'])
    assert.equal(reasoningParameters(router, id, high).providerOptions['aperture-compatible'].reasoning.effort, 'high')
  }
  assert.equal(reasoningParameters({ ...custom, kind: 'google' }, 'gemini-helium', high).providerOptions.google.thinkingConfig.thinkingLevel, 'high')
  assert.deepEqual(modelSettings(custom, 'gpt-6.3-astra').efforts, ['none','low','medium','high','xhigh','max'])
  assert.deepEqual(modelSettings(custom, 'gpt-6.2-sol').efforts, ['low','medium','high','xhigh','max'])
  for (const id of ['gpt-image-2.6-flare', 'gemini-5-image-preview', 'gpt-6-audio', 'unknown', 'gpt-4o']) {
    assert.deepEqual(modelSettings(custom, id).efforts, [])
  }
  const hints = reasoningHints({ supported_parameters: ['reasoning_effort'], supported_reasoning_efforts: ['LOW', 'high', 'bogus'] }, custom.kind)
  const profile = { ...custom, reasoningHints: hints }
  assert.deepEqual(modelSettings(profile, 'new-brand').efforts, ['low', 'high'])
  assert.deepEqual(reasoningParameters(profile, 'new-brand', { effort: 'medium' }), {})
  assert.deepEqual(modelSettings({ ...custom, reasoningHints: { enabled: false } }, 'gpt-6.3-astra').efforts, [])
  assert.deepEqual(reasoningParameters(custom, 'gpt-6.3-astra'), {})
})

test('real compatible SDK sends effort and receives PDF, images and image-only replies', async t => {
  const local = await fixture()
  t.after(() => local.close())
  const profile = { ...custom, baseURL: local.address + '/v1', apiKey: '' }
  const messages = [{ role: 'user', content: [{ type: 'text', text: 'test' },
    { type: 'file', data: Buffer.from('%PDF-1.4'), mediaType: 'application/pdf', filename: 'file.pdf' },
    { type: 'image', image: Buffer.from('png'), mediaType: 'image/png' }] }]
  const run = (id, input) => Array.fromAsync(streamEvents(profile, id, input, AbortSignal.timeout(6000), true, undefined, high))
  await run('gpt-6.3-astra', messages)
  assert.equal(local.calls[0].body.reasoning_effort, 'high')
  assert.equal(local.calls[0].body.messages[0].content[1].file.filename, 'file.pdf')
  assert.equal(local.calls[0].body.messages[0].content[2].type, 'image_url')
  for (const id of ['gpt-image-2.6-flare','mock-image-chat']) {
    const events = await run(id, [{ role: 'user', content: 'draw' }])
    assert.equal(JSON.parse(events.find(e => e.type === 'file').value).base64, 'aW1hZ2U=')
  }
})

test('file blocks spanning arbitrary stream boundaries preserve ordinary Markdown', async () => {
  const prompt = fileOptions([{ role: 'user', content: '帮我生成一个第一行只有一个1的excel' }])
  assert.match(prompt.system, /aperture-file/)
  const spec = '{"name":"1.xlsx","rows":[[1]]}'
  const text = 'ok\n```aperture-file\n' + spec + '\n```\n```js\ntest\n```'
  const events = await Array.fromAsync(replyFiles([...text].map(value => ({ type: 'text', value }))))
  assert.equal(events.filter(e => e.type === 'text').map(e => e.value).join(''), 'ok\n\n```js\ntest\n```')
  assert.equal(events.find(e => e.type === 'file').value, spec)
})
