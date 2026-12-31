# 各家用量的读取方式

查证日期：2026-12-27 和 2026-12-31。「真实数据验证」指用真实账号核对过，2026-12-27 已验证：Codex 额度（app-server）、Claude 额度和本机 token、Grok 每周额度、Antigravity 的 Gemini 额度。其余只用样例数据测试过解析。

| 厂商 | 数据 | 来源 | 关键字段 | 依据 |
|---|---|---|---|---|
| Claude | 5 小时、7 天额度 | 官方程序 `claude -p "/usage" --output-format json`，解析 `result` 文本里的 Current session / Current week (all models)，不调用模型 | `NN% used · resets …` | 命令已在 Claude Code 2.1.358 上确认能运行；桌面版自带的程序单独运行时没有登录，要先运行一次 `claude auth login`；已用真实订阅账号核对 |
| Claude | 5 小时、7 天额度（备用） | Claude Code 的 statusLine 输入 | `rate_limits.five_hour/seven_day.used_percentage`（0–100）、`resets_at`（epoch 秒） | 官方文档 |
| Claude | 本机 token | `~/.claude/projects/**/*.jsonl` | `type=assistant` 的 `message.usage`，按 `message.id`+`requestId` 去重 | 社区资料 |
| Claude | API 费用、token | `GET api.anthropic.com/v1/organizations/analytics/cost`、`/usage`，管理密钥 | `cost.amount`（美分）、`usage.total_tokens`；延迟 4–24 小时 | 官方文档（beta） |
| OpenAI | Codex 额度 | `codex app-server`（现在也可能在 ChatGPT.app 里）：`initialize` → `initialized` → `account/rateLimits/read` | `rateLimitsByLimitId.codex.primary/secondary` 的 `usedPercent`、`windowDurationMins`、`resetsAt` | 社区资料，TokenBar 也用此方式 |
| OpenAI | Codex 额度（备用）、本机 token | `~/.codex/sessions`、`archived_sessions` 的 `.jsonl` | `token_count` 的 `rate_limits`、`info.last_token_usage`；`input_tokens` 已含缓存 | 社区资料 |
| OpenAI | API 费用、token | `GET api.openai.com/v1/organization/costs`、`/usage/completions`，管理密钥 | `amount.value`（美元）、`input_tokens`、`output_tokens` | 官方文档 |
| Gemini | 本机 token | `~/.gemini/tmp/*/chats/session-*.json(l)` | `type=gemini` 的 `tokens`；`input` 已含缓存 | 社区资料 |
| Gemini | 5 小时、7 天额度（默认） | 官方命令 `agy usage --json`，用它自己的登录，不调用模型 | `command.data.groups[].buckets[]`，只取 `gemini-5h`、`gemini-weekly` 的 `remaining_fraction`、`reset_time`；1970 年表示还没开始计时 | 命令有[官方文档](https://antigravity.google/docs/cli/commands/usage)，字段名没有；已用真实账号核对（agy 1.6.4） |
| Gemini | 5 小时、7 天额度（网页版） | `gemini.google.com/usage` 背后的 `batchexecute`，rpc `jSf9Qc`，会话来自应用内登录窗口或 Chrome；由用户选择 | 窗口 `[?, 已用比例, 类型, 重置时间]`，类型 1 为 5 小时、2 为每周 | 未公开接口，做法参考 TokenBar |
| Grok | 每周额度（没有 5 小时额度） | `POST grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig`（gRPC-Web），用 `~/.grok/auth.json` 的令牌，只读 | 字段 1.1 已用百分比、1.5.1 重置时间；0% 时字段 1.1 会省略 | 未公开接口，做法参考 TokenBar |
| Grok | 共享用量池（Grok Build，即原 Cursor） | `GET cursor.com/api/usage-summary`，用 `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` 里的 `cursorAuth/accessToken`，只读；默认关闭，由用户开启；有 `~/.grok/auth.json` 时优先用上一行 | `individualUsage.plan.totalPercentUsed`；周期长于 8 天时，每周重置时间从 `billingCycleStart` 按 7 天推算，界面标「约」 | 未公开接口，做法参考 TokenBar。Grok Build 3.36.4 的登录以 `cursor-safe-storage:v1:` 加密保存，本 app 不解密，所以只适用于旧版 |
| Grok | 本机 token | `~/.grok/sessions/**/updates.jsonl` | `turn_completed` 的 `usage`；`inputTokens` 已含缓存 | 社区资料 |
| Grok | API 费用、预付余额 | `management-api.x.ai`：`/auth/management-keys/validation`、`/v1/billing/teams/{id}/usage`、`/prepaid/balance`，管理密钥 | `usd`（美元）；余额单位美分，负数为可用余额 | 官方文档；余额符号是按示例推断 |

## 自定义服务商的余额

按官方文档或官方开源代码实现，只用文档示例和编造的数据测试过解析，还没有用真实账号核对。标「推断」的地方文档没有写明。

| 服务商 | 接口 | 字段 |
|---|---|---|
| DeepSeek | `GET api.deepseek.com/user/balance` | `balance_infos[].total_balance`、`currency`，`is_available` |
| Kimi | `GET api.moonshot.cn/v1/users/me/balance`（国际站 `api.moonshot.ai`） | `data.available_balance`；中国站人民币，国际站美元 |
| 硅基流动 | `GET api.siliconflow.cn/v1/user/info`，国际站 2026-12-27 实测返回 410「已停用」，所以不支持 | `data.totalBalance`；文档没有写币种 |
| OpenRouter | `GET openrouter.ai/api/v1/key`，管理密钥再查 `/api/v1/credits` | `limit_remaining`（null 为无上限）、`usage_daily`；`total_credits - total_usage` |
| 阿里云 | BssOpenApi `QueryAccountBalance`（2017-12-14），`business.aliyuncs.com`，国际站 `business.ap-southeast-1.aliyuncs.com`，ACS3-HMAC-SHA256 签名 | `Data.AvailableAmount`（可能带千位逗号）、`Currency`；签名用官方文档的示例核对过 |
| 腾讯云 | `POST billing.tencentcloudapi.com`（国际站 `billing.intl.tencentcloudapi.com`）`DescribeAccountBalance`，TC3-HMAC-SHA256 签名 | `Response.RealBalance`，单位分；签名和官方示例程序的结果一致 |
| 火山引擎 | `POST open.volcengineapi.com`，`QueryBalanceAcct`（2022-01-01），HMAC-SHA256 签名 | `Result.AvailableBalance`；签名和官方示例程序的结果一致 |
| 阶跃星辰 | `GET api.stepfun.com/v1/accounts`，国际站 `api.stepfun.ai` | `balance`；文档没有写币种，由用户选 |
| MiniMax | `GET api.minimax.cn/v1/admin/balance`，国际站 `api.minimax.io`，要用管理员密钥 | `available_amount`、`currency` |
| Novita | `GET api.novita.ai/openapi/v1/billing/balance/detail` | `availableBalance`，单位 0.0001 美元 |
| Vercel AI Gateway | `GET ai-gateway.vercel.sh/v1/credits` | `balance`、`total_used` |
| fal | `GET api.fal.ai/v1/account/billing`，管理密钥，`Key` 前缀 | `credits.current_balance`、`currency` |
| Venice | `GET api.venice.ai/api/v1/billing/balance` | `balances.usd`、`balances.diem`、`diemEpochAllocation` |
| Poe | `GET api.poe.com/usage/current_balance` | `current_point_balance`（积分） |
| ElevenLabs | `GET api.elevenlabs.io/v1/user/subscription` | `character_limit - character_count`、`next_character_count_reset_unix` |
| xAI API | `GET management-api.x.ai/v1/billing/teams/{id}/prepaid/balance`，管理密钥 | `total.val`，单位美分，负数为可用（符号是推断） |
| OpenAI API | `GET api.openai.com/v1/organization/costs`，管理密钥 | 只有花费，没有余额；`amount.value` 相加 |
| Claude API | `GET api.anthropic.com/v1/organizations/analytics/cost`，管理密钥 | 只有花费，没有余额；`cost.amount`，单位美分 |
| Mistral | `GET api.mistral.ai/v1/admin/spending-cap`，管理密钥 | `limits.completion.usage`、`usage_limit` |
| Together | `GET api.together.ai/v1/billing/usage` | 只有花费；`line_items[].cost` 相加，统计到昨天 |
| Kimi Code | `GET api.kimi.com/coding/v1/usages`，国际站 `api.kimi.ai`，编程套餐密钥 | `limit_5h`、`limit_7d` 的 `used_ratio`、`reset_time`；也支持旧格式 |
| GLM Coding Plan | `GET open.bigmodel.cn/api/monitor/usage/quota/limit`，国际站 `api.z.ai` | `TOKENS_LIMIT` 的 `percentage`、`nextResetTime`；哪条是每周额度来自第三方代码，属于推断 |
| MiniMax 套餐 | `GET api.minimax.cn/backend/account/token_plan/remains_percent`，国际站 `api.minimax.io` | `current_interval_used_percent`、`current_weekly_used_percent` 和重置时间 |
| 阶跃星辰套餐 | `GET api.stepfun.com/step_plan/v1/usage` | `quota.credit_buckets[]` 或 `windows[]` |
| New API / One API | `GET {站点}/api/usage/token`，没有时改用 `/v1/dashboard/billing/subscription` 和 `/usage` | `total_available ÷ 500000`（默认值，可改） |
| LiteLLM | `GET {站点}/key/info` | `info.max_budget - info.spend`、`budget_reset_at` |

没有做成模板、只能手动记录的：DeepInfra（有接口，但没有写明单位）、Groq、Cohere、Perplexity、百度千帆、智谱 API 余额、小米 MiMo（没有查到公开的余额接口）；讯飞星火、百川、零一万物没有逐一查证。

## 读不到或没有做的

- 各家网页版、手机版的 token 数：没有公开接口。ChatGPT 对话同样没有公开接口。
- Gemini API 账单：没有可用密钥查询的接口。个人账号从 2026-06-18 起不能再用 Gemini CLI，Google 让用户改用 Antigravity CLI。
- 不连 Antigravity 桌面版的本机服务（TokenBar 的旧做法）：2.43.1 起不再把访问口令放在进程参数里，绕过去等于破解它的保护，而且官方命令已能查到同样的数字。
- 不用 Claude 的 OAuth 令牌查 `api/oauth/usage`：Anthropic 的条款不允许第三方开发者收集、保存或中转 Claude 登录凭据。
- 令牌过期时不自己续期 Grok 登录，而是让 Grok CLI 续：刷新令牌每次都会轮换，两边同时续会让 CLI 掉登录。
- Gemini 和 Grok 的额度接口没有公开文档，厂商改动后可能失效，届时 app 会显示错误，不会显示假数字。

## 实现时的猜测

- Grok 日志行的时间字段名没有找到文档，代码会试几个位置，找不到就明确标出，不计入。
- OpenAI 本月 token 只含文本补全类接口，不含图片、向量等。
- 不估算本机日志对应的美元金额，因为需要维护价格表，而且订阅用户并不按量付费。

## 参考

- https://code.claude.com/docs/en/statusline
- https://code.claude.com/docs/en/legal-and-compliance
- https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api
- https://developers.openai.com/api/reference/resources/organization/subresources/audit_logs/methods/get_costs
- https://docs.grok.com/developers/rest-api-reference/management/billing.md
- https://developers.googleblog.com/an-important-update-transitioning-gemini-cli-to-antigravity-cli/
- https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date
- https://github.com/steipete/CodexBar/tree/main/docs
- https://github.com/getagentseal/codeburn/tree/main/docs/providers
