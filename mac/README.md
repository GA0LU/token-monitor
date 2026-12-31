# Token Monitor（Mac 版 0.7.0）

显示 Claude、OpenAI、Gemini、Grok 的剩余额度，以及 DeepSeek、通义千问、Kimi Code 等 20 多家的 API 余额和套餐限额：菜单栏、主窗口、桌面小组件。没有接口的服务可以自己接入或手动记录。

![主窗口（示例数据）](docs/images/window-light.png)

| 添加服务商 | 菜单栏 | 桌面小组件 |
|---|---|---|
| ![添加](docs/images/add-light.png) | ![菜单栏](docs/images/menu-light.png) | ![小组件](docs/images/widget-large-light.png) |

## 安装编译好的版本

需要 macOS 14 或更高，Apple 芯片和 Intel 都支持。

1. 解压 `TokenMonitor-mac-0.7.0.zip`，把 Token Monitor 拖进「应用程序」文件夹。
2. 打开它。系统会提示无法验证开发者，因为这个 app 只有临时签名，没有经过 Apple 公证。
3. 打开「系统设置 → 隐私与安全性」，往下找到 Token Monitor，点「仍要打开」。只需要做一次，做法见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

不放心的话可以自己编译，见下一节。

## 自己编译

需要 macOS 14 或更高，以及 Xcode。

```bash
Scripts/build.sh --install
```

装好后右键桌面，选「编辑小组件」，搜索 Token Monitor。想先在终端核对数字，运行 `swift run -c release tmcheck`，它只输出汇总数字，不输出对话内容。

## 设置

