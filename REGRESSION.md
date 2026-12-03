# DSH iOS 适配 · 问题清单与防复发校验规程



> 立规：2026-10-20 老总令 —— 「重复修复重复问题，那意义在哪里？要列个问题清单：已解决、如何解决、下个版本要校验有没有出现重复问题。」



> **本文件是发版必读。每次出包前，必须照「三、校验 SOP」跑一遍。**



---



## 一、为什么老问题会反复出现（根因，实测不是猜测）



DSH 是第三方闭源前端，我们只能在 App 侧靠注入 CSS/JS 打补丁。**补丁绑在什么东西上，决定了它会不会复发。**



实测（2026-10-20，`_diag/hash_authority.js`）：



| 项目 | 实测值 |

|---|---|

| App 里写死的 CSS Module 哈希类名 | **102 个** |

| 当前 DSH 版本前端资源里**仍存在**的 | 40 个 |

| 当前 DSH 版本前端资源里**彻底消失**的 | **62 个（≈61%）** |



判定方法是扫「实际加载的 CSS + JS 文本」（20.6 MB）而不是某一刻的 DOM —— 只要类名在资源文本里彻底不存在，任何页面状态都救不回来。**六成补丁一直在空转，而且不报任何错。**



所以「修过又复发」= **三层原因叠加**：



1. **锚点层**：补丁写死哈希类名（`ank0OG_headerCorner`、`uWtHQG_add`、`CZPbNW_sidebarCol`…），DSH 每次换版哈希整体漂移 → 选择器静默失效、修复归零。



2. **方法层**：只做单点补丁（1.0.122 仅把顶栏那一个按钮推回 8px），DSH 换个元素就复发。



3. **流程层**：没有发版前机械校验，修没修好、有没有复发全靠老总肉眼发现 —— **复发成本全压在使用者身上**。



**治本三件事**（v1.0.124 起全部落地）：锚点换不变量 → 补丁通用化 → 建立回归闸门。



---



## 二、问题清单（已解决 · 根因 · 解法 · 校验断言）



状态：✅ 已解决并纳入闸门 / ⚠️ 已解决但未纳入闸门（需人工核对）



| # | 症状（老总原话） | 真因 | 解法 | 校验断言（regression.js） |

|---|---|---|---|---|

| R01 | 「打开左侧侧边栏，文字超出侧边栏宽度」 | 抽屉被 App 压到 252px，DSH 内部仍按原生 280px 排布 → 90 个元素右界越界被 `overflow:hidden` 硬裁 | 逐层 `max-width:100%` + `min-width:0` + 单行省略号 | `[抽屉] 内部零出血` |

| R02 | 「设置按钮超出侧边栏范围」 | 齿轮原先以账号行右界 `ar.right`(270) 为基准，超出抽屉 252 | 改以「账号行右界」与「抽屉右界」中**更靠内**者为基准（v1.0.9） | `[齿轮] 位置在抽屉内` |

| R03 | 「底栏重叠一堆」 | 底栏吸底块右界 280 > 抽屉 252；横向溢出 30 个元素 | 同 R01 | `[底栏] 不超抽屉右界` + `[底栏] 子块零重叠` |

| R04 | 会话框按钮（圆圈 / 方框 / + 号 / 发送大圆钮）不居中 | ① 写死哈希类名 `uWtHQG_add` / `ank0OG_composerSeat`，换版后命中数 **0**；② DSH 原生给发送大圆钮加 `transform: translateY(-2px)`（computed = `matrix(1,0,0,1,0,-2)`）；③ 按钮内边距不等 `2px 6px 3px` | `[class*="composerStack"]` 通用锚点 + 强制 `transform:none` + `padding:0` + 运行期按**中位数**对齐 | `[会话框] N 个按钮中心齐平`（离散 ≤ 0.6px） |

| R05 | 抽屉打开时「设置」点不开（v1.0.124 新增） | DSH 自带费用计量浮层 `.cm-peak-alert`（`position:fixed` / `z-index:9999` / 宽 406px）间歇出现，盖住齿轮 —— 实测 `elementFromPoint` 命中的是 `cm-peak-alert-actions` 而非齿轮 | 抽屉打开期间临时收起该浮层，抽屉关掉立刻还原 | `[齿轮] 中心点可命中自身` |

| R06 | 「任何界面都超出屏幕范围」 | 单点补丁只管一个按钮 | 全页通用钳制：遍历 ≤3000 元素，凡 `right > vw+0.5` 且左边在屏内，一律 `translateX` 推回；**六条安全线**防误伤 | `[主页] 零横向出血` + `[抽屉] 页面零出血` + `[主页] 无横向滚动` |

| R07 | 「装着新版还是溢出」 | 钳制只由 MutationObserver 驱动，页面静止时一次都不跑 | 加 3 秒兜底定时器（只装一次） | 闸门内 `openDrawer` 刻意等 3.4s 跨过定时器再断言 |

| R08 | 设置面板顶部被顶栏盖住 | 顶栏钉 `z-index:1020` > 浮层宿主 1000 | 会话页改 999；有浮层时取 `overlayLayer.zIndex - 1` | 暂未纳入（人工核对） |

| R09 | 预设快捷链接「删除直接报错」 | 删掉预设后 `load()` 又把它补回来 → `deleteRows` 与数据条数不符 → UIKit 抛 `invalid number of rows` | 墓碑机制（删掉的默认条目记进 UserDefaults，补齐时跳过）+ `reloadData` 兜底 + 空态提示 | 暂未纳入（Swift 单测/手点） |

| R10 | iOS 16.3 白屏 | DSH vendor 含 RegExp lookbehind，需 iOS 16.4+ | 电脑端 `proxy.mjs` 通用 lookbehind 改写器（App 侧只探测不改写） | 暂未纳入（需在 16.3 真机） |

| R11 | 9009 等自建网页不能上下滑 | DSH 专用「钉高」补丁越界命中仪表盘 | `fixTop()` 加 `#root` 页面类型守卫 | 暂未纳入 |

| R12 | 顶栏被状态栏压住 | 状态栏高度下发给页面时误除 `UIScreen.scale`，59pt 被缩成 20px | CSS 像素在 `width=device-width` 下等于 pt，不再除 | 暂未纳入 |

| R13 | 「底部模型用量那些重叠」（费用明细 / CPU / 内存 / 会话费用 / 下载 / token 环挤成一行互相盖，真机实拍 CPU 的 CP 被盖） | 插件 dock（`VERcba_dock`）是 `flex/row/nowrap/center` 一行容器，几个插件（cost-meter、系统监控）的部件总宽一超 396px 就互相压 | `[class*="composerStack"] [class*="dock"]` 允许 `flex-wrap:wrap` + 行距 3px | `[dock] 插件行可换行` + `[dock] 部件零重叠` |

| R14 | 插件页左上角「打开目录」按钮压住页面标题、且点不动 | ① fab 挂在 `overlayLayer(z=20)` 里，自身 z 出不了该 context，被 `pageHead(z=999)` 盖住（elementFromPoint 命中页头而非 fab）；② fab(14..52) 与 h1(36..190) 相交 | 页头标题右移 `padding-left:56px` 让位 + 页头降 z 到 19（官方桌面层序：浮层在页头之上） | `[插件页] fab 中心可命中自身` + `[插件页] fab 不压页面标题` |

| R15 | 顶栏离状态栏一大截（标题 y≈122，应 ≈47，差值正好 59） | `fixTop()` 只在找到 `<header>` 时才清 frame 的 `padding-top:env(safe-area-inset-top)`（59px）；一旦某类页面没有 header，59px 无人清，整页下坠 | 新增 `fixTopChrome()` 兜底硬钳制：有 frame 就清 padding、有 centerCol 就把列顶校到 `sbHeight-2-TOP_SHIFT`（幂等绝对值），挂 applySidebarInset + 3 秒定时器 | `[主页] 零横向出血` 间接覆盖；页面类型扩展后补专项断言 |

| R48 | iOS 16.3 打开白屏（报 SyntaxError: Unexpected token '{'） | DSH NEXT 前端引入 ES2022 static 块，iOS < 16.4 不支持直接解析崩溃；老总明令：绝不强制要求玩家升级 App/系统，必须向下无缝自适应识别并支持 | 电脑端 dsh-anywhere 代理层加入 patchStaticBlocks 自动降级为 static _sb_<N> 静态属性初始化器 + 动态 ETag 击穿强缓存；老版本 App/宿主/系统全链路无缝自愈秒开 | `[兼容·R48]` static 块 0 遗留 + WebKit 全绿 |

| R49 | 左侧屏幕滑动手势时会话同步上下被滑动（影响观看） | 边缘手势脚本完全缺少 touchmove 处理与方向锁定，手指滑动伴随的倾斜分量直接驱动了底层会话滚动容器（uPhUma_scrollBody）的垂直滚动 | 引入 touchmove 智能方向锁：位移达到 6px 锁定横向，立即 e.preventDefault() + stopPropagation() 彻底阻断纵向滚动，会话纹丝不动；纵向滑动完全放行丝滑阅读 | `[手势·R36/49]` touchmove 阻断在位 + 闸门 69 绿全通 |



> 说明：R08~R12 之所以「暂未纳入」，是因为闸门当前跑在 3083 单页面 + 无键盘/无真机低版本环境。



> **下一步补齐方向**：设置面板开合、快捷链接增删改、键盘弹起三态。



---



### R16 顶栏离 iOS 状态栏一大截（v1.0.126 根治）——⚠️ 结论已被 v1.0.130 推翻，见 R18



- 症状：真机会话页顶栏整体下坠，老总：「中间可以停一台航母」。

- 取证：像素级对拍老总截图 vs 沙箱 —— tab 下划线真机 172pt vs 沙箱 113pt，差 58.6pt ≈ 恰好一个状态栏 59。

- 真因（v1.0.126 判定，**只对了一半**）：代理层 dsh-anywhere 给 `[data-mobile-nav="frame"]` 写 `padding-top: env(safe-area-inset-top)`（真机 59 / 沙箱 0）。

- 解法（保留，是必要非充分）：① 代理层删除该规则（dsh-anywhere `1e4c83c`）；② App fixTopChrome 遍历全部 frame 清 padding + margin 改「清-量-设绝对差」幂等算法。

- 校验：闸门 prep 永久注入同款 `padding-top:59px !important` 模拟真机；断言 `[主页]/[会话页] 顶栏顶=39`。

- 🔴 **v1.0.130 复盘**：env padding 只是表象之一，**真正的本源在原生层**（见 R18）——修完 126~129 四版页面层问题依旧，因为谁也没去对拍「页内布局本身对不对」。



### R17 插件详情页「返回」按钮被 fab 压住（v1.0.126 根治）



- 症状：老总：「打开插件按钮，侧边栏和返回按钮还是遮挡」。

- 真因：详情页没有 `<header>` 也没有 pageHead（实测 hdrTop=null），fixTop/fixPageHeadFab 全部提前 return，整页零修复；返回行（x=24..406 y=67..83）被 `[data-mobile-nav="fab"]`（x=14..52 y=47..85）压住左端 28x16。

- 解法：避让做进 fixFab（与 fixFabRows 抢 top 会互相刷掉）—— fab 与顶区全宽行按钮重叠时下移到该行下方 8px。实测 fabTop 47→91，零重叠；列表页布局不变。

- 校验：闸门新增场景 D（进详情页）+ 断言 `[详情页] fab 不压顶区全宽行`。



### R18 顶栏离状态栏「越来越宽」——真凶在原生层（v1.0.130 根治，老总 23:47 真机确认闭环）



- 症状：v1.0.126~129 连修四版，顶栏离状态栏还是一大截，老总：「越来越宽了？？这个解决不了？？？」「不单单说记忆，要有文件支撑，切换了其他 AI 也知道如何处理」。

- 🔴 **决定性取证方法（必学）**：把老总真机截图（1290×2796）与沙箱截图做**逐条带像素对拍**，找 ≥2 个独立基准条带解位移 —— 标题 +59.7 / Tab 文字 +59.3 / Tab 下划线 +61.0，三带位移一致且页内相对布局与沙箱分毫不差 → **整个 WKWebView 被原生层整体下移 59pt，页面层（CSS/JS/env）彻底无辜**。

- 🔴 **教训：125~129 四版全在修页面层，全部打不中** —— 闸门跑在浏览器里，原生层（`webViewTopConstraint` / contentInset / scrollView 位移）**永远测不出**。凡「沙箱绿、真机错」且表现为「整页/整块平移」，第一步查原生约束与归属判据，绝不连改多版页面层碰运气。

- 真凶：`isCurrentServiceDSH` 被写坏成 `false`。污染路径两条：



  ① `retryTapped()` 重试按钮无条件 `loadURLString(current, markAsDSHService: false)` —— 冷启动 PC 未就绪 → 报错页 → 老总点重试 → **重试的对象明明就是 DSH 地址**，归属却被改成 false；



  ② `clearWebCacheAndReload()` 清缓存重载同样写死 false（旧注释还谎称「重载不改变页面归属判定」）。



  → `isOwnServicePage()` 返 false → `updateTopSafeAreaFor()` 把 `webViewTopConstraint.constant = view.safeAreaInsets.top(59)` → 整页下移。



- 连坐：归属 false 期间 `startWhiteScreenDiagnostics()` 白屏诊断直接 return —— 这解释了历史上「sampleRoot 诊断时灵时不灵」。

- 修复 4 处（commit `863930d`）：① retryTapped 继承归属（`isCurrentServiceDSH ?? true`）；② clearWebCacheAndReload 同修；③ `isOwnServicePage` 加 1.8 条：`host == dshServiceHost` 优先于生命周期标记并**自愈掰回 true**；④ `updatePageScrollLock` 收到页内探针 `dshPage=true` 时强制 constraint=0 + 掰正标记（与滚动锁共用「只认页内 DOM」判据，外部网页/9009 仪表盘零影响）。

- 校验：真机截图对拍（方法如上）；闸门加不了原生断言（见「已知边界」），此问题靠**方法与铁律**防复发。

- 🔴 **铁律：任何 `loadURLString` 调用绝不允许对 DSH 地址传 `markAsDSHService:false`**；新增加载入口必须继承归属（`isCurrentServiceDSH ?? true`）或先用 `isOwnServicePage` 判定。



### R19 服务列表缺排序（v1.0.130 交付，commit `6b32de7`）



- 症状：老总：「没有编辑，排序，上移下移最前末尾」。

- 解法：`ServiceStore.move(from:to:)` 持久化；每行右侧 ⇅ 排序 + ✎ 编辑并排按钮；点 ⇅ 或**长按行 0.45s** 弹 actionSheet（上移/下移/移到最前/移到末尾/编辑，首行/末行自动收敛不可用项）。

- 防崩：刷新一律 `reloadData`（与删除同哲学，**绝不增量 moveRow**，杜绝 invalid number of rows 崩溃）。

- 校验：人工手点（原生 UI，闸门够不着）。



### R20 下载网关 502（运维，2026-10-20 晚实锤）



- 症状：`https://liu-gw.tail2a9309.ts.net:8443/dl/*` 全部 502，无 `Server: dshstat` 头。

- 排障链：8443 是 **Tailscale Funnel**（tailscaled 自监听）→ `tailscale serve status` 查后端 → `https://...:8443 → http://127.0.0.1:9071` → `netstat -ano | findstr 9071` 无监听 = dshstat 统计网关死了。

- 解法：`Start-ScheduledTask -TaskName "DSH-Stat-Server"` 拉起（2026-10-20 实测有效）。源码 `E:\desktop\所有skill\dsh-stat\stat_server.py`。

- 🔴 **两个坑**：① 查网关前**必须清代理环境变量**（本地 curl 带代理 → 127.0.0.1/Tailscale 全变 502 假象，这次就中招）；② `DSH-Stat-Keepalive` 曾 9 分钟没自动拉活，原因未明 —— keepalive 失效时手动拉起，别干等。



### R21 DSH「Failed to load plugins」假恢复模式（DSH 侧运维，2026-10-21 01:11 实锤闭环）



- 症状：iOS App 内 DSH 页顶横幅 `Failed to load plugins`，报 `@local/dsh-our-free-model-composer-credits-live: import failed` + `two revs: c96d4e94… / 3d86ce78…`，提示 Open Recovery Mode —— **不是真恢复模式**。

- 根因：当晚 01:13 把 composer-credits 从 A 方案（-live 私有目录热挂载）切换成公开版部署（删了 `profiles/desktop/dsh-our-free-model-composer-credits-live/`，cordis.patch.yml 只留公开版条目），但 **DSH Desktop 进程没重启**（20:11 启动，早于切换）→ 服务器仍按旧模块表发旧 rev bundle（import 已删除的 -live 文件）+ 新 rev bundle（公开版）同时执行 → `duplicate factory registration for "dsh-our-free-model-composer-credits" (bundle executed twice without invalidate?)` → boot 报 1 entry did not activate。

- 定位链：`node --check` 插件源码（OK，排除源码坏）→ grep cordis.patch.yml 现行 vs `.bak-guard-*` 备份（发现 `-live` 注册只在备份里）→ Playwright 清代理实测 3083 抓到 duplicate factory 实锤 → 核对进程 StartTime（20:11）早于 patch 变更（01:13）。

- 解法：杀 DSH Desktop 全部进程 → `Start-ScheduledTask -TaskName "DSHDesktop-Launch"` → 20 秒后 3083 重监听 → 复测 **0 错误、插件面板正常加载**。

- 🔴 **铁律**：凡改动 `profiles/desktop` 下的插件注册（部署/回滚/切换方案/删目录），**必须重启 DSH Desktop**（只走计划任务）；热改 patch 文件不重启 = 新旧 rev 混跑，手机端必现「Failed to load plugins」假恢复模式。App 侧处置：等 DSH 侧重启完，刷新页面即可；若横幅残留用清缓存&重载（v1.0.130 起该入口已继承 DSH 归属，安全）。



### R22 会话页时间线「标题超过两行就互相重叠」（v1.0.131 shim_18 根治）



- 症状：老总 2026-10-21 02:06 截图——对话页时间线（思考/运行命令/工具调用行）标题文本折成两行后，第二行以更浅颜色溢出行盒、压到下一行；单行省略的行完全正常。

- 根因链（四证据闭环）：



  1. 时间线行行盒被 `contain:size layout; height:24px`（ReasoningRow.module.css）**定死高度**；



  2. 行内文字用 TextShimmer 渲染，running 时额外渲染一层「装饰副本」（`span[inert]`，浅灰 `--dsw-alias-label-shimmer` 色——**与截图第二行颜色更浅吻合**）；



  3. ReasoningRow 给 TextShimmer 传的是**字符串** → 副本文字经 `[data-shimmer-text]::after{content:attr(...)}` 渲染，**::after 的继承链（decoration→sweep→highlight→text）上无任何 white-space:nowrap → 副本折行**（真实内容链全程 nowrap+ellipsis 永不折；Playwright webkit 复刻实测副本折行 sweepScrollH 38>20 实锤）；



  4. 副本层靠 `overflow:clip`（iOS<16 不支持）+ `mask-image` + transform 动画裁剪——iOS WebKit 合成层上该组合失效 → 折出来的第二行溢出 24px 行盒压到下一行。



- 排查史（教训）：复刻件在最新 WebKit 不复现（引擎差异）→ 直连 3083 会话页 evaluate 永久挂起（WebKitWebProcess 冻死，R21 指纹仍在）→ 改用 addInitScript+sendBeacon「注入即外传」只抢到 1 帧 → 最终靠**静态逐层拆 DSH 前端 bundle**（dsh-client-ui-chat/primitives 的 module.css + JSX）定案。杀动画 CSS 救不了冻死；3081 有鉴权不能直连。

- 修法（shim_18，进 `DSHios/ViewController.swift` iosCompatShims）：iOS 上整层禁用装饰副本 `span[data-shimmer] > span[inert]{display:none!important}`（只损失扫光动画，顺带减轻合成负担）+ 副本文字 `[data-shimmer-text]{white-space:nowrap!important}` 双保险 + `span[data-shimmer]` 内 `_label/_summaryText/_summary` 兜底钳制。**全用 React 稳定属性锚定，零 CSS Module 哈希类名（6.5 铁律）**；带 isDSH 判据 + 3s 定时器兜底。

- 🔴 **方法论沉淀**：①「真机有、复刻无」时先怀疑**引擎版本差异**（overflow:clip/mask/contain 全是 iOS 版本敏感点）；②会话页 evaluate 冻死是常态，诊断要靠「页面内自采集+外传」或纯静态拆 bundle；③TextShimmer 类「装饰副本」组件是幽灵文字/叠行的高发源——凡见「第二行颜色更浅的重叠文本」先查装饰副本层。



### R23 插件占用会话框 / 压缩原生按钮（v1.0.131 build 89→92 三次翻车，2026-10-23 立规）



- **症状谱**（同一根因的三种表现，全部真机才现）：



  1. 模型选择按钮飞离会话框成悬浮按钮，点击菜单错位重叠（build 89→90 老总报障）；



  2. 会话框所有按钮位置错乱重叠「没眼看」，新建会话模型按钮直接消失（build 90→91 老总两张截图）；



  3. 官方模型选择器只剩 5px 宽、文字标签 0 宽 = 「模型按钮不见了」（build 91→92 老总报障）。



- **根因（三处叠加，全是布局劫持）**：



  1. `dsh-po-capsule`（第三方优化插件）被写 `transform: translate(24px, -85px)` —— **只改绘制位置，仍占工具行 85px 布局宽度**；



  2. `VERcba_standardControls` 被写 `padding-right: 48px` 硬扣工具行宽度；



  3. shim_24 排队引擎把 `dcc-root` / `cm-*` 全部 `position:absolute` + inline `!important` 抢位。



- **为什么闸门测不出**：沙箱**没装** `dsh-po-capsule`，插件元素不存在 → 撑爆工具行的现象永远复现不了。这是本项目「沙箱绿、真机错」最典型的盲区（第二次踩）。

- **修法（build 91）**：三块 shim 全部停注入、引擎 `layout()` 下线、新增 `releaseHijack()` / `releaseCard()` 幂等清旧装机 inline 残留，**布局全权交回 DSH 官方原生 flex**；`fixComposerClamp` 保留（越界安全网，幂等）。

- **修法（build 92，模型按钮最终落点）**：`dcc-root` + `ofTiQG_root` 用 `fixed` 停靠到「顶栏下方 tab 行右侧」（`shim_27`），官方最右、插件在左；fixed 后脱离 flex 压缩，标签自然展开（实测 0 → 110px）；退让逻辑：先量 tab 右缘，放不下整体下移一行；下拉菜单用 `fixMenus()` 每 tick 钉回按钮下方 6px（实测原本跑到 y=413，按钮在 y=83）。

- **🔴 永久规范（老总 2026-10-23 令）**：见 **`PLUGIN_LAYOUT_RULES.md`** ——



  任何插件**永不占用会话框位置、永不压缩原生按钮空间**；禁止用 `transform`「视觉上移」假装搬走（仍占布局宽度）；插件 UI 只能落在四个合规落点（顶栏 tab 行右侧 / 卡片下方 dock / 面板 / 独立浮层）。



  App 侧发现新插件违规：**只做清占位的隔离，不许帮它搬位**。



- **闸门防线**：静态断言 `GATE.modelPickerGuard`（4 条）+ `GATE.modelDockGuard`（3 条），共 75 绿 0 红。



### R24 插件源码侧迁到会话头部 + iOS 长期规范页（v1.0.131 build 93，2026-10-23）



- **背景（老总原话）**：「你明白没有，这个不只是说改 iOS 端。是电脑端口也修改在这个位置。任何自建本来占用会话框插件都改」



  「还有个提示词优化插件，也是占用会话框呀」「在 iOS App 那个地方长期文本显示规范……必须回到顶部 tab 栏，



  如何规范。也要告诉他们。通用性任何玩家都适合。」



- **为什么 shim 改不彻底**：shim 只能在 App 侧「视觉上」清占位，插件下一版又会挤回来，



  且其他玩家装的 App 没这段 shim 就完全没保护。**必须从插件源码侧改 slot**，两端同时生效。



- **电脑端实测（迁移前）**：`conversation.input.left` 挂积分胶囊、`conversation.input.right` 挂优化胶囊；



  `ofTiQG_root` 宽 **5px**、`triggerLabel` 宽 **0**。



- **迁移三件套**：



  | 插件 | 旧 slot | 新 slot / 配置 | 版本 |



  |---|---|---|---|



  | `dsh-our-free-model-composer-credits` | `conversation.input.left` | `conversation.session.header.actions` | 1.1.0→1.2.0 |



  | `dsh-prompt-optimizer` | `conversation.input.right` | `conversation.session.header.actions` | 1.4.7→1.5.0 |



  | `dsh-connect-workbuddy` | `creditPosition: composer` | `creditPosition: stats`（落到 `conversation.composer.dock`） | 配置项 |



- **迁移后实测**：`rightInner = []`（右半工具行腾空）、`ofTiQG` 恢复 **206px**、`triggerLabel` **123px**；



  头部 4 元素（智能体团队 93 / 优化 85 / 创造模式 68 / 积分 104）**零重叠零出屏**（1440·1280·1024 三档，30 绿）；



  优化功能回归实测：打字 → 点优化 → **10.18s 草稿 9 字 → 219 字写回**（证明 header slot 同样提供 `useInput`/`inputActions`）。



- **🔴 新发现的坑（必须记住）**：



  1. `conversation.session.header.actions` **只在有会话时声明**。新会话空态 `conversation.session` 子节点为 0，



     slot 不存在 → 空态验证会误判「插件注册成功但不渲染」，第一次跑 `_host_verify` 就是 12 红假警。



     **验证必须先点开真实会话。**



  2. `[data-slot]` 元素带 `style="display: contents"`，`getBoundingClientRect()` **恒为 0**，量几何必须取子元素。



  3. `conversation.input.model` 是 single slot，第二个注册者会抛



     `single slot "conversation.input.model.label" already has a registration at priority 0`；



     `dsh-model-search-live` 用 `priority:-1` 接管替换官方（合规），`dsh-connect-workbuddy` 的 ModelLabel 撞车（历史问题，不影响布局）。



  4. `inject` 里读 `remote.session` 等在部分上下文缺失 → `slot entry crashed`，接管型插件必须防御。



- **iOS 侧同步退出（关键）**：插件自己合规后，shim 必须停止接管它，否则双方互删互插。



  `dsh-po-capsule` 从 `KNOWN` 抓取表、`sels` 抓取表、`releaseHijack()` 三处移除



  （`releaseHijack` 会清它展开态的 width/flex/display）。



  注：`grab()` 原本就有 `card/blockEl/dockEl` 包含判据，头部元素抓不到，但留着等于埋雷。



- **iOS 长期规范页**：设置页底部新增 `🔴 插件布局规范（所有玩家必读）` →



  `PluginLayoutRulesViewController`（8 张卡片，随 App 分发、永久常驻）。



  老总要求「也要告诉他们」——装 App 的玩家不看 GitHub，规范必须出现在玩家一定看得到的地方。



- **闸门防线**：本轮改动后 `regression.js` **75 绿 0 红**（凭证 `src=e023819fa377`）；



  新增 `_diag/_host_verify.js`（电脑端 30 绿）、`_po_probe.js` / `_po_func2.js` / `_po_narrow.js`（优化胶囊位置+功能+窄屏）。



### R25 原生模型按钮被 App 侧搬走 → 真机整块消失（v1.0.131 build 93 紧急修复）



- **症状（老总 2026-10-23 11:36 真机三张截图）**：「模型选择按钮呢，直接不见了。这不是原生按钮吗？？？」



  有会话页面上，会话框底排只剩 `+ / 麦克风 / 权限 / 发送`，**模型选择器完全消失**；



  新会话空态下 `gemini-3.8-flas…` 掉到页面最底部单独一行。



- **根因**：92 版 `shim_27` 把**原生** `ofTiQG_root` 一起 `position:fixed` 到顶栏 tab 行，



  真机上被搬出可视区/被压制。**原生按钮根本不该由 App 侧搬位** —— 这是把自己定的规范



  （「原生按钮零干预」）自己违反了。



- **同时暴露的位置理解错误**：`conversation.session.header.actions` 是**标题行**



  （`mobil` / 会话名那一行），不是老总要的「对话 / 轨迹 / 系统监控」tab 行。



  tab 行 `_727C8a_tabs`（实测 `[300,50,1112,25]`，三个 tab 按钮只占 x=308/370/432，



  右侧全空）**没有任何官方 slot**。



- **修法（build 93）**：



  1. `pickers()` 只返回插件（`dcc` / `po`），**`ofTiQG` 彻底退出**停靠、`widenLabel`、`restore`、`fixMenus`；



  2. 插件 `fixed` 到 tab 行右侧：`top = tabBtnCenterY - 14`，从右往左排，`right:12` 起；



  3. **取不到 tab 行一律 `restore()`**（不搬），让插件留在自己的 `header.actions`；



  4. 宽度不够等比压缩（底线 56px），靠省略号收尾。



- **验证**：`_diag/_tabdock_sim.js`（人造 tab 行，430/393/375）**42 绿 0 红**：



  原生模型按钮 `y=817/737/697` 在会话框内、`tag=null` 零干预；



  dcc/po `y=83` 与 `tabY=83` 同行、不压 tab、不出屏、互不重叠。



  `_diag/_repro93.js`（注入当前 shim）原生按钮 `[146,729,172,28] position:relative` 归位。



  闸门 `regression.js` **75 绿 0 红**（`src=36b88e2e3847`）。



- **长期教训**：插件可以搬，**原生按钮一个像素都不许动**。以后凡是想 `fixed`/`transform`



  某个原生元素，先问「这是官方的还是插件的」——官方的就停手。



  tab 行没 slot 是官方限制，只能 App 侧 fixed 插件，且必须有「取不到就不动」的分支。



#### R25.1 第二真凶：`releaseHijack` 清插件外观 → 积分胶囊 / 优化胶囊一起消失



- **症状（老总 2026-10-23 12:5x 追问）**：「积分胶囊，还有个提示词优化插件呢，。」



  原生按钮回来了，但**两个插件自己也没了**。



- **根因（两条叠加）**：



  1. `releaseHijack()` 的清单里含 `[class*="dcc-root"]` / `[class*="dsh-po-capsule"]` /



     `.cm-stat` 等，**每个 tick** 都去清它们的 `display / height / background / border /



     box-shadow / margin / padding`；



  2. `dockOne()` 只写定位属性，**从不写回 `display`** → `display` 被抹成空串后，



     `inline-flex` 的胶囊塌成 0 高、背景边框全丢，插件不会重渲染补回 → 真机整块消失。



  3. 另有 `releaseDccRoot()` 按 `el.style.cssText` 判据，会把插件**自己写的 inline 一并清掉**



     （display / background / border / height）。



- **修法（build 93 第二轮）**：



  1. `DOCK_PROPS` 收窄到 **9 个定位属性**：



     `position / left / right / top / bottom / z-index / transform / max-width / overflow`；



  2. `dockOne()` 只写定位（+ `max-width` / `overflow` 防压缩溢出），



     **不再写** `height / width / flex / align-items / padding / margin`；



  3. `releaseHijack()` 的 `sels` 移除 `.dcc-root` / `[class*="dcc-root"]` /



     `.dsh-po-capsule` / `[class*="dsh-po-capsule"]`，只剩 `[data-dsh-pos] / .cm-stat-entry /



     [class*="cm-stat"] / .cm-bbox / [class*="cm-bbox"]`；



  4. `releaseDccRoot()` **整函数停用成空壳**（`return;`，保留函数防调用点报错）。



- **验证**：`_diag/_tabdock_style.js` **26 绿 0 红** —— 停靠后



  dcc `{"display":"flex","bg":"rgb(238, 238, 255)","radius":"12px","pad":"0px 10px","h":26,"border":"1px"}`，



  撤销后 `{"display":"inline-flex","pos":"static","tag":null}` 完整还原。



  `_tabdock_sim.js` 仍 **42 绿 0 红**（375 档 dcc `[242,84,89,26]`、po `[321,84,42,26]`）。



- **长期教训**：**位置归 App，外观归插件**。`position:fixed` 会把 `inline-flex` 计算成 `flex`，



  这是 CSS 规范行为不算破坏；但如果 App 侧顺手去「清样式」，就会把插件自己画的东西删掉。



  以后想清某个元素的样式，先问「这个属性是定位还是外观」——外观一律不碰。



### R26 会话 tab 栏的归属真相：它是插件地盘，胶囊应该自己 Portal 进去（v1.0.131 build 94）



- **我错在哪**：前面几版一直断定「tab 行没有任何官方 slot，插件放不进去，只能 App 侧 `fixed`」，



  于是写了 shim_27 用 `position:fixed` 把胶囊搬到 tab 行右侧。这套做法依赖坐标计算、



  宽度压缩、溢出裁剪，脆弱且两端不一致。



- **老总 2026-10-23 12:01 纠正（原话）**：「你放屁。对话 轨迹 系统监控，旁边可以放。



  **轨迹 系统监控 就是 dsh 插件（dsh-system-monitor-plugin）生成的啊，不是官方原生按钮**。



  所以积分胶囊和提示词插件按钮！也可以做到放这里啊。原生会话框任何按钮都不要动，



  不是悬浮的！是会话框一个整体的原生。」



- **源码真相**（`@deepseek-ai/dsh-client-ui-conversation/lib/client.js`）：



  ```jsx



  <div role="tablist" data-conversation-tabs="" class={styles.tabs}>



    {tabs.map(v => <button role="tab" class={styles.tab}>{v.label}</button>)}



  </div>



  ```



  `tabs` 来自 `slots.entries("conversation.view")` —— 每个注册项一个 tab。



  「对话」= 官方 ui-conversation、「轨迹」= 官方 ui-trajectory、



  **「系统监控」= 第三方插件 `dsh-system-monitor-plugin`**（它 `slots.inject("conversation.view")`



  注册了 `order:30` 的第 3 个 view）。



  容器 `display:flex; gap:36px; padding-left:8px; grid-column:1/-1`，三个 tab 只占左端



  约 180px，**右侧全是空 flex 空间**。显示条件 `showTabs = !hideChrome && tabs.length > 1`。



- **修法（两端一起改，这次是插件侧主导）**：



  1. 插件 `dsh-our-free-model-composer-credits` v1.3.0 / `dsh-prompt-optimizer` v1.6.0：



     注册位留在 `conversation.session.header.actions`（降级位），组件里



     `ReactDOM.createPortal(capsule, document.querySelector('[data-conversation-tabs]'))`。



     锚点用**稳定语义属性** `data-conversation-tabs`，不用哈希类名。



  2. CSS：`[data-conversation-tabs] > .dcc-root { align-self:center; flex:none; margin-left:-14px; }`



     —— tab 栏默认 `align-items:stretch` 会把 24px 胶囊拉满整行。



  3. iOS `shim_27` 的 `pickers()` **改为返回 `{dcc:null, po:null}`**：



     App 侧不再搬任何插件，插件自己就在正确位置，再 `fixed` 一次等于把 tablist 里的元素



     拽出来。原生 `ofTiQG` 依旧零干预。



- **实测（电脑端会话态，原配置 developerTools:false）**：



  | 档位 | tab 栏 | 优化胶囊 | 积分胶囊 | 原生模型选择器 |



  |---|---|---|---|---|



  | 1440 | `[300,50,1112,26]` 对话@308/轨迹@370/系统监控@432 | `[506,50,85,26]` parent=tabs | `[613,51,108,24]` parent=tabs | `[874,833,303,28]` relative |



  | 1280 | `[300,50,952,26]` | `[506,50,85,26]` | `[613,51,108,24]` | `[763,733,303,28]` relative |



  | 1024 | `[300,50,696,26]` | `[506,50,85,26]` | `[613,51,108,24]`（自动压到 75 宽） | `[632,701,303,28]` relative |



  三档各 **13 绿 0 红**：parent 是 tablist、`align-self=center`、与 tab 零重叠、不出屏、



  `docSW == vw`、会话框内零插件元素、原生按钮 303px 全宽未被动过。



  截图 `_diag/_enter_session.png` 肉眼可见：`对话 | 轨迹 | 系统监控 | ✨优化 ⚙ | Lobster · —`。



- **长期教训**：



  1. 判断「某区域能不能放插件」，先查**谁渲染了它**。tab 行是 `conversation.view` 渲染的，



     那就天然是插件共用区；不要因为「没有 `[data-slot]` 元素」就断定放不了。



  2. **位置应该由插件自己争取**，App 侧 `fixed` 只是没有更好的办法时的临时手段。



     插件能把东西放进正确容器时，App 必须退出（否则两边打架，92/93/94 三次折腾同一根因）。



  3. 找锚点优先找 `data-*` 语义属性（`data-conversation-tabs` / `data-queue-dock`），



     CSS Module 哈希前缀（`ank0OG_` / `_727C8a_`）换版即失效。



#### R26.1 胶囊左右次序 + 原生按钮「不是悬浮」（build 94 收尾）



- **老总 12:28**：「积分胶囊和提示词插件更换位置，因为提示词插件点击优化后会弹出更长的菜单，



  会遮挡后面的插件。」→ 原来顺序是 `系统监控 | 优化 | 积分`，优化点开后从 85px 长到 238px，



  把右边的积分胶囊挤开/盖住。**改为 `order:1`（积分）/ `order:2`（优化）**，



  优化排最右，展开只往右侧空白长，遮挡结构上不可能发生。



  实测 1440：积分 `x=506`、优化 `x=603`（右），闸门 14 绿 0 红。



- **老总 12:33**：「会话框底原生的 + 完全权限 和 模型选择按钮。**不是悬浮，是和会话框一体的**。」



  → 核查发现 `alignComposerButtons()` 每 tick 给 `composerStack` 里每个 button 写



  `transform: translateY(±Npx) !important` 去硬拉中线。**这一掰就把原生按钮掰出了官方基线**，



  视觉上就像浮在会话框上。另外还有一条 `standardControls _trigger { max-width:150px }`



  在给原生模型按钮硬限宽。



