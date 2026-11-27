# Chat Watch

在 Apple Watch 上用 ChatGPT、Gemini、Claude 和 Grok 聊天。底部的模型按钮「M」和液态玻璃输入框固定悬浮，回答边生成边显示。

初次设置需要配对的 iPhone。连接完成后，手表通过自己的网络向所选服务请求回答，iPhone 可以关机。

## 连接服务

| 服务 | 连接方式 | 用量 |
|---|---|---|
| ChatGPT | 在 iPhone 打开 OpenAI 官方授权页，允许使用 ChatGPT 套餐 | 符合条件的 ChatGPT 套餐用量 |
| OpenAI | 从 OpenAI API Platform 获取 API Key | OpenAI API 项目的额度和账单 |
| Gemini | 从 Google AI Studio 获取 API Key | Google API 额度和账单 |
| Claude | 从 Claude Console 获取 API Key | Anthropic API 额度和账单 |
| Grok | 从 xAI Console 获取 API Key | xAI API 额度和账单 |

使用 API Key 时，保持手表上的 Chat Watch 打开，在 iPhone 的服务列表选择对应项目并填写 API Key。iPhone 通过配对连接把 Key 交给手表。手表验证模型列表，成功后把 Key 保存在自己的钥匙串里。iPhone 不保存 Key。手表的模型列表把 ChatGPT 套餐和 OpenAI API 分组显示，两条路径各自授权和记录对话。

