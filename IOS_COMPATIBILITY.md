# iOS 14 / 15 / 16+ 版本兼容性沉淀（老总令 2026-10-21：低版本高版本兼容是大问题，必须沉淀）

> 立规：2026-10-21 老总令 ——「iOS16-15-14 低版本和高版本兼容问题，这个也是大问题，今天这么久才修复好，要沉淀一下记忆和文档，同步发给 dsh{8040桥}」。
> 本文是 **iOS 版本兼容问题的唯一权威清单**。任何新功能 / 修复 / 发版前必过一遍本文。
> 配套必读：`AGENTS.md`（铁律）、`REGRESSION.md`（R01~R20 问题清单）、`_diag/regression.js`（闸门）。

---

## 一、兼容矩阵与现状

| iOS 版本 | 状态 | 关键差异 |
|---|---|---|
| 14.x | ✅ 支持（MinimumOSVersion 14.0） | ITP 隐私策略最严；WKWebView 老 API 行为；无部分新 CSS |
| 15.x | ✅ 支持 | 同 14，另 Safari 15 部分新 CSS 支持 |
| 16.0~16.3 | ✅ 支持（**要过 R10 与 R22 改写器**） | **RegExp lookbehind 与 ES2022 static 块 16.4 才支持**——这是两大白屏源 |
| 16.4+ | ✅ 支持 | lookbehind 原生可用，改写器白名单仍必须工作 |
| 17+ | ✅ 理论通吃 | 未实测，按 16.4+ 对待 |

装机路径：TrollStore（巨魔）安装，iOS 16.3 巨魔冻结老机型是**性能下限基准**（插件 bundle 解析实测 20~40 秒）。

---

## 二、兼容铁律（每条都踩过坑，逐条带案例）

### C1 🔴 RegExp lookbehind —— iOS < 16.4 直接 SyntaxError 白屏（R10，史上最大事故）
- DSH vendor 代码含 lookbehind 正则（如 `(?<=\[)` 邮箱正则），iOS 16.3 的 JavaScriptCore **不支持** → JS 整体解析失败 → **白屏**。
- 解法：电脑端 `dsh-anywhere`（v1.0.6+）代理层通用改写器——未知形态 `stripLookbehinds()` 剥离、`v` flag → `u`；已知形态走 `allowedPrev` 白名单，**白名单必须含 `[`**（vendor 邮箱正则是数组元素写法，漏了就白屏）。
- 红线：
  1. **App 侧只探测、不改写**（改写只允许发生在代理层）；
  2. **grep 判定 lookbehind 不可信**（字符串同形文本误报），必须 `_diag/ast_audit.js`（acorn AST）；
  3. `node_modules/dsh-anywhere` 是符号链接指向源码仓库，改它=改源码，兜底靠 git；
  4. 插件包名是 `dsh-anywhere-hub`（本项目独有命名，npm 上无同名包），唯一安装方式 `pnpm add github:liushQAQ/dsh-anywhere-hub`；插件实例 id 仍为 `dsh-anywhere`，配置键与数据目录不变。

### C2 🔴 iOS 14 / 15 ITP 隐私策略拦截（局域网 http 加载）
- WKWebView 在低版本 iOS 上 ITP 会拦「跨域本地网络访问」，导致 3081/3083 局域网页加载异常。
- 解法（`ViewController.setupUI()` 已内置，勿删）：
  ```swift
  config.preferences.javaScriptEnabled = true
  config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
  config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
  ```
- 附带：`viewport-fit=cover` 在 WKWebView 不可靠，`env(safe-area-inset-top)` 恒 0 —— 状态栏高度一律走**原生下发**（`publishStatusBarHeight()` → `__dshSetStatusBar` / `--dsh-sb-native`），**绝不信页内 env()**。

### C3 🔴 JS 弹窗在低版本静默丢失
- `WKUIDelegate` 必须实现 `alert` / `confirm` 面板——不实现时 JS `alert()/confirm()` 在部分 iOS 版本**什么都不发生**（点按钮无反应，看起来像「点了没反应」的假 bug）。