- **修法**：



  1. `alignComposerButtons()` **停用成空壳**（`return;`，保留函数防调用点报错）。



  2. 删除「模型选择器限宽 150px」整条 CSS 规则。



  3. 只保留 `flex:0 1 auto` + `min-width:0` + `ellipsis`（允许收缩防溢出，不产生位移）



     与 `fixComposerClamp()`（只在已越界时钳回，幂等）。



- **反证**：停用后闸门 `[会话框] N 个按钮按行中心齐平` 仍为 **行内最大离散 0px**



  （2 行 / 3 行三档全绿）—— 证明官方 flex 本来就排得齐，之前的 transform 完全是多余的。



- **新增机械断言**：`[会话框] 原生按钮零干预（无 inline position/transform，不是悬浮）`



  —— 逐个数会话框内非插件按钮的 inline `position`/`transform`，写一个就红。



  插件元素按类名前缀（`dcc-` / `dsh-po` / `cm-stat` / `cm-bbox`）排除。



### R27 顶栏「每个模块定宽、互不重叠」：标题 × 智能体团队 × 任务运行中（v1.0.131 build 94）



- **老总 13:38 真机截图**：「顶部智能体团队，如果会话有新建子 agent，显示转圈圈 +



  智能体后台任务运行中，和现有的顶栏标题重叠。主要是手机屏幕不够宽，重叠在一起了。



  **规范每个模块的宽度，不重叠**。」并明令「**纳入以后不要重复产生**」。



- **实测取证**（393 移动布局，进真实会话后 dump）：



  | 元素 | rect | 说明 |



  |---|---|---|



  | `titleRow` | `[96,8,285,36]` | 右缘 381 |



  | `crumbs`(nav) | `[150,10,135,32]` | **pos=absolute**，右缘 285 |



  | `headerUtilities` | `[282,12,79,28]` | 左缘 282 |



  → **标题右缘 285 > 右侧模块左缘 282 = 重叠 3px**；往 utilities 塞一个真机同款



  「⭕ 任务运行中」94px 徽标后，**重叠扩大到 105px**，与老总截图完全一致。



  tab 行同时被压：`button[role="tab"]` 计算样式 `white-space: normal`，压缩即竖排



  （老总截图「轨/迹」「系统监/控」各占两行）。



- **根因两处，都在 App 自己的 shim 里**：



  1. `[data-phase] header [class*="crumbs"] { position:absolute; left:54px; right:96px }`



     —— 右预留 96px 是当年按固定值拍的，右侧一长（智能体团队 + 任务运行中）就压上去。



  2. 同一文件又强制 `button[aria-label*="智能体团队"] { min-width: max-content }`



     —— 右侧模块永不收缩，只会更宽。



- **修法（三条，缺一即红）**：



  1. 右预留改 `right: var(--dsh-head-right, 96px)`、`max-width: calc(100% - 54px - var(--dsh-head-right, 96px))`；



     `--dsh-head-right` 由新增 `fixHeaderFit()` **实测**右侧模块真实左缘反推（含 6px 间隙），



     JS 死时退回 96px（= 今天行为，不退化）。



  2. 右侧模块独立上限 **30vw**（`headerUtilities`），与标题右预留**解耦**。



     ⚠️ 踩坑：一开始把右侧宽度写成 `calc(var(--dsh-head-right) - 6px)` 与标题互相推导，



     形成死循环 —— **四档视口实测恒差 14px 重叠**，数学上无解。必须各自独立。



  3. tab 行：容器 `flex-wrap:nowrap`；`button[role="tab"]` 改 `flex:0 0 auto` +



     `white-space:nowrap`（永不竖排）；非 tab 子元素 `flex:0 1 auto; min-width:0`；



     窄屏（≤560）`gap: 36 → 12px` 并把插件胶囊的 `margin-left:-14px` **清零**



     （gap 一收窄，负边距就变成负间距，实测重叠 2px）。



- **实测结论**（四档，每档都塞 94px 假徽标的最苛刻场景）：



  | 视口 | BEFORE | AFTER 标题宽 | 重叠 | 竖排 |



  |---|---|---|---|---|



  | 430 | 重叠 105px | 113px | 0 | 0 |



  | 393 | 重叠 105px | 87px | 0 | 0 |



  | 375 | 重叠 105px | 74px | 0 | 0 |



  | 320 | 重叠 62px | 36px | 0 | 0 |



- **新增机械断言**（`regression.js` 断言 9d，三条）：



  `[顶栏] 标题右预留走 --dsh-head-right 实测` /



  `[顶栏] 右侧模块限宽 30vw` / `[顶栏] tab 行永不竖排`。



- **长期教训**：



  1. **顶栏每多一个模块，就必须重新分配一次宽度** —— 固定像素预留（96px）在



     「今天刚好」之后就一定翻车，凡是「让位」类留白一律走实测变量 + 兜底默认值。



  2. 两个互相推导的宽度变量必然死锁（14px 恒定重叠），**上限必须独立给定**。



  3. `white-space: normal` 的 flex 子项被压缩时不是出省略号，而是**竖排**——



     任何横向排列的模块必须先 `nowrap`，再谈省略。



### R28 上滑/切会话时整页错位几秒再跳回：事后校正的过渡态破绽（v1.0.131 build 95）



- **老总 16:00 反馈**：「顶栏和会话框上滑，或者打开新会话，读取旧会话几秒钟，



  会整体错误，加载完毕再跳回来正常位置，啥原因？」



- **根因：几何校正全是「事后校正」，过渡态必有一帧错值。**



  1. `fixTopChrome()` 每轮**无条件**「清 `margin-top` → 重量 `getBoundingClientRect().top`



     → 再写 `want - cur`」。清掉与写回之间**必然存在一帧无 margin**。



     上滑 / 切会话时 MutationObserver 与 3 秒兜底被高频触发 → 肉眼就是整页上下跳，



     直到目标值不再变化才停。



  2. `fixHeaderFit()` 在切会话瞬间右侧模块尚未挂载（宽 0）→ 旧逻辑回落 `96px`



     → 标题先铺满顶栏 → 数据读完、utilities 出现 → 又缩回 `216px`。



- **修法（两条「过渡态绝不动」守卫）**：



  1. `fixTopChrome`：`want` 与 `window.__dshMtWant` 相同且本元素 `dataset.dshMt==='1'`



     → **直接 return，一个属性都不碰**（稳态零写入）。元素被 React 重建或 want 真变了才校正一次。



  2. `fixHeaderFit`：`right ≤ 0`（测不到右侧模块）→ **沿用上次值 return**，绝不回落 96px。



     注意「测不到 = 右侧没东西 = 标题可以宽」，逻辑自洽，不会永久不写（实测四档均正常写入）。



- **取证方法**：沙箱打开的是裸 DSH 页，**没有 App 注入层**，必须先把



  `_diag/app_inject.js`（从 Swift 提取的真身）`addScriptTag` 注进去，再模拟原生下发



  `__dshNativeStatusBar=47 / __dshTopShift=18`，然后每 120ms 采样序列（`_jit_probe.js`）。



  会话态实测 `colTop=27` 恒定、`--dsh-head-right=216px`，证明稳态无误、问题只在过渡态。



- **95 真身复核**（`_gate95_recheck.js`，直接注入真身 shim、非手抄副本）：



  430/393/375/320 四档 `--dsh-head-right` 分别为 237/216/206/176px，标题宽 123/107/99/74px，



  **重叠 0、竖排 0、tab 宽恒 [26,26,52]** —— 95 的守卫没有破坏 94 的修复。



- **长期教训**：



  1. **凡是「清属性 → 重量 → 再写」的校正，都必须加稳态短路**（目标未变则零写入）。



     上滑、切会话、读旧会话都是高频触发源，中间那一帧必然被眼睛看到。



  2. **校正函数在目标缺失时不要回落默认值**，要沿用上次值 —— 回落就是「先错后跳」。



  3. 沙箱切会话是瞬时的（数据已缓存），复现不出真机「读几秒」的中间态，



     这类问题**只能靠代码结构定因 + 老总真机验收**。



- **新增机械断言**（`regression.js` 断言 9d 另两条）：



  `[顶栏] 校正稳态零写入` / `[顶栏] 标题右预留过渡态沿用上次值`。



### R29 95 反向翻车：稳态短路把顶栏永久锁死在加载中途那一帧（v1.0.131 build 96 根治）



- **发现经过**：95 发版后用 A/B 同条件复核（`_ab94_95.js`：同一浏览器、同一套页面操作，



  分别注入 94 / 95 真身 bundle）。四档重叠与竖排都是 0（两者一致），



  但 **`titleRow` 的 y 坐标 94 是 35、95 是 -4，差了 39px** —— 顶栏被顶进状态栏。



- **取证**（`_mt_why.js`，直接 dump `centerCol` 的 rect + 内联 margin + 标记位）：



  | | col 实测 top | inline margin | 判定 |



  |---|---|---|---|



  | 94 | **27** | 空（每轮清→量→对齐→不写） | ✅ 正确 |



  | 95 | **-12** | `-12px` **锁死**，T1 与 T2(+4s) 一模一样 | 🔴 顶栏缩进状态栏 |



- **根因：短路条件判的是「目标值没变」，而目标值是个常数。**



  `want = sb - 2 - shift` = `47 - 2 - 18` = **27 恒成立**，



  95 的短路 `col.dataset.dshMt==='1' && |__dshMtWant - want| < 0.5` 因此**恒真**——



  一旦首轮（页面还在加载、天然位置是 39）算出 `d = 27 - 39 = -12` 并写下，



  之后**永远命中短路，位置再也不自愈**。加载完成后天然位置变成 0，



  叠加那 -12px，顶栏就永久停在 -12。



  94 的「每轮清了重测」虽然会跳，但至少能收敛到 27；95 为了不跳，把位置**焊死**了。



- **修法（96）**：**增量补偿**，两头都不要。



  1. 删掉 `col.style.removeProperty('margin-top')` —— 这是 94 裸奔帧的唯一源头，



     96 全程**不清任何属性**。



  2. 短路条件从「want 没变」改成「**实测残差为 0**」：



     ```js



     var cur    = col.getBoundingClientRect().top;              // 带现有 margin 的实测位置



     var curMt  = parseFloat(col.style.marginTop) || 0;         // 现有 margin（React 重建后为 0）



     var target = curMt + (want - cur);                         // 在现有 margin 上补残差



     if (Math.abs(target - curMt) <= 0.5) return;               // 已对齐 → 一个属性都不碰



     setPI(col, 'margin-top', target + 'px');



     ```



     数学依据：天然位置 `n = cur - curMt`，要 `n + target = want` → `target = curMt + (want - cur)`。



- **效果**：天然位置加载中 39、加载完 0 都无所谓——实测 top 恒等于 27。



  `_mt96_verify.js` 对照实测（430×932，进会话 → 上滑 14 帧 → 切会话 14 帧）：



  | | 静止 | 上滑 14 帧波动 | 切会话 14 帧波动 | 结束 |



  |---|---|---|---|---|



  | 94 | 27 | 0.0px | 0.0px | 27 |



  | 96 | **27** | **0.0px** | **0.0px** | **27** |



  96 与 94 稳态位置完全一致（无新位移），且过程中零波动；95 是 -12。



- **长期教训**：



  1. 🔴 **短路条件绝不能用「目标值未变」当判据**——目标是常数时条件恒真，



     等于把首帧（往往是加载中途的脏数据）焊成永久状态。



     判据必须是**实测残差**（"现在对不对"），不是"我想要的东西变没变"。



  2. 🔴 **「消除跳变」和「保持自愈」不能只取一个**：清了重测会跳、锁死不跳但会错。



     唯一正解是**不清属性 + 增量补偿**——既没有裸奔帧，又能逐轮收敛。



  3. 改完必须**同条件 A/B 对照**（94 vs 95 vs 96 同一浏览器同一操作序列），



     单看"有没有重叠"会漏掉位置偏移；这次就是靠 `titleRow.y` 的 39px 差才揪出来的。



- **新增机械断言**（`regression.js` 断言 9d 三条，缺一即红）：



  `[顶栏] 校正稳态零写入（已对齐就不碰任何属性）` /



  `[顶栏] 顶栏位置走增量补偿（target = curMt + (want - cur)）` /



  `[顶栏] 校正绝不清 margin（bundle 内 removeProperty('margin-top') 出现次数必须为 0）`。



### R30 顶栏「1个后台任务运行中」与智能体团队按钮重叠 + 底栏稳态常驻（v1.0.131 build 96 根治）



- **老总 17:38 实锤截图**：「看看顶栏，文字1个后台任务运行中和智能体按钮 重叠。」

- **根因：绝对定位硬编码（`placeAbs`）的恶果。**



  1. `moveAgentBadge()` 假定后台任务永远只有 22px 窄图标，调用 `placeAbs(team.parentElement, hw - 52, 32)` 将智能体团队用 `position: absolute; right: ...` 强行钉死在右侧 52px。



  2. 但任务真实运行时，DSH 渲染的是完整状态组件「**1 个后台任务运行中**」（宽度 152px）。该组件自然向右延伸，正好与钉死在右侧的智能体团队重叠，「运行中」三字被智能体图标正面骑脸。



  3. `fixBottom()` 在读旧会话等请求的 2 秒内因 `room == 0` 把底部 padding-bottom 扒掉、回包后再装回，引发会话框错位颠簸；同时原生层未关闭外层 `isScrollEnabled`，导致整页仍可被拖拽上滑。



- **修法**：



  1. **解除顶栏绝对定位**：撤销 `moveAgentBadge()` 中对 `team` / `badge` / `jobs` 的 `placeAbs` 暴力钉死，统一恢复为 `position: static` 的流式排列。各模块在 `headerActions` 内作为 flex 项自然顺排，物理上绝对零重叠，左侧标题通过 `fixHeaderFit` 自动避让整组宽度。



  2. **底栏稳态常驻**：`fixBottom()` 在处于会话态或建立过床垫时保持常驻稳态，无论内容是否满一屏，底部 padding-bottom 均恒定存在，彻底抹平读旧会话数据请求期间的上下颠簸。



  3. **原生滚动彻底锁死**：`updatePageScrollLock` 确认 DSH 页面后设置 `sv.isScrollEnabled = !shouldLock`，从手势层杜绝整页被手指拖拽上滑。



### R31 顶栏智能体团队与后台任务动态绝对排位（不抢位、不重叠）+ 弹窗说明左对齐（v1.0.131 build 97 根治）



- **老总 19:27 反馈（实锤截图 1-2）**：「退回95版本，更严重。你自己看看截图1-2。更加重叠错乱了！！！你干什么？ 然后更新说明和关于这里123456靠左对齐。」

- **真实病因深度剖析**：



  1. **智能体团队有双重写入者**：`shiftAgentButtonRight()`（旧版写死 `right:44px`）与 `moveAgentBadge()` 并存。只改其一会导致另一条代码继续将智能体暴力钉在 44px。在 96 中盲目尝试将智能体改回 static 时，由于父容器是 DSH 的动态结构，导致智能体跑到了屏幕最左侧（x=62），直接压到了左侧标题正上方！



  2. **绝对定位的唯一正解是「按实测宽度动态串联排位」**：



     - 最右侧抽屉开关占用 `38px`（到 `hw - 42`）；



     - 智能体团队固定放置在 `hw - 46`（坐标大约 x=358）；



     - 后台任务指示器：动态测量其实测渲染宽度 `jw`，严格落位在 `hw - 48 - jw`（若任务宽 152px 则落位在 230px，若宽 32px 则落位在 350px），**两两之间永远保持 6px~8px 安全间隙，物理上彻底隔开，无论任务文字长短绝对无法重叠**！



     - 标题右侧预留由 `fixHeaderFit` 自动测量后推导 `--dsh-head-right`，保证标题文字在到达后台任务前优雅省略。



  3. **关于页与更新说明居中问题**：系统原生 `UIAlertController` 的 message 标签默认是 `textAlignment = .center`，导致序号 123456 变成了中间参差不齐的锯齿排版。通过 `alignAlertMessageLeft` 递归视图树将包含多行/符号的标签设置为 `.left`，实现完美靠左对齐。



### R32 后台任务胶囊被 32×32 规则钳制 + 胶囊车位公式漂移 + 标题预留盲区（v1.0.132 build 101 根治，2026-10-24）



- **症状（老总 2026-10-24 反馈）**：97 基线上按钮顺位全部正确，但后台任务运行时「转圈圈 + 1 个后台任务运行中」文本与「智能体团队」按钮重叠；标题长时也会压住胶囊。

- **🔴 本条修正 R31 的一个错误结论**：R31 写的「`hw - 48 - jw` 动态串联排位两两永不重叠」**不成立** —— 该公式让胶囊右缘随宽度漂移：jw 小（转圈圈 28~32px）时右缘落在 hw-76~80，压住子智能体徽标车位 [hw-94,hw-72] 并啃到团队按钮 [hw-78,hw-46]；jw 大（满文本 130px+）时整颗胶囊被推到标题区正上方。

- **根因链（四处叠加，探针 `_diag/_probe_r23_trace.js` 逐 tick 实锤：wrapper 恒 32px / right:72px 五个 tick 纹丝不动）**：



  1. **真凶 · 32×32 图标按钮统一规则漏排除**（v1.0.83 遗留）：`[data-phase] header [class*="titleRow"] button:not(打开目录)…:not(智能体团队)` 一律 `width:32px !important; min-width:32px !important`——排除名单**没有「后台任务」**。该规则特异性极高，压过 97 版胶囊自己的 `width:auto !important`（Build 97 里从未生效过）→ 真机胶囊被硬钳 32×32，`「1 个后台任务运行中」`文字 span（nowrap）从按钮右侧裸溢出，糊在徽标/团队按钮上。



  2. **测量死循环**：`moveAgentBadge` 用 `placeAbs` 把胶囊 wrapper 宽度冻结在上一帧测量值；按钮在冻结宽度内被裁/溢出后，`getBoundingClientRect` 每次都量回冻结值 → jw 永不更新，wrapper 永不重排。



  3. **车位公式漂移**：见上，`hw-(48+jw)` 随 jw 双向漂移。



  4. **fixHeaderFit 盲区**：只量流内 `headerUtilities`；胶囊/团队/徽标 wrapper 被 `placeAbs` 绝对定位后 utilities 塌缩为 0，兜底只量到 32px 车位 → `--dsh-head-right` 回落 96px → 标题伸进胶囊正下方。



- **修法（build 101，全部在 `DSHios/ViewController.swift`）**：



  1. 32×32 规则排除名单补 `:not([aria-label*="后台任务"])`（两条 titleRow 选择器都补）——不做此排除，下方一切胶囊宽度约束全部无效；



  2. `moveAgentBadge` 胶囊分支：测量前先解冻 wrapper（`width:auto`，同一 JS 任务内量完即写回，零中间帧零抖动）→ 量自然宽度 → 钳 40vw 上限 → **右缘恒定 `hw-102`**（= 徽标左缘 hw-94 再保 8px），胶囊只向左伸展，徽标出现/消失不跳位；



  3. `fixHeaderFit` 改「全量候选取最左缘」：utilities + headerActions + 胶囊/团队/徽标 wrapper 一并实测（只认右半区 left>rb.left+40），预留 = rb.right - 最左缘 + **8px** 间隙；上限从 55vw 收紧为 `vw-132`（恰好盖住 40vw 胶囊车位，同时标题最少剩 ~70px）；「过渡态沿用上次值」守卫原样保留。



  4. 按钮级最后防线：胶囊 `max-width:40vw !important + overflow:hidden + text-overflow:ellipsis` + 子 span 同步钳制——**JS 死亡时文本也绝不越过按钮边界**；数字「1」在 375~430 全档完整显示。



- **闸门防线**：`regression.js` 断言 9e（`GATE.jobCapsuleGuard`）4 条特征钉死；探针 `_probe_r23_jobscap.js`（430/393/375 三档、冷挂载+文本变长两场景）对拍胶囊×团队/徽标/标题全部零重叠、8px 间隙成立。⚠️ 探针场景 B1 的 32px「重叠」是人为把 aria-label 改成 `●` 的假象——官方组件 aria-label 恒为「N 个后台任务运行中」（`dsh-client-ui-jobs` 的 countLabel），不存在该状态。

- **方法论沉淀**：①「写入者自己量自己」的绝对定位必须先解冻再测量，否则测量值被上一次写入锁死；②高特异性统一规则（v1.0.83 32×32）新增受控元素时**必须检查排除名单**——胶囊在 97 版里写的 `width:auto !important` 从未生效过就是被它压死的；③绝对定位元素会让流内容器塌缩，凡是「量容器反推预留」的逻辑必须把绝对定位子元素一并纳入候选。

- **🔴 R32b 追加（2026-10-24 真机复检，build 102 候选）**：老总双截图实锤「标题在只剩省略号/展开完全两态间高频横跳」。根因：DSH 流式输出每 ~300ms 重渲染一次，胶囊 wrapper 被打回流内一帧（内联样式清零），当拍 utilities 实测矩形被瞬时态污染（430 档量出 378px→顶格 298，标题只剩 62px），下一拍 shim 冻回绝对定位又量回 249px——两个值逐拍互写（探针 `_diag/_probe_r33_flicker.js` 节点级重挂载复现 62↔111px）。终版修法：**胶囊在场时标题预留「单一真值」化**——只由恒定车位算术 `Math.round(rb.right)-(Math.round(hw2)-102-jobsW)+8` 决定（jobsW 由 moveAgentBadge 持久化在 `window.__dshJobsW`），utilities 流内矩形只在无胶囊时采信；胶囊消失须三拍确认（`__dshJobsMiss≥3`）防瞬时卸载闪落闪涨；写入侧吞 ≤4px 亚像素抖动。⚠️ **防抖教训**：曾试「预留变小须双拍确认」，持续流式下瞬时值反复把确认计数清零，防抖失效甚至把坏值锁死（探针实测 reserve 卡死 298）——**周期性污染源面前，防抖治标，唯一真值才治本**。闸门新增防横跳断言（R32 组 5 条，全量 90 绿/0 红），探针 430/393 重挂载场景全程单值。

- **🔴 R32c 追加（同日老总双截图 10:39:53/55，build 102 候选）**：截图实锤**第二个横跳源**——会话流式输出中**并无后台任务胶囊**，标题仍在「老总...」（62px）/「老总， 我已经完全按照您的指」（~250px）间跳。根因：React 重挂载把 headerActions（智能体团队容器）打回流内、被流式内容挤压到左端（left≈124 → 预留顶格 298），下一拍 shim 冻回又量回 96。修法：**流内矩形一律不采信**——候选必须 `getComputedStyle().position === 'absolute'`（即已被 moveAgentBadge 冻结的稳定态），流内帧 right=0 → 过渡态守卫「沿用上次值」，横跳死。探针阶段 3（无胶囊+团队容器节点级重挂载）reserve 单值 96 稳定。



### R33 会话图片「放大查看」预览层秒消失（老总口称「图片闪退」，v1.0.132(102) 根治，2026-10-24）



- **症状**：会话中点图片放大，预览层瞬间消失（「图片闪退」）。**App 不退、无任何崩溃日志**——老总先发来的 .ips 是 1.0.123(62) 时代 10-19 的侧滑删除崩溃（该问题 1.0.124 墓碑机制已修，与本症无关），据此确认本症不走崩溃通道。

- **根因（探针 `_diag/_probe_r34_lightbox.js` 实锤，官方组件源码 + style 写入序列双证据）**：



  1. 官方预览层 = `dsh-client-ui-primitives` 的 **ImageLightbox**：body-portal 上的 `div.backdrop[role=dialog][aria-modal][aria-label=图片预览]`，**尺寸靠 `inset:0` 四边锚定**，内部 stage/mask（mask 挂 `onMouseDown=onClose`）+ img + close 全是 absolute（不撑父高）；



  2. backdrop 命中 shim_00 watchdog 管辖名单（`[role="dialog"]`），挂载后 **4ms 内**被 `adjustElement` 手术：`max-width:410 + max-height:912 + left:10px + top:70px + right/bottom:auto` —— 四边锚定被改成 top+left+auto，**塌缩成 5×0 像素隐形**（探针实测 rect [10,70,5,0]）；



  3. 用户视角 = 预览层「闪退/打不开」，App 活着无日志，逐字吻合。



- **修法**：watchdog `adjustElement` 开头整层豁免「含 img 的 modal dialog」（`el.matches('[role="dialog"][aria-modal="true"]') && el.querySelector('img')` → return）——灯箱自带完整视口几何，关闭按钮另有 CSS 钉位兜底（v1.0.131 既有块），双指缩放手势由 pinch shim 提供，零接触。

- **验证**：修复后 backdrop 恢复 `inset:0px` 全屏、watchdog 零接触（style 写入序列仅剩无害的 touch-action/overflow）、**点遮罩关闭通道完好**；闸门新增 `[图片预览·R33]` 断言（91 绿/0 红）。

- **方法论沉淀**：①「App 活着但界面元素秒消失」≠ 崩溃，别去翻 .ips——先查 shim 对该组件 DOM 的每一次 style 写入（MutationObserver 抓写入序列是定位这种案的利器）；②watchdog/clamp 这类「越界浮层回收」逻辑对**靠四边锚定（inset:0）定位的全屏官方组件**是天然炸弹——锚定被改成 top+left+auto 后子元素撑不起尺寸，秒变 0×0；凡 role=dialog 全屏层必须先验豁免。



### R35 右侧抽屉「顶栏闪烁 + 功能按钮下移 + 关闭后抽屉按钮出屏」三症状（v1.0.134(103) 根治，2026-10-24）



- **症状**（老总真机截图 + 描述）：①右抽屉打开瞬间顶栏闪烁一下；②打开后顶栏几个功能按钮下移两个位置；③关闭抽屉回到主会话后，右侧抽屉开关按钮超出屏幕右缘。

- **根因**：DSH 前端自己会写 `--dsh-statusbar` 且真机实测 75（偏大 18~22px）。React 重挂载面板/抽屉节点时首帧直读它 → 面板 padding-top 偏大 → 内容整体下沉（闪烁 + 按钮下移 + 侧栏子菜单下沉同根）。出屏是第二条线：防出屏 bleed 补偿只在自身扫描周期跑，React 重挂载抽屉按钮后补偿全丢 → 出屏空窗。

- **修法**：①三处面板 padding-top 公式与固定浮层 top 改优先读原生专属 `--dsh-sb-native`（原生下发、DSH 写不动，重挂载首帧即正确），JS 未下发时退回旧变量兜底；②新增 `syncDrawerGeometry()` 挂进 syncPanelNav 300ms 常驻环：右栏/侧栏内联 padding-top 幂等校正（值不对才写）+ 抽屉按钮防出屏「只补不清」补位（已有补偿交给 bleed guard，防「写→回屏→判不溢→清→再写」自振荡，_r35b_run4 实证）。

- **验证**：闸门新增 `[抽屉·R35]` 两条断言（原生变量优先公式 ×2 + 浮层 top、几何守恒环 + 防出屏补位），删任一即红。



### R36 左侧目录按钮与二级子菜单重叠 → 整排隐藏 + 边缘手势操控（v1.0.134(103) 根治，2026-10-24）



- **症状**（老总 2026-10-24 拍板）：左侧目录按钮与打开后的子菜单重叠，历史靠「下移子菜单按钮位置」避让，很别扭。

- **老总方案**：完全隐藏左侧目录按钮；屏幕左缘从左往右滑打开目录、从右往左滑关闭；子菜单页同样左滑返回上一页，最大退到会话主界面、不能再退；偏移遮挡的二级子菜单恢复原位。

- **修法**：①目录/侧边栏开关按钮整排隐藏 —— A/B 实证（_diag 逐属性对拍）`visibility:hidden` 与 `pointer-events:none` 都会弄哑 DSH 开关的程序化 click（React 合成事件过滤这两类目标），`display:none` 真机又赢不过 DSH 侧 (0,3,1) 高特异性规则，唯一全胜组合 = **盒子压 0 + overflow:hidden + opacity:0**（视觉消失、无命中热区、click 通道无损）；②新增 `setupDshEdgeGestures` 手势单例：左缘 ≤32px 右滑 ≥56px 开目录，任意位置左滑 ≥56px 依次「关目录 → 关右侧面板 → 子页返回」（都不命中就不动，主会话页无返回钮天然钳制）；输入框/contenteditable、横向滚动容器、纵向位移占比过大一律放行；WKWebView allowsBackForwardNavigationGestures=false，与系统边缘返回手势零冲突。

- **🔴 连带不变量更替（断言 7）**：v1.0.125 旧断言「插件页左上角 fab 可见可点」作废 —— R36 后 fab 必须**隐藏但元素还在**（插件页 pageHead 族无任何「返回」按钮，`_probe_r36_pluginpage.js` 实测 backCands=[]，fab 元素是手势 `openDir()` 在这类页面的唯一 click 载体，删元素=插件页死锁）；fab 运行时可见 = 隐藏规则被 DSH 特异性压过 = 红。

- **验证**：闸门新增 `[手势·R36]` 两条断言（0-size 组合在且无 visibility/pointer-events/display:none 回潮、手势单例 + 开合链在）+ 断言 7 更替（fab 隐藏态 + 手势通道元素在），删任一即红。



### R35b 文件工作区顶栏仍下移 + 返回后抽屉按钮仍出屏（v1.0.135(104) 根治，2026-10-24）



- **症状**（老总装 103 后二轮报障）：①打开右侧抽屉进文件工作区，顶栏按钮还是下移；②返回主会话后右侧抽屉按钮还是超出屏幕范围；③左滑手势「整个左侧屏幕都有效，不单单是顶部区域」（见 R36b）。

- **根因**（两条漏点，均有探针实证）：①R35 只让自己的公式改读 `--dsh-sb-native`，但 **DSH 自有规则（文件工作区/停靠面板头部等）仍直读 `--dsh-statusbar`** —— DSH 会在抽屉/工作区切换等时机把它重写回偏大的 75，读它的元素整体下移 16~22px，R35 的面板公式治不到别人的规则；②防出屏补位旧逻辑 `if (curN === 0)` 只补「无位移的初次出屏」，而真机按钮会**带着 DSH 自写的 translateX(-10) 出屏**，恰恰落在旧逻辑盲区。

- **修法**：①新增 `setupDshStatusBarGuard` 值守卫 —— MutationObserver 盯 html/body 的 style 属性变化，在**微任务里回写**（先于浏览器渲染，肉眼零闪）+ 300ms 兜底环；值等于原生实测（`__dshNativeStatusBar`/`--dsh-sb-native`）才放行，原生变量未下发的纯浏览器环境整段静默；②防出屏补位改**增量收敛**：解析 transform 里全部 translateX 求和为 curN，只要「现视觉右缘」越出 vw-2 就写 `translateX(curN - over)`（在现有位移上叠加差值，精确收敛到 vw-2），无溢出一律不碰（不与 DSH/bleed guard 抢写），写值前比对天然幂等；选择器补 `[data-sidebar-right-toggle]` 兜底；③顺带重锚：面板开合检测改按 `[data-sidebar-right-open="true"]` 属性找载体（防 DSH 再换版哈希类失效），闸门环境补 `--dsh-sb-native` 下发仿真（此前缺失，守卫在闸门里是静默的）。

- **验证**：`_probe_r35b_verify.js` 三项实测 —— 硬写 75px 后自动回写 59px ✅；带 +50px 位移强推出屏后精确收敛 `translateX(-2px)`、右缘=vw-2 ✅；清试验位移后稳态不振荡 ✅。闸门新增 `[抽屉·R35b]` 两条行为断言（会话页活体：硬写 75 必须被回写 / 带 50px 位移强推必须被拉回 vw-2 且不过拉）+ 值守卫代码在位断言。



### R36b 左滑手势全屏误触发 → 双方向收窄左缘 32px（v1.0.135(104) 根治，2026-10-24）



- **症状**（老总 2026-10-24 原话）：「左侧屏幕左滑右滑手势。是整个左侧屏幕都有效。不单单是顶部区域。」—— R36 的「左滑关目录/关面板/返回」是全屏任意位置都触发（右滑开目录虽限左缘但整条左缘竖条全高响应），真机横滑扫内容就误关误返。

- **修法**：RTL 分支加左缘闸 `if (dx < 0 && sx <= EDGE)`，与 LTR 开目录同一条 32px 竖条；防误触豁免（输入框/横向滚动容器/纵向大幅位移）不变；主会话页无返回钮的天然钳制不变。

- **验证**：`_probe_r35b_verify.js` 合成触摸四连 —— 屏中左滑(200→110)目录关态无动作 ✅、左缘右滑(16→110)开目录 ✅、**目录开着时屏中左滑不误关** ✅、左缘左滑(16→-70)关闭 ✅。闸门 `[手势·R36]` 断言追加 `if (dx < 0 && sx <= EDGE)` 在位锚点，回潮即红。



### R36c 插件页死胡同：全屏无返回钮、任何手势都退不出去（v1.0.135(104) 根治，2026-10-24）



- **症状**（老总 2026-10-24 三次报障）：打开左侧目录 → 插件，进入后全屏，任何手势都无法返回；按钮全被 R36 藏了，页面自己又没有返回钮 —— 彻底死胡同。

- **根因**（探针 `_probe_r36c_plugin.js` 双实证）：①插件页整页根 `SECTION.g9WTEG_page` 自带 `overflow-x: auto/scroll` —— 手势防误触的「横向滚动容器放行」豁免把落点其上的**所有**滑动掐死（真机触点命中它；此前闸门/探针用 document 直发合成事件绕过了命中检测，所以没露馅 —— 沙箱绿、真机死的又一案例）；②该页 `backCands=[]`，goBack() 必扑空，RTL 链路到头等于没修。

- **修法**：①`inHScroll` 加整页级容器豁免 —— 近全宽（≥0.9vw）且近全高（≥0.6vh）的滚动容器只是页面壳，不算横向滚动区；真横滚部件（代码块/轮播/tab 条）高度远小于整页，照旧豁免；②左滑链路改四连兜底：`关目录 → 关右侧面板 → goBack() → 都扑空就 openDir()` —— 任何页面必有出口，严禁死胡同。

- **验证**：真命中目标（elementFromPoint 派发、复刻真机 e.target）三连 —— 插件页左缘右滑开目录 ✅、屏中左滑不误触 ✅、**左缘左滑扑空后自动拉开目录（逃生兜底）** ✅。闸门 `[手势·R36]` 断言追加四连兜底与整页豁免锚点（`if (goBack()) return;` / `if (!isDirOpen()) openDir();` / `r0.width >= vw * 0.9 && r0.height >= vh * 0.6`），回潮即红。

- **教训**：手势类豁免逻辑必须用**真命中目标**（elementFromPoint）做沙箱验证，document 直发合成事件会绕过 e.target 相关豁免，造成「沙箱绿、真机死」。



### R37 会话框 + 号弹层「闪退」：回合运行中点 + 秒死（v1.0.136(105) 根治，2026-10-24）



- **症状**（老总 2026-10-24 装机 104 后报障）：点击会话框 + 号，弹出的选择框「闪退」——出现即秒关，无声无息。

- **根因**（取证链 `_probe_r37_console/_r37_stack/_probe_r37_idle` 三连实锤）：**会话回合运行期间（AI 流式输出中）会话被「写句柄」持有**，+ 弹层打开瞬间的命令目录预热拉取 `commands/list` 被服务端以 `session/writer-held` 拒绝（dsh-api-session-controller resume → SessionAlreadyOwnedError），前端 `[ui-input-trigger] source "command" candidates failed` 后把弹层状态直接置回 `open:false`（reducer 路径，不经过任何关闭回调，所以挂关闭回调钩子零命中、focus/hover 保活全无效）。**空闲会话对照实测弹层全程存活（150/400/1000/1600ms 四采样全 true）** —— 与注入脚本无关（不注入 JS 同样秒死），属 DSH 前端在「回合运行中点 +」场景的原生行为，桌面端同样存在。

- **排除项**：几何/焦点/hover（保活四策略全灭）、网络（RPC 走页面包装器够不到的通道，`_probe_r37_transport` fetch/xhr 计数双零）、我们的 JS/CSS（无注入对照同样死）。

- **修法**（页面层兜底，锚定语义属性 `data-trigger-menu` + `[data-composer-overlay]` 作用域，禁哈希类；**判据只用时机**——签名对照实证失败关闭与合法 dismiss 关闭的 set 参数完全同形（都是 `open:false, hit:null, groups:[]`），groups/textLen/内容判定全是烟雾弹）：沿 fiber 找弹层 store 包装 `set`，**`open:true` 后 200ms 内、且开层后无任何用户 pointerdown/Escape 的 `open:false` 一律判定伪关闭吞掉**（失败关闭实测 25~65ms——弹层还没渲染出来人类不可能响应；合法 dismiss 实测 900ms+，隔着物理鸿沟）；吞掉后 600ms 仍无 menuitem/option 内容就注入「回合运行中，指令目录暂不可用」提示行（`data-dsh-cmd-hint`）；generation 需同代（见过 open:true 才校验）、弹层保持打开、点外部正常关闭。

- **验证**：`_probe_r37_debug` 四段——路由级拦截复刻 writer-held（该 RPC 走页面层 fetch/XHR 包装器够不到的通道，只能在网络层拦）→ 弹层存活 + 提示行 ✅；点外部正常关闭 ✅；解除拦截恢复打开 ✅；再关闭 ✅。`_probe_r37_idle` 空闲会话对照四采样全存活 ✅。闸门新增 `[弹层·R37]` 三条行为断言（拦截下存活出提示 / 点外部正常关闭 / 解除后恢复打开）+ 源锚点，回潮即红。

- **教训**：①「弹层闪退」先分「App 退」还是「元素消失」——无崩溃日志 + App 存活 = Web 层秒拆；②关闭回调钩子零命中 ≠ 没有关闭，reducer 直改状态的路径不经过回调，要沿 fiber 钩 store.set；③ **open:true 发生在 React 挂载之前**（状态变更先于渲染）——挂载时才装的包装器必然错过本层 open:true，openedAt 必须用挂载时刻兜底、generation 同代校验只在「见过 open:true」后生效（否则 metaGen=undefined 一票否决永不生效）；④ RPC 传输层可能走页面包装器够不到的通道（worker/iframe），页面层 fetch/XHR 拦截方案先验证通道再动手，验证手段用 Playwright 路由级拦截（网络层，worker 也逃不掉）；⑤ 弹层骨架自带 chrome 按钮/骨架文本（实测 33ms 即有 1 button + 3 字符），任何「内容空判定」都会被骨架误判——时机判据是唯一可靠信号。



