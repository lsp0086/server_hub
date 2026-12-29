# server_hub

把三套本地代理 + 任意数量的自定义 OpenAI 兼容上游收进一个窗口的 macOS / Windows / Linux
桌面应用（Flutter）。顶部标签条固定按

```
nim_server  →  commandcode_server  →  opencode_server  →  自定义 provider…  →  +
```

的顺序排列，点 `+` 就多一个自定义上游；每个 provider 各自有「服务 / 密钥 / 模型 / 日志」四个子页，
互不影响，也都能单独启停。

## 三种内置 provider

| provider | 端口 | 数据目录 | 说明 |
| --- | --- | --- | --- |
| `nim_server` | 8000 | `~/.nim_server` | NVIDIA NIM 反代，沿用原项目的 Key、模型、日志与 macOS 关窗拦截 |
| `commandcode_server` | 8001 | `~/.commandcode_server` | Command Code 反代，上游指纹 / 免费模型目录 / 固定 Key 原样保留 |
| `opencode_server` | 8002 | `~/.server_hub/providers/opencode` | 按 opencode 源码的方式**构造**上游请求，见下节 |

前两个是把原项目的引擎与界面整体搬进来的（包名、类名改前缀为 `Nim*` / `Cc*`），所以原有的
Key、模型下拉、虚拟模型 / Switch 别名、日志、并发与重试配置全部可用；老用户的数据目录不变，
升级到这个壳不需要重新填 Key。

## opencode_server：按 opencode 源码构造请求

不是简单把请求转发到一个 baseURL，而是复刻 opencode 自己的 provider 适配
（参考 `sst/opencode` → `anomalyco/opencode` 的 `packages/core/src/plugin/provider/*`）：

- **登录态直接复用 opencode CLI 的**：`~/.local/share/opencode/auth.json`（备用 `~/.opencode/auth.json`），
  也能读 `~/.config/opencode/opencode.jsonc` 里的自定义 provider 和 `~/.cache/opencode/models.json`
  （models.dev 目录）。这些文件都是只读，登录仍然在 opencode 里做。
- **模型名用 `provider/model`**，例如 `github-copilot/gpt-5`、`google/gemini-2.5-flash`、
  `opencode/grok-code`；上游模型名、baseURL、鉴权全部由 provider 决定。
- **github-copilot**：GitHub OAuth token 先换 `copilot_internal/v2/token` 拿短期 Copilot token 与
  endpoint，再带 Copilot 专用 header（`Copilot-Integration-Id: vscode-chat`、
  `Editor-Version: vscode/1.104.1`、`Editor-Plugin-Version: copilot-chat/0.31.0`、
  `User-Agent: GitHubCopilotChat/0.31.0`、`X-GitHub-Api-Version`、`X-Initiator`、
  `Openai-Intent`），带图请求补 `Copilot-Vision-Request: true`；token 有缓存，按 `expires_at` 过期。
  `/models` 用新版本号 `2026-08-01`。
- **google**：走 Gemini 的 OpenAI 兼容端点
  `https://generativelanguage.googleapis.com/v1beta/openai`，`Authorization: Bearer <api key>`。
- **opencode (zen)**：`https://opencode.ai/zen/v1`。
- **opencode.jsonc 里的自定义 provider**：读它的 `options.baseURL`，`Bearer` + 配置里的 headers。

Key 池按 provider 亲和：`github-copilot` 的账号只用于 copilot 模型，`google` 的只用于 google 模型；
429 / 401 / 5xx 会冷却并换下一个账号，同一个请求不会撞同一个 Key 两次。

**账号从哪来、怎么删**：`google` / `github-copilot` 这两个账号来自 opencode 自己的登录态
`~/.local/share/opencode/auth.json`（opencode 里登录过就有），hub 只读它、不改它。不想用某个账号就在
「密钥」页点该行的 ✕：记录写进 `~/.server_hub/providers/opencode/config.json` 的 `opencodeDisabled`
（`provider:sha256前16位`，不存明文），重新读取登录态或重启都不会再冒出来；想找回来点「恢复账号」。

**模型清单怎么来**：每个 provider 先用账号去线上拉 `/models`（copilot 换 token 后拉、google 用
Bearer API Key 拉、zen 用 zen key 拉），拉不到才回落到 models.dev 目录；目录优先用 hub 自己抓的
`~/.server_hub/models_dev.json`（超过一天就在启动时后台更新一次，也可以点「刷新目录」手动拉）。
opencode 自己的 `~/.cache/opencode/models.json` 可能几个月没更新，新上架的模型（如 zen 的
`hy4-flash-free`、`hy4`）只在线上目录里，所以这份副本是必要的。

**虚拟模型多候选**：模型页给别名点右侧的 `tune` 图标可以多选候选，≥2 个时别名行会显示 `1/2` 和一键
「切换」，客户端始终只填别名。

## 自定义 provider（`+`）

点标签条右侧的 `+`：

1. 填名称、上游 Base URL（例如 `https://api.openai.com/v1`，或任何 OpenAI 兼容网关）。
2. 填 Key（每行一个，形成自己的 Key 池）。
3. 可选：模型清单（上游 `/models` 拉不到时用手工登记的，每行一个）。

创建后自动分配端口（8003 起）、生成固定 Key（客户端用这个，不是上游 Key），并落到
`~/.server_hub/providers/<id>/config.json`。标签上的 `⋮` 可以重命名、编辑上游、删除（删除会连配置和
Key 一起清掉）。

