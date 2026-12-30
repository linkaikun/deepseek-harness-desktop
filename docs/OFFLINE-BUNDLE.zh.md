# DSH Tauri 离线便携包 — 部署说明

免安装的 DeepSeek Harness 桌面版（DSH Tauri），面向**没有公网**的 Windows 10 x64 与银河麒麟 aarch64 机器。
两个包都把运行所需的一切随包带上——Electron 运行时（同时提供 Node）、npm、pnpm、dsh 内核——**首次启动不联网**。
模型走你自己的 API（内网网关 / 一体机 / 官方 API），在包内一个配置文件里填地址和密钥，可配多个提供商、多个模型，在界面里随时切换。

| 产物 | 平台 | 入口 |
| --- | --- | --- |
| `DSH-Tauri-Offline_<版本>_win10-x64.zip` | Windows 10 及以上，x64 | 解压后双击 `启动.bat`（或 `start.bat`） |
| `DSH-Tauri-Offline_<版本>_linux-aarch64.tar.gz` | 银河麒麟 V10（桌面版 / 高级服务器版）aarch64，glibc ≥ 2.28；其他 glibc ≥ 2.28 的 Linux ARM64 同样可用 | 解压后 `./start.sh` |

> 两边的包都不写注册表、不装服务、不改 PATH；数据目录默认在用户主目录下的 `~/.dsh`，删掉解压目录和 `~/.dsh` 即等于卸载。

## 快速开始

### Windows 10

1. 把 zip 解压到**当前用户可写**的目录（如 `D:\DSH-Tauri-Offline`）。不要放在 `Program Files` 或网络共享上。
2. 用记事本打开 `config\providers.jsonc`，把 `baseURL`、`apiKey`、`models` 改成你的（见下文「配置模型」）。
3. 双击 `启动.bat`。第一次会闪一个黑色控制台窗口，显示「已把 N 个提供商写入 …」，然后应用窗口打开。
4. 首次启动会出现「预装插件」引导页：它要从网络装社区插件，**离线环境直接点「跳过」**。之后不再出现。
5. 在界面顶部的模型选择器里选一个模型，开一个新会话发条消息。