### C4 🔴 JS 几何 shim 在真机「某环境整体死亡」
- 实测（v1.0.127 真机实锤）：同一份注入 JS，沙箱全活、真机可能**整体死亡**（原因未完全查明）。
- 对策：**CSS 直修兜底通道**——顶栏等关键布局必须同时有 CSS 注入兜底（`--dsh-sb-native` 公式），JS 死了 CSS 兜底，真机无论哪条通道活着布局都在位。
- 闸门场景 E 专门模拟「只注 CSS、绝不注 JS」。

### C5 🔴 原生层位移闸门测不出（R18，2026-10-20 惨案）
- 闸门跑在浏览器里，`webViewTopConstraint` / contentInset / scrollView 位移、归属判定（`isCurrentServiceDSH`）**永远测不出**——v1.0.125~129 四版白修的根源。
- 对策：凡「沙箱绿、真机错」→ **第一步真机截图逐条带像素对拍**归因；「整页/整块平移」先查原生约束与归属标记。
- 归属红线：任何 `loadURLString` 对 DSH 地址禁传 `markAsDSHService:false`（重试/清缓存已修并自愈）。

### C6 🔴 老机型性能：白屏诊断采样点必须后移
- iOS 16.3 巨魔冻结机型上插件 bundle（约 14MB）解析要 **20~40 秒**——把「解析慢」误判成「白屏」会弹假错误页。
- 对策：`startWhiteScreenDiagnostics()` 采样点 15 / 35 / 70 秒，只有**最后一针**仍空才判白屏；连接超时保护在 `didCommit`（响应头到达）即取消。
- 前置：归属标记被写坏时白屏诊断被整段跳过（R18 连坐）——归属红线同时保诊断。

### C7 🔴 巨魔（TrollStore）安装升级
- App 内检测更新：自建下载通道（**必须跟随重定向**，根治 TrollStore 下载器 301 报错）+ 下载后直调巨魔本地安装。
- 更新清单走 `releases/latest.json`（统计网关 /dl/ 对外）。
- **全部历史构建保留**，严禁覆盖；版本号 = `1.0.x(build)`，build = `github.run_number`。
- 🔴 **`apple-magnifier://` 的 `open()` 回 true ≠ 巨魔接手**（R102，2026-11-29 v2.2.28）：TrollStore ≥1.3 是「劫持」系统自带的 apple-magnifier 协议，且必须先在 巨魔 → 设置 → Security → **URL Scheme Enabled** 打开并 Rebuild 图标缓存才生效；开关没开时该 scheme 归苹果放大镜组件，`open()` 照样成功 → App 误判已跳转，用户看到「点了没反应」。`trollstore://` 在 TS2 上根本没注册（官方刻意不留独立 scheme 防越狱检测），永远失败。**判据只能是本 App 是否离开前台**（open 后 1.8s 仍 active = 假成功，继续降级）。
- **本地 `file://` 包绝不能交给 scheme**：沙箱隔离，巨魔进程读不到本 App 的 tmp 文件。可靠路径 = 包落到 `Documents/Updates/`（Info.plist 需 `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`）→「文件 → 我的 iPhone → DSHios → Updates」→ 巨魔内 Install App 手选包。
- **旧版是签名装的（自签/AltStore/Sideloadly）必须先长按删除**，否则巨魔拒绝覆盖别的签名身份，报 **171**。
- 发版后**必须用网关日志确认设备 build 真的换掉**：`ua=DSHios/<build>` 只读日志即可判定装机成败，严禁把「已发包」当成「已装机」。

### C8 🔴 WebKitWebProcess 死循环（版本无关，会连坐）
- DSH 前端偶发死循环烧满 WebKitWebProcess，`evaluateJavaScript` 永久挂起（零注入裸页面也复现，非 App 侧问题）。
- 对策：闸门 `p.evaluate` 30 秒哨兵 + 18 分钟看门狗 + 「无法校验」分类（undefined 绝不能默认成绿）；重启 DSH 后指纹会变（如 `reqq24` → `y75j21`）。

### C9 🔴 ES2022 类静态初始化块 `static { ... }` —— iOS < 16.4 直接 SyntaxError 白屏（R22，2026-10-28 闭环）
- DSH NEXT 官方前端入口包（如 `index-BXV-oxvX.js`）内含类静态初始化块 `static { ... }`（Cordis 框架特性），iOS 16.4 才支持。iOS 16.3 及更低版本的 JavaScriptCore 遇到 `static` 后的 `{` 直接抛出：
  `SyntaxError: Unexpected token '{' @ .../assets/index-BXV-oxvX.js:9`，导致主入口包整个解析失败，页面彻底白屏。