### R38 抽屉按钮出屏三犯：补位函数动画期误伤面板内部按钮（v1.0.136(105) 根治，2026-10-24）



- **症状**（老总 2026-10-24 装机 104 后报障）：左缘手势已好，但「打开右侧抽屉，关闭后右侧抽屉按钮超出屏幕范围，还是没有解决」——R35b 二犯后第三犯。

- **根因**（探针 `_probe_r37_recon` 现行抓获）：R35b 增量补位有两条毒路。①**选择器第三项 `[data-sidebar-right-toggle]` 不限定 header**，`querySelector` 按文档序取先者——面板开合动画中途抓到「面板内部的开关按钮」当成出屏元素，在现有位移上累减溢出量，实测写出 **`translateX(-448px)`**，动画结束后「无溢出一律不碰」的幂等守卫让巨量负位移**永久滞留**（面板收起钮落到 x=-56 飞出左屏，中途态被 `_r37_b_full.log` 拍获：独立 toggle rect=[1274,51]）；②React 重挂载/布局中途测量，把动画中间态当稳态补偿。v1.0.122 全局收集器有 120px 上限排除嫌疑，-448px 唯一来源即 syncDrawerGeometry。

- **修法**（五铁律全重写）：①只认 `header button[aria-label="打开/收起右侧边栏"]`，面板内部按钮一律不碰；②补偿量永远从「基准位」（视觉位 − 现有位移）重算，DSH 自写位移并入基准考量，不再在现有位移上累减——动画漂移不被误补偿、陈旧补偿天然自愈；③稳态门：几何与上一拍全等（`__dshStableKey`）才动手，动画/重挂载中途一律旁观；④48px 幅值上限（32px 按钮永远不需要更大补偿）；⑤面板内部按钮残留的旧毒位移（|tx|>64）就地清除自愈——104 真机已中毒的按钮装上新版即恢复。

- **验证**：`_probe_r37_recon` 复跑终态按钮在屏内（rect=[396,47,32,32]）✅。闸门新增 `[抽屉·R38]` 行为断言（-448px 中毒态必须被基准位重算拉回屏内 vw-2）+ 五铁律源锚点（header 限定 + 旧选择器第三项禁入 + baseRight 重算 + __dshStableKey + Math.min(over,48) + __staleSels 自愈），回潮即红；`[抽屉·R35b]` 行为断言同步改 header 限定（旧断言选择器带第三项，一直在面板内按钮上自嗨，假绿）。

- **教训**：①`querySelector('A, B, C')` 按文档序不按选择器序——多选择器取元素时必须让所有候选**语义同域**（都限 header），否则哈希属性候选会抢走真身；②「无溢出不碰」式幂等守卫治不了「自己写错的巨量值」——补偿类逻辑必须有幅值上限 + 稳态门 + 基准位重算三件套，动画期测量一律不采信；③修「按钮出屏」连犯三次的根子是每次只堵当轮症状——R38 一次性重写并把五铁律钉进闸门源锚点。



### R39 抽屉按钮出屏四犯 + 文件工作区下移三犯：DSH 毒写三路径全数击穿旧守卫（v1.0.137(106) 根治，2026-10-25）



- **症状**（老总 1.0.136(105) 真机验收）：「+号弹层闪退」修复了；但「打开右侧抽屉到文件工作区，按钮还是下移。返回后右侧抽屉按钮还是超出屏幕范围。未解决」。

- **根因**（毒写 A/B 对拍 `_probe_r39_poison` 三模式沙箱实测，首次完整复现真机症状 + 老总真机截图对拍 `IMG_9153/9154`）：



  - **P2 整段覆写**：DSH 以 `setAttribute('style',…)` 整段写 html —— 把 `--dsh-sb-native`/`--dsh-topshift` 连带抹掉、只留自己的 `--dsh-statusbar:75px`。旧守卫 `nativeVal()` 仅有的两个来源（window 变量未下发 + `--dsh-sb-native` 被抹）双双失效时直接 bail，75 永久滞留；实测顶栏/右栏列垫/目录按钮/抽屉开关**全体精确 +16pt（=75−59）**——真机「按钮下移两个位置」实锤。



  - **P3 深层容器写**：DSH 把 75 写在工作区/面板根容器（真机有、沙箱无——env(safe-area)=0 时 DSH 不触发该路径，故历版沙箱全绿而真机翻车），旧守卫只盯 html/body 两层，子树全体 +16pt 完全不设防。



  - **救援两条腿残**：①48px 补偿上限——顶栏出现「1 个后台任务」胶囊等模块时 flex 横向溢出可超 48（老总图一：开关只露 2/3），旧上限把按钮留在屏外拉不回；②全等稳态门——胶囊文字周期变宽让按钮坐标每拍抖 1~2px，`__dshStableKey` 全等比较永不满足 → 救援**永不触发**。这是「真机出屏、沙箱正常」的环境差异根源。



- **修法**（守卫 v2 + 救援 v2，`DSHios/ViewController.swift`）：守卫 ①记忆冻结 `__dshSbMemory`（首次拿到原生值即冻结在 JS 侧，两来源全灭也认得）；②`fixLevel` 三变量全恢复（sb / sb-native / topshift 成组回写）；③观察范围扩到全子树（`fixDeep`：任何元素内联 `--dsh-statusbar` ≠ 原生值就地回写）。救援 ④上限 48→160、精确收敛 vw-2（基准位重算不累加，动画帧误读至多存活一拍）；⑤稳态门改模糊 ±2px（连续两拍，宽度仍全等——宽度变了就是换元素，必须重新观察）。

- **验证**：`_probe_r39_poison` 三模式毒写后 700ms 内全部恢复基线零位移（headerTop 39 / sb 59 / native 59 / ts 18 / colPad 47 / 目录按钮 top 63 全对齐）✅；`_probe_r39_rescue` 四场景——relative+left 55px 真实出屏拉回 right=428=vw-2（旧 48 上限会留 7px 屏外）✅、±2px 持续抖动下收敛 ✅、解除后补偿清零回 -2px 基态 ✅、面板内 -448px 旧毒自愈 ✅。闸门新增 `[抽屉·R39]` 三条行为断言（整段覆写三变量恢复零位移 / 深层毒写就地回写 / >48px 出屏拉回）+ 守卫 v2 源锚点（`__dshSbMemory`+`fixDeep`+subtree）；R38 源锚点同步换 v2 形态（模糊稳态门 + 160 上限）。

- **教训**：①「守卫只修一个变量」防不住「覆写抹掉全部变量」——成组变量（sb/sb-native/topshift）必须成组恢复；②守卫的记忆必须冻结在 JS 侧，CSS 侧任何值都可能被下一次写干掉；③稳态门用「全等」是把抖动环境误当动画环境——动画要挡的是大幅中途态（宽度变化/大幅位移），±2px 文字抖动必须在门内放行；④补偿上限要对着「真实布局能溢出多少」定（后台任务胶囊 ≈ 105px），不是对着「按钮自己多大」定。



### R40 多终端「占用」提示 + 电脑跑手机不同步：订阅断链无前台恢复路径（v1.0.137(106) 根治同步丢失，2026-10-25）



- **症状**（老总 2026-10-24 定性**重大故障**）：①电脑打开会话提示「当前会话已被占用（error.sessionInUse）」无法输入指令；②电脑端会话运行（转圈），手机端不转圈、不显示内容、不同步。

- **根因**（DSH Desktop 侧 node_modules 源码考古，证据全带文件行号）：



  - **占用提示**：后端 `session/writer-held`（`dsh-api-session-controller` 把 `SessionAlreadyOwnedError` 转 RemoteError；写句柄由 `dsh-agent-loop` 的 `persistence.open(id,"write")` 打开并持有到 Agent 存活期结束）。锁**刻意无过期**（`dsh-session-persistence-jsonl` lease 注释 "deliberately no expiry"；Windows 为命名内核信号量，持有进程退出内核才放）。**官方无任何 takeover/抢占 RPC**（全包 grep 零命中），UI 三处（会话输入/模型选择两包）全部只弹 toast 即止。



  - **同步丢失**：订阅走 `/api/remote.mux` WebSocket（RPC + 事件流复用同一 mux）；前端 `ConnectionController` 的退避重连全靠 setTimeout 驱动，唯一的外部重连开关是 `window "online"` 事件（`watchBrowserNetwork` 只挂 online/offline 两个监听，**零 visibilitychange 处理**）。WKWebView 后台挂起 JS → 回前台只能等最后一个退避 timer 自然到期（最长 10s），若正停在「等待网络恢复」分支则**永远卡死**——手机停在旧订阅上静止，就是「电脑转圈、手机不动」。



- **修法**（iOS 壳侧，零碰官方宿主 `C:\Program Files\DSH Desktop`）：`appDidBecomeActive` 注入调 `__dshForegroundResync()`——合成 `online` 事件**正中官方重连开关**（`setNetworkAvailable(true)` → attempt=0、abort 当代连接、立即重连），3s 后仍 visible 再补发一次；隐藏 <5s 的秒切自动跳过（连接多半还活着，不打扰）。长后台（>90s，Swift 侧计时）`__dshLongBgResync()`：补发 online 后 1.5s `location.reload()` 冷恢复（官方语义：刷新/重连只从持久事件重建会话，不丢数据）。

- **「占用提示」定性（重要）**：写句柄锁无过期是官方设计（保护运行中回合不被偷走）。**iOS 壳侧无法也不应绕过**；根治方向是 profile 层自有插件「空闲让出」（turn 结束 + 空闲 N 秒 → 主动 dispose Agent 释放写句柄 → 另一端下次 claim 即成功）——插件与桌面主进程同进程、可操作 Agent 生命周期。**列入后续版本单独做**：需独立测试环境（DSH_HOME 沙箱副本 + 双客户端对打），不能在老总正在用的 DSH 上热插未验证插件。本轮 R40 交付的是方向②根治：手机回前台订阅即时恢复、电脑跑的手机立刻能看到。

- **验证**：`__dshForegroundResync()` 双派发实测（online 事件计数=2，含 3s 补发）✅。闸门新增 `[多端·R40]` 行为断言（双派发 + 长后台冷恢复入口在）+ 源锚点（`setupForegroundResync`/`__dshForegroundResync`/`__dshLongBgResync`/dispatchEvent online）。

- **教训**：①跨端「不同步」先查传输层恢复路径（谁触发重连、后台挂起后谁负责踢醒），别先怀疑业务层；②官方已有恢复开关（online 事件）时**复用它**，零对抗、零新状态机，比自建重连协议稳；③「锁无过期」类设计要么让持有方让出（同进程插件）、要么换新会话（reuse→createMinted 官方降级路径），绕锁都是死路。



### R41 开始页/抽屉面板「抽屉按钮被挤出屏拉不回」五犯 + 面板顶栏下移 + 开合闪烁（v1.0.138(108) 根治，2026-10-25）



- **症状**（老总 1.0.137(105→106) 真机两张截图实证，16facbd3/0dfa19e7）：开始页（抽屉→工作区入口）顶栏最右抽屉按钮**被屏幕右缘截断**（x≈805+/828，只露一角），面板顶栏比会话页标题行低 ~22pt（下移）；「拉不回来」。

- **根因**（沙箱注入复现 + 老总截图逐像素对拍）：与状态栏变量、transform 中毒**均无关**——顶栏那条是 **DSH 标签条**（`_tabStrip_`，对话/轨迹/系统监控/开始 每个都是标签），功能钮簇（`_stripChrome_`：退出全屏+收起右侧边栏）排在标签后面；**标签一多整簇被推入 pane 的 `overflow-x:hidden` 裁剪区**（沙箱注入 4 标签即复现：簇 right 超屏 843px，物理不可滚动拉不回）。抽屉面板内还有同构的第二条标签条（`inPanel:true`），同样会挤。此路径页面级守卫（R35~R39）全部无覆盖——按钮根本没出 header，出的是标签条的裁剪区。

- **修法**（R41 簇级钳制 + R41b 同高对齐 + R41c 挂载即矫，全部收编进 `syncDrawerGeometry`）：① 每拍遍历**所有**顶带（top<140）内可见的 `_stripChrome_` 簇，凡自然右缘越出 `vw-4` 即整簇 `translateX` 拉回（**簇级单值重算**：每拍从基准位重算、绝不累加、≤1200 上限——R38 的 -448 类中毒在数学上不可复发；绝不逐按钮平移，否则三钮全部堆叠同一车位）；无溢出即撤销旧补偿。② CSS 同时给 `_stripChrome_` 挂 sticky+底色（pane 无浏览器认定滚动溢出时 sticky 惰性无害；pane 有真实溢出时 sticky 实测生效——两机制互补双保险）。③ R41b（老总拍板「要和会话页一样高度」）：标签条内容行（chrome 按钮行）比会话页内容行（header 顶+8）低超 3pt 即上拉齐平，绝对值单拍重算（不累加防振荡），拉力记 `data-dsh-strip-pull-n`；对齐目标取自会话页自身→同高传递安全（会话页不压状态栏则开始页必不压）；Δ<40 门槛保会话页标签行永不误伤。④ R41c（老总报「一闪一闪一会高一会低」）：childList 观察器在**渲染前微任务**里对新增面板/列/标签条节点立即跑全量矫正——React 重挂载首帧即正确，300ms 环只做兜底，闪烁根除。

- **验证**：标签条 min-width 强制 680px（屏 414）复现出屏：簇被推至 [607..675] 超屏 261px（=老总 137 真机形态）→ 修复版拉回 [336..410]=vw-4 ✅；高度对齐：会话页内容行 36pt = 开始页正常 36pt = 开始页强制压低 30px 后仍 36pt（`_r41_align_compare.png` 三格红线拼图核验）✅；修复前/后 A/B 对比图 `_r41_cmp_before/after_*.png` 已交老总过目。闸门新增 `[标签条·R41]` 行为断言（margin-left 800px 强推簇出屏 → 必须 1.3s 内拉回 vw-2 内、解除后复原）+ 源锚点（stripChrome 遍历 + data-dsh-strip-clamp + data-dsh-strip-pull-n + tabHostHeader + __dshMountGuard 挂载即矫）。

- **教训**：①「按钮出屏」第五犯才挖到真相：**同一排按钮不一定是同一个容器**——顶栏那条是标签条不是 header，页面级守卫修不到裁剪区里的元素；先问「这个按钮住在哪个容器、容器怎么裁剪」再谈位移；②overflow:hidden 的裁剪区元素**永远拉不回**，必须把元素移出裁剪路径（平移回可视区）；③「面板内按钮不碰」铁律要精确化——禁的是**动画期累减**式写入，簇级单值重算（基准位每拍重算+上限+无累加）数学上不可能复现 -448 类中毒，可安全用于面板内；④注入式复现（撑宽标签条）是对拍真机「元素数量差异」类故障的唯一沙箱手段；⑤补偿公式必须**绝对值单拍**，写成「旧值+残差」必振荡（R41b 第一版实锤，R38 同款教训）；⑥新逻辑块必须落进**周期函数体内**——落在顶层只跑一次，「验证通过」可能是别处代跑的假象（R41 第一版结构错位实锤）；⑦开/关类闪烁 = 挂载帧与纠正帧的时差，「挂载即矫（微任务）」是唯一根治法，300ms 环只能兜底。



### R42 冷启动慢：每次全量拉 5.7MB UI（v1.0.139(109) 根治·固化缓存提速，2026-10-25）



- **症状**（老总令「UI 固化提速」）：App 每次冷启动从网关全量加载 DSH 前端——实测 **62 请求 / 5.7MB**，其中 **4.8MB 是两个 `/plugins/??…&rev=` 插件 UI 聚合包**、432KB 核心 JS。老总方案探讨「UI 冻结进 App 包」——工程结论：**固化「缓存」而不是冻结「版本」**（DSH 前后端同版本耦合，冻结 UI = 每次 DSH 升级手机变砖等 App 发版；缓存 = 既秒开又自动跟新）。

- **修法（两层，老总划定边界：DSH 原生不动，只动 dsh-anywhere 插件 + App）**：



  - **网关插件层**（`C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-anywhere\lib\proxy.mjs`，已部署）：新增 `ANYWHERE_IMMUTABLE_CC='public, max-age=604800'` + 指纹判定 `isImmutableAssetUrl`（`[?&](rev|v)=指纹` 或哈希文件名），在三个出口（JS 改写 / 压缩 / 最终透传）把带指纹资源从 `no-cache, must-revalidate` 升级为 7 天强缓存；入口 HTML 保持 no-store；插件既有 ETag/304 协商保留（窗口过后照常协商）。取 7 天而非 1 年：插件自身会改写部分 JS（插画瘦身/lookbehind 兜底），改写逻辑升级后最坏 7 天自愈；DSH 换版即换 rev → 天然全量刷新。**备份**：`E:\desktop\所有skill\backup\dsh-anywhere.proxy.mjs.bak-cache-20261025`。**生效**：DSH Desktop 全量重启（⚠️ 计划任务对运行中实例是空操作，且残留实例会卡死新实例单例握手——必须 taskkill 全部实例后再拉计划任务）。



  - **App 侧 R42**（AppDelegate `PrewarmHelper.warmServiceConnection`）：进程拉起最早时机对服务源 HEAD 热身（ephemeral、4s 超时、不落缓存、失败静默）——唤醒 Funnel 隧道 + TLS 会话票据复用，WebView 首请求握手近零成本。



- **验证**（3083 直连实测；全链 Funnel→9060 port-manager→3083→3081，9060 段读码确认不剥 cache-control、其 `&_pcf=121a` 缓存击穿为常量版本号与强缓存天然兼容）：批量插件包/哈希资产响应头 `public, max-age=604800` ✅；热载三个聚合包（4.8MB）**全部 0KB 命中**、仅剩动态 API ~0.2MB ✅。⚠️ 假阴坑：reload 抢在首载响应落盘前会 miss（时序竞态，正常使用无此问题）；跨加载资源条目顺序会变，URL 对比必须排序后比。

- **教训**：①提速先实测「钱花在哪」——4.8MB 聚合包占 84%，先抓大头；②凡前后端同版本耦合的系统，**指纹 URL + 长新鲜期缓存**是唯一既快又自动跟版的解，冻结版本必死；③两套缓存机制（插件的 immutable 与 port-manager 的 _pcf 击穿）靠「常量版本号」天然兼容——主动击穿走 _pcf，被动跟随走 rev；④DSH Desktop 重启铁律：**先 taskkill 全部再拉计划任务**，残留实例卡死单例握手会让 3083 永不监听（本次实锤）。

- **🔴 回滚记录（2026-10-25 晚，最高优先级教训）**：补丁部署当晚老总真机**黑屏**（两张截图：深色空屏仅状态栏）。处置：proxy.mjs 已从备份回滚（`dsh-anywhere.proxy.mjs.bak-cache-20261025`）+ DSH 全量重启 + port-manager `_pcf` 121a→121b 全量击穿手机缓存（强制重开 App 即恢复）。**根因初判**：immutable 强缓存 × 网关 URL 改写（HTML 带 `_pcf=121a` 而 JS 动态 import 用原始 `?rev=` URL——同一文件两套 URL 两个独立缓存条目）× DSH 重启（插件热重载可能改内容）三者组合下，手机侧**版本混载**（部分资源旧缓存、部分新拉）→ 模块系统错配 → 黑屏。沙箱 3083 全程正常（无缓存遗留）证明是纯客户端缓存态问题。**铁律新增**：凡走 URL 改写的网关链路，禁止对同一资源存在「带改写参数/不带参数」两套可缓存 URL；缓存补丁重新上线前必须先复现「混载」场景并证明免疫。



### R43 右侧边栏按钮/整条顶栏「超出屏幕」六犯：R41 补丁自身成了遮挡源与幽灵按钮源（v1.0.140(110) 根治，2026-10-25）



- **症状**（老总 2026-10-25 20:41 真机两张截图，1290×2796 原图逐像素取证）：



  - 图一（开始页）：**整条顶栏只剩一条 5pt 残影**——罗盘图标/「开始」标签/右侧三个功能钮（分栏·退出全屏·收起右侧边栏）都只在 y=192~207px（=64~69pt）露出一条横切片，其余位置**纯白 255/255/255**（逐行取最小像素证明是硬裁切，不是淡化）；其中 x=1204~1244（401~415pt）那条正是**右侧边栏按钮**。



  - 图二（会话页）：顶栏正常，但右缘 x≥1230、y=1393~1444（465~481pt）有**一枚淡紫圆环按钮被右缘切掉**。



- **根因（沙箱复现，两条独立缺陷，都在 R41 补丁自己身上）**：



  - ① **幽灵按钮**：`syncDrawerGeometry` 的 R41 簇级钳制遍历**全页** `[class*="stripChrome"]`。抽屉收起时整个右侧面板停在 x≈vw+22（430 档实测 452），面板内簇自然右缘 ≈880 → 被判「越界 450」→ 整簇 `translateX(-450~-880px)` + `z-index:9` 拖进可视坐标（实测被拖到 [352..424]，正是真机 x=401 那条）。**屏外容器里的元素被拖进屏幕**，这就是「按钮超出屏幕/拉不回」的幽灵来源。



  - ② **遮挡源**：R41 给 `[class*="stripChrome_"]` 挂了 `background: var(--dsh-pagebg, rgb(21,21,23))` + `padding-left:6px` + 负向 box-shadow（本意「叠在标签上防穿透」）。该底色**不透明**，在开始页那条标签行（=整条顶栏）上会把其下内容整块盖住 —— 暗色下沙箱实测渲染成**纯黑块**，浅色下 `--dsh-pagebg` 解析为白即「顶栏整条消失只剩残影」。



  - ③ **帮凶**：R41b 的 `margin-top: -Npx` 上拉对**裁剪容器**内的行无保护（父容器 `overflow-x:hidden` 会把 overflow-y 也算成 auto），一旦拉过量就把整行推出父容器被硬裁成一条残影；旧上限 `Math.min(80, …)` 对「量错元素」的情形毫无防护。



- **修法（R43 四件套，全部落在 `syncDrawerGeometry` 周期函数体内）**：



  - ① **屏外容器零平移**：遍历时先做祖先链可见性判定 —— 任一祖先整块越过视口右缘（`rect.left >= innerWidth`）即判隐藏态，`continue` 并清掉该簇历史补偿；



  - ② **簇底色改 `transparent`**（sticky + right:4px + z-index 保留，可见可点不受影响），遮挡源归零；



  - ③ **顶栏活命自愈**：每拍复查所有带 `data-dsh-strip-clamp` / `data-dsh-strip-pull-n` 的元素，凡实测越出父容器边框（=会被 overflow 裁）立即撤回本补丁写入 —— **任何自家补丁都不允许把顶栏藏起来**；



  - ④ **拉力三重封顶**：单次 ≤24px（对齐是微调，要拉几十 px 必然量错元素）+ 父容器为裁剪容器时不得超过「行顶到父容器顶」的可用余量 + 算不出安全值就不动。



  - ⑤ **「打开后一闪一闪」根治（老总同日追问，主会话页）**：闪烁源就是**自家补丁的微调**——R39 救援在开合动画收尾后 1~2 拍才写一个 2~4px 位移，肉眼即一次跳变；而真机顶栏里「后台任务胶囊文字周期变宽 + 智能体团队计数跳动」又让模糊稳态门可能**永远不满足**，救援无限等待、按钮留在屏外。两条补丁：**6px 死区**（位移 <6px 一律不写，代价是按钮最多允许越界 4px，肉眼不可辨）+ **700ms 超时兜底**（连续 700ms 仍在屏外即无条件按基准位重算写一次）；并把 `header` 纳入 R41c 的**挂载即矫**选择器 —— 会话切换/抽屉开合引发 header 重挂时，救援在**首帧渲染前**落地，不再有「先渲染偏低一帧再纠正」的跳变。



- **验证**（沙箱 430×932 / dsf3 / sb=59 / 浅色，`_diag/_probe_r41_home.cjs`）：修复前收起态面板内簇被写 `translateX(-880px)`+`z-index:9`，开始页顶栏右上出现不透明块；修复后该簇内联样式**全空**（零平移），开始页顶栏「🧭开始 + 分栏 + 退出全屏 + 收起右侧边栏」四件**完整可见**（`_r41_drawer_430.png` 对拍），右缘越界元素 0，`tabHostHeader` 不再需要上拉（自然位 47 = 目标位 47）。闪烁量化（`_diag/_probe_r43_session.cjs` 每 40ms 采样）：静置期 1 个几何签名；点开后 1 个；点收后 **2 个签名**（`btn.left 398→396` + 多出 `translateX(-2px)`）—— 这 2px 迟写就是「一闪」的实证；6px 死区后不再写。闸门新增 `[顶栏·R43]` + `[抽屉·R43]` 两条行为断言（屏外簇零平移 / 可见簇零不透明底色 / 行不出父容器；2px 不写 + 40px 抖动下 700ms 兜底拉回 vw-2）+ 源锚点（`__visC` / `__heals` / `__cap` / `background: transparent` / `__dshOverSince` / `__diffN >= 6` / `__mtSel = 'header, `）。

- **教训**：①**「修复自己成为新故障源」是本项目第六次踩同一个坑** —— 补丁每次只盯症状不设「不许造成次生灾害」的不变量，所以必须给补丁本身加护栏（活命自愈）；②凡遍历全页选择器的补丁，**先判可见性再动手**，屏外容器（收起面板/隐藏列）的元素拥有完全真实的几何，会被误判成「越界」；③「防穿透」类不透明底色是危险操作 —— 它和被修元素同属一个 stacking context，一旦位置算错就是整块遮挡，能用透明/描边就不要用实底；④负 margin 上拉在裁剪容器里等于「把内容推出可见区」，必须对着父容器余量封顶。



### R44 开→关抽屉回会话页「抽屉按钮出屏约 1/3」七犯：DSH 滞留位移骗过基准位救援（v1.0.141(111) 根治，2026-10-25）



- **症状**（老总 23:19/23:23 两张真机顶栏对比图逐像素实证）：新进会话页按钮完整（右缘距屏 45px/3x=15pt）；点右侧抽屉按钮进「开始/文件」顶栏（仍闪一下）→ 再点回主会话，**同一按钮右半截被切**（图标深色列宽 33px vs 完整 42px，出屏约 1/3）。

- **根因**（沙箱连拍取证 `_probe_r44_cycle` / `_probe_r44_boss`，用老总同一条会话复现）：关抽屉后 DSH 在 `headerCorner` 上补写**自己的** `translateX(-8px)` 且长期滞留不撤 → 按钮**视觉**右缘被顶到 vw（贴死屏缘，svg 描边被容器裁掉右角）。而 R38 铁律②的救援按「基准位=视觉位−现有位移」重算，认为自然位合法（over≤0）→ **永不介入**。铁律②防住了「动画期误补偿」，防不住「动画早已结束、DSH 位移长期滞留」——这是它的盲区。

- **修法（R44 视觉位救援，收编进 `syncDrawerGeometry` 开关按钮段）**：仅在**抽屉关闭态**（rightbarCol / `[data-sidebar-right-open]` 实测仍在视口右外）且**视觉越界 >4px 连续 ≥1200ms**（开合动画 ~300ms，持续滞留必非动画帧）才出手：把总位移整体重算（含 DSH 那份）`transform = curN − visOver` 拉回 vw-2，单值不累加、幂等、回屏即清零计时。动画期与抽屉开启态双重闸住，R38 铁律①②④全部保留不破。

- **验证**：boss 会话（「同步DSH iOS打包更新」，顶栏=标题+后台任务胶囊+团队+按钮，与真机同构）沙箱实测：修复后基线 `right=428=vw-2、tf=translateX(-10px)`（救援接管后稳定值），全程无贴边帧；普通会话页开合循环 right 恒 428。闸门 `[抽屉·R44]` 行为断言（给 headerCorner 注入 +12px 滞留位移 → 按钮视觉右缘必须 2.5s 内回 vw-2 内，撤除后不过拉 vw-14）+ 源锚点（`__dshVisSince`/`__visOver`/`__wantTotal`/`__drawerClosed`）。

- **教训**：①**基准位救援必须配视觉位兜底**——「自然位合法」不等于「视觉位合法」，第三方（DSH）滞留位移会把合法自然位推成非法视觉位；②沙箱复现要用**真机同一条数据**（标题长度/胶囊数量决定顶栏拥挤度），老总这条会话正是「1 个后台任务」长标题形态，普通会话根本复现不出；③「闪烁」与「出屏」可能是同一写入方的两个相位（DSH 补写 -8px 那一帧=闪，滞留不撤=出屏）。



### R45 抽屉按钮出屏八犯 → 代码重构：唯一守卫「自然位清零模型」（v1.0.142(112) 根治，2026-10-26）



- **症状**（老总 1.0.141 真机复验：开→关抽屉回会话页，按钮仍出屏约 1/3；指令「认真看看这个按钮逻辑，代码重构」）：R44 视觉救援在真机没兜住。

- **根因（审计结论）**：这个按钮身上压着 **R35b/R38/R39/R43⑤/R44 五层救援补丁**，每层各有一套门限（增量补偿/基准位/模糊稳态门/6px 死区/700ms/1200ms 计时器/态豁免/位移上限），互相踩位、互相遮蔽——**每一个门限都是一个漏网口**，补丁摞补丁的救援在真机上永远防不住下一个相位组合。八犯的直接机制：R44 出手后 DSH 撤掉它自己的 headerCorner 滞留位移，我方补偿没跟着撤 → 按钮被自家补偿过拉左移（沙箱复现：撤除注入后 tf 滞留 -42px）。

- **重构（唯一守卫，`syncDrawerGeometry` 开关按钮段整段替换，五层补丁全删）**：



  - **不变量**：按钮**视觉**完整可见——right ≤ vw−2 且 left ≥ 0（自然位实测恰贴边=DSH 原生设计，图标内缩 4px 描边不裁）。



  - **自然位清零模型**：natural = 视觉位 − 自身全部位移。natural 健康 → **目标位移=0，撤销一切 transform**（含 -448 类旧毒与 DSH 滞留位移——自然位本来就在屏内，清零才是回位；「钉到近边」正是前几版过拉的根源）；natural 右溢 → 目标 = (vw−2) − naturalRight；左溢 → 目标 = −naturalLeft。目标≠当前位移且差量**连续两拍（±2px）稳定** → 整体写入目标值（绝不累加）。



  - 祖先（headerCorner）被 DSH 写的滞留位移计入 natural 一起解，我方用自身 transform 补差——它何时撤、撤多少都不影响收敛。两拍稳定门挡掉开合动画（~300ms 视觉位剧变）误伤。**无死区、无计时器、无态豁免、无位移上限。**



- **验证**（沙箱 430×932，`_probe_r44_boss` 真机同构会话 + 闸门 `[抽屉·R45]`）：基线 right=428=vw-2；注入 headerCorner +30px 滞留 → 1.5s 内拉回 428（tf=-40px 含 DSH 自身 -8px 一起解）；撤除注入 → 收敛回最小补偿 -2px，**不过拉、无残留**；-448px 旧毒 → 清零回自然位 428 ✅。R35b/R38/R39 行为断言全部按新语义改造通过；源锚点新增「旧门限字样不许回潮」负断言（`__dshOverSince`/`__dshVisSince`/`__diffN >= 6` 出现即红）。

- **教训**：①**同一对象上的救援补丁超过两层就必须重构**——五层救援互相遮蔽，任何一层的门限都是别人的漏网口，「再补一层」是死路；②救援的终态必须**可撤销**：出手时写多少、环境恢复后就要撤多少，把补偿当永久资产必然过拉；③「清零回自然位」优于「钉到限值」——自然位是 DSH 原生设计意图，救援只负责把非法自然位拉回合法，不负责重新摆位；④闸门断言要测**行为不变量**（视觉位∈健康带），不测实现细节（谁写的位移、写了几次）。



### R46 文案规范：更新说明/关于最大化精简 + 序号对齐 + 靠左 + 纳入打包前校验（v1.0.142(112)，2026-10-26）



- **要求**（老总令：「前面版本要求了，更新说明和关于要尽量最大化精简，不要长篇大论。排序1-2-3-4-5-6等等，序号对齐。很多地方，页面的说明文案都要更新，靠左对齐，这个要纳入打包前校验」）：该要求在 v1.0.131(97) 提过（当时只做了弹窗左对齐 `alignAlertMessageLeft`），设置页更新日志卡越写越长（18 大条 × 每条 4~8 个长 bullet、序号 🥇2 重复出现四次、徽章写死 v1.0.139、关于页本版要点停在 v1.0.134）——**要求没落成机械校验就会回潮**，本次一并根治。

- **修法**：① 设置页「更新说明」整卡重写为 **18 条一行式**（`N. 结果一句话 (版本区间)`，每条 ≤40 字，只写结果不写过程；徽章版本改**动态取 `Version.marketing`** 永不陈旧；标题/正文显式 `textAlignment = .left`）；② 关于页「本版要点」同步精简 ≤3 条；③ 更新弹窗沿用 `alignAlertMessageLeft`（左对齐）+ latest.json changelog 改为短句序号式；④ **闸门新增 `[文案·R46]` 机械校验**：直接解析 Swift 源——logContent 序号必须 1..N 严格递增不重复、每条 ≤40 字、badge 必须动态、标题/正文必须显式左对齐、关于页要点 ≤3 条且序号式——任何一条不合规 = 红条禁打包。

- **教训**：①**口头/记忆里的排版要求必须落成闸门断言**，否则两个版本内必回潮（本次是同一要求二次返工）；②写死在 UI 里的版本号（徽章/本版要点）是陈旧文案的最大来源，一律改读 `Version.marketing` 动态拼接；③长更新日志对玩家无价值——过程细节归 REGRESSION.md（仓库），App 内只留一行式结果。



### R47 九犯「13 个后台任务会话默认出屏」：JS 守卫在真机会整体死亡，防出屏必须有 CSS 兜底（v1.0.143(113) 根治，2026-10-26）



- **症状**（老总 12:20 真机：1.0.142 装后「打开主会话，右侧抽屉按钮默认就超出屏幕」；该会话顶栏是「**13 个后台任务**」超长胶囊，与既往复现用的「1 个后台任务」拥挤度完全不同）。

- **根因（CSS-only 探针实锤 `_probe_r47_cssonly`）**：只注入 CSS、不跑 JS shim（= 真机 JS 通道死亡环境，R42 已实锤过真机存在这种环境）进该会话 → 按钮 right=434 > vw=430 默认出屏。**R35~R45 十版把防出屏全写在 JS 守卫里，JS 一死全部救不了**——这是历次「沙箱绿真机错」反复复发的总根源之一。次因：R45 守卫还留着「两拍稳定门」，真机胶囊文字随流式每拍变宽 → 越界量逐拍抖动 → 门永不满足（R39 同款坑，重构时没删干净）。

- **修法（两层）**：① **CSS 兜底**：`headerCorner` 整簇 `position:absolute; right:2px` 钉在标题行右缘（脱离 flex 流，顶行溢出多少与它无关；crumbs 本有 right:96 预留不被压）——JS 死也绝不出屏；② **两拍门删除**：守卫每拍从当前视觉位直接解目标值并写入（幂等：到位后 Δ=0 零写入；动画帧误读至多存活一拍即被下拍覆盖）。

- **验证**：CSS-only 探针修复后 right=428 ≤ vw-2 ✅；胶囊 ±6px 高频抖动 3 秒全程 right 恒 428 ✅；全量闸门 112 绿/0 红（2 项 DSH 前端死循环连坐无法校验）✅；源锚点新增 `[顶栏·R47]`（absolute 兜底三特征）+ `[抽屉·R45/47]` 负锚点（`__dshGuardX` 计时器回潮即红）。

- **教训**：①**真机存在 JS 几何 shim 整体死亡的环境（R42 实锤），任何布局不变量必须有纯 CSS 兜底**——JS 守卫只能做微调与补偿，「绝不出屏」这种底线必须由 CSS 钉死；②「两拍稳定门」在内容持续变宽的真机顶栏里永不满足——R39 教训重演，幂等直写（每拍从视觉位重算）才是正解，动画误读存活不过一拍；③复现必须用真机同一条数据（13 个后台任务的拥挤度是这次的关键变量，1 个任务永远复现不出）。



### R48 iOS 16.3 static 块语法断代与向下无缝自适应支持战略（2026-10-28 闭环，老总定版战略）



- **症状**：老总 2026-10-28 截图报障——iOS 16.6.1 打开完全正常，但在 iOS 16.3（巨魔冻结基准机）上打开直接白屏，屏幕拦截报错：`JS 错误: SyntaxError: Unexpected token '{' @ ...:3083/assets/index-BXV-oxvX.js:9`。

- **真因（双层断代）**：



  1. DSH NEXT 官方前端入口包（`index-BXV-oxvX.js:9`）在类体中直接使用了 ES2022 的 `static { ... }`（类静态初始化块）语法；



  2. Safari / WebKit 引擎在 **iOS 16.4** 才加入对 `static { ... }` 的支持。iOS 16.3 的 JavaScriptCore 在词法解析期读到 `static` 后的 `{` 直接抛出 `SyntaxError`，导致入口脚本整包解析中断，React 未启动，`#root` 一片空白；



  3. 次因：DSH 官方静态资源设置了长缓存，手机端曾把未改写的旧 JS 锁死在本地，服务端改动后手机未自动穿透。



- **战略抉择（老总 2026-10-28 亲自定版）**：



  - **绝不选“强加版本安装限制、强制升级”**：巨魔/企业签用户重签重装成本极高，模态阻断弹窗极度打扰且伤害体验；



  - **坚定选择“服务端/代理层无缝识别旧版本，全链路向下自适应支持”**：把复杂度收拢在底层，把无感极简留给玩家。