Gemini、Claude 和 Grok 通过各自的 API 接入。符合资格的 ChatGPT Pro 或 Business 可把月度 API 额度关联到自己的 OpenAI API 组织，符合资格的 Claude Max、Ultra 或 Team 可把月度 API 额度关联到 Claude Console 组织。完成关联后，使用相应组织的 API Key。 [OpenAI API 额度说明](https://developers.openai.com/api/docs/guides/chatgpt-api-credits) · [Claude API 额度说明](https://support.claude.com/en/articles/8977456-how-do-i-pay-for-my-claude-api-usage)

### ChatGPT 套餐连接

1. 手表生成这次登录的 PKCE 密钥，只把公开的那一半交给 iPhone。
2. iPhone 打开 OpenAI 登录页，你登录并同意使用套餐。授权结果回到 iPhone 上的本机回调（`127.0.0.1`）。
3. iPhone 把一次性授权码转给手表。授权码单独拿着没有用，兑换它需要手表手里的那一半密钥。手表 App 开着就直接送达；没开的话，系统会在后台唤醒它来接收。
4. 手表向 OpenAI 换取凭证，验证身份令牌的签名，存进自己的钥匙串。iPhone 全程不接触、不保存任何令牌。
5. 之后手表直接请求 OpenAI：拉模型列表、流式问答、令牌快过期时自己续期。

## 装到真机

1. 用 Xcode 打开 `WristAsk.xcodeproj`。
2. 在工程级 Build Settings 设置自己的 Apple Developer 团队（`DEVELOPMENT_TEAM`），并将 `APP_BUNDLE_ID` 从 `org.example.ChatWatch` 改为你有权使用的反向域名标识。两个 App 和测试目标会使用同一套前缀。模拟器编译可关闭代码签名。
3. 选 `WristAsk` 方案，目标选你的 iPhone，运行。这一步只把 iPhone App 装好。
4. 让 Xcode 认到手表（这块手表第一次用于开发时才需要，见下面）。
5. 选 `WristAskWatch` 方案，目标选你的 Apple Watch，运行。Xcode 会把手表登记进签名并装上手表 App。

第一次让 Xcode 认到手表：

Xcode 27 用 Device Hub 配对手表。下面的步骤整理自 Apple 开发者论坛上 Xcode 27 用户的反馈，没有在真机上验证过：

1. Mac 上暂时断开 VPN。手表戴在手上、解锁。Mac 和手表最好连同一个自己的 Wi‑Fi；公司、学校这类多人共用的网络上，手表经常连不上 Mac。
2. 在手表上打开 Settings → Privacy & Security → Developer Mode，手表会重启，重启后再确认一次。
3. 在 Xcode 的 Device Hub 里选 Pair Nearby Device，窗口保持打开。
4. 在手表的 Developer Mode 页面滑到最下面的设备列表，点这台 Mac，输入手表密码，点 Pair。Mac 上会出现 6 位配对码。
5. 如果 Mac 一直停在 Waiting to Pair、不出配对码，或者手表上点了 Pair 又退回去：把 iPhone 完全关机，Mac 和手表保持开着，再配对一次。配对完再开 iPhone。
6. 等 Xcode 准备好手表。第一次要从手表拷贝系统符号，可能要十几分钟。准备好之后，手表会出现在运行目标列表里。

在这之前，手表 App 的签名里只登记了 iPhone。这时从 iPhone 的 Watch App 里点安装，手表会报 "This app cannot be installed because its integrity could not be verified"。这不是 App 坏了，重装 iPhone App 也没用，只能先让 Xcode 认到手表。

第一次连接：

1. 在手表上打开一次 Chat Watch，看到「连接 ChatGPT」页面就行，不必一直开着。
2. 在 iPhone 上打开 Chat Watch，等第一步显示「手表已就绪」，点 **Continue with ChatGPT**。
3. 登录并同意使用套餐。页面会自己关掉，几秒后 iPhone 显示「手表已连接」。

连接完成后，在手表上阅读所选服务的聊天隐私说明并同意。点底部输入框打开 Apple Watch 系统输入，在系统界面选择听写、手写或屏幕键盘。点输入框左侧的「M」选择模型，选好后回到聊天。模型列表里的更多操作可打开最近对话或查看聊天隐私。切换服务会开启新对话，其他服务的聊天不会随请求转发。液态玻璃使用 watchOS 26 及以上的系统效果，较早系统使用同形状的细线输入框。

如果想用 App 的中文九宫格，从「M」进入更多操作，打开「拼音键盘」，再选「拼音输入」。底部输入框仍然打开系统输入。九宫格只支持中文和中文标点，顶部给出候选词。

## 最近聊天与语言

- 最近聊天保留手表上最多 20 段 Chat Watch 对话，可查看、删除，或在所用服务已连接时继续提问。升级后会迁移原先手表上的一段对话。
- iPhone 的「最近聊天」页可开启同步。新版会通过配对连接把最近聊天复制到 iPhone。关闭同步会清除 iPhone 副本。在 iPhone 删除同步中的对话，配对设备重连后也会从手表删除。
- 同步范围是本 App 的对话。第三方服务中的历史记录和另一个 Apple ID 下的设备不参与同步。
- 界面支持英语、简体中文和繁体中文。iPhone 跟随系统或单独为 App 设置的语言，连接后手表随 iPhone 更新，离开手机后保留最近一次语言。其他语言使用英语界面。
- iPhone 跟随系统的浅色或深色外观。打开 iPhone App 时手表自动接收外观变化。iPhone App 完全关闭时，手表保留上次同步的外观。深色下 watchOS 仍会显示系统时钟。

## 目录

| 位置 | 内容 |
|---|---|
| `WristAskCore/` | 核心逻辑（Swift 包）：授权链接、回调解析、换证与续期、身份令牌验签、模型列表、流式问答、错误说明，以及拼音输入法的查词引擎。不依赖界面，带单元测试。 |
| `WristAskWatch/` | 手表 App：聊天界面、模型选择、连接页，以及和 iPhone 的交接。 |
| `WristAsk/` | iPhone App：授权、服务设置、最近聊天同步。 |
| `SharedUI/` | 共用的黑白界面样式、隐私政策和调试诊断记录。 |
| `WristAskUITests/`、`WristAskWatchUITests/` | 界面测试。 |
| `Tools/mock_openai.py` | 本地模拟的 OpenAI 登录和问答服务，用于在模拟器里走完整流程。 |
| `Tools/run_checks.sh` | 一条命令跑完所有检查。 |
| `Tools/make_icon.swift` | 生成方形 App 图标。输出路径之后加 `watch` 可选用手表版，圆形裁切由 watchOS 完成。 |
| `Tools/build_lexicon.py` | 把开源拼音词库转成手表上直接查询的文件 `WristAskWatch/Resources/pinyin.lex`。 |

## 开发和测试

使用 Xcode 27.2 和对应的 iOS / watchOS 模拟器运行时。仅测试核心 Swift 包可运行 `swift test --package-path WristAskCore`。完整检查还需要一对配对的模拟器、Python 3 和 OpenSSL。

```bash
Tools/run_checks.sh
```

它会依次跑：核心逻辑的单元测试；手表界面测试；然后在一对配对的 iPhone + Apple Watch 模拟器上，对着本地模拟服务用真实点按走完整流程：手表 App 关着时首次登录、开着时重新连接、提问、续期、退出登录。

调试版（Debug）支持几个启动参数，发布版里不存在：

| 参数 | 作用 |
|---|---|
| `-demoMode YES` | 手表 App 用内置的示例回答运行，不需要账号和网络。看界面、截图用这个。 |
| `-mockPort 8787` | 这个 App 改连本机的 `mock_openai.py`，而不是 OpenAI。 |
| `-autoAsk "问题"` | 手表 App 启动后自动问一句。 |
| `-resetAccount YES` | 手表 App 启动时清掉已保存的账号。 |
| `-showKeyboard YES` | 手表 App 启动后直接打开拼音键盘。 |
| `-keyboardPreview 5` | 配合上一条：键盘里预填「明天」和一段按键，并显示按住 `5`（JKL）键时的样子，截图用。 |
| `-usePinyinKeyboard YES` | 等同于在设置里打开「拼音键盘」。 |

在 Xcode 里给方案加上 `-demoMode YES`，手表模拟器就能直接看到完整界面。

系统自己拉起的进程（比如后台唤醒手表 App 接收登录结果）带不上启动参数。要让整台模拟器上的调试版都连模拟服务，用环境变量，测完记得撤掉：

```bash
xcrun simctl spawn booted launchctl setenv WRISTASK_MOCK_PORT 8787
```

```bash
xcrun simctl spawn booted launchctl unsetenv WRISTASK_MOCK_PORT
```

`run_checks.sh` 会自己设置并在结束时撤掉。

### 真机排查

调试版的两个 App 会把登录和交接的每一步写进各自的 `Documents/diagnostics.log`，不记录授权码、令牌、邮箱和聊天内容。发布版里没有这个记录。用 `xcrun devicectl list devices` 查询设备标识。将下面的包标识改成编译时使用的值：

```bash
PHONE_BUNDLE_ID="org.example.ChatWatch"
WATCH_BUNDLE_ID="$PHONE_BUNDLE_ID.watchkitapp"
```

```bash
xcrun devicectl device copy from --device "<iPhone 标识>" --domain-type appDataContainer --domain-identifier "$PHONE_BUNDLE_ID" --source Documents/diagnostics.log --destination phone.log
```

```bash
xcrun devicectl device copy from --device "<手表标识>" --domain-type appDataContainer --domain-identifier "$WATCH_BUNDLE_ID" --source Documents/diagnostics.log --destination watch.log
```

## 测试范围

本地模拟服务和自动化测试覆盖配对交接、授权、续期、流式回复、输入和最近对话。各服务的真实联网与输入体验可在配对真机上验证。

## 词库来源

拼音键盘的词库来自 Android 开源项目的 PinyinIME（`rawdict_utf16_65105_freq.txt`，Apache License 2.0），去掉最生僻的字之后约 5.5 万词。许可说明随 App 一起放在 `WristAskWatch/Resources/pinyin-NOTICE.txt`。要重新生成词库文件，先从 [android.googlesource.com](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/) 下载原始词库，再运行：

```bash
python3 Tools/build_lexicon.py /path/to/rawdict_utf16_65105_freq.txt
```

## 需要知道的限制

- 开发签名的有效期取决于你的签名设置。切换签名团队或包标识后，请在 iPhone 上重新连接。
- iPhone 和手表都用原创图标。首次设置需要配对的 iPhone 和配套 App，设置完成后手表可自行联网问答。公开发行前还需要核实 [OpenAI 接入条款](https://openai.com/policies/sign-in-with-chatgpt-terms/) 对拟定发行方式的适用性，并在 App Store Connect 提供公开的隐私政策和审核所需信息。
- 续期令牌有效期 30 天，每次续期都会顺延。超过 30 天没用过手表上的 App，需要用 iPhone 重新连接一次。
- 同意聊天发送后，每次提问会向当前服务发送该对话最多 24 条消息。ChatGPT 与 Grok 的 Responses API 请求设置为 `store: false`。服务仍按各自条款处理和保留请求。Gemini 免费服务可能使用输入与输出改进服务，xAI 的 API 默认保留请求内容 30 天。
- 九宫格键盘只能打中文和中文标点，打不了英文和数字；要打这些用系统的手写或听写。
- 它的整句转换只按词频选词，不看上下文。九宫格一组按键本来就对应多种拼音，所以长句里选错词比全键盘更常见，需要逐词点选。它也不会学习你的用词习惯。
- 用量走的是套餐里的「ChatGPT Work 和 Codex」额度，不是普通聊天的额度。这是 OpenAI 对所有用「Sign in with ChatGPT」的第三方 App 的规定，App 这边选不了。见 OpenAI 帮助中心的 [Using your ChatGPT plan in other apps and sites](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites)。
- 提问计入你的 ChatGPT 套餐用量，在 [ChatGPT 设置 → Usage](https://chatgpt.com/settings/usage) 查看和管理。
- 回答生成到一半时放下手腕，系统可能挂起 App，回答会中断。已生成的部分会保留，可以重试。

## 提交 App Store 前

- ChatGPT 套餐接入遵循 OpenAI 的开源接入流程与服务条款。App Store 发行仍需确认所用接入方式和发行地区适用的条件。[OpenAI 接入条款](https://openai.com/policies/sign-in-with-chatgpt-terms/)
- 核对 Gemini、Claude 与 Grok 应用范围及地区条款，再配置发行地区与年龄分级。Gemini、Grok 接入页会要求确认年满 18 岁。Gemini 对英国、欧洲经济区和瑞士的应用还有付费服务要求。 [Gemini API 条款](https://ai.google.dev/gemini-api/terms) · [Anthropic 商业条款](https://www.anthropic.com/legal/commercial-terms) · [xAI API 条款](https://x.ai/legal/terms-of-service-enterprise)
- App 内已提供分服务发送同意、可撤回设置和隐私政策。提交前还要在 App Store Connect 配置公开的隐私政策和支持网址、如实填写数据披露，并提供审核账号或审核说明。 [Apple 审核指南 §5.1、§5.2.2](https://developer.apple.com/app-store/review/guidelines/#privacy)

## 许可

除另有注明外，项目源码使用 [Apache License 2.0](LICENSE)。生成的拼音词库使用 Android Open Source Project 的数据，其版权、修改说明及许可文本见 [pinyin-NOTICE.txt](WristAskWatch/Resources/pinyin-NOTICE.txt)。第三方 AI 服务的访问及品牌使用遵循各服务的条款。