- 解法：
  1. 电脑端 `dsh-anywhere`（`proxy.mjs`）与 `port-manager`（`server.cjs`）代理层通用改写器：自动将 `static { ... }` 识别并安全降级为等价执行时机与语义的静态属性初始化器 `static _sb_<N> = (() => { ... })();`；
  2. 缓存破冰：升级 ETag 前缀版本（`pcf2-`），避免手机端命中未修复的旧本地缓存；
  3. App 侧：白屏报错界面的「重试」按钮全面对齐 `clearWebCacheAndReload()`，一键清空旧缓存并重试。

### C10 🔴 多端全版本兼容战略：无缝识别旧版本，全链路向下自适应支持（2026-10-28 老总明令立规）
- **核心原则**：**绝不搞安装限制或一刀切强制升级，严禁弹窗阻断打扰玩家！必须做到服务端/代理层无缝识别旧版本、全链路向下自适应支持。**
- **立规原因**：
  1. 玩家网络与设备环境多样：巨魔（TrollStore）或越狱机型升级需重签重装，强推弹窗死锁极度粗暴且伤害体验，导致用户流失与客诉；
  2. 版本差异不仅在 App 侧，还存在于「电脑宿主版本（2.0.18 vs 2.0.20 NEXT）」与「iOS 引擎版本（14/15/16.3 vs 16.4+）」的多维交织；
  3. 把复杂度收拢在服务端改写层，把简单无感留给玩家，无论玩家使用何种版本组合，均可零门槛秒开使用。
- **向下自适应落地架构**：
  - **宿主自适应**：改写器采用「语法特征探测」而非写死版本号。老版 DSH 宿主（无 static 块）命中为 0 直接原样放行，零额外开销；新版 DSH NEXT 自动降级；
  - **App 客户端自适应**：老版 App（1.0.x / 2.0.x）连入更新后的 3083 端口，直接享受语法修复与全套 Polyfill，无需更新 App 即可直接复活；
  - **升级提醒规范**：绝不使用模态死锁遮罩，仅在设置/关于页做柔性版本提示，玩家自愿随时一键更新，不打断正常对话与工作。

### C11 🔴 字符串形态 lookbehind：`new RegExp("(?<=…)")` 运行期编译——字面量改写器的盲区（2026-11-01，ZCode 远程页 16.3 真机信标定位）
- **症状**：入口与全部 chunk 的**正则字面量**均已服务端改写、PC 全绿，iOS 16.3 真机仍卡启动（页面加载了、chunk 拉全了、WS 未发起）。
- **真因**：词法/语法高亮引擎（catalogTree 等大 chunk）以**字符串形态** `new RegExp("(?<=…)")` 在运行期编译正则。字符串在解析期是普通字符串不炸，运行到构造才抛 `SyntaxError: invalid group specifier name`——16.6+ 原生支持无感，16.3 必炸。服务端字面量改写器（C1）对此形态天然失明，静态 AST 扫描也扫不到（它是合法字符串）。
- **铁律**：凡代理改写老引擎兼容，**双防线缺一不可**——①服务端字面量改写（解析期白屏）；②页面注入**运行时 RegExp 安全垫片**（探测引擎拒绝 lookbehind 才接管：先试原生、炸则 stripLookbehinds 整体剥离降级，原型链/静态成员/克隆语义全保留；worker 脚本不走 HTML 注入，必须文件头前置同款垫片）。
- **取证方法**：网关 HTML 注入错误信标（window.onerror/unhandledrejection/console.error + 里程碑打点回传网关日志），真机零操作定位——本次即靠它拿到 `invalid group specifier name` 一锤定音。
- **实现**：dsh-anywhere `proxy.mjs` `zcodeRcRegExpShimScript()`（v1.0.15，单测 11/11）；垫片为通用件，任何「改写代理 + 老引擎」组合直接复用。