- **修法与架构落地**：



  1. 电脑端 `dsh-anywhere`（`proxy.mjs`）与外网网关（`port-manager/server.cjs`）增加通用 AST 级 `patchStaticBlocks` 改写器，自动将 `static { ... }` 降级为等价静态属性初始化器 `static _sb_<N> = (() => { ... })();`；改写上限放宽至 2048；



  2. 缓存击穿：升级 ETag 前缀版本（`pcf2-`），瞬间击穿手机端 WebKit 本地强缓存；



  3. App 侧：白屏报错界面「重试」机制升级为 `clearWebCacheAndReload()`，一键清空脏缓存重新加载；



  4. 升级提醒规范：取消硬阻断，仅在关于/设置页做非侵入式版本提示，玩家自愿随时一键更新，不打断正常对话与工作。



- **验证**：WebKit 模拟 iOS 16.3 无 `static {` 语法环境下实测：入口包 static 块 0 残留，页面渲染 `#root` 正常出字，0 报错秒开通过！老总真机现场实测确认正常进入主界面！



### R49 左侧屏幕滑动手势时会话同步上下被滑动（影响观看，2026-10-28 闭环）



- **症状**（老总 2026-10-28 报障）：「有时候左侧屏幕滑动手势，会话会同步上下被滑动，影响观看。」

- **真因（底层手势与 WebKit 默认事件脱节）**：



  1. `setupDshEdgeGestures` 旧代码只监听了 `touchstart` 和 `touchend`，完全缺少 `touchmove` 事件捕获与方向判定；



  2. 手指在大屏手机左侧划弧线滑动时，必然带有微小的垂直 Y 轴偏移（5~15px）。WebKit 默认将这些触点位移无条件派发给底层的会话滚动容器（`[class*="scrollBody"]` / `uPhUma_scrollBody`），导致底层正在阅读的消息列表随着手指滑动上下颠簸位移；



  3. 若手势最终未满足触发门槛，用户就会看到“目录没开出来，会话内容却被滑得上下乱跑”。



- **修法（高性能方向智能锁 + 垂直滚动硬切断）**：



  1. 在 `setupDshEdgeGestures` 增加 `touchmove`（`passive: false`）监听；



  2. 在手指移动 6px 门限内完成意图判决：



     - 若从左缘发起（`sx <= 32`）且 `adx >= ady`，立刻锁定为 `dirLock = 'horizontal'`；



     - 锁定为横向手势期间，在后续每次 `touchmove` 中立即调用 `e.preventDefault()` 与 `e.stopPropagation()`，彻底切断 WebKit 的垂直默认滚动行为！底层的会话容器纹丝不动；



     - 若 `ady > adx * 1.4`，锁定为 `dirLock = 'vertical'`，完全放行，保证用户正常上下阅读聊天记录时 120Hz 丝滑流畅。



- **验证**：Playwright WebKit 模拟斜向划动（横向+50，纵向+20）实测：第 8px 起 `dirLock` 锁定为 `horizontal`，纵向滚动被 100% 阻断，会话 scrollTop 为 0 零晃动；纯纵向滑动实测完全放行零拦截；回归闸门 69 绿 / 0 红全量通过，凭证写入！



### R50 抽屉切换期状态栏三变量深层毒写 → 面板首帧偏低再上跳（v2.1.7(8)，2026-10-31 前会话交付，本轮收编）



- **症状**（老总 10-31 08:26 截图 + 09:49 报障）：「右侧抽屉打开，按钮位置都跑到天上去了」「整个顶栏整体上移，超出屏幕范围」——抽屉/工作区顶栏压进状态栏、与灵动岛相撞。

- **根因**：DSH 换版后把 `--dsh-sb-native` / `--dsh-topshift` 连同 `--dsh-statusbar` 一起毒写到**深层容器**（抽屉切换正是高发时机），旧 `fixDeep` 只回写 `--dsh-statusbar` 一个变量 → panel 兜底链读容器内联错值 → 首帧偏低 → 守卫恢复后整体上跳。

- **修法**（前会话 2026-10-31 落在 ViewController.swift，本轮随 R51 一起打包）：①`fixDeep` 按需回写三变量（元素没写的绝不补写，防改变布局）；②状态栏值守卫 MutationObserver 的 attributeFilter 扩入 `data-sidebar-right-open` / `data-sidebar-right-panel`（抽屉切换时机先于渲染回写，肉眼零闪）；③抽屉全屏 CSS 补 `[data-sidebar-right-open]` 锚（DSH 改版后载体换属性，旧哈希类失效）。

- **校验**：闸门 `[抽屉·R35b]/[抽屉·R39]` 源锚点已按新形态改造（attributeFilter 容忍追加、style 打头不变量保留）。



### R51 右抽屉滑出的页面整体左移出屏（十犯）：R06 通用出血钳制 × 抽屉开合动画竞态（v2.1.7(8) 根治，2026-10-31）



- **症状**（老总 13:25 报障，无截图）：「右侧抽屉滑出来的界面还会出现左右偏移，啥情况。页面太靠左边了都出了屏幕」。

- **根因（沙箱真身 shim 压测复现 `_probe_r51_stress.cjs` 开#8 实锤）**：抽屉全屏化 CSS（`transition: transform .24s; translateX(105%)→none`）开合动画的**中途帧**天然满足 R06 通用出血钳制全部六条安全线（left 在屏内 / 宽=vw 不大于 / 纯位移矩阵 / ov≤120）→ 守卫往抽屉**页面级容器**（`_paneBody_`/tabHost/guide）写入 `translateX(-59.522451px) !important`（小数值=动画中途量测铁证，当时 `__dshBleedN=10`）；动画结束后 inline important 压过 CSS `transform:none !important` → 页面永久左移；下一轮又因安全线①「left<0 不管」被当正常离屏**永不自愈**。是竞态（守卫 1.5s 一轮 vs 动画 240ms），所以「还会出现」= 时有时无；每轮开合都可能再中招累加。

- **排除项**：抽屉 col/panel 本体的 inline 毒写会被 React 重渲染清掉（`_probe_r51_who.cjs` 抓不到写入者、注毒自愈），真凶只在**内部页面容器**。

- **修法（R51 四件套，全在 `fixOverlayOverflow` 出血钳制块内）**：



  1. **抽屉子树豁免**：`closest('[class*="rightbarCol"],[data-sidebar-right-open],.dMHGga_panel,[data-sidebar-right-panel]')` 命中一律不钳 —— 抽屉是自管全屏层，内部永不需要出血校正；



  2. **动画期旁观**：`el.getAnimations()` 命中 transform 过渡/关键帧的元素本轮跳过（静止元素返回空，零误伤）；



  3. **标记可撤销**：写补偿必挂 `data-dsh-bleed` 标记；每拍复查，自然位不再越界或元素进了抽屉 → 撤补偿摘标记（R45 血训「救援终态必须可撤销」）；



  4. **旧毒自愈**：抽屉子树内「宽≥0.9vw + inline translateX + 与视口相交」的组合只可能是本守卫历史误写（沙箱取证 DSH 停泊非活动 pane 不用 inline transform，`tfs=[]`），一律清除 —— **老总设备上已中毒的 build 7 装新包即自动恢复，无需清缓存**。



- **验证**：①压测 A/B：旧 bundle 8 轮开合第 8 轮必现 paneBody -59.52px 中毒，新 bundle 8 轮全零、面板恒 [0,430]；②闸门新增 `[抽屉·R51]` 行为断言（开/关两态注毒 translateX(-59.5px) → 3 秒内必须被清零）+ 四件套源锚点；③全量闸门 122 绿 / 0 红，凭证 src=`52ddb81d46e7`。

- **教训**：①**「通用钳制」类补丁对 CSS transition 动画天然失明**——动画中途帧什么几何都长得「合理」，六条安全线全防不住时间维度的误判；凡带 transform transition 的容器必须整树豁免或 getAnimations 旁观；②守卫写过的补偿必须**可撤销**（R45 第②条教训的通用化：不只救援补丁，钳制补丁同样要能随环境恢复）；③复现竞态靠**多轮压测**（8 轮开合才中 1 次），单次开合的探针永远「沙箱全绿」。



### R52 会话框「回退按钮」哪里来的：dsh-purge 插件占用黑名单 slot（插件侧迁移，2026-10-31）



- **症状**（老总 12:11 问）：「会话框这个回退按钮哪里来的，有啥作用，先告诉我。」

- **溯源（`_probe_r51_drawer.cjs` 枚举 composer 全按钮实锤）**：`[110,531,58,28] '回退' class=dshp-rewind` —— `dshp-` 前缀 = **dsh-purge 插件**（第三方，YuJunZhiXue/dsh-purge v1.1.83）的 rewind 功能：撤回上一轮/上一步对话、新会话接上下文、那句话回到输入框。它注册在 **`conversation.input.right`（插件布局规范黑名单 slot）**，插在原生「完全权限」与「模型选择器」中间占用会话框工具行——正是 AGENTS.md 铁律 5 / PLUGIN_LAYOUT_RULES F1 违规。

- **修法（插件侧 v1.1.83 → v1.2.0，两端同步）**：



  1. slot 迁 `conversation.composer.dock`（白名单 P2：卡片下方 dock 行，自带 flex-wrap 换行余量）；



  2. **宽屏（≥1024）且 `[data-conversation-tabs]` 存在时 Portal 进 tab 行**（老总钦定 P1 落点，与积分/优化胶囊同区）；**窄屏绝不进 tab 行** —— 实测 430 档 tab 行已被积分+优化占满，再进必触发「换行下移」违规（P1 明文禁止）；



  3. 菜单方向自适应：上半屏向下展开、下半屏向上展开（原实现固定向上，tab 行会把菜单顶出屏）；



  4. 无会话空态 composer.dock 不声明 → 按钮不渲染（本就依赖会话，可接受）。



- **验证**（`_probe_r51_final.cjs` / `_probe_r51_wide.cjs`）：430 窄屏回退在 dock 行 [314,896,46,28]、菜单向上、composer 卡片内零插件、模型选择器恢复全宽 171px；1440 宽屏 tab 行 [308,50,616,28] 单行顺序 对话→回退→轨迹→系统监控→purge→优化→积分、零重叠、菜单向下；docSW==vw。闸门新增 `[会话框] dshp-rewind 不许回卡片` 断言 + `PLUGIN_RE` 补 `dshp-` 前缀。

- **部署**：上游仓无推送权限（pull only），补丁落本地部署版 + `dsh-plugin-patches/dsh-purge-1.2.0-rewind-migration/`（PATCH-NOTES.md 全记录）；按 R21 铁律重启 DSH Desktop（全杀+计划任务）后实测。

- **教训**：①「会话框里冒出来的陌生按钮」先按 class 前缀查插件归属（dshp-/dcc-/dsh-po-/cm- 四族已建档）；②P1 tab 行**不是无底洞**——4 个插件胶囊挤 430 档必换行，迁移落点必须先量「这个宽度的 tab 行还剩多少余量」，窄屏一律落 P2 dock；③插件槽位变更后**必须重启 DSH Desktop** 才生效（R21 铁律第 N 次验证）。



### R53 抽屉打开顶栏偶尔下移跳一下（间歇）：新节点出生带毒逃过属性观察（v2.1.8(9) 根治，2026-11-01）



- **症状**（老总 2.1.7(8) 真机验收）：「打开后页面顶栏还是会稍微下移跳动一下。偶尔有，重复打开几次就没这个情况。」——R50 修掉了「每次必现」的深层毒写，留下「偶尔一下」的尾巴。

- **根因**：状态栏值守卫（R39/R50）的 MutationObserver **只盯 attributes** —— DSH 在抽屉切换时**新建**的容器若出生就带毒 inline（75px），不会触发属性变化，要等 300ms 兜底轮才被 fixDeep 清掉 → 首帧偏低 21px 再跳回 = 肉眼「偶尔一下」。

- **修法**：守卫补 `childList: true` + `fixDeepTree(root)` —— 新增节点在**渲染前微任务**里整树预检（TreeWalker 只扫 style 属性真带 `--dsh-` 的元素，单根上限 400、单批 24 根，流式小文本节点零开销），首帧即正确值。

- **验证**：闸门新增 `[抽屉·R53]` 行为断言（出生带毒节点 1.5s 内三变量必须回写 59px）+ `[抽屉·R39/53]` 源锚点更新（childList + fixDeepTree 在位）。

- **教训**：**「属性观察」防不住「出生即毒」**——MutationObserver 的 attributes 只看变化不看初始值；凡是「新节点可能自带毒 inline」的场景必须配 childList + 挂载时预检（与 R41c 挂载即矫同一哲学）。

- **🔴 2.1.9 终诊（老总复验「还是微微下移」）**：2.1.8 的 R53 修的是状态栏变量毒写，真凶另有其人——**抽屉顶条的迟到内联 padding**。高频采样实锤（_probe_r57_sample）：开抽屉 5ms 顶条在 60（DSH 自身布局），196ms 掉到 79（=我们的 nh+20 呼吸位），Δ19px；真机 DSH 初始位 ≈76（其 --dsh-statusbar=75 基准）→ 终态 79 =「微微 3~4px 下移」，间歇（重挂载路径才中）。机理：syncPanelNav 观察器只盯属性，DSH 走「重挂载新列」路径时属性早已在新节点上、无属性变化 → 内联 padding 等 300ms 环才补。修法：观察器补 childList，抽屉列挂载当拍（微任务渲染前）跑 syncDrawerGeometry。验证：修复后 t+60ms 顶条即 79 终值、1.5s 纹丝不动（_probe_r57_who2）。



### R54 收起键盘点「发送」会弹出键盘（v2.1.8(9) 根治，2026-11-01）



- **症状**（老总 2.1.7(8) 真机）：「发送按钮为啥还要弹出键盘？」——键盘收起态（OCR/语音回填后、或收起键盘补发）直接点发送，DSH 官方发完把输入框重新 focus（桌面端习惯），真机键盘立刻弹出盖住刚发出的回复。

- **修法**：`setupSendBlurGuard` —— pointerdown 捕获阶段记下「点发送那一刻键盘开没开」（activeElement 是否输入框）；若原本收起，其后 400ms 内任何输入框 `focusin` 都**同步 blur**（键盘根本不弹）；原本开着（连续打字流）零干预。锚点只用语义 `aria-label="发送消息"`。

- **验证**：闸门新增 `[发送·R54]` 源锚点（抑制器在位）；键盘行为属真机域，靠老总真机验收。

- **教训**：桌面习惯（发完 refocus）在手机端=弹键盘，行为适配要在**时机**上做（focusin 同步 blur），晚了 80ms 键盘动画已经开始。

- **🔴 2.1.9 加固（老总复验「还是点发送会弹出键盘」）**：400ms 窗口真机没兜住（官方聚焦时机可能更晚/二次聚焦）——窗口 400→1200ms + 点击后 120/400/900ms 三次主动 blur 兜底 + 命中面放宽（aria-label*发送 / _primary / trailing 末钮）。闸门锚点同步更新。

- **🔴 v2.2.5 补丁（R76）**：抑制窗加「用户手势一票否决」——窗内 pointerdown 命中输入框立即 disarm + `activeBlur` 补 `suppressUntil` 前置检查；修复「排队后点会话框（R72 流程）在窗内被误杀：弹不出 / 弹了秒收」。



### R55 小鲸鱼悬浮球「咋成了固定」→ 自由拖放任意位置（v2.1.8(9) 根治，2026-11-01）



- **症状**（老总 2.1.7(8) 真机）：「悬浮按钮小肥鱼不是任意位置可以滑动出来吗，咋成了固定？」——旧实现 X 被 trailing 约束钉死在右缘，只能沿边横移半截，永远回弹右缘。

- **修法（原生层）**：中心点双约束（centerX/centerY 相对 view）替代 trailing 钉死——①按钮上拖动 X/Y 双向跟手、松手停在原地；②位置跨启动记忆（UserDefaults，恢复时按当次屏幕钳回安全区）；③旋转/安全区变化重钳（viewSafeAreaInsetsDidChange）；④自动隐藏改**原地淡出**（0.95→0.35，不再拖回右缘）；⑤右缘短滑仍在手指高度拉出、长滑（≥52pt）照旧开右抽屉。

- **验证**：原生层闸门测不到（已知边界），老总真机验收；拖到任意角落→杀 App 重开→位置保持。

- **教训**：悬浮球类 UI 的「吸附边缘」与「自由放置」是两种产品形态，混着做（能拖但永远弹回去）用户感知就是「坏了」。

- **🔴 2.1.9 回退（老总 2026-11-01 令「回退上个版本，2.1.8 被你改废了」）**：自由拖放在真机翻车三连——①长滑右缘时悬浮球被拖到屏幕中间不回弹；②抢占右缘出抽屉手势；③自动半隐藏观感丢失。本文件鲸鱼段**整段回退 v2.1.7 黄金基线**（trailing 钉右缘 + 两档滑出 + 3 秒自动收起），一行不动。教训：给「已验证多年」的手势系统动刀前，先想清新旧手势的优先级冲突；老总说回退就整段回退，不要恋战微调。



### R56 闸门「撬爆后零越界」红：dsh-purge 芯片钉死不可收缩 + 死代码块吞规则（v2.1.8(9) 根治，2026-11-01）



- **症状**：2.1.8 闸门 375 档 `[底排防挤爆] 撬爆后零越界 — dsh-purge +5`（顶排 hero 芯片出屏 5px）。

- **根因（两层）**：



  1. **插件层**：dsh-purge 把 hero 芯片硬编码 `min-width:max-content!important + overflow:visible!important + max-width:none` + 外包裹 `.dshp-hero-chip{flex:0 0 auto}` —— 整条链**不可收缩**（规范 3.1.1#7 违规），393/375 小档必然出屏；



  2. **App 层**：收缩三件套第一版写进了「插件条背景块」——该块 `apply()` **v1.0.131(91) 起已停用**（只拆旧注入），是死代码块，规则从未进页（诊断三连：minW 0px 生效=插件 1.2.1 给的、包裹 flex 0 0 auto、workspace 按钮 mw=auto 全是默认值才暴露）。



- **修法（两端）**：



  1. 插件 v1.2.1：全档允许收缩出省略号，≥1024 宽屏 media 恢复完整展示；App 侧兜底规则（特异性压过旧插件，保护未升级插件的其他玩家）；



  2. 收缩三件套迁入**主样式表（活）**并在死块留「勿在此加布局规则」警告；



  3. 顺手收编 dock 换行规则：R13 的 `flex-wrap:wrap` 锚在旧哈希 `.uWtHQG_dock`（漂移后命中 0），并进活着的 `[class*="composerStack"] [class*="dock"]:not([class*="sm-"])` 语义规则。



- **验证**：闸门 124 绿 / 0 红（含撬爆测试落点修正：`:scope > div > div` 旧探路落进模型选择器内部撬爆整卡，改撬 trailing 本体）。

- **教训**：①**往「看起来还在的 CSS 块」里加规则前，先确认它的 apply() 还活着**——v1.0.131 停用过的块是坟墓；②第三方插件「故意不可收缩」的 UI 是小屏出屏的高发源，App 兜底 + 插件源头两端都要改；③闸门红条详情要带足诊断信息（minW/rules/kids flex），一轮定位。



### R57 抽屉顶条「微微下移一下」终诊：重挂载路径逃过属性观察（v2.1.9(10) 根治，2026-11-01）



- **症状**（老总 2.1.8(9) 复验）：「右侧抽屉打开后顶栏还是微微下移。偶尔有。」——R53 的状态栏变量 childList 预检没打中，说明毒源不是状态栏变量。

- **终诊（高频采样 `_probe_r57_sample/_r57_who2` 实锤）**：开抽屉 5ms 顶条 top=60（DSH 自身布局基准），~196ms 掉到 79（= 我们 syncDrawerGeometry 写的 nh+20 内联 padding），Δ19px；真机 DSH 初始位 ≈76 → 终态 79 =「微微下移 3~4px」。间歇 = 只有 DSH 走「重挂载新列」路径时才中。

- **机理**：syncPanelNav 的 MutationObserver 只盯 `data-sidebar-right-open` 两属性——重挂载路径里属性早已挂在新节点上（无属性变化）→ 校正要等 300ms 环 → 首帧错值。

- **修法**：观察器补 `childList: true`，回调里识别「新增节点是/含 rightbarCol/sidebarCol」→ **当拍**（微任务、渲染前）跑 syncDrawerGeometry 写 padding；与 R41c 挂载即矫（MountGuard）双保险。

- **验证**：修复后开抽屉 t+60ms 顶条即 79 终值、t+1.5s 纹丝不动；定向挂载假列 14ms 内 padding 到位（_probe_r57_direct2）。闸门新增 `[抽屉·R57]` 源锚点。

- **教训**：①「偶尔一下」类的竞态，先上**高频采样**（40ms 拍）把变化时刻和变化字段钉死再动手——本轮一枪命中， contrast R51 三轮盲修；②同一症状可能多个毒源叠加（R53 状态栏变量 + R57 迟到 padding），修完一个还要复测，别急着宣布根治。



### R58 小鲸鱼拉出高度不对 + 发送键盘「弹一下又秒收」（v2.1.10(11) 根治，2026-11-01）



- **症状**（老总 2.1.9(10) 复验）：①「小鲸鱼固定了滑动出来高度位置不对。纵向高度任意位置短滑都可以，横向不要动了。就是吸附右侧屏幕是对的」；②「关闭键盘点击发送还是会拉起来键盘动作，然后秒收起来」。

- **根因**：



  1. R57 回退版只在手势 `began` 取一次手指高度，且钳制下限 `bottom-100`——从屏幕下部起滑跟不上、低处根本拉不下来；



  2. R54 的 focusin blur/三连主动 blur 都发生在**键盘动画已启动之后**——治标不治本，视觉就是「弹一下又秒收」。



- **修法**：



  1. **R58 鲸鱼**：centerY 约束常驻引用（不再每拍扫 view.constraints）；右缘手势**全程**（began+changed）垂直跟手指；钳制改为安全区上下各留半颗+6pt（全高度可用）；横向吸附右缘一字不动（老总定版）。



  2. **R54 终版**：抑制窗内给 `HTMLElement.prototype.focus` 打桩——任何对输入框的程序化 focus 直接 no-op，**键盘动画根本不启动**（秒收的「弹」消失）；1.5s 后原样还原；focusin 同步 blur 与三连主动 blur 保留双保险；用户手指点输入框走浏览器内部聚焦通道不经 .focus()，零影响。



- **验证**：闸门 `[发送·R54]` 源锚点升 v3（prototype.focus + patchFocus 在位）；鲸鱼手势属原生层，真机验收。

- **教训**：①「秒收」类症状 = 动画已启动后才补救，必须在**启动前**断根（聚焦打桩 > 事后 blur）；②手势「只在 began 取一次位置」是跟手体验的常见坑，changed 里要持续跟随。



### R59 发送键盘终极（pointerdown 最早布防+实例桩）+ 抽屉顶栏上移/下移（position 翻转位移）（v2.1.11(12) 根治，2026-11-01）



- **症状**（老总 2.1.10(11) 复验）：①「不开键盘点发送，还是会闪烁一下键盘」；②「右侧抽屉界面顶栏还是会上移或者下移」（双向）。

- **终诊与修法**：



  1. **键盘闪现**：v2.1.10 的 prototype.focus 桩在 click 段才布防——若官方在 pointer 类处理器里聚焦，桩还没装上。v2.1.11 把布防提前到 **pointerdown 捕获段**（早于一切官方处理器），按住发送那一刻抑制窗+prototype 桩+**实例桩**（composerStack 内每个输入框自有 focus 属性覆盖，防运行时换 prototype）同时就位；1.5s 后原样还原。



  2. **顶栏上移/下移（双向）**：R57 who2 探针抓到 DSH 自己把打开的面板在 `position:absolute ↔ fixed` 之间翻转（沙箱 t+60ms absolute → t+1.5s fixed），包含块一换整块内容位移、方向随状态。修法：`[data-sidebar-right-open="true"]` 钉死 `position:fixed !important; inset:0`——开抽屉期间面板恒等于视口，翻转无位移可言；合上/动画期面板随 col 的 translateX 出入屏（transformed 祖先即 fixed 包含块，不穿帮）。⚠️ 副作用修正：fixed 后 col 的内联 padding 不再作用于面板 → syncDrawerGeometry 写入名单补面板本体（含属性未落位阶段）。



- **验证**：who2 链条 dump——修复后 t+60ms 面板即 `pos=fixed pt=79px`、顶条 79 终值，t+1.5s 零位移；闸门新增 `[抽屉·R59]` 源锚点。键盘行为属真机域，老总真机验收。

- **教训**：①「偶尔双向位移」先抓**状态机翻转**（position/包含块切换），钉死终态比逐帧补偿便宜；②fixed 元素不吃祖先 padding——钉死定位的下一步永远是检查「谁还以为自己在管它的内边距」。



### R60 鲸鱼「任意高度短滑不行」双真因：锚点换算错位 + 鲸鱼本体起滑不跟纵向（v2.1.12(13) 根治，2026-11-01）



- **症状**（老总 2.1.11(12) 复验）：「鲸鱼任意高度短滑 不行」。

- **双真因**：



  1. **锚点换算错位**：centerY 约束锚在 `safeAreaLayoutGuide.centerYAnchor`，而 updateWhaleY 按 `view.bounds.height / 2`（view 中心）换算常量——真机两中心相差 `(insets.top - insets.bottom)/2 ≈ 12.5pt`，鲸鱼永远偏半截（「滑动出来高度位置不对」的另一半）。修：常量相对安全区中心换算（`safeMidY = insets.top + (h - insets.top - insets.bottom)/2`）。



  2. **鲸鱼本体起滑不跟纵向**：鲸鱼展开时从它身上起滑的手势走 `menuPanned`（不是右缘 edgePan），旧实现只有横向——从鲸鱼上换高度永远不生效。修：menuPanned 的 changed 段补 `updateWhaleY`（纵向全程跟手，横向仍吸附右缘）。



- **验证**：原生层闸门测不到，老总真机验收；钳制上下限同步收紧到半颗+4pt（全高度可用）。

- **教训**：①**约束锚点与常量换算基准必须同一体**（safeArea 锚配 safe 中心、view 锚配 view 中心），混用 = 恒定偏移且模拟器/预览看不出来；②同一功能两条手势入口（edge 全屏 + 组件本体）改跟手逻辑必须**两条一起改**，漏一条就是「有时行有时不行」。



### R63 插件面板根节点精确匹配与全屏拉满根除、关闭按钮双事件全闭环（v2.1.16(17) 根治，2026-11-04）



- **症状**（老总 2026-11-04 实测反馈）：「还是不行。你在搞毛线。点击❌无法关闭，弹窗卡片还是整个页面。」

- **真因分析**：



  1. **通配符选择器污染全部内部子节点**：此前使用了 `[class*="dshp-dock"]` 选择器，导致 `.dshp-dock-head`、`.dshp-dock-tabs`、`.dshp-dock-body` 全部被误当成独立弹窗赋予 `position: fixed !important; top: ...; bottom: 16px; width: calc(100vw - 20px)`，子容器与主体全部变成全屏 fixed 层相互叠压，把真正的头部和收起按钮完全遮蔽在最下层；



  2. **强制下边距 bottom 导致卡片被拉满全屏**：CSS 与 JS 中强制设置了 `bottom: max(16px, ...)` / `bottomSafe = 24px`，将卡片固定在顶部与底部之间，导致卡片被物理拉伸成占满整个手机屏幕的巨型窗口（“弹窗卡片还是整个页面”）；



  3. **关闭按钮点击事件与状态机脱节**：之前仅绑了 `onclick`，在 iOS WebKit 触摸环境下常被手势/拖拽拦截而无法触发；且点击时仅尝试查找卡片内关闭按钮，未触发顶部栏插件自身的开关芯片 (`.dshp-tab-btn.on`) 导致 React 内部状态依然为打开，且 CSS 缺乏对已关闭状态的最高优先级覆盖。



- **解法（根治全屏占满 + 恢复头部收起 + 100% 闭环关闭）**：



  1. **精确选择器隔离**：彻底清除 `[class*="dshp-dock"]` 通配匹配，只对真正的根面板 `.dshp-dock` 施加约束，内部 `.dshp-dock-head`、`.dshp-dock-tabs`、`.dshp-dock-body` 恢复正常流式布局；



  2. **彻底解除 bottom 强制拉伸**：卡片 `bottom: auto !important; height: auto !important;`，仅设 `max-height: calc(100dvh - 120px)`，卡片按内容自适应尺寸，绝不再占满全屏；



  3. **头部收起按钮 100% 露在屏内**：`.dshp-dock-head` 固定高度 40px，宽度自适应屏幕，内部原生“收起”按钮贴右侧（距屏幕右缘 ~22px），清晰可见、一点即收；



  4. **全事件监听与状态穿透关闭**：悬浮关闭按钮同时绑定 `click` 与 `touchend` 事件，点击时：① 触发卡片原生收起按钮；② 触发顶部栏 `.dshp-tab-btn.on` 开关复位 React state；③ 为卡片添加 `.dsh-closed-card` 并设置 `display: none !important; data-open="0"; data-hide="1";`；CSS 明确 `.dshp-dock[data-open="0"], .dsh-closed-card { display: none !important; }`，彻底闭环。



- **回归防御与验证**：



  - 动态回归闸门 93 绿 / 0 红通过，发布凭证 `_diag/gate-result.json` (v2.1.16)。



### R64 面板关闭后重开不显示根除 + 多面板同开关闭精准匹配（v2.1.17 根治，2026-11-04）



- **症状**（lead 核对 v2.1.16 代码发现残留风险，老总令修复）：



  1. ✕ 关闭写入的 `dsh-closed-card` / `data-hide=1` / 内联 `display:none!important` **全库无清除逻辑**——常驻挂载型插件面板重开时被自家关闭标记永久隐藏，只能刷新页面恢复；



  2. `handleCardDismiss` 全文档取第一个 `.dshp-tab-btn.on`——多面板同开时 B 面板的 ✕ 可能关掉 A 的芯片。



- **解法（v2.1.17）**：



  1. **重开信号双通道**：巡检通道一/二在「关闭态强制隐藏」分支前先探 `reopenSignal()`——React 把 `data-open` 翻回 `'1'`，或顶栏同标题芯片重新 `.on`（`chipOnForTitle` 标题双向包含匹配）→ `clearCloseMarkers()` 清 `dsh-closed-card`/`data-hide`/`data-dsh-closed`/内联 display，面板立即恢复；



  2. **芯片精准匹配**：✕ 关闭时按面板头标题与 `.on` 芯片文本互含匹配命中才点；仅当卡片是 `.dshp-dock` 且唯一 `.on` 芯片时才回退旧行为（单实例插件兜底）；



  3. **遮罩同标记**：隐藏遮罩时写 `data-dsh-closed="1"`，清标记时经 `closest` 一并恢复。



- **回归防御**：`_diag/regression.js` 新增 `[弹窗关闭·R62/63]`（通配选择器保持清零 + 双事件闭环 + 悬浮钮 + 关闭态 CSS 四件套）与 `[面板重开·R64]`（clearCloseMarkers/reopenSignal/chipOnForTitle/data-dsh-closed 四特征）断言。

- **教训**：**强制隐藏必须配套「重开即清」**——往共享 DOM 节点写死任何隐藏标记前，先想清楚谁负责在状态翻转时把它擦掉；只写不擦的标记 = 给未来埋「关了打不开」的死锁。



### R65 关于页「开源仓库」地址指向错误项目 + 纯文本不可点击（2026-11-06）



- **症状**（老总反馈）：关于弹窗里写 `https://github.com/liushQAQ/IOS`，别人打开看到的是另一个项目（ios-mcp-agent），根本找不到 DSHios；且该地址只是纯文本，看着像链接但点不动。

- **真因**：`liushQAQ/IOS` 仓库**默认分支是 main**，main 上是另一个项目（ios-mcp-agent，README 指向 `liush734530963/ios-mcp-agent-public`）；DSHios 源码在 **personal 分支**，安装包在 **Releases**。关于页直接指向仓库根 = 指错内容。UIAlertController 的 message 只能显示纯文本，iOS 不会把其中 URL 变成可点击链接，所以出现「高亮/像链接但点不开」。

- **解法**：



  1. **治本**：把 `liushQAQ/IOS` 仓库默认分支从 `main` 切到 `personal`（`gh api -X PATCH repos/liushQAQ/IOS -f default_branch=personal`），并把仓库 About 的描述改成「DeepSeek Harness iOS 客户端」、Website 指向 `releases/latest` —— 这样别人打开仓库根地址看到的就是 DSHios 本尊（2026-11-06 已执行并核验 README 解析到 personal）；



  2. 关于页地址改为两个有效入口：`https://github.com/liushQAQ/IOS/tree/personal`（源码）与 `https://github.com/liushQAQ/IOS/releases/latest`（发布包）；



  3. message 内不再摆任何裸 URL 或半截域名，只写「地址见下方按钮」，避免假链接观感；



  4. 新增可点击按钮（顺序按国内可用性排）：`🚀 检查更新 / 下载最新包（国内免代理）`、`⚡ 发布页国内镜像`（gh-proxy 页面代理，实测 200；ghfast 对 HTML 页面不稳定，只用于 raw/直链）、`📦 安装包发布页`、`🌐 源码仓库（personal 分支）`，全部走 `UIApplication.shared.open`；



  5. 连接教程页的 `dsh-anywhere` 裸 URL 同样改为真实按钮，禁止说明文本里再出现假链接；



  6. README 顶部补「正确入口」表，并把过时的他人隧道示例地址换成占位符。



- **回归防御**：关于页任何「地址类」说明必须同时满足三条：① 指向的 URL 打开后能看到 DSHios 内容（禁止指向错误分支；默认分支已锁 personal，若有人改回 main 立即复发）；② 必须是 `UIAlertAction`/按钮等真实可点击控件，禁止把裸 URL 塞进 `UIAlertController.message` 当链接用；③ 面向国内网络必须有一条免代理路径（镜像发布页或 App 内镜像下载），禁止只给裸 GitHub 链接。

- **教训**：**仓库地址≠仓库根**——多分支仓库对外的"说明入口"必须落到正确分支或 Releases；iOS 原生弹窗不解析链接，要点击就放按钮；国内环境 `github.com` 网页直连会被重置，入口必须带镜像兜底。



### R76 点会话框键盘「有时候弹不出来 / 弹出来又被关闭」（2026-11-13，v2.2.5(160)）



- **症状**（老总 2026-11-13 真机）：「dsh3083 点会话框键盘有时候会出现弹不出来情况，有时候弹出来又被关闭了」——间歇性、与操作节奏相关。

- **三层真因**：



  1. **R54/R59 抑制窗的「用户手势盲区」（主因）**：抑制窗（收起态点发送 → 1200ms）内的 focusin 同步 blur、120/400/900ms 三连主动 blur，**分不清「页面自动重聚焦」和「用户点会话框」**——v2.1.11 注释「用户手指点输入框走浏览器内部聚焦通道不经 .focus()，零影响」只对 focus 打桩成立，对 focusin/主动 blur **不成立**。R72 官方复现流「待发送排队后点会话框」正好全程踩在窗内：收起态点发送 → arm → 1.2s 内点会话框 → focusin 被 blur = **弹不出来**；~400ms 点的 → 400/900ms 主动 blur 补刀 = **弹出来又被关闭**。「有时候」= 手快手慢之差。



  2. **R73 `inputAccessoryView` 返回 nil 的 iOS 15/16 键盘事务风险（随机因子）**：nil 让 WebKit 键盘创建/恢复事务间歇性 abort（首启、blur→refocus 循环后弹不出或秒收）；R73 在 2.2.3 才第一次真正上到老总手机（2.2.2 闪退从未装上），iOS 16.3 基准机时间线吻合。



  3. **R40 长后台 1.5s 强刷（偶发因子）**：后台 >90s 回前台立刻点会话框，1.5s 时 `location.reload()` 把键盘连草稿一起带走。



- **解法（v2.2.5(160)，全部在 App 层；3083 页面 HTML 实测零第三方抑制/手势注入，App 注入层即唯一页面层）**：



  1. **抑制器 v2.1.12**：pointerdown 捕获段最前加「用户手势一票否决」——抑制窗活动期间手指命中输入框（`isInput(e.target)`）**立即 disarm**（`suppressUntil=0` + `unpatchAll()`）；`activeBlur` 补 `suppressUntil` 前置检查，disarm 后 pending blur 全部哑火。focusin/两极 focus 桩本就查 `suppressUntil`，零改动自动让位。「收起态点发送不弹键盘」原诉求（arm 条件/窗长）一字不动。



  2. **R73 加固**：nil → **零高空 `UIView(frame: .zero)`**——外观同样是「无辅助条」，键盘事务按正常 accessory 生命周期走（C13）。



  3. **R40 重载让路**：`__dshLongBgResync` 的 1.5s 重载改为「输入框聚焦态 500ms 步进让路，上限 8s，脱离聚焦或到顶照刷」；online 重同步（R40 主修）先行不变。



- **回归防御**：闸门 `[发送·R54]` 源锚点复核（prototype 桩/patchFocus 仍在位）；R46 文案 1..62；发版自检键盘三项（收起态点发送不弹 / 排队后点会话框必弹 / 回前台 1.5s 内打字不被强刷打断）。

- **教训**：①「代用户做决定」的抑制窗必须给用户手势留一票否决——把窗内所有 focus 都当页面行为，R72 排队流必踩；②`inputAccessoryView` 置 nil 是 iOS 15/16 高危写法，要空外观用零高空视图，别用 nil 骗 UIKit；③键盘弹不弹是三层时间窗合同（R72），动任何一层先把三层窗口对齐表列出来再动手。



### R77 备用线路编辑：逗号分隔文本框 → 添加/删除/排序的独立列表编辑器（v2.2.6 交付）



- **症状**（老总 2026-11-15 需求）：「备用线路功能有问题，应该有添加删除排序按钮，备用 1-2-3-4-5-6 自定义。而不是靠逗号分隔。」

- **旧实现**：添加/编辑服务里只有一个「备用线路」文本框，手写逗号/顿号/分号分隔 URL 字符串，最多 4 条，无名称、无顺序调整。

