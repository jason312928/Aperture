import {
  createRegistry, deriveLegacyReasoningFields, inferReasoningControls, inferReasoningMembership,
  REASONING_EFFORT_ORDER, REASONING_FORMAT_PROFILES, selectFormatWire
} from '@cherrystudio/provider-registry'
import { bundledCatalog } from '@cherrystudio/provider-registry/data'

const registry = createRegistry(bundledCatalog)
const endpoints = {
  openai: ['openai-responses', 'openai-responses'],
  anthropic: ['anthropic-messages', 'anthropic'],
  google: ['google-generate-content', 'gemini'],
  'openai-compatible': ['openai-chat-completions', 'openai-chat']
}

const providerEndpoints = new Map()
for (const [endpoint] of Object.values(endpoints)) {
  providerEndpoints.set(endpoint, registry.listProviders().flatMap(provider => {
    const config = provider.endpointConfigs?.[endpoint]
    if (!config?.baseUrl) return []
    const url = new URL(config.baseUrl)
    return [{ id: provider.id, config, origin: url.origin, path: url.pathname.replace(/\/$/, '') }]
  }).sort((a, b) => b.path.length - a.path.length))
}

// Keep the original ID for routing. Strip provider prefixes and route tags for lookup only.
function connectToRegistry({ kind, baseURL, reasoningHints: hints }, model) {
  const [endpoint, fallback] = endpoints[kind]
  const url = new URL(baseURL)
  const provider = providerEndpoints.get(endpoint).find(({ origin, path }) =>
    url.origin === origin && (url.pathname === path || url.pathname.startsWith(path + '/')))
  const name = model.split('/').at(-1).replace(/^~/, '').split(':')[0].toLowerCase()
  const familyID = /^(gpt-|gemini-|o[134](?:-|$))/.test(name)
  const preset = registry.findModel(model) ?? (familyID ? registry.findModel(name) : undefined)
  const override = provider && registry.findOverride(provider.id, model)
  const contract = override?.reasoningContracts?.[endpoint]
  const media = /(?:^|[-_.])(image|images|imagen|tts|audio|live|embedding|embeddings|realtime|video|robotics|transcribe|moderation)(?:[-_.]|$)/.test(name)
  const gpt = /^(?:gpt-(?:[5-9]|[1-9]\d+)(?:[.-]|$)|o[134](?:-|$))/.test(name)
  const gemini = /^gemini-/.test(name) && !/^gemini-[12](?:[.-]|$)/.test(name)
  const format = provider?.config.reasoningFormat
  let support = contract?.support ?? preset?.reasoning
  if (!support && !preset && !media && kind !== 'anthropic') {
    const id = familyID ? name : model
    const inferred = inferReasoningMembership(id) ? inferReasoningControls(id) : undefined
    if (inferred?.length) support = { controls: inferred, ...deriveLegacyReasoningFields(inferred) }
    else if (gpt || gemini || hints?.parameter || (hints?.enabled && (format || kind === 'openai'))) {
      support = { wireDialect: 'effort', supportedEfforts: ['low', 'medium', 'high'] }
    }
  }
  if (hints?.efforts && !media && kind !== 'anthropic' && !contract?.support) {
    support = { wireDialect: 'effort', supportedEfforts: hints.efforts }
  }
  if (hints?.enabled === false || media) support = undefined
  const defaultFormat = REASONING_FORMAT_PROFILES[format?.type ?? fallback]
  const wire = {
    ...selectFormatWire(defaultFormat, support?.wireDialect),
    ...format?.wire,
    ...contract?.wire
  }
  // An unregistered gateway can still advertise the request dialect in /models.
  const compatible = kind !== 'openai-compatible' || format || contract?.wire ||
    preset?.ownedBy === 'openai' || gpt || gemini || hints?.parameter || hints?.efforts
  if (kind === 'openai-compatible' && !format && !contract?.wire && hints?.parameter === 'reasoning') {
    wire.effort = { operations: [{ target: 'reasoning.effort', value: { source: 'effort' } }] }
    wire.off = { operations: [{ target: 'reasoning.enabled', value: { source: 'literal', value: false } }] }
    delete wire.auto
  }
  return {
    kind,
    contextWindow: override?.contextWindow ?? preset?.contextWindow,
    support, wire: compatible ? wire : { disabled: true },
    budgetWire: {
      ...selectFormatWire(defaultFormat, 'budget'),
      ...(support?.wireDialect === 'budget' ? wire : contract?.wire)
    }
  }
}

function mode(forEffort) {
  if (forEffort === 'none') return 'off'
  if (forEffort === 'auto') return 'auto'
  return 'effort'
}

function reasoningOptions(settings) {
  const { support, wire, budgetWire, kind } = settings
  if (!support || wire.disabled) return { efforts: [] }
  const fields = deriveLegacyReasoningFields(support.controls ?? [])
  const supported = support.supportedEfforts ?? fields.supportedEfforts ?? []
  const efforts = REASONING_EFFORT_ORDER.filter(effort => supported.includes(effort) &&
    settings.wire[mode(effort)]?.operations?.length)
  const limits = support.thinkingTokenLimits ?? fields.thinkingTokenLimits
  // Modern Anthropic models with adaptive thinking use effort tiers on this adapter.
  const canBudget = kind !== 'anthropic' || support.wireDialect === 'budget'
  const budget = canBudget && limits && budgetWire.effort?.operations?.some(({ value }) => value.source === 'budget')
    ? { min: limits.min, max: limits.max } : undefined
  return { efforts, budget }
}

export function modelSettings(profile, model) {
  const settings = connectToRegistry(profile, model)
  return { contextWindow: settings.contextWindow, ...reasoningOptions(settings) }
}

const compatibleNamespace = 'aperture-compatible'
export { compatibleNamespace }

function setValue(options, path, value) {
  const keys = path.split('.')
  const last = keys.pop()
  for (const key of keys) options = options[key] ??= {}
  options[last] = value
}

export function reasoningParameters(profile, model, selection) {
  if (!selection) return {}
  const settings = connectToRegistry(profile, model)
  const { efforts, budget } = reasoningOptions(settings)
  const { effort, tokens } = selection
  const customBudget = Number.isSafeInteger(tokens) && budget && tokens >= budget.min && tokens <= budget.max
  const rule = customBudget ? settings.budgetWire.effort : efforts.includes(effort) ? settings.wire[mode(effort)] : undefined
  if (!rule?.operations) return {}

  const options = {}
  for (const { target, value } of rule.operations) {
    const resolved = {
      literal: value.value,
      effort: rule.effortMap?.[effort] ?? effort,
      budget: customBudget ? tokens : rule.budget?.missing?.value
    }[value.source]
    if (resolved === undefined) continue
    // The compatible adapter already sends extra options as top-level request fields.
    const path = profile.kind === 'openai-compatible' ? target.replace(/^extra_body\./, '') : target
    setValue(options, path, resolved)
  }
  if (!Object.keys(options).length) return {}
  const namespace = profile.kind === 'openai-compatible' ? compatibleNamespace : profile.kind
  return { providerOptions: { [namespace]: options } }
}