### C12 🔴 原生私有 KVC/私选：目标机无此键 = 启动闪退（R74，2026-11-11，v2.2.2(157) 真机实锤）
- **症状**：v2.2.2(157) 安装后一点开就闪退（152 正常）。真因：`webView.setValue(false, forKey: "keyboardDisplayRequiresUserAction")` 在该机 iOS 的 WKWebView 上**无此键**（UIWebView 时代属性，从未进公开 API）→ `setValue:forUndefinedKey:` → `NSUnknownKeyException` → `viewDidLoad` 当场 SIGABRT。该行在 WKWebView 创建路径上，**每次启动必炸**。
- **为什么 CI/闸门测不出**：KVC 按字符串运行期寻址，编译必过；闸门只测 WebKit 页面行为，原生层异常只有真机首启才暴露（铁律 1/4 命中）。
- **兼容铁律**：① 任何 `setValue(_:forKey:)`/私有 selector 写法，前置 `responds(to: Selector(("set…:")))` 守卫，无键即跳过并降级到既有兜底路径；② 原生层 hack 改动 = 发版前**真机首启验证必做**（基准机 iOS 16.3），页面侧信标（DSHKB）不得给原生层背书；③ 对外文案/凭证里的「实测可用」必须注明实测载体（真机/沙箱/页面探针）。
- **实现**：R74（v2.2.3(158)）`ViewController.swift` KVC 前置守卫；R72 原效在 setter 存在的 iOS 上保留，键盘必弹由插件 v1.2.8 手势同步聚焦兜底。R73 的 `method_setImplementation` 属类型安全写法（block 返回类型一致、`class_getInstanceMethod` 已有 nil 守卫），不动（R76 起返回值改零高空视图，见 C13）。

### C13 🔴 WKWebView `inputAccessoryView` 置 nil：iOS 15/16 键盘事务间歇性中断（R76，2026-11-13）
- **症状**：2.2.3/2.2.4 真机（iOS 16.3 基准机）键盘偶发「弹不出来 / 弹出来又被关闭」，与 R54 抑制窗盲区叠加后表现为「有时候」。
- **真因**：R73 用 `method_setImplementation` 把 `inputAccessoryView` 换成返回 **nil** 的 block——WebKit 的键盘创建/恢复事务依赖 accessory 视图生命周期，nil 会间歇性把键盘弹出 abort（首启、blur→refocus 循环后高发）；nil 属 UIWebView 时代习惯，在 WKWebView 上是高危写法。
- **兼容铁律**：① 要「无辅助条」外观一律返回**零高空 UIView**（`UIView(frame: .zero)`），严禁返回 nil；② 与 R54 抑制窗、R72 KVC 三层叠加时，任何一层改动都要对齐三层时间窗（R72 教训③）；③ 键盘类改动 = 真机「弹出 / 收起 / 排队流」三项验收。
- **实现**：R76（v2.2.5(160)）`dshRemoveFormAccessoryBar` 改返回 `UIView(frame: .zero)`；R54 抑制器补用户手势 disarm（R76 条目）。

### C14 🔴 服务备用线路字段类型升级 `[String]→[FallbackItem]`：解码必须双分支容错（R77，2026-11-15）
- **症状**：备用线路原为手写逗号分隔字符串数组，需升级为「带名称 + 有序 + 增删改排」的列表；旧 App 持久化数据与新 App 互传分享载荷时字段形态不同会崩/丢配置。
- **真因**：`ServiceItem.fallbacks` 从 `[String]?` 改为 `[FallbackItem]?`，若 `init(from:)` 只认新形态，老数据升级后首次解码即抛类型错误，或整条服务被丢弃。
- **兼容铁律**：① 模型字段结构升级一律双分支容错解码（先试新形态，再回退旧形态并做映射，最后兜底 nil），任何分支失败都不得让整条服务解码崩溃；② 旧 `[String]` 数据自动转 `[FallbackItem]`（名 `备用N`、序即库序）平滑升级，保证旧用户升级不丢配置；③ 新 App 导出的 `[FallbackItem]` 发给旧 App 时旧 App 必须静默丢弃该字段（`decodeIfPresent` 失败 → nil），绝不崩。
- **实现**：R77（v2.2.6）`ServiceItem.init(from:)` 三分支（`[FallbackItem]` / `[String]` 映射 / nil）；`buildFailoverChain` 消费 `FallbackItem.url`。
- **验收**：老数据升级无崩溃且备用线路仍可按序兜底；新旧 App 互导分享载荷均不崩。

