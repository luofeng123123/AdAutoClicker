# AdAutoClicker

iOS 16.6 / TrollStore / TrollFools 原位注入的广告弹窗自动点击插件。单文件裸 dylib（无资源包、不依赖 CydiaSubstrate / ellekit），通过 GitHub Actions 自动编译出 `AdAutoClicker.dylib`，在 TrollFools 里直接注入已安装的 App，无需解密 IPA、无需重新打包。

核心思路：**首次人工采集 + 后续自动匹配点击**。默认观察模式只记录不点击；在广告上点悬浮球采集一次关闭/跳过按钮，生成该 App 专属的控件指纹规则，之后相同弹窗出现时自动点击并校验结果。

## 功能

- 悬浮球菜单：采集目标按钮（教学）、开关自动点击、查看日志、分享配置/规则/日志、清空本 App 规则
- 悬浮球/教学窗口层级：基础为 `UIWindowLevelAlert + 1000`，并在每次扫描、窗口变为可见时取当前最高 App 窗口（排除系统键盘/文本窗口）再 +100，自动盖住穿山甲/优量汇等用独立 `UIWindow` 展示的开屏广告；教学窗口始终比悬浮球再高 100
- 扫描所有可见 App 窗口（排除插件自己的悬浮球/教学窗口，以及 `UITextEffectsWindow`、键盘等系统窗口），按评分挑选广告里的关闭/跳过控件
- 教学采集（v0.1.5+）：在点击位置对所有 App 窗口自上而下做 hitTest，跳过系统窗口（旧版会误把 `UITextEffectsWindow` 当目标，采出整屏 `UIWindow` 的废规则）；拒绝把 `UIWindow`/窗口根视图/整屏空白当成按钮，点偏时提示“这里不是按钮，请点在跳过/关闭按钮上重试”；加载 `rules.json` 时自动丢弃 `controlClass` 为 `UIWindow` 的旧废规则并记日志
- 评分信号：目标文本（+3）、精确目标（+1）、倒计时文本（+2）、广告 SDK 类名关键词（+3）、高层级独立窗口（+1）、已采集规则（+5，类名 + 父级类名链 + VC 类 + 文本匹配后不要求固定坐标）
- 满屏乱跑的跳过按钮：候选身份不含坐标与倒计时数字（`跳过 3` / `跳过` 视为同一候选）；按钮被移动、重建或改文字只切换跟踪的最新视图，不重置稳定计时；点击后 0.9s 校验时若同身份候选仍存在则判为失败（避免按钮重建造成“假成功”）
- 高风险词一票否决（支付/购买/开通/订阅/下载/安装/允许/同意/授权/登录/领取/抽奖及英文对应词）
- 防误触：默认观察模式；App 在前台才扫描；用户最近 1.5s 有触摸不点击；控件需稳定可见 0.25s；点击冷却 2s；每分钟最多 6 次；仅对滚动容器外的控件打分；点击后 0.9s 校验控件是否消失，连续失败达 `autoDisableAfterFailures`（默认 5 次）才自动停用该规则
- 校验区分“同一层广告没关掉”与“关掉后又弹了下一层”：点击时记录控件所属的 window / ViewController / 顶层容器；校验时旧控件消失且同指纹控件出现在**新的** window / VC / 容器里，判定本次点击成功（连续广告层不再被误计为失败、不会因此停用规则）；若旧控件消失但同指纹控件仍在同一层，才记失败
- 拟人点击（v0.1.3+）：优先通过外部 `libTouchSynth.dylib` 合成真实 `UITouch`/`UIEvent` 触摸链（`clickMode=auto`，宿主进程里加载了 TouchSynth 就自动启用），并在控件可见区域内随机抖动落点、随机按压时长 60–150ms；稳定后再随机等待 0–350ms 才点，打破“固定毫秒级点击”的机器特征。未加载 TouchSynth 时回退为 `UIControl` 的 down/up 事件，日志会明确标出 `method=control` 并提示安装 TouchSynth
- 每种数据都在宿主 App 沙盒内：`Documents/AdAutoClicker/{config.json, rules.json, logs/}`

## 目录

```text
.
├─ .github/workflows/build.yml   # 推送 main / 打 v* tag 自动编译并上传 dylib
├─ scripts/build.sh              # 本地与 CI 共用的构建脚本
└─ src/
   ├─ AACEntry.m                 # constructor 入口
   ├─ AACManager.{h,m}           # 生命周期、扫描调度、冷却、点击校验、sendEvent hook
   ├─ AACConfig.{h,m}            # 配置与规则读写
   ├─ AACScanner.{h,m}           # 窗口/视图树扫描
   ├─ AACMatcher.{h,m}           # 文本/类名/倒计时/规则评分
   ├─ AACClicker.{h,m}           # TouchSynth 真实触摸 / UIControl 事件点击与可选手势回退
   ├─ AACOverlay.{h,m}           # 悬浮球、教学窗口、菜单、日志页
   ├─ AACLogger.{h,m}            # 文件日志 + NSLog + os_log
   └─ AACUtil.{h,m}              # 文本归一化、祖先链、相对坐标等工具
```

