# AdAutoClicker

iOS 16.6 / TrollStore / TrollFools 原位注入的广告弹窗自动点击插件。单文件裸 dylib（无资源包、不依赖 CydiaSubstrate / ellekit），通过 GitHub Actions 自动编译出 `AdAutoClicker.dylib`，在 TrollFools 里直接注入已安装的 App，无需解密 IPA、无需重新打包。

核心思路：**自动识别广告层并跳过为主，教学采集为可选兜底**。默认观察模式只记录不点击；开启自动点击后，插件每轮扫描先判断当前窗口/界面是否为广告层，再自动定位“跳过/关闭”控件（文字、倒计时、纯图片小按钮），点击并校验；关掉一层后又弹下一层（按钮换位置）时继续识别并点击。教学采集不再必须，只用于给特殊控件额外加规则分。

## 功能

- 悬浮球菜单：采集目标按钮（教学）、定时坐标点击（抓取坐标）、开关自动点击、查看日志、分享配置/规则/日志、清空本 App 规则；v0.3.1 起悬浮球显示 30 秒后自动隐藏（不影响识别/点击），**三指同时按压屏幕**可再次呼出 30 秒，点悬浮球或进入菜单会重新计时（`ballAutoHideSeconds` / `ballRevealSeconds` 可调，设为 0 关闭自动隐藏）
- 定时坐标点击（v0.4.0+，人工兜底，严格按设置执行）：悬浮球菜单“定时坐标点击”里可抓取任意屏幕位置并设置“延迟秒数 + 触发时机”，进入前台（冷启动或从后台回来）后按各项自己的延迟到点用内置真实触摸点一下该坐标，**不做任何自动识别/修正**；每项可选“每次进入前台”或“仅冷启动一次”，可添加多个不同位置、不同延迟的项（例如 2.0s 点第一层广告右上角、4.5s 点第二层广告右下角）。坐标按竖屏屏幕宽高归一化保存（`x/y` 0–1），换机型不偏；抓取界面有全屏十字准星 + 坐标实时显示 + 2pt 步进微调，已有项可重新抓取位置、改延迟、切换触发时机、停用/启用、删除或清空。观察模式（`autoClickEnabled=false`）下不执行；从菜单保存时会自动开启自动点击。适用于原生识别不到的按钮、以及小程序/WebView 里的开屏广告（需实测 WebView 是否接受合成触摸，日志 `coord tap fire: ... hit=` 可看到点到的视图）
- 悬浮球/教学窗口层级：基础为 `UIWindowLevelAlert + 1000`，并在每次扫描、窗口变为可见时取当前最高 App 窗口（排除系统键盘/文本窗口）再 +100，自动盖住穿山甲/优量汇等用独立 `UIWindow` 展示的开屏广告；教学窗口始终比悬浮球再高 100
- 扫描所有可见 App 窗口（排除插件自己的悬浮球/教学窗口，以及 `UITextEffectsWindow`、键盘等系统窗口），按评分挑选广告里的关闭/跳过控件
- 教学采集（v0.1.5+）：在点击位置对所有 App 窗口自上而下做 hitTest，跳过系统窗口（旧版会误把 `UITextEffectsWindow` 当目标，采出整屏 `UIWindow` 的废规则）；拒绝把 `UIWindow`/窗口根视图/整屏空白当成按钮，点偏时提示“这里不是按钮，请点在跳过/关闭按钮上重试”；加载 `rules.json` 时自动丢弃 `controlClass` 为 `UIWindow` 的旧废规则并记日志
- 自动识别广告层（v0.1.6+）：每个窗口扫描时统计“广告层”信号——广告 SDK 类名/“广告”标识/CTA 文案（立即下载、了解更多、install now…）/跳过文案/倒计时（“跳过 3”“3s”“3秒后跳过”）/高层级窗口；命中即认定该窗口为广告层，主窗口内用 presented VC 时只把弹出的全屏 VC 当作广告层
- 评分信号：目标文本（+3）、精确目标（+1）、倒计时文本（+2）、广告 SDK 类名关键词（+3）、高层级独立窗口（+1）、广告层（+3）、角落（+1，右上/右下/左下）、小按钮（+1，面积 ≤ 屏 6%）、已采集规则（+5，类名 + 父级类名链 + VC 类 + 文本匹配后不要求固定坐标）；文本提取覆盖 `UIButton` 的 `currentTitle`、`titleLabel`、attributedTitle 以及 iOS 15+ 的 `configuration.title`
- 纯图片跳过按钮（无任何文字）：在已认定广告层内，按钮尺寸（≥16pt）、位于右上/右下/左下角、面积小的可交互控件自动达到阈值（3+1+1=5）被点击；自带其他文字的视图（如底部“隐私政策”链接）不加结构分；左上角不加成以免误点 App 返回键；滚动容器内不参与，可通过 `detectImageOnlyButtons=false` 关闭
- 广告层内的自定义跳过控件（v0.1.6+）：广告层内除 `UIControl`/手势视图外，普通 `UIView`（可交互）以及文本命中“跳过/关闭”的 `UILabel` 也参与打分，配合内置真实触摸（`realtouch`）点击其中心（优量汇 GDT 开屏的“跳过”就属于这种非 `UIControl` 视图）；面积超过窗口 30% 的视图扣 8 分并记“整屏容器”，避免点到广告根容器中心（CTA）
- 点击失败后的分级重试（v0.1.7+，v0.1.8 快速升级，v0.1.9 触摸直投/手势喂入，v0.1.10 收录广告 SDK 自研手势）：同一广告层的点击校验失败后不再原样重复，而是按策略逐级升级：`step 0` 内置真实触摸（`realtouch`，自建 `UITouch`/`UITouchesEvent` 经 `[window sendEvent:]` 投递）点真正的“跳过”文本标签（`AACTapTargetInView` 把纯容器解析到内部 `UILabel`，日志 `tap target resolved`）→ `step 1` 换目标内另一落点再点一次（`realtouch-retap`）→ `step 2` 从命中视图沿响应链找可用 `UIControl` 发 down/up 或启用中的 `UITapGestureRecognizer` 直接触发 target/action（`control-chain` / `gesture-chain`，日志打印每级祖先的 `g=` 手势数/`c=` 控件数）→ `step 3` 手势喂入（`gesture-feed`）：自建 `UITouch`+`UITouchesEvent` 喂给命中视图祖先链上的手势识别器（v0.1.10 起不再跳过类名含 `SystemGesture` 的 SDK 自研识别器，如 `GDTSystemGestureRecognizer`，只排除 `_UI` 开头的 UIKit 私有类），让其自身状态机按真实坐标识别（日志 `gesture feed: hit=.. recognizers=类@视图(enabled,state,targets)..`）；若识别器没有 `touchesBegan:/touchesEnded:` 或仍停在 Possible，则兜底直接触发它的 target/action → `step 4` 触摸直投（`direct-touch`）：自建 `UITouch` 对命中视图调用 `touchesBegan:/touchesEnded:`，由 UIResponder 默认转发到祖先的自定义触摸处理 → `step 5` 语义兜底：只在广告层的 SDK 对象（GDT/CSJ 等及其 ivar 引用的 SDK 对象）上查找并调用无参 `skip*`/`close*`/`dismiss*` 动作方法（v0.1.10 排除 `originSkipView`/`skipButtonCenter`/`closeNodes` 这类属性 getter，最多尝试 5 个；`enableSemanticFallback=false` 可关闭）；日志 `semantic fallback: ad objects=[...] matches=N probe=[...]` 列出含关键词的方法名与参数类型，`semantic dump: [...]` 列出 SDK 手势/关闭服务类的方法名；六步都失败后从头循环。每次失败后下一策略在约 0.1–0.15s 内立即执行（跳过冷却/稳定期/随机等待），升级后的复核只等 0.5s（首次仍是 0.4s + `verifyDelay`），保证 5 秒开屏广告在自动关闭前能跑完所有策略，仍受每分钟上限与连续层保护约束。v0.2.0 起：若目标命中链上没有可用 `UIControl` 但存在广告 SDK 自研手势识别器（如 GDT 开屏的 `GDTSystemGestureRecognizer`），step 0 会直接改为手势喂入（日志 `gesture-feed first: ... (step 0 -> 3)`），不再先浪费约 1.5s 做对 GDT 必然无效的 step 0/1；失败升级改为 50ms 后主动补跑一次扫描（`dispatch_after` 触发 `tick`），不再被 250ms 扫描周期量化到约 0.3s；中间失败日志降为 DEBUG，只有整轮策略都失败才记 ERROR 并弹 toast
- 省电扫描（v0.3.1+）：定时扫描不再固定 250ms 常驻——前台无广告信号（无候选且无 `adLayer=1`）超过 2 秒自动降到 `idleScanIntervalMs`（默认 1200ms，约 1/6 频率）；一旦出现广告层/候选立即回到 `scanIntervalMs`（默认 250ms）快扫；App 退到后台/失活时定时器直接停掉（回到前台立即扫一轮），窗口变为可见（`UIWindowDidBecomeVisible`，如开屏广告自建窗口）也会立即触发一次扫描，开屏检测延迟不增加；悬浮球置顶只在启动、回前台、新窗口出现、候选切换时执行，不再每轮调用
- 点击诊断（v0.1.7+，v0.3.0 内置化）：启动打印 `RealTouch diagnostics: {...}`（`UITouch` 私有 ivar、`UITouchesEvent` 初始化方法是否可用）；每次点按前打印 `tap point (x, y) variant=.. target=.. hit=.. gestures=.. control=.. chain=..`，交付时打印 `real touch: window=.. hit=.. target=.. point=(..) duration=.. sendEvent=.. direct=.. control=..`，即该坐标上 UIKit hitTest 命中的视图、祖先链与投递路径
- 倒计时时机（v0.1.7+）：`CLICK` 与 `verify failed` 日志都带 `countdown=N`；可设 `waitCountdownBeforeClick=true` 让它只在倒计时 ≤1 时才点击（用于判断某些 SDK 是否倒计时期间不响应跳过）；v0.1.8 起不再用“倒计时补点”打断策略升级（倒计时 1 的补点会挤掉后续策略）
- 校验时机（v0.1.7+，v0.2.0 收紧）：点击后 0.4s 先查一次（快速关闭的广告立即判成功）；只有“真实触摸（`realtouch`）且命中链上有可用 `UIControl`”时，0.4s 仍可见才会在 `verifyDelay`（默认 0.9s）再查一次（防止关闭动画慢于 0.4s 被误判）；手势喂入、非控件视图及升级后的步骤一律 0.4–0.5s 直接判失败并升级；日志带 `method`/`step`/`countdown`
- 非 `UIControl` 候选点击兜底：内置真实触摸不可用（`realtouch=NO`）时，会尝试候选按钮尺寸（≤窗口 20%）的可点击祖先执行控件事件/手势，不会向上爬到整屏滑动容器
- 满屏乱跑的跳过按钮：候选身份不含坐标与倒计时数字（`跳过 3` / `跳过` 视为同一候选）；按钮被移动、重建或改文字只切换跟踪的最新视图，不重置稳定计时；点击后 0.9s 校验时若同身份候选仍存在则判为失败（避免按钮重建造成“假成功”）
- 高风险词一票否决（支付/购买/开通/订阅/下载/安装/允许/同意/授权/登录/领取/抽奖及英文对应词）
- 防误触：默认观察模式；App 在前台才扫描；用户最近 1.5s 有触摸不点击（冷启动/回到前台只等 `launchTouchQuiet` 默认 0.5s，避免吃掉开屏广告最开始的 1 秒）；控件需稳定可见 0.15s 后再随机等待 0–0.35s 才点击；点击冷却 2s 并按 ±40% 随机波动；每分钟最多 6 次；滚动容器内不参与结构加成；点击后 0.4s 校验控件/广告层是否消失
- 失败重试与连续层保护：旧层未关掉时记一次失败但**不再自动停用规则**，下次换随机落点/时长重试，连续失败到 `ruleFailureWarnThreshold`（默认 5 次）只在日志告警；连续广告层被逐层点击，单轮连续点击达到 `maxChainClicks`（默认 6 次）后暂停 `chainPauseSeconds`（默认 10s）防止死循环
- 校验区分“同一层广告没关掉”与“关掉后又弹了下一层”：点击时记录控件所属的 window / ViewController / 顶层容器；校验时旧控件消失且同指纹控件出现在**新的** window / VC / 容器里，判定本次点击成功（连续广告层不再被误计为失败），随后继续识别并点击新层的跳过按钮（位置变了也按新位置重新定位）；若旧控件消失但同指纹控件仍在同一层，才记失败
- 拟人点击：通过内置 `AACRealTouch` 合成真实 `UITouch`/`UIEvent` 触摸链并经 `[window sendEvent:]` 投递（`clickMode=auto`，v0.3.0 起无需外部 dylib），在控件可见区域内随机抖动落点、随机按压时长 60–150ms；稳定后随机等待 0–0.35s 再点，点击冷却随机波动，两次点击间隔、落点、按压时长都不固定。内置真实触摸不可用时回退为 `UIControl` 的 down/up 事件，日志会标出 `method=control`
- 成功通道记忆（v0.5.6+）：每次点击校验成功后，按目标签名（视图候选 key 或 OCR 文案）把生效的投递通道（`realtouch` / `gesture-feed` / `direct-touch` / `semantic` 等）记到 `Documents/AdAutoClicker/learn.json`（最多 60 条，按最近使用淘汰）；下次遇到同一目标直接先用上次成功的通道，第一次慢、后面快；该通道连续失败次数超过成功数 2 次时自动清除偏好、回退到正常策略轮换（规则本身仍不会停用）。OCR 目标同样按文案记住上次成功的投递方式（手势喂入 / 真实触摸 / 两者同时），下次直接从该方式开始重试
- 每种数据都在宿主 App 沙盒内：`Documents/AdAutoClicker/{config.json, rules.json, learn.json, logs/}`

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
   ├─ AACAdContext.{h,m}         # 广告层识别（CTA/广告标识/倒计时/类名/倒计时/焦点视图）
   ├─ AACMatcher.{h,m}           # 文本/类名/倒计时/广告层/结构/规则评分
   ├─ AACClicker.{h,m}           # 分级点击策略、手势喂入/触摸直投/语义兜底
   ├─ AACRealTouch.{h,m}         # 内置真实触摸合成（UITouch/UITouchesEvent + sendEvent）
   ├─ AACOCR.{h,m}               # 系统 Vision OCR 文字识别（截屏识别 + 坐标换算）
   ├─ AACLearning.{h,m}          # 成功通道记忆（learn.json，按目标签名记住生效的投递通道）
   ├─ AACOverlay.{h,m}           # 悬浮球、教学窗口、坐标抓取与定时坐标点击菜单、日志页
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

