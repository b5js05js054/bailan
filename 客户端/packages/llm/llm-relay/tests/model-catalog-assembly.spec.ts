/** Source-plane Loader composition from relay HTTP metadata to the GUI catalog and model request. */
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer, type Server } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { afterEach, describe, expect, it } from 'vitest'
import { Context, Service } from '@deepseek-ai/cordis'
import Loader, { type ModuleLoaderV2 } from '@deepseek-ai/cordis-plugin-loader'
import Include from '@deepseek-ai/cordis-plugin-include'
import LlmRuntime, { createUserMessage, ReasoningEffortId, type StreamChunk } from '@deepseek-ai/dsh-llm'
import { buildModelCatalog } from '@deepseek-ai/dsh-api-session-controller'
import * as LlmRelay from '../src/index.ts'

class FixtureLicense extends Service {
  constructor(ctx: Context) { super(ctx, 'relayLicense') }

  getCredentials() {
    return Promise.resolve({ token: 'catalog-test-token', cardKey: 'fixture-card', deviceId: 'fixture-device' })
  }
}

interface ModelListing {
  object: string
  data: Array<Record<string, unknown>>
}

const selection = { provider: 'relay', model: 'gpt-6.2-astra-fuli', reasoningEffort: ReasoningEffortId('xhigh') }
const sse = [
  '{"choices":[{"delta":{"role":"assistant","content":""},"index":0,"finish_reason":null}]}',
  '{"choices":[{"delta":{"content":"catalog reply"},"index":0,"finish_reason":null}]}',
  '{"choices":[{"delta":{},"index":0,"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":2}}',
  '[DONE]',
]

let context: Context | undefined
let root: string | undefined
let server: Server | undefined

afterEach(async () => {
  try {
    await context?.fiber.dispose()
  } finally {
    context = undefined
    server?.closeAllConnections()
    if (server !== undefined) await new Promise<void>((resolve, reject) => {
      server!.close(error => error === undefined ? resolve() : reject(error))
    })
    server = undefined
    if (root !== undefined) await rm(root, { recursive: true, force: true })
    root = undefined
  }
})

async function loadComposition(listing: ModelListing, listingStatus = 200) {
  const requests: Array<{ url: string; authorization: string | undefined; body: string }> = []
  server = createServer((request, response) => {
    const body: Buffer[] = []
    request.on('data', (chunk: Buffer) => body.push(chunk))
    request.on('end', () => {
      requests.push({ url: request.url ?? '', authorization: request.headers.authorization, body: Buffer.concat(body).toString() })
      if (request.headers.authorization !== 'Bearer catalog-test-token') {
        response.writeHead(401).end('{}')
      } else if (request.url === '/v1/models') {
        response.writeHead(listingStatus, { 'content-type': 'application/json' }).end(JSON.stringify(listing))
      } else if (request.url === '/v1/chat/completions') {
        response.writeHead(200, { 'content-type': 'text/event-stream' })
        response.end(sse.map(event => `data: ${event}\n\n`).join(''))
      } else {
        response.writeHead(404).end('{}')
      }
    })
  })
  const listener = server
  await new Promise<void>((resolve, reject) => {
    listener.once('error', reject)
    listener.listen(0, '127.0.0.1', resolve)
  })
  const address = listener.address()
  if (address === null || typeof address === 'string') throw new Error('Fixture server has no TCP address')
  const relayURL = `http://127.0.0.1:${String(address.port)}`
  root = await mkdtemp(join(tmpdir(), 'dsh-relay-model-catalog-'))
  const configPath = join(root, 'cordis.yml')
  const yaml = await readFile(new URL('./fixtures/model-catalog/cordis.yml', import.meta.url), 'utf8')
  await writeFile(configPath, yaml.replace('RELAY_URL', relayURL))

  const ctx = new Context()
  context = ctx
  ctx.baseUrl = pathToFileURL(root).href + '/'
  await ctx.plugin(Loader)
  ctx.loader.builtins.include = Include
  // Keep workspace modules in Vitest's source plane, as in the pi-ai Loader tests.
  const modules = new Map<string, unknown>([
    ['@deepseek-ai/dsh-llm', LlmRuntime],
    ['test:relay-license', FixtureLicense],
    ['@deepseek-ai/dsh-llm-relay', LlmRelay],
  ])
  const internal: ModuleLoaderV2 = {
    version: 'v2',
    loadCache: new Map(),
    async import(specifier: string) {
      if (!modules.has(specifier)) throw new Error(`Unexpected Loader import: ${specifier}`)
      return modules.get(specifier)
    },
    register(): never { throw new Error('Unexpected module hook registration') },
    getOrCreateModuleJob(): never { throw new Error('Unexpected module job creation') },
    resolveSync(): never { throw new Error('Unexpected synchronous module resolution') },
    load(): never { throw new Error('Unexpected module load') },
  }
  ctx.loader.internal = internal
  await ctx.loader.create({ name: 'cordis:include', config: { path: pathToFileURL(configPath).href } })
  await ctx.loader.await()
  expect(ctx.get('llm')).toBeInstanceOf(LlmRuntime)
  expect(ctx.llm.listProviders()).toEqual([{ id: 'relay', name: 'DevinHub' }])
  return { ctx, requests }
}

