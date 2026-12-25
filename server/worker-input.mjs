// Each JSON header ends in LF. Parts carrying byteLength are followed by their
// raw bytes, in message and part order. JSON-only requests use the same framing.
export async function readRequests(input, receive) {
  let line = []
  let request
  let attachments = []
  let index = 0
  let written = 0

  for await (const chunk of input) {
    let offset = 0
    while (offset < chunk.length) {
      if (!request) {
        const newline = chunk.indexOf(10, offset)
        if (newline === -1) {
          line.push(chunk.subarray(offset))
          break
        }
        const last = chunk.subarray(offset, newline)
        request = JSON.parse((line.length ? Buffer.concat([...line, last]) : last).toString('utf8'))
        line = []
        offset = newline + 1
        attachments = (request.messages ?? []).flatMap(message => (message.parts ?? []).filter(part => part.byteLength != null))
        let size = 0
        for (const part of attachments) {
          if (!Number.isSafeInteger(part.byteLength) || part.byteLength <= 0 ||
              part.byteLength > 16 * 1024 * 1024) throw new Error('Invalid attachment length')
          size += part.byteLength
        }
        if (size > 48 * 1024 * 1024) throw new Error('Attachment payload exceeds the request limit')
        index = 0
      }

      while (offset < chunk.length && index < attachments.length) {
        const part = attachments[index]
        const count = Math.min(part.byteLength - written, chunk.length - offset)
        part.data ??= Buffer.allocUnsafe(part.byteLength)
        chunk.copy(part.data, written, offset, offset + count)
        offset += count
        written += count
        if (written === part.byteLength) {
          index++
          written = 0
        }
      }

      if (index === attachments.length) {
        receive(request)
        request = undefined
      }
    }
  }
  if (request || line.length) throw new Error('Incomplete worker request')
}