- **解法（v2.2.6，全部 App 层）**：



  1. 数据模型升级：`ServiceItem.fallbacks` 从 `[String]?` → `[FallbackItem]?`（`FallbackItem{name,url}`，名称默认 备用1/备用2…可自定义，条数不限）。`init(from:)` 双分支容错解码——新 App 读旧 `[String]` 持久化数据自动转成带名条目（`备用N`），缺失字段不崩溃不丢配置。



  2. `presentEditor` 移除第 4 个逗号分隔文本框，新增「管理备用线路（N 条）」入口 → 独立 `FallbackListEditorViewController`（`UITableView`）：



     - **＋ 添加备用线路**：走输入弹窗（名称 + URL），URL 自动补 `http://` 前缀、剔除空串/重复/与主地址相同的项；



     - **编辑**：点条目行编辑名称/URL；



     - **删除**：列表行滑动删除 + 菜单「删除本条」；



     - **排序**：菜单 ⬆️上移 / ⬇️下移 / ⏫最前 / ⏬末尾，长按行直接触发。



  3. 兜底引擎消费侧同步：`buildFailoverChain` 改读 `FallbackItem.url`，按库顺序去重入链，条数不限（v2.1.21 起）。



- **回归防御**：闸门/文案 1..63（v2.2.6 新增「备用线路可加可删可排序，名字能改」）。

- **兼容**：旧 `[String]` 数据自动升级为带名条目；新 App 导出的 `[FallbackItem]` 发给旧 App 时旧 App 静默丢弃 fallbacks（不崩）——按需提示更新双方版本。C 条目见 IOS_COMPATIBILITY.md C14。

- **教训**：①「逗号分隔」是用户近似描述，真需求是结构化列表（名称 + 有序 + 增删改排），别顺着字面去优化分隔符解析；② 模型字段类型升级必须做双分支容错解码，先保读旧数据不崩，再谈迁移。



### R78 备用线路保存后丢失：主弹窗未关就 present 列表编辑器被隐式关闭（v2.2.7 根治）



- **症状**（老总 2026-11-15）：「坑货，添加了备用2，备用3，保存了，再次打开就丢失了，无法保存啊」——编辑服务里把备用线路加进列表、点保存、重开服务编辑，备用线路全部消失，等于没保存。

- **真因**：iOS `UIAlertController` 的 action 处理器里直接 `present` 另一个 VC，UIKit 会**先隐式 dismiss 当前 alert**。R77 落地时「备用线路」按钮正是在**主编辑 alert 的 action handler 里**直接 present 列表编辑器 → 主 alert（含名字/URL/备注输入框与「保存」按钮）被系统悄悄关掉 → 用户看到的只是列表编辑器，编辑完点「完成」回写的是 `draftFallbacks`，但主编辑弹窗**已不在屏幕上、「保存」永不可达** → `draftFallbacks` 从未交给 `ServiceStore.update/add` 持久化 → 重开自然全部丢失。

- **解法（v2.2.7，App 层三处配合）**：



  1. 「备用线路」handler 先 `dismiss` 主 alert，`afterDone:` 里再 `presentEditor(resume:)` 把名字/URL/备注原样带回 → 保存按钮重新可达 → `normalizedFallbacks(from: draftFallbacks, mainURL:)` → `ServiceStore` 落盘。



  2. 列表编辑器改 `.fullScreen`（原来 `.pageSheet` 可被交互下刷拖走而无确认），完成/取消两个按钮统一 `dismiss(animated:)` 完成回调里再 `onDone` 回写，杜绝「取消却静默丢弃」。



  3. 回写顺序固定：`onDone` 先 `draftFallbacks = items`，再 `afterDone()` 恢复主弹窗；`resume != nil` 时 `draftFallbacks` 不重置。



- **回归防御**：闸门/文案 1..64（v2.2.7 首条「修好备用线路保存后丢失，能长久记住」）；`presentFallbackEditor` 全仓唯一调用点 L763。

- **兼容**：本次只改编辑展示层与关闭/回写时序，`[FallbackItem]` 持久化结构不变，旧数据照常读。

- **教训**：① 「present 里有 present」在 UIKit 会被系统隐式接管，凡「弹窗 A 内打开弹窗 B 再回来操作 A」必须走 先关 A → 开 B → 关 B 后恢复 A 的时序，不能叠放；② 交互可下刷关掉的 `.pageSheet` 会让「取消语义」失真，需要用户确认的编辑态应换 `.fullScreen` + 显式 dismiss 回写。



### R79 备用线路编辑器「秒闪弹出去」打不开（v2.2.7 遗留，v2.2.8 根治）



- **症状**（老总 2026-11-16）：「切换，选择链接，点击备用线路，根本打不开配置呀。秒闪弹出去」——主编辑弹窗里点「备用线路」，列表编辑器刚出现就瞬间被撤掉，根本进不去。

- **真因**：R78 把「备用线路」入口放进 `.default` 按钮 handler 后，UIKit 会**自动收起主 alert**（`.default` 被点即触发隐式 dismiss）。handler 里再写 `self.dismiss(animated:true) { presentFallbackEditor }`，两路基元 dismiss 与立即的 `present` 撞在同一条转场队列上——当 present 发起时 alert 的 dismiss 动画尚未走完，UIKit 视其为「转场冲突」直接取消这次 present，编辑器刚弹起就被撤 → 秒闪。

- **解法（v2.2.8，App 层）**：备用线路入口的 `.default` handler 里**不再手动 dismiss** alert（交给系统的自动收起），改 `DispatchQueue.main.asyncAfter(deadline: .now() + 0.45)` **等到 alert 收起动画（约 0.4s）结束后再 present**，并加 `presentedViewController == nil` 守卫防重复 present；`afterDone:` 恢复主弹窗（`presentEditor(resume:)`）的时序与 `draftFallbacks` 写回逻辑一行未动。

- **回归防御**：闸门/文案 1..65（v2.2.8 首条「修好备用线路一点就闪退/打不开，点了就能进配置」）；入口 handler 严禁在 `.default` 里同时写手动 `dismiss` + 立即 `present`。

- **教训**：`.default`/`.cancel` 按钮点了 UIKit 会**自动 dismiss alert**——在 handler 里再手动 dismiss 是多余且有害的，会和后续 present 抢转场队列。凡「alert 按钮关自己后要立刻开另一个 modal」，一律让系统先收 alert、异步延时再 present。



### R80 待发消息超过 2 条时点会话框键盘弹不出来（v2.2.9 根治）



- **症状**（老总 2026-11-16）：「超过待发消息超过2条还是无法弹出键盘」——连发/排队多条消息后，再点会话框输入，键盘一直弹不出来。

- **真因**：「超过 2 条」是连发多条的**伴生结果**，不是独立的计数规则。每次发送都会让 composer 整卡重挂载/重排，消息越多重挂载越频繁。用户点会话框那一刻 `pointerdown` 的 `e.target` 常常落在刚重挂载的容器/空白节点上（瞬时不在输入框上）→ R76 的「手势一票否决」实现只认 `isInput(e.target)` 判不命中 → 抑制窗整个 1200ms 窗口不解防 → 随后前端 refocus 输入框被原型桩拦掉 `focus()` → 键盘永不弹。重挂载次数越多、此路径命中率越高，所以只在排队 >2 条时才可见。

- **解法（v2.2.9，`setupSendBlurGuard` pointerdown 捕获内）**：把 R76 的「用户手势一票否决」命中判定从「只在输入框上」放宽到「命中整张 composer 卡」（含输入框、工具栏、卡片空白，`closest('[class*="composerStack"], [class*="uWtHQG_input"], textarea')` 命中即当场 `suppressUntil = 0; unpatchAll();`）。发送按钮路径（`hitSend`/`arm`）与 `hadFocus` 记账逻辑一行未动。

- **回归防御**：闸门/文案 1..66（v2.2.9 首条「待发消息多时键盘弹不出，修好了 (2.2.9)」）。

- **教训**：① 「手势一票否决」的命中判定不能只看 `e.target` 是否是输入框——composer 卡片在回合流式回写时会整卡重挂载，点中的节点瞬时是容器而非输入框；② 判定要给「重新挂载的容器留一层 closest 兜底」，用户点卡片任何部位都算真手势。



### R81 会话切出去再点进来（已有待发消息>2 条）键盘还是弹不出来（v2.2.10 根治）



- **症状**（老总 2026-11-16）：「本会话一直发消息待发超过2条，可以弹键盘。但是会话切出去再次点进来（已有待发消息超过2条），还是无法弹键盘。」——R80 修好了「同一会话内连发>2条再点」，但**切出会话再点回**时，即使待发>2条键盘仍弹不出来。

- **真因**：「切回」与「本会话内连发」是两条不同的触发路径。切回会话时 React 会**整棵重挂载 composer 并自动 focus 一次**；待发>2 条让待发队列重排 + 流式回写把这次 mount 的 auto-focus 推得比用户手势晚（常 >1500ms）。R80 只解防了 `setupSendBlurGuard`（Layer C）的 1200ms 抑制窗，但**另外两层**各自把这次迟到的 auto-focus 拒掉了：Layer A（`fixMobileInputAndSearchFocus`）的 `allowUserTouchFocus` 只认输入框近旁的触碰且 **1500ms 就过期**；Layer B（`setupAutoFocusSuppressor`）的 `!userTappedComposer` 只在点了 composer 输入框本体的 1200ms 内放行。用户切回时点的是「会话项」（不在 composer 上），两层都没给宽限 → mount 的 auto-focus 被吞 → 被拒之后前端**不会再次 focus** → 键盘永不弹。待发>2 只是让 mount 的 auto-focus 更晚、正好跌出两层窗口，所以只在待发多时暴露。

- **解法（v2.2.10）**：



  - **Layer A**（`fixMobileInputAndSearchFocus` `handleUserTouch`，命中整张 composer 卡即视为用户要输入）：`allowUserTouchFocus = true` + 宽限窗拉到 **4000ms**（覆盖 >1500ms 的延迟自动聚焦）；**点中输入框本体时再用未打桩的原始 `focus()` 强聚焦一次**，绕过 Layer A 的 override / Layer B 的原型桩 / Layer C 的实例桩，直接消灭「前端被拒一次就不再重试」的死点（点发送按钮不在此列，沿用 R54/R76 抑制窗语义）。



  - **Layer B**（`setupAutoFocusSuppressor`）：宽限窗只认「用户点了 composer 卡」，1200ms → **4000ms** 与 Layer A 对齐；点会话列表/抽屉不武装宽限，保住 2.1.1「切换会话不自动弹键盘」。



  - **全链路补漏（同一版一并修，均为「点也弹不出」的死路）**：



    ① 模型选择菜单判活由「节点存在」改成「真的可见」（`getBoundingClientRect` + `visibility`）——菜单关闭后节点常留在 DOM 里，旧写法一残留就把 composer 触碰永久判成误触并 disarm；



    ② 非 composer 输入框（会话重命名/搜索/新建等弹层）在任意用户触碰后 800ms 内放行自动聚焦，修「点了按钮弹出输入框还得手点第二下」；



    ③ 双击缩放拦截不再对输入区内的 `touchend` 调 `preventDefault`（否则连点第二下拿不到合成 click，编辑器不聚焦、键盘不弹）。



  - 原生层同步核查：`keyboardDisplayRequiresUserAction` 已设 false、键盘辅助条为零高空视图、全项目无 `endEditing`/`resignFirstResponder`/收起键盘的手势，故原生侧无第二条阻断。



- **回归防御**：闸门/文案 1..67（v2.2.10 首条「会话切出去再进来键盘弹不出，也修好了 (2.2.10)」）。

- **教训**：① 同一种键盘症状可能由**不止一层**抑制窗叠加造成，修完一层要在真机验证另一条触发路径（本会话内连发 vs 切出再进）；② 「切回会话」的自动聚焦是延迟聚焦——手势宽限窗必须覆盖它；③ 抑制逻辑只判「节点存在/目标是不是输入框」都不可靠（节点残留、卡片重挂载），要么判可见性，要么给真实手势留一条直接放行的路。



### R82 键盘弹不出的其余死路（按钮弹的输入框、菜单残留、前端屏蔽聚焦、回前台被 reload 打断）（v2.2.11 根治）



- **症状**（老总 2026-11-17）：「全面排查还有没有其他情况也无法弹键盘。」—— 除 R80（同会话连发>2）与 R81（切回会话>2）外，仍有一批「点了也弹不出」的路径。

- **真因**（四类独立死路，全部落在三层抑制器上）：



  ① **模型菜单判活过宽**：菜单关闭后节点常留在 DOM，旧判活只看 `getBoundingClientRect` 非零 + `visibility`，某些状态（`display:none` 但仍报出尺寸）被判成「菜单开着」→ 每次点 composer 都被 disarm，用户之后点会话框永远弹不出；



  ② **按钮触发的输入框**：会话重命名/搜索/新建等弹层由按钮点开，前端在其后自动 focus，而旧放行窗只认「点到输入框本体」（1500ms），按钮点击不算 → 输入框弹出来却没有键盘，必须再手点一次；



  ③ **前端屏蔽聚焦**：待发排队/流式回写期间，前端把 composer 的可聚焦态临时收走（点了它的 onClick 却不 focus），App 侧只「放行」不「接管」→ 放行也无 focus 可放；



  ④ **长后台 reload 打断**：回前台 1.5s 后 reload 冷恢复，若用户正好在那一刻点会话框，键盘弹起瞬间页面重载，表现成「弹一下又没了」。



- **解法（v2.2.11 全链路补漏）**：



  - **接管强聚焦**（新增 `dshForceComposerFocus`，`fixMobileInputAndSearchFocus` 内）：手指落在 composer 卡任何位置（含卡片空白、工具行、语音键），都用未打桩的原始 `focus()` 强制聚焦一次，并在 300 / 800 / 1600ms 复查（重挂载会换节点、焦点一并丢）；已聚焦即停，绝不反复抢焦点。这是 ③ 的唯一解。



  - **5 秒触摸授权窗**（`window.__dshTouchAuthUntil`）：任意手指触摸刷新，非 composer 输入框（重命名/搜索/新建等弹层）在此期间一律放行自动聚焦；composer 不享受这条授权，保住 2.1.1「切换会话不自动弹键盘」。修 ②。



  - **菜单判活三重**：`getBoundingClientRect` 非零 + `display/visibility/opacity` + `getClientRects().length > 0`，残留节点不再能永久 disarm。修 ①。



  - **reload 避让**（`window.__dshLastTouchAt`）：3 秒内有过手指触摸就不 reload（最多等 8 秒），不再在键盘弹起那一刻把页面刷掉。修 ④。



- **回归防御**：闸门 `[发送·R54]` 抑制器 v3 仍在、`[文案·R46]` 1..68（v2.2.11 首条「键盘弹不出的其他几种情况也一起修了 (2.2.11)」）。

- **教训**：① 抑制类逻辑只能拦「程序化行为」，绝不能连用户手势一起拦；② 「放行」不等于「会发生」——前端自己不 focus 时，App 必须能接管；③ 任何定时/重载类兜底都要给刚发生的用户手势让路。



### R83 App 开着手机发烫（shim 空转轮询 + 测量陷阱）（2026-11-18/19，v2.2.12）



- **症状**（老总 2026-11-18）：「deepseekharness ios app 开着，手机发烫。」

- **归因**（沙箱 A/B 化验 `_diag/_heat_ab.cjs`：Playwright WebKit 真机同款 UA/视口，注入包与 App 同源，25s 采样 ×4 相位「裸静止/注静止/裸流式/注流式」）：



  - 页面 JS 三家分账：官方前端+插件静止 ≈1.0s/25s；注入 shim 后 ≈2.0s/25s —— **shim 的 ~20 个常驻轮询环贡献了 idle 页面 JS 的约 4 成**，页面静止时也在满周期扫 DOM（真机按 3~5 倍单核差折算 ≈ 常驻一成多单核，叠加渲染/网络即体感温热）；



  - **🔴 测量陷阱（本次最大教训）**：沙箱若不模拟原生 `__dshSetStatusBar(59)` 桥，`nativeVal()` 每次都走 `getComputedStyle` 强制重算样式，会把守卫观察者成本**虚增 7 倍**（5.7s vs 带桥实测 0.015s/25s，worst 4ms）——一开始照着这个假象改了树游走，纹丝不动；补上桥模拟后才发现「沙箱绿、真机错」在性能测量上是「沙箱贵、真机不贵」的镜像问题；



  - 流式模拟（20 次/秒 DOM 突变）：**第一烧点其实在插件侧** —— dsh-purge 的 `setHide` 每批全扫（1.66s/25s）+ 某插件每批 `querySelectorAll("body *")`（0.41s/25s），合计 ≈3.2s/25s；App shim 在流式下仅 +1.3s/25s 且行为与静止一致（脏标记恒新，扫描照跑）；



  - 原生层排除：无常驻定时器（下载看门狗仅下载期、earlyReveal 探针首帧即停、后台保活为标准 30s 任务正常回收）；`DSHConnectionManager` 全仓库零引用（死代码）。



- **解法（v2.2.12，App 侧两件）**：



  - **统一轮询调度 + 脏标记**（新增 shim_01 公共块，数组第二位）：`window.__dshPoll(fn, period, scan)` 100ms 主拍调度器 + `window.__dshPageDirtyAt` 全页脏时间戳（单个全页观察者，回调只写一个数）。14 个纯扫描环（菜单✕ 150ms / 灯箱 250ms / 语音键 600ms / enterkeyhint 500ms / enrich 800ms / scanAndClean 4s / 6 处 CSS 安装 apply 3s / 旧版拆除器 900ms / 行高修复 3s）改投调度器并标 scan：**页面静止 → 本拍只做一次比较即跳过（idle shim JS 预计砍 ~7 成）；`document.hidden` 一票全停（锁屏/切后台即刻归零）**；流式期间突变不断、脏标记恒新 → 行为与旧 setInterval 一致（流式零回归）。所有调用点带 `|| setInterval` 原生 fallback，永不破坏时序；



  - **守卫观察者减负**（R53 观察者）：fixDeepTree 的 JS TreeWalker 逐点 getAttribute（≤400 节点×≤24 新增）换原生选择器 `[style*="--dsh-"]` 一趟扫完（同语义）；批末 fixAll() 去抖 120ms，html/body 层毒写改在属性分支同步 fixLevel(t)（并补 body 跟修保持与旧 fixAll 双元素语义完全一致）。带桥实测本观察者仅 15ms/25s，此刀属顺带减负，非主收益。



- **保周期环零改动**：fixAll 300ms（R39/R50/R53 毒写兜底）、syncPanelNav 300ms（R35b 几何重锚）、checkStatus 1.5s（原生状态喂食）、出血钳 3s（静止页收敛兜底，本职就是跑静态页）、dock 900ms、toast 清理 1s（2 秒收走承诺不依赖突变）、启动限期环（400ms×30 / 1s×60 / 1s×30）—— 一律原生 setInterval 分毫未动。

- **回归防御**：闸门全量 3 尺寸照跑（`[抽屉·R35b/R39/R53]` 毒写三路径断言、`[文案·R46]` 1..69 全部原地生效）；化验脚本 `_diag/_heat_ab.cjs` 留档（支持 `HEAT_JS`/`PHASES` 环境变量做前后包对拍），复测直接重跑。

- **遗留（需老总拍板，涉及插件仓库，App 无权动）**：流式场景第一烧点在插件侧 —— dsh-purge 的 setHide 每批全扫 + 某插件每批 body 全量 querySelectorAll，建议插件侧把「每批必跑」改成脏标记/去抖；做完后流式发热还有一倍以上下降空间。

- **物理下限提醒**：屏幕常亮 + WiFi 长连接 + React 大页面 + WKWebView 渲染，手机温热是这类应用的正常水平；本次优化压的是「超额空转」部分，不追求冰凉。

- **教训**：① 性能化验必须先补齐真机环境等价物（原生桥、UA、时序）再计量，否则量出来的是沙箱的病不是真机的病 —— 铁律 1 在性能域的镜像形态；② 发热类问题同样先 A/B 归因再动手，「树游走太慢」这种直觉归因打不中真身；③ 常驻轮询环必须带「页面没变就跳过」的闸，静止页面不该有任何周期性 DOM 扫描。



### R86 ZCode 页 + 弹层超出屏幕（v2.2.13 根治：文档换代哨兵 + 防出屏网 + 脏观察者修复）（2026-11-19）



- **症状**（老总 2026-11-19）：「zcode 页面 + 弹出超出屏幕范围。」（继 R85 之后真机再报）

- **三层根因（逐层挖穿，前两层都是被第三层掩盖的）**：



  ① **R61 防出屏网从未覆盖 ZCode 页**：双通道只认 DSH 插件元素（.dshp-dock 系），ZCode 页弹层零钳制；



  ② **扫描上限裁尾**：初版防出屏网 querySelectorAll 命中数限 60 —— ZCode 页 Tailwind 类名让 overlay/modal 系选择器命中上百元素，真弹层排在队尾被裁掉（独立环境单测钳制成功、全包失效的对拍实锤）→ 改两段式（rect 廉价预筛 300 + getComputedStyle 只跑真越界者）；



  ③ **🔴 文档换代哨兵（系统性大根因）**：`/rc → 302 → /remote/v4` 是同窗口换 document，**window 级安装标志（__dshXxx）跨导航存活** → 全部 shim 的「防重装守卫」在新文档上一律早退 = **ZCode 最终页上遮罩/主拍/防出屏网/全部适配 shim 集体死亡**。修复：bundle 首块加文档换代哨兵（__dshDocMark !== document 时删除全部 __dsh* 安装标志，保原生下发值），新文档自动全量重装。



- **④ 附带根治（比弹层更大）**：脏标记 MutationObserver 在 **init（文档起点）时 documentElement 还是 null → observe(null) 抛 TypeError 被 catch 静默吞掉 → 真机上脏观察者从未存在过**，所有 scan 门控任务只跑首轮就饿死（2.2.12 的「流式零回归」在真机不成立！）。闸门测不到：闸门是加载后 eval 注入，documentElement 已存在 —— **又一次「闸门绿 ≠ 真机好」，本次是 init 时序维度**。修复：armDirty 每次主拍（100ms）重试挂载，documentElement 一出现即挂、换代自动重挂；观察者钉 window（防回收）。

- **解法（v2.2.13）**：非 DSH 页浮层防出屏网（宽超屏→width:auto+左右10px、顶过界→top=状态栏底、底超屏→max-height+滚动，transform 定位不硬掰，含 #root 的整页框架绝不碰；**DSH 页 isDSHPage() 直接 return** —— DSH 有 R61/R63 自己的体系+神秘位置管理者，避免写入者打架）+ 文档换代哨兵 + armDirty。

- **验证**（_r86_verify.cjs）：ZCode 页四类合成弹层全钳（宽 600→410 / 顶 -20→59 / 底 1100→920 / transform 保持）；DSH 页超宽测试元素由既有 R61 机制处理、R86 零干预；闸门全量 3 尺寸。

- **🔴 R86 v2（2026-11-19 深夜，老总真机截图复训「修复个毛线，还是超过屏幕范围」——三层漏点全堵）**：真机抽屉=Tailwind 命名+嵌套元素，①关键词候选网全 miss（实测 r86caught 全 false）→ 改**全元素两段式扫描**（rect 预筛 1600 节点+单次布局 1~3ms）；②真机越界 9~20px 被 8px 容差吞 → **容差收至 2px**；③transform 弹层跳过 → 改 **margin 补偿**（右出血 margin-left 负值等，与 transform 叠加不打架；宽超屏只限 max-width 防塌缩——首版 width:auto 实测塌成 0 宽）。验证 _r86_v2_verify.cjs 三例：嵌套 Tailwind 抽屉 9..439→0..430 / transform 宽弹层 410 内不塌缩 / 3px 微越界收进。

- **教训**：① shim 守卫标志必须问「这个标志属于 window 还是 document」——同窗口换文档（重定向/换版热载）时 window 标志全是陷阱；② init 时序（documentElement 可能为 null）必须在设计期处理，闸门 eval 注入永远测不到；③ 「独立环境单测过 ≠ 全包环境过」——上限/命名空间被其他块挤占是隐形杀手。



### R88 🔴 ZCode 页内容重叠+会话框漂移（2.2.14 修复反噬，文档换代哨兵唤醒 shim 军团是总根因）（2026-11-19 深夜，v2.2.15 回滚根治）



- **症状**（老总真机截图 23:27）：「zcode 页面很严重了，内容重叠，+ 还是超出屏幕范围。会话框漂移。不如最开始的版本。**并且 Safari 打开没任何问题。dsh ios app 内嵌页面有问题。**」

- **铁证定罪**：同一页面 Safari（零注入）完美 vs App 内嵌（有 shim）崩坏 → **破坏者=本 App 注入的 shim**，与桌面服务端无关。

- **总根因**：2.2.13 的文档换代哨兵（R86 ③，修「shim 集体死亡」）把**整套 DSH shim 军团在 ZCode 页唤醒**——此前它们因旧 window 标志在 ZCode 页一直是死的（=页面 pristine，即老总说的「最开始的版本」）。被唤醒的状态栏守卫/出血钳制/几何修正/R86 钳制等 DSH 专属逻辑开始往 ZCode 页写样式 → 内容重叠+会话框漂移**逐轮加重**（R86 钳制只是其中之一，v2 的全元素扫描+2px 容差+margin 补偿在 ZCode 页到处写 inline 样式，React 重渲染后再写 → 反馈性劣化）。

- **🔴 R97（2026-11-22，v2.2.26）非 DSH 页 JS 干预全面回滚定版**：老总真机「zcode 会话内容上下滑动老是突然往上跳一段，dsh 会话就不会」——R89/R92 的限高/暗黑 JS 写入在 ZCode 页滚动途中改写容器高度（懒加载突变触发扫描→钳高→内容上移），R86→R88→R94 三次同款反噬模式的最终形态。回滚定版：**非 DSH 页撤销全部 JS 布局/颜色干预**（R89 限高块、R92 暗黑守卫/darkFixSubtree/观察者整块移除），仅存两层零布局风险的东西：R85 遮罩带 + R92 v3b CSS 变量预 paint（纯 CSS 零时序）。弹卡的高度/位置归 ZCode UI 自身（Safari 参照系里它本来就正常）；DSH 页全量照旧（闸门全绿）。**教训**：给前端 100% 官方、指纹随时变的非自控页面写 JS 干预，每一次都是下一场反噬的种子——介入面收敛到「纯 CSS 变量层 + 零布局原生兜底」为终局。

- **🔴 R105（2026-11-30，v2.2.31）R104 只修了一半：「点会话框弹不出、要点一次权限」的真凶在原生层 —— `inputAccessoryView` 每次返回新实例，键盘事务被 UIKit 中途 abort**：v2.2.30(187) **确认已装机**（网关 `events.jsonl` 出现 `ua=DSHios/187 CFNetwork/1404.0.5 Darwin/22.3.0` = iOS 16.x，共 6 条），但老总真机症状原样复现。R104 的哈希类名结论**不完整**。
  - **反证 R104 已到位的硬证据（3090 网关信标，非推理）**：`DSHKB assist` **170 条**、`DSHKB send` **0 条**。0 条 `send` 实证插件 `installComposerFix` 的 `[class*="CHtLlW_primary"]` 在活版命中 0 → `suppressUntil` 恒为 0 → **插件层与 App 层所有 `prototype.focus` 桩全程哑火（惰性、不是拦截）**，上次「第 4 层竞争者在拦聚焦」的判断作废。`assist` 里 `y=681` 占 62 条，且 01:13:14→01:13:44 **同一位置 8 连点** —— 手指确实落在 `[class*="composerStack"]` 内、`ed.focus()` 已执行且未抛错，**但键盘没弹**。断点因此落到 JS 之外：**focus 成功、键盘事务从未建立**。
  - **真因（`ViewController.swift:140` 一带的 R73/R76 补丁）**：`dshRemoveFormAccessoryBar` 的 `@convention(block)` 写成 `{ _ in UIView(frame: .zero) }`，**每次 getter 都新建对象**。UIKit 在响应者切换、`reloadInputViews`、键盘帧变更过程中会**反复读 `inputAccessoryView` 并按对象身份比较**（新旧 accessory 不同 → 拆掉旧宿主、重建新宿主）；身份恒定不了，就在键盘正在建立的那一刻反复拆宿主，iOS 15/16 上间歇性把事务 abort 掉。**点原生「权限」钮会触发一轮 responder churn，把已卡死的事务重置**，之后第一次 focus 才成功 —— 与老总「必须先点一次权限」逐字吻合。R76 当年只避开了「返回 nil」这一个坑，**没避开「实例不稳定」这第二个坑**，所以 2.2.5 之后仍是偶发而非根治。
  - **修法（R105）**：① accessory 改为进程内**缓存单例** `static let dshEmptyAccessory`（`isUserInteractionEnabled=false`、`autoresizingMask=[]`、高度 0），swizzle 后每次读返回同一实例，外观仍是无辅助条；② 新增只读探针 `dshBeacon(_:)`，走**已验证可达**的 3090 `/zcode-rc-api/__beacon` 通道，`keyboardFrameWillChange` 只在键盘态**翻转**时打 `kbshow=0/1 ov=<px>`（避免动画期刷爆）；③ swizzle 后 2s 自检连续两次读 accessory 的身份，打 `acc same=0/1 h=<height>` —— 装机后一眼看出本修复有没有真落地，不再靠信仰。
  - **校验口径（下次故障直接判层，不许再猜）**：日志应见 `acc same=1`；点会话框后 1s 内应见 `kbshow=1`。**有 `assist` 无 `kbshow`** = focus 落地但原生吞掉键盘（本次修的这一类）；**两者都有但仍无键盘** = 系统键盘事务/其它原生断点，按时间轴继续查；**`assist` 都没有** = 才回到 JS 判据链。
  - **教训**：① **「必须先点另一个按钮才好」有两个方向相反的成因** —— R104 的共享授权态（JS 判据判空）与 R105 的 responder churn（原生事务卡死）表现逐字相同，只能靠信标分层，不能靠推理选一个；② 页面侧测绿**不得给原生层背书**（R74 同款二次应验：活体 T0-T6 全绿，真机照样复现，因为 PlayWebKit 没有 UIKit 输入链路）；③ 凡 `method_setImplementation` 换掉返回 UIKit 生命周期对象的 getter，**必须返回稳定实例**，新建即埋雷。

- **🔴 R104（2026-11-30，v2.2.30）「点会话框弹不出键盘，必须先点一次权限按钮」= 键盘三层 shim 判据集体绑死在过期 CSS-Module 哈希类名上**：老总真机「dsh 页面 3083，还是偶尔出现无法弹出键盘情况，需要点击会话框—权限按钮，点击一次安全权限，才可以弹出键盘」。**「先点权限才弹键盘」这句症状本身就是判据**——它说明不是 iOS 焦点权限问题，而是**我们的授权判据只在特定节点上认得出会话框**。
  - **真因（活体 3083 实测定罪）**：桌面 bundle 换代后哈希前缀全翻（`uWtHQG_input` / `VYXhfG_*` / `bqwvaa_*` 命中数=0，活名为 `KK6qrW_composerStack`、`QV5bUW_input`（contenteditable div，role=textbox）、`JChPUq_trigger`、`dms-trigger`）。键盘三层 shim（Layer A `fixMobileInputAndSearchFocus` 授权窗 + `dshForceComposerFocus` 重试、Layer B `setupSendBlurGuard` 发送态 1200ms 抑制、Layer C `setupAutoFocusSuppressor` focusin→blur）里凡是拿哈希类名认「这是会话框」的地方**全部判空**：手指点会话框 → 不武装授权窗 → Layer C 的 focusin 立刻 `blur()` → activeElement 掉回 BODY、键盘不弹。点「权限」之所以能救，是这个节点仍落在活选择器 `[class*="composerStack"]` 的祖先链里，**顺带把 4000ms 宽限打开**，之后再点会话框才过闸。
  - **次生缺陷**：Layer B `hitSend` 的 `[class*="_trailing"] button:last-of-type` 在活版上同时命中模型选择器 → 每次点模型都误武装 1200ms 发送抑制窗。
  - **修法（R104，只改判据、不改行为语义）**：① 新建公共判定层 `dshComposerRoot/dshInComposer/dshIsEditable/dshTapInComposer`，一律走**活选择器**（`[class*="composerStack"]` / `[contenteditable="true"]` / `textarea` / `role=textbox`），哈希类名全部退役；② `dshComposerRoot` 兜底就地向上最多 4 层且父级高度 <50% 视口（否则会把 app-shell 当会话卡，T5/T6 全线误判）；③ 触点命中只用**顶层** `elementFromPoint`，绝不用 `elementsFromPoint`（穿透遮罩 → 抽屉盖在会话框上点抽屉会误武装，把 2.1.1「切会话不弹键盘」顶掉）；④ 三层共用 `window.__dshInComposer/__dshTapInComposer/__dshComposerTapUntil/__dshComposerGrace`，Layer C 的 focusin 只认「手指真落在会话卡」这一个时间戳证据源，**绝不放宽成「用户刚摸过屏幕」**；⑤ Layer C 另加 `HTMLTextAreaElement.prototype.focus` 桩，非宽限期不放行；⑥ `hitSend` 收窄到 `[aria-label*="发送"]` + composer 内 `_primary`，删掉误伤模型选择器的 `_trailing` 尾判；⑦ 事件面补 `pointerdown`（capture）与 touchstart/touchend/click 并列。
  - **证据（harness `_p172_kbfix.cjs`，活体 3083 + 真前端）**：T0 手指点会话框保焦 ✅ / T1 静默态程序化聚焦被踢（VETO.A）✅ / T2 浮层坐标触点+迟到聚焦保焦 ✅ / T3 点过模型·权限后再点会话框保焦 ✅ / T4 反复点每次保焦 ✅ / T5 非会话卡触点+前端自动聚焦仍被踢（切会话不弹键盘语义守住）✅ / T6 遮挡浮层触点不得穿透武装（cardLeft=0、graceC=false、active=BODY）✅。**改前基线 `_p176_baseline.cjs` 恰好只红 T2**（`elementsFromPoint` 穿透），证明修的是真病灶而非测试自证。
  - **附带查实（只报不改）**：页面侧还有一层**外部插件** `dsh-anywhere-hub` 的 `installComposerFix`（`window.__zcrcComposerFix="v2"`）把自己套成最外层 `HTMLElement.prototype.focus`，其判据 `CHtLlW_*`/`riMk1q_*` 同样是过期哈希，且无条件安装 focus 桩——它是 App 之外的第 4 层竞争者，本次不动它，留待插件侧修。
  - **教训**：① **哈希前缀不是标识符**，任何跨版本存活的选择器只能用稳定语义锚（`composerStack`/`aria-label`/`role`），台账里 R41/R86 多次同款；② 授权窗必须绑定到**具体控件身份**，绑「用户在场」一定会被 2.1.1 这类反向语义反噬；③「必须先点另一个按钮才好用」几乎总是**共享授权态**在起作用，顺着那个按钮为什么有效找，比顺着故障控件找快得多。