- **Claude 额度**：自动读取，方法是运行 Claude Code 官方的 `/usage` 命令，不消耗额度。Claude 桌面版的登录不和命令行共用，需要在卡片上点「登录」，它会在终端里运行官方的 `claude auth login`。读不到时可在设置里开启状态栏方式，它使用 Claude Code 官方的 statusLine，会修改 `~/.claude/settings.json`（先备份，关闭时恢复）。
- **Gemini 额度**：在卡片或设置里选来源，三选一。
  - **Antigravity（默认）**：运行 Google 官方命令行工具 `agy usage --json`，不调用模型，不消耗额度。没有安装时按 [官方说明](https://antigravity.google/docs/getting-started) 安装；装有 Antigravity 桌面版时通常不用再登录。显示的是 Antigravity 里的 Gemini 额度，不一定等于网页版。
  - **登录 Google**：在 app 的窗口里打开 Google 官方登录页。app 不读取输入内容，也不伪装成别的浏览器，Google 可能拒绝。会话只存在 app 自己的网页数据里，在设置里点「退出并清除」删除。
  - **读取 Chrome 的登录**：cookie 只在内存里使用，只发给 gemini.google.com。需要系统权限，app 里有引导窗口。
- **Grok 额度**：使用 Grok 官方命令行工具的登录（`grok login`），卡片上的「登录 Grok」会在终端里运行它。旧版 Grok Build（原 Cursor）可在设置里开启读取它的登录。
- **API 账单（可选）**：在设置里填管理密钥。密钥只存在这台 Mac 的钥匙串里。
- Codex 额度使用它自己命令行工具的登录，和各家命令行工具的日志一样自动读取。

## 重置倒计时

每条额度下面的灰色细条是离重置还剩的时间：刚开始时是满的，越接近重置越短。5 小时分 5 格，7 天分 7 格。额度条比时间条短，说明用得比时间快。悬停可以看具体的重置时间。时间只在本机推算，不会多查额度。

## 添加服务商

点主窗口右上角的「＋」，搜索名字（中文、英文、别名都行），填密钥，点「测试」，看到数字后才能保存。同一家可以加多个账号，可以改名、拖动排序、删除。

| 类别 | 支持 | 显示什么 |
|---|---|---|
| 模型服务商 | DeepSeek、Kimi、硅基流动、OpenRouter、阶跃星辰、MiniMax、Novita、Vercel AI Gateway、fal、Venice、Poe、ElevenLabs、xAI API、Mistral | 剩余 |
| 模型服务商（只能查花费） | OpenAI API、Claude API、Together | 本月已用 |
| 套餐限额 | Kimi Code、GLM Coding Plan、MiniMax 套餐、阶跃星辰套餐 | 剩余和重置倒计时 |
| 云账号 | 阿里云、腾讯云、火山引擎 | 整个云账号的可用余额，不是某个模型单独的余额。请用只有账单读取权限的子账号密钥 |
| 中转站和网关 | New API / One API、LiteLLM | 这个令牌的剩余额度 |

有几家要用管理密钥，普通密钥查不到余额，表单里会写明要哪一种。

### 自己添加

- **自定义接口**：填查询网址和密钥，测试后从返回的数字里点选剩余、已用或总额。单位可以是币种，也可以自己写（积分、次、Token）。网址要用 https，本机地址可以用 http。
- **手动记录**：不联网，不要密钥。填当前剩余，用过之后点卡片上的「更新数字」。填了总额会画进度条，填了到期或重置日期会显示倒计时。7 天没更新会提示可能过时。没有公开余额接口的服务，搜索后会直接进入这里。

- **花费**：服务商给出时直接显示；没有时按余额下降估算，标「约」，充值不计入。app 没开的时间，花费会算到下次读取那天。
- **提醒**：低于你设的数字变橙色，用完变红色。不同单位从不相加，金额也不和百分比比较。
- **进度条**：只有服务商给出总额，或你自己填了总额时才有。
- **密钥**：只存在这台 Mac 的钥匙串里，只发给该服务商的主机，不跟随跳到别的主机的重定向，不写进快照、日志或错误文字。
- **小组件**：中号最多显示 3 个，大号最多 4 个。

所有额度都显示剩余：满格表示全部剩余，低于 30% 变橙色，低于 10% 变红色。

## 刷新

菜单栏和主窗口每 60 秒读一次本机日志，各家额度 5 分钟一次，API 账单和自定义服务商余额 10 分钟一次。小组件由系统控制，后台大约 15 到 60 分钟才更新一次。app 必须开着，小组件才有新数据。

## 说明

默认用本机临时签名，重新编译后钥匙串可能会再次请求授权。各家数据来源和限制见 `docs/data-sources.md`。测试用 `swift test`（需要完整 Xcode）。

截图用的都是示例数据。检查外观：`TokenMonitor --render 目录` 把小组件和各窗口画成 PNG，加 `--sample` 用示例数据。图标由 `swift Scripts/make-icon.swift` 生成。

## 已知限制（macOS 27）

- 读取 Chrome：系统把它列为「其他 App 的数据」（`kTCCServiceSystemPolicyAppDataDetailed`），不会弹窗询问，补上用途说明也一样（已实测）。只能在系统设置里手动打开「文件与文件夹」里的开关，或给范围更大的「完全磁盘访问权限」。
- `--install` 会重启 Token Monitor 自己的主程序和小组件进程，换成新版，小组件可能短暂空白。如果更新后一直空白，注销再登录一次。
- 用临时签名编译时，每次重新安装后上面的权限可能要重新给。固定签名证书可以避免：在 Xcode 里登录 Apple 账号，创建 Apple Development 证书，再用 `SIGN_IDENTITY="证书名" Scripts/build.sh --install`。
- Grok Build 3.36.4 用系统加密保存登录，本 app 不解密。

## 许可证

代码用 [MIT 许可证](LICENSE)。`Resources/Icons` 里的服务商图标来自 [LobeHub Icons](https://github.com/lobehub/lobe-icons)（MIT，见 `Resources/Icons/LICENSE.txt`），只改写了路径的书写方式。各家名称和商标归各自所有者，本项目和它们没有关联。