> 如果双击后窗口一闪而过、应用没出来：在解压目录的地址栏输入 `cmd` 回车，运行 `start.bat --foreground` 看报错；常见原因是解压目录对当前用户不可写，或 `runtime\` 目录的权限没授上（启动器会自动执行 `icacls` 授权，但某些受限机器上需要手动执行它打印出来的那条命令）。

### 银河麒麟（aarch64）

1. 解压：`tar xzf DSH-Tauri-Offline_<版本>_linux-aarch64.tar.gz`，得到 `dsh-tauri-offline/`，放在**当前用户可写**的目录（如 `~/dsh-tauri-offline`）。
2. 先做一次系统依赖自检：`./start.sh check-deps`。它会用 `ldd` 扫描包内全部 ELF，列出缺少的共享库并给出麒麟对应的安装命令（apt / yum / dnf）。
3. 编辑 `config/providers.jsonc`（见下文）。
4. `./start.sh`。想看日志用 `./start.sh --foreground`。想在桌面/开始菜单里点，给 `start.sh` 建个快捷方式或 `.desktop` 文件即可（`Exec` 指向 `start.sh` 的绝对路径）。
5. 首次启动的「预装插件」引导页点「跳过」。

> **沙箱**：Electron 需要内核允许非特权用户命名空间（麒麟默认允许，`check-deps` 会报告），否则要给 `chrome-sandbox` 加 SUID：`./start.sh fix-sandbox`（需要 sudo）。只在应用报 sandbox 相关错误时才需要。

## 配置模型

所有模型配置都在包内 `config/providers.jsonc`（带注释的 JSON，字段说明写在文件里）。启动器每次启动都会把它预置进 dsh，**改完重启应用即可生效**；dsh 也会热加载这份配置，所以界面里的模型列表会跟着更新。

```jsonc
{
  "providers": [
    {
      "id": "intranet-vllm",                 // Provider ID：小写，一经使用不可更改
      "displayName": "内网 vLLM",
      "api": "openai-completions",           // 网关实际使用的协议
      "baseURL": "http://10.0.0.5:8000/v1",  // 网关基础地址
      "apiKey": "sk-xxxx",
      "compat": { "maxTokensField": "max_tokens" },  // vLLM / SGLang 只认 max_tokens
      "models": [
        { "id": "deepseek-ai/DeepSeek-R1", "name": "DeepSeek-R1", "input": ["text"] },
        { "id": "deepseek-ai/DeepSeek-V4", "name": "DeepSeek-V4",
          "compat": { "thinkingFormat": "deepseek" },
          "reasoningEfforts": { "off": "", "high": "high", "max": "max" } }
      ]
    },
    {
      "id": "deepseek-official",             // 能访问公网时才需要；纯内网请删掉
      "api": "openai-completions",
      "baseURL": "https://api.deepseek.com",
      "apiKey": "sk-xxxx",
      "models": [ { "id": "deepseek-chat" }, { "id": "deepseek-reasoner" } ]
    }
  ]
}
```

### 字段

**提供商**

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | Provider ID，小写字母开头，仅含小写字母 / 数字 / `.` `-` `_`。请求、已保存会话、模型默认值都用它引用，**一经使用不可更改**；要改名请新建一个 |
| `api` | 是 | `openai-completions`（OpenAI Chat Completions，绝大多数自建网关）/ `openai-responses` / `anthropic-messages` / `google-generative-ai`。必须选网关实际用的那个；一个提供商只能一种协议 |
| `baseURL` | 是 | 基础地址，OpenAI 兼容网关通常以 `/v1` 结尾；Gemini 含版本号如 `/v1beta` |
| `models` | 是 | 模型列表，至少一个；每项 `id` 必填 |
| `apiKey` | 否 | 启动器把它导出为环境变量（默认名 `DSH_PROVIDER_<ID 大写>_API_KEY`），dsh 通过 `apiKeyEnv` 读取。留空则读取该环境变量 |
| `apiKeyEnv` | 否 | 自定义读取哪个环境变量 |
| `displayName` | 否 | 选择器里显示的名字 |
| `compat` | 否 | 请求形状修正，见下 |
| `reasoning` | 否 | 该提供商下会话尚未选档时的默认推理等级 |
| `defaultInput` / `defaultContextWindow` / `defaultMaxTokens` | 否 | 模型条目未声明时的回退值 |
| `retryPolicy`、`headers`、`requestImageMaxDimension` 等 | 否 | 与 dsh-llm-pi-ai 配置参考一致的高级字段 |

**模型条目**：`id`（必填）、`name`（显示名）、`input`（`["text"]` / `["text","image"]`）、`reasoningEfforts`（档位 → 发给 API 的值，`"off": ""` 表示关闭思考）、`compat`、`contextWindow`、`maxTokens`。

**`compat` 常用项**

- `maxTokensField: "max_tokens"`：网关不认 OpenAI 新版的 `max_completion_tokens`（vLLM / SGLang / 多数自建服务）。
- `thinkingFormat: "deepseek"`：`openai-completions` 协议下，默认就会思考的 DeepSeek 模型需要它才能真正关掉 thinking。
- `supportsDeveloperRole`、`supportsMidConvoToolChanges` 等：详见 dsh 文档「配置模型 → 请求兼容性」。

### 多模型切换

所有已配置的提供商会并列出现在界面顶部的**模型选择器**中；选中哪个模型，新会话就用哪个，已开的会话保留各自的模型。支持推理等级的模型会在选择器里多一个等级菜单。

### 启动器做了什么

`launch.mjs`（随包用 Electron 的 Node 模式执行，不依赖系统里有没有 Node）：

1. 读取 `config/providers.jsonc`，校验后以「部署方提供的提供商」条目写入 `~/.dsh/cordis.patch.yml` 的一个带标记的托管区块——这是 dsh 的 home patch，对这台机器上所有档案生效。重复启动幂等；配置变化只替换托管区块，不碰你在区块外手写的内容。也可以把 `providers` 设为空数组来清除预置。
2. 把各提供商的 `apiKey` 以环境变量导出给应用进程。密钥不会写进任何 YAML。
3. 拉起桌面主程序。Windows 上还会先给 `runtime\` 授予 `ALL APPLICATION PACKAGES` 读执行权限（与官方安装器同一条 `icacls` 命令）——Electron 的渲染进程跑在 AppContainer 里，用户目录继承的 ACL 没有这一项，不授权窗口出现前就会崩。

数据目录默认 `~/.dsh`；用环境变量 `DSH_HOME` 可以改。启动器还支持 `--dry-run`（只打印将写入的内容）、`--apply-only`（只预置不启动）、`--foreground`（前台运行看日志）。

## 构建与发布（fork 维护者）

离线包由本仓库的 GitHub Actions 构建，复用上游 `prepare-bundle-resources` 的下载 / SHA-256 校验 / 解压 / 清单改写逻辑，再各自组装成免安装布局：

| 工作流 | 作用 |
| --- | --- |
| `release-offline-bundle.yml` | 编排。推 tag `offline-v*` 正式发布（Release 默认 draft）；手动触发为试跑预发布 |
| `build-offline-linux-arm64.yml` | `ubuntu-24.04-arm` runner + `debian:10` 容器（glibc 2.28 基线）→ `tauri build --bundles deb` → glibc ABI 校验 → `assemble-linux.sh` 解包重排为 `bin/ + lib/<productName>/` → tar.gz |
| `build-offline-windows-portable.yml` | `windows-latest` → `tauri build --no-bundle` → `assemble-windows.ps1` 按 `bundle.resources` 映射组装 → 再构建 NSIS 并静默安装，比对文件清单一致后才产出 zip |

两条构建线都设置 `DSH_DISTRO_MANAGED`（关闭应用内自更新）。随包 dsh 内核取 `deepseek-harness-pkg` 最新兼容稳定版，要求六个平台资产齐全且带 digest。

本地改动后验证：`pnpm test` 覆盖 `scripts/bundle-metadata.test.mjs` 与 `scripts/portable/launch.test.mjs`；`node scripts/portable/launch.mjs --dry-run` 可直接看启动器将写入的 YAML。

## 常见问题

**模型列表里没有我配的提供商 / 模型**
检查 `~/.dsh/cordis.patch.yml` 末尾是否出现了 `# >>> dsh-offline-providers v1` 区块。没有的话用 `./start.sh --dry-run`（Windows：`start.bat --dry-run`）看校验报错；配置文件写错时启动器会指出具体字段。

