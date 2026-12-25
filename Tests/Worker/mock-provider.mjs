import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'

export async function fixture() {
  const calls = []
  const server = createServer(async (request, response) => {
    const url = new URL(request.url, 'http://127.0.0.1')
    if (url.pathname === '/search') {
      calls.push({ search: url.searchParams.get('q') })
      response.setHeader('Content-Type', 'application/json')
      response.end(JSON.stringify({ results: [
        { url: 'https://example.com/references', title: 'Reference &amp; guide', content: 'Relevant evidence.' },
        { url: 'http://127.0.0.1/ignored', title: 'Private URL', content: 'Ignored.' }
      ] }))
      return
    }
    if (url.pathname.endsWith('/models')) {
      response.setHeader('Content-Type', 'application/json')
      response.end(JSON.stringify({ data: [{ id: 'fixture-model' }, { id: 'fixture-alternate' }] }))
      return
    }
    const input = []
    for await (const chunk of request) input.push(chunk)
    const body = JSON.parse(Buffer.concat(input).toString('utf8') || '{}')
    calls.push({ path: url.pathname, body })
    if (url.pathname.endsWith('/images/generations')) {
      response.setHeader('Content-Type', 'application/json')
      response.end(JSON.stringify({ data: [{ b64_json: 'aW1hZ2U=' }] }))
      return
    }
    if (url.pathname.endsWith('/responses/input_tokens')) {
      response.setHeader('Content-Type', 'application/json')
      response.end(JSON.stringify({ input_tokens: 42 }))
      return
    }
    if (url.pathname.endsWith('/chat/completions')) {
      if (body.messages.some(message => String(message.content).startsWith('slow fixture'))) {
        await new Promise(resolve => setTimeout(resolve, 6500))
      }
      response.writeHead(200, {
        'Content-Type': 'text/event-stream',
        'x-ratelimit-remaining-requests': '28',
        'x-ratelimit-remaining-tokens': '10240'
      })
      const envelope = { id: 'chatcmpl-test', object: 'chat.completion.chunk', created: 1800000000, model: body.model }
      const send = data => response.write('data: ' + JSON.stringify({ ...envelope, ...data }) + '\n\n')
      const text = body.messages.some(message => typeof message.content === 'string' && message.content.includes('[1]'))
        ? 'Mock reply with evidence [1].' : 'Mock reply from ' + body.model + '.'
      if (body.model === 'mock-reply-file') {
        const content = ['```aperture-file', '{"name":"1.xlsx","rows":[[1]]}', '```'].join('\n')
        send({ choices: [{ index: 0, delta: { role: 'assistant', content }, finish_reason: null }] })
      } else if (body.model === 'mock-image-chat') {
        send({ choices: [{ index: 0, delta: { images: [{ image_url: { url: 'data:image/png;base64,aW1hZ2U=' } }] }, finish_reason: null }] })
      } else send({ choices: [{ index: 0, delta: { role: 'assistant', content: text }, finish_reason: null }] })
      send({ choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] })
      if (body.stream_options?.include_usage) {
        send({ choices: [], usage: {
          prompt_tokens: 80, completion_tokens: 30, total_tokens: 110,
          prompt_tokens_details: { cached_tokens: 15 },
          completion_tokens_details: { reasoning_tokens: 9 }, cost: 0.00123
        } })
      }
      response.end('data: [DONE]\n\n')
      return
    }
    response.writeHead(404, { 'Content-Type': 'application/json' }).end(JSON.stringify({ error: { message: 'Not found' } }))
  })
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
  const address = 'http://127.0.0.1:' + server.address().port
  return { address, calls, close: () => server.close() }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const local = await fixture()
  console.log(local.address)
}