### C15 🔴 WKWebView 键盘授权判据绑哈希类名：桌面换版后「点会话框弹不出键盘」全 iOS 命中（R104，2026-11-30）
- **症状**：iOS 真机（本例 16.3 基准机与 18.x 同现）3083 页面「偶尔点会话框弹不出键盘，必须先进会话框旁的「权限」点一次才恢复」；App 侧无崩溃、无网络异常，Safari 打开同一页面正常 → 定位在注入层。
- **真因**：键盘行为由三层注入 shim 协同（Layer A 授权窗 + 重试聚焦、Layer B 发送态抑制、Layer C `focusin→blur` 自动聚焦抑制）。三层都用**哈希前缀类名**认「这是会话框」，桌面 bundle 换代后前缀全翻（`uWtHQG_input`/`VYXhfG_*`/`bqwvaa_*` 命中 0）→ 手指点会话框不再武装授权窗，Layer C 立刻 `blur()`，WKWebView 的 `firstResponder` 从未建立，键盘自然不弹。「点一次权限才好用」是**共享授权态**在兜底：该节点仍在活选择器 `[class*="composerStack"]` 祖先链内，顺带开了 4000ms 宽限。另注意页面侧可能还有第三方插件（`dsh-anywhere-hub` 的 `installComposerFix`）把自身套成最外层 `HTMLElement.prototype.focus`，判据同样是过期哈希——它不在本仓库，App 侧改动无法覆盖。
- **兼容铁律**：① 跨版本选择器只能用**语义锚**（`composerStack` / `contenteditable="true"` / `textarea` / `role=textbox` / `aria-label*="发送"`），严禁把哈希前缀写进判据（字面量与 `querySelector` 参数一律拦）；② 触点命中判据只认**顶层** `elementFromPoint`，用 `elementsFromPoint` 会被遮罩穿透误武装；③ 自动聚焦抑制（focusin→blur）的证据源只能是「手指确实落在该控件」这一个时间戳，绝不允许放宽成「用户刚摸过屏幕」，否则 2.1.1「切会话不自动弹键盘」反向破防；④ 键盘类改动必须真机三项验收（弹出 / 收起 / 排队流）并在活体页面跑全量 T 用例，改前基线需恰好复现旧缺陷。
- **实现**：R104（v2.2.30）新增公共判定层 `dshComposerRoot/dshInComposer/dshIsEditable/dshTapInComposer` 供三层共用；Layer C 补 `HTMLTextAreaElement.prototype.focus` 桩 + `__dshComposerTapUntil` 单证据源；`hitSend` 收窄并删掉误伤模型选择器的 `_trailing button:last-of-type`；事件面补 `pointerdown`（capture）。
- **验收**：活体 3083 T0–T6 全绿（T0/T3/T4 点会话框保焦、T1/T5/T6 静默与遮挡场景仍被踢、T2 迟到聚焦保焦）；改前基线仅 T2 红；`node _diag/regression.js` 112 绿 / 0 红。**⚠️ 本条只覆盖 JS 层，187 装机后症状原样复现 → 另有原生成因，见 C16，两案必须一并核查。**

