export function retryableError(error) {
  for (let current = error, depth = 0; current && depth < 5; current = current.cause, depth++) {
    if ([408, 500, 502, 503, 504].includes(current.statusCode) ||
        ['ECONNRESET', 'ECONNREFUSED', 'EPIPE', 'ETIMEDOUT', 'ENETDOWN', 'ENETUNREACH', 'EAI_AGAIN',
          'UND_ERR_SOCKET', 'UND_ERR_CONNECT_TIMEOUT'].includes(current.code) ||
        ['TimeoutError', 'NetworkError'].includes(current.name) ||
        current.statusCode == null && /fetch failed|network connection|terminated|socket closed/i.test(current.message ?? '')) return true
  }
  return false
}

export function contextLimitError(error) {
  return [400, 413, 422].includes(error?.statusCode) &&
    /context.length|context window|prompt (?:is )?too long|too many (?:input )?tokens|input.{0,30}token.{0,20}(?:limit|exceed)|maximum context/i.test(
      String(error.responseBody ?? error.message ?? '').slice(0, 4000))
}
export const chineseText = chinese => chinese

export function providerError(error, key = '', text = chineseText) {
  if (error?.name === 'TimeoutError') return text('连接超时，请检查 API 地址或稍后重试。', 'Connection timed out. Check the API URL or try again.', '接続がタイムアウトしました。API URL を確認するか、もう一度お試しください。')
  if (error?.statusCode === 401 || error?.statusCode === 403) return text('服务商拒绝了请求，请检查 API Key 和模型权限。', 'The provider rejected the request. Check the API key and model permissions.', 'プロバイダがリクエストを拒否しました。API キーとモデルの利用権限を確認してください。')
  if (error?.statusCode === 429) return text('请求达到服务商的限额，请检查额度或稍后重试。', 'The provider request limit was reached. Check your quota or try again.', 'プロバイダのリクエスト上限に達しました。使用枠を確認するか、もう一度お試しください。')
  if (error?.statusCode === 404) return text('服务商找不到该接口或模型，请检查 API URL 和模型 ID。', 'The provider could not find the endpoint or model. Check the API URL and model ID.', 'エンドポイントまたはモデルが見つかりません。API URL とモデル ID を確認してください。')
  const detail = String(error?.message || text('请求失败，请检查 API 设置。', 'The request failed. Check API Connections.', 'リクエストに失敗しました。API 接続の設定を確認してください。'))
  return (key ? detail.split(key).join('••••') : detail).slice(0, 450)
}