async function modelListing(): Promise<ModelListing> {
  return JSON.parse(await readFile(new URL('./fixtures/model-catalog/models.json', import.meta.url), 'utf8')) as ModelListing
}

describe('relay model catalog real Loader composition', () => {
  it.each(['name', 'label'] as const)('keeps the backend %s, badge, Xhigh and ASCII request ID across real consumers', async (field) => {
    const listing = await modelListing()
    if (field === 'label') {
      listing.data[0]!.label = listing.data[0]!.name
      delete listing.data[0]!.name
    }
    const { ctx, requests } = await loadComposition(listing)
    const [models, resolved, catalog] = await Promise.all([
      ctx.llm.listModels('relay'),
      ctx.llm.resolveModelInfo('relay', 'gpt-6.2-astra-fuli'),
      buildModelCatalog(ctx, selection),
    ])
    expect(models).toHaveLength(1)
    expect(models[0]).toMatchObject({ provider: 'relay', id: 'gpt-6.2-astra-fuli', name: 'GPT-6.2 Astra · 福利', badge: '×1.3' })
    expect(resolved).toMatchObject({
      provider: 'relay', id: 'gpt-6.2-astra-fuli', name: 'GPT-6.2 Astra · 福利', badge: '×1.3',
      context: { contextWindow: 1050000 },
      reasoning: { efforts: [{ id: 'low', name: 'Low' }, { id: 'high', name: 'High' }, { id: 'xhigh', name: 'Xhigh' }] },
    })
    expect(catalog).toEqual({
      default: selection, routableProviders: ['relay'], failures: [],
      groups: [{ id: 'relay', name: 'DevinHub', models: [{
        id: 'gpt-6.2-astra-fuli', name: 'GPT-6.2 Astra · 福利', badge: '×1.3',
        reasoning: { efforts: [{ id: 'low', name: 'Low' }, { id: 'high', name: 'High' }, { id: 'xhigh', name: 'Xhigh' }] },
      }] }],
    })
    expect(requests.filter(request => request.url === '/v1/models')).toHaveLength(1)

    const chunks: StreamChunk[] = []
    for await (const chunk of ctx.llm.stream({
      ...selection,
      messages: [createUserMessage({ content: [{ type: 'text', text: 'hello' }], source: { kind: 'user' } })],
    })) chunks.push(chunk)
    expect(chunks.filter(chunk => chunk.type === 'text-delta').map(chunk => chunk.text).join('')).toBe('catalog reply')
    expect(chunks).toContainEqual(expect.objectContaining({ type: 'finish', reason: { kind: 'stop' } }))
    const chats = requests.filter(request => request.url === '/v1/chat/completions')
    expect(chats).toHaveLength(1)
    expect(chats[0]!.authorization).toBe('Bearer catalog-test-token')
    const body: Record<string, unknown> = JSON.parse(chats[0]!.body)
    expect(body).toMatchObject({ model: 'gpt-6.2-astra-fuli', reasoning_effort: 'xhigh', stream: true })
    expect(body.model).toMatch(/^[\x20-\x7e]+$/)
    expect(body.model).not.toContain('@')
    expect(requests.filter(request => request.url === '/v1/models')).toHaveLength(1)
  })

  it.each([
    { title: 'missing display name and billing', entry: { id: 'relay-plain' }, name: 'relay-plain', badge: undefined },
    { title: 'zero ratio', entry: { id: 'relay-free', name: 'Free Model', ratio: 0, free: false }, name: 'Free Model', badge: 'Free' },
  ])('projects $title without inventing billing or changing identity', async ({ entry, name, badge }) => {
    const { ctx } = await loadComposition({ object: 'list', data: [entry] })
    const catalog = await buildModelCatalog(ctx, { provider: 'relay', model: entry.id })
    expect(catalog.failures).toEqual([])
    expect(catalog.groups).toHaveLength(1)
    expect(catalog.groups[0]!.models).toHaveLength(1)
    const model = catalog.groups[0]!.models[0]!
    expect(model.id).toBe(entry.id)
    expect(model.name).toBe(name)
    if (badge === undefined) expect(model).not.toHaveProperty('badge')
    else expect(model.badge).toBe(badge)
  })

  it('isolates a failed relay listing in the real GUI catalog', async () => {
    const { ctx, requests } = await loadComposition(await modelListing(), 503)
    expect(await buildModelCatalog(ctx, selection)).toEqual({
      default: selection, routableProviders: [], groups: [],
      failures: [{ id: 'relay', name: 'DevinHub', message: 'llm-relay: model listing failed (HTTP 503)' }],
    })
    expect(requests.map(request => request.url)).toEqual(['/v1/models'])
  })

  it('removes the provider route and GUI models when the Loader-owned relay fiber unloads', async () => {
    const { ctx } = await loadComposition(await modelListing())
    expect((await buildModelCatalog(ctx, selection)).routableProviders).toEqual(['relay'])
    const entry = [...ctx.loader.entries()].find(candidate => candidate.options.id === 'llm-relay')
    if (entry?.fiber === undefined) throw new Error('Relay Loader entry did not mount')
    await entry.fiber.dispose()
    expect(ctx.llm.listProviders()).toEqual([])
    expect(ctx.llm.listConfigurableProviders()).toEqual([])
    expect(await buildModelCatalog(ctx, selection)).toEqual({
      default: selection, routableProviders: [], groups: [], failures: [],
    })
  })
})
