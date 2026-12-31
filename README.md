# Token Monitor

在桌面上看 Claude、OpenAI、Gemini、Grok 还剩多少额度（5 小时和 7 天），以及 DeepSeek、Kimi、OpenRouter 等服务商的余额。

*See how much of your Claude, OpenAI, Gemini and Grok limits is left, on macOS and Windows.*

**macOS**（示例数字）

<img src="docs/mac.png" width="640" alt="Mac 版主窗口">

**Windows**（示例数字）

![Windows 版界面](docs/windows.png)

| | 形式 | 源码和说明 |
|---|---|---|
| macOS | 应用、菜单栏、桌面小组件 | [mac/](mac/) |
| Windows | 半透明悬浮窗 | [windows/](windows/) |

安装包在 [Releases](https://github.com/GA0LU/token-monitor/releases)。程序没有开发者签名，系统第一次打开时可能会拦截，处理方法见各自的说明。

## 隐私

- 没有服务器，不收集任何数据。额度和余额由你的电脑直接向各厂商查询。
- 各家账号的登录由官方工具保管。自定义服务商的密钥存在 macOS 钥匙串或 Windows 凭据管理器，不写进设置文件。

## 说明

这不是任何厂商的官方产品。有些额度来自未公开的接口，厂商改动后可能失效。厂商名称和图标的商标归各公司所有。

## 许可证

[MIT](LICENSE)。第三方许可见 [licenses/](licenses/) 、[mac/Resources/Icons/LICENSE.txt](mac/Resources/Icons/LICENSE.txt) 和 [windows/THIRD-PARTY-NOTICES.md](windows/THIRD-PARTY-NOTICES.md)。
