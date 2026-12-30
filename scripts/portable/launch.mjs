#!/usr/bin/env node
// DSH Tauri 离线便携包的跨平台启动器（单文件、零依赖，随包用 Electron 的 Node 模式执行）。
//
// 做四件事：
//   1. 读取 <包根>/config/providers.jsonc，把提供商幂等写入 `$DSH_HOME/cordis.patch.yml`
//      （home patch，对这台机器上的全部档案生效；条目形态见 dsh 文档「由部署方提供的提供商」）。
//   2. 把每个提供商的 apiKey 以 apiKeyEnv 指名的环境变量导出——这是 dsh 文档唯一明确支持的
//      免存密钥方式（`.credentials.yaml` 的格式未公开，这里不去碰）。
//   3. 以正常模式拉起桌面主程序。必须清掉 ELECTRON_RUN_AS_NODE，否则窗口进程会跑成 Node。
//   4. Windows 下复刻 NSIS 安装器的 icacls 授权：Electron 的 AppContainer 渲染进程需要对
//      runtime/ 的读执行权限，用户目录继承的 ACL 没有这一项，窗口出现前就会 STATUS_BREAKPOINT。
//
// 用法：
//   launch.mjs                 预置配置并启动
//   launch.mjs --apply-only    只预置配置，不启动（排错 / CI 自检）
//   launch.mjs --dry-run       只打印将要写入的 YAML 与环境变量名，不落盘
//   launch.mjs --foreground    前台运行主程序（继承 stdio，便于看日志）
//
// 环境变量：DSH_PORTABLE_ROOT（包根，默认取本文件所在目录）、DSH_HOME（数据目录，默认 ~/.dsh）、
//          DSH_PORTABLE_BINARY（主程序路径，默认按平台布局推导）。
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { homedir, platform } from 'node:os'
import path from 'node:path'
import process from 'node:process'
import { spawn, spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'

const MARKER_BEGIN = '# >>> dsh-offline-providers v1'
const MARKER_END = '# <<< dsh-offline-providers v1'
const PROVIDER_PLUGIN = '@deepseek-ai/dsh-llm-pi-ai/provider'
const ALLOWED_APIS = ['openai-completions', 'openai-responses', 'anthropic-messages', 'google-generative-ai']
// 字段表与 dsh-llm-pi-ai 的配置参考一致；未列出的键会被 schema 拒绝，所以宁缺勿滥。
const PROVIDER_FIELDS = [
  'displayName', 'apiKeyEnv', 'api', 'baseURL', 'reasoning', 'defaultInput', 'defaultContextWindow',
  'defaultMaxTokens', 'compat', 'retryPolicy', 'headers', 'requestImageMaxDimension',
  'requestImagePixelBudget', 'requestImageMaxBytes', 'thinkingTokenBudgetField', 'vllmPriority', 'cacheRetention',
]
const MODEL_FIELDS = ['name', 'input', 'reasoningEfforts', 'compat', 'contextWindow', 'maxTokens']
// YAML 1.1 会把这些裸键解析成布尔 / null，键名命中时一律加引号。
const AMBIGUOUS_KEYS = new Set(['y', 'yes', 'n', 'no', 'true', 'false', 'on', 'off', 'null', '~'])

// 校验失败一律抛错，由入口统一转成一行友好提示 + 退出码 1；纯函数保持可测。
class LaunchError extends Error {}

function fail(message) {
  throw new LaunchError(message)
}

function reportAndExit(message) {
  console.error(`[DSH Offline] ${message}`)
  process.exit(1)
}

/** 与 scripts/bundle-metadata.mjs 的 stripJsonc 同源：去注释与尾随逗号，保留字符串内容。 */
function stripJsonc(raw) {
  let out = ''
  let inString = false
  for (let i = 0; i < raw.length; i += 1) {
    const char = raw[i]
    if (inString) {
      out += char
      if (char === '\\') {
        out += raw[i + 1] ?? ''
        i += 1
      }
      else if (char === '"') {
        inString = false
      }
      continue
    }
    if (char === '"') {
      inString = true
      out += char
      continue
    }
    if (char === '/' && raw[i + 1] === '/') {
      while (i < raw.length && raw[i] !== '\n')
        i += 1
      continue
    }
    if (char === '/' && raw[i + 1] === '*') {
      i += 2
      while (i + 1 < raw.length && !(raw[i] === '*' && raw[i + 1] === '/'))
        i += 1
      i += 1
      continue
    }
    if (char === ',') {
      let next = i + 1
      while (next < raw.length && /\s/.test(raw[next]))
        next += 1
      if (raw[next] === '}' || raw[next] === ']')
        continue
    }
    out += char
  }
  return out
}

function isPlainObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function envVarNameFor(id) {
  return `DSH_PROVIDER_${id.toUpperCase().replace(/[^A-Z0-9]/g, '_')}_API_KEY`
}

/** 校验并归一化 config/providers.jsonc；返回提供商数组与需要导出的环境变量。 */
export function normalizeProviders(config, source = 'config/providers.jsonc') {
  if (!isPlainObject(config))
    fail(`${source} 顶层必须是一个对象`)
  const list = config.providers
  if (!Array.isArray(list))
    fail(`${source} 缺少 providers 数组`)
  const seen = new Set()
  const env = {}
  const providers = list.map((raw, index) => {
    const at = `${source} providers[${index}]`
    if (!isPlainObject(raw))
      fail(`${at} 必须是对象`)
    const { id } = raw
    if (typeof id !== 'string' || !/^[a-z][a-z0-9._-]*$/.test(id))
      fail(`${at}.id 必须是小写字母开头、仅含小写字母/数字/./-/_ 的字符串（Provider ID 一经使用不可更改），收到 ${JSON.stringify(id)}`)
    if (seen.has(id))
      fail(`${at}.id 重复：${id}`)
    seen.add(id)
    if (!Array.isArray(raw.models) || raw.models.length === 0)
      fail(`${at}.models 至少要有一个模型`)
    if (!ALLOWED_APIS.includes(raw.api))
      fail(`${at}.api 必须是 ${ALLOWED_APIS.join(' | ')} 之一，收到 ${JSON.stringify(raw.api)}`)
    if (typeof raw.baseURL !== 'string' || !/^https?:\/\//.test(raw.baseURL))
      fail(`${at}.baseURL 必须是 http(s) 地址，收到 ${JSON.stringify(raw.baseURL)}`)

    const unknown = Object.keys(raw).filter(key => !['id', 'apiKey', 'models'].includes(key) && !PROVIDER_FIELDS.includes(key))
    if (unknown.length > 0)
      console.warn(`[DSH Offline] 忽略 ${at} 的未知字段：${unknown.join(', ')}`)

    const apiKeyEnv = typeof raw.apiKeyEnv === 'string' && raw.apiKeyEnv.length > 0 ? raw.apiKeyEnv : envVarNameFor(id)
    if (typeof raw.apiKey === 'string' && raw.apiKey.length > 0)
      env[apiKeyEnv] = raw.apiKey

    const provider = { provider: id, apiKeyEnv, api: raw.api, baseURL: raw.baseURL }
    for (const key of PROVIDER_FIELDS) {
      if (key !== 'apiKeyEnv' && raw[key] !== undefined)
        provider[key] = raw[key]
    }
    provider.models = raw.models.map((model, modelIndex) => {
      const modelAt = `${at}.models[${modelIndex}]`
      if (!isPlainObject(model) || typeof model.id !== 'string' || model.id.length === 0)
        fail(`${modelAt}.id 必须是非空字符串`)
      const modelUnknown = Object.keys(model).filter(key => key !== 'id' && !MODEL_FIELDS.includes(key))
      if (modelUnknown.length > 0)
        console.warn(`[DSH Offline] 忽略 ${modelAt} 的未知字段：${modelUnknown.join(', ')}`)
      const entry = { id: model.id }
      for (const key of MODEL_FIELDS) {
        if (model[key] === undefined)
          continue
        // `off: ''` 与 `off:` 同义：留空即不发送任何值。
        entry[key] = key === 'reasoningEfforts' && isPlainObject(model[key])
          ? Object.fromEntries(Object.entries(model[key]).map(([level, value]) => [level, value === '' ? null : value]))
          : model[key]
      }
      return entry
    })
    return provider
  })
  return { providers, env }
}

export function loadProvidersConfig(file) {
  if (!existsSync(file))
    return { providers: [], env: {}, file, missing: true }
  let parsed
  try {
    parsed = JSON.parse(stripJsonc(readFileSync(file, 'utf8').replace(/^\uFEFF/, '')))
  }
  catch (error) {
    fail(`${file} 不是合法的 JSON/JSONC：${error.message}`)
  }
  return { ...normalizeProviders(parsed, file), file, missing: false }
}

// ---- 最小 YAML 发射器：只覆盖本脚本产出的形状（映射 / 标量数组 / 映射数组）。----

function yamlKey(key) {
  const name = String(key)
  return /^[A-Za-z_][A-Za-z0-9_-]*$/.test(name) && !AMBIGUOUS_KEYS.has(name.toLowerCase()) ? name : `'${name.replace(/'/g, '\'\'')}'`
}

function yamlScalar(value) {
  if (value === null || value === undefined)
    return 'null'
  if (typeof value === 'boolean')
    return value ? 'true' : 'false'
  if (typeof value === 'number') {
    if (!Number.isFinite(value))
      fail(`YAML 不支持非有限数值：${value}`)
    return String(value)
  }
  return `'${String(value).replace(/'/g, '\'\'')}'`
}

function isScalar(value) {
  return value === null || ['string', 'number', 'boolean'].includes(typeof value)
}

function isFlow(value) {
  return isScalar(value) || (Array.isArray(value) ? value.every(isScalar) : isPlainObject(value) && Object.keys(value).length === 0)
}

/** 以 `indent` 个空格为基准把 value 写成多行；流式节点（标量 / 标量数组 / 空容器）返回不带缩进的单行。 */
function yamlNode(value, indent) {
  const pad = ' '.repeat(indent)
  if (isScalar(value))
    return [yamlScalar(value)]
  if (Array.isArray(value) && value.every(isScalar))
    return value.length === 0 ? ['[]'] : [`[${value.map(item => ` ${yamlScalar(item)}`).join(',') } ]`]
  if (!Array.isArray(value) && Object.keys(value).length === 0)
    return ['{}']
  if (Array.isArray(value)) {
    // 映射数组：每个元素先按缩进 +2 写成普通映射，再把首行的缩进替换成 "- "。
    return value.flatMap((item) => {
      if (isScalar(item))
        return [`${pad}- ${yamlScalar(item)}`]
      const inner = Object.entries(item).flatMap(([key, v]) => writeEntry(key, v, indent + 2))
      return [`${pad}- ${inner[0].slice(indent + 2)}`, ...inner.slice(1)]
    })
  }
  return Object.entries(value).flatMap(([key, v]) => writeEntry(key, v, indent))
}

function writeEntry(key, value, indent) {
  const pad = ' '.repeat(indent)
  const rendered = yamlNode(value, indent + 2)
  if (isFlow(value))
    return [`${pad}${yamlKey(key)}: ${rendered[0]}`]
  return [`${pad}${yamlKey(key)}:`, ...rendered]
}

/** 生成写进 home patch 的托管区块（含标记注释，便于幂等替换）。 */
export function buildManagedBlock(providers) {
  if (providers.length === 0)
    return ''
  const entries = providers.map(provider => ({
    insert: [{ id: `llm-pi-ai-${provider.provider}`, name: PROVIDER_PLUGIN, config: provider }],
  }))
  const lines = [
    MARKER_BEGIN,
    '# 由 launch.mjs 根据包根 config/providers.jsonc 自动生成。要改配置请编辑那个文件后重新启动；',
    '# 也可以在本区块之外手写自己的条目。条目语义见 dsh 文档「由部署方提供的提供商」。',
    ...yamlNode(entries, 0),
    MARKER_END,
  ]
  return `${lines.join('\n')}\n`
}

/** 把托管区块合并进 home patch；无变化时 changed=false，避免触碰文件触发无谓的热加载。 */
export function mergeHomePatch(existing, block) {
  const text = existing ?? ''
  const begin = text.indexOf(MARKER_BEGIN)
  const end = text.indexOf(MARKER_END)
  if ((begin === -1) !== (end === -1))
    fail('cordis.patch.yml 里的 dsh-offline-providers 标记不完整，请手动修复后再启动')
  if (begin !== -1) {
    const before = text.slice(0, begin)
    const after = text.slice(end + MARKER_END.length).replace(/^\n/, '')
    const next = block ? `${before}${block}${after}` : `${before}${after}`
    // 收尾空行统一成一个：移除区块时 before 末尾会留下分隔用的空行。
    const normalized = next.replace(/\n{3,}/g, '\n\n').replace(/\n+$/, '\n')
    return { text: normalized, changed: normalized !== text }
  }
  if (!block)
    return { text, changed: false }
  const separator = text.length === 0 || text.endsWith('\n\n') ? '' : text.endsWith('\n') ? '\n' : '\n\n'
  return { text: `${text}${separator}${block}`, changed: true }
}

function resolveHome() {
  const explicit = process.env.DSH_HOME
  if (explicit && explicit.trim())
    return path.resolve(explicit)
  return path.join(homedir(), '.dsh')
}

function findBinary(root) {
  if (process.env.DSH_PORTABLE_BINARY)
    return path.resolve(process.env.DSH_PORTABLE_BINARY)
  const name = platform() === 'win32' ? 'deepseek-harness-desktop.exe' : 'deepseek-harness-desktop'
  return [path.join(root, name), path.join(root, 'bin', name)].find(candidate => existsSync(candidate)) ?? null
}

/** Windows：给 runtime/ 授予 ALL APPLICATION PACKAGES 读执行权限（与 NSIS 安装器同一条命令）。 */
function grantRuntimeAcl(runtimeDir) {
  const args = ['/grant', '*S-1-15-2-1:(OI)(CI)(RX)', '/T', '/C', '/Q']
  const result = spawnSync('icacls', [runtimeDir, ...args], { stdio: 'ignore' })
  if (result.status !== 0) {
    console.warn(`[DSH Offline] icacls 授权失败（退出码 ${result.status}）。若应用启动即退出，请手动执行：`)
    console.warn(`  icacls "${runtimeDir}" ${args.join(' ')}`)
  }
}

function parseArgs(argv) {
  const args = { applyOnly: false, dryRun: false, foreground: false, rest: [] }
  for (const arg of argv) {
    if (arg === '--apply-only')
      args.applyOnly = true
    else if (arg === '--dry-run')
      args.dryRun = true
    else if (arg === '--foreground')
      args.foreground = true
    else
      args.rest.push(arg)
  }
  return args
}

async function main() {
  const args = parseArgs(process.argv.slice(2))
  const root = path.resolve(process.env.DSH_PORTABLE_ROOT || path.dirname(fileURLToPath(import.meta.url)))
  const dshHome = resolveHome()
  const configFile = path.join(root, 'config', 'providers.jsonc')
  const { providers, env, missing } = loadProvidersConfig(configFile)

  if (missing)
    console.warn(`[DSH Offline] 未找到 ${configFile}，本次不预置任何提供商。`)
  else if (providers.length === 0)
    console.warn('[DSH Offline] providers.jsonc 里没有提供商，将清除已预置的条目（如果有）。')

  const block = buildManagedBlock(providers)
  const patchFile = path.join(dshHome, 'cordis.patch.yml')
  const existing = existsSync(patchFile) ? readFileSync(patchFile, 'utf8') : null
  const merged = mergeHomePatch(existing, block)

  if (args.dryRun) {
    console.log(`# 数据目录：${dshHome}`)
    console.log(`# 将导出的环境变量：${Object.keys(env).map(key => `${key}=********`).join(' ') || '(无)'}`)
    console.log(block || '# (托管区块为空：将从 cordis.patch.yml 移除)')
    console.log(`# 文件 ${patchFile} ${merged.changed ? '会被改写' : '保持不变'}`)
    return
  }

  if (merged.changed) {
    mkdirSync(dshHome, { recursive: true })
    writeFileSync(patchFile, merged.text, 'utf8')
    console.log(`[DSH Offline] 已把 ${providers.length} 个提供商写入 ${patchFile}`)
  }
  else {
    console.log(`[DSH Offline] ${patchFile} 已是最新（${providers.length} 个提供商）`)
  }

  if (args.applyOnly)
    return

  const binary = findBinary(root)
  if (!binary || !existsSync(binary))
    fail(`找不到主程序 deepseek-harness-desktop${platform() === 'win32' ? '.exe' : ''}；可用 DSH_PORTABLE_BINARY 指定`)

  if (platform() === 'win32') {
    const runtime = path.join(root, 'runtime')
    if (existsSync(runtime))
      grantRuntimeAcl(runtime)
  }

  // 子进程必须以正常 Electron 模式启动；Node 模式标记来自启动器本身，不能继承。
  const childEnv = { ...process.env, ...env }
  delete childEnv.ELECTRON_RUN_AS_NODE
  const child = spawn(binary, args.rest, {
    cwd: root,
    env: childEnv,
    detached: !args.foreground,
    stdio: args.foreground ? 'inherit' : 'ignore',
  })
  // spawn 的失败（ENOENT / EACCES）是异步通过 error 事件上报的，existsSync 预检挡不住；
  // 两种运行模式都必须挂监听，否则 unref 之后会变成未处理的 error 事件直接崩栈。
  child.on('error', error => reportAndExit(`无法启动 ${binary}：${error.message}`))
  if (args.foreground) {
    const code = await new Promise((resolve) => {
      child.on('exit', (code, signal) => resolve(code ?? (signal ? 128 : 0)))
    })
    process.exitCode = code
    return
  }
  child.unref()
  console.log(`[DSH Offline] 已启动：${binary}`)
}

const entryPoint = process.argv[1]
if (entryPoint && import.meta.url === pathToFileURL(path.resolve(entryPoint)).href) {
  await main().catch((error) => {
    reportAndExit(error instanceof LaunchError
      ? error.message
      : error instanceof Error && error.stack ? error.stack : String(error))
  })
}