- **🔴 R106（2026-12-02，v2.2.32）自建网页/外部网页顶部钻进状态栏（9009、19999、百度、DeepSeek 官网、豆包）**: 老总报障「打开所有网页都超出手机状态栏高度」，要求按灵动岛/刘海/8P 以前机型区分。**真因在原生层归属判定**：`updateTopSafeAreaFor` 用 `isOwnServicePage()`，该函数只比 host 不比端口；9009/19999 与 DSH 主控同 host 被判成自身页 → `webViewTopConstraint.constant = 0`，而约束基准是 `view.topAnchor`（在状态栏之下）→ 页面内容顶进状态栏；DSH 主控页有页内顶栏 CSS 自绘留白所以不显，仪表盘/诊断页没有。外部网页若 flag 污染也会中招。**修法**：新增 `isFullBleedDSHPage(url:)`，只有「`/dsh` 路径或 `?password=…&dsh/` 隧道查询」或「同 host 且同端口（端口取 `DSHios.mainDSHURL`，默认 3083，缺省按 scheme 归 80/443）」才允许顶部 0；其余一律 `view.safeAreaInsets.top` —— 系统自动给灵动岛 ≈59pt、刘海 ≈44pt、8P 及更早 ≈20pt，不手写机型表。**验证**：六条 URL 同逻辑模拟（3083 与隧道全屏，9009/19999/100.x/公网让开状态栏），Swift 括号配平；原生层闸门测不出此类位移（R18 同款盲区），装机后以真机截图对拍验收。**教训**：页面归属判定必须精确到端口，禁止只比 host；原生顶部约束基准是 `view.topAnchor` 而非 safeArea guide。
- **🔴 R107（2026-12-02，v2.2.33）v2.2.32 修复真机无效：网页仍顶进状态栏（9009/19999/百度/DeepSeek/豆包）**: 老总装机截图实锤「还是超出手机自带状态栏」——v2.2.32 只收紧了 URL 判据 `isFullBleedDSHPage`，但**三处结构性问题未动**：① 顶部约束锚点是 `view.topAnchor`（屏幕物理顶），靠 `constant=view.safeAreaInsets.top` 手动下推，而 `safeAreaInsets.top` 在首屏/didCommit 早段常读到 0 → 等于没推；② DOM 探针 `updatePageScrollLock` 把 constant 无条件掰回 0，覆盖 URL 判据；③ 没有机型兜底。**修法**：① 锚点改 `view.safeAreaLayoutGuide.topAnchor`，系统天然避开状态栏/灵动岛/刘海，机型差异自动给；② 外部页 constant 恒 0，DSH 主控页才用**负** constant（`topConstant` = `-iOSSafeArea.effectiveTop`，机型表兜底）抵消回物理顶；③ DOM 探针掰回全屏值须 DOM+URL **双确认**（`isFullBleedDSHPage(url:)`），防带 DSH class 的外网页被误判顶穿；④ didCommit 延迟 0.15s 再刷一次修时序竞态。**验证**：四处改动段括号配平、锚点替换无残留、六 URL 判据模拟（3083/隧道全屏，9009/19999/公网让开）；原生层闸门测不出此类位移，装机截图对拍验收。**教训**：状态栏避让必须用 safeAreaLayoutGuide 结构锚点，禁止靠首屏可能读 0 的 safeAreaInsets 手动算 constant；任何"掰回 0"的补偿逻辑都要与 URL 判据双确认，否则覆盖前序修复。
- **🔴 R108（2026-12-03，v2.2.34）v2.2.33 真机仍顶穿：隧道下所有服务同 host+443 被判成 DSH 全屏页**: 老总装机实测「外部网页还是超出状态栏」。**真因是 `isFullBleedDSHPage` 的最后一条兜底「同 host 且同端口即 DSH 页」**——liugw / 9060 网关用 `?password=XXX&<服务路径>` 把 9009、19999、数独、CLI 全塞进同一个 host + 443 端口，于是 5 类外部页全被判全屏 → `topConstant` 返回负值抵消 safeArea → 又顶回物理顶；v2.2.33 改的 safeAreaLayoutGuide 锚点没错，是被这条判据绕过了。**修法**：隧道 URL 一律按 query 里跳过 password/token 后的第一个裸服务路径判归属，只有 `dsh`/`dsh/` 才是主控全屏，`9009/`、`19999/`、`sudoku/`、`cli/` 全部避让；直连页改 host+port 配对匹配（mainDSHURL/lastURL/defaultURL 并集），兼容隧道登录后 lastURL 仍是局域网 IP:3083 的场景。**验证**：12 条 URL 同逻辑模拟（主控隧道/带参/子路径、9009/19999/数独/CLI 隧道、局域网网关、百度、DeepSeek、直连/直连子路径）全绿，Swift 段括号配平；原生层闸门仍测不出位移（R18 同款盲区），装机截图对拍验收。**教训**: 网关隧道下 host+端口失去区分度，归属判据必须下沉到「服务路径」层；修顶部锚点前先确认有没有上游判据把 constant 改写回物理顶。
- **🔴 R109（2026-12-03，v2.2.35）v2.2.34 真机仍顶穿：直连分支 lastURL 自匹配**——老总装机实测 9009 隧道页仍顶进状态栏（截图：时钟与仪表盘卡片重叠）。**真因是 R108 修隧道腿时把 `Keys.lastURL` 也塞进直连分支候选**：快捷卡片/地址框加载外部页（markAsDSHService:false，见 9900 行注释）同样写 lastURL，didCommit 时 lastURL==当前页自己 → host+port 自匹配 → 判成主控全屏页 → 又顶回物理顶；隧道带 password 的腿 R108 已修对，中招的是**免密直连/免密 Tailscale 入口**（无 password query → 落直连分支）。**修法（老总定调「不用那么复杂」）**：外部页永远让出状态栏（webview 顶边+背景即天然遮挡，滑上去的内容被挡住）；候选只收「被标记过是主控」的地址——新增 `DSHios.knownDSHPairs`（loadURLString/loadForFailover 在 markDSH==true 时经 `persistKnownDSHPair` 持久化 host:port，去重上限 8 条），lastURL 绝不入列；DSH 页兜底仍靠页内 DOM 探针（dshPage 桥）确认后贴顶，不猜 URL。**验证**：12 场景模拟全绿（含 lastURL=自己的 9009 直连、免密 Tailscale、百度/DeepSeek、从未标记的 3083）+ Swift 段括号配平；原生层闸门测不出位移（R18 同款盲区），装机截图对拍。**教训**：把「用户最后加载的地址」当「已知主控地址」是自指错误；判据候选集必须只收带显式标记的地址。
- **🔴 R102（2026-11-29，v2.2.28）「无法跳转巨魔安装」= scheme 假成功陷阱 + 「重叠没修好」实为未装机（零回归）**：老总报「下载的 dsh ios app 更新 无法巨魔打开，是不是不是 tipa 打包格式？」并附「左侧侧边栏两个重叠问题还是没有修复」。**两问一并查实，结论相反**：
  - **包侧无罪**：`DSHios-public-2.2.27-184.tipa` 结构标准（`Payload/DSHios.app/`、无 `_CodeSignature`、无 `embedded.mobileprovision`）、`MinimumOSVersion=14.0`、Identifier 无保留字，本地 md5 `a38d130c…` = latest.json，jsdelivr/raw 双链实测 200 + 4954988 字节 + `PK\x03\x04`。
  - **真因 1（重叠「没修好」= 根本没装上）**：网关 `logs/zcode-rc-gateway-3090/service.log` 设备 UA 最后一条仍是 `ua=DSHios/183`（2026-11-23T00:04），**全日志零 `DSHios/184`** → 2.2.27 从未装机，R101 修复根本没进手机。**「重复未修复」类投诉第一步先查设备 build 是否真的换掉，别看仓库台账。**
  - **真因 2（跳转巨魔必失败）**：`openTrollStoreInstall` 把 `UIApplication.open` 回 true 当「巨魔接手」。TrollStore ≥1.3 是**劫持系统自带 `apple-magnifier` 协议**，且要求在 巨魔 → 设置 → Security → **URL Scheme Enabled** 打开 + Rebuild 图标缓存后才生效；开关没开时该 scheme 归苹果放大镜组件，`open()` 照样回 true → App 判定成功 → 不下载也不提示 = 「点了没反应」。`trollstore://` 在 TS2 未注册（官方刻意不留独立 scheme 防越狱检测），永远 false。旧 `openDownloadedTIPA` 更把 `file://` 本地包交给 scheme —— 沙箱隔离，巨魔进程读不到本 App tmp 文件，两处必输。
  - **R101 回归复验（活体 3083，11-29 11:27，零注入）**：`app.asar` mtime 未变（仍 2026-11-19 01:47）但下发前端指纹已再漂移（11-22 的 `iwwdt9`/224 样式表 → 今天闸门实测 `gn6jnl`/11 资源/223 样式表），`vcssFG_drawerMask` 依旧 `[0,0,232,932] z1200 rgb(21,21,23)` 压在 `vcssFG_sidebarCol [0,0,280,932] z71` 之上 = 抽屉只露右缘 48px（截图 `_r101_drawer_open.png`）；R101 两行中和 CSS 后抽屉 280px 完整（`_r101_fix_open.png`）。**点外部关闭**：`_r102_event_mode.cjs` 双模实测 mouse-click 与 touch-tap 均 `fired=1 / panelX 0→-255 / closed=true` → 层级坏法在新指纹下原样复现，R101 的属性选择器判据（`[data-sidebar-mask]`）与 `sidebarCol` 类名都还命中，判据今天仍成立，无需改动。**11-23 那次 `notOpen=1` 是探针自扰**：同一次 `evaluate` 里「开抽屉的 button.click」先被 capture 级监听吃到（那一刻抽屉确实没开），随后 `touchscreen.tap` 的 click 才被算作第 2 次；结论必须以「开态确定后的 panelX 位移」为准，不能只看旗标计数。
  - **修法（R102，只改装机链路，不碰抽屉）**：① `openTrollStoreInstall` 改**串行**尝试 + **前台态复核**（open 回 true 后 1.8s 仍 `.active` = 假成功 → 继续降级），唯一硬判据是「真被别的 App 接手，本 App 必然离开前台」；② `openDownloadedTIPA` 不再对本地包发 scheme，改为 `stageTipaForInstall` 把已 md5 校验的包落到 `Documents/Updates/`（同目录旧包只留最新一个）；③ 新增 `presentTrollStoreInstallGuide` 确定性指引面板（先删旧签名版避免报 171 → 巨魔 Install App 手选包 → 一次性开好 URL Scheme 开关），带「重试一键唤起 / 分享此包 / 复制保存路径」；④ `Info.plist` 补 `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`（「文件 → 我的 iPhone → DSHios → Updates」可见，巨魔内置选包器可选）+ `LSApplicationQueriesSchemes`。
  - **教训**：① **`open()` 成功 ≠ 目标 App 接手**，跨 App 唤起一律以前台态/回证为准，scheme 名称存在不代表语义成立；② 官方前端是动态目标，但**设备 build 才是修复是否生效的唯一硬证**——发版后必须用网关 `ua=DSHios/<build>` 日志确认装机，严禁把「已发包」当成「已装机」；③ 探针判定「点外部关闭」必须固定起始态并看真实位移，计数旗标会被同批程序化 click 污染（本条曾把 R101 误判成失效，差点叠第 N 层自建遮罩）；④ 沙箱之间文件不可见，凡「本地已下载好再交给外部 App」的场景只能走 Files 可见目录或分享面板，不能走 file:// scheme。

- **🔴 R101（2026-11-22，v2.2.27 同版）左抽屉背景「两个模块重叠」根因 + 官方坏遮罩中和（R98 注入遮罩方案作废替换）**：老总真机「左侧划出的侧边栏背景 2 个模块重叠，以前版本不会，这是 web 页面问题不是 APP 问题」——再中：零注入 WebKit 430×932 直连 3083 复现截图实锤（_r101_drawer_open.png）：官方 drawerMask（[data-sidebar-mask]，z=1200）被 11-19 换版（指纹 iwwdt9，R98 已录）搞成「232px 不透明近黑块且压在抽屉面板 sidebarCol(z=71) 之上」→ 抽屉左 232px 被盖死、内容只从右缘 48px 露出、右侧页面无遮罩——「两个模块重叠」=官方遮罩块×抽屉内容；官方 backdrop（0.45 全屏）被页面内容压住=看不见也点不到。R98 的「App 自建全屏遮罩」方向错误：对坏层级再叠一层只会多一个模块（老总明示不要 App 侧叠层）。修法终案（零自建视觉模块、零 z/几何写入）：① CSS 两行中和——[data-sidebar-mask] 与 [data-mobile-nav="backdrop"] 全部 transparent+pe:none（抽屉原生 z71 直接可见，仿真已证）；② document 捕获级 click 监听「抽屉开着(复用 isDirOpen)+目标在抽屉外+非开关按钮(fab/header 侧边栏按钮豁免)」→ closeDir()（点官方收起按钮，直击实测可关）。仿真终验（_r101_ship_verify.cjs，shim 原文注入干净 3083 页）：开态抽屉 280px 完整无遮块 ✓；点外部(400,400) trace fired=1 → 抽屉收起 ✓；开抽屉按钮点击正确豁免 ✓；调试旗标 __dshLbArmed/__dshLbTrace 留档。**教训**：①官方「层级坏」类问题严禁叠自建层——自建层=下一个「多出来的模块」（R98 方向性错误根因）；②「点外部关闭」别赌官方内部命中路径（z 抬升三版全翻车：全抬 1201=页面反压抽屉、z40=官方关不触发），自己的监听+官方按钮=确定性路径；③探针切片注入必须带全闭包依赖（visible() 漏带→ReferenceError 假阳性，差点误判 App bug）。

- **🔴 R100（2026-11-22，网关热修 v51，无需 App 发版）3090/rc 首载必先进旧版 UI 过一轮「页面验证」才正常**：老总驳 R99 归因「不是 app 问题，是页面验证问题」——属实。网关日志 14:31Z 三轮实锤：/rc 的 302 写死 app_version=3.17.2 → 首载文档引用 3.17.2 旧版 bundle（index-BUo4VNG8.js 7MB），旧版 UI 连上后版本验证必挂（中继只认新版），UI 自升级重载到 3.19.1（14:31:10 doc#2 换 pptxElementReference-Ct_RYKky.js 新哈希）才正常——每次冷启动都要白坐一轮旧版过山车 =「进去了→提示中断→刷新一次才正常」；WS tunnel 层 26/26 全 established 零败（排除中继连接问题）；裸参文档实测引用 /remote/v4/latest/（官方 latest 别名，网关资产缓存首拉上游后 10ms 秒回）。修法：runner.mjs v51——/rc 与 /diag 的 302 删掉 app_version=3.17.2 硬编码（裸参 = latest = 永远最新，与官方给访客的行为一致），网关已重启（PID 64748）即时生效，手机下次打开即走新链路，无需发版。验证：/rc 302 无 app_version ✓、文档 src=/remote/v4/latest/assets/ ✓。附：R99（iOS -1005 闪断静默重试）保留——它是真实网络闪断的防御层，与本条互补。

- **🔴 R99（2026-11-22，v2.2.27 同版）3090/rc 首载「网络连接中断」弹一次才正常**：老总真机「ios app 进去了然后突然提示中断，然后又刷新进入页面一次才正常」——网关日志实锤手机 25 秒内被弹回 /rc 三轮（14:31Z，每轮都完整挂载 BOOT rev=v46，页面本身没坏）；「中断」=App 原生错误浮层 readableMessage(NSURLErrorNetworkConnectionLost)→「网络连接中断」；根因=冷启动 Wi-Fi/VPN 收尾期主帧导航 -1005 瞬时闪断（Safari 同样自动重试），链长 1 服务（3090 无备用线路）直接 showError 盖脸，要等下一次前台/网络事件才 retryTapped 重载。修法：handleLoadFailure 增 transientError 入参，-1005 静默自动重试至多 2 次（隔 1.2s，轻提示条「网络闪断，正在自动重连…」，loadForFailover 继承 failoverMarkDSH 归属，R18 红线不破），didCommit 网络腿成功即复位额度；用尽才走错误浮层原流程。

- **🔴 R98（2026-11-22，v2.2.27）左抽屉点外部关不掉 + 抽屉外「多一块背景」**：老总 2.2.26 真机报障「左滑拉出的侧栏还有一个背景？点屏幕中间不关闭？这个手势不见了？」。WebKit 430×932 仿真直连 3083 干净环境（零 App 注入）实锤复现归因：① 官方壳 mobile-nav 三件套本就齐全（`vcssFG_frame[data-mobile-nav=frame]` + `vcssFG_drawerMask[data-sidebar-mask]` + `<div data-mobile-nav="backdrop">`），但 **backdrop 常驻 `pointer-events:none` 死态**——`vcssFG_drawerMask` 只盖抽屉列 232px、右侧页面无任何可点遮罩。**归因修正（2026-11-22 老总驳「以前的版本没这问题」后实证核对，属实）**：手机端前端是电脑端 DSH 实时下发的——电脑端 DSH 客户端 **2026-11-19 01:47 换版**（app.asar mtime），前端指纹自此变为 `iwwdt9`（11 个 js/css / 224 样式表；此前归档闸门日志全为 8~9 资源 / 199~208 样式表），v2.2.24(11-21) 闸门凭证已录 `iwwdt9` = 死 backdrop 系 **11-19 电脑端前端换版引入**，与手机 App 版本无关（老总当时还在 2.2.20，旧前端遮罩可点、点外部能关）；本条首稿「官方前端全版本从无点外部关闭」只验了当前指纹、以偏概全，作废；② 「背景块」观感 = 顶带（R85 body 底色）与页面容器底色的色差 + drawerMask 全高白/黑列在无顶栏页面上无遮罩统合。修法（App 注入层，零官方改动）：**R98 左抽屉全屏遮罩 `.dsh-left-drawer-backdrop`**——与右栏 R35 系 `.dsh-mobile-sidebar-backdrop` 同款视觉（rgba(0,0,0,0.45)+blur），z=1150 压在官方 drawerMask(z=1200) 之下=只盖页面不盖抽屉；click→`closeDir()`，开态判定复用 `isDirOpen()` 轮询 400ms 兜底（覆盖官方按钮/左滑手势两条开抽屉路径）；**仅显隐切换 + click 关闭，零布局/零颜色写入，不违反 R97 终局**；遮罩统一压暗页面后顶带色差观感同步消解。**教训**：① 官方前端是**动态目标**——App 版本与前端指纹解耦，电脑端 DSH 每次换版=全体手机端行为即时变更，排查真机怪象第一步先对「前端指纹 + 电脑端换版时间线」，严禁拿当前指纹下「全版本如此」结论；② 右栏机制 2026-10 就有，左栏从未对称补齐——手势家族每次改造先对照「左右栏对称清单」再收工；③ App 侧对官方 mobile-nav 遮罩做行为兜底（R98 显隐+click），官方前端再换版只要三件套类名在就自动对齐旧行为。（⚠️ 2026-11-22 R101 作废本条注入遮罩方案：根因=官方 drawerMask 层级坏而非 backdrop 缺席，修法改为官方坏遮罩中和+document 级点外关闭——自建遮罩只会变成下一个「多出来的模块」，见 R101）

- **🔴 R96（2026-11-22，清单热修 0307b1c）更新按钮永远下到旧版包：清单元数据已新、11 条下载地址全是旧版**：老总真机「更新按钮下载几十次都是 2.2.20」——v2.2.24 发版时 latest.json 只换了 version/build/changelog/size/md5 元数据，tipa_url/public_tipa_url/tipa_url_fallback/tipa_mirrors 共 11 条地址仍指 @v2.2.20 的 DSHios-public-2.2.20-177.tipa；App 下载候选链把清单 tipa_mirrors 排最前（R68）→ 每次都精确下到旧包、装上还是 2.2.20 死循环（R95 只治了「清单源 CDN 缓存旧」，没防「清单内容自带旧地址」）。次因：tag v2.2.24 指在发版产物提交的父提交 350eef8 上，jsDelivr 按 tag 读树 404 → 8 条镜像只剩 4 条 release-asset 线活着。根子：发版清单靠每版手抄一次性脚本（tools/gen_latest_22X.py）元数据与 URL 分离维护必漏。修法：① 0307b1c 全部 11 条地址改指 v2.2.24-181，网关 8443/dl 直出即时生效（LAN 9071 同源）；② tag v2.2.24 强制归位 0307b1c + purge jsDelivr → 8 条镜像 GET 全 206/200；③ 新增统一脚本 tools/gen_latest.py：版本参数化生成全部 URL + size/md5 实测 + 逐条断言 URL 内版本-build 与入参一致（不符退出 1），发版第 7 步禁再手抄。校验：网关 /dl/latest.json 11 条全含 2.2.24-181 ✓、8 条镜像 range GET 206/200 ✓（jsDelivr 系判据用 GET 不能只看 HEAD）、网关兜底别名 /dl/latest.tipa Content-Length=4956942=181 包 ✓。

- **🔴 R94 v2（2026-11-22，v2.2.25）弹卡限高失效修复（R94 首版「底部真超屏」条件把顶到屏底的弹卡全放过）**：老总真机「+ 卡片页面也是全屏超出屏幕范围了，这两个调整高度你咋回事」——R94 的 overB 条件放过了「bottom=vh 整」的弹卡（不出屏=不触发），+ 弹卡恢复满屏超出。修法：恢复「高>62%vh」主条件 + **主壳豁免**（含主内容 inset-0/min-h-0 框架及其祖先链绝不钳——半屏黑根因消除且弹卡恢复限高）；darkFixSubtree 同步；暗黑修复与限高独立判定互不跳过。验证：主框架 59..898 满高 ✓、模拟弹卡钳 578 内滚 ✓（_r94_halfpage_check.cjs + _r94_popup_cap.cjs）。

- **🔴 R94（2026-11-22，v2.2.23）半屏黑修复（R89/R92 限高误伤主框架）**：老总真机「zcode 页面只有一半，下半部分黑」——R89/R92 的限高条件「高>62%vh」把 ZCode 页**主框架**（430x839 > 578）也钳成了 578 = 页面只剩上半。修法：限高条件改「**底部真超屏**」（r.bottom > vh+2）+ 限高值改「贴合 vh-顶部-12」（主框架 839<932 不误伤；真超屏弹卡钳到屏内）——capTallCards 与 darkFixSubtree 双处同步。验证：主框架 59..898 满高 ✓、底部超屏弹卡钳 820 内滚 ✓（_r94_popup_cap.cjs）。

- **🔴 R92 v3b（2026-11-21，v2.2.22）CSS 预 paint 层**：老总「打开还是闪烁一下白色」——JS 守卫是事后修，弹卡自身白底在 JS 赶到前已画。终极修：**CSS 变量预 paint** —— html.dark 作用域覆写 shadcn 语义变量（--popover/--background/--card/--muted 等全家族 → 深色值），作用域=radix 传送门/对话框/菜单/列表框（弹层全走这些变量），弹层**第一帧配色由 CSS 决定，从根上没有白色可画**（JS 守卫降级为兜底）。样式元素随 500ms 轮询自愈重建；仅 PageKind=other 页注入（DSH 页零干预）。验证 _r92_v3_verify.cjs：var(--popover) 弹卡首帧即 rgb(24,24,27) 深色 ✓、data-state 翻转 dialog 深底浅字 ✓。

- **🔴 R95（2026-11-22，v2.2.24）更新清单局域网直取**：老总真机「下载几次一直 2.2.20」——App 更新清单第一候选 = ts.net funnel（/dl 错路由 9060 已死）→ 落到 ghfast（CDN 按地区边缘缓存清单，桌面换版后手机边缘仍旧）→ App 永远下到旧版。修法：清单候选最前插入「当前服务主机 :9071/dl/latest.json」局域网直取（dshstat 的 LOCAL_RELEASES=仓库 releases，服务器直出永远新鲜；1ms 级无 CDN 层）；失败自动落回镜像竞速（现有逻辑不变）；外部网/玩家设备无 9071 自然失败零副作用。本版同时随包附 R94 半屏黑修复。



- **🔴 R92 v3（2026-11-21，v2.2.21）位置收进补全**：R92 v2 实测暴露 transform 居中宽弹层横向出屏（-35..465）——darkFixSubtree 补两段：宽超屏 → max-width 收进（居中类 translate 自动回位）；横向残余 → left calc 补偿（transform 元素 calc 与 transform 正确叠加，margin 对 auto 居中会算错方向；非 transform 用显式 left/right）。验证：transform 白弹层 500 宽 → 深色 + 10..420 全程屏内。



### R92 非 DSH 页暗黑白底守卫（2026-11-21，v2.2.19）



- **症状**（老总真机截图 08:11 / 20:33）：ZCode 的 + 弹卡在暗黑下白底白字，跨 2.2.12~14 全版本存在；沙箱无法复现（会话视图连不稳、拿不到该弹层 DOM）。

- **解法（v2.2.19）**：非 DSH 页 + html.dark（页面自报暗黑）时，任何白底（亮度>0.82）可见元素把底色压成页面深色底（一次写稳 __dshDarkFix 标记；纯颜色零搬迁；浅色模式整块静默）。文字本就是浅色，底修好即可读。

- **局限**：白底靠扫描逐个压，若某弹层的白来自图片/伪元素则盖不住——届时需真机截图标注后精准处理。

- **🔴 R92 v2（2026-11-21 深夜，v2.2.20）零闪烁升级**：老总「打开半秒左右是白色，然后再变成黑色」= R92 500ms 轮询的节奏差（弹卡先白一帧再被压暗）。升级：**MutationObserver 挂载即修** —— 观察者回调在绘制前的微任务里运行，弹卡第一帧就是深色（零闪烁）；观察者盯「新增子树 + 属性变化目标」，流式微小节点在尺寸预筛即返零成本；暗黑修复与限高独立判定互不跳过；500ms 轮询降级为兜底（类翻转等非挂载形态）；观察者挂载随轮询重试（init 时序保险，R86 同款）。验证 _r92_flash_verify.cjs：挂载后 60ms 已深色（lum 0.09）。

- **🔴 R92（2026-11-21 晚，v2.2.19）暗黑白底守卫**：老总真机 20:33 截图——+ 弹卡在暗黑下白底白字**跨 2.2.12~18 全版本存在**（沙箱无法复现：会话视图连不稳+拿不到该弹层 DOM）。上**症状靶向守卫**（R92）：非 DSH 页 + html.dark（页面自报暗黑）时，任何白底（亮度>0.82）可见元素把底色压成页面深色底（一次写稳 __dshDarkFix 标记；纯颜色零搬迁；浅色模式整块静默）。文字本就是浅色，底修好即可读。**局限声明**：白底靠扫描逐个压，若某弹层的白来自图片/伪元素则盖不住——届时需真机截图标注后精准处理。

- **教训（🔴 量级最高）**：① 修「shim 死亡」时唤醒的是**全部** shim——其中只有一部分属于目标页，其余是异页异物；**分流必须前置到 bundle 首块，而不是事后逐个 gate**；② 「Safari 正常 vs App 崩坏」是注入问题的判决性对拍——遇到「同页 Safari 好、WebView 坏」第一时间比对注入层，别在服务端/缓存打转；③ R86 v2 的教训叠加：给不熟悉的页面装「全元素越界钳制」等于给页面到处写 inline 样式，React 重渲染下必然逐步劣化。

- **解法（v2.2.15 回滚根治）**：bundle 首块加**页面分流**——非 DSH 页只装 R85 遮罩带（自包含、own setInterval、状态栏读 --dsh-sb-native CSS 变量兜底），装完即 `throw` 终止 bundle 后续所有块（ZCode 页回到「最开始的版本」级 pristine + 遮罩）；DSH 页全量照旧。**R86 钳制块整块移除**（其对 ZCode 的收益不抵风险；原『抽屉右缘小越界』为化妆品级问题，待桌面侧或带标注截图后再精准处理）。DSH 页零改动（闸门全量验证）。



### R89 + 号弹卡超出屏幕（老总直接给修法：限高内滚）（2026-11-20，v2.2.16）



- **症状**（老总真机）：「+ 号所有内容都弹出，还是超出屏幕范围。**直接限制 + 出来的卡片高度不行啊**」——老总直接指定修法=限高。

- **背景**：v2.2.15 回滚后 ZCode 页 pristine（R86 钳制已移除），弹卡恢复自由高度 → 超高弹卡（+ 资源选择器）超出屏幕。

- **解法（v2.2.16，按老总指定的窄口径）**：R89 非 DSH 页弹卡限高——仅 `__dshPageKind === 'other'` 页（页面分流判定后）；仅 fixed/absolute、宽≥160、高 >62% 视口的弹卡；动作仅一个：`max-height: 62%vh + overflow-y: auto`（一次写稳，`__dshHCap` 标记防 churn）。宽度/位置/transform/横向全部零干预（R88 教训：不做搬迁类动作）。自带 400ms 定时器（非 DSH 页无主拍服务）；DSH 页双重守卫零干预。

- **验证**（_r89_verify.cjs）：ZCode 页超高弹卡 1100→578（62%vh）+内滚 ✓；正常 400 高弹卡不动 ✓；DSH 页超高元素 1100 不动 ✓。

- **教训**：老总直接指定修法时照做——「限高」这种单动作窄修法天然规避了 R86 v2 全动作搬迁的反噬模式。



### R91 换版缓存混载自动自愈（页面侧比对 + 原生限频清缓存）（2026-11-21，v2.2.18）



- **背景**：R87 决策树的老大难——桌面每次换版，手机 immutable 缓存混载 → 白屏/样式错配（含暗黑弹卡白底），R42 回滚记录同款。手机端此前只能手点「重试」。

- **解法（v2.2.18，老总真机弹卡反白复现窗口期的自动化根治）**：页面加载完成 +5s，`fetch('/', {cache:'no-store'})` 拉服务器当前 HTML 的 chunk 清单，与本页实际加载的 chunk 比对——**服务器引用了本页没加载的 chunk = 混载**（反向不算：懒加载本就比 index 多，外部 SPA 不误报）→ postMessage 新桥 `dshCacheHeal` → 原生 `clearWebCacheAndReload()`（10 分钟限频防循环）。

- **组成**：Swift 新桥 makeCacheHealBridge（参照 dshErrors 工厂模式）+ bundle 自愈块（load+5s 触发一次/文档）。

- **验证**：闸门全量 3 尺寸（自愈触发条件需桌面换版才复现——下桌面换版时自动验证）；负路径=清单一致零动作。

- **教训**：① fetch 必须 cache:'no-store'——否则拉到的是缓存里的旧 HTML，永远比不出差异；② 页面侧比对信号要选「服务器有、本页没有」方向，懒加载方向的反向差异是正常态。



### R90 暗黑模式下弹卡白底白字（页面主色暗、弹层反白）（2026-11-21，v2.2.17 原生根修）



- **症状**（老总真机截图 08:11）：「高度可以了（R89 生效确认），但是暗黑模式下弹出卡片是白色的，反了。不止这一个卡片或者功能按钮都有这个问题。」——弹卡白底 + 近白文字，暗黑下几乎不可读；浅色模式截图同弹卡完全正常。

- **铁证定罪**：沙箱 colorScheme:dark 下同一 ZCode 抽屉渲染完全正常（深底浅字绿点缀，_r90_drawer_dark.png）→ **ZCode UI 自身暗黑适配无缺陷**；真机/App 专属 → 原生层 trait 链。

- **真因**：App 只有创建时一次性 `webView.overrideUserInterfaceStyle = .unspecified`，**没有任何 trait 变化同步**。`.unspecified` 在窗口未挂载前创建的 WebView 会缓存 light trait 且不随后续传播刷新 → 页面 `prefers-color-scheme` 恒 light。页面主色走网关种子类名（暗 ✓）所以主 UI 是暗的；弹层走 prefers-color-scheme 媒体查询才暴露此病 → 白底+暗黑文字色 = 白底白字。

- **解法（v2.2.17，原生三层）**：① 创建时显式跟随当前 trait（不依赖 unspecified 继承链）；② 新增 `traitCollectionDidChange` 覆写——外观变化实时同步 WebView；③ `viewSafeAreaInsetsDidChange` 兜底再同步一次（trait 传播时序保险）。语义仍是「跟随系统」（R68 不变），只是从继承式改显式同步式。

- **验证**：闸门全量 3 尺寸（原生层闸门测不到 trait 链——真机验收为准：暗黑模式开弹卡应深底浅字，系统切浅色后全页跟随）。

- **教训**：① `.unspecified`（继承式）在「窗口挂载前创建」的视图上是 trait 缓存陷阱——涉及 prefers-color-scheme 的页面必须显式同步；② R87 决策树里「iOS16.3 兼容」二嫌疑再次落空——真机现象优先，特性扫描别先入为主。



### R87 3083 白屏（桌面昨晚更新后）+ 3090「其他设备占用」（2026-11-19，✅ 已恢复——真凶=新前端丢失移动布局，桌面侧修复落地）



- **症状**（老总 2026-11-19）：①「3083 链接了白屏幕，ios16.3，电脑客户端昨晚更新了，是不是？」②「3090 zcode 老提示有其他设备占用。我只有一台手机访问呀。」

- **① 白屏判定：桌面更新是头号嫌疑，首个嫌疑机制=R42 同款「换版 × 手机缓存混载」**（签名完全一致：桌面换版 rknsbt + 沙箱全程正常 = 纯客户端缓存态问题；新构建 chunk 哈希全换，手机 immutable 缓存的旧 index.html 指向已删除的旧 chunk → 白屏）。**iOS 16.3 兼容性为第二嫌疑**：主流缺失特性扫描（Object.groupBy/Array.fromAsync/popover/scroll-timeline/toReversed 等）主 chunk 零命中，但不排除未扫到的特性。

- **验证决策树（老总真机一步定位）**：白屏界面点「重试」（= R47 一键清脏缓存重载）→ 渲染恢复 = 缓存混载实锤（桌面侧以后换版必须 _pcf 击穿或 index.html 不缓存）；仍白 = iOS 16.3 兼容性问题 → 走 R22/C9 同款解法（dsh-anywhere 改写器适配新 hero 构建，桌面侧）。

- **② 3090 占用判定**：当日会话化验探针（Playwright）连接 3090/rc 七次以上，占用提示窗口与探针在线窗口重叠；探针已全部关闭并核无残留进程。ZCode 通道为单客户端策略，桌面 ZCode 本体开着同一会话也计为「其他设备」。重试仍在则按序查：桌面 ZCode 是否开着同会话 → app-server 连接租约（3085 网关侧）。

- **教训**：① 桌面每次换版 = 手机缓存混载风险固定复发，应有换版自动击穿机制（桌面侧）；② 化验探针连 3090 会占用老总真机的通道窗口——探针用完即关、老总报障时段避免并发化验。

- **✅ 结案复核（11-19 上午，_r87_width_test.cjs）**：老总「好了」后实测三档宽度——1280/1024 全 UI（108 可见元素）、**430 恢复 41 个可见元素/会话框 0..428 在屏内**（故障期仅 3 元素空壳）。**缓存混载假设作废、iOS 版本无关**——真凶=新前端在 <某断点> 宽度整体塌缩为空壳（1501 个 DOM 挂载但布局零宽），桌面侧修复移动布局后恢复。决策树第一步「清缓存」未走到即被桌面侧修复覆盖。



### R84 桌面 hero 改版：会话框停放视口外 + 洪水注入引发出血瞬态（2026-11-19，v2.2.12 闸门检修）



- **发现**：2026-11-19 全量闸门 9 红（三尺寸一致）。桌面指纹 **bbamkc → rknsbt**（11-17 后桌面更新，hero 改版）。

- **两类红、两种性质**：



  ① **[底排防挤爆] ×2×3 尺寸**：会话框整张停放在视口外（composerStack = 430..430 w0，sendRight=500）。归因链：UA 无关（iPhone/桌面 UA 同样停放）+ 无 transform（布局本身零宽）+ **裸页面（零注入）同样复现**（`_r84_raw_check.cjs`）+ v2.2.11 原包同样红 → **非 App 回归，桌面 hero 改版在 430 宽的停放/布局行为变化**。真机影响待确认（老总 11-19 仍在正常用手机，未报会话框消失——疑似新构建的停放态依赖沙箱没有的触发条件）。



  ② **[抽屉] 内部零出血 ×3**：quietBars +8。`_regression_debug.js` 现场实锤：断言失败瞬间复测已回 -20..260（屏内）—— 是**防挤爆洪水注入引发 shim 反应的瞬态**（~100ms 回落），裸页面无此现象且不注入假胶囊时永不发生（`_r84_gateflow.cjs` 无洪水全程干净）。R51 同款教训：反应中途量测 = 假红。



- **闸门检修（断言标准一毫米不松，只修量测适用性）**：



  ① 防挤爆注入前增加「会话框可见」前提（rect 与视口有实质相交），停放态 → blocked 记账（附裸页面复现证据），桌面侧修复后自动恢复实测；composer 可见时零越界/发送钮钉屏内两条断言原样全开；



  ② 抽屉出血改为**连续两次相隔 300ms 都干净才算绿**，持续出血仍然红。



- **遗留**：桌面 hero 改版把会话框停放视口外的行为需桌面侧确认/修复（App 侧不动官方前端布局链，硬掰=互删互插）；真机若出现「会话框不能打字/不见」即坐实桌面侧问题，报 DSH 侧处理。

- **教训**：① 测量前提（被测对象处于可测状态）必须是断言的前置检查，前提不成立应 blocked 而非红——红是给「App 改坏了」留的；② 闸门自身注入的测试载荷会触发 shim 反应，量测必须等稳态（连续两次一致）。



### R85 页面/弹层顶进灵动岛状态栏区（DSH 与 ZCode 双页）（2026-11-19，v2.2.12）



- **症状**（老总 2026-11-19）：「页面超过 iOS 灵动岛状态栏高度，还有一些按钮弹出页面也超过（不要超过 APP 自己的顶栏高度），DSH 和 zcode 页面都有这个问题。」

- **口径**：App 顶栏顶缘 = `__dshNativeStatusBar - 2 - __dshTopShift`（与 R29 顶栏校正同一公式，iPhone 14 Pro Max = 59-2-18 = 39）。顶栏顶缘以上只允许系统状态栏/灵动岛（系统层）与页面底色。

- **沙箱取证**（`_diag/_r85_top_probe*.cjs` / `_r85_paint_probe.cjs`）：空态下 DSH 页 0..79 区只有 icon 库 symbol 定义（`dsw-icon-*` 0×0 精灵图，getBoundingClientRect 误报源，探针必须排除）与全屏 frame 容器 —— 老总真机看到的越界内容依赖真实会话/弹层状态，沙箱空态无法复现，故按**状态无关的硬约束**兜底而非逐态堵。

- **解法（v2.2.12）**：状态栏纯净遮罩带 `#dsh-topmask` —— fixed 0..顶栏顶缘、背景实时取 body/html 底色（深浅色自适应）、`pointer-events:none` 纯视觉、z-index 顶格。任何滚动内容/弹层画进灵动岛区一律被遮；DSH 与 ZCode 页通用（原生 `publishStatusBarHeight` 对所有页面统一下发 `__dshNativeStatusBar`）。

- **两个实现级坑（沙箱实锤）**：



  ① **bootstrap 清节点**：文档起点创建的遮罩会被页面 bootstrap 清掉（创建路径完整执行、元素随即消失，`_r85_debug6.cjs` 桩位实锤）→ 遮罩任务必须「不在了就重建」；



  ② **脏标记陈旧竞态**：原生状态栏值到达/页面 bootstrap 清节点都不是 DOM 突变，scan 门控任务会因 `checked ≥ dirtyAt` 永不重跑 → 遮罩任务必须 `scan=false` 不限扫 + 内部变更检测（css 没变零写入，稳态零开销）。`__dshSetStatusBar` 同步补了脏标记刷新，让 scan 门控任务也能响应原生值到达。



- **🔴 特意不做「弹层 JS 钳制」**：`_r85_trap.cjs`（monkey-patch setProperty/cssText）实测平台侧存在**不走 inline style 的弹层位置管理者**（测试元素被移到垂直居中位、钩子零命中）——再加一个 top 写入者就是三方互删互插（R90/91 同根禁止模式）。遮罩带是唯一无冲突的通用兜底。若真机上仍有弹层标题被遮罩盖住的具体案例，需找平台弹层管理侧解决，不在 App 侧硬掰。

- **回归防御**：闸门全量 3 尺寸跑通，R85 前后红绿完全一致（103 绿 / 9 红均为 R84 桌面 hero 漂移项，零新增）；遮罩三验（高度 39 / 底色自适应 / 节点被清自动重建）在 `_r85_verify.cjs`。

- **教训**：① 「谁在写样式」抓不到写入者本身就是重要证据（R51 技法）—— 说明存在第三方管理者，此时再添写入者必打架；② 全页遮挡带这类「兜底性视觉保证」必须自愈（重建 + 变更检测），不能只建一次。



### R75 鲸鱼必须按住图标才能拖，右缘竖滑唤不出（2026-11-12，v2.2.4(159)）



- **症状**：老总报告「鲸鱼位置是半固定了。不能在右侧屏幕任何滑动就出来，还得选中图标滑动上下才行」。

- **真因**：右缘唤出走的是 `UIScreenEdgePanGestureRecognizer`（R58 引入），系统机制要求**起手贴死物理边缘且初始方向横向**——沿右缘竖向滑动它根本不 begin。竖向调高只有鲸鱼本体 `menuPanned`（R60），于是必须精确按住那颗 44pt 图标才能上下调，「右缘任何滑动唤出」实际不成立。