所有自定义 provider 都共用同一套网关引擎：`/v1/chat/completions`、`/v1/completions`、
`/v1/responses`、`/v1/embeddings`、`/v1/models`、`/health`，SSE 原样透传（带空闲超时），
请求级 4xx 不重试、原样回传，Key 级失败才轮转。

## 使用

```bash
# 客户端接哪个 provider 就用哪个端口 + 该 provider 页面上显示的固定 Key
curl http://127.0.0.1:8002/v1/chat/completions \
  -H "Authorization: Bearer sk-hub-xxxx" \
  -H "Content-Type: application/json" \
  -d '{"model":"github-copilot/gpt-5","messages":[{"role":"user","content":"hi"}]}'
```

**单个启停**：每个 provider 的子页签那一行右侧有自己的 `启动 / 停止`（左边显示该 provider 的地址），
四个子页签下都可见，切到哪个 provider 就只管哪一个，其它 provider 不受影响。启动失败不会静默：
Key 池为空、没配 Base URL、端口被占用都会在底部弹一条原因，脚本化时也留了日志。

顶部「全部启动 / 全部停止」一次操作所有 provider；右上角显示 `运行中 / 总数`。关窗时如果还有
provider 在跑，会先确认再停掉全部服务（`server_hub/window` 通道，和原项目的关窗行为一致）。

## 数据目录

```
~/.server_hub/
├── providers.json                     # 注册表：固定三项 + 自定义 provider 的顺序与名称
└── providers/<id>/
    ├── config.json                    # 端口、固定 Key、上游、Key 池、重试/并发、虚拟模型
    ├── proxy.log                      # 该 provider 的运行日志
    └── models_cache.json              # 模型清单缓存（刷新间隔可配，默认 300s）
```

内置的 nim / commandcode 仍然只写各自的老目录，`~/.server_hub` 只放 hub 自己的东西。
`providers/opencode/config.json` 缺了会按 `kind=opencode`、端口 8002 自动补一份（否则它会被当成
自定义 OpenAI 上游兜底：端口 8003、空 Base URL、0 账号，表现为标签能点但起不来）。

## 应用图标

图标只有一份矢量源：`assets/icon/app_icon.svg`（深色圆角底 + 一条总线带四个节点：绿 / 蓝 / 银 / 青），
由 [desktop_icon_kit](https://pub.dev/packages/desktop_icon_kit) 按目标尺寸**逐个矢量渲染**，不是缩一张大图：

```bash
# macOS appiconset（7 张）+ Windows 多尺寸 ico + assets/icon/app_icon.png(1024)
dart run desktop_icon_kit:gen_icons --svg assets/icon/app_icon.svg

# Linux：把图标嵌进可执行文件并接好 gtk_window_set_icon（可重复执行）
dart run desktop_icon_kit:embed_linux_icon
```

渲染 SVG 需要 `python3` + `cairosvg`（`pip install cairosvg`，依赖系统 cairo）。这台机器上 Homebrew 的
cairo 不在默认搜索路径里，跑命令时带上：

```bash
DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib dart run desktop_icon_kit:gen_icons --svg assets/icon/app_icon.svg
```

没有 cairosvg 也能出图：自己渲染 9 个尺寸（16/24/32/48/64/128/256/512/1024，命名 `app_icon_<size>.png`），
再 `dart run desktop_icon_kit:gen_icons --src <目录>` 跳过渲染步骤。

应用顶栏那个小标记（`lib/ui/hub/home_page.dart` 里的 `_HubMark`）用 CustomPaint 画的是同一套图形，
所以窗口内外的品牌是一致的；改图形时记得两处一起调。

## 开发

Flutter 3.38.6 / Dart 3.10.7：

```bash
export PATH=/Users/mir002/liuyang/flutter_3.38.6/bin:$PATH
flutter pub get
flutter build macos --debug        # 产物 build/macos/Build/Products/Debug/server_hub.app

./build_macos.command              # 清理 → release 构建 → 清理，产物落在 dist/server_hub.app
flutter test                       # 网关引擎 / opencode 适配 / 注册表与控制器
dart analyze
```

代码结构：

```
lib/
├── core/
│   ├── nim/            # 原 nim_server 引擎（client_link、nim_catalog、nim_upstream、proxy_server…）
│   ├── cc/             # 原 commandcode_server 引擎（cc_*、config_store、key_pool、proxy_server…）
│   └── gateway/        # 新引擎：config / key_pool / log / models / route /
│                       #   plain_route(自定义 OpenAI) / opencode_route(按源码适配) / engine / registry
├── services/           # NimController / CcController / GatewayController / HubController
└── ui/
    ├── hub/            # 顶栏 + provider 标签条 + 子页签 + 新增/编辑对话框
    ├── nim/、cc/       # 两个老项目的原始界面（各自主题）
    └── gateway/        # 新引擎的服务 / 密钥 / 模型 / 日志四页
```

测试不依赖真实上游：`test/gateway_engine_test.dart` 起一个假 OpenAI 上游验证鉴权、转发、SSE、
429 冷却与换 Key、虚拟模型别名；`test/opencode_accounts_test.dart` 验证登录态账号的移除/恢复/清空；
`test/opencode_route_test.dart` 验证 copilot header、Gemini 端点、
自定义 provider 的 baseURL；`test/hub_controller_test.dart` 验证注册表顺序与「配置 → 起服务 → 对外可用」。