**发消息报 `MISSING_CREDENTIAL`**
`apiKey` 没填或为空，且对应环境变量也没有。填上 `apiKey` 重启。

**网关密钥地址都对，却拒绝每一个请求**
请求形状和 OpenAI 不一致。`openai-completions` 路由先加 `compat.maxTokensField: "max_tokens"`；`openai-responses` 路由加 `compat.supportsDeveloperRole: false`。

**「预装插件」引导页 / 插件市场离线装不上**
预期行为：预设与社区插件从网络安装。引导页点「跳过」即可；8 个内置插件已随包分发，不影响使用。

**Git 相关功能不可用**
启动 dsh 不需要 Git；worktree、`github:` 插件等能力才需要，离线机器上这些功能会明确失败，不影响其他功能。

**自签 HTTPS 的内网网关**
桌面端在随包 Node 运行时支持时会自动让 dsh 内核使用系统信任库（`--use-system-ca`，随包 Electron 的 Node 满足版本要求），所以把企业根证书装进**系统信任库**即可：麒麟上放进 `/etc/pki/ca-trust/source/anchors/` 后 `update-ca-trust`，或 `/usr/local/share/ca-certificates/` 后 `update-ca-certificates`；Windows 上导入「受信任的根证书颁发机构」。内网网关若走 HTTP 则不涉及。

**升级**
重新下载新版本的包、解压覆盖即可；数据在 `~/.dsh`，与包目录无关。

## 许可

与上游一致：MIT，附加非商用条款 © deepseek-harness-desktop contributors。`dsh` 具备本地代码执行能力，请在可信、隔离的环境中使用。