### C16 🔴 `inputAccessoryView` 返回**新建**实例（非 nil 也不行）：iOS 15/16 键盘事务被 UIKit 中途 abort（R105，2026-11-30）
- **症状**：与 C15 逐字相同 —— 「点会话框弹不出键盘，必须先点一次旁边的「权限」才恢复」，**且 JS 判据全部修好、build 确已装机后仍复现**。Safari 打开同一页正常，说明断点在 App 的原生输入链路而不是页面。
- **真因**：R73 移除系统表单辅助条时把 swizzle 写成 `{ _ in UIView(frame: .zero) }` —— **每次 getter 调用返回一个新对象**。UIKit 在响应者切换 / `reloadInputViews` / 键盘帧变更期间会反复读 `inputAccessoryView` 并**按对象身份**比对新旧 accessory，不同就拆掉旧宿主重建；身份恒不定 → 键盘正在建立的那一拍被反复拆宿主，iOS 15/16 上间歇性 abort 整个键盘事务（`focus()` 已成功、不抛错，但 `keyboardWillChangeFrame` 根本不来）。点原生「权限」钮会触发一轮 responder churn，把卡死的事务重置，下一次 focus 才弹出 —— **症状与 C15 完全同形，成因方向相反**。
- **兼容铁律**：① 凡 `method_setImplementation` 替换掉**返回 UIKit 生命周期对象**的 getter，必须返回**进程内缓存单例**（`static let`），返回新建实例即埋雷 —— 「避开 nil」只算修了一半；② 零高 accessory 同时置 `isUserInteractionEnabled=false` + `autoresizingMask=[]`，防止宿主再次触发布局；③ 键盘类问题**必须双通道取证后再定层**：页面侧 `assist`（focus 已执行）与原生侧 `kbshow`（键盘事务真建立）两条信标对齐，「有 assist 无 kbshow」判原生、「assist 都没有」才判 JS 判据链，严禁拿活体浏览器绿证给原生层背书（C12/R74 已应验两次）；④ swizzle 后加一次性身份自检信标，装机即可验证修复是否落地。
- **实现**：R105（v2.2.31）accessory 改为 `ViewController.dshEmptyAccessory` 缓存单例；新增 `dshBeacon(_:)` 走 3090 `/zcode-rc-api/__beacon`，在 `keyboardFrameWillChange` 键盘态翻转处打 `kbshow=…`，swizzle 后 2s 打 `acc same=… h=…` 自检。
- **验收**：装机后网关须见 `acc same=1`；点会话框后 1s 内须见 `kbshow=1`。任一不成立即说明本条未修尽，按上述三分决策树继续定位，不许再改 JS。

### C17 🔴 自建网页/外部网页顶部钻状态栏：归属判定只比 host 必然复发（R106，2026-12-02）
- **症状**：App 内打开 9009 仪表盘、19999 诊断页以及百度 / DeepSeek 官网 / 豆包等网页，顶部内容钻进状态栏或灵动岛；用户要求按灵动岛、刘海、8P 以前机型分别避让。
- **真因**：`updateTopSafeAreaFor` 用 `isOwnServicePage()` 判归属，该函数只比 host 不比端口；同 host 不同端口的自建页被判成 DSH 自身页，顶部约束设 0，而约束基准是 `view.topAnchor`（在状态栏之下）。DSH 主控页靠页内 CSS 自绘留白遮掩了同一缺陷。
- **兼容铁律**：① 页面归属判定必须精确到「同 host + 同端口」，禁止只比 host；隧道 `/dsh` 路径与 `?password=…&dsh/` 查询算 DSH 页；② 非 DSH 页顶部必须用 `view.safeAreaInsets.top`，机型差异交给系统（灵动岛≈59 / 刘海≈44 / 8P 及更早≈20），严禁手写机型表或固定像素；③ 原生层位移闸门测不出（R18 同款盲区），只能真机截图对拍。
- **实现**：R106（v2.2.32）新增 `isFullBleedDSHPage(url:)`，`updateTopSafeAreaFor` 改用它。
- **验收**：六条 URL 同逻辑模拟 + 真机装机截图；DSH 主控页仍全屏不假下推。

### C18 🔴 v2.2.32 修复无效：顶部锚点必须结构避让，禁靠首屏读 0 的 safeAreaInsets 手算（R107，2026-12-02）
- **症状**：v2.2.32 声称修好网页顶进状态栏，老总装机截图实锤 9009/19999/百度/DeepSeek/豆包仍顶穿。
- **真因**：顶部约束锚点是 `view.topAnchor`（屏幕物理顶），靠 `constant=view.safeAreaInsets.top` 手动下推，首屏读到 0 等于没推；DOM 探针 `updatePageScrollLock` 又无条件把 constant 掰回 0，两层覆盖 URL 判据。
- **兼容铁律**：① 顶部避让必须用 `view.safeAreaLayoutGuide.topAnchor` 结构锚点，机型差异（灵动岛 59/刘海 44/8P 20）由系统自动给；② 外部网页 constant 恒 0，只有 DSH 主控页用负 constant（`iOSSafeArea.effectiveTop` 机型兜底）抵消回物理顶；③ 任何"掰回全屏 0"的补偿逻辑必须与 URL 判据双确认，禁止 DOM 单方面覆盖；④ 导航 didCommit 后延迟 0.15s 补刷，修 early-layout 时序。
- **实现**：R107（v2.2.33）。
- **验收**：装机真机截图对拍（原生层闸门测不出位移，R18 同款盲区）。
### C19 🔴 网关隧道下同 host+同端口失去区分度：归属必须按服务路径判（R108，2026-12-03）

