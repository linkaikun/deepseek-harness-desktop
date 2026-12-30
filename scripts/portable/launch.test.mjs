import { mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import process from 'node:process'
import { afterEach, expect, it } from 'vitest'
import { buildManagedBlock, mergeHomePatch, normalizeProviders } from './launch.mjs'

const scratch = []
function workspace() {
  const dir = mkdtempSync(path.join(tmpdir(), 'launch-'))
  scratch.push(dir)
  return dir
}
afterEach(() => {
  while (scratch.length) rmSync(scratch.pop(), { recursive: true, force: true })
})

const gateway = {
  id: 'intranet-vllm',
  displayName: '内网 vLLM',
  api: 'openai-completions',
  baseURL: 'http://10.0.0.5:8000/v1',
  apiKey: 'sk-secret',
  compat: { maxTokensField: 'max_tokens' },
  models: [
    { id: 'deepseek-ai/DeepSeek-R1', name: 'DeepSeek-R1', input: ['text'] },
    { id: 'deepseek-ai/DeepSeek-V4', compat: { thinkingFormat: 'deepseek' }, reasoningEfforts: { off: '', high: 'high' } },
  ],
}

it('normalizes providers and derives the env var names from the provider id', () => {
  const { providers, env } = normalizeProviders({ providers: [gateway, { ...gateway, id: 'deepseek-official', models: [{ id: 'deepseek-chat' }] }] })
  expect(env).toEqual({
    DSH_PROVIDER_INTRANET_VLLM_API_KEY: 'sk-secret',
    DSH_PROVIDER_DEEPSEEK_OFFICIAL_API_KEY: 'sk-secret',
  })
  expect(providers[0]).toMatchObject({
    provider: 'intranet-vllm',
    apiKeyEnv: 'DSH_PROVIDER_INTRANET_VLLM_API_KEY',
    api: 'openai-completions',
    baseURL: 'http://10.0.0.5:8000/v1',
    compat: { maxTokensField: 'max_tokens' },
  })
  // apiKey 不进 YAML：密钥只走环境变量。
  expect(providers[0]).not.toHaveProperty('apiKey')
  // `off: ''` 与 `off:` 同义。
  expect(providers[0].models[1].reasoningEfforts.off).toBeNull()
})

it.each([
  [{ ...gateway, id: 'Bad_ID' }, /id 必须是小写/],
  [{ ...gateway, id: 'other' }, /id 重复/],
  [{ ...gateway, api: 'grpc' }, /api 必须是/],
  [{ ...gateway, baseURL: '10.0.0.5:8000' }, /baseURL 必须是 http/],
  [{ ...gateway, models: [] }, /models 至少要有一个模型/],
  [{ ...gateway, models: [{ name: 'no id' }] }, /models\[0\]\.id 必须是非空字符串/],
])('rejects invalid provider config %j', (provider, message) => {
  expect(() => normalizeProviders({ providers: [{ ...gateway, id: 'other' }, provider] })).toThrow(message)
})

it('renders deployer-provided provider entries exactly as the dsh home patch expects', () => {
  const { providers } = normalizeProviders({ providers: [gateway] })
  const block = buildManagedBlock(providers)
  expect(block.startsWith('# >>> dsh-offline-providers v1\n')).toBe(true)
  expect(block.endsWith('# <<< dsh-offline-providers v1\n')).toBe(true)
  const lines = block.split('\n')
  // 顶层序列项 → insert 数组 → 插件实例，与 dsh 文档「由部署方提供的提供商」同形。
  expect(lines).toContain('- insert:')
  expect(lines).toContain('    - id: \'llm-pi-ai-intranet-vllm\'')
  expect(lines).toContain('      name: \'@deepseek-ai/dsh-llm-pi-ai/provider\'')
  expect(lines).toContain('        provider: \'intranet-vllm\'')
  expect(lines).toContain('        apiKeyEnv: \'DSH_PROVIDER_INTRANET_VLLM_API_KEY\'')
  expect(lines).toContain('        baseURL: \'http://10.0.0.5:8000/v1\'')
  expect(lines).toContain('          maxTokensField: \'max_tokens\'')
  expect(lines).toContain("            input: [ 'text' ]")
  // YAML 1.1 会把裸 off 解析成 false，键必须加引号；留空的档位写成 null。
  expect(lines).toContain("              'off': null")
  expect(lines).toContain('              high: \'high\'')
  expect(block).not.toContain('sk-secret')
})

it('merges into an existing home patch without touching hand-written entries', () => {
  const { providers } = normalizeProviders({ providers: [gateway] })
  const block = buildManagedBlock(providers)
  const handWritten = '- id: llm-pi-ai\n  config:\n    reasoning: high\n'
  const merged = mergeHomePatch(handWritten, block)
  expect(merged.changed).toBe(true)
  expect(merged.text.startsWith(`${handWritten}\n${block}`)).toBe(true)

  // 再合并一次：内容相同则不算改动，避免无谓的热加载。
  expect(mergeHomePatch(merged.text, block)).toEqual({ text: merged.text, changed: false })

  // 配置变化：只替换托管区块，手写条目原样保留。
  const changedBlock = block.replace('内网 vLLM', '内网网关 B')
  const replaced = mergeHomePatch(merged.text, changedBlock)
  expect(replaced.changed).toBe(true)
  expect(replaced.text.startsWith(handWritten)).toBe(true)
  expect(replaced.text).toContain('内网网关 B')
  expect(replaced.text).not.toContain('内网 vLLM')

  // 托管区块被手改过也会被覆盖回去：config/providers.jsonc 才是唯一事实来源。
  const tampered = merged.text.replace('内网 vLLM', '手改')
  expect(mergeHomePatch(tampered, block).text).toBe(merged.text)
})

it('removes the managed block when no providers are configured', () => {
  const { providers } = normalizeProviders({ providers: [gateway] })
  const handWritten = '- id: llm-pi-ai\n  config:\n    reasoning: high\n'
  const merged = mergeHomePatch(handWritten, buildManagedBlock(providers))
  const removed = mergeHomePatch(merged.text, '')
  expect(removed.changed).toBe(true)
  expect(removed.text).toBe(handWritten)
  expect(mergeHomePatch(handWritten, '')).toEqual({ text: handWritten, changed: false })
  expect(mergeHomePatch(null, '')).toEqual({ text: '', changed: false })
})

it('refuses a home patch whose managed markers are incomplete', () => {
  const { providers } = normalizeProviders({ providers: [gateway] })
  const block = buildManagedBlock(providers)
  expect(() => mergeHomePatch(block.replace('# <<< dsh-offline-providers v1', ''), block)).toThrow(/标记不完整/)
})

it('reads a JSONC config with comments and trailing commas', async () => {
  const root = workspace()
  mkdirSync(path.join(root, 'config'))
  writeFileSync(path.join(root, 'config', 'providers.jsonc'), `{
    // 内网网关
    "providers": [ { "id": "gw", "api": "openai-completions", "baseURL": "http://gw/v1", "models": [ { "id": "m", "name": "M", }, ], }, ],
  }`)
  const previous = { root: process.env.DSH_PORTABLE_ROOT, home: process.env.DSH_HOME }
  process.env.DSH_PORTABLE_ROOT = root
  process.env.DSH_HOME = path.join(root, 'home')
  try {
    const { loadProvidersConfig } = await import('./launch.mjs')
    const loaded = loadProvidersConfig(path.join(root, 'config', 'providers.jsonc'))
    expect(loaded.missing).toBe(false)
    expect(loaded.providers[0].models[0]).toEqual({ id: 'm', name: 'M' })
    expect(loadProvidersConfig(path.join(root, 'config', 'missing.jsonc')).missing).toBe(true)
  }
  finally {
    process.env.DSH_PORTABLE_ROOT = previous.root
    process.env.DSH_HOME = previous.home
  }
})

it('does not rewrite the home patch when nothing changed', () => {
  const home = workspace()
  const { providers } = normalizeProviders({ providers: [gateway] })
  const file = path.join(home, 'cordis.patch.yml')
  writeFileSync(file, buildManagedBlock(providers))
  const before = statSync(file).mtimeMs
  expect(mergeHomePatch(readFileSync(file, 'utf8'), buildManagedBlock(providers)).changed).toBe(false)
  expect(statSync(file).mtimeMs).toBe(before)
})