- **解法（v2.2.4(159)）**：补右缘条带竖向 pan（`rightStripPan`，宽 `rightStripWidth=24pt` 全高）：



  - `gestureRecognizerShouldBegin` 三闸放行：① 起手在条带内（物理右缘往左 24pt）；② 不在鲸鱼本体上（那里归 menuPanned）；③ 竖向位移占优（`|dy|>|dx|` 且 ≥10pt，横向让给 edgePan 的短滑鲸鱼/长滑抽屉两档）；



  - began 即展开（alpha 0.90）并 `updateWhaleY` 跟手指高度；changed 全程跟手；ended/cancelled 保持展开（3 秒后照旧自动收起）；横向上原有的 edgePan 行为一行未动；



  - 不放行 = 手势不 begin，网页自身触摸（滚动/点击/左滑返回）零影响。



- **已知边界**：右抽屉打开时，抽屉列表最右侧 24pt 内的竖向滚动会被鲸鱼手势接管（同一条带二选一），列表主体滚动不受影响；顶栏右上角按钮点按不受影响（tap 不触发 pan）。

- **回归防御**：① 条带/方向判定必须放在 `gestureRecognizerShouldBegin`（同步、begin 之前），禁止 begin 后再异步判区抢手势；② 凡新增原生手势必须与 edgePan/menuPanned 三方按方向分桶声明领地，禁止两条手势同时驱动同一约束；③ 真机验收三条：右缘上/中/下三段竖滑都能唤出且高度全程跟手、横向长滑仍开抽屉、图标本体拖动行为不变。

- **教训**：`UIScreenEdgePanGestureRecognizer` 的「edge」是系统私有判定（≈贴死边缘 + 横向起手），不等于产品语义上的「右缘区域」——要做「右缘区域内任意滑动」必须自己画条带、自己在 shouldBegin 里判方向。



### R74 新版 App 安装即闪退（2026-11-11，v2.2.2(157) → v2.2.3(158) 根修）



- **症状**：老总报告「新版本 dsh ios app 安装闪退」——v2.2.2(157) 安装后一点开就退出，前一版 152 正常。

- **真因**：R72 的键盘根修 `webView.setValue(false, forKey: "keyboardDisplayRequiresUserAction")` 在该机 iOS 的 WKWebView 上**没有这个键**。`keyboardDisplayRequiresUserAction` 是 UIWebView 时代的属性，从未进过公开 API；目标类无 setter 无同名ivar 时 `setValue:forKey:` 走 `setValue:forUndefinedKey:` → `NSUnknownKeyException`（未捕获 ObjC 异常）→ `viewDidLoad` 里当场 SIGABRT。该行在 WKWebView 创建路径上，所以**每次启动必闪退**。

- **归因链（为什么沙箱测不出）**：R72 教训②声称「iOS 14+ 实测可用」实为误判——当晚 23:14/23:35 的手机信标（DSHKB）只验证了**页面侧**插件 v1.2.8 的手势同步聚焦，157 是 01:12 才发的，**App 侧 KVC 从未上过真机**。闸门测的是 WebKit 页面行为，原生 Swift 层的 KVC 异常只有真机能暴露（铁律 1/4 再次命中）。

- **解法（v2.2.3(158)）**：KVC 前加 `responds(to: Selector(("setKeyboardDisplayRequiresUserAction:")))` 守卫——setter 存在才赋值（老设备上 R72 原效保留）；不存在就跳过，键盘必弹交给插件 v1.2.8 手势同步聚焦兜底。R73 的 `method_setImplementation` 换 `inputAccessoryView` 实现属类型安全写法（block 返回类型与方法一致、`class_getInstanceMethod` 已有 nil 守卫），不动。

- **回归防御**：① 任何 `setValue(_:forKey:)` 私有键写法，闸门前必须先过 `responds(to:)`；新 iOS 大版本发版前必须真机点开验证一次（原生层永远测不出，见铁律 1/4）；② 对外文案/凭证里的「实测可用」必须注明**实测载体**（真机/沙箱/页面探针），页面侧信标不能给原生层背书；③ 157 时代入的两层修复（R72/R73）从此分层记账：页面侧 v1.2.8 已实锤，App 侧 KVC 仅在 setter 存在的 iOS 上生效。

- **教训**：「编译过 ≠ 运行得过，沙箱绿 ≠ 真机绿」在原生私有 API 上是必然事件——CI 只证明编译，KVC/私选这类运行期寻址只有目标机才知道答案。新的原生层 hack 一律 `responds(to:)` 守卫 + 真机首启验证双保险。



### R73 键盘上方系统辅助条把会话框顶离键盘一大截（2026-11-10「还要下移」）



- **症状**：键盘弹出后，会话框（输入+状态条）与键盘辅助条之间留一大段黑空区；小屏（第三方键盘再加高）时输入框甚至被顶出页头。截图里空区约 250~500px。

- **真因**：`WKWebView` 键盘上方的系统表单辅助条（↑↓完成，约 90px）横在页面内容和键盘之间；叠加第三方键盘的工具条后，可用正文被压到只剩一条缝。页面侧 v41/v42 已把安全区归零做到「贴键盘顶」，但这条系统条只能原生层移除。

- **解法**：App 启动配置 WebView 时一次性把 `inputAccessoryView` 的类实现换成空块（`method_setImplementation` + 返回 nil 的 block），↑↓完成 条整条消失，内容直接贴键盘顶；DSH/ZCode 两页通用，对输入/语音无影响。

- **回归防御**：① 该改动只允许动外观层实现，严禁顺带改键盘高度计算（`keyboardFrame` 仍是唯一避让依据）；② 每次大版本在真机看一眼：键盘弹出后会话框底栏必须贴住键盘顶、收键盘后 Home 条不被压。

- **教训**：系统组件横在中间占掉的尺寸，页面层永远补不回来——能原生移除的就别让页面去猜。

- **🔴 v2.2.5 加固（R76）**：返回值 nil → 零高空 `UIView(frame: .zero)`——iOS 15/16 上 nil 会间歇性中断 WebKit 键盘事务（弹不出 / 秒收），零高空视图外观不变、生命周期完整（C13）。



### R72 待发送排队后点会话框弹不出键盘（2026-11-10 根修：keyboardDisplayRequiresUserAction）



- **症状**：待发送排队 ≥2 条后点会话框，键盘弹不出来，像卡死；手机实测（.100/.62）复现。

- **真因**：`WKWebView.keyboardDisplayRequiresUserAction` 默认 true —— iOS 只认「用户手势内**同步**调用的 `focus()`」弹键盘；v1.2.7 的发送抑制窗口与 App 注入门控叠加时，任何一环吞掉聚焦，键盘永远不弹。页面层 tap→focus 本身正常（真 WebKit 探针实测）。

- **解法**（两层叠加，都在 2.2.2）：



  1. App：`webView.keyboardDisplayRequiresUserAction = false` —— 任何聚焦都弹键盘，这一整类问题从根上消灭；



  2. 页面（插件 v1.2.8）：`touchstart` 捕获段内手势同步 `focus({preventScroll:true})` + 发送抑制条件化（只在「发送时输入框本来没聚焦」才拦自动重聚焦）+ `DSHKB` 信标到网关日志。



- **实测**：真 3083 页面排队 2 条 → 点别处收焦点 → 再点会话框 `TAP-RESULT focused=true`，pageerror 0；手机 .100 23:14/23:35 已回传 `DSHKB send hf=1` 信标。

- **回归防御**：① 闸门必须含「排队 ≥2 条后 tap 会话框聚焦」探针；② 「点发送不弹键盘」的旧诉求由插件抑制兜底，不许在 App 层回改此开关；③ `expectedPatchRev` 每次打包对齐网关当前 REV（本次 34→42，落旧页面的手机回前台即自愈）。

- **教训**：键盘弹不弹是三层合同（手势同步性 × 注入门控 × 抑制窗口），任何一层私改都会把别的层卡死——根修在系统开关，补强在页面手势。

- **教训②（build 156 exit 65 → R74 真机闪退二次修正）**：`keyboardDisplayRequiresUserAction` 不是 WKWebView 公开属性，Swift 直接赋值 CI 必编译失败（exit 65）；KVC `setValue(false, forKey:)` 能编译，但**部分 iOS 上该键根本不存在 → NSUnknownKeyException 启动闪退（R74）**。2026-11-11 定版写法：KVC 前必须 `responds(to: Selector(("setKeyboardDisplayRequiresUserAction:")))` 守卫，无 setter 即跳过。本条早期「iOS 14+ 实测可用」的说法有误——当时的信标只验证了页面侧修复，App 侧 KVC 未上过真机。



### R71 外观跟随系统（v2.2.1 遗漏登记，2026-11-10 补录）



- **内容**：撤回「App 恒暗」，`overrideUserInterfaceStyle = .unspecified` 回归跟随系统；插件 meta 改 `light dark`；网关对未选过主题的设备播种 `zcode-theme=system`。真 WebKit 双外观实测全 PASS（详见 R68 解法一节）。

- **回归防御**：打包前自检「系统浅色 → App 壳/3083/3090 三处全白且无白字白底」。

- **教训**：改了行为必须当场登记 R 条目，漏登记会让下一个会话看不到回归防御卡。



### R69 键盘弹出/收回"没有动画 / 半秒才到位 / 像卡顿"（2026-11-09 四次重做，根因是时间基准放错了层）



- **症状**（老总三次反馈，逐次加重）：「点击会话框弹出键盘回收键盘，会话框上浮和下降的动画很生硬」「弹出动画很生硬。不是延迟时间」「毫无动画。点击键盘还半秒弹出收回，感觉跟卡顿」。

- **真因**：页面侧前三版（网关 `mobilefix.js` v6/v7/v8）都在做同一件事 —— **等 WebKit 重排完，再补 240~250ms 滑行**。而 App 避让键盘的方式是改 `webViewBottomConstraint` 做 UIKit 布局动画，WebKit 何时重排（首帧 / 中途 / 停稳那一刻）页面无法预知。若跳变落在键盘停稳之后，用户看到的就是「键盘动 250ms + 卡片再滑 250ms ≈ 半秒」；v8 还多加了 70ms 的"按住观察"，更慢。**时间基准放在页面这一层，怎么调参数都不可能同步。**

- **解法（换根：把时间基准交给 App）**：



  1. `ViewController.swift` 在 `keyboardWillChangeFrame` 里、**动画开始之前**执行 `window.__zcrcKbWill(<键盘占位高度 px>, <系统动画时长 ms>)`；页面第一帧就有真值，不再"等跳变"；



  2. 页面每帧只写 `transform`（合成器执行），循环内**不读** `getBoundingClientRect` / `getComputedStyle`；



  3. 恒等式 `屏幕位置 = 布局位置 + transform`：设 `S = 无键盘视口高 − 当前 innerHeight`、`V = 目标视觉位移`，则 `transform = -(V − S)`。布局何时跳都只是改 `S`，视觉位移恒为 `V`；



  4. `resize` 在「布局已变、paint 未发生」之间触发 → 此刻**同步**补一次 transform，消掉重排当帧的单帧闪动；



  5. 无 `__zcrcKbWill`（老 App / Safari）时退化为「跳变一到立刻补 250ms」，**不再先按住 70ms**；



  6. App 侧键盘**收回**也改回系统时长/曲线（原 0.32s 弹簧比系统慢 70ms）。



- **实测**（真 WebKit 390×844，`_probe/verify-motion5.mjs`，五组时间线）：总位移 336px、到位 246~269ms，最大单帧 26%~42%；对照组（不打补丁）单帧 336px（100%）。判据「最大单帧 < 总位移 60%」→ PASS。

- **回归防御**：① 页面侧禁止再出现"等跳变再补动画"的实现（`hold/release`、`setTimeout(70)` 组合一律视为复发）；② 键盘相关时长只能取 `keyboardAnimationDurationUserInfoKey`，禁止写死 0.32/0.3；③ 发版前跑 `verify-motion5.mjs`，五组必须全 PASS、对照必须是 100%。

- **教训**：动效"生硬"往往不是曲线问题，而是**驱动它的时间基准在错误的进程里**。谁掌握真值（键盘高度/系统时长），就让谁发令。



### R70 网关补丁改了、手机页面还是旧的（"我明明改了怎么还是没动画"的真因）



- **症状**：网关 `mobilefix.js` 已改并热读生效，`GET /rc` 回来的 HTML 里确实有新代码，但真机上观感完全没变。查网关日志：**当天没有任何来自手机 IP 的 `/rc` 请求，也没有一条 `kb-geom` 信标** —— 说明那台手机跑的还是几天前加载的旧页面（App 在后台被系统挂起，`WKWebView` 里的页面连同旧 JS 一起活着，不重新加载就永远不换）。

- **解法**：两侧各一半。



  1. 网关 `mobilefix.js` 末尾写入 `window.__zcrcRev = 'v34'`（补丁版本号）；



  2. App 回前台时对比：页面路径含 `/rc` 或 `/remote/v4`、且 `window.__zcrcRev` 缺失或**低于 App 内置的 `expectedPatchRev`** → `webView.reload()` 一次（每次启动只查一次，120s 冷却；页面版本 ≥ 期望值时不动作，所以不会来回刷）。



- **回归防御**：① 以后每次改 `mobilefix.js` 必须**同步抬 `__zcrcRev`**，App 的 `expectedPatchRev` 只随打包抬（页面比 App 新不算问题，反向才算）；② 排查"改了没生效"先看网关日志有没有该手机 IP 的 `/rc` 请求，没有就是旧页面，别再改代码；③ 禁止把版本号写进会被缓存的文件名以外的地方。

- **教训**：WebView 是有状态的长期进程，`no-store` 只保证下次请求是新的，**不保证用户手里的页面会重新请求**。任何"注入式补丁"都必须自带版本自愈。



### R68 全 App 恒暗、白天模式消失（2026-11-09 三次回归：为统一配色把「跟随系统」压成「只有暗」）



- **症状**（老总反馈）：「app 不是自适应暗黑模式吗，白天模式哪里去了，咋只有暗黑了？」系统为浅色时，App 与页面依旧全黑。

- **真因**（11-08 为修「不同模块背景一黑一白」做的三处硬压）：



  1. `ViewController.swift` `webView.overrideUserInterfaceStyle = .dark` → WebView 内 `prefers-color-scheme` 永远 dark，页面无从得知系统外观；



  2. 插件 `DEFAULT_INJECT` 注入 `<meta name="color-scheme" content="dark">` → 3083 页被声明为「只支持暗色」，UA 恒按暗解析；



  3. 网关 `zcodeRcRewriteHtml` 缺声明时同样补 dark，且 ZCode 前端自身出厂主题是 `zai-dark`（`localStorage['zcode-theme']` 默认值）→ 与系统无关，任何时候都黑。



- **解法**（改「统一」的实现方式，而不是取消统一）：



  1. App：`overrideUserInterfaceStyle = .unspecified`，回到跟随系统；



  2. 插件：注入 `<meta name="color-scheme" content="light dark">`，声明两种都支持，由 UA 按系统解析；



  3. 网关 v31：页面缺声明时补 `light dark`；并在「用户从未选过主题」时播种 `localStorage['zcode-theme'] = 'system'`（选过则尊重用户）；ZCode 前端自带 light/dark 两套配色，无需改官方前端；



  4. 弹层写死的深灰（`0.11/0.16`）+ 白字改系统语义色（`.secondarySystemBackground` / `.tertiarySystemBackground` / `.label` / `.secondaryLabel`），浅色下不再突兀。



- **实测**：真 WebKit 同一 URL 双外观 —— `colorScheme=light` → `htmlBg rgb(248,248,248)`、`darkClass=false`、`meta=light`；`colorScheme=dark` → `rgb(22,22,22)`、`darkClass=true`；两侧 `pageerror 0`。

- **回归防御**：① 任何「统一配色」只许统一**取值来源**（都跟随系统），严禁用「声明只支持暗色」来消除差异；② 页面侧禁止再出现 `content="dark"`；③ 发版前自检：把系统切浅色，App 壳 / 3083 / 3090 三处必须同时变白且无白字白底。

- **教训**：用「压死一个维度」换来的整齐，等于把用户的选择权删掉了 —— 视觉统一应当同源，不应同色。



### R67 「检查更新」在真机上仍检测不到 150（2026-11-09 二次定位：镜像侧不可达 + 固定别名兜底）



- **症状**：R66 修完（latest.json 已改回字符串、四个源本机 curl 全 200 且 build=150），老总手机上点「检查更新」仍然检测不到 2.1.21(150)。

- **实测定性**：



  1. 手机真机 UA 为 `DSHios/149`（16.3 机 `192.168.215.62`、16.6 机 `192.168.215.100` 一致），即已装 build 149 → `remoteBuild(150) > currentBuild(149)` 必然命中，**比较逻辑没有问题**；



  2. 电脑侧四个元数据源：`ghfast.top` 200 / `gh-proxy.com` 200 / `raw.githubusercontent.com` 200（均 build=150），`raw.gitmirror.com` **000 已死**；



  3. 结论：**故障在手机侧到公益镜像的连通性**（build 149/150 的候选链里没有任何自家地址），而不是元数据内容。



- **解法**：



  1. `stat_server.py` 增加**固定别名** `/dl/latest.tipa`、`/dl/latest.json`：永远解析到 `releases/` 里 mtime 最新的实体文件并本地直出 200（带 Range 206 + `do_HEAD`），不随版本改名；



  2. App 候选链第一顺位保留自家网关 `/dl/latest.json`（Funnel 域名公网可解析，不装 Tailscale 也能到）；



  3. 手动检查失败弹窗新增「🚀 浏览器下载最新包（必通）」按钮 → 打开 `stableLatestTipaURL`（`/dl/latest.tipa`），镜像全挂也能装；



  4. 失败弹窗列出**每个源的主机名 + HTTP 状态/错误**，下次一眼看出是哪个域被墙/超时，不再只写「网络中断」。



- **回归防御**：① 任何「更新/下载」入口都必须有一条**不依赖第三方镜像**的自持链路，且该链路地址**不随版本变化**；② 手机侧问题先用 UA 里的 `DSHios/<build>` 确认真机实际构建号，再判断逻辑还是网络；③ 新增 `/dl/latest.tipa` 后必须验 HEAD 200、Range 206、首 4 字节 `PK\x03\x04` 三件套。

- **教训**：机器上 curl 全绿 ≠ 手机能通；公益镜像是最不可控的一环，自建域名 + 固定别名才是可交付的兜底。



### R66 「检查更新」永远检测不到新版本 / 只报网络中断（2026-11-08 根治）



- **症状**（老总反馈）：App 里点「检查更新」，明明远端已经发了 2.1.21(150)，手机上就是弹不出新版本；有时手动检查直接弹「无法连接更新源：网络中断」。

- **真因（两层，主因是第二层）**：



  1. 四个元数据源里曾有已死的 `raw.gitmirror.com`，且所有候选都是公益 GitHub 镜像，镜像抖动时全灭；



  2. 🔴 **`releases/latest.json` 的 `changelog` 被写成字符串数组 `["a","b"]`，而 `AppReleaseInfo.changelog` 声明为 `String?`** → `JSONDecoder` 抛 `typeMismatch` → **整个对象解码失败** → 四个源全部判为失败 → 自动检查静默无提示、手动检查报「网络中断」。网络其实是通的（HTTP 200、739 B 都拿到了），坏的是契约。



- **解法**：



  1. `releases/latest.json` 的 `changelog` 改回**字符串**（多条用 `\n` 分隔）；四个源实测均返回 `changelog` 为 string；



  2. `AppReleaseInfo` 加自定义 `init(from:)` 容错：`changelog` 接受字符串或字符串数组（数组按换行拼接）、`build` 接受数字或数字字符串、其余字段各自 `try?`，任一字段异常不再拖垮整体；



  3. 候选链第一顺位改为自家统计网关 `https://liu-gw.tail2a9309.ts.net:8443/dl/latest.json`（服务器本地直出，不经镜像），剔除已死的 gitmirror；



  4. 手动检查失败时区分病因：HTTP 200 却解不出来 → 提示「更新源返回 HTTP xxx 但内容无法解析：<前 160 字>」，不再一律甩「网络中断」。



- **回归防御**：① 元数据里凡是 App 用 `Decodable` 读的字段，**类型契约必须与生成端一致**；改 `latest.json` 结构后必须按 `AppReleaseInfo` 逐字段核对类型（数组↔字符串是最典型的坑）；② 任何「多源并发」逻辑，解码失败必须与网络失败分开归因，否则永远查错方向；③ 发版后自检一条：`curl <四个源>` 后按类型契约校验，全绿才算发布完成。

- **教训**：**HTTP 200 不等于可用**——JSON 结构变了、字段类型变了，报文照样 200。查「检测不到更新」先看解码契约，再看网络。



### R62 所有弹出式卡片/面板全屏占满且缺失关闭按钮根治（v2.1.14(15) 根治，2026-11-04）



- **症状**（老总 2026-11-04 实测反馈）：「占满全页，一个关闭按钮都没有。所有卡片都是，所有这种弹出式卡片都要增加关闭按钮。」

- **真因分析**：



  1. **插件/弹窗面板头部被截断或按钮不可见**：部分桌面端插件（如 dsh-purge 的 `dshp-dock-head`）在移动端高度挤压下，原生的收起按钮被子组件层级盖住，或者被全局样式修剪导致不可见；



  2. **第三方卡片或弹窗天然缺失移动端收起控件**：部分桌面扩展仅提供快捷键或外部点击关闭，而在移动端全屏铺开后，无外部点击区域，用户完全无法关闭弹窗或卡片。



- **解法（全局双通道补齐与层级强化）**：



  1. **Dock/面板头部强化**：为 `.dshp-dock-head` 及内部按钮注入高层级 (`z-index: 10`)、不透明底色与高对比度实体按钮样式，确保原生收起按钮百分之百可见可点；



  2. **通用弹出式卡片自动注入悬浮关闭按钮**：在 `fixFloatingPluginDocks()` 几何通道中，对所有弹出的浮动卡片、面板（`[data-dockkit-surface]`、`body > div > [class*="card"]` 等）进行实时巡检。若卡片内未探测到可见的关闭/收起/取消/dismiss 按钮，自动在卡片右上角动态注入高层级悬浮关闭圆钮 (`.dsh-floating-card-close`)；



  3. **双重关闭动作兜底**：用户点击注入的关闭按钮时，优先触发卡片内置的关闭或收起逻辑；若卡片无内部关闭回调，20ms 后自动隐藏该卡片并将 `data-open` 标记为 `0`，确保用户随时能关闭任何浮动卡片。



- **回归防御与验证**：



  - 静态编译与动态闸门校验通过，凭证为 `_diag/gate-result.json` (v2.1.14)。



### R61 顶栏插件弹出页面超出屏幕范围与不可滚动根治（v2.1.13(14) 根治，2026-11-03）



- **症状**（老总 2026-11-03 实测报障配双真机图）：「顶栏点击插件 dsh purge，弹出页面超出屏幕范围，其他插件也有这种。」

- **真因分析**：



  1. **桌面固定坐标与移动端安全区冲突**：桌面端插件悬浮窗口（如 dsh-purge 的 `.dshp-dock`、dsh-agent-teams 的 `.aYQbCq_panel` 等）设计为桌面浮动可拖拽组件，使用写死像素内联坐标（`top: 48px; left: ...; width: 620px; height: 640px;`）。移动端（iPhone 14 Pro Max 等）状态栏与灵动岛高度达 54~59pt，`top: 48px` 导致面板头部（`dshp-dock-head`）直接插入状态栏，与系统时钟、电池信息重合，遮挡收起按钮与面板标题；



  2. **桌面硬编码宽度在窄屏溢出**：桌面插件固定宽度 620px 或 min-width: 380px，在 375/393/430 窄屏下天然超出可视区域或贴死边缘出血；



  3. **内部容器缺少滚动链导致下部操作按钮被物理截断**：`dshp-dock-body` 声明了 `overflow: hidden`，而其内部 `.dshp-panel` 未设置独立滚动，导致 64 项补丁列表与底部「应用 / 回滚 / 卸载」关键按钮被硬截断在半屏，且完全无法向下滚动触达。



- **解法（CSS 与 JS 双通道自适应）**：



  1. **移动端专用浮动面板安全视口约束**：在 `@media (max-width: 1023px)` 下，对所有插件悬浮 Dock、浮动 Panel（`.dshp-dock`、`[class*="dshp-dock"]`、`[class*="rt-dock"]`、`.aYQbCq_panel`、`[class*="ActivityPanel"]` 等）强制 `position: fixed !important; top: max(56px, sb+10px) !important; bottom: max(16px, env(bottom)+8px) !important; left: 10px !important; right: 10px !important; width: calc(100vw - 20px) !important; max-height: calc(100vh - ...) !important; transform: none !important;`，彻底消除顶出状态栏与左右出血；



  2. **激活内部惯性平滑滚动**：`.dshp-dock-body` 强制 `flex: 1 1 auto !important; min-height: 0 !important; overflow-y: auto !important; -webkit-overflow-scrolling: touch !important;`，子面板解除高度限制并交由 body 统揽滚动，底部操作按钮完全可滑出；



  3. **隐藏无效的手动缩放把柄**：`.dshp-dock-resize*` 一律 `display: none !important;`；



  4. **运行时守护与卡片防回潮兜底**：`fixFloatingPluginDocks()` 动态监测浮动面板并强力钳回，并自动把误入输入框卡片的 `dshp-rewind` 驱赶回 dock 行。



- **验证**：`_diag/regression.js` 增加 `[插件浮层·R61]` 守卫断言；三尺寸闸门全部放行。

- **教训**：桌面插件注入 Web 视图时常假定大屏与鼠标拖拽，移动端适配必须以「全屏居中卡片 / 底部半屏抽屉」为基准主动收编位置与尺寸，绝不可放任写死 inline 像素坐标穿透。



## 三、校验 SOP（每个新版本出包前必做）



### 前置



1. DSH Desktop 必须起来（3083 有响应）：



   ```powershell



   curl --noproxy '*' -o /dev/null -w "%{http_code}" http://127.0.0.1:3083/



   # 不是 200 就：Start-ScheduledTask -TaskName "DSHDesktop-Launch"（约 15~20 秒）



   ```



   ⚠️ DSH 桌面端**只能用计划任务拉起**，沙箱内直接启动一律被回收。



### 跑闸门



```bash



cd E:/desktop/所有skill/deepseek-harness-ios/_diag



env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \



  NODE_PATH="C:/Users/Administrator/.workbuddy/binaries/node/workspace/node_modules" \



  "C:/Users/Administrator/.workbuddy/binaries/node/versions/22.22.2-6/node.exe" regression.js



```



- 全量跑三尺寸：430×932 / 393×852 / 375×812，共 **30 条断言**。

- `--quick` 只跑 430（调试用，**发版必须跑全量**）。

- 退出码 `0` = 准予打包；`1` = **禁止打包**，按红条定位再修。



🔴 **必清代理环境变量**。否则 Playwright 继承系统代理，`127.0.0.1:3083` 全部 404/403、`#root` 空，会把「代理污染」误判成「DSH 挂了」。



### 资产同步（改了 Swift 里的注入代码后必须重做）



闸门依赖从 Swift 还原出来的两份资产，改完代码要重新生成，否则测的是旧代码：



```bash



cd _diag



python _extract_js.py        # → app_inject.js（从 ViewController.swift 抽 iosCompatShims，CSS 也在里面）



node --check app_inject.js   # 语法体检，不通过就是 Swift 里 \\( 之类的转义又写错了



```



> `app_inject.css` / `app_inject_old.css` 是早期做「修复前/修复后对照图」用的旧资产，闸门不依赖它们。



### 交付



🔴 **视觉类修复必须带修复前后对照图**，不许只说改了。



---



## 四、编码铁律（防止再引入会失效的补丁）



1. 🔴 **禁止写 CSS Module 哈希类名**（`ank0OG_*` / `uWtHQG_*` / `CZPbNW_*` / `NwyCaq_*` / `VYXhfG_*` / `MnhYfG_*` / `_727C8a_*`…）。



   一律用不变量：`[class*="语义片段"]`、`aria-label`、`role`、文本内容、几何关系、`data-*`。



   > DSH 的类名格式还会换形态（实测从 `ank0OG_headerCorner` 变成过 `_button_1rv3m_2`），只有语义片段稳定。



2. 🔴 **禁止单点补丁**。凡是「把某个按钮推回 N px」的写法一律否决，改写成「遍历全页 + 安全线」的通用钳制。



3. 🔴 **绝不用 `margin` 推回溢出元素**：实测 flex 子项上 `margin-right` 会 1:3 放大（加 8px → 退 24px）。一律 `transform: translateX(-Npx)`，纯视觉位移、1:1 精确、幂等。



4. 🔴 **横向收口一律 `overflow-x: clip`，绝不用 `hidden`**：`hidden` 会创建滚动容器、破坏 `position:sticky` 顶栏。



5. 🔴 **自动修复必须自带定时器兜底**：只靠 MutationObserver，页面静止时一次都不跑。



6. 🔴 **每修一个问题，就往闸门加一条断言**。断言缺失 = 下次必然复发。



   修的补丁用了哪个语义锚点，就把该锚点加进 `_diag/regression.js` 的 `CRITICAL_ANCHORS`。



7. 🔴 **断言只能打不变量**。打哈希类名的断言本身就会随换版失效，等于没有闸门。



8. Swift 多行字符串里 JS 的 `\(` 必须双写成 `\\(`，否则编译失败。



9. 🔴 **新函数一律自包含**：注入 JS 被多个 IIFE 块分割，跨块调 `setP/num/sbHeight` 等



   会 ReferenceError 且被 `try/catch` 静默吞掉 —— 表现为「每 3 秒都跑、却什么都没写进去」



   （R14 真因）。局部 `setPI` + 就地 `parseFloat`。



10. 🔴 **z-index 出不了别人的 stacking context**：给深层元素抬 z 无效时，先查它挂在谁的



    stacking context 里（R14 第二真因），要么降对方、要么换宿主。



11. 🔴 **页面归属标记是红线**：任何 `loadURLString` 对 DSH 地址传 `markAsDSHService:false` 一律禁止；



    新增加载入口必须继承归属（R18 真凶）。



12. 🔴 **改文件一律二进制读写或 AI 编辑工具，严禁脚本文本模式重写**：



    `io.open(p).read()` + `write()`（newline 缺省）会把 CRLF 全转 LF（2026-10-20 踩过，AppDelegate/Info.plist 整文件 diff，靠 git checkout 抢救）；插入文本中的换行必须显式 `\r\n`。



    ⚠️ 2026-10-24 补充：Git Bash 的 `sed -i` **即使零匹配也会重写文件并剥掉全部 CR**（ViewController.swift 9552 行整文件 diff，当场用二进制 `\n`→`\r\n` 转回抢救）—— 本仓库 CRLF 文件上禁用 `sed -i`，替换一律 `io.open(p,'rb')` 二进制读写或 AI 编辑工具。



13. 🔴 **改完代码必须重跑闸门出新凭证**：CI 硬校验 `sourceHash == 现场 sha256`，凭证过期 = 打包直接被拒。



14. 🔴 **「沙箱绿、真机错」先做真机截图逐条带像素对拍**（R18 方法论）：先归因页面层 vs 原生层，绝不连改多版页面层碰运气。



---



## 五、闸门设计说明（为什么这么测）



| 设计 | 原因 |

|---|---|

| 注入 App 的**完整 CSS + JS**（不只是 CSS） | 只注 CSS 测不出运行期钳制（`fixOverlayOverflow` / `alignComposerButtons`），会误报 |

| 溢出只看「左边缘在屏内、右边缘越界」 | 整体在屏外的（右侧面板收起时 `left == vw`、抽屉收起时 `left == -150`）是收起态，本来就该在屏外 |

| 重叠判定用 `elementFromPoint` 采样，不用 bounding box 比对 | 滚动容器的 bounding box 天生覆盖其下方吸底区 —— 曾因此误报「133 对重叠」，实为假警报 |

| 断言锚点只用 `aria-label` / `[class*=]` / 几何 | 哈希类名会漂移（见第一节 62/102） |

| 三尺寸各跑一遍 | 抽屉 252px 在 375 宽屏上占比更大，430 绿不代表 375 绿 |



---



## 六、版本台账



| 版本 | build | CI run | 要点 |

|---|---|---|---|

| 1.0.122 | 61 | `39266712218` | 横向溢出第一轮（单点补丁，后会复发） |

| 1.0.123 | 62 | `39275502511` | 通用出血钳制 + 3 秒兜底定时器 |

| 1.0.124 | 67 | `39351887630` | 抽屉 252 收敛 + 齿轮 v1.0.9 + 会话框按钮居中 + 删除崩溃 + 费用计量浮层遮挡 + **回归闸门建立** |

| 1.0.125 | 本次 | 本次 | 底部插件 dock 换行防重叠（R13）+ 插件页 fab 可点/不压标题（R14）+ 顶栏兜底硬钳制（R15）+ 闸门扩到 34 条 |

| 1.0.126 | 本次 | 本次 | 顶栏 +59pt 根治（R16，真机 env=59 像素实锤，删代理层 env padding）+ 详情页 fab 避让（R17）+ 闸门常驻模拟真机 env=59，扩到 40 条 |

| 1.0.129 | 73 | `39423199229` | 会话框底排防挤爆（撤回/重优出现时发送钮被挤出屏）+ 整页滚动锁 + 闸门防挂死三件套，65 断言 |

| 1.0.130 | 74 | `39442915203` | **顶栏 +59 真凶在原生层根治（R18，归属标记写坏）** + 服务列表排序（R19）+ 闸门 65 绿/0 红；老总真机确认闭环 |

| 1.0.131 | 97 | — | 顶栏按钮固定车位定版（R31：目录最左 12px / 标题 / 后台任务 / 智能体团队 358 / 抽屉 394）+ 弹窗说明靠左；98~100 全局重构翻车已回退，97 为稳定基线（老总令：1.0.131 停留在 97） |

| 1.0.132 | 101 | `40054493653` | **后台任务胶囊 × 智能体团队重叠根治（R32：32×32 规则漏排除真凶 + 测量死循环 + 车位漂移 + 标题预留盲区）** + 闸门新增 4 条断言（89 绿/0 红）+ 探针三档对拍零重叠；MD5 `f9e188f159600f13f327bb146ace93ce` |

| 1.0.133 | 102 | `40063506152` | **标题横跳双源根治（R32b/R32c：胶囊冻结污染 + 无胶囊流式场景流内矩形每帧跳变，单一真值化）+ 图片放大预览「闪退」根治（R33：看门狗 4ms 内把灯箱改锚定塌缩 5×0，整层豁免含 img 的 modal dialog）** + 闸门 91 绿/0 红；MD5 `d167ee0f9eddd66893bf5f7fb0a40991` |

| 1.0.134 | 103 | `40074031610` | **右抽屉顶栏三症状根治（R35：DSH 自写 --dsh-statusbar=75 偏大，面板改优先读原生 --dsh-sb-native + syncDrawerGeometry 300ms 常驻环幂等校正与防出屏「只补不清」补位）+ 左侧目录手势化（R36 老总拍板：目录/侧边栏开关整排隐藏（0-size+overflow+opacity:0），左缘右滑开目录、左滑关目录→关右栏→子页返回，最多退回会话主界面；断言 7 不变量更替：fab 隐藏但元素在=手势 click 载体）** + 闸门 85 绿/0 红（5 项 DSH 前端死循环连坐无法校验，非 App 回归）；MD5 `f843b4b30bef2fa3fdaa0d986b60c113` |

| 1.0.135 | 104 | `40083843838` | **R35b 文件工作区下移+抽屉按钮出屏二次根治（--dsh-statusbar 值守卫：MutationObserver 微任务回写先于渲染；防出屏改增量补位，带位移出屏也精确收敛 vw-2）+ R36b 手势双方向收窄左缘 32px（老总实证全屏横滑误关误返）+ R36c 插件页死胡同根治（整页容器横滚豁免修正 + 左滑四连兜底扑空拉开目录，真命中目标探针验证）** + 闸门 97 绿/0 红；MD5 `c97045abbbcdeb8608566e46f9698c32` |

| 1.0.136 | 105 | `40110230482` | **R37 + 号弹层闪退根治（writer-held 写句柄持有期伪关闭按时机判据吞掉 + 提示行）+ R38 抽屉按钮出屏三犯根治（防出屏五铁律重写）** + 闸门 103 绿/0 红；老总真机验收：+ 号弹层已修复 ✅、抽屉/工作区仍复发（R39 四犯）；MD5 `0699409a3f2420513324fadcd2f911f1` |

| 1.0.137 | 106 | `40115979794` | **R39 抽屉四犯 + 工作区下移三犯根治（守卫 v2：记忆冻结 + 三变量全恢复 + 全子树盯防；救援 v2：模糊稳态门 ±2px + 160 上限精确收敛 vw-2）+ R40 多终端同步丢失根治（前台合成 online 双派发 + 长后台 reload 冷恢复；占用锁官方无解，profile 插件空闲让出列入后续）** + 闸门 109 绿/0 红；MD5 `d198887ecc9abe71cebf5c0d3e483131` |

| 1.0.138 | 108 | `40191493627` | **R41 抽屉按钮出屏五犯根治（真凶=标签条拥挤：功能钮簇被推入 pane overflow-hidden 裁剪区物理拉不回；簇级单值重算钳制+sticky 双保险）+ R41b 顶排高度锁定恒等会话页内容行（绝对值单拍重算容差 3pt）+ R41c 挂载即矫根治开合闪烁（渲染前微任务全量矫正首帧即正确）** + 闸门 109 绿/0 红（1 项 DSH 前端死循环连坐非 App 回归）；对比模拟图与三格高度对齐拼图已交老总过目确认；MD5 `ffd09e1bc2d35b6251f384f59415857f`；git push 被代理掐断，经 gh api Git 数据接口原子推送（远端 046042de，本地待网络恢复后 fetch 对齐） |

| 1.0.139 | 109 | `40194201942` | **R42 启动预热（App 侧 HEAD 热身）** + 闸门 111 绿/0 红；⚠️ 同日网关缓存补丁（R42 插件侧 immutable 7 天）真机黑屏**已回滚**并 _pcf=121b 击穿恢复（详见 R42 条目回滚记录）；MD5 `e50bdcd80e5938d7bcccb466ec1b14dc` |