产物是 `arm64 + arm64e` 胖二进制，最低部署版本 iOS 14.0，安装名 `@rpath/AdAutoClicker.dylib`。v0.3.1 起构建脚本改用 `-Os` + `-Wl,-dead_strip` + `-Wl,-x` + `strip -x` 压缩体积，并同时产出 **`AdAutoClicker-arm64.dylib`**（单架构，体积约 fat 版一半，只注入普通第三方 App 时用这个即可；`AdAutoClicker.dylib` 保留给需要 arm64e 切片的 App/系统 App）。artifact 里两个文件都会上传。

本地构建（macOS + Xcode）：

```bash
bash scripts/build.sh
```

## 注入（TrollFools）

1. 把 `AdAutoClicker.dylib` 放到设备上“文件”App 能选到的位置（AirDrop、iCloud Drive 或 Filza 拷到 `/var/mobile/Documents`）。
2. 打开 TrollFools，在应用列表里选择目标 App → 注入 → 选中 `AdAutoClicker.dylib`。
3. 强杀目标 App 后重新打开（TrollFools 提示 Respring 时可照做）。
4. 首次启动会出现悬浮球和提示，并在 App 沙盒生成 `Documents/AdAutoClicker/config.json`、`logs/YYYY-MM-DD.log`；点击成功一次后会出现 `learn.json`（成功通道记忆，可删除，删除后重新学习）。
5. App 更新或重装后注入失效，规则和日志仍在，重新注入同一个 dylib 即可；移除时在 TrollFools 里“推出/移除”。

