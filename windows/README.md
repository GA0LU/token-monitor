# Token Monitor（Windows）

半透明悬浮窗，显示 Claude、OpenAI、Gemini、Grok 还剩多少额度（5 小时和 7 天），以及自定义服务商的余额。

## 使用

双击 `TokenMonitor.exe`，不用安装，也不用装 .NET。需要 64 位 Windows 10 1809 或更新版本。程序没有代码签名，SmartScreen 可能拦截，点「更多信息 → 仍要运行」。

- 按住悬浮窗任意空白处拖动，位置会记住。
- 右上角三个按钮：刷新、设置、隐藏到托盘。退出用托盘图标的右键菜单。
- 卡片上的「安装」「登录」会先显示要运行的官方命令，确认后才运行。
- 悬浮窗大小默认按屏幕自动决定，可以在设置里改。
- `TokenMonitor.exe --demo` 用示例数字看界面。

- 每个额度条下面的细条是离重置还剩的时间：5 小时分 5 格，7 天分 7 格。额度条比细条短，说明用得偏快。
- 设置 → 自定义服务商 → 添加服务商，选择厂商，或手动添加任意接口、手动记录余额。支持的厂商见下表。

## 数据来源

| 厂商 | 方式 | 能看到 |
|---|---|---|
| Claude | 官方 Claude Code 的额度查询，不调用模型；查不到时用它一天内的缓存，并标明时间 | 5 小时、7 天 |
| OpenAI | 官方 Codex 的 `app-server` | Codex 的 5 小时、7 天 |
| Gemini | 官方 Antigravity 工具 `agy usage --json`（1.5.22 或更新），默认关闭；也可以只读手动保存的文件 | Antigravity 里的 Gemini 5 小时、7 天 |
| Grok | 官方 grok 工具的额度查询（2.x 和 1.x 的接口不同，都支持）；失败时改用它的登录查 grok.com（未公开的接口） | 只有 7 天 |
| 自定义服务商 | 各家的余额接口 | 余额；花费由接口提供，或按余额下降估算（充值不计入） |

四家额度每 5 分钟刷新，余额每 10 分钟刷新。只查找装在 Windows 里的工具，不查 WSL。

Windows 设了系统代理时，会把它转告给这些官方工具，因为它们大多不看系统代理。运行 Claude Code 时会去掉 `ANTHROPIC` 和 `CLAUDE` 开头的环境变量（配置目录和 Git Bash 位置除外），否则它可能按 API 密钥计费，查不到订阅额度。这只影响本程序启动的那一次，不改你的设置。

各家账号的登录由官方工具自己保管。自定义服务商的密钥存在 Windows 凭据管理器，只发给该服务商的主机，不写进设置文件和诊断信息。只有 Grok 官方工具查询失败时，才会把 `%USERPROFILE%\.grok\auth.json` 里的令牌读进内存，发给 grok.com。外观、服务商设置和花费记录存在 `%LOCALAPPDATA%\TokenMonitor`。

## 自定义服务商

| 类型 | 支持 | 显示 |
|---|---|---|
| 模型服务商 | DeepSeek、Kimi 开放平台、硅基流动、阶跃星辰、MiniMax、OpenRouter、Novita、Vercel AI Gateway、fal、Venice、Poe、ElevenLabs、xAI API | 余额 |
| 只有花费的 | OpenAI API、Claude API、Together、Mistral | 本月已用 |
| 编程套餐 | Kimi Code、GLM Coding Plan、MiniMax 套餐 | 5 小时、7 天剩余 |
| 编程套餐 | 阶跃星辰 Step Plan（中国站） | 剩余额度 |
| 云账号 | 阿里云（通义千问）、腾讯云（混元）、火山引擎（豆包） | 整个账号的余额 |
| 中转站和网关 | New API / One API、LiteLLM | 余额或预算 |
| 自定义接口 | 任何能用一个地址查到余额的服务 | 从返回的数字里选一个 |
| 手动记录 | Google Gemini API、Groq、Cohere、Perplexity、DeepInfra、百度千帆、讯飞星火、百川、零一万物、智谱 API、小米 MiMo，或任何名称 | 自己填的余额，标明更新时间 |

手动记录里列出的厂商，是没有查到可用的公开余额接口的。

## 验证情况（0.7.0）

- 35 项自动测试通过，包括阿里云和腾讯云官方文档的签名示例、各家文档里的返回格式。
- 在 Windows（内部版本 26300）上用真实账号跑过：四家都能显示额度；Claude、OpenAI、Grok 用 0.3.0 与官方工具核对过，Gemini 没有另外核对。
- 0.7.0 在同一台 Windows 上运行过，四家和 DeepSeek 都能显示，新加的窗口也看过。
- 自定义服务商里，只有 DeepSeek 用真实账号查到过余额，其他几家都没有用真实密钥核对过。

## 图标

厂商图标取自 [LobeHub Icons](https://github.com/lobehub/lobe-icons)，按钮图标取自 [Fluent UI System Icons](https://github.com/microsoft/fluentui-system-icons)，都是 MIT 许可，全文见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。商标归各公司所有。

## 编译

装好 .NET 10 SDK 后：

```
dotnet test tests
dotnet publish src/App -c Release -o dist
```