| 1.0.140 | 110 | `40205729915` | **R43 右侧边栏按钮/整条顶栏「超出屏幕」六犯根治（真凶=R41 补丁自身：①屏外收起面板内簇被簇级钳制整簇 translateX(-450~-880) 拖进可视区=幽灵按钮；②stripChrome 不透明底色 rgb(21,21,23) 盖死开始页顶栏只剩 5pt 残影；③R41b 负 margin 上拉无父容器裁剪保护）——四件套：屏外容器零平移（祖先链可见性判定）+ 簇底色改透明 + 顶栏活命自愈（自家补丁写入把行推出父容器即撤回）+ 拉力三重封顶（≤24px/父余量/算不出不动）** + 闸门 110 绿/0 红（2 项 DSH 前端死循环连坐无法校验，非 App 回归；R41 旧断言同步改造：屏内簇强推拉回，禁拿屏外簇冒充）；A/B 对拍图 `_diag/_r43_ab_compare.png`；凭证 src=`e3dacb236a85`；MD5 `badb54f30dde387e0b716568fd28189d`；⚠️ 老总真机验收：开始页遮挡已好，但「开→关抽屉回会话页按钮出屏 1/3」仍复发（R44 七犯，见下行） |

| 1.0.141 | 111 | `40251283534` | **R44 开→关抽屉回会话页「抽屉按钮出屏约 1/3」七犯根治（真凶=关抽屉后 DSH 在 headerCorner 补写/滞留 translateX(-8px)，按钮视觉右缘贴死屏缘被裁；基准位救援认为自然位合法永不介入——铁律②盲区）——视觉位救援：抽屉关闭态 + 视觉越界>4px 连续≥1200ms 才出手，总位移整体重算拉回 vw-2（单值不累加幂等）** + 闸门 116 绿/0 红/0 无法校验（新增 `[抽屉·R44]` 行为断言 + 源锚点）；boss 会话沙箱实测基线 right=428=vw-2；凭证 src=`ef52b6133eee`；MD5 `349b9b5c2937569f4e7cb88be8f3ea59`；⚠️ 老总真机复验：开→关抽屉回会话页仍出屏 1/3（八犯），指令「代码重构」→ R45 |

| 1.0.142 | 112 | `40264363082` | **R45 抽屉按钮出屏八犯 → 代码重构：唯一守卫「自然位清零模型」（五层救援补丁 R35b/R38/R39/R43⑤/R44 全删）+ R46 文案规范纳入打包前校验**（更新说明 18 大条→一行式 ≤40 字、序号 1..N、显式左对齐、badge 动态版本；闸门 `[文案·R46]` 解析 Swift 源机械校验）；闸门 116 绿/0 红；凭证 src=`f5b7c605fb1b`；MD5 `9b032e721e55fd53cf91f14a6da7ca75`；⚠️ 老总真机复验：「13 个后台任务」长标题会话默认出屏（九犯）→ R47 |

| 1.0.143 | 待打包 | 待打包 | **R47 九犯根治（真凶两层：①R35~R45 十版防出屏全写在 JS 守卫里，真机 JS 通道会整体死亡（R42 实锤环境），CSS-only 探针实测 right=434>430 默认出屏；②R45 残留两拍稳定门被真机胶囊流式变宽卡死——R39 同款坑）——修法：headerCorner 整簇 CSS absolute right:2px 钉标题行右缘（脱离 flex 流，JS 死也绝不出屏）+ 守卫删两拍门每拍幂等直写目标值** + 源锚点 `[顶栏·R47]` 三特征 + `[抽屉·R45/47]` 负锚点（计时器回潮即红）；CSS-only/抖动/全量三探针全过；更新说明/关于文案同步 1..19 |

| 2.1.6 | 7 | Codemagic `6ae4bee361a3832df3ec93a8` | 右抽屉长滑手势（短滑鲸鱼/长滑抽屉）+ 横滑表格豁免 + 地址记忆 + 安全加固；⚠️ 老总真机验收报：抽屉顶栏上移/按钮跑天上（R50）、页面左右偏移（R51）、语音重复、回退按钮来源（R52） |

| 2.1.13 | 14 | 待打包 | **R61 顶栏插件弹出页面超出屏幕范围与不可滚动根治（移动端专用安全视口 fixed 约束 + 内部容器 overflow 触摸滚动 + 运行时钳制与卡片防回潮兜底）** + 闸门 [插件浮层·R61] 守卫 |

| 2.1.12 | 13 | 待打包 | **R60 鲸鱼「任意高度短滑不行」双真因（centerY 锚 safeArea 却按 view 中心换算=恒偏 12.5pt；鲸鱼本体起滑走 menuPanned 只有横向不跟纵向→补 updateWhaleY）** |

| 2.1.11 | 12 | Codemagic `6ae6e821d17cb6c507b48d0a` | **R59 发送键盘终极（布防提前 pointerdown 捕获段+实例级 focus 桩）+ 抽屉顶栏上移/下移根治（DSH absolute↔fixed 翻转→面板钉死 fixed+写入名单补面板本体；who2 实证 t+60ms 即终值零位移）** + 闸门 [抽屉·R59] 锚点 |

| 2.1.10 | 11 | Codemagic `6ae6de1fe52575a0edefbaf1` | **R58 鲸鱼拉出高度不对+发送键盘「弹一下又秒收」根治（鲸鱼 centerY 常驻引用+右缘手势全程垂直跟手+全高度钳制、X 吸附不动；R54 终版=prototype.focus 打桩阻聚焦，键盘动画根本不启动）** + 闸门 R54 锚点升 v3 |

| 2.1.9 | 10 | Codemagic `6ae6d2d25be6d2e772807cab` | **R57 抽屉顶条微微下移终诊（syncPanelNav 只盯属性、重挂载路径逃过→补 childList 挂载当拍写 padding，采样实证首帧 79 终值零跳动）+ R54 加固（1200ms 窗口+三连主动 blur）+ 🔴 R55 整段回退 v2.1.7 黄金基线（老总令：2.1.8 自由拖放抢手势/长滑拖中不回弹/半隐藏丢失，真机三连翻车）** + 闸门锚点更新；R56 收缩合规保留 |

| 2.1.8 | 9 | Codemagic `6ae6c40a91075b1ec47dd242` | R53 状态栏 childList 预检（部分生效，真机仍微微下移→R57）+ R54 发送键盘抑制 400ms（真机没兜住→2.1.9 加固）+ R55 小鲸鱼自由拖放（**真机三连翻车：抢手势/拖中不回弹/半隐藏丢失，老总令回退**）+ R56 闸门撬爆红根治（dsh-purge 1.2.1 收缩合规+收缩三件套迁活块+dock 换行收编）；MD5 `5dac829973cf8f42df465f1fa63b2963` | **R53 抽屉顶栏间歇下跳（新节点出生带毒逃过属性观察→守卫补 childList+fixDeepTree 渲染前预检）+ R54 收起键盘点发送不弹键盘（focusin 同步 blur，打字流零干预）+ R55 小鲸鱼自由拖放任意位置（中心点双约束+跨启动记忆+原地淡出）+ R56 闸门撬爆红根治（dsh-purge 芯片钉死不可收缩→插件 1.2.1+App 兜底；收缩三件套误入 v1.0.131 停用的死代码块→迁主样式表；R13 dock 换行哈希锚漂移收编语义规则）** + 闸门 124 绿/0 红；凭证 src=`dfe96518d861` |

| 2.1.7 | 8 | Codemagic `6ae5a925326040564f8fd193` | **R51 右抽屉页面整体左移十犯根治（R06 出血钳制×抽屉动画竞态：抽屉子树豁免+getAnimations 动画期旁观+data-dsh-bleed 标记可撤销+旧毒自愈，压测 8 轮旧 1 中毒/新全零）+ R50 抽屉切换三变量深层毒写收编（fixDeep 三变量+observer 盯抽屉属性）+ 语音重复根治（SFSpeech 增量→全量协议：原生每次发完整识别文本，网页端只替换自己插的尾段——SFSpeech 回改旧内容时旧 delta 退化成整段重插=重复+乱序真因）+ R52 回退按钮插件迁移（dsh-purge 黑名单 slot→composer.dock P2/宽屏 tab 行 P1，菜单方向自适应）+ R37 闸门 + 号选择器换语义锚点（VERcba_add 哈希漂移命中 0 尺寸元素）** + 闸门 122 绿/0 红（R51 行为+源锚点、dshp-rewind 禁回卡片、PLUGIN_RE 补 dshp-）；凭证 src=`52ddb81d46e7`；更新说明/关于 1..30 |

| 2.2.2 | 157 | Codemagic（R72/R73） | 键盘必弹根修（R72：页面侧 v1.2.8 实锤，**App 侧 KVC 未上真机**）+ 拆键盘辅助条（R73）；⚠️ 真机「安装即闪退」→ R74 |

| 2.2.3 | 158 | GitHub CI `42939190659`（成功） | **R74 安装即闪退根治（真因=KVC `keyboardDisplayRequiresUserAction` 在部分 iOS 上无此键 → NSUnknownKeyException 启动即崩；解法=`responds(to: setter)` 守卫，无 setter 跳过）** + 版本文案 1..60 |

| 2.2.4 | 159 | GitHub CI `43073788190`（成功） | **R75 鲸鱼右缘竖滑唤出（UIScreenEdgePan 只认贴边横向起手 → 补 24pt 右缘条带竖向 pan：上下滑即唤出并全程跟手调高；横向短滑鲸鱼、长滑抽屉两档不变）** + 版本文案 1..61 |

| 2.2.5 | 160 | GitHub CI `43463898744`（成功，2026-11-14 已发） | **R76 会话框键盘间歇性弹不出/弹出被收三层根治（R54/R59 抑制窗用户手势盲区→pointerdown 命中输入框立即 disarm + activeBlur 补 suppressUntil 前置检查；R73 inputAccessoryView nil→零高空 UIView 保 iOS15/16 键盘事务完整；R40 长后台 1.5s 强刷聚焦态让路 ≤8s）** + 版本文案 1..62 |

| 2.2.6 | 161 | GitHub CI `43715960629`（成功，2026-11-15 已发） | **R77 备用线路列表编辑器：逗号分隔文本框 → 添加/删除/排序 + 备用1-6自定义名称 + 不限条数（数据模型 `[String]→[FallbackItem]` 双分支容错解码，兜底引擎改读 `.url`）** + 版本文案 1..63 |

| 2.2.7 | 162 | GitHub CI `43729988314`（成功，2026-11-15 已发） | **R78 备用线路保存后丢失根治：禁用当前库存存储在弹窗关闭/重开间丢失（真因=主 `UIAlertController` 未关即 present 列表编辑器被 UIKit 隐式关闭 → SVC 将从零起步 → `draftFallbacks` 从未到达 `ServiceStore`）**；解法=先关主弹窗→全屏列表编辑器→完成/取消统一 先 dismiss 再 onDone 回写 → resume 恢复主弹窗续存 + 版本文案 1..64 |

| 2.2.8 | 163 | GitHub CI run `43810071271` | **R79 备用线路编辑器「秒闪弹出去」根治（真因=R78 的 `.default` handler 里手动 `dismiss` + 立即 `present` 撞同一条转场队列，alert 自动收起动画未走完，present 被 UIKit 取消 → 编辑器一闪而没；解法=不再手动 dismiss，异步 0.45s 等 alert 收起动画结束再 present + `presentedViewController==nil` 守复）** + 版本文案 1..65 |

| 2.2.9 | 164 | GitHub CI `43919398535`（成功，2026-11-17 已发） | **R80 待发消息超过 2 条时键盘弹不出根治（真因=连发多条致 composer 整卡反复重挂载，手势一票否决只认 `isInput(e.target)` 判不中 → 抑制窗 1200ms 不解防 → 前端 refocus 被原型桩拦掉；解法=命中判定放宽到命中整张 composer 卡，用户点卡片任何部位当场解防）** + 版本文案 1..66 |

| 2.2.10 | 165 | GitHub CI `44094666045`（成功，2026-11-17 已发） | **R81 会话切出去再点进来（已有待发消息>2 条）键盘仍弹不出根治（真因=切回时 React 重挂载 composer 并自动 focus 一次，待发>2 让这次 auto-focus 推得比手势晚（常>1500ms），R80 只解防 Layer C，Layer A 的 1500ms 宽限与 Layer B 的 `!userTappedComposer` 都把迟到的 auto-focus 拒掉且被拒后前端不再 focus；解法=Layer A 命中整张 composer 卡宽限窗拉到 4000ms 且点中输入框时用原始 focus() 强聚焦一次（绕过三层桩，消灭「被拒一次不再重试」死点），Layer B 宽限窗只认 composer 卡并拉到 4000ms（保住切会话不自动弹），另修菜单残留误判/弹层输入框自动聚焦/输入区双击被 preventDefault 三条死路）** + 版本文案 1..67 |

| 2.2.11 | 166 | GitHub CI `44099862267`（成功，2026-11-17 已发） | **R82 键盘弹不出全链路补漏（真因=①菜单残留节点被判成开着→每次点 composer 被 disarm；②按钮点开的弹层输入框自动 focus 落在「只认输入框本体」的旧窗之外；③前端待发排队期间屏蔽 composer 聚焦，App 只放行不接管→放行也无 focus 可放；④回前台 reload 落在键盘弹起那一刻；解法=卡内任意触碰用未打桩原始 focus() 强聚焦并 300/800/1600ms 复查、5s 全局触摸授权窗放行非 composer 输入框、菜单判活加 display/opacity/getClientRects、reload 避让刚触摸的 3s）** + 版本文案 1..68 |

| 2.2.12 | 167 | GitHub CI `44363195027`（成功，2026-11-19 已发） | **R83 发热治理（真因=shim ~20 个常驻轮询环静止期空转扫 DOM，占 idle 页面 JS 约 4 成；沙箱化验踩「未模拟原生 __dshSetStatusBar 桥→nativeVal 每次 getComputedStyle 强制重算、守卫观察者成本虚增 7 倍」的测量陷阱；解法=统一轮询调度 __dshPoll 100ms 主拍+全页脏标记，14 个纯扫描环静止跳过、document.hidden 一票全停、流式零回归，idle shim JS 实测 -67%；原生层排除：无常驻定时器、DSHConnectionManager 死代码）** + **R85 状态栏纯净遮罩带 #dsh-topmask（0..顶栏顶缘 39px，底色自适应/自愈重建，DSH+ZCode 双页通用；特意不做弹层 JS 钳制——平台侧有无 inline 式弹层位置管理者，避免三写者互删互插）** + **R84 桌面 hero 改版适配（抽屉内容不超列：quietBars 280px 内联钳回 252 列宽；防挤爆会话框停放视口外→blocked 带证据、出血断言改 12×300ms 稳态确认窗，断言标准不松）** + 版本文案 1..70 | MD5 `459da6a8e54a69e9d68e61d37c94b51b` |

| 2.2.13 | 168 | GitHub CI `44430951113`（成功，2026-11-19 已发） | **R86 ZCode 页+弹层超屏根治（三层根因：①R61 防出屏网未覆盖 ZCode 页；②扫描上限裁尾——Tailwind 类名致选择器命中上百、真弹层排队尾被裁，改两段式 rect 预筛+精确钳制；③🔴文档换代哨兵——/rc→302→/remote/v4 同窗口换 document，window 级安装标志跨导航存活致全部 shim 新文档上集体死亡，bundle 首块 __dshDocMark 检测换代删标志重装）+ 附带根治真机 scan 任务饿死（init 时 documentElement=null，observe(null) 抛错被静默吞，脏观察者从未存在，闸门 eval 注入测不到=「闸门绿≠真机好」init 时序版；armDirty 每主拍重试挂载）** + 版本文案 1..71 | MD5 `be316311a63551eff8f01cb52622937d` |

| 2.2.14 | 169 | GitHub CI `44557238461`（成功，2026-11-19 已发） | **R86 v2 真机抽屉仍超屏三漏点全堵（老总真机截图复训：①Tailwind 命名+嵌套元素关键词候选网全 miss→全元素两段式扫描；②真机越界 9~20px 被 8px 容差吞→容差 2px；③transform 弹层跳过→margin 补偿与 transform 叠加不打架+宽超屏只限 max-width 防塌缩）** + 版本文案 1..72 | MD5 `88c1b012b66912370ab15d881b7679c1` |

| 2.2.15 | 170 | GitHub CI `44562769409`（成功，2026-11-20 已发） | **R88 ZCode 页内容重叠+漂移回滚根治（总根因=文档换代哨兵唤醒整套 DSH shim 军团在异页写样式；铁证=Safari 零注入完美 vs App 内嵌崩坏；解法=页面分流——__dshPageKind 延迟到 DOM 成熟判定，主拍扫描任务只服务 dsh 页、非 DSH 页回 pristine 只留遮罩带自愈，R86 钳制块整块移除）** + 版本文案 1..73 | MD5 `2438a6c9f898de423bfe802f4ba71f46` |

| 2.2.16 | 171 | GitHub CI `44648729489`（成功，2026-11-20 已发） | **R89 按老总指定修法——非 DSH 页弹卡限高内滚（max-height 62%vh + overflow-y auto，单动作窄口径；仅 fixed/absolute 宽≥160 高超限的弹卡；宽度/位置/transform 零干预——R88 反噬教训不再做搬迁类动作；DSH 页双重守卫零干预实测）** + 版本文案 1..74 | MD5 `2b126e2dd399f470c486f7222a12b1ab` |

| 2.2.17 | 172 | GitHub CI `44843269289`（成功，2026-11-21 已发） | **R90 暗黑模式弹卡白底白字原生根修（真因=.unspecified 在窗口未挂载前创建的 WebView 缓存 light trait 且无任何同步→页面 prefers-color-scheme 恒 light→弹层白底白字；沙箱 dark 下同抽屉正常证明 ZCode UI 无缺陷=原生层；解法=显式跟随系统 trait+traitCollectionDidChange 实时同步+viewSafeAreaInsetsDidChange 兜底）** + 版本文案 1..75 | MD5 `30d74748bcd4285203763c56fc94793e` |

| 2.2.18 | 175 | GitHub CI `44848671181`（成功，2026-11-21 已发；run#173/174 两次 exit 65=R91 块 `\/` `\-` 非法转义，hex 字节直写修复=铁律 8 新形态：JSON→bash→python 三层转义各吃一半，必须 hex 直写+复核） | **R91 换版缓存混载自动自愈（fetch no-store 比对 chunk 清单+原生限频清缓存重载；根治桌面每次换版后手机白屏/样式错配）** + R90 暗黑弹卡配色原生根修 + 版本文案 1..76 | MD5 `71ddb4979ee542f13f7f7f72526d5260` |

| 2.2.19 | 176 | GitHub CI `44905772455`（成功，2026-11-21 已发） | **R92 非 DSH 页暗黑白底守卫（老总真机 20:33 截图：+ 弹卡白底白字跨 2.2.12~18 全版本存在，沙箱无法复现拿不到 DOM → 症状靶向：html.dark 时白底（亮度>0.82）可见元素压成页面深色底，纯颜色零搬迁一次写稳；浅色模式整块静默）** + 版本文案 1..77 | MD5 `c375265bf6701c070703ee191a8bc32d` |

| 2.2.20 | 177 | GitHub CI `44910085134`（成功，2026-11-21 已发） | **R92 v2 零闪烁升级（老总「打开半秒白再变黑」=500ms 轮询节奏差；MutationObserver 挂载即修——回调在绘制前微任务运行，弹卡第一帧即深色；观察者挂载随轮询重试防 init 时序；暗黑修复与限高独立判定互不跳过；500ms 轮询降为兜底）** + 版本文案 1..78 | MD5 `b2a252d8b704af294e140e48d4e7b17b` |

| 2.2.21 | 178 | CI `（pending——发版后回填）` | **R92 v3 弹卡超宽+位置出屏收进补全（max-width 收进+left calc 补偿，transform 正确叠加）** + 版本文案 1..79 |

| 2.2.24 | 181 | GitHub CI `44925579488`（成功，2026-11-22 已发） | **R95 更新清单局域网直取（清单候选最前插服务主机 :9071/dl/latest.json——dshstat LOCAL_RELEASES=仓库 releases 服务器直出永远新鲜；ghfast CDN 按地区缓存旧清单致 App 永远下到 2.2.20 实锤；失败自动落回镜像竞速；外部设备自然失败零副作用）** + R94 半屏黑修复随包 + 版本文案 1..82 | MD5 `fbe99cd46552fdb9feb644a33cd235f1` |
| 2.2.25 | 182 | GitHub CI `44966857697`（成功，2026-11-22 已发） | **R94 v2 弹卡限高失效修复（R94 首版「底部真超屏」条件把顶到屏底的弹卡全放过=+ 弹卡恢复满屏超出；恢复高>62% 主条件+主壳豁免[含主内容 inset-0/min-h-0 框架及祖先链绝不钳]；darkFixSubtree 同步；暗黑修复与限高独立判定互不跳过）** + 版本文案 1..83 | MD5 `20dffaedf865db3cfd8d682c4c548eea` |
| 2.2.26 | 183 | GitHub CI `44980422547`（成功，2026-11-22 已发；台账行漏记 2026-11-23 补） | **R97 非 DSH 页 JS 干预全面回滚定版（撤销 R89 限高+R92 暗黑 JS 全部写入，仅存 R85 遮罩带+R92 v3b 纯 CSS 变量预 paint 两层零布局风险；zcode 会话滚动上跳根除）** | MD5 `4855aa3b06f3f909d88cba4680f826af` |
| 2.2.27 | 184 | GitHub CI `45086834094`（成功，2026-11-23 已发） | **R101 左抽屉背景两模块重叠官方坏遮罩中和（R98 注入遮罩作废替换；11-19 换版指纹 iwwdt9 把官方 drawerMask 搞成 232px 不透明块 z1200 压抽屉 z71 之上=「两个模块重叠」真因；两层坏遮罩 transparent+pe:none 中和 + document 捕获级点外关闭→closeDir 官方按钮；零自建模块零 z 写入；仿真终验开态无遮块+点外关闭+开关豁免）** + R99 -1005 闪断静默自动重试（3090/rc 首载「网络连接中断」弹一次才正常根因；至多 2 次×1.2s 轻提示条，didCommit 复位额度） + R100 网关侧 3090/rc 裸参化（随网关 v51 已生效，与本包无耦合） | MD5 `a38d130c99feb1b517e79f615787a0fe` |
| 2.2.28 | 185 | GitHub CI `46222087584`（成功，2026-11-29 已发） | **R102 巨魔唤起根修（根因不是 tipa 格式：2.2.27 包本身合法——PK 头正常、无 _CodeSignature、无 embedded.mobileprovision；真因是 apple-magnifier:// 的 open 回调回 true 但巨魔没接管＝假成功，以及把 App 沙箱 tmp 里的 file:// 交给外部 App 必然读不到。改：scheme 串行级联 + 1.8s 前台态复核判假成功再降级；下载包 stage 到 Documents/Updates 并开 UIFileSharingEnabled/LSSupportsOpeningDocumentsInPlace 让巨魔能从「文件」选到；新增 LSApplicationQueriesSchemes；兜底给手选包指引 + 先删旧签名版否则报 171）。R101 侧边栏重叠修复本身 11-29 复测仍有效（遮罩 232px z1200 压侧栏 z71 → transparent+pe:none 后 280px 完整，点外部与触摸关闭均 fired=1），手机没生效是因为从没装上 184（网关 UA 最新只到 DSHios/183、184 零次）** + 版本文案 1..88 | MD5 `a28489bbfe14b0cb1dd4886e63309251` |
| 2.2.29 | 186 | GitHub CI `46235584051`（成功，2026-11-29 已发） | **R103 抽屉双层背景根修（真凶=App 注入适配层把官方抽屉「容器白底 vcssFG_sidebarCol z1200 252px 全高」与「内容根 OgAdAW_root quietBars 0.7 白纱 z10050 自适应高 79..872」几何改脱钩——双层宽高双双错位；老总 iPhone 截图顶层缺口 79pt=注入层 padding 公式 59+6+14 逐点吻合排除原生层；仿真 harness 全量抽出 iosCompatShims 31 个 shim base64 分块注入 WebKit 逐点复现 79/872 垂直错位后落修；修法=[class*=sidebarCol] [class*=root] 强制 width/min-height 100%+不透明白+去阴影圆角，白面收敛为容器唯一层，结构上不可能再脱钩；模拟器终验 252x932 全高单层无缝）** + 版本文案 1..89 | MD5 `66e67f7bc90545fa56d9eb6c13cff5e5` |
| 2.2.30 | 187（run_number 实到 187，与清单声明一致） | GitHub CI `46331039227`（成功 1m52s，2026-11-30 已发；闸门 112 绿 / 0 红 · src=83d5b01250dc · CI 侧 Verify regression gate 通过；annotation「有 1 项无法校验＝DSH 前端死循环，零注入裸页同样复现」属连坐非本包回归） | **R104 点会话框弹不出键盘根修（必须先点一次「权限」才弹键盘=共享授权态在救场：桌面换版后哈希前缀全翻 `uWtHQG_input`/`VYXhfG_*`/`bqwvaa_*` 命中 0，键盘三层 shim 认会话框的判据集体判空 → Layer A 不武装授权窗 → Layer C focusin 立刻 blur → activeElement 掉 BODY 不弹键盘；次生缺陷 `hitSend` 的 `_trailing button:last-of-type` 误命中模型选择器每点必开 1200ms 假发送抑制。改=新建公共判定层 dshComposerRoot/dshInComposer/dshIsEditable/dshTapInComposer 一律走活选择器（composerStack/contenteditable/textarea/role=textbox），兜底 root 就地向上 ≤4 层且父高 <50% 视口，触点只认顶层 elementFromPoint（禁 elementsFromPoint 穿透遮罩），Layer C 只认 composerTapUntil 单证据源（禁「用户刚摸过屏幕」，守 2.1.1 切会话不弹键盘），hitSend 收窄，事件面补 pointerdown capture。活体 3083 T0-T6 全绿，改前基线恰只红 T2 证明修的是真病灶；附带查实页面侧第 4 层竞争者=dsh-anywhere-hub 插件 installComposerFix v2 自绑最外层 prototype.focus 且判据 `CHtLlW_*`/`riMk1q_*` 已过期——只报不改）** + 版本文案 1..90 | MD5 `b8f482e08b4f591d6d3a18d92dcbbe56` · 4964387 B |
| 2.2.31 | 188（run_number 实到 188，与清单声明一致） | GitHub CI `46336219852`（成功 1m4s，2026-11-30 已发；闸门 112 绿 / 0 红 · src=4e5fbbaa939d · headSha=0294147 · CI 侧 Verify regression gate 通过；annotation「有 1 项无法校验＝DSH 前端死循环」属连坐非本包回归） | **R105 键盘弹不出原生层根修（187 确认已装机而症状原样复现，证明 R104 只修了一半。真机信标定性：网关 DSHKB send 0 条 → 插件 CHtLlW_primary 命中 0 → suppressUntil 恒 0 → 插件与 App 全部 prototype.focus 桩全程哑火属惰性非拦截，R104 附带那条「第 4 层在拦聚焦」判断作废；DSHKB assist 170 条且 y=681 占 62 条含 01:13 同位置 8 连点 → 手指确落在 composerStack 内、focus() 已执行未抛错而键盘没弹 → 断点在 JS 之外。真因=ViewController.swift:145 R73 的 swizzle `{ _ in UIView(frame:.zero) }` 每次 getter 新建实例，UIKit 响应者切换/reloadInputViews/键盘帧变更时反复读 inputAccessoryView 并按对象身份比对新旧，身份恒不定即反复拆重建宿主，iOS 15/16 把正在建立的键盘事务中途 abort；点原生「权限」钮触发一轮 responder churn 重置卡死事务故下一次 focus 才弹，与「必须先点一次权限」逐字吻合；R76 只躲 nil 未躲实例不稳定，所以 2.2.5 起一直只是偶发。改=accessory 换进程内缓存单例 dshEmptyAccessory（0 高+isUserInteractionEnabled=false+autoresizingMask=[]）身份恒定、辅助条照样没有；另加只读取证探针 dshBeacon 走已验证可达的 3090 __beacon 通道，swizzle 后 2s 打 acc same 自检、键盘态翻转打 kbshow ov，判层口径：有 assist 无 kbshow=原生吞键盘、两者都有=键盘真弹出、assist 都没有才回 JS 链。实测载体声明：本机无 Mac 无真机，原生输入链路无法在此实测，活体浏览器绿灯不给原生层背书（C12/R74 口径），装机后以 ua=DSHios/188 + acc same=1 + kbshow=1 三条定案。IOS_COMPATIBILITY 记 C16、自检第 12 条补「必须缓存单例不得每次新建」、新增第 15 条双路信标口径）** + 版本文案 1..91 | MD5 `fca24477cc5e54a090a51c39870d10fb` · 4966346 B |
| 2.2.32 | 189（run_number 实到 189） | GitHub CI `46880194640`（成功，2026-12-02 已发；闸门 112 绿 / 0 红 · src=d38d783c090c · headSha=479430a · CI Verify regression gate 通过；annotation「有 1 项无法校验＝DSH 前端死循环」属连坐非本包回归） |**R106 非 DSH 页顶部状态栏避让（归属判定收紧到同 host+同端口，`isFullBleedDSHPage`；9009/19999/百度/DeepSeek/豆包统一 `view.safeAreaInsets.top`，机型差异由系统给）** + 版本文案 1..92 | MD5 `c4c438d6368f4185612c1ee2f29f8e3c` · 4967119 B |
| 2.2.33 | 191（AppDelegate 写 190，CI run_number 实到 191，包内实读 191） | GitHub CI `46886584051`（run 191，成功，2026-12-02 已发；闸门 112 绿 / 0 红 · src=d7e189b17156 · headSha=192d53e · CI Verify regression gate 通过；首次触发 `46883847931` 排队 15 分钟被 GitHub 取消、steps 全空非编译失败，重触发成功） | **R107 顶部锚点改 safeAreaLayoutGuide 结构避让（外部页 constant=0、DSH 页负偏移回物理顶、DOM 探针双确认、didCommit 延迟兜底；9009/19999/百度/DeepSeek/豆包真机不再顶穿）** + 版本文案 1..93 | MD5 `7660e2f53413e8a9481f799b70a45ff3` · 4966732 B | 
| 2.2.34 | 193（AppDelegate 写 191，CI run_number 实到 193，包内实读 193） | GitHub CI `47011400751`（run 193，成功，2026-12-03 已发；闸门 112 绿 / 0 红 · src=e50a67d05732 · headSha=3099ea3 · 首次触发 `47010829828` 因改代码未重跑闸门被 Verify regression gate 硬拒，重跑凭证后通过） | **R108 隧道归属按服务路径判（只有 dsh/dsh/ 全屏，9009/19999/sudoku/cli 一律避让；直连改 host+port 配对匹配；12 URL 模拟全绿）** + 版本文案 1..94 | MD5 `dabd9cf4743f9a71ea304ea64f3e2135` · 4967673 B |
| 2.2.35 | 195（AppDelegate 写 192，CI run_number 实到 195，包内实读 195） | GitHub CI `47042546061`（run 195，成功，2026-12-03 已发；闸门 112 绿 / 0 红 · src=478fef1771ae · headSha=15fcdd8 · 首次触发 `47041920045` 因 R109 编辑误补右花括号致 loadURLString 的 mainDSHURL 写入悬空、Archive 编译失败，修正后通过） | **R109 直连分支剔除 lastURL 自匹配（候选=mainDSHURL+defaultURL+knownDSHPairs 持久化主控地址；外部页永远避让、DSH 页靠 DOM 探针兜底贴顶；12 场景模拟全绿）** + 版本文案 1..95 | MD5 `8add1c328d7593c5260f784c85680730` · 4969622 B |
| 2.2.22 | 178 | GitHub CI `44913668295`（成功，2026-11-21 已发） | **R92 v3b CSS 预 paint 层（html.dark 作用域覆写 shadcn 语义变量——弹层第一帧配色由 CSS 决定=根上无白可画；radix 传送门/对话框/菜单全作用域；JS 守卫降为兜底；仅 other 页注入+样式随轮询自愈）** + 版本文案 1..80 | MD5 `f00e359f6625c378d25b180e6011079c` |

| 2.2.23 | 180 | GitHub CI `44923310736`（成功，2026-11-22 已发） | **R94 半屏黑修复（R89/R92 限高误伤 ZCode 主框架 839→578；条件改「底部真超屏」+贴合 vh-顶部-12；主框架不误伤、真超屏弹卡钳屏内；⚠️ 流程教训：R94 轮误只提交 REGRESSION 漏 Swift/VERSION，CI 构建了无修复的 2.2.22-179 作废重发）** + 版本文案 1..81 | MD5 `12a9e3aceba766b5e013b9864cd04ad8` |



## 七、闸门自身踩过的坑（复用必读）



1. **跨 IIFE 作用域调函数 = ReferenceError 被吞**：`num/setP/sbHeight` 定义在 4154 行边界之后的块里，`applySidebarInset` 所在块调不到 —— `fixPageHeadFab` 第一版因此「每 3 秒都跑、却什么都没写进去」。新函数一律**自包含**（局部 `setPI`、就地 parseFloat），并必须实测「内联样式真的写进去了」才算修完。



2. **z-index 出不了别人的 stacking context**：fab z=1000 挂在 overlayLayer(z=20) 里，被根 context 的 pageHead(z=999) 压住 —— 抬 fab 自身没用，要么降对方、要么换宿主。



3. **验证「没修好」先查「跑没跑」再查「对不对」**：先手工复算判定条件确认逻辑无误，再查作用域/调用链，两步定位。



3. **验证「没修好」先查「跑没跑」再查「对不对」**：先手工复算判定条件确认逻辑无误，再查作用域/调用链，两步定位。



4. **锚点断言不能拿「默认态 DOM 命中数」当判据**（v1.0.126 第一版实测误报 97/134）：`viewOptionsMenu`/`modal`/`questionDialog` 等惰性组件默认态本来就不在 DOM 里。正确判据是双层：关键锚点跨四态（主页/抽屉/会话/插件页）任一命中即活 + 硬断言；全量 134 锚点对「DSH 自有 CSS 规则文本」做子串体检、只记录趋势不拦截。



5. **CSS 规则文本必须排除自家注入样式表**：我们注入的 `[class*=` 选择器包含所有锚点字符串，不排除就 100% 自证通过。识别铁证：含 `[class*=` / `[class^=` / `[class$=` 的样式表即注入层（DSH 自己从不用属性子串选择器）。实测 202 张样式表里 9 张是自家的，剩余 138 万字符才是权威语料。



6. **一次性公告弹窗要按用户路径处理**：费用插件的 `dialog.cm-billion-notice`（居中 fixed 模态）会盖住抽屉上半部并干扰齿轮 `elementFromPoint`，制造两条假红。它是插件 UI，App 侧不动（改动只在 App 侧铁律），闸门模拟用户点「知道了」+ 抽屉扫描跳过 fixed 祖先链。



## 八、闸门如何强制：发布凭证 + CI 卡口（v1.0.126 定版）



> 老总原话驱动：「重复问题重复出现，如何根治」。前两条（锚点换不变量、补丁通用化）治「怎么修」，



> 本节治「**不修能不能混过去**」—— 以前跑不跑闸门全靠自觉，CI 只要 commit 就打包，这才是流程层真漏洞。



### 机制



```



node _diag/regression.js（本地，三尺寸 35 断言）



   └─ 全绿 → 写 _diag/gate-result.json（发布凭证）



        { ok, pass/fail, version, dshFingerprint, anchorCritical,



          sourceHash: sha256(ViewController.swift), finishedAt }



git commit + push（凭证随仓库提交）



   └─ CI「Verify regression gate」步骤：python3 _diag/verify_gate.py



        ├─ 凭证不存在            → exit 1（没跑闸门）



        ├─ ok != true / fail != 0 → exit 1（跑了但红）



        ├─ sourceHash ≠ 现场 sha256 → exit 1（跑完又改代码）



        ├─ version ≠ 现场 VERSION  → exit 1（改版本没重跑）



        └─ anchorCritical.dead 非空 → exit 1（关键锚点失效 = DSH 改版）



```



### 四条拒绝路径实测（2026-10-20）



| 场景 | 结果 |

|---|---|

| 缺凭证 | exit 1 `缺少 _diag/gate-result.json` |

| 闸门红（ok=false） | exit 1 `回归闸门未通过（fail=3）` |

| 跑完闸门又改代码 | exit 1 `凭证 80a9625ac832 ≠ 现场 d82e16d09d3f` |

| 版本不符 | exit 1 `凭证版本 9.9.9 ≠ 现场 VERSION 1.0.125` |

| 正常全绿 | exit 0 放行 |



### 日常动作（每次发版）



1. 改完代码 → `python _diag/_extract_js.py && node --check _diag/app_inject.js`



2. `node _diag/regression.js`（约 2 分钟，需 3083 在线 + 计划任务拉起 DSH Desktop）



3. 全绿 → `git add` **逐个文件**（禁目录通配）→ commit + push → CI 自动校验凭证



4. 凭证里的 `dshFingerprint` 是 DSH 换版哨兵：DSH 官方前端一换版指纹必变，



   此时若关键锚点也死，闸门直接红 —— 这就是「换版即暴露」而非「用户先发现」。



### 已知边界（如实声明）



- 凭证是本地生成、随仓库提交的 JSON，理论上可手工伪造 —— 但伪造它需要**故意**绕过，



  与「防呆+防懒」的定位匹配；真要强对抗需 CI 内跑 Playwright + DSH 环境，macOS 免费算力跑不动。



- 55/134 惰性锚点（提问卡/下拉/灯箱等）闸门够不着，只做健康度趋势记录。

- 🔴 **闸门只测页面层（WKWebView 里的 DOM/CSS/JS），原生层（constraint/contentInset/scrollView 位移、



  归属判定、导航流程）永远测不出** —— R18（125~129 四版白修）就是这个盲区造成的。



  原生类问题只能靠：真机截图逐条带像素对拍 + 代码评审 + 老总真机验收。