## 编译（GitHub Actions）

1. 推送到 `main` 分支或手动触发 `Build Dylib` workflow。
2. 在 Actions 运行记录底部下载 artifact：`AdAutoClicker-dylib`（即 `AdAutoClicker.dylib`）。
3. 打 tag 会自动创建 Release 并附上 dylib：

```bash
git tag v1.0.0
git push origin v1.0.0
```

产物是 `arm64 + arm64e` 胖二进制，最低部署版本 iOS 14.0，安装名 `@rpath/AdAutoClicker.dylib`。

本地构建（macOS + Xcode）：

```bash
bash scripts/build.sh
```

## 注入（TrollFools）

1. 把 `AdAutoClicker.dylib` 放到设备上“文件”App 能选到的位置（AirDrop、iCloud Drive 或 Filza 拷到 `/var/mobile/Documents`）。
2. 打开 TrollFools，在应用列表里选择目标 App → 注入 → 选中 `AdAutoClicker.dylib`。
3. 强杀目标 App 后重新打开（TrollFools 提示 Respring 时可照做）。
4. 首次启动会出现悬浮球和提示，并在 App 沙盒生成 `Documents/AdAutoClicker/config.json`、`logs/YYYY-MM-DD.log`。
5. App 更新或重装后注入失效，规则和日志仍在，重新注入同一个 dylib 即可；移除时在 TrollFools 里“推出/移除”。

> TrollFools 官方说明：可注入可卸载系统 App、已解密 App Store 应用、以及加密 App Store 应用（仅支持裸动态库）。开发签名/Ad-hoc 调试包无法注入；带完整性校验、反注入、越狱检测的 App 可能闪退，请自行排除。

### 可选：真实触摸点击（解决“被识别为机器点击、点完又弹一层广告”）