- **现象**: v2.2.33 改了 safeAreaLayoutGuide 结构锚点后，真机外部网页 9009/19999/数独/CLI 仍顶进状态栏。
- **真因**: `isFullBleedDSHPage` 兜底「同 host+同端口即 DSH 页」，而 liugw/9060 网关把所有服务塞进同一 host + 443，query 里只有 `&服务路径` 能区分。
- **判据**: 隧道 URL 有 `password=` 时，跳过 password/token/_pcf 后的第一个裸段是服务路径；只有 `dsh`/`dsh/...` 全屏，其余避让。直连页用 host+port 配对匹配已知主控地址并集。
- **自检**: 12 URL 场景同逻辑模拟全绿；原生层无闸门，装机截图对拍。

### C20 🔴 判据候选集自指：lastURL 当「已知主控地址」导致外部页自己匹配自己（R109，2026-12-03）

- **现象**: v2.2.34 装机后隧道外部页（9009）仍顶进状态栏，时钟与卡片文字重叠。
- **真因**: R108 直连分支把 `Keys.lastURL` 当候选——快捷卡片/地址框加载外部页（markAsDSHService:false）同样写 lastURL，页面「自己匹配自己」→ 判成主控全屏页。中招的是免密直连/免密 Tailscale 入口（无 password query）。
- **判据**: 外部页永远避让状态栏（webview 顶边+背景天然遮挡滑上去的内容）；候选只收显式标记过是主控的地址（mainDSHURL + defaultURL + persistKnownDSHPair 持久化的 knownDSHPairs）；DSH 页兜底靠页内 DOM 探针（dshPage 桥）确认后贴顶。
- **自检**: 12 场景模拟全绿（含 lastURL=自己的直连页）；原生层无闸门，装机截图对拍。

### C21 🔴 「按页面特批全屏」本身就是缺陷源：全 App 统一避让状态栏（R110，2026-12-03）

- **现象**: v2.2.33/34/35 三版依次修完，老总装机后外部网页仍顶进状态栏（时钟压住页面文字）。
- **真因**: 为了保住 DSH 主控页的沉浸顶栏，App 一直保留「哪一页可以全屏」的特批，判据越叠越多（隧道 password 服务路径、直连 host:port 配对、lastURL、mainDSHURL、knownDSHPairs、DOM 探针双确认……）。任一条腿误判，constant 变负值 → 页面被顶回物理顶；且「原生布局避让」与「页内自留白」两层同时控制，天然打架。
- **老总定调**: 「你要整个 app 都限制呀，任何页面」——不需要例外。
- **修法**: 取消全部特批。`webView` 顶边恒贴 `safeAreaLayoutGuide.topAnchor`（constant ≡ 0）；`topConstant` 恒返回 0；`updatePageScrollLock` 只单向归零、不再掰回物理顶；`publishStatusBarHeight` 对页内下发 top=0（否则 DSH 顶栏会在安全区下再空 59pt）。`isFullBleedDSHPage` 停用留档，禁止再接回任何布局路径。
- **视觉代价**: 状态栏区域由 App 背景填充（`systemBackground`，跟随深浅色），不再透出页面内容；DSH 顶栏的物理位置与原来一致（原来的 59pt 自留白改由原生避让承担）。
- **自检**: Swift 括号配平 + 闸门 112 绿 / 0 红；原生层闸门测不出位移（R18 同款盲区），装机截图对拍。


---

## 三、发版前兼容自检清单（照抄执行）