> TrollFools 官方说明：可注入可卸载系统 App、已解密 App Store 应用、以及加密 App Store 应用（仅支持裸动态库）。开发签名/Ad-hoc 调试包无法注入；带完整性校验、反注入、越狱检测的 App 可能闪退，请自行排除。

### 内置真实触摸点击（v0.3.0+，解决“被识别为机器点击、点完又弹一层广告”）

部分广告 SDK 会检测点击是否来自真实触摸：旧方式只是 `UIControl sendActionsForControlEvents:`，没有 `UITouch`/`UIEvent` 事件链，也没有触摸时长和落点波动，于是被判定为脚本点击，表现为**自动点掉一层后又弹出下一层广告**。v0.3.0 起插件内置 `AACRealTouch`（`src/AACRealTouch.{h,m}`），**只需注入 `AdAutoClicker.dylib` 一个文件，不再需要 `libTouchSynth.dylib`**（旧版注入过的可以移除，留着也不会被调用）：

1. 自建私有 `UITouch`（`_window/_view/_locationInWindow/_previousLocationInWindow/_phase/_tapCount/_touchFlags/_touchIdentifier/_timestamp`，setter 优先、ivar 兜底）与 `UITouchesEvent`（`_initWithEvent:touches:` + GSEvent 坐标/状态代理），经 `-[UIWindow sendEvent:]` 投递 `began →（随机 60–150ms 按压）→ ended`；非 `UIControl` 命中视图额外直投 `touchesBegan:/touchesEnded:`。
2. 启动日志应出现 `realtouch=builtin` 和 `RealTouch diagnostics: {...}`；自动点击日志为 `CLICK method=realtouch ...`（换落点重试为 `realtouch-retap`）以及 `RealTouch tap dispatched at screen (x, y) duration=0.1xxs on ...`。
3. 若该 iOS 版本的私有字段不匹配，启动日志为 `realtouch=NO` 并提示退回 `UIControl` 事件（`method=control`）；想强制回旧方式可把 `config.json` 的 `clickMode` 设为 `"control"`。
4. 该实现参考了公开项目 [TouchSynth](https://github.com/Gladimore/TouchSynth) 文档描述的机制并独立重写（未复制其源码）；合成触摸在触摸半径、压力等私有属性上仍可能与真手指不同，且只在宿主进程内生效，不能点击系统级弹窗。

## 使用

1. **观察**：默认 `autoClickEnabled=false`。打开有广告的 App，日志会记录 `candidate` / `would-click`（分数、类名、文本、相对坐标、命中原因）；没有候选时每 2 秒记录一次各窗口的广告层判断（`no candidate; windows: ... adLayer=0/1 cta=.. mark=.. skip=.. countdown=..`），不会点击。
2. **自动**：开启自动点击后，广告出现时插件自己判断广告层并定位跳过/关闭控件，日志出现 `candidate` → `CLICK method=...` → `verify OK`；关掉一层后若又弹新层，会记 `NEW layer` 并继续点击新层按钮。
3. **采集（可选兜底）**：若某个特殊控件自动识别不到，再点悬浮球 → “采集目标按钮（教学）”→ 点该按钮 → 确认保存，规则作为 +5 分信号参与匹配。教学提示条是屏幕中下方的小条（不占顶部、可拖动），不会遮挡右上角/底部的跳过按钮；抓取坐标的提示条同样缩小靠左并可拖动。
4. **定时坐标点击（可选兜底，v0.4.0+）**：点悬浮球 → “定时坐标点击（抓取坐标）”→ “新增：抓取坐标”，趁广告还在屏幕上时点/拖动十字准星对准跳过按钮（底部显示坐标，可用 ◀▶▲▼ 每次 2 点微调）→ “确定” → 输入延迟秒数并选择“保存：每次进入前台”或“保存：仅冷启动一次”。之后每次进入前台（按所选触发时机）到点会在该位置用真实触摸点一下；日志出现 `coord tap scheduled` → `coord tap fire: ... window=... hit=...` → `coord tap finished`。多个广告层就再新增几项，例如 2.0s 点右上、4.5s 点右下。点菜单里已有项可重新抓取位置、修改延迟、切换触发时机、停用/启用或删除；点错了随时改。
5. 悬浮球菜单可随时切回观察模式、查看日志、**清除本 App 日志**（只删当前 App 沙盒里的插件日志文件，含 `.old` 与历史日期，配置和规则不动）、分享文件或清空规则。悬浮球可拖动，位置记在宿主 App 的 `NSUserDefaults`。悬浮球启动约 30 秒后自动隐藏；隐藏后**三指同时按压屏幕**即可重新显示 30 秒（再次自动隐藏），点悬浮球或打开菜单会重新计时；隐藏只影响球本身，自动识别和点击继续工作。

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
| `clickMode` | `"auto"` | 点击方式：`auto`/`touchsynth` 使用内置真实触摸（不可用时回退控件事件）；`control` 强制只用 `UIControl` 事件（旧行为） |
| `clickDelayJitterMs` | 350 | 候选稳定后再随机等待 0–N 毫秒才点击，避免固定节奏；0 为关闭（开屏广告只有 3–5 秒，不宜设太大） |
| `clickCooldownJitter` | 0.4 | 点击冷却的随机波动比例，实际冷却 = `clickCooldown` × (1 ± jitter) 内的随机值 |
| `detectImageOnlyButtons` | true | 广告层内纯图片跳过按钮的结构识别（角落 + 小尺寸 + 可交互） |
| `positionFreeRuleMatch` | true | 已采集规则在文本仍匹配时忽略保存的坐标，用于满屏乱跑的跳过按钮；false 则要求位置一致 |
| `scoreThreshold` | 5 | 自动点击阈值；文本 3 + 广告类名 3 = 6；文本 3 + 倒计时 2 = 5；广告层 3 + 角落 1 + 小按钮 1 = 5（纯图片按钮）；已采集规则 5 |
| `scanIntervalMs` | 250 | 快扫间隔毫秒（有广告层/候选时） |
| `idleScanIntervalMs` | 1200 | 空闲扫描间隔毫秒（2 秒内无广告层/候选时自动降频；v0.3.1+） |
| `ballAutoHideSeconds` | 30 | 悬浮球显示多少秒后自动隐藏（0 = 不自动隐藏；隐藏期间识别/点击照常运行） |
| `ballRevealSeconds` | 30 | 三指同时按压屏幕呼出悬浮球后显示多少秒 |
| `coordTaps` | `[]` | 定时坐标点击项数组，每项 `{x, y, delaySeconds, trigger, enabled, label}`（v0.4.0+）；通常用悬浮球菜单抓取生成，也可手动编辑，见下方示例 |
| `stableDuration` | 0.15 | 同一候选需连续稳定可见的时长（略小于扫描间隔，下一轮扫描即可点击） |
| `userTouchQuiet` | 1.5 | 用户真实触摸后的静默时长 |
| `launchTouchQuiet` | 0.5 | 冷启动 / 回到前台后的静默时长（开屏广告紧随启动出现，只需避开启动瞬间） |
| `configVersion` | 6 | 配置结构版本；旧版 config.json 首次加载时自动迁移（`stableDuration` 0.25→0.15、`clickDelayJitterMs` 上限 350、删除废弃键；v0.4.4 起 `maxDepth`≤12→24、`maxNodes`≤2500→5000；v0.5.3 起 `ocrForegroundSeconds` 12→15；v0.5.4 起 `ocrIdleIntervalMs` 默认 3000；v0.5.5 起 `ocrForegroundSeconds` 默认 20 且 `ocrIdleIntervalMs` 默认 0） |
| `clickCooldown` | 2.0 | 两次点击冷却 |
| `maxPerMinute` | 6 | 每分钟点击上限 |
| `verifyDelay` | 0.9 | 第二次校验延迟；仅对“真实触摸点击且命中链上有可用 `UIControl`”生效，其余情况 0.4–0.5s 即判失败升级 |
| `waitCountdownBeforeClick` | false | 仅在“跳过”倒计时 ≤1 时才点击；默认 false（立即点并按策略快速升级） |
| `enableSemanticFallback` | true | 允许最后一级语义兜底（在广告 SDK 对象上调用无参 skip/close/dismiss 方法）；false 则跳过该级 |
| `ruleFailureWarnThreshold` | 5 | 连续校验失败达到多少次后写一条告警日志；规则不会自动停用，仍会换落点重试 |
| `maxChainClicks` / `chainPauseSeconds` | 6 / 10 | 连续广告层单轮最多连点几次，达到后暂停多少秒 |
| `observeLogInterval` | 2.0 | 同一候选在观察模式下的日志节流（无候选时的窗口上下文日志也按此节流） |
| `maxDepth` / `maxNodes` | 24 / 5000 | 视图树扫描限制（v0.4.4 调大：React Native 弹窗/小悬浮窗广告层级深、节点多，旧的 12/2500 容易扫不到） |
| `targetTexts` | 跳过、关闭、Skip、Close、×、✕、✖、我知道了、以后再说、Not now、No thanks… | 目标文案；默认不含“确认/确定”以免误触 CTA |
| `countdownPatterns` | 3 条默认正则（见下） | “弱跳过”倒计时文案正则（忽略大小写、匹配原始文本、长度 ≤64 字符），用于不含“跳过/关闭”但实际是跳过按钮的文字，如 `广告5s`、`5秒后跳过`、`跳过3`；可自行增删，非法正则会被忽略（v0.4.3+） |
| `detectCountdownLabels` | true | 是否启用 `countdownPatterns` 的候选收集与评分；false 时忽略这些正则（v0.4.3+） |
| `enableOCR` | true | 系统 Vision OCR 文字识别兜底（v0.5.0+）：视图树扫描没找到候选时，截屏识别“跳过/关闭/跳过广告/关闭广告/广告Ns”等文字并按坐标点击；适合文字不在 UIKit 文本字段里的广告（React Native 新架构、WebView、Flutter/画布、图片文字） |
| `ocrForegroundSeconds` | 20 | 回到前台后的前 N 秒按 `ocrIntervalMs` 运行 OCR（0 = 一直按快速间隔） |
| `ocrIntervalMs` | 700 | 前台热窗口内 OCR 运行间隔毫秒（视图树无候选时） |
| `ocrIdleIntervalMs` | 0 | 热窗口结束后是否继续降频 OCR 的间隔毫秒（默认 0 = 20 秒后停止，省电；若想覆盖 20 秒后才出现的连环悬浮窗可设 3000 左右） |
| `ocrStableSeconds` | 0.35 | OCR 文字需连续出现多久才点击（防识别抖动误触） |
| `ocrFailureSuppressSeconds` | 2 | 点击后 OCR 复检文字仍在时，该文案冷却多少秒内不再点；冷却后换另一种投递方式重试（手势喂入 ↔ 真实触摸 ↔ 两者同时） |
| `riskyWords` | 支付、购买、开通、订阅、下载、安装、允许、同意、授权、登录… | 命中即拒绝，优先于已采集规则 |
| `classKeywords` | splash、interstitial、gdt、csj、buad、ksad、pangle、applovin… | 广告 SDK 类名关键词，避免使用过短的 `ad` 降低误报 |

`countdownPatterns` 默认值（JSON 里反斜杠需双写，如 `"\\d"`）：

```json
"countdownPatterns": [
  "(?:广告|广告中|ad)\\s*\\d{1,2}\\s*(?:s|秒)",
  "\\d{1,2}\\s*(?:s|秒)\\s*(?:后)?\\s*(?:跳过|关闭|skip|close)",
  "(?:跳过|关闭|skip|close)\\s*[:：]?\\s*\\d{1,2}"
]
```

命中 `countdownPatterns` 的短文本（≤16 字）只有在“广告层 + 在广告焦点视图内 + 非滚动容器 + 按钮尺寸”时，才会额外得到角落（+1）和小按钮（+1）加分，配合倒计时（+2）与广告层（+3）共 7 分，超过默认阈值 5；正文里大块的“广告 x 秒”不会加分。修改后需重启 App 生效。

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

`coordTaps` 存在 `config.json` 里，是人工设置的定时坐标点击数组：

```json
"coordTaps": [
  {
    "label": "2.00s @ (0.900, 0.060)",
    "x": 0.900, "y": 0.060,
    "xPt": 351.0, "yPt": 50.4,
    "delaySeconds": 2.0,
    "trigger": "foreground",
    "enabled": true,
    "createdAt": 1790000000
  },
  {
    "label": "4.50s @ (0.800, 0.930)",
    "x": 0.800, "y": 0.930,
    "xPt": 312.0, "yPt": 781.2,
    "delaySeconds": 4.5,
    "trigger": "launch",
    "enabled": true
  }
]
```

- `x`/`y`：相对竖屏屏幕宽高的归一化坐标（0–1），`xPt`/`yPt` 仅记录抓取时的原始点供日志核对。
- `delaySeconds`：从 App 变为前台激活（`UIApplicationDidBecomeActiveNotification`）开始计时的秒数，0–600，可填小数；多个项各自的延迟互不影响（到点顺序执行，不叠加等待）。
- `trigger`：`foreground` = 每次进入前台（冷启动 + 从后台返回）都执行；`launch` = 仅进程冷启动后的第一次激活执行。默认 `foreground`，缺省 `enabled` 视为 true。
- 执行条件：App 处于前台 Active、`autoClickEnabled=true`、悬浮球菜单/教学/抓取界面未打开；不做文本识别、倒计时等待、随机抖动、冷却或校验，完全按设置执行；切到后台会取消本次尚未到点的项。

## 日志

- 路径：宿主 App 沙盒 `Documents/AdAutoClicker/logs/YYYY-MM-DD.log`，超过约 2 MB 轮转为 `.log.old`。
- 同时输出到 `NSLog`（`[AAC]` 前缀）与 `os_log`，可用 Console 查看。
- 悬浮球菜单“查看日志”看最近 300 行，“分享配置、规则与日志”可导出到“文件”/AirDrop。
- 常用事件：`started`（含 `clickMode` / `realtouch=builtin` / `waitCountdown` / `semanticFallback`）、`RealTouch diagnostics`、`Built-in real touch enabled`、`real touch: window=... hit=... target=... sendEvent=... direct=...`、`scan interval -> 250ms (ad signal)` / `idle`（扫描频率切换，DEBUG）、`floating ball auto-hidden` / `floating ball shown`、`three-finger press: revealing floating ball for 30s`、`RealTouch tap dispatched` / `RealTouch tap finished` / `RealTouch tap did not finish`、`tap target resolved`（容器→文本标签）、`tap point ... hit=... chain=...`（点按坐标上的命中视图链）、`response chain`、`semantic fallback`、`gesture-feed first`（step 0 直接提升为手势喂入）、`next strategy for ... step X -> Y`（DEBUG）、`countdown reached N: retrying fresh touch tap`、`would-click` / `candidate`、`top candidates`（每 2 秒节流输出前 3 名，含低分候选和 `整屏容器` 等原因）、`pending`、`CLICK method=... step=... countdown=...`、`verify OK`（新广告层会带 `NEW layer` / `[next layer already showing]`）、`verify failed`（DEBUG，整轮失败才记 `all click strategies failed` ERROR）、`rule saved`、`rule failed N times in a row`、`learn: <签名> channel=<通道> -> preferred=<通道> (ok=N fail=M)`（记录成功通道）、`learn failure: <签名> channel=<通道> (ok=N fail=M)`（DEBUG，失败计数，必要时带 `preference cleared`）、`learned channel: <签名> -> gesture-feed (step 3)`（命中记忆偏好，直接从该策略起步）、`ocr learned channel: <文字> -> realtouch (start attempt=1)`（OCR 目标命中记忆偏好，直接从该投递方式开始）；定时坐标点击：`coord tap saved/updated #N: delay=... trigger=... point=(...)`、`coord taps updated` / `coord tap #N deleted` / `coord tap #N changed`、`coord grab started` / `coord grab cancelled`、`ocr candidate text=... score=... conf=... box=(...) reason=...`（或观察模式 `ocr would-click`）、`ocr no-match texts: ...`（OCR 看到含广告/跳过/关闭字样但没达标的文字，DEBUG）、`ocr gesture path: preferGestureFeed=1 fed=...`、`ocr CLICK method=... text=... score=... point=(...) screen=(...) window=... hit=...`、`ocr verify OK: target view gone after click (...)`（点击的弹窗视图已消失，即使同样文字立刻又出现也按新弹窗处理，v0.5.2+）、`ocr verify OK: text gone after click (...)`、`ocr texts: 文字@(x,y,w,h,c0.95) | ...`（每次 OCR 识别到的文字与置信度，DEBUG，节流输出）、`ocr verify failed: text still visible ... suppressing Ns, next delivery attempt=N`、`ocr unavailable: ...`；`teach: hit=... covers N% of window, refined to text leaf=... text=...`（教学落点是大容器时自动细化到文字节点，v0.4.4+）、`dropped N invalid rule(s) (whole-window / full-screen container target)`（加载时丢弃整窗/整屏容器规则）、`logs cleared by user: removed N file(s)`（菜单清除本 App 日志，v0.4.3+）、`coord tap scheduled (activation #N): delay=... trigger=...`、`coord tap fire: ... window=... hit=...`、`coord tap gesture path: preferGestureFeed=1 fed=...`、`coord tap gesture feed: hit=... recognizers=...`（命中链上的手势识别器，v0.4.2+）、`coord tap gesture feed: fed ... state->...`、`coord tap finished: finished=1`、`coord tap skipped: observation mode (autoClickEnabled=NO)` / `no tappable window` / `floating-ball menu / panel is open`。

## 兼容性与限制

- 目标环境：iOS 14.0–16.6.1 / 17.0（TrollStore 支持范围），重点适配 iOS 16.6；arm64 / arm64e。
- 只能自动识别/点击 UIKit 视图树里的控件：纯图片按钮靠“广告层 + 角落 + 小尺寸”结构识别（无文字、位于左上角或面积过大的按钮识别不到）。WebView 内广告、Flutter、React Native 新架构、Unity、Cocos 等自绘画面、系统 SpringBoard 弹窗目前无法靠视图树自动识别；v0.5.0+ 增加了系统 Vision OCR 兜底（`enableOCR`）：视图树找不到候选时截屏识别屏幕上的“跳过/关闭/关闭广告/广告Ns”等文字并点击其坐标，可覆盖这类自绘文字广告；OCR 认不出的纯图片/图标类画面仍可尝试“定时坐标点击”人工兜底（v0.4.2+ 对 React Native 等使用手势喂入，v0.5.0 同样用于 OCR 点击）。OCR 只在回到前台后的 `ocrForegroundSeconds` 秒内运行，正常浏览时不跑。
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
| 自动点击不触发 / 找不到跳过按钮 | 先看 `started` 行 `realtouch=builtin/NO`：`NO` 说明该 iOS 版本的私有 `UITouch` 字段不匹配，真实触摸不可用，会退回 `method=control`。再看日志里的 `top candidates`（每 2 秒前 3 名，含低分候选）：目标按钮是否存在、分数差多少、是否被记了 `整屏容器`；没有候选则看 `no candidate; windows: ...` 的 `adLayer=0`（广告层信号不足，常见于 WebView、Flutter/Unity 自绘，把这几行日志发给开发者） |
| 自动点击不触发 | 看候选分数是否 ≥ `scoreThreshold`；看是否命中 `riskyWords`；看是否在 `ScrollView` 内被扣分；调低阈值或改用教学采集 |
| 跳过按钮满屏乱跑不触发 | 确认使用 v0.1.2+；日志里规则命中应带 `位置已变`，或出现 `pending view changed (moving/re-created)`；若按钮没有可识别文本（纯图片/手势），需开启 `enableGestureFallback` 并重新采集 |
| 点击后 `verify failed` | 目标按钮可能只响应触摸事件或有别的关闭逻辑；`verify: same candidate still present after click` 表示按钮被重建/还在，属失败重试；查看 `CLICK` 的类名/文本是否点对，必要时删除规则重新采集 |
| 点掉一层广告后又弹一层，日志 `CLICK method=control` 且 `realtouch=NO` | 广告 SDK 判定为机器点击。确认 `started` 行是否 `realtouch=builtin`；若为 `NO`，检查 `RealTouch diagnostics` 里哪个 `touch.*` 或 `event.*` 为 0 并把日志发给开发者；`CLICK` 应为 `method=realtouch` 而非 `method=control` |
| 提示“规则连续失败已停用” | 这是 v0.1.1–v0.1.5 的行为，v0.1.6 起规则不再自动停用，失败只告警并换随机落点/时长重试。旧版若只剩 `controlClass` 为 `UIWindow`、`rawText` 为空、`relFrame` 为 `[0,0,1,1]` 的规则，那是教学采偏的废规则，v0.1.5+ 启动时会自动丢弃。若升级后仍有点不掉的情况：`verify failed: control still visible` 看 `CLICK method=` 是否 `control`（应为 `realtouch`）；`verify: same candidate still present after click` 表示同一层内按钮还在，查看 `CLICK` 的类名/文本/坐标是否点对；连续多层广告会记 `NEW layer` 并继续点新层 |
| 升级 v0.3.0 后启动 `realtouch=NO` | 内置真实触摸依赖私有 UIKit 字段，当前 iOS 版本布局不同；此时自动退回 `UIControl` 事件（`method=control`）仍能点常见按钮，把 `RealTouch diagnostics` 日志发给开发者适配 |
| 定时坐标点击不生效 | 依次看日志：保存后应有 `coord tap saved #N: ...`；进入前台应有 `coord tap scheduled (activation #N)`；到点应有 `coord tap fire: ... window=... hit=...`。若只有 `coord tap skipped: observation mode` 说明是观察模式（菜单保存时会自动开启自动点击，检查 `autoClickEnabled`）；`no tappable window at ...` 说明该坐标没有可点窗口；`coord tap fire` 有但没点掉广告就核对抓取的坐标/延迟是否对准，或点菜单里已有项“重新抓取位置”。若是 React Native 等自绘页面（`hit=RCTTextView` 等非 `UIControl`），v0.4.2+ 看 `coord tap gesture path: preferGestureFeed=1` 与 `coord tap gesture feed: hit=... recognizers=...` 是否有 `RCTTouchHandler` / `RCTSurfaceTouchHandler` 且 `fed ... state->` 不为 Possible 或紧随 `targets invoked directly`；若识别器列表为空或 `fed=0`，把这几行日志发给开发者 |
| 小悬浮窗广告（关键词“关闭广告”）自动跳过不了 | 先看日志 `no candidate; windows: ...`：若 `nodes` 已接近 `maxNodes` 且 `adLayer=0`（v0.4.3 及更早的 `nodes=800`）说明广告层检测没扫到弹窗，升级 v0.4.4+（广告层检测改 BFS、默认 `maxDepth=24`/`maxNodes=5000`）。若 v0.4.4+ 节点数正常但仍 `mark=0 skip=0`，说明文字不在可读的 UIKit 字段里（RN 新架构自绘/WebView 等），v0.5.0+ 会走 Vision OCR 兜底：看日志 `ocr candidate text=...` → `ocr gesture path` / `ocr CLICK method=...` → `ocr verify OK`；`ocr unavailable: ...` 表示 Vision 调用失败；`ocr no-match texts: ...` 说明 OCR 看到了文字但没匹配上跳过词/倒计时正则，把该行发给开发者。教学采集若点到整屏容器，v0.4.4+ 会自动细化到落点下的文字节点并拒绝保存整屏规则；旧的全屏废规则加载时自动丢弃（`dropped N invalid rule(s)`） |
| 注入后 App 闪退 | 在 TrollFools 里移除本插件确认恢复；该 App 可能不适合注入，或需要换用解密后的 TrollStore 版本 |
| App 更新后失效 | 正常现象，重新用 TrollFools 注入 dylib，已有规则保留 |