部分广告 SDK 会检测点击是否来自真实触摸：旧方式只是 `UIControl sendActionsForControlEvents:`，没有 `UITouch`/`UIEvent` 事件链，也没有触摸时长和落点波动，于是被判定为脚本点击，表现为**自动点掉一层后又弹出下一层广告**。本插件自身不打包第三方代码，改为在运行时检测进程内有没有 [TouchSynth](https://github.com/Gladimore/TouchSynth) 的 `TSTouchSynthesizer`：

1. 从 TouchSynth 的 Releases 下载 `libTouchSynth.dylib`（官方 Release 提供 arm64 + arm64e 版本，约 240 KB，项目未附 License，请自行评估使用）。
2. 在 TrollFools 里对同一个目标 App **同时注入** `AdAutoClicker.dylib` 和 `libTouchSynth.dylib`（两个都选上再点注入）。
3. 强杀重启 App，打开日志目录看当天的 `started` 行：应为 `clickMode=auto touchsynth=YES`，紧接着有 `TouchSynth diagnostics: {...}`。
4. 自动点击时日志会变成 `CLICK method=touchsynth ...`，并有一行 `TouchSynth tap dispatched at screen (x, y) duration=0.1xxs on ...`：落点在控件可见区域内随机偏移，按压时长 60–150ms 随机；若出现 `TouchSynth tap did not finish`，说明该点没有命中可交互视图（或被遮挡）。

没有注入 `libTouchSynth.dylib` 时一切照旧（`touchsynth=NO`，`method=control`），只是无法绕过这类反自动化检测。若安装了 TouchSynth 但想临时改回旧方式，把 `config.json` 的 `clickMode` 设为 `"control"` 即可。该方法不是万能的：TouchSynth 合成的 `UITouch` 在触摸半径、压力等私有属性上仍可能与真手指不同，且只在宿主进程内生效，不能点击系统级弹窗。

## 使用

1. **观察**：默认 `autoClickEnabled=false`。打开有广告的 App，日志会记录 `would-click` / `candidate`（分数、类名、文本、相对坐标、命中原因），不会点击。
2. **采集**：广告出现时点悬浮球 → “采集目标按钮（教学）”→ 顶部出现教学提示条 → 点广告上的关闭/跳过按钮 → 确认“保存并启用自动点击”。插件会生成规则写入 `rules.json` 并把自动点击打开。
3. **自动**：下次出现同类弹窗时，匹配成功后自动点击，日志出现 `CLICK` 与 `verify OK`；如果控件未消失会记 `verify FAILED` 并累计失败次数。
4. 悬浮球菜单可随时切回观察模式、查看日志、分享文件或清空规则。悬浮球可拖动，位置记在宿主 App 的 `NSUserDefaults`。

## 配置说明（config.json）

首次启动自动生成，可直接用 Filza 编辑，或在悬浮球菜单里改开关。主要字段：

| 字段 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | true | 插件总开关（false 时完全不扫描） |
| `autoClickEnabled` | false | 自动点击开关；false 为观察模式 |
| `showFloatingBall` | true | 是否显示悬浮球（改 false 后需重启 App 生效） |
| `showToast` / `showLaunchToast` | true | 点击结果/启动提示 |
| `allowSystemApps` | false | 默认跳过 bundleId 以 `com.apple.` 开头的系统 App |
| `enableGestureFallback` | false | 允许对非 UIControl 的手势视图调用私有 target/action（实验性） |
| `clickMode` | `"auto"` | 点击方式：`auto`/`touchsynth` 表示检测到 TouchSynth 时用真实触摸，否则回退控件事件；`control` 强制只用 `UIControl` 事件（旧行为） |
| `clickDelayJitterMs` | 350 | 候选稳定后再随机等待 0–N 毫秒才点击，避免固定节奏；0 为关闭 |
| `positionFreeRuleMatch` | true | 已采集规则在文本仍匹配时忽略保存的坐标，用于满屏乱跑的跳过按钮；false 则要求位置一致 |
| `scoreThreshold` | 5 | 自动点击阈值；文本 3 + 广告类名 3 = 6；文本 3 + 精确目标 1 + 高层级窗口 1 = 5；文本 3 + 倒计时 2 = 5；已采集规则 5 |
| `scanIntervalMs` | 250 | 扫描间隔毫秒 |
| `stableDuration` | 0.25 | 同一候选需连续稳定可见的时长 |
| `userTouchQuiet` | 1.5 | 用户触摸后静默时长 |
| `clickCooldown` | 2.0 | 两次点击冷却 |
| `maxPerMinute` | 6 | 每分钟点击上限 |
| `verifyDelay` | 0.9 | 点击后校验延迟 |
| `autoDisableAfterFailures` | 5 | 连续校验失败多少次后自动停用该规则；教学重新采集新规则即可恢复（旧规则可在悬浮球“清空本 App 规则”清除） |
| `observeLogInterval` | 2.0 | 同一候选在观察模式下的日志节流 |
| `maxDepth` / `maxNodes` | 12 / 2500 | 视图树扫描限制 |
| `targetTexts` | 跳过、关闭、Skip、Close、×、✕、✖、我知道了、以后再说、Not now、No thanks… | 目标文案；默认不含“确认/确定”以免误触 CTA |
| `riskyWords` | 支付、购买、开通、订阅、下载、安装、允许、同意、授权、登录… | 命中即拒绝，优先于已采集规则 |
| `classKeywords` | splash、interstitial、gdt、csj、buad、ksad、pangle、applovin… | 广告 SDK 类名关键词，避免使用过短的 `ad` 降低误报 |

`rules.json` 是数组，每条规则形如：

```json
{
  "name": "跳过 3",
  "controlClass": "UIButton",
  "rawText": "跳过 3",
  "textNorm": "跳过#",
  "a11yId": "",
  "ancestors": ["SplashAdView", "UIView", "UIWindow"],
  "vcClass": "SplashAdViewController",
  "relFrame": [0.86, 0.035, 0.1, 0.055],
  "enabled": true,
  "hits": 12,
  "fails": 0
}
```

匹配时要求：类名一致、`a11yId`（非空时）一致、父级类名链命中 ≥60%、VC 类（非空时）一致、文本兼容（支持“跳过 3”与“跳过”这种倒计时变化）、相对位置与尺寸误差 ≤0.12。

## 日志

- 路径：宿主 App 沙盒 `Documents/AdAutoClicker/logs/YYYY-MM-DD.log`，超过约 2 MB 轮转为 `.log.old`。
- 同时输出到 `NSLog`（`[AAC]` 前缀）与 `os_log`，可用 Console 查看。
- 悬浮球菜单“查看日志”看最近 300 行，“分享配置、规则与日志”可导出到“文件”/AirDrop。
- 常用事件：`started`（含 `clickMode` / `touchsynth`）、`TouchSynth diagnostics`、`would-click` / `candidate`、`pending`、`CLICK method=...`、`TouchSynth tap dispatched` / `TouchSynth tap did not finish`、`verify OK`（新广告层会带 `NEW layer` / `[next layer already showing]`）、`verify FAILED`、`rule saved`、`rule disabled after N consecutive failures`。

## 兼容性与限制

- 目标环境：iOS 14.0–16.6.1 / 17.0（TrollStore 支持范围），重点适配 iOS 16.6；arm64 / arm64e。
- 只能点击进程内的 UIKit 控件（`UIControl`，或开启手势回退后带 tap 手势的视图）。Flutter、React Native、Unity、Cocos 等自绘画面、WebView 内广告、系统 SpringBoard 弹窗无法处理。
- SwiftUI 的类名通常被混淆，自动信号弱，主要依赖教学采集。
- 插件只拥有宿主 App 原有的权限与沙盒，数据无法跨 App 共享，每个 App 需要采集一次。
- TrollFools 注入会在进程内多出动态库与 `LC_LOAD_DYLIB`，风控严格的 App 可能检测到并闪退或限制功能；请勿注入银行、支付、带反作弊的竞技游戏等。
- 仅用于你有权修改的 App 与设备；请遵守目标 App 的服务条款，不要传播修改后的安装包。

## 故障排查

| 现象 | 排查 |
| --- | --- |
| 开屏广告出现时看不到悬浮球 | 使用 v0.1.1 及以上版本：悬浮球会按当前最高 App 窗口动态置顶；日志中应出现 `overlay level raised to ...`。若广告窗口层级异常（> 1,000,000）可反馈日志 |
| 启动后没有悬浮球 | 看 TrollFools 是否注入成功；看沙盒 `Documents/AdAutoClicker/logs` 是否有 `started`；系统 App 需把 `allowSystemApps` 改为 true 并重启 App |
| 日志有 `would-click` 但没点 | 正常，当前是观察模式；点悬浮球开启自动点击，或保存规则时会自动开启 |
| 自动点击不触发 | 看候选分数是否 ≥ `scoreThreshold`；看是否命中 `riskyWords`；看是否在 `ScrollView` 内被扣分；调低阈值或改用教学采集 |
| 跳过按钮满屏乱跑不触发 | 确认使用 v0.1.2+；日志里规则命中应带 `位置已变`，或出现 `pending view changed (moving/re-created)`；若按钮没有可识别文本（纯图片/手势），需开启 `enableGestureFallback` 并重新采集 |
| 点击后 `verify FAILED` | 目标按钮可能只响应触摸事件或有别的关闭逻辑；`verify: same candidate still present after click` 表示按钮被重建/还在，属失败重试；查看 `CLICK` 的类名/文本是否点对，必要时删除规则重新采集 |
| 点掉一层广告后又弹一层，日志 `CLICK method=control` 且 `touchsynth=NO` | 广告 SDK 判定为机器点击。按上文“真实触摸点击”同时注入 `libTouchSynth.dylib`，重启后确认 `started` 行为 `touchsynth=YES`，`CLICK` 行为 `method=touchsynth`；若仍被识别，检查 `TouchSynth diagnostics` 是否有 `event` 相关项为 0，并查看 `verify FAILED` 后的 `hint:` 日志 |
| 提示“规则连续失败已停用”，自动点击不再执行 | 说明该规则校验连续失败达到上限（默认 5 次）。先看 `rules.json`：若只剩 `controlClass` 为 `UIWindow`、`rawText` 为空、`relFrame` 为 `[0,0,1,1]` 的规则，那是旧版教学采偏的废规则（点到了空窗口），升级 v0.1.5 会启动时自动丢弃，重新采集一次关闭/跳过按钮即可。其他情况看日志定位：`verify FAILED: control still visible`（旧控件还在）多为点击没生效，检查 `CLICK method=` 是否 `control`、是否应安装 TouchSynth；`verify: same candidate still present after click`（旧控件消失但同指纹仍在同一层）多为漫游按钮重建或只是隐藏而非关闭，删除规则重新采集；若日志是旧版 v0.1.3 的 `verify: same candidate` 且广告是一层接一层弹出，升级 v0.1.4+（新逻辑会记为 `NEW layer` 成功）。恢复：悬浮球“清空本 App 规则”后重新采集，或编辑 `rules.json` 把该规则 `fails` 改 0、`enabled` 改 true |
| 注入 `libTouchSynth.dylib` 后 App 闪退 | 先只注入 `AdAutoClicker.dylib` 确认是否本插件问题；再单独注入 `libTouchSynth.dylib` 观察。TouchSynth 依赖私有 UIKit 细节，iOS 小版本差异或 App 自身保护都可能导致不稳定，可移除它退回 `method=control` |
| 注入后 App 闪退 | 在 TrollFools 里移除本插件确认恢复；该 App 可能不适合注入，或需要换用解密后的 TrollStore 版本 |
| App 更新后失效 | 正常现象，重新用 TrollFools 注入 dylib，已有规则保留 |