```text
□ 1. dsh-anywhere 改写器在线（lookbehind 全剥离，ast_audit.js 通过）→ 保 16.0~16.3
□ 2. setupUI 的 ITP 三行豁免还在 → 保 14/15
□ 3. WKUIDelegate alert/confirm 实现还在 → 弹窗不丢
□ 4. publishStatusBarHeight 原生下发还在 → 顶栏不依赖 env()
□ 5. CSS 直修通道还在（场景 E 全绿）→ JS 死亡兜底
□ 6. 闸门全绿 + 凭证新鲜（sourceHash/version 匹配）
□ 7. REGRESSION.md R01~R20 逐条过一遍：本次改动会不会让任何一条复发？
□ 8. 修改了归属/加载逻辑？→ R18 红线自查
□ 9. 版本四处同步（AppDelegate/Info.plist/VERSION/关于页文案）
□ 10. 真机（iOS 16.3 基准机）装机验收，截图对拍
□ 11. 原生私有 KVC/私选（setValue(forKey:)）已 responds(to:) 守卫 + 真机首启验证（C12）→ 保启动不闪退
□ 12. inputAccessoryView 返回零高空 UIView 而非 nil（C13/R76）**且必须是进程内缓存单例、不得每次新建**（C16/R105）+ 抑制窗用户手势 disarm 在位 → 保键盘稳定弹出
□ 13. 服务模型字段类型升级走双分支容错解码（C14/R77 备用线路 `[String]→[FallbackItem]`）→ 旧数据升级不崩、新旧互导安全
□ 14. 键盘三层 shim 的会话框判据只用活体语义锚（composerStack/contenteditable/role=textbox/aria-label），零哈希类名；触点命中只用顶层 elementFromPoint（C15/R104）→ 桌面换版不复发「弹不出键盘」
□ 15. 键盘类改动取证齐两路信标再定层：页面 `DSHKB assist` + 原生 `DSHKB kbshow/acc same`（C16/R105）→ 严禁只凭活体浏览器绿灯判定原生层已修好
□ 16. 非 DSH 页归属判定精确到端口，顶部用 view.safeAreaInsets.top（C17/R106）→ 网页不钻状态栏、灵动岛与刘海自动适配
□ 17. 顶部用 safeAreaLayoutGuide 结构锚点，掰回逻辑 DOM+URL 双确认（C18/R107）→ 网页真机不钻状态栏
□ 18. 网关隧道归属按服务路径判，只有 dsh/ 全屏、其余避让（C19/R108）→ 隧道下 9009/数独等外部页真机不钻状态栏
□ 19. 判据候选集只收显式标记的主控地址，lastURL 不入列（C20/R109）→ 直连/免密入口的外部页真机不钻状态栏
□ 20. 顶部约束恒 0，全 App 统一避让状态栏，禁止再引入「某页可全屏」特批（C21/R110）→ 任何页面都不钻状态栏
□ 21. 会话右键菜单零干预：CSS 定位块 / watchdog TARGET_SELECTOR 均无 [role="menu"]，越界回收 WD_SEL 保留该项一致放手，adjustElement 有会话菜单兜底 guard（R111 注入通道清单）→ 菜单不跑左下角、归档点得到
□ 22. 抽屉遮罩双中和在位：R101 CSS `[data-sidebar-mask]` 主通道 + `neutralizeDrawerMask()` JS inline!important 兜底（双选择器 + scanAndAdjust 接线），点外部关闭 document 捕获监听仍在（R112 注入通道清单）→ 侧边栏不被黑蒙版盖住、点击有反应
```

---

## 四、沉淀规则（为什么写本文）

- **R10（lookbehind 白屏）**与 **R18（原生 +59）**各浪费了数小时到数天，共同点：**问题不在表面那一层**。
- 以后凡兼容类问题修完，必须：① REGRESSION.md 加 R 条目；② 本文加 C 条目（若涉 iOS 版本差异）；③ 同步 DSH（`C:\Users\Administrator\.dsh\AGENTS.md` 追加 + 8040 桥通知）。
- 重复问题零容忍：老总令「已要求处理什么问题，如何解决的，之后不要修改更新版本还出现」——发版前第 7 项自检是硬卡口。

---

*创建：2026-10-21 · v1.0.130(74) 闭环后沉淀 · 维护者：WorkBuddy / DSH 共同遵守*
