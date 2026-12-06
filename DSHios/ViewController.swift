import UIKit
import WebKit
import Network
import AudioToolbox
import Speech
import AVFoundation
import UserNotifications
import Vision
import CryptoKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// 主界面：全屏 WKWebView，与电脑桌面端 DSH 布局完全一致（无任何原生地址栏/工具栏遮挡）。
/// 原生只在「连不上」时接管：错误浮层 + 重试；右下角一个半透明小按钮用于换地址/看版本。
final class ViewController: UIViewController, UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    // MARK: - 2.0 原生增强属性（灵动岛 / 后台延时保活与推送 / Vision 离线 OCR）
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var isExecutingTask: Bool = false
    private var currentTaskTitle: String = "会话执行"
    private var currentStepText: String = "正在处理中..."
    #if canImport(ActivityKit)
    private var currentLiveActivity: Any? = nil
    #endif

    private var webView: WKWebView!
    private var activityIndicator: UIActivityIndicatorView!
    private var errorOverlay: UIView!
    private var errorTitleLabel: UILabel!
    private var errorDetailLabel: UILabel!
    private var menuButton: UIButton!
    /// 悬浮按钮的右缘约束：constant 越小越靠右，收起态为负值（把按钮推出屏幕外）。
    private var menuTrailingConstraint: NSLayoutConstraint!
    /// 🔴 R58：centerY 约束常驻引用（右缘手势全程跟手指高度，不再只在 began 取一次）
    private var menuCenterYConstraint: NSLayoutConstraint!
    private var navigationTimer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var hasLoadedOnce = false
    // MARK: v2.1.20 线路兜底（自动切换备用线路 1-4）
    /// 当前服务的线路链：[0]=主线路，[1..]=备用线路（不限条数）。单线路服务链长 1，行为与旧版完全一致。
    private var failoverChain: [String] = []
    /// 当前生效线路下标（成功后保持，下次启动从记住的线路起步，避免每次都先撞 3 次坏线路）。
    private var failoverIndex: Int = 0
    /// 当前线路连续失败次数（同一线路累计 3 次 → 切下一条）。
    private var failoverFails: Int = 0
    /// 兜底重载期间保持链首的 DSH 归属标记（同一服务的镜像线路，页面归属一致）。
    private var failoverMarkDSH: Bool = true
    /// 同线路重试的延时任务句柄（新导航开始时撤销，防叠加）。
    private var failoverRetryWork: DispatchWorkItem?
    /// 轻提示条（线路切换过程对用户可见）。
    private var failoverToast: UILabel?
    /// R99（v2.2.27）：-1005 瞬时闪断的静默自动重试额度（didCommit 网络腿成功即复位；用尽才弹错误浮层）。
    private var connLostAutoRetriesLeft: Int = 2
    /// 同一线路的最大尝试次数。
    private let failoverMaxFails = 3
    /// 401 token 页自动换票重试的防重入标志（防止 didFinish→重载→didFinish 死循环）。
    private var isTokenRetryInFlight = false
    /// 3083 Pocket 握手自动重试防重入（503 握手页 → 清 cookie 重载一次）。
    private var isPocketRetryInFlight = false
    /// 白屏自诊断采样计时器（多次采样把 JS 崩溃画到浮层，而不是留一个纯白屏）。
    private var diagnoseTimers: [Timer] = []

    // MARK: 键盘避让与安全区（v1.0.70）
    /// WebView 顶部约束：DSH 页面 = 0（顶栏自绘背景延伸到状态栏后），外部网页 = safeAreaInsets.top
    private var webViewTopConstraint: NSLayoutConstraint!
    /// WebView 底部约束：键盘弹出时 = 键盘高度（压缩视口让输入框始终可见，顶栏纹丝不动）
    private var webViewBottomConstraint: NSLayoutConstraint!
    /// DSH 服务的 host:port（用于区分 DSH 页面与外嵌免费网页对话等第三方页面）
    private var dshServiceHost: String?
    /// 当前页面是否为 DSH 服务的权威运行时标记（通用适配任意玩家的任意 IP 与端口）
    private var isCurrentServiceDSH: Bool? = true
    /// 键盘当前是否可见
    private var isKeyboardVisible = false
    /// 键盘遮挡高度（pt）。下发给页内脚本，让输入框滚到键盘正上方。
    private var keyboardOverlap: CGFloat = 0
    /// 页内「键盘意图协议」是否就绪（网关补丁 mobilefix.js v33+ 暴露 `window.__zcrcKbWill`）。
    /// 就绪时键盘避让改为「一次性换高 + 页内合成层滑行」，整页只重排一次；
    /// 未就绪（补丁过旧 / 非 ZCode 页面）仍走逐帧动画，绝不改变别人的页面行为。
    private var motionPatchReady = false
    /// 键盘事件序号：快速连点（弹→收→弹）时，延迟换高的闭包必须作废，否则会把高度写回旧值。
    private var kbEventSeq = 0

    // MARK: 整页滚动锁（v1.0.129）
    /// 页内探针确认「这是 DSH 主控页」的运行时标记。
    /// 判据与 App 侧注入隔离完全一致：#root + DSH 移动框架特征
    /// （`data-mobile-nav="frame"` / `composerStack` / `headerCorner`）。
    /// **只认这个标记来锁滚动** —— 绝不按 host/端口猜，否则 9009 等自建仪表盘
    /// 与 DSH 同主机同域名时会被一起锁死（老总的仪表盘必须能自由滚）。
    private var domConfirmsDSHPage = false
    /// 当前页面是否处于「整页锁死」状态：顶栏/底栏钉死，只有会话内容区自己滚。
    private var pageScrollLocked = false

    /// 语音听写识别器与音频引擎（调用 iOS 原生语音听写）
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var isDictating = false
    private var lastRecognizedText = ""

    /// 悬浮菜单按钮：收起时只从右缘露出一条把手，展开后完整可见。
    private var menuButtonExpanded = false
    /// 展开后的自动收起计时器（「不用了自动隐藏」）。
    private var menuAutoHideTimer: Timer?
    /// 🔴 R75：右缘条带竖滑手势（宽 rightStripWidth 全高）——沿右缘上下滑即可唤出/调高鲸鱼。
    ///   UIScreenEdgePanGestureRecognizer 只认「贴死物理边缘 + 横向起手」，竖滑它不 begin。
    private var rightStripPan: UIPanGestureRecognizer?

    /// 悬浮按钮边长（44pt 精致小巧圆形）。
    private static let menuButtonSide: CGFloat = 44
    /// 收起时从右缘露出的宽度。
    /// v1.0.74：v1.0.73 改成整颗露出，用户反馈「悬浮按钮没有隐藏了」。
    /// 收起态只留 14pt 一条细把手贴在右缘（不再是被裁掉的半个圆，也不再整颗占屏）。
    private static let menuCollapsedPeek: CGFloat = 14
    /// 展开态距右缘的间距。
    private static let menuTrailingInset: CGFloat = 10
    /// 展开后静置多久自动半隐藏（3 秒后自动隐藏一半）。
    private static let menuAutoHideDelay: TimeInterval = 3.0
    /// 🔴 R75：右缘竖滑条带宽（从物理右缘往左）。条带内竖向主导的滑动即唤鲸、全程调高。
    private static let rightStripWidth: CGFloat = 24

    /// 收起态右缘约束值：正值把按钮推出屏幕，只留 `menuCollapsedPeek` 宽在屏内。
    /// 约束语义是 `button.trailing = safeArea.trailing + constant`，
    /// 所以正值 = 往屏幕右外侧推，负值 = 从右缘往内缩。
    private static var menuCollapsedConstant: CGFloat {
        menuButtonSide - menuCollapsedPeek
    }
    /// 展开态右缘约束值。
    private static var menuExpandedConstant: CGFloat {
        -menuTrailingInset
    }

    /// 🔴 R73（v2.2.2）：移除 WKWebView 键盘上方的系统表单辅助条（↑↓完成，约 90px）。
    ///   该条横在页面内容和键盘之间，小屏上把会话框顶离键盘顶一大截（老总令「还要下移」）。
    ///   一次性把 inputAccessoryView 的实现换成零高空视图；只影响外观层，不影响键盘/输入本身。
    ///   🔴 R76（v2.2.5）：严禁返回 nil —— iOS 15/16 上 WebKit 的键盘创建/恢复事务依赖
    ///   accessory 视图生命周期，nil 会间歇性把键盘弹出 abort（弹不出 / 弹了秒收，
    ///   2.2.3 起真机偶发）；零高空 UIView 外观同样没有辅助条，键盘生命周期完整（C13）。
    ///   🔴 R105（v2.2.31）：**严禁每次调用新建实例**。UIKit 在响应者切换、`reloadInputViews`、
    ///   键盘帧变更过程中会**反复读这个 getter 并按对象身份比较**（新旧 accessory 不同 →
    ///   拆掉旧宿主、重建新宿主）。原写法 `UIView(frame: .zero)` 每次返回新对象，于是每次读都
    ///   触发一轮宿主拆建，iOS 15/16 上会把正在建立的键盘事务中途 abort —— 表现正是
    ///   「点会话框 focus() 成功但键盘不弹」；而点一次原生按钮会再来一轮 responder churn，
    ///   把已卡死的事务重置，下一次 focus 才成功 —— 与老总 2026-11-30 真机描述逐字吻合。
    ///   修法：返回**进程内唯一缓存实例**，身份恒定，外观仍是 0 高（辅助条照样没有）。
    private static let dshEmptyAccessory: UIView = {
        let bar = UIView(frame: .zero)
        bar.isUserInteractionEnabled = false
        bar.autoresizingMask = []
        return bar
    }()

    private static func dshRemoveFormAccessoryBar() {
        struct Once { static var done = false }
        if Once.done { return }
        Once.done = true
        guard let method = class_getInstanceMethod(WKWebView.self, Selector(("inputAccessoryView"))) else { return }
        let block: @convention(block) (AnyObject) -> AnyObject? = { _ in ViewController.dshEmptyAccessory }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func makeErrorBridge(owner: ViewController) -> WKScriptMessageHandler {
        return ErrorBridge { [weak owner] message in
            owner?.recordWebError(message)
        }
    }

    /// 🔴 R91（v2.2.18）换版缓存混载自动自愈桥：页面侧检测到「本页 chunk 与服务器当前
    ///    HTML 引用不一致」（桌面已换版、手机缓存混载）时 postMessage 本桥 → 原生清缓存重载。
    ///    限频：10 分钟一次（防服务器端本身错配时的无限重载循环）。
    private static var lastCacheHealAt: Date = .distantPast
    private static func makeCacheHealBridge(owner: ViewController) -> WKScriptMessageHandler {
        return CacheHealBridge { [weak owner] in
            let since = Date().timeIntervalSince(lastCacheHealAt)
            guard since > 600 else {
                NSLog("[R91] 缓存自愈请求被限频（距上次 %.0fs）", since)
                return
            }
            lastCacheHealAt = Date()
            NSLog("[R91] 缓存混载确认 → 自动清缓存重载")
            DispatchQueue.main.async {
                owner?.clearWebCacheAndReload()
            }
        }
    }

    private final class CacheHealBridge: NSObject, WKScriptMessageHandler {
        let onHeal: () -> Void
        init(onHeal: @escaping () -> Void) { self.onHeal = onHeal }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            onHeal()
        }
    }

    private final class ErrorBridge: NSObject, WKScriptMessageHandler {
        let onMessage: (String) -> Void
        init(onMessage: @escaping (String) -> Void) { self.onMessage = onMessage }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if let text = message.body as? String { onMessage(text) }
        }
    }

    /// 页内探针 → 原生：这个文档是 DSH 主控页（v1.0.129）。
    ///
    /// 为什么不让原生自己猜：DSH 可以部署在任意 IP / 任意端口 / 内网穿透域名上，
    /// 而 9009 自建仪表盘、外部大模型网页可能与 DSH **同主机同域名**，
    /// 按 host 或端口判定必然误伤（老总的仪表盘必须能自由上下滚）。
    /// 唯一精确的判据是页内 DOM 特征，所以由页内探针回报，原生只认这份回报。
    private static func makePageKindBridge(owner: ViewController) -> WKScriptMessageHandler {
        return PageKindBridge { [weak owner] isDSH in
            owner?.updatePageScrollLock(domIsDSH: isDSH)
        }
    }

    private final class PageKindBridge: NSObject, WKScriptMessageHandler {
        let onKind: (Bool) -> Void
        init(onKind: @escaping (Bool) -> Void) { self.onKind = onKind }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if let text = message.body as? String {
                onKind(text == "1")
            } else if let flag = message.body as? Bool {
                onKind(flag)
            }
        }
    }

    private static func makeFileTransferBridge(owner: ViewController) -> WKScriptMessageHandler {
        return FileTransferBridge { [weak owner] info in
            owner?.handleIncomingFile(info)
        }
    }

    private final class FileTransferBridge: NSObject, WKScriptMessageHandler {
        let onFile: ([String: Any]) -> Void
        init(onFile: @escaping ([String: Any]) -> Void) { self.onFile = onFile }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if let dict = message.body as? [String: Any] {
                onFile(dict)
            }
        }
    }

    /// 接收前端导出的文件并唤起系统级保存与分享（ShareSheet / 保存到文件）
    private func handleIncomingFile(_ info: [String: Any]) {
        guard let name = info["name"] as? String,
              let base64 = info["base64"] as? String,
              let data = Data(base64Encoded: base64) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let tempDir = FileManager.default.temporaryDirectory
            let targetURL = tempDir.appendingPathComponent(name)
            do {
                try data.write(to: targetURL)
                let activityVC = UIActivityViewController(activityItems: [targetURL], applicationActivities: nil)
                if let popover = activityVC.popoverPresentationController {
                    popover.sourceView = self.menuButton ?? self.view
                    popover.sourceRect = self.menuButton?.bounds ?? CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
                }
                self.present(activityVC, animated: true)
            } catch {
                let alert = UIAlertController(title: "保存失败", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    private static func makeVoiceInputBridge(owner: ViewController) -> WKScriptMessageHandler {
        VoiceInputBridge { [weak owner] dict in
            guard let self = owner,
                  let action = dict["action"] as? String else { return }
            if action == "toggle" {
                DispatchQueue.main.async {
                    self.toggleVoiceDictation()
                }
            } else if action == "stop" {
                DispatchQueue.main.async {
                    self.stopVoiceDictation()
                }
            }
        }
    }

    private final class VoiceInputBridge: NSObject, WKScriptMessageHandler {
        let onAction: ([String: Any]) -> Void
        init(onAction: @escaping ([String: Any]) -> Void) { self.onAction = onAction }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if let dict = message.body as? [String: Any] {
                onAction(dict)
            }
        }
    }

    private static func makeAppUpdateBridge(owner: ViewController) -> WKScriptMessageHandler {
        VoiceInputBridge { [weak owner] dict in
            guard let self = owner else { return }
            let action = dict["action"] as? String ?? "check"
            DispatchQueue.main.async {
                if action == "install", let urlStr = dict["url"] as? String, !urlStr.isEmpty {
                    self.installViaTrollStore(remoteURLString: urlStr)
                } else {
                    self.checkForAppUpdates(manual: true)
                }
            }
        }
    }

    // MARK: - 2.0 原生统一消息通道 (dshNativeBridge)
    private static func makeNativeBridge(owner: ViewController) -> WKScriptMessageHandler {
        VoiceInputBridge { [weak owner] dict in
            guard let self = owner else { return }
            let channel = dict["channel"] as? String ?? ""
            let action = dict["action"] as? String ?? ""
            let payload = dict["payload"] as? [String: Any] ?? [:]
            
            DispatchQueue.main.async {
                if channel == "ocr" {
                    self.presentNativeOCRActionSheet()
                } else if channel == "task" || channel == "live_activity" {
                    let title = payload["sessionTitle"] as? String ?? payload["sessionName"] as? String
                    let step = payload["stepText"] as? String
                    let isFin = payload["isFinished"] as? Bool ?? (action == "finish" || action == "end")
                    self.handleTaskStatusUpdate(action: action, title: title, stepText: step, isFinished: isFin)
                }
            }
        }
    }

    /// 2.0 任务执行状态调度：驱动灵动岛、锁屏实时卡片与后台推送
    private func handleTaskStatusUpdate(action: String, title: String?, stepText: String?, isFinished: Bool) {
        if let t = title, !t.isEmpty {
            if t.contains("Generate the session tit") || t.contains("Generate the session") {
                currentTaskTitle = "新会话"
            } else {
                currentTaskTitle = t
            }
        }
        if let s = stepText, !s.isEmpty { currentStepText = s }
        
        if action == "start" {
            isExecutingTask = true
            updateLiveActivity(step: currentStepText, finished: false)
        } else if action == "step" || action == "update" {
            isExecutingTask = true
            updateLiveActivity(step: currentStepText, finished: false)
        } else if action == "finish" || action == "end" || isFinished {
            isExecutingTask = false
            updateLiveActivity(step: "已完成所有步骤与工具调用", finished: true)
            sendTaskCompletionNotification(sessionTitle: currentTaskTitle, detail: currentStepText)
        }
    }

    /// 任务完成本地通知：退入后台时滑出系统横幅
    private func sendTaskCompletionNotification(sessionTitle: String, detail: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = "DSH 任务执行完毕"
        content.body = "会话「\(sessionTitle)」已完成所有步骤与工具调用，点击查看结果。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    /// 灵动岛 (ActivityKit) 实时活动管理
    private func updateLiveActivity(step: String, finished: Bool) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.1, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        
        if let act = currentLiveActivity as? Activity<DSHTaskAttributes> {
            let state = DSHTaskAttributes.ContentState(stepText: step, isFinished: finished)
            Task {
                if finished {
                    await act.end(using: state, dismissalPolicy: .after(Date().addingTimeInterval(4.0)))
                    self.currentLiveActivity = nil
                } else {
                    await act.update(using: state)
                }
            }
        } else if !finished {
            let attrs = DSHTaskAttributes(sessionTitle: currentTaskTitle)
            let state = DSHTaskAttributes.ContentState(stepText: step, isFinished: false)
            do {
                let act = try Activity<DSHTaskAttributes>.request(attributes: attrs, contentState: state, pushType: nil)
                self.currentLiveActivity = act
            } catch {}
        }
        #endif
    }

    // MARK: - 原生相机与 Vision 离线毫秒级 OCR
    func presentNativeOCRActionSheet() {
        let sheet = UIAlertController(title: "原生 OCR 识字与拍照", message: "基于苹果 Vision 纯端侧离线识别，不消耗网络，提取文字直填输入框", preferredStyle: .actionSheet)
        
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            sheet.addAction(UIAlertAction(title: "📸 拍照并提取文字 (Vision 离线 OCR)", style: .default) { [weak self] _ in
                self?.openImagePicker(sourceType: .camera)
            })
        }
        
        sheet.addAction(UIAlertAction(title: "🖼️ 从相册选择并提取文字", style: .default) { [weak self] _ in
            self?.openImagePicker(sourceType: .photoLibrary)
        })
        
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }
    
    private func openImagePicker(sourceType: UIImagePickerController.SourceType) {
        let picker = UIImagePickerController()
        picker.delegate = self
        picker.sourceType = sourceType
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }
    
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
        picker.dismiss(animated: true)
        guard let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage else { return }
        processImageWithVisionOCR(image)
    }
    
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
    
    private func processImageWithVisionOCR(_ image: UIImage) {
        guard let cgImage = image.cgImage else {
            showToast(message: "图片解析失败")
            return
        }
        
        showToast(message: "⚡ 正在进行离线 OCR 识别...")
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            let request = VNRecognizeTextRequest { req, err in
                guard let results = req.results as? [VNRecognizedTextObservation], err == nil else {
                    DispatchQueue.main.async {
                        self?.showToast(message: "未识别出文字或图片不清晰")
                    }
                    return
                }
                
                let lines = results.compactMap { $0.topCandidates(1).first?.string }
                let fullText = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                
                DispatchQueue.main.async {
                    if fullText.isEmpty {
                        self?.showToast(message: "未在图片中识别出有效文字")
                    } else {
                        self?.injectTextToWebViewComposer(text: fullText)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        self?.showToast(message: "✅ 已提取 \(lines.count) 行文字并回填到输入框")
                    }
                }
            }
            
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async {
                    self?.showToast(message: "OCR 识别出错: \(error.localizedDescription)")
                }
            }
        }
    }
    
    private func injectTextToWebViewComposer(text: String) {
        let b64 = Data(text.utf8).base64EncodedString()
        let js = "(function(){try{var t=decodeURIComponent(escape(atob('" + b64 + "')));var ta=document.querySelector('[data-lexical-editor=\"true\"], textarea, [contenteditable=\"true\"]');if(!ta)return;if((ta.hasAttribute('data-lexical-editor')||ta.isContentEditable)&&ta.__lexicalEditor){var editor=ta.__lexicalEditor;var lines=t.split('\\n');var stateObj={root:{children:lines.map(function(l){return{children:l?[{detail:0,format:0,mode:'normal',style:'',text:l,type:'text',version:1}]:[],direction:null,format:'',indent:0,type:'paragraph',version:1,textFormat:0,textStyle:''};}),direction:null,format:'',indent:0,type:'root',version:1}};var parsed=editor.parseEditorState(JSON.stringify(stateObj));editor.setEditorState(parsed);editor.focus();setTimeout(function(){var textNode=ta.querySelector('span[data-lexical-text=\"true\"]');if(textNode&&textNode.firstChild){var sel=window.getSelection();var r=document.createRange();r.setStart(textNode.firstChild,textNode.firstChild.length);r.collapse(true);sel.removeAllRanges();sel.addRange(r);document.dispatchEvent(new Event('selectionchange'));}},50);}else if(ta.tagName==='TEXTAREA'){ta.value=(ta.value?ta.value+'\\n':'')+t;ta.dispatchEvent(new Event('input',{bubbles:true}));ta.dispatchEvent(new Event('change',{bubbles:true}));ta.focus();}else{ta.innerText=(ta.innerText?ta.innerText+'\\n':'')+t;ta.dispatchEvent(new Event('input',{bubbles:true}));ta.focus();}}catch(e){}})();"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 累积 Web 侧异常，最多保留最近 4 条，供自诊断浮层展示。
    private func recordWebError(_ text: String) {
        let line = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        DispatchQueue.main.async {
            if self.webErrors.count >= 8 { self.webErrors.removeFirst() }
            if self.webErrors.last != line { self.webErrors.append(line) }
        }
    }

    /// didFinish 后多次延时采样 #root。
    /// 注意：didFinish 只代表 HTML 解析完，插件 bundle（约 14MB）还要再加载十几秒，
    /// 因此前几次采样允许为空——只有最后一次（约 25 秒后）仍空才判定白屏，避免误报。
    private func startWhiteScreenDiagnostics() {
        // 严禁对外部网页（仪表盘9009、千问、文心一言、豆包等）执行白屏诊断，避免误报！
        guard isOwnServicePage(url: webView?.url) else { return }
        diagnoseTimers.forEach { $0.invalidate() }
        // v1.0.120：插件 bundle（合计约 10MB）在巨魔冻结的 iOS 16.3 老机型上实测要 20~40 秒才能解析完，
        // 采样点整体后移，只有最后一针（70 秒）仍为空才判定白屏，避免误报。
        let delays: [TimeInterval] = [15.0, 35.0, 70.0]
        diagnoseTimers = delays.enumerated().map { index, delay in
            Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                // 最后一次采样才允许报警；前几次只负责提前确认页面已渲染。
                self?.sampleRoot(report: index == delays.count - 1)
            }
        }
    }

    private func stopWhiteScreenDiagnostics() {
        diagnoseTimers.forEach { $0.invalidate() }
        diagnoseTimers = []
    }

    private func sampleRoot(report: Bool) {
        guard isViewLoaded, view.window != nil else { return }
        let check = """
        (function () {
          var root = document.getElementById('root');
          var len = root ? (root.innerText || '').trim().length : -1;
          var kids = root ? root.children.length : -1;
          var hasBR = typeof Promise.withResolvers === 'function';
          var hasAt = typeof Array.prototype.at === 'function';
          var hasOwn = typeof Object.hasOwn === 'function';
          var hasTS = typeof Array.prototype.toSorted === 'function';
          // v1.0.105：DSH 官方前端（vendor 包）内含 RegExp 后行断言 lookbehind 正则字面量，
          // 而 lookbehind 需 Safari / iOS 16.4+ 才支持。必须用 new RegExp(字符串) 运行期探测——
          // 若写成正则字面量，在旧 WebKit 上本段诊断脚本自身会解析失败，什么都探不到。
          var hasLB = true;
          try { new RegExp('(?<=a)b'); } catch (e) { hasLB = false; }
          return JSON.stringify({ rootLen: len, rootKids: kids, withResolvers: hasBR, at: hasAt, hasOwn: hasOwn, toSorted: hasTS, lookbehind: hasLB });
        })()
        """
        webView.evaluateJavaScript(check) { [weak self] result, error in
            guard let self else { return }
            if let json = result as? String,
               let data = json.data(using: .utf8),
               let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let rootLen = info["rootLen"] as? Int ?? -1
                let rootKids = info["rootKids"] as? Int ?? -1
                // 页面压根没有 #root：说明它不是 DSH 单页应用（自建仪表盘 / 普通网页），
                // 这类页面本来就没有 #root，绝不能误报白屏，直接显形收工。
                if rootLen == -1 && rootKids == -1 {
                    self.stopWhiteScreenDiagnostics()
                    self.hideError()
                    self.hasLoadedOnce = true
                    self.revealWebView()
                    return
                }
                // 页面已经渲染出内容（有文本或已有子组件挂载）：撤掉诊断，正常显示。
                if rootLen > 0 || rootKids > 0 {
                    self.stopWhiteScreenDiagnostics()
                    self.hideError()
                    self.hasLoadedOnce = true
                    self.revealWebView()
                    return
                }
                // 尚未到判定时刻：插件可能还在加载，不打扰。
                guard report else { return }
                // 彻底解除系统版本硬阻断：本项目全面兼容 iOS 14 / iOS 15 / iOS 16 及以上
                // 严禁误判弹窗遮挡用户界面！
                let details = [
                    "#root 文本长度=\(info["rootLen"] ?? "?") 子节点数=\(info["rootKids"] ?? "?")",
                    "API: withResolvers=\(info["withResolvers"] ?? "?") at=\(info["at"] ?? "?") hasOwn=\(info["hasOwn"] ?? "?") toSorted=\(info["toSorted"] ?? "?") lookbehind=\(info["lookbehind"] ?? "?")"
                ]
                var parts = details
                if !self.webErrors.isEmpty { parts.append("JS 异常：" + self.webErrors.joined(separator: " ｜ ")) }
                self.errorTitleLabel.text = "页面白屏"
                self.showError(detail: "页面加载后未渲染（白屏）。\n" + parts.joined(separator: "\n"))
            } else if let error {
                self.showError(detail: "页面无响应，无法读取内容：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 首屏提前显形（v1.0.106）

    /// DSH 官方前端启动时要同步解析执行「已安装插件」的 client bundle。
    /// 实测本机两个 bundle 分别约 5.87MB / 5.60MB（合计 11.5MB，装的插件越多越胖），
    /// 全部下载只要 30ms（局域网），但**解析执行**在桌面 CPU 上约 3 秒，
    /// 在 iPhone（尤其巨魔 TrollStore 冻结在 iOS 16.3 的老机型，单核约为桌面 1/6~1/10）
    /// 上线性放大到 20~40 秒 —— 而 `window.load`（= didFinish）正好落在这之后。
    ///
    /// 实测时间线（10x CPU 降频，430x932 iPhone 视口）：
    ///   +0.73s readyState=interactive → +1.59s DOMContentLoaded
    ///   → 主线程连续阻塞 28s（就是那 11.5MB 插件的解析执行）
    ///   → +37.5s readyState=complete / window.load
    /// 也就是说页面早就画出来了，却被 `alpha=0` 遮住干等 didFinish。
    ///
    /// 这里改为「探测到 #root 有子节点（React 已挂载并出首帧）就立刻显形」，
    /// 不再死等 didFinish。真正白屏（#root 空）时依旧不显形，由白屏诊断报错。
    private var earlyRevealTimer: Timer?
    private var earlyRevealTicks = 0
    /// 探测在途标记：WebContent 进程被长任务占住时回包会延迟，期间不再重复下发，
    /// 避免积压上百个跨进程调用。
    private var earlyRevealInFlight = false
    /// didFinish 之后强制显形的兜底任务（v1.0.120）。
    private var revealFallbackWork: DispatchWorkItem?

    /// 每 250ms 轻量探测 #root 是否已有子节点；一旦有就立刻显形。
    /// 探测脚本极短（单次 querySelector + children.length），不会和主线程长任务抢资源。
    private func startEarlyRevealProbe() {
        stopEarlyRevealProbe()
        earlyRevealTicks = 0
        earlyRevealTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.isViewLoaded else { return }
            self.earlyRevealTicks += 1
            // 硬上限 4 分钟：真正异常时由导航超时 / 白屏诊断负责报错。
            // v1.0.120：超时后必须强制显形并收掉转圈，绝不让用户一直卡在加载态。
            if self.earlyRevealTicks > 960 {
                self.stopEarlyRevealProbe()
                self.activityIndicator.stopAnimating()
                self.revealWebView()
                self.sampleRoot(report: true)
                return
            }
            guard !self.earlyRevealInFlight else { return }
            self.earlyRevealInFlight = true
            self.webView.evaluateJavaScript(Self.firstPaintProbeJS) { [weak self] result, _ in
                guard let self else { return }
                self.earlyRevealInFlight = false
                let kids: Int
                if let n = result as? NSNumber { kids = n.intValue }
                else if let i = result as? Int { kids = i }
                else { kids = -1 }
                if kids > 0 { self.finishEarlyReveal() }
            }
        }
    }

    /// 「首帧真的画出来了」的统一判据（v1.0.120）。
    /// 关键点：`#root` 有子节点 ≠ 已出首帧 —— React 一挂载就会建一个全尺寸的空容器，
    /// 而插件 bundle 还在解析时里面什么都没有，此时显形就是一片纯白。
    /// 因此改用「有真实文字」或「有可见输入框」作为已绘制的证据。
    private static let firstPaintProbeJS = """
    (function(){
      var r = document.getElementById('root');
      if (!r) {
        // 非 DSH 单页（自建仪表盘 / 普通网页）：body 一有内容就算首帧到了
        return (document.body && document.body.children.length > 0) ? 1 : -1;
      }
      if ((r.innerText || '').trim().length > 0) return 1;
      var ed = r.querySelector('textarea, input, [contenteditable="true"]');
      if (ed) {
        try {
          var b = ed.getBoundingClientRect();
          if (b.width > 20 && b.height > 10) return 1;
        } catch (e) {}
      }
      return -1;
    })()
    """

    /// 首次发现页面已出首帧：停探测、停转圈、显形。幂等，重复调用无副作用。
    private func finishEarlyReveal() {
        stopEarlyRevealProbe()
        revealFallbackWork?.cancel()
        revealFallbackWork = nil
        hideError()
        hasLoadedOnce = true
        activityIndicator.stopAnimating()
        revealWebView()
    }

    /// didFinish 后的显形决策（v1.0.120 关键修复）：
    /// `didFinish` 只代表 HTML + 入口 JS 就绪。DSH 还要再解析执行合计约 10MB 的插件 bundle，
    /// 在巨魔冻结的 iOS 16.3 老机型上实测可达 20~40 秒 —— 这段时间 `#root` 还是空的，
    /// 一显形就是纯白一片，看起来「一直是白屏」。这里改为：
    /// `#root` 已有子节点 → 立刻显形；否则保持原生加载态（暗色底 + 转圈），等首屏探针接手。
    private func confirmFirstPaintOrKeepLoading() {
        webView.evaluateJavaScript(Self.firstPaintProbeJS) { [weak self] result, _ in
            guard let self else { return }
            let kids: Int
            if let n = result as? NSNumber { kids = n.intValue }
            else if let i = result as? Int { kids = i }
            else { kids = 1 }   // 取不到结果就按已就绪处理，绝不死等
            if kids > 0 { self.finishEarlyReveal() } else { self.scheduleRevealFallback() }
        }
    }

    /// 兜底：最多再等 75 秒，超时强制显形并做一次白屏诊断，绝不无限转圈。
    private func scheduleRevealFallback() {
        revealFallbackWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopEarlyRevealProbe()
            self.activityIndicator.stopAnimating()
            self.revealWebView()
            self.sampleRoot(report: true)
        }
        revealFallbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 75, execute: work)
    }

    private func stopEarlyRevealProbe() {
        earlyRevealTimer?.invalidate()
        earlyRevealTimer = nil
        earlyRevealInFlight = false
    }

    private var webErrors: [String] = []
    /// Web 内容进程被系统回收的次数（内存压力导致白屏的重要嫌疑指标）。
    private var terminateCount = 0

    /// 默认加载地址（纯净公开版占位示例，个人地址由用户在 App 内添加并持久化在本地沙盒）：
    private let defaultURL = "http://192.168.1.100:3083/"

    private struct Keys {
        static let lastURL = "DSHios.lastURL"
        static let urlVersion = "DSHios.urlVersion"
        static let currentURLVersion = 4
        static let layoutEdit = "DSHios.layoutEdit"
    }

    /// iOS 16 缺失的关键 Web API 兜底。页面构建目标定得比 16 高，
    /// 缺失任一都会导致启动脚本抛错白屏。每条只在原生不存在时补齐。
    static let iosCompatShims: [String] = [
        // ================= v1.0.129 整页滚动锁探针（必须排在数组第一位）=================
        // 老总真机实锤：顶栏、底栏（含会话框）跟着整页一起上下滑，键盘弹出/收起还各换一个位置。
        // 正确行为：顶栏/底栏钉死，只有中间会话内容区自己滚，键盘两态各自固定不许再滑。
        //
        // 为什么单独立一个最靠前的 shim：
        // 1. 后续任何一个 shim 抛错都**不会**连累它（它只依赖 DOM 判断 + 两条 postMessage）；
        // 2. 它同时承担「这是不是 DSH 页」的唯一判据 —— 原生只认它的回报，绝不按 host/端口猜；
        // 3. 判据与 App 侧注入隔离完全一致：#root + DSH 移动框架特征。
        //    外部大模型网页、9009 自建仪表盘、WorkBuddy 等一律零命中 → 不锁、不注入，保持原生滚动。
        """
        // 🔴🔴 R86（2026-11-19，ZCode 页全 shim 死亡的真凶）：window 级安装标志（__dshXxx）
        //   跨「同窗口导航」存活 —— /rc → 302 → /remote/v4 是同一个 window 换了个 document，
        //   所有 shim 的「if (window.__dshXxx) return; 防重装守卫」在新文档上一律早退，
        //   = ZCode 最终页上遮罩/主拍/防出屏网/全部适配 shim 集体死亡（沙箱实锤：
        //   脏标记观察者 11 秒零触发、fitFloats 不钳、老总真机「zcode 页面+弹出超出屏幕范围」）。
        //   修复：文档换代哨兵 —— window.__dshDocMark !== document 时，删除全部 __dsh* 安装
        //   标志（保 __dshNativeStatusBar/__dshSafeArea 系原生下发值），让后续 shim 在新文档
        //   上重新初始化。DSH 无重定向不受影响，本块零成本（一次属性比较）。
        if (window.__dshDocMark !== document) {
          var keepFlags = { __dshDocMark: 1, __dshNativeStatusBar: 1, __dshSafeArea: 1, __dshSafeAreaReady: 1, __dshSafeAreaDebug: 1, __dshSbMemory: 1, __dshNativeBottomInset: 1 };
          try {
            for (var dshK in window) {
              if (dshK.indexOf('__dsh') === 0 && !keepFlags[dshK]) { try { delete window[dshK]; } catch (eDel) {} }
            }
          } catch (eMark) {}
          window.__dshDocMark = document;
        }
        // 🔴🔴 R88（2026-11-19 深夜，老总真机铁证「Safari 打开没任何问题，dsh ios app 内嵌页面有问题」）：
        //   2.2.13 的文档换代哨兵把整套 DSH shim 军团在 ZCode 页唤醒了 —— 此前它们因旧 window
        //   标志在 ZCode 页一直是死的（=页面 pristine，「最开始的版本」）。被唤醒的状态栏守卫/
        //   出血钳制/几何修正/R86 钳制等 DSH 专属逻辑开始往 ZCode 页写样式 → 内容重叠 + 会话框
        //   漂移逐轮加重。铁证：同一页面 Safari（无注入）完美，App 内嵌（有 shim）崩坏。
        //   分流设计（🔴 不能在文档起点判定 —— root 还没长出来，R86 初版在此误判会把真机 DSH
        //   全 shim throw 杀死，闸门场景 F 已抓住）：window.__dshPageKind 延迟到 DOM 成熟判定
        //   （body+root 子节点出现才算数），主拍只服务 'dsh' 页；非 DSH 页 = 不跑任何扫描任务
        //   （回到 pristine），遮罩带由元素 3 的自愈定时器独立处理。
        window.__dshPageKind = 'pending';
        (function decidePageKind() {
          try {
            if (!document.body) { setTimeout(decidePageKind, 30); return; }
            var rootEl = document.getElementById('root');
            // SPA：root 存在但还没挂特征 → 再等等（封顶 6s，防极端页面永不判定）
            if (rootEl && rootEl.children.length === 0 && (window.__dshPkTicks = (window.__dshPkTicks || 0) + 1) < 200) {
              setTimeout(decidePageKind, 30);
              return;
            }
            var isDSH = !!(rootEl && document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]'));
            window.__dshPageKind = isDSH ? 'dsh' : 'other';
          } catch (ePg) {
            window.__dshPageKind = 'other';
          }
        })();
        (function () {
          if (window.top !== window) { return; }   // 只认主文档，iframe 一律不参与判定
          var POSTED = 0;
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function lockPage() {
            try {
              if (document.getElementById('dsh-ios-scroll-lock')) { return; }
              var st = document.createElement('style');
              st.id = 'dsh-ios-scroll-lock';
              // 页面本身不许滚；frame 高度跟随视口（键盘压缩视口时自动收高，
              // 不靠滚动去够输入框 → 会话框永远停在键盘正上方）。
              st.textContent = [
                'html, body {',
                '  overflow: hidden !important;',
                '  overscroll-behavior: none !important;',
                '  position: fixed !important;',
                '  inset: 0 !important;',
                '  width: 100% !important;',
                '  height: 100% !important;',
                '  max-height: 100% !important;',
                '}',
                '[data-mobile-nav="frame"] {',
                '  height: 100% !important;',
                '  max-height: 100% !important;',
                '  overflow: hidden !important;',
                '}'
              ].join('\\n');
              (document.head || document.documentElement).appendChild(st);
            } catch (e) {}
          }
          function report() {
            try {
              var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshPage;
              if (h) { h.postMessage('1'); POSTED = 1; }
            } catch (e) {}
          }
          function tick() {
            if (isDSH()) { lockPage(); if (!POSTED) { report(); } }
          }
          tick();
          var tries = 0;
          var timer = setInterval(function () {
            tries++;
            tick();
            if (tries > 150 || (POSTED && tries > 80)) { clearInterval(timer); }

          }, 400);
        })();
        """,
        // ================= R83 发热治理·统一轮询调度（2026-11-18，v2.2.12）=================
        // 老总报告「app 开着，手机发烫」。沙箱 A/B 化验（_diag/_heat_ab.cjs，带原生桥模拟，
        // 详见 REGRESSION.md R83）实锤：页面 JS 三家分账 —— 官方前端 ~1.0s/25s、App shim
        // 空转轮询 ~1.0s/25s、流式期间插件观察者 ~3.2s/25s。shim 的 14 个纯扫描环（菜单✕/
        // 灯箱/语音键/enterkeyhint/enrich/scanAndClean/CSS 安装器/旧版拆除器等）在页面静止
        // 时也在满周期扫 DOM，占 idle 页面 JS 约 4 成，是「开着不用也温热」的 App 侧主因。
        // 本块只提供两个公共设施，各环自己改装（fallback 原生 setInterval，永不破坏时序）：
        //   ① window.__dshPoll(fn, period, scan) —— 100ms 主拍统一调度器，document.hidden
        //      一票全停（锁屏/切后台 App 侧轮询即刻归零，不等 WebKit 节流）；
        //   ② window.__dshPageDirtyAt —— 全页脏时间戳（单个全页观察者，回调只写一个数，
        //      零成本）。scan=true 的环：距上次运行页面无任何突变 → 本拍只做一次比较即跳过；
        //      流式输出/页面交互期间突变不断、脏标记恒新 → 行为与旧 setInterval 完全一致
        //      （流式零回归）。
        //   几何/守卫/状态环一律保持原生 setInterval 分毫不动：fixAll 300ms（R39/R50/R53
        //   毒写兜底）、syncPanelNav 300ms（R35b 几何重锚）、checkStatus 1.5s（原生状态
        //   喂食）、出血钳 3s（静止页收敛兜底，本职就是跑静态页）、dock 900ms、toast 清理
        //   1s（2 秒收走承诺不依赖突变）、启动限期环（400ms×30 / 1s×60 / 1s×30）。
        """
        (function () {
          if (window.top !== window) { return; }
          if (window.__dshMasterPoll) { return; }
          window.__dshMasterPoll = true;
          window.__dshPageDirtyAt = Date.now();
          var dirtyMo = new MutationObserver(function () { window.__dshPageDirtyAt = Date.now(); });
          window.__dshDirtyObserver = dirtyMo;
          var dirtyTarget = null;
          // 🔴🔴 R86 终局（真凶定位）：init 脚本（文档起点）运行时 documentElement 还是 null
          //   （HTML 未开始解析），observe(null) 抛 TypeError 被 catch 静默吞掉 → 真机上脏
          //   观察者从未存在过，所有 scan 门控任务只跑首轮就饿死（R83 的「流式零回归」在
          //   真机不成立！闸门是加载后 eval 注入所以测不到 —— 又一次「闸门绿≠真机好」）。
          //   修复：armDirty 每次主拍（100ms）重试挂载 —— documentElement 一出现即挂；
          //   文档换代（target 变了）自动重挂；已挂准直接返回（零成本）。
          function armDirty() {
            try {
              var t = document.documentElement;
              if (!t || dirtyTarget === t) { return; }
              dirtyMo.disconnect();
              dirtyMo.observe(t, { childList: true, subtree: true, attributes: true, characterData: true });
              dirtyTarget = t;
              window.__dshPageDirtyAt = Date.now();
            } catch (eD2) {}
          }
          armDirty();
          var jobs = [];
          window.__dshPoll = function (fn, period, scan) {
            jobs.push({ fn: fn, period: period, last: 0, checked: 0, scan: !!scan });
          };
          setInterval(function () {
            armDirty();
            // 🔴 R88 页面分流：主拍扫描任务只服务 DSH 页（pending/other 一律不跑——
            //    ZCode 等 非 DSH 页回到 pristine，杜绝 DSH 专属 shim 在异页写样式）。
            if (window.__dshPageKind !== 'dsh') { return; }
            if (document.hidden) { return; }
            var now = Date.now();
            for (var i = 0; i < jobs.length; i++) {
              var j = jobs[i];
              if (now - j.last < j.period) { continue; }
              j.last = now;
              if (j.scan && window.__dshPageDirtyAt <= j.checked) { continue; }
              j.checked = now;
              try { j.fn(); } catch (eJ) {}
            }
          }, 100);
        })();
        """,
        // ================= R85 状态栏纯净带（2026-11-19，v2.2.12）=================
        // 老总令：「页面超过 iOS 灵动岛状态栏高度，还有一些按钮弹出页面也超过（不要超过
        // APP 自己的顶栏高度），DSH 和 zcode 页面都有这个问题。」
        // 口径：App 顶栏顶缘 = __dshNativeStatusBar - 2 - __dshTopShift（与 R29 顶栏校正同一
        // 公式，iPhone 14 Pro Max = 59-2-18 = 39）。顶栏顶缘以上只允许两样东西：
        // 系统状态栏/灵动岛（系统层，永远压在一切之上）和页面底色本身。
        // 实现只有一个：状态栏纯净遮罩带 #dsh-topmask —— fixed 0..顶栏顶缘，背景实时取
        // body/html 底色（深浅色切换即随），pointer-events:none 纯视觉。任何滚动内容/弹层
        // 画进灵动岛区一律被遮，不依赖逐个堵弹层选择器。
        // 🔴 特意不做「弹层 JS 钳制」：沙箱实测（_r85_trap.cjs）存在平台侧不走 inline style
        //   的弹层位置管理者（测试元素被移到垂直居中位、钩子零命中）——再加一个 top 写入者
        //   就是三方互删互插（R90/91 同根禁止模式）。遮罩带是唯一无冲突的通用兜底。
        // DSH 与 ZCode 页通用（原生对所有页面统一下发 __dshNativeStatusBar）。
        // 无原生值（纯浏览器环境）时整体静默，零干预。
        """
        (function () {
          if (window.top !== window) { return; }
          if (window.__dshTopMask) { return; }
          window.__dshTopMask = true;
          function topbarTop() {
            var sb = (typeof window.__dshNativeStatusBar === 'number' && window.__dshNativeStatusBar > 0) ? window.__dshNativeStatusBar : 0;
            if (!(sb > 0)) { return 0; }
            var shift = (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 18;
            return Math.max(0, sb - 2 - shift);
          }
          var mask = null;
          function maskBg() {
            var bg = '';
            try { bg = getComputedStyle(document.body || document.documentElement).backgroundColor || ''; } catch (eB) {}
            if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') {
              try { bg = getComputedStyle(document.documentElement).backgroundColor || ''; } catch (eC) {}
            }
            return (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') ? bg : 'rgba(0,0,0,0.92)';
          }
          function runMask() {
            var tt = topbarTop();
            if (!(tt > 8)) { if (mask && mask.isConnected) { mask.style.display = 'none'; } return; }
            if (mask && !mask.isConnected) { mask = null; }
            var host = document.body || document.documentElement;
            if (!host) { return; }
            if (!mask || !mask.isConnected) {
              mask = document.createElement('div');
              mask.id = 'dsh-topmask';
              host.appendChild(mask);
            }
            var css = 'position:fixed;left:0;right:0;top:0;height:' + tt + 'px;z-index:2147483000;pointer-events:none;display:block;background:' + maskBg() + ';';
            if (mask.__dshCss === css) { return; }
            mask.__dshCss = css;
            mask.style.cssText = css;
          }
          runMask();
          try {
            if (window.__dshPoll) {
              // 🔴 不限扫（scan=false）：原生状态栏值到达/页面 bootstrap 清节点都不是 DOM
              //    突变，scan 门控会因「脏标记陈旧竞态」永不重跑（R85 沙箱实锤）。
              //    变更检测在 runMask 内部兜底：css 没变零写入、节点被清自动重建，稳态零开销。
              window.__dshPoll(runMask, 500, false);
            } else {
              setInterval(runMask, 500);
            }
          } catch (eP) {}
        })();
        """,

        // ================= R92 非 DSH 页暗黑 CSS 变量层（2026-11-21，v2.2.26 精简版）=================
        // 🔴 R96 回滚定版：非 DSH 页撤销全部 JS 布局/颜色干预（R89 限高/R92 暗黑守卫/
        //   darkFixSubtree/观察者——滚动途中改写容器高度=会话内容突然上跳的真凶，
        //   老总真机 2026-11-22 实锤；R86→R88→R94 三次同款模式：对不熟悉的页面做
        //   全元素搬迁类干预必反噬）。非 DSH 页仅保留两层零布局风险的东西：
        //   ① R85 遮罩带（元素1分支内）② 本块 CSS 变量预 paint（html.dark 作用域覆写
        //   shadcn 语义变量，弹层第一帧即深色，纯 CSS 零时序风险）。样式随轮询自愈重建。
        //   + 弹卡的高度/位置归 ZCode UI 自身（Safari 参照系里它本来就正常）。
        """
        (function () {
          if (window.top !== window) { return; }
          if (window.__dshDarkVars) { return; }
          window.__dshDarkVars = true;
          function ensureDarkVarsCss() {
            try {
              if (document.getElementById('dsh-dark-vars')) { return; }
              var host = document.head || document.documentElement;
              if (!host) { return; }
              var st = document.createElement('style');
              st.id = 'dsh-dark-vars';
              st.textContent = [
                'html.dark [data-radix-popper-content-wrapper],',
                'html.dark [data-radix-portal],',
                'html.dark [data-state="open"][role="dialog"],',
                'html.dark [data-state="open"][role="menu"],',
                'html.dark [data-state="open"][role="listbox"],',
                'html.dark [data-state="open"][role="alertdialog"],',
                'html.dark [data-state="open"][data-radix-dialog-content],',
                'html.dark [role="dialog"][class*="z-50"] {',
                '  --popover: #18181b !important;',
                '  --popover-foreground: #fafafa !important;',
                '  --background: #18181b !important;',
                '  --foreground: #fafafa !important;',
                '  --card: #18181b !important;',
                '  --card-foreground: #fafafa !important;',
                '  --muted: #26262b !important;',
                '  --muted-foreground: #a1a1aa !important;',
                '  --accent: #26262b !important;',
                '  --accent-foreground: #fafafa !important;',
                '  --border: #3f3f46 !important;',
                '  --input: #27272a !important;',
                '  color-scheme: dark !important;',
                '}'
              ].join('\\n');
              host.appendChild(st);
            } catch (eV) {}
          }
          ensureDarkVarsCss();
          setInterval(function () { try { ensureDarkVarsCss(); } catch (eV2) {} }, 1500);
        })();
        """,
        // ================= R91 换版缓存混载自动自愈（2026-11-21，v2.2.18）=================
        // 🔴 根治 R87/R42 系疼痛：桌面每次换版，手机端缓存里的旧 index.html 指向已更新
        //   的 chunk → 白屏/样式错配（混载）。本块在页面加载完成后 fetch('/')（cache:no-store
        //   绕过缓存）取服务器当前 HTML 的 chunk 清单，与本页实际加载的 chunk 比对 ——
        //   服务器引用了本页没加载的 chunk = 缓存混载（反向不算：懒加载本就比 index 多）
        //   → postMessage 原生限频清缓存重载。DSH 与非 DSH 页通用；外部页懒加载不误报。
        """
        (function () {
          if (window.top !== window) { return; }
          function loadedRefs() {
            var refs = [];
            try {
              document.querySelectorAll('script[src], link[href]').forEach(function (el) {
                var u = el.src || el.href || '';
                var m = u.match(/assets\\/[A-Za-z0-9_.-]+[.](?:js|css)/);
                if (m) { refs.push(m[0]); }
              });
            } catch (eL) {}
            return refs.sort();
          }
          function heal() {
            try {
              var loaded = loadedRefs();
              if (!loaded.length) { return; }
              fetch('/', { credentials: 'omit', cache: 'no-store' }).then(function (r) { return r.text(); }).then(function (html) {
                var cur = [];
                var reG = /assets\\/[A-Za-z0-9_.-]+[.](?:js|css)/g;
                var m;
                while ((m = reG.exec(html))) { if (cur.indexOf(m[0]) < 0) { cur.push(m[0]); } }
                cur.sort();
                var stale = false;
                for (var i = 0; i < cur.length; i++) {
                  if (loaded.indexOf(cur[i]) < 0) { stale = true; break; }
                }
                if (!stale) { return; }
                var last = 0;
                try { last = parseInt(sessionStorage.getItem('__dshCacheHealAt') || '0', 10) || 0; } catch (eS) {}
                var now = Date.now();
                if (now - last < 600000) { return; }
                try { sessionStorage.setItem('__dshCacheHealAt', String(now)); } catch (eS2) {}
                try { window.webkit.messageHandlers.dshCacheHeal.postMessage({}); } catch (eH) {}
              }).catch(function () {});
            } catch (eH2) {}
          }
          if (document.readyState === 'complete') { setTimeout(heal, 5000); }
          else { window.addEventListener('load', function () { setTimeout(heal, 5000); }, { once: true }); }
        })();
        """,
        // 移动端视觉与对比度增强：
        // 1. 消除所有浮层/弹窗（包括Token用量弹窗、模型选择、右键菜单、设置面板）过透导致的文字重叠与背景干扰，
        //    提升至 98% 接近纯色的高对比度背景（浅色模式白底 / 深色模式沉浸黑底），并辅以柔和阴影，字迹清晰锐利。
        // 2. 修复 iOS 键盘弹窗与模型选择菜单冲突问题：
        //    - 移动端点击模型选择时，输入框自动 focus 会调起虚拟软键盘；
        //    - 用户关闭软键盘或在虚拟键盘收起时，input 触发 blur，导致整个弹窗被误关。
        //    - 解决方案：在移动端/触摸环境下，屏蔽对 .VYXhfG_search 的脚本自动聚焦（需用户主动触摸点击才聚焦输入）；
        //    - 拦截输入框失焦事件（blur），防止关闭软键盘时级联关闭整个菜单。
        """
        (function() {
          var style = document.createElement('style');
          style.id = 'dsh-ios-glass-enhancement';
          style.textContent = [
            ':root {',
            '  --dsw-menu-surface-fill: rgba(255, 255, 255, 0.98) !important;',
            '  --dsw-specific-menu: rgba(255, 255, 255, 0.98) !important;',
            '  --dsw-menu-backdrop-filter: blur(20px) saturate(140%) !important;',
            '}',
            'body[data-ds-dark-theme] {',
            '  --dsw-menu-surface-fill: rgba(20, 22, 26, 0.98) !important;',
            '  --dsw-specific-menu: rgba(20, 22, 26, 0.98) !important;',
            '  --dsw-menu-backdrop-filter: blur(20px) saturate(140%) !important;',
            '}',
            '/* 覆盖所有弹窗、Token用量面板、模型选择、会话列表、设置浮层，彻底告别半透明重叠 */',
            '._7aoaqW_panel,',
            '.lHqH9G_panel,',
            '.fxu7oq_panel,',
            '.VYXhfG_menu,',
            '[data-menu-material="translucent"],',
            '[data-menu-material],',
            '[role="menu"],',
            '[role="listbox"],',
            '[role="dialog"],',
            '.ZiQlkq_panel,',
            '.ZKHwIG_dialog {',
            '  background-color: var(--dsw-menu-surface-fill) !important;',
            '  backdrop-filter: var(--dsw-menu-backdrop-filter) !important;',
            '  -webkit-backdrop-filter: var(--dsw-menu-backdrop-filter) !important;',
            '  box-shadow: 0 12px 36px rgba(0, 0, 0, 0.45), 0 0 0 1px var(--dsw-elevation-stroke-color, rgba(255, 255, 255, 0.12)) !important;',
            '}',
            '/* Token用量弹层(_7aoaqW_panel)内部文字与进度条增强 */',
            '._7aoaqW_panel {',
            '  z-index: 10060 !important;',
            '  color: var(--dsw-alias-label-primary) !important;',
            '}',
            '._7aoaqW_panel:before, .lHqH9G_panel:before, .fxu7oq_panel:before {',
            '  background: var(--dsw-menu-surface-fill) !important;',
            '}',
            '.VYXhfG_modelName,',
            '.VYXhfG_cellLabel,',
            '.VYXhfG_cellValue {',
            '  font-weight: 500 !important;',
            '  opacity: 1 !important;',
            '}',
            '/* 全局触控与滚动平滑加速（对齐原生体验） */',
            '* {',
            '  -webkit-tap-highlight-color: transparent;',
            '}',
            '.scrollable, [data-scrollable], [role="menu"], [role="listbox"], pre, code {',
            '  -webkit-overflow-scrolling: touch !important;',
            '}',
            '/* 保证模型选择弹层、视图选项（工作区/时间排序菜单）在软键盘弹出与收起时拥有固定层级与平滑交互，并且支持触摸滚动 */',
            '.VYXhfG_menu,',
            // 🔴 2026-12-06 老总令：会话右键菜单（置顶/重命名/分叉/复制ID/归档）定位交还 DSH 原生，与 Safari 打开完全一致。
            //   本块曾给 [role="menu"] 加 max-height + transform:translateZ(0)，transform 新建包含块会让 fixed 菜单错位、归档点不到；
            //   仅移除会话菜单选择器，模型菜单 .VYXhfG_menu / viewOptionsMenu 的限高与滚动原样保留。
            '[data-menu-material],',
            '.tPVXea_viewOptionsMenu,',
            '[class*="viewOptionsMenu"],',
            '[class*="_portal_"] {',
            '  -webkit-overflow-scrolling: touch !important;',
            '  z-index: 10050 !important;',
            '  max-height: min(480px, 85vh) !important;',
            '  transform: translateZ(0);',
            '}',
            '.VYXhfG_groups {',
            '  -webkit-overflow-scrolling: touch !important;',
            '  max-height: min(380px, 72vh) !important;',
            '  transform: translateZ(0);',
            '}',
            '/* 提示词优化与思考强度设置浮层弹窗移动端适配，防止超出屏幕 */',
            '.dsh-po-modal-container {',
            '  max-height: 80vh !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  box-sizing: border-box !important;',
            '}',
            '@media (max-width: 600px) {',
            '  .dsh-po-modal-container {',
            '    position: fixed !important;',
            '    left: 12px !important;',
            '    right: 12px !important;',
            '    bottom: 60px !important;',
            '    width: auto !important;',
            '    max-width: calc(100vw - 24px) !important;',
            '    max-height: calc(85vh - 70px) !important;',
            '    z-index: 10050 !important;',
            '  }',
            '}',
            '/* 移动端全级别菜单、弹窗、二级/三级插件浮层通用防溢出与自适应安全边界约束 */',
            '@media (max-width: 768px) {',
            // 🔴 2026-12-06 老总令：会话右键菜单不再限高/滚动干预，交还 DSH 原生（与 Safari 一致）。
            //   [role="listbox"]/[role="dialog"]/插件浮层等其余弹层防溢出原样保留。
            '  [role="listbox"],',
            '  [role="dialog"],',
            '  [data-menu-material],',
            '  [data-menu-surface],',
            '  .VYXhfG_menu,',
            '  [class*="menu"],',
            '  [class*="modal"],',
            '  [class*="Modal"],',
            '  [class*="popup"],',
            '  [class*="Popup"],',
            '  [class*="dropdown"],',
            '  [class*="Dropdown"],',
            '  [class*="dialog"],',
            '  [class*="_dialog_"],',
            '  [class*="Dialog"] {',
            '    max-width: calc(100vw - 20px) !important;',
            '    max-height: calc(100vh - 40px) !important;',
            '    box-sizing: border-box !important;',
            '    overflow-y: auto !important;',
            '    -webkit-overflow-scrolling: touch !important;',
            '    z-index: 10005 !important;',
            '  }',
            '  /* 原生 HTML5 <dialog>（如费用明细、会话统计弹窗）严格遵守 iOS 顶部状态栏与底部安全区，严禁超高压顶 */',
            '  dialog,',
            '  dialog[open],',
            '  dialog[role="dialog"] {',
            '    position: fixed !important;',
            '    top: max(56px, calc(env(safe-area-inset-top, 0px) + 16px)) !important;',
            '    bottom: max(16px, env(safe-area-inset-bottom, 0px)) !important;',
            '    left: 12px !important;',
            '    right: 12px !important;',
            '    margin: 0 !important;',
            '    width: calc(100vw - 24px) !important;',
            '    max-width: calc(100vw - 24px) !important;',
            '    max-height: calc(100vh - max(56px, calc(env(safe-area-inset-top, 0px) + 16px)) - max(16px, env(safe-area-inset-bottom, 0px))) !important;',
            '    box-sizing: border-box !important;',
            '    overflow-y: auto !important;',
            '    -webkit-overflow-scrolling: touch !important;',
            '  }',
            '}',
            '/* 优化一级、二级、三级菜单与弹层移动端层叠排版，消除相互遮挡 */',
            '.VYXhfG_cell {',
            '  min-height: 40px !important;',
            '  padding: 8px 12px !important;',
            '}',
            '.VYXhfG_option {',
            '  min-height: 38px !important;',
            '}',
            '/* 二级与三级侧边/抽屉菜单适配 */',
            '[data-slot="sidebar.right"], [data-slot="sidebar.left"] {',
            '  z-index: 10040 !important;',
            '}',
            '/* 大图预览弹窗 (ImageLightbox) 关闭按钮严格固定在屏幕安全视口右上角，严禁被缩放图片移出屏外 */',
            '[role="dialog"][aria-modal="true"] button[class*="close"],',
            '.ImageLightbox_close,',
            '[class*="ImageLightbox"] button {',
            '  position: fixed !important;',
            '  top: max(20px, calc(env(safe-area-inset-top, 0px) + 12px)) !important;',
            '  right: max(20px, calc(env(safe-area-inset-right, 0px) + 12px)) !important;',
            '  z-index: 100000 !important;',
            '  width: 38px !important;',
            '  height: 38px !important;',
            '  background: rgba(0, 0, 0, 0.65) !important;',
            '  color: #ffffff !important;',
            '  border: 1px solid rgba(255, 255, 255, 0.3) !important;',
            '  border-radius: 999px !important;',
            '  backdrop-filter: blur(10px) !important;',
            '  -webkit-backdrop-filter: blur(10px) !important;',
            '  box-shadow: 0 4px 12px rgba(0, 0, 0, 0.4) !important;',
            '}',
            '[data-phase] header,',
            '.ank0OG_header {',
            '  position: sticky !important;',
            '  top: 0 !important;',
            '  z-index: 1020 !important;',
            '  background: var(--dsw-alias-bg-base, #ffffff) !important;',
            '  box-sizing: border-box !important;',
            '  display: flex !important;',
            '  flex-direction: column !important;',
            '  min-height: 0 !important;',
            '  padding: 8px 10px 0 10px !important;',
            '  flex: none !important;',
            '}',
            'body[data-ds-dark-theme] [data-phase] header,',
            'body[data-ds-dark-theme] .ank0OG_header {',
            '  background: var(--dsw-alias-bg-base, #151517) !important;',
            '}',
            '.ank0OG_headerLeading {',
            '  display: none !important;',
            '}',
            '/* 隐藏顶栏 Windows/桌面系统文件资源管理器打开图标 */',
            '.ank0OG_header .PPCmka_menuAnchor,',
            '.ank0OG_header .PPCmka_split,',
            '[data-slot="conversation.session.header.utilities"] {',
            '  display: none !important;',
            '}',
            '/* 彻底隐藏所有运行命令/执行步骤/文件路径后面的“复制”按钮 */',
            '[data-mobile-nav="copy-file"],',
            'button[data-mobile-nav="copy-file"] {',
            '  display: none !important;',
            '  visibility: hidden !important;',
            '  width: 0 !important;',
            '  height: 0 !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  pointer-events: none !important;',
            '}',
            '[data-phase] header .ank0OG_titleRow,',
            '.ank0OG_titleRow {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  height: 32px !important;',
            '  min-height: 32px !important;',
            '  padding: 0 2px !important;',
            '  margin: 0 !important;',
            '  box-sizing: border-box !important;',
            '  width: 100% !important;',
            '  gap: 6px !important;',
            '}',
            '/* v1.0.83：不再把左侧目录按钮钉成 28px。页面自带 38px，钉小后进了具体会话就变小，',
            '   还和另一颗叠在一起。尺寸交给页面自己，位置回归正常排列。 */',
            '[data-mobile-nav="toggle"] {',
            '  position: static !important;',
            '  transform: none !important;',
            '  top: auto !important;',
            '  left: auto !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  border-radius: var(--dsw-radius-sm, 6px) !important;',
            '  z-index: 100 !important;',
            '}',
            '[data-mobile-nav="toggle"] svg {',
            '  width: 16px !important;',
            '  height: 16px !important;',
            '  display: block !important;',
            '  margin: auto !important;',
            '}',
            '[data-mobile-nav="files"] {',
            '  display: none !important;',
            '}',
            '/* 顶栏会话标题与成员按钮同步右移，严禁与左侧侧边栏按钮重叠 */',
            '/* v1.0.75：flex:1 会把标题簇拉满整行，标题文字仍贴在最左边、右边空出两百多像素。',
            '   改成按内容收缩并用 margin-left:auto 把空位吃到左边，整组靠右贴近右侧边栏按钮。 */',
            '/* 顶栏会话标题居中排布（老总定版）：',
            '   左侧目录按钮靠左，会话标题在屏幕正中居中显示并平滑截断，右侧操作组靠右排列！ */',
            '.ank0OG_titleRow,',
            '[data-phase] header [class*="titleRow"] {',
            '  position: relative !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  justify-content: space-between !important;',
            '  width: 100% !important;',
            '  box-sizing: border-box !important;',
            '}',
            '.ank0OG_crumbs,',
            '[data-phase] header [class*="crumbs"],',
            '[data-phase] header [class$="_crumbs"] {',
            '  position: absolute !important;',
            '  left: 54px !important;',
            '  right: var(--dsh-head-right, 96px) !important;',
            '  margin: 0 auto !important;',
            '  display: flex !important;',
            '  justify-content: center !important;',
            '  align-items: center !important;',
            '  text-align: center !important;',
            '  max-width: calc(100% - 54px - var(--dsh-head-right, 96px)) !important;',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  pointer-events: auto !important;',
            '}',
            '.ank0OG_crumbs *,',
            '[data-phase] header [class*="crumbs"] *,',
            '.ank0OG_crumb,',
            '.ank0OG_crumbCurrent,',
            '.ank0OG_crumbSeg {',
            '  text-align: center !important;',
            '  max-width: 100% !important;',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  display: inline-block !important;',
            '  word-break: keep-all !important;',
            '  font-weight: 600 !important;',
            '  font-size: 15px !important;',
            '  line-height: 22px !important;',
            '  padding: 2px 4px !important;',
            '}',
            '.ank0OG_titleCluster,',
            '[data-phase] header [class*="titleCluster"] {',
            '  margin-left: auto !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  gap: 6px !important;',
            '}',
            '.ank0OG_headerActions,',
            '[data-phase] header [class*="headerActions"] {',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  gap: 6px !important;',
            '}',
            '/* 智能体团队及顶栏操作按钮：强制绝对抗挤压、不收缩、不折行、完整保持横排药丸 */',
            '[class*="titleCluster"] > :not([class*="crumbs"]):not([class$="_crumbs"]),',
            '[class*="titleCluster"] button,',
            '.ank0OG_titleCluster button,',
            'button[aria-label="智能体团队"],',
            'button[aria-label*="智能体团队"],',
            'button[title*="智能体团队"],',
            '[class*="agentTeam"],',
            '[data-agent-team-button] {',
            '  flex: 0 0 auto !important;',
            '  flex-shrink: 0 !important;',
            '  white-space: nowrap !important;',
            '  min-width: max-content !important;',
            '  word-break: keep-all !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '}',
            '.ank0OG_headerActions {',
            '  height: 32px !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '}',
            '.ank0OG_headerCorner {',
            '  height: 32px !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  margin-left: auto !important;',
            '}',
            '/* 统一右侧按钮尺寸为 32x32。v1.0.83：目录按钮也在 headerActions 里，',
            '   排除它，保留页面自带的 38px，避免进了具体会话就变小。 */',
            '.ank0OG_headerCorner button,',
            '.ank0OG_headerCorner [role="button"],',
            '.ank0OG_headerActions button:not([data-mobile-nav="toggle"]),',
            '.ank0OG_headerActions [role="button"]:not([data-mobile-nav="toggle"]) {',
            '  height: 32px !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '}',
            '.ank0OG_crumbs,',
            '[data-phase] header [class*="crumbs"] {',
            '  flex: 0 1 auto !important;',
            '  flex-shrink: 1 !important;',
            '  min-width: 0 !important;',
            '  max-width: 22vw !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  height: 32px !important;',
            '}',
            /* 🔴 R56（v2.1.8，老总 2026-11-01 真机 393/375 档实锤 + 闸门撬爆扫描）：会话栈内
               全部按钮「允许收缩三件套」（插件布局规范明文允许的唯一触碰：flex:0 1 auto +
               min-width:0 + ellipsis）。顶排 heroWorkspaceRow（选择工作区/Agent 预设/dshp 芯片，
               在 _card 外面）在 393/375 小档天然出屏 +5；dsh-purge 旧版（<1.2.1）还把芯片
               钉死 min-width:max-content!important + 外包裹 flex:0 0 auto（规范 3.1.1#7 违规）。
               不产生任何位移、不改外观，只允许窄屏收缩防溢出。发送圆钮（_primary）排除。
               ⚠️ 本规则必须住在主样式表（活的）；插件条背景块（v1.0.131 起 apply 已停用）是死块，勿放。 */
            '[class*="composerStack"] button:not([class*="_primary"]) {',
            '  min-width: 0 !important;',
            '  flex: 0 1 auto !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '[class*="composerStack"] [class*="dshp-hero-chip"],',
            '[class*="composerStack"] [class*="dshp-hero-chip-btn"] {',
            '  min-width: 0 !important;',
            '  max-width: 42vw !important;',
            '  flex: 0 1 auto !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '}',
            '.ank0OG_crumbSeg {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '.ank0OG_crumb,',
            '.ank0OG_crumbCurrent {',
            '  max-width: 100% !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  display: inline-block !important;',
            '  word-break: keep-all !important;',
            '  font-weight: 600 !important;',
            '  font-size: 15px !important;',
            '  line-height: 22px !important;',
            '  padding: 2px 4px !important;',
            '}',
            '/* 调整标签页切换行 */',
            '.ank0OG_tabs {',
            '  margin-top: 4px !important;',
            '}',
            '/* 思考块(ReasoningRow)在移动端流式输出时单行自适应省略，防止文字折行溢出碰撞下方命令与步骤 */',
            '.w_X3iW_root {',
            '  overflow: hidden !important;',
            '}',
            '.w_X3iW_row {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  flex-wrap: nowrap !important;',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '}',
            '.w_X3iW_summary,',
            '.w_X3iW_summaryText {',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  display: inline-block !important;',
            '  max-width: 100% !important;',
            '}',
            '/* 保证对话消息流内边距舒适居中与滚动自适应 */',
            '.X6jxGq_scroll {',
            '  padding: 16px 16px 24px 16px !important;',
            '}',
            '.X6jxGq_column {',
            '  max-width: 100% !important;',
            '  width: 100% !important;',
            '  margin: 0 auto !important;',
            '}',
            '.ank0OG_headerActions {',
            '  flex: 0 0 auto !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '}',
            '._1Ihh1G_root,',
            '._1Ihh1G_trigger {',
            '  max-width: none !important;',
            '  overflow: visible !important;',
            '  white-space: nowrap !important;',
            '  padding: 0 4px !important;',
            '}',
            '/* 移动端顶栏隐藏智能体按钮右侧孤立的数字徽标(如数字 1)，消除视觉杂音，保持纯净图标 */',
            '._1Ihh1G_count,',
            '[class*="_1Ihh1G_count"] {',
            '  display: none !important;',
            '  visibility: hidden !important;',
            '  width: 0 !important;',
            '  height: 0 !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '}',
            '.ank0OG_headerCorner {',
            '  margin-left: 2px !important;',
            '  margin-right: 0px !important;',
            '  flex: 0 0 auto !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '}',
            '.ank0OG_headerCorner button,',
            'button[aria-label="打开右侧边栏"],',
            '.iFjIhq_button {',
            '  width: 28px !important;',
            '  height: 28px !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '}',
            '.ank0OG_headerCorner button svg,',
            'button[aria-label="打开右侧边栏"] svg,',
            '.iFjIhq_button svg {',
            '  width: 16px !important;',
            '  height: 16px !important;',
            '  display: block !important;',
            '  margin: auto !important;',
            '}',
            '.dMHGga_iconButton,',
            'button[aria-label="收起右侧边栏"] {',
            '  top: 12px !important;',
            '  height: 28px !important;',
            '  width: 28px !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '}',
            /* 2. 修复右侧边栏(文件/终端/浏览器/文档预览/Diff代码对比)在移动端展开后遮挡且缺乏状态栏避让 */
            '[class*="rightbarCol"],',
            '.CZPbNW_rightbarCol,',
            '[data-slot="sidebar.right"],',
            '.dMHGga_session,',
            '[class*="dMHGga_root"],',
            '.dMHGga_panel,',
            '[data-sidebar-right-open],',
            '.YdIzba_header,',
            '[class*="YdIzba_root"],',
            '[data-dockkit-surface],',
            '[data-dockkit-strip],',
            '[data-aionui-preview-col] {',
            '  /* R35：优先读原生专属 --dsh-sb-native —— DSH 自己会写 --dsh-statusbar 且真机实测偏大(75)，',
            '     直接读它会让面板/抽屉首帧整体偏低 18~22px（闪烁+按钮下移+侧栏子菜单下沉同根）；',
            '     🔴 R49（老总令：开始这排状态栏高一点）：全屏面板直接贴顶 y=0，不扣减会话页 topshift，',
            '     增加顶部呼吸边距（+ 14px，总体 + 20px），避让灵动岛与系统时间不顶头。 */',
            '  padding-top: calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 6px + 14px) !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*="rightbarCol"],',
            '.CZPbNW_rightbarCol {',
            '  padding-bottom: max(16px, env(safe-area-inset-bottom)) !important;',
            '  height: 100vh !important;',
            '  height: 100dvh !important;',
            '  max-height: 100vh !important;',
            '  max-height: 100dvh !important;',
            '  overflow: hidden !important;',
            '}',
            '@media (max-width: 1023px) {',
            '  .CZPbNW_rightbarCol, [class*="rightbarCol"] {',
            '    position: fixed !important;',
            '    inset: 0 !important;',
            '    width: 100vw !important;',
            '    max-width: 100vw !important;',
            '    height: 100vh !important;',
            '    height: 100dvh !important;',
            '    z-index: 10040 !important;',
            '    background: var(--dsw-alias-bg-base, #18181b) !important;',
            '    box-sizing: border-box !important;',
            '    transition: transform 0.24s cubic-bezier(0.16, 1, 0.3, 1), opacity 0.2s ease !important;',
            '    transform: translateX(105%) !important;',
            '    opacity: 0 !important;',
            '    pointer-events: none !important;',
            '  }',
            '  .CZPbNW_rightbarCol:has([data-sidebar-right-open="true"]),',
            '  [class*="rightbarCol"]:has([data-sidebar-right-open="true"]) {',
            '    transform: none !important;',
            '    opacity: 1 !important;',
            '    pointer-events: auto !important;',
            '  }',
            '  .dMHGga_panel,',
            '  [data-sidebar-right-open] {',
            '    width: 100% !important;',
            '    height: 100% !important;',
            '    display: flex !important;',
            '    flex-direction: column !important;',
            '  }',
            '  /* 🔴 R59（v2.1.11，老总 2026-11-01：抽屉顶栏「会上移或者下移」）：DSH 自己会把',
            '     打开的面板在 position:absolute ↔ fixed 之间翻转（沙箱实测 t+60ms absolute →',
            '     t+1.5s fixed），包含块一换整块内容位移，方向随状态而变。钉死 fixed：开抽屉',
            '     期间面板恒等于视口，翻转无位移可言。合上时面板随 col 的 translateX 出屏',
            '     （transformed 祖先即 fixed 的包含块，不会穿出），动画期同理跟随 col。 */',
            '  .dMHGga_panel[data-sidebar-right-open="true"],',
            '  [data-sidebar-right-open="true"] {',
            '    position: fixed !important;',
            '    inset: 0 !important;',
            '  }',
            '}',
            '.dMHGga_panel[data-sidebar-right-open],',
            '[data-sidebar-right-open] {',
            '  pointer-events: auto !important;',
            '  z-index: 10040 !important;',
            '}',
            '/* 右侧边栏展开时移动端半透明背景遮罩（点击即可收起退出） */',
            '.dsh-mobile-sidebar-backdrop {',
            '  position: fixed;',
            '  inset: 0;',
            '  background: rgba(0, 0, 0, 0.45);',
            '  backdrop-filter: blur(4px);',
            '  -webkit-backdrop-filter: blur(4px);',
            '  z-index: 10035;',
            '  opacity: 0;',
            '  pointer-events: none;',
            '  transition: opacity 0.2s ease;',
            '}',
            '.dsh-mobile-sidebar-backdrop.active {',
            '  opacity: 1;',
            '  pointer-events: auto;',
            '}',
            '/* 🔴 R101（v2.2.27）：左抽屉官方坏遮罩中和（R98 注入遮罩方案作废替换）——',
            '   11-19 电脑端换版（指纹 iwwdt9）把官方 drawerMask 搞成「232px 不透明近黑块且 z=1200',
            '   压在抽屉面板 sidebarCol(z=71) 之上」= 老总真机「背景两个模块重叠」真因（零注入仿真',
            '   直连 3083 复现，截图实锤）。修法 = 两层坏遮罩全部透明化中和（抽屉内容原生 z71 直接',
            '   可见，仿真已证）；点外部关闭走 R101 JS 的 document 级监听 → closeDir() 官方按钮。',
            '   零自建视觉模块、零 z/几何写入。 */',
            '[data-sidebar-mask] {',
            '  background: transparent !important;',
            '  pointer-events: none !important;',
            '}',
            '[data-mobile-nav="backdrop"] {',
            '  background: transparent !important;',
            '  pointer-events: none !important;',
            '}',
            '/* v1.0.78：不再注入「返回对话」蓝按钮和右上角「✕」，旧版本残留的直接隐藏 */',
            '.dsh-mobile-back-to-chat-btn,',
            '.dsh-mobile-panel-close-btn,',
            '.dsh-mobile-panel-nav {',
            '  display: none !important;',
            '}',
            '/* 全面排查：图片大图灯箱预览（ImageLightbox）、模态弹窗与所有全屏浮层的关闭按钮，严禁插入 iOS 系统状态栏 */',
            '._close_1hos8_29,',
            'button[aria-label="关闭"]._close_1hos8_29,',
            '[class*="_close_1hos8_"],',
            '._close_o6lrb_87,',
            '[class*="_close_o6lrb_"] {',
            '  top: max(54px, calc(env(safe-area-inset-top) + 12px)) !important;',
            '  right: max(16px, calc(env(safe-area-inset-right) + 12px)) !important;',
            '  z-index: 20050 !important;',
            '}',
            '/* v1.0.78：返回按钮已移除，面板标题栏不再为其让出左右内边距 */',
            '/* 移动端文件预览【保存/分享到手机】高亮主按钮与电脑端打开降级 */',
            '.dsh-mobile-save-file-btn {',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  gap: 6px !important;',
            '  height: 36px !important;',
            '  padding: 0 16px !important;',
            '  border-radius: 18px !important;',
            '  background: #007aff !important;',
            '  color: #ffffff !important;',
            '  font-size: 14px !important;',
            '  font-weight: 600 !important;',
            '  border: none !important;',
            '  box-shadow: 0 2px 8px rgba(0, 122, 255, 0.35) !important;',
            '  cursor: pointer !important;',
            '  margin-bottom: 8px !important;',
            '}',
            'body[data-ds-dark-theme] .dsh-mobile-save-file-btn {',
            '  background: #0a84ff !important;',
            '  color: #ffffff !important;',
            '  box-shadow: 0 2px 8px rgba(10, 132, 255, 0.4) !important;',
            '}',
            '/* 暗黑模式下精细化适配新增的分享、下载与关闭按钮，彻底杜绝泛白 */',
            'body[data-ds-dark-theme] .dsh-mobile-share-btn {',
            '  background: rgba(255, 255, 255, 0.12) !important;',
            '  color: #64d2ff !important;',
            '  border: 1px solid rgba(255, 255, 255, 0.1) !important;',
            '}',
            'body[data-ds-dark-theme] .dsh-mobile-download-btn {',
            '  background: #0a84ff !important;',
            '  color: #ffffff !important;',
            '  border: none !important;',
            '  box-shadow: 0 1px 4px rgba(0, 0, 0, 0.4) !important;',
            '}',
            'body[data-ds-dark-theme] .dsh-mobile-menu-close-btn {',
            '  background: rgba(255, 255, 255, 0.18) !important;',
            '  color: rgba(255, 255, 255, 0.85) !important;',
            '  border: 1px solid rgba(255, 255, 255, 0.15) !important;',
            '}',
            'body[data-ds-dark-theme] .dsh-mobile-panel-close-btn {',
            '  background: rgba(40, 40, 44, 0.75) !important;',
            '  color: #ffffff !important;',
            '  border: 1px solid rgba(255, 255, 255, 0.15) !important;',
            '}',
            '/* 电脑端打开按钮在移动端降级为次要轮廓样式并标注来源 */',
            '.PPCmka_split[data-open-target="file"] .PPCmka_main {',
            '  font-size: 12px !important;',
            '  opacity: 0.8 !important;',
            '}',
            '/* 暗黑模式高对比度强化 */',
            'body[data-ds-dark-theme] .YdIzba_empty,',
            'body[data-ds-dark-theme] [data-textpreview-unsupported] {',
            '  color: #e5e7eb !important;',
            '}',
            'body[data-ds-dark-theme] .YdIzba_emptyLine {',
            '  color: #e5e7eb !important;',
            '  font-size: 14px !important;',
            '  font-weight: 500 !important;',
            '}',
            '/* 3. 修复设置主弹层与二/三级弹层(API Key、模型配置、二次确认)的层级深度冲突 */',
            '.ZiQlkq_overlay {',
            '  z-index: 10000 !important;',
            '}',
            '.ZiQlkq_panel {',
            '  z-index: 10001 !important;',
            '}',
            '/* 确保下级模态弹窗、确认框、快捷选择框永远压在设置面板之上，不再被遮挡在底部 */',
            '[role="dialog"]:not(.ZiQlkq_panel),',
            '[aria-modal="true"]:not(.ZiQlkq_panel),',
            '.ZKHwIG_dialog,',
            '.p2h2LG_card,',
            '.bqwvaa_menu,',
            '[data-portal-menu],',
            '[data-floating-ui-portal] > * {',
            '  z-index: 10050 !important;',
            '}',
            '/* 3.1 移动端软键盘弹出时，约束 @ / / / + 候选菜单高度与滚动，顶部留出充足安全边距，绝不顶出屏幕之外 */',
            '.bqwvaa_menu,',
            '[data-trigger-menu] {',
            '  max-height: min(180px, 38vh) !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  box-shadow: 0 -8px 24px rgba(0, 0, 0, 0.25) !important;',
            '  z-index: 10050 !important;',
            '}',
            '.bqwvaa_viewport {',
            '  max-height: calc(min(180px, 38vh) - 8px) !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '}',
            '/* 🔴 R41（v1.0.138，老总真机「开始页抽屉按钮超出屏幕拉不回」根治）：',
            '   开始页顶栏是 DSH 的标签条（对话/轨迹/系统监控/开始 每个都是标签），',
            '   功能钮簇（退出全屏+收起右侧边栏）排在标签后面；标签一多整簇被推入',
            '   pane 的 overflow-x:hidden 裁剪区（实测 4 标签即被推超屏 843px，物理拉不回）。',
            '   修法：簇 sticky 钉在标签条可视右缘，标签再多也永远可见可点。',
            '   🔴 R43（v1.0.140，老总 10-25 20:41 真机六犯「右侧边栏按钮/整条顶栏超出屏幕」）：',
            '   这里原本还挂了 `background: var(--dsh-pagebg, rgb(21,21,23))` + 6px 左内边距',
            '   + 负向 box-shadow（防穿透），实测是新的遮挡源 —— 簇被 JS 钳制或 sticky 生效时',
            '   这块**不透明底色**会整块盖住其下的页面内容（开始页那条标签行=整顶栏，',
            '   被盖到只剩一条 5pt 残影；暗色下实测渲染成纯黑块）。',
            '   底色改透明：sticky 仍保证可见可点，遮挡源归零（顶栏永不被自家补丁盖住）。 */',
            '[class*="stripChrome_"] {',
            '  z-index: 7 !important;',
            '  background: transparent !important;',
            '}',
            '   1. 严格避让状态栏与灵动岛（top >= var(--dsh-statusbar, 54px) + 8px）；',
            '   2. 严格避让底部安全区（bottom >= env(safe-area-inset-bottom, 16px) + 8px）；',
            '   3. 限制最大高度（最大不超过 calc(100vh - var(--dsh-statusbar, 54px) - 80px)），内部强制开启平滑惯性滚动，绝不顶出状态栏、绝不超出底栏！ */',
            '[class*="NwyCaq_card"],',
            '.NwyCaq_card,',
            '[class*="QuestionComposer_card"],',
            '[data-choice-dialog],',
            '[class*="questionDialog"],',
            '[class*="questionCard"],',
            '[class*="choiceDialog"],',
            '[class*="choicePanel"],',
            '[class*="optionsPanel"],',
            '[class*="choiceContainer"],',
            '[class*="PlanReviewPanel_card"] {',
            '  max-height: calc(100vh - var(--dsh-statusbar, 54px) - 80px) !important;',
            '  max-height: calc(100dvh - var(--dsh-statusbar, 54px) - 80px) !important;',
            '  display: flex !important;',
            '  flex-direction: column !important;',
            '  overflow: hidden !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*="NwyCaq_body"],',
            '.NwyCaq_body,',
            '[class*="NwyCaq_options"],',
            '.NwyCaq_options,',
            '[class*="questionBody"],',
            '[class*="choiceBody"] {',
            '  flex: 1 1 auto !important;',
            '  min-height: 0 !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  overscroll-behavior: contain !important;',
            '  padding-bottom: max(16px, env(safe-area-inset-bottom)) !important;',
            '  box-sizing: border-box !important;',
            '}',
            '/* 浮动菜单与弹出层（@ / / / + / 模型选择 / 更多操作等）：同样绝不冲破状态栏与底栏 */',
            '.bqwvaa_menu,',
            '[data-trigger-menu],',
            '[data-portal-menu],',
            '.p2h2LG_card,',
            '.ZKHwIG_dialog,',
            '[role="dialog"]:not(.ZiQlkq_panel) {',
            '  max-height: calc(100vh - var(--dsh-statusbar, 54px) - 80px) !important;',
            '  max-height: calc(100dvh - var(--dsh-statusbar, 54px) - 80px) !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  overscroll-behavior: contain !important;',
            '  box-sizing: border-box !important;',
            '}',
            '/* 🔴 R61（v2.1.13/2.1.16 根治）：插件悬浮面板与弹窗卡片自适应（绝不强制撑满全屏，只约束最大尺寸防出屏） */',
            '@media (max-width: 1023px) {',
            '  .dshp-dock,',
            '  .aYQbCq_panel,',
            '  [class*="ActivityPanel_panel"],',
            '  [class*="activityPanel"],',
            '  [data-agent-teams-panel],',
            '  [data-plugin-dock],',
            '  [data-plugin-panel],',
            '  [data-plugin-modal],',
            '  [data-plugin-floating],',
            '  [class*="floating-dock"],',
            '  [class*="floatingDock"],',
            '  [class*="floatingPanel"],',
            '  [class*="floating-panel"],',
            '  [class*="floatingCard"],',
            '  [class*="floating-card"],',
            '  [class*="dock-card"],',
            '  [class*="dockCard"],',
            '  [class*="overlayLayer"] > [class*="panel"]:not([class*="sidebarCol"]):not([class*="rightbarCol"]),',
            '  [class*="overlayLayer"] > [class*="card"]:not([class*="composerStack"] *),',
            '  [class*="overlay"] > [class*="panel"]:not([class*="sidebarCol"]):not([class*="rightbarCol"]),',
            '  [class*="overlay"] > [class*="card"]:not([class*="composerStack"] *) {',
            '    position: fixed !important;',
            '    top: max(60px, calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 12px)) !important;',
            '    bottom: auto !important;',
            '    left: 10px !important;',
            '    right: 10px !important;',
            '    width: auto !important;',
            '    max-width: calc(100vw - 20px) !important;',
            '    min-width: 0 !important;',
            '    height: auto !important;',
            '    max-height: calc(100vh - max(60px, calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 12px)) - 24px) !important;',
            '    max-height: calc(100dvh - max(60px, calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 12px)) - 24px) !important;',
            '    margin: 0 auto !important;',
            '    transform: none !important;',
            '    box-sizing: border-box !important;',
            '    border-radius: 14px !important;',
            '    z-index: 10050 !important;',
            '    overflow: hidden !important;',
            '    display: flex !important;',
            '    flex-direction: column !important;',
            '  }',
            '  /* 通用卡片内部文本自动折行，绝不出屏 */',
            '  .dshp-dock, .aYQbCq_panel, [class*="ActivityPanel_panel"], [class*="activityPanel"], [data-plugin-dock], [data-plugin-panel] {',
            '    overflow-wrap: break-word !important;',
            '    word-break: break-word !important;',
            '  }',
            '  /* 关闭或隐藏状态强制生效，彻底清除 */',
            '  .dshp-dock[data-open="0"],',
            '  .dshp-dock[data-hide="1"],',
            '  .dsh-closed-card,',
            '  [data-open="0"]:not([class*="tab"]),',
            '  [data-hide="1"] {',
            '    display: none !important;',
            '  }',
            '  /* 插件原生头部栏：固定单行高度，标题在左、收起在右，100% 在屏内露出 */',
            '  .dshp-dock > .dshp-dock-head,',
            '  .dshp-dock-head {',
            '    display: flex !important;',
            '    position: relative !important;',
            '    width: 100% !important;',
            '    height: 40px !important;',
            '    min-height: 40px !important;',
            '    max-height: 40px !important;',
            '    padding: 0 12px !important;',
            '    box-sizing: border-box !important;',
            '    align-items: center !important;',
            '    justify-content: space-between !important;',
            '    flex-shrink: 0 !important;',
            '    background: rgba(30, 30, 32, 0.95) !important;',
            '    border-bottom: 1px solid rgba(255, 255, 255, 0.12) !important;',
            '    border-radius: 14px 14px 0 0 !important;',
            '    z-index: 10 !important;',
            '  }',
            '  .dshp-dock-head b {',
            '    font-size: 14px !important;',
            '    font-weight: 600 !important;',
            '    color: #f2f2f7 !important;',
            '    display: inline-block !important;',
            '    visibility: visible !important;',
            '  }',
            '  .dshp-dock-head button {',
            '    display: inline-flex !important;',
            '    align-items: center !important;',
            '    justify-content: center !important;',
            '    visibility: visible !important;',
            '    opacity: 1 !important;',
            '    height: 28px !important;',
            '    min-height: 28px !important;',
            '    padding: 0 12px !important;',
            '    font-size: 13px !important;',
            '    font-weight: 600 !important;',
            '    color: #ffffff !important;',
            '    background: #2c2c2e !important;',
            '    border: 1px solid rgba(255, 255, 255, 0.28) !important;',
            '    border-radius: 6px !important;',
            '    cursor: pointer !important;',
            '    flex-shrink: 0 !important;',
            '    pointer-events: auto !important;',
            '  }',
            '  .dshp-dock-tabs {',
            '    display: flex !important;',
            '    position: relative !important;',
            '    width: 100% !important;',
            '    flex-shrink: 0 !important;',
            '    box-sizing: border-box !important;',
            '  }',
            '  .dshp-dock-body,',
            '  .aYQbCq_body,',
            '  [class*="aYQbCq_body"] {',
            '    flex: 1 1 auto !important;',
            '    min-height: 0 !important;',
            '    overflow-y: auto !important;',
            '    -webkit-overflow-scrolling: touch !important;',
            '    overscroll-behavior: contain !important;',
            '    box-sizing: border-box !important;',
            '  }',
            '  .dshp-dock-body > *,',
            '  .dshp-dock-body .dshp-panel,',
            '  .dshp-dock-body .dshp-root {',
            '    max-height: none !important;',
            '    overflow-y: visible !important;',
            '    box-sizing: border-box !important;',
            '  }',
            '  .dshp-dock-body .dshp-panel {',
            '    padding: 12px !important;',
            '  }',
            '  .dshp-dock-resize,',
            '  .dshp-dock-resize-l,',
            '  .dshp-dock-resize-r,',
            '  .dshp-dock-resize-b,',
            '  [class*="dock-resize"],',
            '  [class*="panelResize"] {',
            '    display: none !important;',
            '  }',
            '  .dshp-auth-modal,',
            '  .dshp-modal,',
            '  [class*="dshp-auth-modal"],',
            '  [class*="dshp-modal"],',
            '  [data-plugin-modal] {',
            '    max-width: calc(100vw - 20px) !important;',
            '    max-height: calc(100vh - max(56px, calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 10px)) - 32px) !important;',
            '    max-height: calc(100dvh - max(56px, calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 10px)) - 32px) !important;',
            '    box-sizing: border-box !important;',
            '    overflow-y: auto !important;',
            '    -webkit-overflow-scrolling: touch !important;',
            '  }',
            '  /* 通用浮动弹出卡片/面板右上角强制悬浮关闭按钮 */',
            '  .dsh-floating-card-close {',
            '    position: absolute !important;',
            '    top: 6px !important;',
            '    right: 8px !important;',
            '    left: auto !important;',
            '    bottom: auto !important;',
            '    width: 28px !important;',
            '    height: 28px !important;',
            '    min-width: 28px !important;',
            '    min-height: 28px !important;',
            '    padding: 0 !important;',
            '    margin: 0 !important;',
            '    display: flex !important;',
            '    align-items: center !important;',
            '    justify-content: center !important;',
            '    background: rgba(44, 44, 46, 0.92) !important;',
            '    border: 1px solid rgba(255, 255, 255, 0.25) !important;',
            '    border-radius: 999px !important;',
            '    color: #ffffff !important;',
            '    font-size: 15px !important;',
            '    font-weight: bold !important;',
            '    line-height: 1 !important;',
            '    cursor: pointer !important;',
            '    z-index: 10080 !important;',
            '    box-shadow: 0 2px 8px rgba(0, 0, 0, 0.4) !important;',
            '    backdrop-filter: blur(8px) !important;',
            '    -webkit-backdrop-filter: blur(8px) !important;',
            '    user-select: none !important;',
            '    -webkit-tap-highlight-color: transparent !important;',
            '    pointer-events: auto !important;',
            '  }',
            '  .dsh-floating-card-close:active {',
            '    transform: scale(0.92) !important;',
            '    background: rgba(58, 58, 60, 0.98) !important;',
            '  }',
            '}',
            '/* 4. 暗黑模式按钮与交互控件对比度强化（老总铁律：杜绝灰白底+白字看不清） */',
            'body[data-ds-dark-theme] .NwyCaq_option,',
            'body[data-ds-dark-theme] [class*="NwyCaq_option"],',
            '@media (prefers-color-scheme: dark) {',
            '  .NwyCaq_option, [class*="NwyCaq_option"] {',
            '    background: #1c1c1e !important;',
            '    border: 1px solid rgba(255, 255, 255, 0.12) !important;',
            '    color: #f2f2f7 !important;',
            '  }',
            '  .NwyCaq_option .NwyCaq_number, [class*="NwyCaq_option"] [class*="NwyCaq_number"] {',
            '    background: #2c2c2e !important;',
            '    color: #e5e5ea !important;',
            '  }',
            '  .NwyCaq_option .NwyCaq_optionLabel, [class*="NwyCaq_option"] [class*="NwyCaq_optionLabel"] {',
            '    color: #ffffff !important;',
            '    font-weight: 500 !important;',
            '  }',
            '  .NwyCaq_option .NwyCaq_description, [class*="NwyCaq_option"] [class*="NwyCaq_description"] {',
            '    color: #a1a1a6 !important;',
            '  }',
            '  .NwyCaq_optionSelected, [class*="NwyCaq_optionSelected"],',
            '  .NwyCaq_option:hover:not(:disabled) {',
            '    background: #0a84ff !important;',
            '    border-color: #0a84ff !important;',
            '    color: #ffffff !important;',
            '  }',
            '  .NwyCaq_optionSelected .NwyCaq_number, [class*="NwyCaq_optionSelected"] [class*="NwyCaq_number"] {',
            '    background: rgba(255, 255, 255, 0.25) !important;',
            '    color: #ffffff !important;',
            '  }',
            '  .NwyCaq_optionSelected .NwyCaq_optionLabel, [class*="NwyCaq_optionSelected"] [class*="NwyCaq_optionLabel"],',
            '  .NwyCaq_optionSelected .NwyCaq_description, [class*="NwyCaq_optionSelected"] [class*="NwyCaq_description"] {',
            '    color: #ffffff !important;',
            '  }',
            '  .NwyCaq_customRow, [class*="NwyCaq_customRow"], [class*="NwyCaq_customBlock"] {',
            '    background: #1c1c1e !important;',
            '    border: 1px dashed rgba(255, 255, 255, 0.25) !important;',
            '  }',
            '  .NwyCaq_customRow input, [class*="NwyCaq_customRow"] input,',
            '  .NwyCaq_fieldInput, [class*="NwyCaq_fieldInput"] {',
            '    color: #ffffff !important;',
            '    background: transparent !important;',
            '  }',
            '  [data-mobile-nav="session-log"], button[data-mobile-nav="session-log"] {',
            '    background: #242426 !important;',
            '    color: #e5e5ea !important;',
            '    border: 1px solid rgba(255, 255, 255, 0.12) !important;',
            '  }',
            '  [data-mobile-nav="session-log"]:hover {',
            '    background: #2c2c2e !important;',
            '    color: #ffffff !important;',
            '  }',
            '  button.NwyCaq_waitButton, [class*="NwyCaq_waitButton"],',
            '  .PlanReviewPanel_card button, [class*="PlanReviewPanel_card"] button {',
            '    border-color: rgba(255, 255, 255, 0.2) !important;',
            '    color: #ffffff !important;',
            '  }',
            '}',
            '/* 5. 修复底部 token 用量及统计胶囊在手机端过宽溢出、需要横向滑动的严重体验问题 */',
            '/* 支持自动折行/多行展示，字体与边距精细化自适应，保证所有指标 100% 完整可见无需滑块 */',
            '.uWtHQG_dock {',
            '  flex-wrap: wrap !important;',
            '  gap: 3px 6px !important;',
            '  justify-content: center !important;',
            '  width: 100% !important;',
            '  max-width: 100% !important;',
            '  box-sizing: border-box !important;',
            '  overflow: visible !important;',
            '  padding: 2px 8px !important;',
            '}',
            '.z4IYsq_root, [data-composer-stats] {',
            '  flex-wrap: wrap !important;',
            '  gap: 3px 6px !important;',
            '  justify-content: center !important;',
            '  max-width: 100% !important;',
            '  box-sizing: border-box !important;',
            '  overflow: visible !important;',
            '}',
            '.z4IYsq_anchor {',
            '  max-width: 100% !important;',
            '  flex: 0 1 auto !important;',
            '}',
            '.z4IYsq_pill {',
            '  font-size: 11px !important;',
            '  padding: 2px 6px !important;',
            '  gap: 4px !important;',
            '  max-width: 100% !important;',
            '  white-space: normal !important;',
            '  word-break: break-all !important;',
            '  text-align: center !important;',
            '  line-height: 15px !important;',
            '  display: inline-block !important;',
            '}',
            '.z4IYsq_pill svg {',
            '  width: 12px !important;',
            '  height: 12px !important;',
            '  flex-shrink: 0 !important;',
            '}',
            '._7aoaqW_root {',
            '  max-width: 100% !important;',
            '  flex: 0 1 auto !important;',
            '}',
            '._7aoaqW_trigger {',
            '  font-size: 11px !important;',
            '  padding: 2px 6px !important;',
            '  gap: 4px !important;',
            '  line-height: 15px !important;',
            '  white-space: normal !important;',
            '}',
            '._7aoaqW_trigger svg {',
            '  width: 12px !important;',
            '  height: 12px !important;',
            '  flex-shrink: 0 !important;',
            '}',
            '/* 底部对话输入框与会话流留出移动端底部操作与安全区边距，紧凑贴合底部 */',
            ':root {',
            '  --dsh-composer-dock-inset: 2px !important;',
            '}',
            '.uWtHQG_root {',
            '  padding-bottom: max(6px, env(safe-area-inset-bottom)) !important;',
            '}',
            '.ank0OG_composerSeat {',
            '  padding-bottom: 2px !important;',
            '}',
            '/* 会话框 + 号对齐居中，防止图标偏下或未居中 */',
            '/* 🔴 v1.0.124：DSH 换版后旧的 .uWtHQG_add / .ank0OG_composerSeat 等哈希类名全部失效',
            '   （实测命中数 0），会话框底部的「圆圈 / 方框 / +号」集体失去居中 —— 老总报「又出现了」。',
            '   改用 [class*=] 属性包含选择器，并把按钮内部改成 flex 居中 + padding 清零：',
            '   实测 DSH 原生给这些按钮写的是 padding: 2px 6px 3px（上下不等），grid 布局下',
            '   图标恒定偏上 0.5px。清零后 Δy = 0。 */',
            '[class*=\"composerStack\"] [class*=\"_add\"],',
            '[class*=\"composerStack\"] [class*=\"_primary\"],',
            '[class*=\"composerStack\"] [class*=\"_send\"],',
            '[class*=\"composerStack\"] [class*=\"_stop\"],',
            '[class*=\"composerStack\"] [class*=\"_attach\"],',
            '[class*=\"composerStack\"] [class*=\"_voice\"],',
            '[class*=\"composerStack\"] [class*=\"_mic\"],',
            '[class*=\"composerStack\"] .dsh-po-btn-gear,',
            '[class*=\"composerStack\"] .dsh-po-btn-opt {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  padding: 0 !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*=\"composerStack\"] [class*=\"_add\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_primary\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_send\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_stop\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_attach\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_voice\"] > svg,',
            '[class*=\"composerStack\"] [class*=\"_mic\"] > svg,',
            '[class*=\"composerStack\"] .dsh-po-btn-gear > svg,',
            '[class*=\"composerStack\"] .dsh-po-btn-opt > svg {',
            '  display: block !important;',
            '  margin: auto !important;',
            '  flex: 0 0 auto !important;',
            '}',
            '[class*=\"composerStack\"] [class*=\"_row\"] {',
            '  align-items: center !important;',
            '}',
            '/* 🔴 v1.0.124 真凶：DSH 原生给发送那个大圆按钮加了 transform: translateY(-2px)',
            '   （实测 computed = matrix(1,0,0,1,0,-2)），把它单独抬高 2px。',
            '   结果 28px 的小按钮中心在 544.9、34px 的圆按钮中心在 542.9 —— 恒定差 2px，',
            '   视觉上就是「圆圈比 + 号高一点」。清掉这条位移后，5 个按钮中心全部落在 544.9，',
            '   离散度 2px → 0px。',
            '   🔴 v2.1 修复：发送按钮固定钉在输入框卡片最右侧！margin-left: auto 吸收左侧所有空隙，',
            '   彻底根治发送按钮随模型名称长短向左缩进的 bug！*/',
            '[class*=\"composerStack\"] [class*=\"_primary\"],',
            '[class*=\"composerStack\"] [class*=\"_send\"],',
            '[class*=\"composerStack\"] [class*=\"_stop\"] {',
            '  transform: none !important;',
            '  margin-left: auto !important;',
            '  flex-shrink: 0 !important;',
            '}',
            '/* ===== v1.0.125 底部插件小部件一行挤爆（老总 2026-10-20：「底部模型用量那些重叠。这是某个插件吧」）=====',
            '   真凶：会话输入框下方的插件 dock（VERcba_dock，DSH 哈希类，用 [class*=\"dock\"] 语义锚）',
            '   是 display:flex / flex-direction:row / flex-wrap:nowrap / justify-content:center，',
            '   里面塞着好几个插件的部件：费用明细按钮（.cm-stat-entry）、系统监控 CPU/内存',
            '   （.sm-dock-label/.sm-dock-value）、本会话费用（.cm-session-amount/.cm-bal-amt）、',
            '   下载速率与 token 环。部件总宽一超过 396px，nowrap 就让它们互相压',
            '   （真机实拍：CPU 的 CP 两个字被费用明细按钮盖住）。',
            '   修法：允许换行 + 行间距 3px。部件多时自动折到第二行，绝不互相压。',
            '   锚点用 [class*=\"composerStack\"] [class*=\"dock\"]，命中 dock 容器与 .cm-stat-dock 按钮',
            '   （后者是 block，wrap 对它无副作用），不碰抽屉里的任何元素。 */',
            '[class*=\"composerStack\"] [class*=\"dock\"] {',
            '  flex-wrap: wrap !important;',
            '  row-gap: 3px !important;',
            '  max-width: 100% !important;',
            '}',
            '/* ===== v1.0.127 会话框「模型选择器」下箭头压住发送按钮（老总 2026-10-20：',
            '   「还有会话框选着模型的下箭头，和右侧发送确定按钮重叠了」）=====',
            '   真因（430x932 实测；摘掉 App 注入 CSS 数值一模一样 → DSH 原生布局缺陷，非我们改坏）：',
            '     VERcba_trailing(x110..404) = [standardControls(x110..358)] + [发送按钮(x370..404)]',
            '     standardControls 里的 ofTiQG_root 被 flex 收缩到 153px，但它里面的 button.ofTiQG_trigger',
            '     仍按内容固有宽度算 171px = 8 + label 124 + 4 + effort 13 + 4 + chevron 14 + 4，',
            '     button 不吃父容器 153 → 右缘 376 越过 root 右缘 358 整 18px，压进发送按钮 6px。',
            '     窄屏更狠：393 档压 26px、375 档压 36px（老总截图正是这种）。',
            '   修法：按钮 max-width:100% 钳回父宽（修后右缘=root 右缘，与发送按钮留 12px），',
            '     label 收缩出省略号，箭头 svg flex:0 0 auto 保证永不被挤掉（修后三档箭头都完整）。',
            '   锚点用 [aria-label*=\"选择模型\"]（中文语义，换版不变）+ [class*=\"triggerLabel\"]',
            '     （CSS Module 局部名稳定，只有哈希前缀会变），绝不写 ofTiQG_ 哈希前缀。 */',
            '[class*=\"composerStack\"] button[aria-label*=\"选择模型\"] {',
            '  max-width: 100% !important;',
            '  min-width: 0 !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*=\"composerStack\"] button[aria-label*=\"选择模型\"] [class*=\"triggerLabel\"] {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '[class*=\"composerStack\"] button[aria-label*=\"选择模型\"] svg {',
            '  flex: 0 0 auto !important;',
            '}',
            '/* ===== v1.0.128 顶栏 CSS 直修（真机取证：v1.0.127 装机后 tab 下划线仍是 172pt 原样，',
            '   而 composer 修复生效 —— 说明 JS 几何 shim 在真机某环境整体死亡，CSS 注入是唯一',
            '   被真机证实存活的通道。顶栏三件事全部 CSS 化，JS 活着时内联样式优先级更高、自然接管，',
            '   JS 死了 CSS 兜底，两条腿互不打架）：',
            '   ① html 前缀拉高一档特异性：压过缓存里旧代理层 client.js 的 env padding 规则',
            '     （同特异性 !important 时后加载者胜，我们无法保证顺序 → 直接特异性获胜）；',
            '   ② 列顶 = 状态栏高 - 2 - 18（want 公式的 CSS 化）。变量用 --dsh-sb-native',
            '     （原生专属，防 DSH 自己写的 --dsh-statusbar=75 把目标带偏），未下发时 59 兜底',
            '     （主流灵动岛机型 59，14 Pro Max 实测值）；',
            '   ③ 36px 占位行压 0（原 fixTop 的 leading collapse 等价物），overflow:visible',
            '     保证绝对定位的左右抽屉开关照常可点。 */',
            'html [data-mobile-nav=\"frame\"] {',
            '  padding-top: 0px !important;',
            '}',
            '[data-mobile-nav=\"frame\"] [class*=\"centerCol\"] {',
            '  margin-top: calc(var(--dsh-sb-native, 59px) - 20px) !important;',
            '}',
            '[data-mobile-nav=\"frame\"] header > [class*=\"headerLeading\"] {',
            '  min-height: 0 !important;',
            '  height: 0 !important;',
            '  max-height: 0 !important;',
            '  overflow: visible !important;',
            '}',
            '.uWtHQG_add {',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  padding: 0 !important;',
            '  width: 28px !important;',
            '  height: 28px !important;',
            '  box-sizing: border-box !important;',
            '}',
            '.uWtHQG_add svg {',
            '  display: block !important;',
            '  margin: auto !important;',
            '  width: 14px !important;',
            '  height: 14px !important;',
            '}',
            '/* 原生语音输入按钮样式与动画 */',
            '.dsh-mobile-voice-btn {',
            '  width: 28px !important;',
            '  height: 28px !important;',
            '  border-radius: 50% !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  border: none !important;',
            '  background: transparent !important;',
            '  color: var(--dsw-alias-label-secondary, #666) !important;',
            '  cursor: pointer !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  flex: 0 0 28px !important;',
            '  transition: all 0.2s ease !important;',
            '}',
            '.dsh-mobile-voice-btn.recording {',
            '  background: #ff3b30 !important;',
            '  color: #ffffff !important;',
            '  box-shadow: 0 0 10px rgba(255, 59, 48, 0.6) !important;',
            '  animation: dshVoicePulse 1.2s infinite ease-in-out !important;',
            '}',
            '@keyframes dshVoicePulse {',
            '  0% { transform: scale(1); }',
            '  50% { transform: scale(1.12); }',
            '  100% { transform: scale(1); }',
            '}',
            '/* 移动端底部操作行防挤压重叠与紧凑布局 */',
            '.uWtHQG_row {',
            '  display: flex !important;',
            '  justify-content: space-between !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  flex-wrap: nowrap !important;',
            '  width: 100% !important;',
            '  box-sizing: border-box !important;',
            '}',
            '.uWtHQG_tools {',
            '  flex: 0 0 auto !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 3px !important;',
            '}',
            '.uWtHQG_trailing {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  min-width: 0 !important;',
            '  flex: 1 1 auto !important;',
            '  justify-content: flex-end !important;',
            '}',
            '.uWtHQG_standardControls {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  min-width: 0 !important;',
            '  flex: 0 1 auto !important;',
            '  overflow: hidden !important;',
            '}',
            '.dsh-po-capsule {',
            '  flex-shrink: 1 !important;',
            '  min-width: 0 !important;',
            '}',
            '.VYXhfG_trigger {',
            '  max-width: min(115px, 28vw) !important;',
            '  min-width: 0 !important;',
            '  flex-shrink: 1 !important;',
            '  padding: 0 4px !important;',
            '}',
            '.VYXhfG_triggerLabel {',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '  min-width: 0 !important;',
            '}',
            '/* 发送/停止/暂停圆形按钮纯正几何居中（消除文字/下箭头重叠穿透与偏移歪斜） */',
            '.uWtHQG_primary {',
            '  flex: 0 0 28px !important;',
            '  width: 28px !important;',
            '  height: 28px !important;',
            '  border-radius: 50% !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  padding: 0 !important;',
            '  margin-left: auto !important;',
            '  margin-top: 0 !important;',
            '  margin-bottom: 0 !important;',
            '  margin-right: 0 !important;',
            '  transform: none !important;',
            '  box-sizing: border-box !important;',
            '  flex-shrink: 0 !important;',
            '}',
            '.uWtHQG_primary svg {',
            '  display: block !important;',
            '  margin: 0 !important;',
            '  width: 14px !important;',
            '  height: 14px !important;',
            '  flex-shrink: 0 !important;',
            '}',
            '/* ===== v1.0.129 会话框底排防挤爆（老总真机 18:41 实锤：撤回/重优等状态按钮',
            '   出现时胶囊被撑到 209px，而 standardControls 只有 120px —— 整行爆开，',
            '   蓝色发送钮被推出屏幕右缘裁掉一半。F1 定案：胶囊与 standardControls 允许换行，',
            '   胶囊变两行高、模型选择器落到下一行拿满宽度，发送钮钉在右下 x370..404 分毫不动。',
            '   实测：注入 撤回/重优 两个 60px 假按钮 → 越界 0、全部可点、composer 高 224→282。',
            '   静止态（无状态按钮）内容一行装得下，wrap 不触发，布局零变化。',
            '   v1.0.131(78)：shim_21 已把优化胶囊挪上插件条，standardControls 不再需要换行；',
            '   393/375 宽下 wrap 反而把模型选择器压到第二 flex 行（+8px）造成同行 4px 离散。',
            '   → 当时定案改回 nowrap。',
            '   🔵 v1.0.131(91) 最终定案：**不加任何 flex-wrap 干预**。',
            '   真机 03:47 的错乱全部来自「插件条搬位」（po 胶囊 transform 上移占位 + standardControls',
            '   padding-right:48px + 引擎 absolute 抢位），这三处已在 91 拆除。搬位一旦拆掉，',
            '   官方 nowrap 布局本身就是自洽的（实测 430 宽下 + 语音 盾 Lobster gemini 一行排开不重叠）。',
            '   实测反证：91 中途给 standardControls/row/trailing 开 wrap → 发送钮被挤到第三行、',
            '   行内离散 3px、元素纵向错位（比官方 nowrap 更差）。故此处一律交回官方原值。',
            '   选择器走结构路径，绝不写 dsh-po-capsule 这类今天有明天没的哈希/动态类名。 */',
            '[class*="composerStack"] [class*="VERcba_standardControls"] > div > div {',
            '  max-width: 100% !important;',
            '}',
            '/* ===== v1.0.131(94) 顶栏各模块定宽、互不重叠 =====',
            '   老总真机 13:38 实锤：会话标题与右侧「智能体团队 · 任务运行中」转圈徽标叠在一起，',
            '   且「轨/迹」「系统监/控」被挤成两行竖排。',
            '   实测（393 移动布局）：titleRow=[96,8,285,36]，headerUtilities=[282,12,79,28]；',
            '   crumbs 被本文件前文钉成 absolute + left:54/right:96，右缘算到 285 > 282 —— 实测重叠 3px；',
            '   同时「智能体团队」按钮又被强制 min-width:max-content 不许收缩，右侧只会更宽。',
            '   本组选择器特异性 (0,3,3) 高于前文 (0,2,1)，且排在数组最末 → 稳定生效：',
            '   ① 标题右预留改用 --dsh-head-right（fixHeaderFit 实测右侧模块宽度写入，JS 死时退回 96px）；',
            '   ② 标题内部一律单行省略，绝不溢出压右侧模块；',
            '   ③ tab 行三个 tab 永不竖排、永不收缩；其余模块各自限宽可省略。 */',
            'html body [data-phase] header [class*="titleRow"] [class*="crumbs"] {',
            '  right: var(--dsh-head-right, 96px) !important;',
            '  max-width: calc(100% - 54px - var(--dsh-head-right, 96px)) !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            'html body [data-phase] header [class*="titleRow"] [class*="crumbs"] * {',
            '  min-width: 0 !important;',
            '  max-width: 100% !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            'html body [data-phase] header [class*="headerUtilities"] {',
            '  flex: 0 0 auto !important;',
            '  max-width: 30vw !important;',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '}',
            'html body [data-phase] header [class*="headerUtilities"] * {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '[data-conversation-tabs] {',
            '  flex-wrap: nowrap !important;',
            '  min-width: 0 !important;',
            '}',
            '[data-conversation-tabs] > button[role="tab"] {',
            '  flex: 0 0 auto !important;',
            '  white-space: nowrap !important;',
            '  word-break: keep-all !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '}',
            '[data-conversation-tabs] > :not(button[role="tab"]) {',
            '  flex: 0 1 auto !important;',
            '  min-width: 0 !important;',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '}',
            '@media (max-width: 560px) {',
            '  [data-conversation-tabs] { gap: 12px !important; }',
            '  /* gap 36 → 12 之后，插件胶囊原来的 -14px 负边距会变成负间距（实测重叠 2px）→ 清零 */',
            '  [data-conversation-tabs] > [class*="dcc-root"],',
            '  [data-conversation-tabs] > [data-dsh-po-shell] { margin-left: 0 !important; }',
            '}',
            '/* 🔴 R47（v1.0.143，老总真机九犯「13 个后台任务」会话默认出屏）：防出屏必须有 CSS 兜底。',
            '   九犯实锤（_probe_r47_cssonly）：真机 JS 几何 shim 会整体死亡（R42 已证实的环境），',
            '   而 R35~R45 十版防出屏全写在 JS 守卫里 —— JS 一死，headerCorner 作为 flex 流内子项，',
            '   被超长胶囊推出屏外（CSS-only 沙箱实测 right=434 > vw=430，与真机症状同源）。',
            '   🔴 R48（v1.0.144，老总 10-26 14:17 真机「19 个后台任务」抽屉按钮只剩一条边）：',
            '   R47 把角标钉成 absolute right:2，但参照是 titleRow —— 标题行本身被超长胶囊挤窄',
            '   （实测 right=418 < vw=430）时，right:2 是相对 418 算的，按钮整颗被裁出屏幕。',
            '   🔴 R48b（老总令：抽屉按钮相对智能体团队按钮定位，那个按钮位置恒定）：',
            '   CSS 这里只做「脱离被挤窄的标题行」的兜底（JS 死时也不出屏）；',
            '   水平位置由 syncDrawerGeometry 每拍按智能体团队按钮的实测右缘 + 6px 间隙重算，',
            '   不拿屏幕宽度、也不拿标题行当参照。',
            '   JS 守卫继续负责微调（祖先滞留位移补偿），CSS 负责「JS 死也绝不出屏」的最后防线。 */',
            'html body [data-phase] header [class*="headerCorner"],',
            'html body header [class*="headerCorner"] {',
            '  position: fixed !important;',
            '  right: 2px !important;',
            '  top: 26px !important;',
            '  margin-top: 0 !important;',
            '  margin-left: 0 !important;',
            '  transform: none !important;',
            '  z-index: 21 !important;',
            '}',
            '/* 角标出流后，标题行里 flex 流内剩余模块（胶囊/团队）不得越右缘：',
            '   crumbs 已有 right:96 预留；headerUtilities 限宽 30vw 兜底（上方 R32 规则）。 */',

          ].join('\\n');
          function attach() {
            if (!document.head) { setTimeout(attach, 10); return; }
            if (!document.getElementById('dsh-ios-glass-enhancement')) {
              document.head.appendChild(style);
            }
          }
          attach();

          // v1.0.120 页面类型自适应布局锁（彻底废除 :has() 选择器，iOS 14/15/16 全兼容）
          // 1. DSH 主控页（DOM 内存在 #root 且加载 /assets/ 打包脚本）→ 锁定 html/body 为视口固定布局，
          //    与 1.0.70 黄金基线逐字一致，保证 DSH 首屏布局绝不回退；
          // 2. 自建仪表盘（9009 等）/外部网页 → 立刻注入解锁样式，恢复 100% 原生纵向滚动，绝不锁死；
          // 3. 顺带补齐首屏底色：暗黑模式直接铺 #151517 深色底，绝不再出现刺眼白屏。
          (function adaptPageLayoutLock() {
            var LOCK_ID = 'dsh-ios-page-lock';
            var UNLOCK_ID = 'dsh-ios-page-unlock';
            var LOCK_CSS = 'html, body { overflow: hidden !important; overscroll-behavior: none !important; position: fixed !important; inset: 0 !important; width: 100% !important; height: 100% !important; }';
            var UNLOCK_CSS = 'html, body { overflow: auto !important; overscroll-behavior: auto !important; position: static !important; inset: auto !important; width: auto !important; height: auto !important; min-height: 100% !important; }';
            var decided = false;
            var tries = 0;

            function isPublicWebHost() {
              var h = (location.hostname || '').toLowerCase();
              var keys = ['aliyun.com', 'baidu.com', 'doubao.com', 'moonshot.cn', 'tencent.com',
                          'openai.com', 'chatgpt.com', 'claude.ai', 'google.com', 'grok.com',
                          'xfyun.cn', 'chatglm.cn', 'zhipuai.cn', 'minimax.chat', 'deepseek.com',
                          'volces.com', 'bigmodel.cn', 'qianwen.com'];
              for (var i = 0; i < keys.length; i++) { if (h.indexOf(keys[i]) !== -1) return true; }
              return false;
            }

            function isOwnPage() {
              // 公网大模型网页一律按外部网页处理，绝不锁定、绝不注入任何 DSH 布局补丁
              if (isPublicWebHost()) return false;
              // DSH 单页应用固定挂载在 #root 上；自建仪表盘（9009 等）与外部网页没有 #root
              return !!document.getElementById('root');
            }

            function put(id, css) {
              var head = document.head || document.documentElement;
              if (!head) return;
              var el = document.getElementById(id);
              if (!el) {
                el = document.createElement('style');
                el.id = id;
                el.textContent = css;
                head.appendChild(el);
              } else if (document.head && el.parentNode !== document.head) {
                document.head.appendChild(el);
              }
            }

            function apply() {
              var own = isOwnPage();
              var drop = document.getElementById(own ? UNLOCK_ID : LOCK_ID);
              if (drop && drop.parentNode) drop.parentNode.removeChild(drop);
              if (own) { put(LOCK_ID, LOCK_CSS); } else { put(UNLOCK_ID, UNLOCK_CSS); }
              return own;
            }

            // 加载期底色统一：DSH 首屏在 React 挂载前是「无样式白底」，
            // 暗黑模式下极为刺眼。这里在挂载前按系统深浅色铺 html/body 底色，
            // 一旦 #root 真正挂载就立刻撤掉覆盖，完全交还给 DSH 自己的主题样式。
            function paintPageBackground() {
              var html = document.documentElement;
              var body = document.body;
              if (!html) return;
              var rootEl = document.getElementById('root');
              var mounted = !!(rootEl && rootEl.children && rootEl.children.length > 0);
              if (mounted) {
                try { html.style.removeProperty('background-color'); } catch (e0) {}
                if (body) { try { body.style.removeProperty('background-color'); } catch (e1) {} }
                return true;
              }
              var dark = false;
              try {
                dark = !!(body && body.hasAttribute && body.hasAttribute('data-ds-dark-theme'));
              } catch (e2) { dark = false; }
              if (!dark) {
                try { dark = !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches); } catch (e3) {}
              }
              var color = dark ? '#151517' : '#ffffff';
              try { html.style.setProperty('background-color', color, 'important'); } catch (e4) {}
              if (body) { try { body.style.setProperty('background-color', color, 'important'); } catch (e5) {} }
              return false;
            }

            function watchTheme() {
              var ticks = 0;
              (function loop() {
                var done = paintPageBackground();
                if (done) return;                 // 已挂载：撤掉覆盖，停止轮询
                if (++ticks > 480) return;        // 最长 4 分钟，之后交给页面自身
                setTimeout(loop, 500);
              })();
            }

            function tick() {
              if (decided) return;
              if (!document.documentElement) { setTimeout(tick, 20); return; }
              if (apply()) { decided = true; watchTheme(); return; }
              // 普通网页 / 仪表盘：已立刻解锁原生滚动；3 秒内若确认是 DSH 页面则自动切换为锁定态。
              if (++tries > 120) { decided = true; return; }
              setTimeout(tick, 25);
            }
            tick();
          })();

          // 修复 iOS 移动端输入框与搜索框自动聚焦导致键盘弹窗问题：
          // 1. 切换会话时，Lexical 编辑器会自动调用 focusDraftEditor，导致切换会话直接弹出虚拟键盘；
          // 2. 模型快捷选择面板打开时，搜索框会自动 focus，导致软键盘遮挡弹层并引发 blur 误关；
          // 3. 点击会话框 + 号展开命令/文件弹窗时，禁止自动聚焦输入框弹出虚拟键盘；并为命令菜单右上角添加快捷 ✕ 关闭按钮；
          // 4. 保护移动端文本光标与选择自由：严禁在用户点击、滑动或打字时强行重置 Selection，
          //    让用户可以在输入框内任意滑动光标、选择文字、移动插入点！
          (function fixMobileInputAndSearchFocus() {
            var origFocus = HTMLElement.prototype.focus;
            var allowUserTouchFocus = false;
            var touchResetTimer = null;
            // 🔴 R81：最近一次「任意用户触碰」的时刻。用于放行「用户点了按钮才弹出来的输入框」
            //   （会话重命名、搜索、新建等弹层/抽屉里的自动聚焦）——这类自动聚焦属正常交互，
            //   但旧逻辑只认「点到输入框本体」，按钮触发的自动聚焦全被吞掉 → 那些地方也要手点两下。
            var lastAnyTap = 0;

            // 🔴 R81 加固（v2.2.10 全面排查）：一份「用户还在场」的全局授权窗，本层 focus 放行
            //   与长后台 reload 避让共用。切回会话点时点的是会话列表项，不在 composer 卡上，
            //   旧逻辑连「用户刚摸过屏幕」这件事都没记录 → 之后弹层输入框的自动聚焦也一并被吞。
            // 🔴 R104（v2.2.30）键盘弹不出根修 · 公共判定层：
            //   旧实现处处依赖官方 CSS Module 哈希类名（uWtHQG_input / VYXhfG_* / bqwvaa_*）。
            //   DSH 电脑端一换版，哈希前缀全变——2026-11-30 实测 3083：uWtHQG_input 命中 0，
            //   编辑器实为 QV5bUW_input（contenteditable div，不是 textarea）。于是「手指点在会话框上」
            //   这件事判不出来 → 授权窗不武装 → 前端 focus() 被吞 + Layer C 当场 blur →
            //   键盘永远弹不出；老总只能先点「权限」按钮（那一刻点在还活着的卡片节点上，把授权窗顶开）
            //   才恢复。改为「结构判定 + 触点坐标判定」双通道，不再赌任何哈希类名。
            function dshComposerRoot() {
              var s = null;
              try { s = document.querySelector('[class*="composerStack"]'); } catch (eR0) { }
              if (s) return s;
              try {
                var eds = document.querySelectorAll('[contenteditable="true"], textarea');
                for (var i = 0; i < eds.length; i++) {
                  var r = eds[i].getBoundingClientRect();
                  if (r.width > innerWidth * 0.5 && r.top > innerHeight * 0.42) {
                    // 🔴 R104 关键：兜底 root 只能「就地取材」向上最多 4 层、且高度不超过半屏。
                    //   旧写法用 closest('[class*="_card"], [class*="_root"]')——"_root" 会命中
                    //   应用外壳根节点（它是 document.body 所有子节点的祖先），于是挂在 body 上的
                    //   任何弹层/抽屉/浮层都被判成「在会话框里」，宽限被到处武装，
                    //   2.1.1「切会话不自动弹键盘」当场失效（实测 T5/T6 全穿透）。
                    var node = eds[i], up = 0;
                    while (node.parentElement && node.parentElement !== document.body && up < 4) {
                      var nr = node.parentElement.getBoundingClientRect();
                      if (nr.height > innerHeight * 0.5) break;
                      node = node.parentElement; up++;
                    }
                    return node;
                  }
                }
              } catch (eR1) { }
              return null;
            }
            function dshInComposer(el) {
              if (!el || !el.nodeType) return false;
              try { if (el.closest && el.closest('[class*="composerStack"]')) return true; } catch (eC0) { }
              var root = dshComposerRoot();
              try { if (root && root.contains && root.contains(el)) return true; } catch (eC1) { }
              return false;
            }
            // 手指是否直接落在「可输入本体」上（弹键盘的正当目标）
            function dshIsEditable(el) {
              if (!el || !el.nodeType) return false;
              try {
                if (el.isContentEditable === true) return true;
                var tg = String(el.tagName || '').toLowerCase();
                if (tg === 'textarea') return true;
                if (tg === 'input') return !/^(button|submit|checkbox|radio|range|file)$/i.test(el.type || '');
                if (el.getAttribute && el.getAttribute('contenteditable') === 'true') return true;
                if (el.getAttribute && el.getAttribute('role') === 'textbox') return true;
              } catch (eEd) { }
              return false;
            }
            // 触点坐标命中：手指按下去那一刻 e.target 常是刚被 React 换掉的失效节点
            //（closest 判不中），用坐标反查**当下真正在最上层的那个节点**，重挂载期间也不会丢授权。
            // 🔴 只认 elementFromPoint 的顶层结果（不是 elementsFromPoint 全列表）：
            //   否则抽屉/遮罩盖在会话框上方时，点在抽屉上的那一下会穿透误判成「点了会话框」，
            //   把 2.1.1「切会话不自动弹键盘」的语义顶掉（实测点会话列表项即误武装）。
            //   透明幽灵层（pointer-events:none）本就不出现在命中结果里，不受影响。
            function dshTapInComposer(e) {
              var x = null, y = null;
              try {
                var tl = (e.touches && e.touches[0]) || (e.changedTouches && e.changedTouches[0]);
                if (tl) { x = tl.clientX; y = tl.clientY; }
                else if (typeof e.clientX === 'number') { x = e.clientX; y = e.clientY; }
              } catch (eT0) { }
              if (typeof x !== 'number') return false;
              try {
                // 只认「此刻真正处在最上层」的那个节点：透明幽灵层（pointer-events:none）本就不进命中结果，
                // 而抽屉/浮层按钮等可交互遮挡物会正确判为「不是会话框」。
                // 🔴 严禁加「往上/往下挪 2px 再试」这类补偿：实测盖在会话框上的浮层触点会因此穿透武装宽限，
                //   把 2.1.1「切会话不自动弹键盘」顶掉（点浮层 = 点会话框，键盘照弹）。
                var top = document.elementFromPoint(x, y);
                if (top && dshInComposer(top)) return true;
              } catch (eT1) { }
              return false;
            }
            window.__dshInComposer = dshInComposer;
            window.__dshTapInComposer = dshTapInComposer;
            window.__dshComposerRoot = dshComposerRoot;
            // 现场排障探针（只读，不参与任何判定）：真机报「弹不出键盘」时一眼看出卡在哪一层
            window.__dshFocusAuth = function() {
              return {
                allow: !!allowUserTouchFocus,
                anyTapAgo: Date.now() - lastAnyTap,
                authLeft: (window.__dshTouchAuthUntil || 0) - Date.now(),
                cardLeft: (window.__dshComposerTapUntil || 0) - Date.now(),
                graceC: !!(window.__dshComposerGrace && window.__dshComposerGrace()),
                active: (document.activeElement || {}).tagName + '.' + String((document.activeElement || {}).className || '').slice(0, 24)
              };
            };

            var dshForceSeq = 0;
            function dshForceComposerFocus(seed) {
              var mySeq = ++dshForceSeq;
              var tries = [0, 300, 800, 1600];
              for (var ti = 0; ti < tries.length; ti++) {
                (function (delay) {
                  setTimeout(function () {
                    try {
                      if (mySeq !== dshForceSeq) return;                     // 有更新的手指动作，本次作废
                      if (document.visibilityState !== 'visible') return;
                      var ae = document.activeElement;
                      // 「已经聚焦上了」必须是聚焦在可输入元素本体，聚焦到卡片里某个按钮不算
                      if (ae && ae.tagName && dshInComposer(ae) && (ae.isContentEditable === true ||
                          String(ae.tagName).toLowerCase() === 'textarea' ||
                          (String(ae.tagName).toLowerCase() === 'input' && !/^(button|submit|checkbox|radio|range|file)$/i.test(ae.type || '')))) return;
                      var host = (seed && seed.isConnected && seed.closest) ? seed : null;
                      var root = (host && (host.closest('[class*="composerStack"]') || dshComposerRoot())) || dshComposerRoot() || document.querySelector('[class*="composerStack"]');
                      if (!root || root === document.body) return;           // 判不出 composer 就绝不乱聚焦
                      var edit = null;
                      if (root.matches && root.matches('[contenteditable="true"], textarea')) edit = root;
                      if (!edit) edit = root.querySelector('[contenteditable="true"], textarea, [class*="_input"][role="textbox"]');
                      if (!edit) return;
                      if (edit.disabled === true || edit.readOnly === true || (edit.getAttribute && edit.getAttribute('aria-disabled') === 'true')) return;
                      origFocus.call(edit);
                    } catch (eFC) {}
                  }, delay);
                })(tries[ti]);
              }
            }

            function handleUserTouch(e) {
              var target = e.target;
              if (!target) return;
              lastAnyTap = Date.now();
              window.__dshLastTouchAt = Date.now();
              window.__dshTouchAuthUntil = Date.now() + 5000;

              // 如果用户点击的是 + 号按钮、命令弹窗菜单内部、或者模型快捷选择按钮/菜单，严禁唤起虚拟键盘
              if (target.closest('.uWtHQG_add') || target.closest('[class*="_add"]') || target.closest('[data-trigger-menu]') || target.closest('.bqwvaa_menu') || target.closest('.VYXhfG_trigger') || target.closest('.VYXhfG_root')) {
                // 特殊：只有真正直接点在模型搜索框 input 本身上才允许键盘，点外层/触发按钮绝对不准唤醒输入框
                if (!target.classList.contains('VYXhfG_search') && target.getAttribute('role') !== 'searchbox') {
                  allowUserTouchFocus = false;
                  return;
                }
              }

              var inputEl = target.closest('.uWtHQG_input') ||
                            target.closest('[contenteditable="true"]') ||
                            target.closest('textarea') ||
                            target.closest('.VYXhfG_search') ||
                            target.closest('input[role="searchbox"]') ||
                            target.closest('input:not([type="button"]):not([type="submit"]):not([type="radio"]):not([type="checkbox"])');

              // 如果正在显示模型选择菜单，严禁将附近的会话输入框误判为触碰目标！
              // 🔴 R81：只认「真的看得见」的菜单。菜单关闭后节点常留在 DOM 里（display:none /
              //   0 尺寸），旧写法只判存在 → 一旦残留就永久把 composer 触碰判成「误触」并 disarm，
              //   用户之后点会话框永远弹不出键盘（这正是另一条「无法弹键盘」的死路）。
              // 🔴 R104（v2.2.30）两条致命处一并修掉：
              //   ① 判活只认哈希类名 .VYXhfG_menu —— 今日 3083 命中 0，整段形同虚设（换版即失效）；
              //   ② 判据是「屏幕上有没有菜单开着」，而不是「手指是不是点在菜单里」→ 菜单一开，
              //      用户点会话框就被 disarm 并 return，键盘永远弹不出。
              //   现改为：结构判活（role=menu/listbox 或 *_menu 且真的可见、参与布局），
              //   且**只有手指落在这个可见菜单内部**才让路；点会话框永不再被误杀。
              var dshMenuHit = false;
              var dshMenuOpen = false;
              try {
                var dshMcs = document.querySelectorAll('[role="menu"], [role="listbox"], [class*="_menu"]');
                for (var mi = 0; mi < dshMcs.length; mi++) {
                  var mc = dshMcs[mi];
                  var mr = mc.getBoundingClientRect();
                  var ms = getComputedStyle(mc);
                  if (!(mr.width > 40 && mr.height > 20 && ms.visibility !== 'hidden' &&
                        ms.display !== 'none' && ms.opacity !== '0' && mc.getClientRects().length > 0)) continue;
                  dshMenuOpen = true;
                  if (mc.contains(target) || (target.closest && target.closest('[role="menu"], [role="listbox"], [class*="_menu"]') === mc)) {
                    dshMenuHit = true;
                    break;
                  }
                }
              } catch (eM) { }
              if (dshMenuHit && !dshIsEditable(target)) {
                allowUserTouchFocus = false;
                return;
              }

              // 🔴 R81（v2.2.10，老总「会话切出去再点进来（已有待发消息>2）键盘还是弹不出」）：
              //   切回会话时前端把 composer 重挂载，待发队列多让重排/流式回写把前端的 focus()
              //   推得比手势晚（常>1500ms），旧 allowUserTouchFocus 只认输入框近旁的触碰且 1500ms 就
              //   过期 → 迟到的 focus 被本层 override 吞掉 → 键盘永不弹。本会话内连发走 R80 的
              //   即时解防所以是好的，唯独切回是「延迟聚焦」触不到。
              //   解法：① 命中整张 composer 卡（含输入框/工具栏/卡片空白）即视为用户要输入，
              //        宽限窗拉到 4000ms 覆盖延迟聚焦；
              //        ② 点的是输入框本体时，直接用「未打桩前的原始 focus」强聚焦一次 ——
              //        绕过本层 override / Layer B 原型桩 / Layer C 实例桩，杜绝「前端被拒一次
              //        就不再重试」的死点。
              // 🔴 R104：命中判定走「结构 + 触点坐标」双通道（旧写法只认哈希类名，换版即全瞎）。
              var dshCard = dshInComposer(target) || dshTapInComposer(e);
              if (dshCard) {
                // 点「发送」不算「要输入」：沿用 R54/R76 的抑制窗语义，不武装宽限、不强聚焦
                // 🔴 R104：旧列表里 [class*="_trailing"] button:last-of-type 在今日 DOM 命中 2 个
                //   （模型选择器 dms-trigger 与发送钮 QV5bUW_primary）→ 点模型选择器被误判成点发送，
                //   凭空武装 1200ms 抑制窗。删除该条，只认「发送」语义。
                var dshSend = target.closest ? target.closest('[aria-label*="发送"], [class*="composerStack"] button[class*="_primary"]') : null;
                if (dshSend) return;

                allowUserTouchFocus = true;
                clearTimeout(touchResetTimer);
                touchResetTimer = setTimeout(function() { allowUserTouchFocus = false; }, 4000);
                // 🔴 R104：把「手指落在会话卡」这件事广播给 Layer B/C（跨 IIFE 只能走 window），
                //   否则 Layer C 的 focusin 兜不住 React 迟到聚焦，一上来就 blur → 无键盘。
                window.__dshComposerTapUntil = Date.now() + 4000;
                if (window.__dshArm) { try { window.__dshArm('A', target); } catch (eA1) { } }
                // R81：光武装宽限不够——排队/流式回写期间前端可能自己不给 focus（点了会话框毫无反应），
                // 所以手指落在卡片任何位置就用「未打桩的原始 focus」强聚焦，并在 0/300/800/1600ms 复查。
                dshForceComposerFocus(target && target.isConnected ? target : null);
                return;
              }

              // v1.0.86：豆包验证码是点外层格子，再由页面自己调用 focus()。
              // 点的位置附近有输入框，也算用户主动要输入，放行随后的聚焦，键盘才能弹。
              if (!inputEl && e.touches && e.touches.length && !dshMenuOpen) {
                var touch = e.touches[0];
                var near = document.elementsFromPoint(touch.clientX, touch.clientY) || [];
                for (var k = 0; k < near.length && k < 8; k++) {
                  var node = near[k];
                  if (!node || !node.querySelector) continue;
                  if (node.matches && node.matches('input, textarea, [contenteditable="true"]')) { inputEl = node; break; }
                  var inner = node.querySelector('input:not([type="button"]):not([type="submit"]):not([type="radio"]):not([type="checkbox"]), textarea, [contenteditable="true"]');
                  if (inner) {
                    var r = inner.getBoundingClientRect();
                    if (Math.abs(r.top + r.height / 2 - touch.clientY) < 80) { inputEl = inner; break; }
                  }
                }
              }

              if (inputEl) {
                allowUserTouchFocus = true;
                clearTimeout(touchResetTimer);
                touchResetTimer = setTimeout(function() {
                  allowUserTouchFocus = false;
                }, 1500);
              }
            }

            // 监听用户真人的手指触摸与点击
            // 🔴 R104：补 pointerdown —— 它在 iOS 上早于 touchstart/click 且必定触发，
            //   让「用户在场」这件事在重挂载竞态里也不会漏记。
            document.addEventListener('pointerdown', handleUserTouch, true);
            document.addEventListener('touchstart', handleUserTouch, true);
            document.addEventListener('touchend', handleUserTouch, true);
            document.addEventListener('click', handleUserTouch, true);

            // 拦截一切未经用户主动点击文本区域的自动化 .focus() 调用
            HTMLElement.prototype.focus = function(options) {
              var isSearchBox = this && (
                (this.classList && this.classList.contains('VYXhfG_search')) ||
                this.getAttribute('role') === 'searchbox' ||
                this.closest('.VYXhfG_menu') ||
                this.closest('.VYXhfG_root')
              );
              if (isSearchBox) {
                // 模型选择弹窗内部的搜索框绝对禁止程序自动调用 focus() 弹起软键盘！
                // 只有当用户用手指真切点击该搜索框时，才由原生 click 事件自然唤起输入。
                if (!allowUserTouchFocus) {
                  return;
                }
              }

              var isTextInput = this && (
                (this.classList && (this.classList.contains('uWtHQG_input') || this.classList.contains('VYXhfG_search'))) ||
                this.getAttribute('role') === 'searchbox' ||
                this.getAttribute('contenteditable') === 'true' ||
                this.isContentEditable ||
                this.tagName === 'TEXTAREA' ||
                (this.tagName === 'INPUT' && !['button', 'submit', 'checkbox', 'radio', 'range', 'file'].includes(this.type))
              );

              if (isTextInput) {
                // 🔴 R81 加固（v2.2.10 全面排查）：这里原来只认「点到输入框本体」的 1500ms 宽限，
                //   于是「用户点按钮 → 弹层输入框自动 focus」（会话重命名、搜索、新建文件夹等）
                //   一律被吞，用户得再点一次输入框。改为：5s 内有过任意手指触摸就放行**非 composer**
                //   输入框；composer 仍严格等卡命中（保住「切换会话不自动弹键盘」原语义）。
                var dshInComposer0 = dshInComposer(this);
                var dshAuthNow = allowUserTouchFocus ||
                  (!dshInComposer0 && Date.now() < (window.__dshTouchAuthUntil || 0));
                if (!dshAuthNow) {
                  // 严禁脚本自动化弹起虚拟键盘（尤其是切换会话、打开模型菜单、点击+号展开选项时）
                  if (dshInComposer0 || (Date.now() - lastAnyTap) > 800) {
                    // 仅排障探针存在时才记账（生产环境 __dshVeto 为 undefined，零开销、零行为变化）
                    if (window.__dshVeto) { try { window.__dshVeto('A', this, dshInComposer0); } catch (eV) { } }
                    return;
                  }
                }
              }
              return origFocus.apply(this, arguments);
            };

            // 全局关闭命令/选项弹窗辅助函数
            window.__dshDismissCommandMenu = function() {
              if (document.activeElement && document.activeElement.blur) {
                document.activeElement.blur();
              }
              var menu = document.querySelector('.bqwvaa_menu, [data-trigger-menu]');
              if (menu) {
                var fiberKey = Object.keys(menu).find(function(k) { return k.startsWith('__reactFiber$'); });
                var fiber = fiberKey ? menu[fiberKey] : null;
                while (fiber) {
                  if (fiber.memoizedProps && typeof fiber.memoizedProps.onDismiss === 'function') {
                    fiber.memoizedProps.onDismiss();
                    return true;
                  }
                  fiber = fiber.return;
                }
              }
              return false;
            };

            // 自动为弹出命令/选项菜单以及模型快捷选择面板右上角挂载明显的 ✕ 关闭按钮
            // R83：转统一调度器 scan=true（页面无突变时跳过；菜单出现必带突变，不漏）
            (window.__dshPoll || setInterval)(function() {
              var menu = document.querySelector('.bqwvaa_menu, [data-trigger-menu]');
              if (menu && !menu.querySelector('.dsh-mobile-menu-close-btn')) {
                var closeBtn = document.createElement('button');
                closeBtn.type = 'button';
                closeBtn.className = 'dsh-mobile-menu-close-btn';
                closeBtn.setAttribute('aria-label', '关闭选项菜单');
                closeBtn.innerHTML = '✕';
                closeBtn.style.cssText = 'position:absolute; top:8px; right:8px; z-index:120; width:26px; height:26px; border-radius:50%; background:rgba(120,120,128,0.2); border:none; display:inline-flex; align-items:center; justify-content:center; font-size:13px; font-weight:600; color:var(--dsw-alias-label-secondary, #666); cursor:pointer; padding:0;';

                function handleCloseClick(e) {
                  e.preventDefault();
                  e.stopPropagation();
                  window.__dshDismissCommandMenu();
                }
                closeBtn.addEventListener('click', handleCloseClick, true);
                closeBtn.addEventListener('touchend', handleCloseClick, true);
                menu.appendChild(closeBtn);
              }

              // 为模型快捷选择弹窗 (.VYXhfG_menu) 也挂载顶部显式关闭按钮
              var modelMenu = document.querySelector('.VYXhfG_menu');
              if (modelMenu && !modelMenu.querySelector('.dsh-mobile-model-close-btn')) {
                var modelCloseBtn = document.createElement('button');
                modelCloseBtn.type = 'button';
                modelCloseBtn.className = 'dsh-mobile-model-close-btn';
                modelCloseBtn.setAttribute('aria-label', '关闭模型选择');
                modelCloseBtn.innerHTML = '✕';
                modelCloseBtn.style.cssText = 'position:absolute; top:10px; right:12px; z-index:9999; width:28px; height:28px; border-radius:50%; background:rgba(120,120,128,0.25); border:none; display:inline-flex; align-items:center; justify-content:center; font-size:14px; font-weight:600; color:var(--dsw-alias-label-secondary, #888); cursor:pointer; padding:0; -webkit-tap-highlight-color:transparent;';

                function handleModelClose(e) {
                  e.preventDefault();
                  e.stopPropagation();
                  var trigger = document.querySelector('.VYXhfG_trigger');
                  if (trigger) {
                    trigger.click();
                  } else {
                    modelMenu.remove();
                  }
                }
                modelCloseBtn.addEventListener('click', handleModelClose, true);
                modelCloseBtn.addEventListener('touchend', handleModelClose, true);
                modelMenu.appendChild(modelCloseBtn);
              }
            }, 150, true);

            // 监听 blur 事件捕获阶段：当搜索框失去焦点（比如用户轻触关闭软键盘、完成输入）时，
            // 阻止该 blur 冒泡，避免 React 的 ModelSelect 组件触发 onBlur -> close() 将整个面板关闭！
            window.addEventListener('blur', function(e) {
              if (e.target && (
                (e.target.classList && e.target.classList.contains('VYXhfG_search')) ||
                e.target.getAttribute('role') === 'searchbox' ||
                (e.target.closest && e.target.closest('.VYXhfG_menu'))
              )) {
                e.stopImmediatePropagation();
              }
            }, true);

            // 同时监听 focusout 事件：键盘收起时 target.blur() 会派发 focusout，
            // 拦截它使其不冒泡到 document / window，确保模型选择面板稳固留在屏幕上！
            document.addEventListener('focusout', function(e) {
              var target = e.target;
              if (target && (
                (target.classList && target.classList.contains('VYXhfG_search')) ||
                target.getAttribute('role') === 'searchbox' ||
                (target.closest && target.closest('.VYXhfG_menu'))
              )) {
                var menu = target.closest('.VYXhfG_menu') || document.querySelector('.VYXhfG_menu');
                if (menu) {
                  e.stopImmediatePropagation();
                }
              }
            }, true);
          })();

          // 全局禁止双击网页意外缩放（保留图片预览灯箱内的正常缩放）
          (function setupDisableDoubleTapZoom() {
            var lastTouchEnd = 0;
            document.addEventListener('touchend', function(event) {
              var now = Date.now();
              if (now - lastTouchEnd <= 300) {
                // 如果在图片灯箱或预览区域内，允许双击缩放图片
                var inImageLightbox = event.target && event.target.closest && (
                  event.target.closest('[role="dialog"][aria-modal="true"]') ||
                  event.target.closest('[data-image-preview]') ||
                  event.target.closest('[data-document-zoom-surface]')
                );
                // 🔴 R81：输入区内的连点（双击定位/快速补字）不拦 —— 拦掉 touchend 会连坐合成
                //   click，编辑器拿不到这次点击就不再聚焦，键盘自然弹不出。
                var inComposer = event.target && event.target.closest && event.target.closest('[class*="composerStack"], textarea, [contenteditable="true"]');
                if (!inImageLightbox && !inComposer) {
                  event.preventDefault();
                }
              }
              lastTouchEnd = now;
            }, { passive: false });
          })();

          // 移动端图片预览支持双指无极放大缩小、单指平移拖拽与双击缩放重置
          (function setupMobileImagePinchZoom() {
            function bindImageZoom(imgEl, containerEl) {
              if (!imgEl || imgEl.dataset.dshPinchBound === '1') return;
              imgEl.dataset.dshPinchBound = '1';

              var scale = 1;
              var minScale = 1;
              var maxScale = 6;
              var tx = 0;
              var ty = 0;

              var startDist = 0;
              var startScale = 1;
              var startMidX = 0;
              var startMidY = 0;
              var startTx = 0;
              var startTy = 0;

              var isPanning = false;
              var panStartX = 0;
              var panStartY = 0;
              var lastTapTime = 0;

              imgEl.style.touchAction = 'none';
              imgEl.style.userSelect = 'none';
              imgEl.style.webkitUserSelect = 'none';
              imgEl.style.transformOrigin = 'center center';
              imgEl.style.willChange = 'transform';
              if (containerEl) {
                containerEl.style.touchAction = 'none';
                containerEl.style.overflow = 'hidden';
              }

              function applyTransform(animated) {
                imgEl.style.transition = animated ? 'transform 0.22s cubic-bezier(0.2, 0.8, 0.2, 1)' : 'none';
                if (scale <= 1.01) {
                  scale = 1;
                  tx = 0;
                  ty = 0;
                }
                imgEl.style.transform = 'translate3d(' + tx.toFixed(1) + 'px, ' + ty.toFixed(1) + 'px, 0) scale(' + scale.toFixed(3) + ')';
              }

              function getDistance(t1, t2) {
                var dx = t2.clientX - t1.clientX;
                var dy = t2.clientY - t1.clientY;
                return Math.sqrt(dx * dx + dy * dy);
              }

              var target = containerEl || imgEl;

              target.addEventListener('touchstart', function(e) {
                if (e.target && e.target.closest('button')) return;
                if (e.touches.length === 2) {
                  e.preventDefault();
                  e.stopPropagation();
                  isPanning = false;
                  startDist = getDistance(e.touches[0], e.touches[1]);
                  startScale = scale;
                  startMidX = (e.touches[0].clientX + e.touches[1].clientX) / 2;
                  startMidY = (e.touches[0].clientY + e.touches[1].clientY) / 2;
                  startTx = tx;
                  startTy = ty;
                } else if (e.touches.length === 1) {
                  var now = Date.now();
                  if (now - lastTapTime < 280) {
                    // 双击快速切换 1x <-> 2.5x 缩放
                    e.preventDefault();
                    e.stopPropagation();
                    if (scale > 1.05) {
                      scale = 1;
                      tx = 0;
                      ty = 0;
                    } else {
                      scale = 2.5;
                      tx = 0;
                      ty = 0;
                    }
                    applyTransform(true);
                    lastTapTime = 0;
                    return;
                  }
                  lastTapTime = now;

                  if (scale > 1.01) {
                    e.preventDefault();
                    e.stopPropagation();
                    isPanning = true;
                    panStartX = e.touches[0].clientX;
                    panStartY = e.touches[0].clientY;
                    startTx = tx;
                    startTy = ty;
                  }
                }
              }, { passive: false });

              target.addEventListener('touchmove', function(e) {
                if (e.touches.length === 2 && startDist > 0) {
                  e.preventDefault();
                  e.stopPropagation();
                  var dist = getDistance(e.touches[0], e.touches[1]);
                  var newScale = startScale * (dist / startDist);
                  if (newScale < 0.7) newScale = 0.7;
                  if (newScale > maxScale) newScale = maxScale;
                  scale = newScale;

                  var midX = (e.touches[0].clientX + e.touches[1].clientX) / 2;
                  var midY = (e.touches[0].clientY + e.touches[1].clientY) / 2;
                  tx = startTx + (midX - startMidX);
                  ty = startTy + (midY - startMidY);
                  applyTransform(false);
                } else if (e.touches.length === 1 && isPanning && scale > 1.01) {
                  e.preventDefault();
                  e.stopPropagation();
                  tx = startTx + (e.touches[0].clientX - panStartX);
                  ty = startTy + (e.touches[0].clientY - panStartY);
                  applyTransform(false);
                }
              }, { passive: false });

              target.addEventListener('touchend', function(e) {
                if (e.touches.length === 0) {
                  isPanning = false;
                  startDist = 0;
                  if (scale < minScale) {
                    scale = 1;
                    tx = 0;
                    ty = 0;
                    applyTransform(true);
                  }
                } else if (e.touches.length === 1) {
                  startDist = 0;
                  if (scale > 1.01) {
                    isPanning = true;
                    panStartX = e.touches[0].clientX;
                    panStartY = e.touches[0].clientY;
                    startTx = tx;
                    startTy = ty;
                  }
                }
              }, { passive: false });
            }

            // R83：转统一调度器 scan=true（新弹层/新图片必带突变，不漏）
            (window.__dshPoll || setInterval)(function() {
              // 1. 对话流点击图片弹出的全屏 ImageLightbox (role="dialog" + img)
              var dialogs = document.querySelectorAll('[role="dialog"][aria-modal="true"]');
              dialogs.forEach(function(dlg) {
                var img = dlg.querySelector('img');
                if (img && dlg.children.length <= 4) {
                  bindImageZoom(img, dlg);
                }
              });
              // 2. 右侧栏文件图片预览区的原图
              var docImgs = document.querySelectorAll('[data-image-preview] img, [data-document-zoom-surface] img');
              docImgs.forEach(function(img) {
                var container = img.closest('[data-image-preview]') || img.parentElement;
                bindImageZoom(img, container);
              });
            }, 250, true);
          })();

          // 移动端会话输入框原生语音输入按钮注入与文本流式输入处理
          (function setupMobileVoiceInputBridge() {
            function updateVoiceButtonState(active) {
              var btn = document.querySelector('.dsh-mobile-voice-btn');
              if (!btn) return;
              if (active) {
                btn.classList.add('recording');
                btn.setAttribute('title', '正在录音...再次点击停止');
              } else {
                btn.classList.remove('recording');
                btn.setAttribute('title', '点击进行语音输入');
              }
            }

            // 2026-10-31 语音重复修复：原生改发「全量识别文本」，这里只替换自己插在
            // 输入框末尾的那段实时文本（vVoiceLive），不再光标无脑追加——SFSpeech 回改
            // 已识别内容时，旧增量协议会整段重插，同一句话重复多遍、顺序颠倒。
            var vVoiceBase = null;
            var vVoiceLive = '';
            function voiceTextNodes(el) {
              var out = []; var w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null);
              var n; while ((n = w.nextNode())) { if (n.nodeValue && n.nodeValue.length > 0) out.push(n); }
              return out;
            }
            function selectVoiceTail(el, n) {
              var nodes = voiceTextNodes(el); if (!nodes.length) return null;
              var total = 0, i; for (i = 0; i < nodes.length; i++) total += nodes[i].nodeValue.length;
              if (n > total) n = total; if (n <= 0) return null;
              var startOff = total - n, acc = 0, sN = null, sO = 0;
              for (i = 0; i < nodes.length; i++) {
                var len = nodes[i].nodeValue.length;
                if (acc + len >= startOff) { sN = nodes[i]; sO = startOff - acc; break; }
                acc += len;
              }
              if (!sN) return null;
              var last = nodes[nodes.length - 1];
              try { var r = document.createRange(); r.setStart(sN, sO); r.setEnd(last, last.nodeValue.length); return r; } catch (e) { return null; }
            }
            function moveVoiceCaretToEnd(el) {
              try {
                var nodes = voiceTextNodes(el); var r = document.createRange();
                if (nodes.length) { var last = nodes[nodes.length - 1]; r.setStart(last, last.nodeValue.length); r.collapse(true); }
                else { r.selectNodeContents(el); r.collapse(false); }
                var sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(r);
              } catch (e) {}
            }
            function voiceInputEl() {
              return document.querySelector('[class*="composerStack"] [class*="_input"]') ||
                     document.querySelector('.uWtHQG_input') ||
                     document.querySelector('[contenteditable="true"]') ||
                     document.querySelector('textarea');
            }
            window.__dshVoiceStateUpdate = function(active, text) {
              updateVoiceButtonState(active);
              if (active && (text === null || text === undefined)) {
                // 听写开始：快照基线（textarea 路径用），实时段清零
                var el0 = voiceInputEl();
                vVoiceBase = el0 ? (el0.isContentEditable ? (el0.innerText || '') : (el0.value || '')) : '';
                vVoiceLive = '';
                return;
              }
              if (!active) { vVoiceBase = null; vVoiceLive = ''; return; }
              if (!text || !text.length) return;
              var inputEl = voiceInputEl();
              if (!inputEl) return;
              if (inputEl.isContentEditable || inputEl.getAttribute('contenteditable') === 'true') {
                // contenteditable（Lexical 输入框）：选中自己插过的尾部实时段 → 原位改写
                inputEl.focus();
                var sel = window.getSelection();
                var replaced = false;
                if (vVoiceLive && vVoiceLive.length > 0) {
                  var range = selectVoiceTail(inputEl, vVoiceLive.length);
                  if (range) { sel.removeAllRanges(); sel.addRange(range); replaced = true; }
                }
                if (!replaced) moveVoiceCaretToEnd(inputEl);
                document.execCommand('insertText', false, String(text));
                vVoiceLive = String(text);
              } else {
                // textarea：基线 + 全量实时文本 整体重写
                inputEl.focus();
                inputEl.value = (vVoiceBase || '') + String(text);
                inputEl.selectionStart = inputEl.selectionEnd = inputEl.value.length;
                inputEl.dispatchEvent(new Event('input', { bubbles: true }));
                vVoiceLive = String(text);
              }
            };

            function ensureVoiceButton() {
              // v1.0.131：DSH 换版后 .uWtHQG_tools 永久命中 0（前缀已变 VERcba_），语音按钮因此消失。
              // 语义后缀优先，旧哈希仅作向后兼容兜底。
              var tools = document.querySelector('[class*="composerStack"] [class*="_tools"]') ||
                          document.querySelector('[class*="_tools"]') ||
                          document.querySelector('.uWtHQG_tools');
              if (!tools) return;
              if (tools.querySelector('.dsh-mobile-voice-btn')) return;

              var voiceBtn = document.createElement('button');
              voiceBtn.type = 'button';
              voiceBtn.className = 'dsh-mobile-voice-btn';
              voiceBtn.setAttribute('title', '点击进行语音输入');
              voiceBtn.innerHTML = '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"></path><path d="M19 10v2a7 7 0 0 1-14 0v-2"></path><line x1="12" y1="19" x2="12" y2="22"></line></svg>';

              voiceBtn.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation();
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshVoiceInput) {
                  window.webkit.messageHandlers.dshVoiceInput.postMessage({ action: 'toggle' });
                }
              });

              var addBtn = tools.querySelector('[class*="_add"], .uWtHQG_add, [aria-label*="添加文件"]');
              if (addBtn && addBtn.nextSibling) {
                tools.insertBefore(voiceBtn, addBtn.nextSibling);
              } else {
                tools.appendChild(voiceBtn);
              }
            }

            (window.__dshPoll || setInterval)(ensureVoiceButton, 600, true);
          })();

          // 移动端右侧边栏智能关闭辅助（遮罩与退出逻辑）
          (function setupMobileSidebarRightWatcher() {
              var backdrop = document.createElement('div');
              backdrop.className = 'dsh-mobile-sidebar-backdrop';
              // documentStart 时 body 可能尚未创建（null → TypeError 会连带杀死后续全部功能），
              // 改为等待 body 就绪后再挂载（v1.0.70 修复）
              function attachBackdrop() {
                if (!document.body) { setTimeout(attachBackdrop, 16); return; }
                document.body.appendChild(backdrop);
              }
              attachBackdrop();

            function toggleBackdrop(open) {
              if (open) {
                backdrop.classList.add('active');
              } else {
                backdrop.classList.remove('active');
              }
            }

            backdrop.addEventListener('click', function(e) {
              e.preventDefault();
              e.stopPropagation();
              // 触发侧边栏折叠按钮
              var toggle = document.querySelector('[data-sidebar-right-toggle]') || document.querySelector('.dMHGga_iconButton');
              if (toggle) {
                toggle.click();
              } else {
                // 模拟按下 Escape
                window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', bubbles: true }));
              }
            });

            // 移动端全级别菜单、弹窗与插件浮层自适应贴边、高对比度与防溢出看门狗
            (function installMobileLayoutWatchdog() {
              if (window.__dshMobileLayoutWatchdog) return;
              window.__dshMobileLayoutWatchdog = true;

              var PADDING = 10;

              function adjustElement(el) {
                if (!el || !(el instanceof HTMLElement)) return;
                if (el.offsetParent === null && el.style.display === 'none') return;

                /* 🔴 R33（v1.0.132(102)）：图片预览灯箱（官方 ImageLightbox）整层豁免。
                   它是 role=dialog + aria-modal + 内含 img 的全屏组件，尺寸靠 inset:0
                   四边锚定；本函数的 max-width/max-height + left/top 手术会把四边锚定
                   改成 top+left+auto → 塌缩成 5×0 隐形（探针 _probe_r34_lightbox.js
                   实测 rect [10,70,5,0]，挂载后 4ms 内完成），表现就是「点开图片放大
                   直接消失/闪退」，App 不退、无崩溃日志（老总 2026-10-24 报障）。
                   灯箱自带完整视口几何与关闭按钮钉位（另有 CSS 兜底），零接触。 */
                try {
                  if (el.matches('[role="dialog"][aria-modal="true"]') && el.querySelector('img')) return;
                } catch (eLb) {}

                /* 🔴 R111 加固（2026-12-06，借鉴 DSH Go「单一判据 + 能力降级」）：
                   会话右键菜单（role=menu，类名 X-dftW_* 不含 menu、无 data-menu-*）定位只归 DSH 原生。
                   即便将来有人把 [role="menu"] 误加回 TARGET_SELECTOR，这里也兜底跳过——
                   判据不确定时把控制权交还上游，不靠硬编码位置赌运气。
                   模型菜单 .VYXhfG_menu / 视图菜单 viewOptionsMenu / data-menu-* 浮层照旧防溢出。 */
                try {
                  if (el.getAttribute('role') === 'menu' &&
                      !el.matches('[data-menu-material],[data-menu-surface],[class*="menu" i]')) return;
                } catch (eSm) {}

                var winW = window.innerWidth;
                var winH = window.innerHeight;
                if (winW > 768) return;

                // 0. 🔴 v1.0.112：完全在屏幕外的元素一律不碰（关闭态的抽屉 / 弹层会故意停在屏外）。
                //    老逻辑只判「rect.left < PADDING 就硬写 left:10px」，不看元素是不是故意停在屏外，
                //    会把停在外面的弹层直接拽进屏幕（实证：left:-300px → x=10；top:1000px → 被强制居中）。
                //    判定用「与视口零重叠」= 整个盒子都在视口外（贴边 0px 也算屏外，因为它本来就看不见）；
                //    只要还有 1px 露在屏里就照旧处理，所以「越界浮层回收」的既有行为零变化。
                var pre = el.getBoundingClientRect();
                if (pre.right <= 0 || pre.left >= winW || pre.bottom <= 0 || pre.top >= winH) return;

                // 1. 宽度与高度安全限制与多级插件通用规范
                el.style.maxWidth = (winW - PADDING * 2) + 'px';
                el.style.boxSizing = 'border-box';
                el.style.maxHeight = (winH - PADDING * 2) + 'px';
                el.style.overflowY = 'auto';
                el.style.webkitOverflowScrolling = 'touch';

                // 2. 保证通用透明度规范：高对比度不透明背景（杜绝任何插件透明度过高导致文字穿透重叠）
                var isDark = document.body && document.body.hasAttribute('data-ds-dark-theme');
                if (!el.style.backgroundColor || el.style.backgroundColor === 'transparent' || el.style.backgroundColor.indexOf('rgba') !== -1) {
                  el.style.setProperty('background-color', isDark ? 'rgba(22, 24, 29, 0.98)' : 'rgba(255, 255, 255, 0.98)', 'important');
                  el.style.setProperty('backdrop-filter', 'blur(28px) saturate(180%)', 'important');
                  el.style.setProperty('-webkit-backdrop-filter', 'blur(28px) saturate(180%)', 'important');
                }

                var rect = el.getBoundingClientRect();

                // 3. 水平方向越界自动拉回安全区内
                if (rect.right > winW - PADDING) {
                  var overflowX = rect.right - (winW - PADDING);
                  var currentLeft = parseFloat(el.style.left) || rect.left;
                  var newLeft = Math.max(PADDING, currentLeft - overflowX);
                  el.style.left = newLeft + 'px';
                  el.style.right = 'auto';
                }
                if (rect.left < PADDING) {
                  el.style.left = PADDING + 'px';
                  el.style.right = 'auto';
                }

                // 4. v1.0.86：弹层垂直居中。之前把超出底部的弹层往上推、再把顶部锁死在 54px，
                //    验证码这类弹层的输入框被顶出屏幕，既不居中也点不到，键盘弹不出来。
                //    改为：比屏幕高的限制高度放进安全区，其余的居中。不再改写 top 把内容推出屏幕。
                var TOP_SAFE = Math.max(54, PADDING);
                var usable = winH - TOP_SAFE - PADDING;
                if (rect.height > usable) {
                  el.style.maxHeight = usable + 'px';
                  el.style.top = TOP_SAFE + 'px';
                  el.style.bottom = 'auto';
                } else if (rect.top < TOP_SAFE || rect.bottom > winH - PADDING) {
                  var centered = Math.max(TOP_SAFE, Math.round((winH - rect.height) / 2));
                  el.style.top = centered + 'px';
                  el.style.bottom = 'auto';
                }
              }

              var TARGET_SELECTOR = [
                // 🔴 2026-12-06 老总令：会话右键菜单（置顶/重命名/分叉/复制ID/归档）定位交还 DSH 原生，与 Safari 打开完全一致。
                //   build 198 只从 CSS 两处移除了 [role="menu"]，此处看门狗 100ms 轮询仍按该选择器强制改写
                //   left/top/right/bottom/maxHeight/overflow → 菜单落到屏幕左下角、归档项被裁切点不到。
                //   会话菜单类名 X-dftW_* 不含小写 menu、也无 data-menu-*，删本项即精准豁免；
                //   模型菜单 .VYXhfG_menu / 视图菜单 [class*="menu"] / 弹窗等其余选择器原样保留。
                '[role="listbox"]',
                '[role="dialog"]',
                '[data-menu-material]',
                '[data-menu-surface]',
                '.VYXhfG_menu',
                '[class*="menu"]',
                '[class*="modal"]',
                '[class*="Modal"]',
                '[class*="popup"]',
                '[class*="Popup"]',
                '[class*="dropdown"]',
                '[class*="Dropdown"]',
                '[class*="dialog"]',
                '[class*="Dialog"]',
                '[class*="_portal_"] > div',
                '.dsh-po-modal-container'
              ].join(',');

              /* 🔴 R112（2026-12-06，老总真机「侧边栏打开黑蒙版挡住所有内容、点击无反应」根治）：
                 DSH web 官方左抽屉遮罩 .vcssFG_drawerMask（232px 近黑块、z=1200）会压在侧边栏
                 .sidebarCol（z=71）之上，把抽屉左半盖成黑块、只剩右侧一条露出图钉/齿轮
                 （仿真 drawer_diag_430.png 与真机一比一，像素实测：0–232pt=rgb(21,21,21) 黑块、
                 232–280pt 才是侧边栏本体）。R101 靠 CSS `[data-sidebar-mask]{background:transparent}`
                 中和，但官方换版 / 属性变动 / 更高优先级 CSS 都会让它失效（老总真机正是失效态）。
                 本兜底不赌 CSS：每轮用 inline !important 强制透明 + 不拦截点击，优先级高于任何
                 外部 CSS，属性怎么变都命中。点外部关闭仍走 R101 document 捕获监听 → closeDir()，
                 零新增视觉模块、零 z/几何写入。模型菜单/视图菜单等其余弹层零影响。 */
              function neutralizeDrawerMask() {
                try {
                  var masks = document.querySelectorAll('[data-sidebar-mask], [data-mobile-nav="backdrop"]');
                  for (var mi = 0; mi < masks.length; mi++) {
                    var mk = masks[mi];
                    if (mk.style.background !== 'transparent') mk.style.setProperty('background', 'transparent', 'important');
                    if (mk.style.pointerEvents !== 'none') mk.style.setProperty('pointer-events', 'none', 'important');
                  }
                } catch (eNdm) {}
              }

              function scanAndAdjust() {
                if (window.innerWidth > 768) return;
                neutralizeDrawerMask();
                var candidates = document.querySelectorAll(TARGET_SELECTOR);
                for (var i = 0; i < candidates.length; i++) {
                  var node = candidates[i];
                  var style = window.getComputedStyle(node);
                  if (style.position === 'absolute' || style.position === 'fixed') {
                    adjustElement(node);
                  }
                }
              }

              var debounceTimer = null;
              function scheduleAdjust() {
                if (window.innerWidth > 768) return;
                if (debounceTimer) return;
                debounceTimer = setTimeout(function() {
                  debounceTimer = null;
                  scanAndAdjust();
                }, 100);
              }

              var observer = new MutationObserver(function() {
                scheduleAdjust();
              });
              // documentStart 时 document.body 可能尚未创建，等待就绪后再观察（v1.0.70 修复）
              function observeBodyForWatchdog() {
                if (!document.body) { setTimeout(observeBodyForWatchdog, 16); return; }
                observer.observe(document.body, { childList: true, subtree: true });
              }
              observeBodyForWatchdog();

              window.addEventListener('resize', scheduleAdjust, { passive: true });
              window.addEventListener('scroll', scheduleAdjust, { passive: true, capture: true });
            })();

            // 移动端聊天输入框回车/换行行为深度优化：
            // 解决 iOS 软键盘在聊天输入框长按或轻点“确定/换行”无法正常换行的问题。
            // 移动端交互铁律：手机软键盘上的 Return/换行键 专职负责文本插入换行；右侧独立的圆形蓝色发送按钮负责提交发送。
            (function setupMobileEnterKeyNewline() {
              window.addEventListener('keydown', function(e) {
                var target = e.target;
                if (!target) return;
                var input = target.closest ? (target.closest('.uWtHQG_input') || target.closest('[class*="composerStack"] [class*="_input"]')) : null;
                if (input) {
                  if (e.key === 'Enter' && !e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey) {
                    // 将纯 Enter 事件无缝转换为 Shift+Enter 语义，通知 Lexical 编辑器执行段落换行而非发送提交！
                    try {
                      Object.defineProperty(e, 'shiftKey', { get: function() { return true; } });
                    } catch (err) {}
                  }
                }
              }, true);

              // 自动为输入框设置 enterkeyhint="enter"，指示 iOS 虚拟键盘直接呈现标准的“换行”按键
              function setInputEnterKeyHint() {
                var inputs = document.querySelectorAll('.uWtHQG_input, [contenteditable="true"]');
                inputs.forEach(function(el) {
                  if (el.getAttribute('enterkeyhint') !== 'enter') {
                    el.setAttribute('enterkeyhint', 'enter');
                  }
                });
              }
              setInputEnterKeyHint();
              (window.__dshPoll || setInterval)(setInputEnterKeyHint, 500, true);
            })();

            // 关闭右侧面板函数
            window.__dshCloseRightPanel = function() {
              var toggle = document.querySelector('[data-sidebar-right-toggle]') || document.querySelector('button[aria-label="收起右侧边栏"]');
              if (toggle) {
                toggle.click();
                return;
              }
              var closeTab = document.querySelector('[data-dockkit-strip] [aria-label*="关闭"]') || document.querySelector('[data-dockkit-strip] button[aria-label="关闭"]');
              if (closeTab) {
                closeTab.click();
              }
              window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', bubbles: true }));
            };

            // 🔴 R35（老总 2026-10-24 三症状根治·几何守恒环）：随 syncPanelNav 的 300ms 节拍幂等校正——
            //   ① 右栏/侧栏内联 padding-top 钉回「原生状态栏 + 6 - topshift」：React 重挂载出新节点时
            //      CSS 变量公式是第一道（已改读 --dsh-sb-native），这里是第二道保险，值不对才写、幂等；
            //   ② 抽屉开关按钮防出屏：右溢就拉回、不溢就清补偿。
            //   🔴 R38（v1.0.136，老总三犯根治）防出屏五铁律：只认 header 内按钮 / 补偿量从基准位重算 /
            //      稳态门（动画/重挂载中途一律旁观）/ 幅值上限 / 面板内部按钮旧毒位移就地清除。
            //   🔴 R39（v1.0.137，真机四犯）救援 v2 两改：上限 48→160（「后台任务」胶囊让 flex 溢出
            //      可超 48，旧上限把按钮留在屏外）；稳态门改模糊 ±2px（胶囊文字周期变宽让坐标每拍
            //      抖 1px，旧全等门永不满足 → 救援永不触发——真机出屏而沙箱正常的差异根源）。
            function syncDrawerGeometry() {
              try {
                var nh = (typeof window.__dshNativeStatusBar === 'number' && window.__dshNativeStatusBar > 0) ? window.__dshNativeStatusBar : 59;
                // 🔴 R49（老总令：开始这排状态栏高一点）：全屏面板直接贴顶 y=0，不扣减会话页 topshift，
                //   增加顶部安全边距至 nh + 20px（即 nh + 6 + 14），避让灵动岛与系统时间不顶头。
                var pad = (nh + 6 + 14) + 'px';
                // 🔴 R59 补位（老总 2026-11-01：顶栏上移/下移反复）：R59 把面板钉死 fixed 后，
                //   面板以视口定位、col 的内联 padding 不再作用于它 —— 写入名单必须补面板本体
                //   （含属性未落位阶段），挂载当拍直接写在面板上，首帧即 79。
                var cols = document.querySelectorAll('[class*="rightbarCol"], .CZPbNW_rightbarCol, [class*="sidebarCol"], .CZPbNW_sidebarCol, [data-sidebar-right-open], .dMHGga_panel[data-sidebar-right-open], .dMHGga_session');
                for (var gi = 0; gi < cols.length; gi++) {
                  var gc = cols[gi];
                  if (gc.style.getPropertyValue('padding-top') !== pad) {
                    gc.style.setProperty('padding-top', pad, 'important');
                  }
                }
                // 🔴 R38 铁律⑤（104 真机已中毒自愈）：面板内部开关按钮残留的旧版巨量位移
                //   （旧增量补位动画期误伤产物，实测 -448px）就地清除。只扫 header 以外的。
                var __staleSels = ['button[data-sidebar-right-toggle]', 'button[aria-label="收起右侧边栏"]', 'button[aria-label="打开右侧边栏"]'];
                for (var ssi = 0; ssi < __staleSels.length; ssi++) {
                  var __sts = document.querySelectorAll(__staleSels[ssi]);
                  for (var ssj = 0; ssj < __sts.length; ssj++) {
                    var __st = __sts[ssj];
                    if (!__st || (__st.closest && __st.closest('header'))) continue;
                    var __stf = __st.style ? __st.style.getPropertyValue('transform') : '';
                    if (!__stf || __stf.indexOf('translateX(') < 0) continue;
                    var __sn = 0, __ss = __stf, __sk;
                    while ((__sk = __ss.indexOf('translateX(')) >= 0) {
                      var __sv = parseFloat(__ss.substring(__sk + 11));
                      if (!isNaN(__sv)) __sn += __sv;
                      __ss = __ss.substring(__sk + 11);
                    }
                    if (Math.abs(__sn) > 64) __st.style.removeProperty('transform');
                  }
                }
                // 🔴 R38 铁律①：只认 header 内的开关按钮，面板内部按钮一律不碰。
                // 🔴 R45（v1.0.142，老总 10-26 真机八犯「开→关抽屉回会话页仍出屏约 1/3」，
                //   指令：代码重构）：R35b 增量补位 / R38 基准位救援 / R39 稳态门+160 上限 /
                //   R43⑤ 死区+700ms / R44 视觉救援+1200ms **五层补丁全部废除**，换唯一守卫。
                //   唯一规则（每拍从**当前视觉位**直接解，绝不读旧值累加）：
                //     不变量 = 按钮视觉完整可见：right ≤ vw 且 left ≥ 0（自然位实测恰 430=vw
                //     贴边=DSH 原生设计，图标内缩 4px 描边不裁；真机症状全是 right≈vw+10 起）。
                //     natural（撤掉自身全部位移后的自然位）健康 → 目标位移 = 0（**清零一切
                //     transform**，含 -448 类旧毒与 DSH 滞留位移——自然位本来就在屏内，清零
                //     才是回位，"钉到近边"是八犯前几版过拉的根源）；
                //     natural 右溢 → 目标 = vw − naturalRight；左溢 → 目标 = −naturalLeft。
                //     目标 ≠ 当前位移 → **每拍直接写入目标值**（幂等：到位后 Δ=0 自然零写入）。
                //   🔴 R47（v1.0.143 九犯）：原「两拍稳定门」是 R39 同款坑——真机「N 个后台任务」
                //   胶囊文字随流式刷新每拍变宽，越界量逐拍抖动，门永不满足 → 守卫空转、按钮
                //   默认出屏（CSS-only 探针实锤 right=434>430 且顶行 scrollWidth 溢出）。
                //   门彻底删除：目标值每拍从当前视觉位整体重算，动画帧误读至多存活一拍即被
                //   下拍覆盖（R41 教训，此前一直没执行到位）。
                var db = document.querySelector('header button[aria-label="打开右侧边栏"], header button[aria-label="收起右侧边栏"]');
                // 🔴 R48c（老总 16:16 真机：右侧抽屉按钮整颗消失）：
                //   R48b 每拍都按智能体按钮的实测右缘重写 left。窄屏上那次测量是被挤偏的
                //   瞬时值，按钮被钉死在 left:80，整颗盖到标题上，右边看起来像没了。
                //   改成：平时一律清掉自己写过的 left/right，交回 CSS 的 right:2（贴屏幕右缘）；
                //   只有按钮真的跑出屏幕右缘时，才按智能体按钮的右缘 + 6px 拉回来。
                if (db) {
                  var __hc8 = db.closest ? db.closest('[class*="headerCorner"]') : null;
                  if (__hc8) {
                    var __cr8 = __hc8.getBoundingClientRect();
                    var __vw8 = window.innerWidth || 430;
                    var __row8 = document.querySelector('header [class*="titleRow"]');
                    if (__row8 && __cr8.height > 0) {
                      var __rr8 = __row8.getBoundingClientRect();
                      if (__rr8.height > 0) {
                        var __wantTop8 = Math.round(__rr8.top + (__rr8.height - __cr8.height) / 2);
                        var __curTop8 = parseFloat(__hc8.style.top);
                        if (isNaN(__curTop8) || Math.abs(__curTop8 - __wantTop8) > 1) {
                          __hc8.style.setProperty('top', __wantTop8 + 'px', 'important');
                        }
                      }
                    }
                    if (__cr8.width > 0 && __cr8.right > __vw8 - 1) {
                      var __team8 = document.querySelector('header button[aria-label*="智能体团队"]');
                      var __tr8 = __team8 ? __team8.getBoundingClientRect() : null;
                      var __base8 = (__tr8 && __tr8.width > 0 && __tr8.right > __vw8 * 0.5) ? (__tr8.right + 6) : (__vw8 - 2 - __cr8.width);
                      var __wantRight8 = Math.round(__vw8 - (__base8 + __cr8.width));
                      if (__wantRight8 < 2) __wantRight8 = 2;
                      __hc8.style.setProperty('right', __wantRight8 + 'px', 'important');
                      __hc8.style.setProperty('left', 'auto', 'important');
                    } else if (__hc8.style.left || (__hc8.style.right && __hc8.style.right !== '2px')) {
                      __hc8.style.removeProperty('left');
                      __hc8.style.setProperty('right', '2px', 'important');
                    }
                  }
                }
                if (db && (!db.closest || db.closest('header'))) {
                  var dr = db.getBoundingClientRect();
                  if (dr.width > 0) {
                    var __gW = (window.innerWidth || 430) - 2;
                    var __gTotal = 0, __gScan = db.style.getPropertyValue('transform') || '', __gK;
                    while ((__gK = __gScan.indexOf('translateX(')) >= 0) {
                      var __gV = parseFloat(__gScan.substring(__gK + 11));
                      if (!isNaN(__gV)) __gTotal += __gV;
                      __gScan = __gScan.substring(__gK + 11);
                    }
                    var __gNatR = dr.right - __gTotal, __gNatL = dr.left - __gTotal;
                    var __gTarget = 0;
                    if (__gNatR > __gW) __gTarget = Math.round(__gW - __gNatR);
                    else if (__gNatL < 0) __gTarget = Math.round(-__gNatL);
                    if (Math.abs(__gTarget - __gTotal) > 0.5) {
                      if (__gTarget === 0) {
                        db.style.removeProperty('transform');
                        db.removeAttribute('data-dsh-btn-guard');
                      } else {
                        db.style.setProperty('transform', 'translateX(' + __gTarget + 'px)', 'important');
                        db.setAttribute('data-dsh-btn-guard', String(__gTarget));
                      }
                    }
                  }
                }

                // 🔴 R41（v1.0.138，老总真机 1.0.137 验收「开始页抽屉按钮还是超出屏幕」五犯根治）：
                //   真凶不是状态栏变量也不是 transform —— 抽屉面板内的顶栏是 DSH 标签条
                //   （对话/轨迹/系统监控/开始 每个都是标签），功能钮簇（退出全屏+收起右侧
                //   边栏）排在标签后面，标签一多整簇被推入 pane 的 overflow-x:hidden 裁剪区
                //   （沙箱注入 4 标签即复现：按钮 right 超屏 843px，物理拉不回）。
                //   注意：这里的「面板内收起按钮」与 R38 铁律①禁碰的「面板内按钮」不同——
                //   R38 禁的是旧逻辑在动画期对它**累减**出 -448px；本兜底是**簇级单值重算**
                //   （每拍从基准位重算、不累加、有上限），-448 类中毒在数学上不可能复发。
                //   遍历所有簇：主面板的 stripChrome 常隐藏，抽屉面板内的才是可见真身。
                try {
                  var __clusters = document.querySelectorAll('[class*="stripChrome"]');
                  for (var __ci = 0; __ci < __clusters.length && __ci < 12; __ci++) {
                    var __cluster = __clusters[__ci];
                    var __cr = __cluster.getBoundingClientRect();
                    if (__cr.width <= 0 || __cr.top < 0 || __cr.top >= 140) continue;
                    // 🔴 R43①（v1.0.140，真机六犯）：祖先链可见性判定 —— 面板收起时整块停在
                    //   视口右外侧（沙箱实测 x≈452=vw+22），其内部簇自然右缘 ≈880，旧逻辑
                    //   据此算出「越界 450」并整簇 translateX(-450~-880px) 拖进屏幕坐标，
                    //   叠加深色底色就成了真机顶栏那排幽灵按钮/黑块。任一祖先整块越过视口
                    //   右缘 = 隐藏态，直接跳过并清掉该簇的历史补偿。
                    var __visC = true, __anC = __cluster.parentElement;
                    for (var __ad = 0; __anC && __anC !== document.body && __ad < 12; __ad++, __anC = __anC.parentElement) {
                      var __arC = __anC.getBoundingClientRect();
                      if (__arC.width > 0) {
                        if (__arC.left >= window.innerWidth) { __visC = false; break; }
                        // 🔴 R49（老总 2026-10-26 真机：打开抽屉三个按钮闪烁一下才归位根治）：
                        //   祖先是抽屉面板（rightbarCol/sidebarCol）时：
                        //   只要面板还在屏幕右侧外部（left > 0）或带有非零 transform 位移，说明抽屉正在
                        //   滑动动画中（未达到停靠稳态）。此时内部按钮正随抽屉整体平滑滑入，
                        //   绝不允许对其施加临时的 translateX 平移，否则滑入中途会被强拽出闪烁跳变！
                        var __cls = (__anC.className && typeof __anC.className === 'string') ? __anC.className : '';
                        if (__cls.indexOf('rightbarCol') >= 0 || __cls.indexOf('sidebarCol') >= 0 || __anC.hasAttribute('data-sidebar-right-open')) {
                          var __anStyle = getComputedStyle(__anC);
                          if (__arC.left > 0.5 || (__anStyle.transform && __anStyle.transform !== 'none' && __anStyle.transform.indexOf('matrix(1, 0, 0, 1, 0, 0)') === -1)) {
                            __visC = false;
                            break;
                          }
                        }
                      }
                    }
                    if (!__visC) {
                      if (__cluster.getAttribute('data-dsh-strip-clamp') === '1') {
                        __cluster.style.removeProperty('transform');
                        __cluster.style.removeProperty('z-index');
                        __cluster.removeAttribute('data-dsh-strip-clamp');
                      }
                      continue;
                    }
                    var __cn = 0, __cs2 = __cluster.style.getPropertyValue('transform'), __ck;
                    while ((__ck = __cs2.indexOf('translateX(')) >= 0) {
                      var __cv = parseFloat(__cs2.substring(__ck + 11));
                      if (!isNaN(__cv)) __cn += __cv;
                      __cs2 = __cs2.substring(__ck + 11);
                    }
                    var __baseR = __cr.right - __cn;
                    var __overC = Math.round(__baseR - (window.innerWidth - 4));
                    //    R43②：上限保持 1200 —— 真机标签拥挤实测可把簇推到超屏 843px（4 标签），
                    //    上限砍小会把这条主修复一起废掉；屏外容器（幽灵按钮来源）已由 ① 的
                    //    祖先链可见性判定整体排除，两者互不冲突。
                    if (__overC > 2 && __overC <= 1200) {
                      __cluster.style.setProperty('transform', 'translateX(' + (-__overC) + 'px)', 'important');
                      __cluster.style.setProperty('z-index', '9', 'important');
                      __cluster.setAttribute('data-dsh-strip-clamp', '1');
                    } else if (__overC <= 2 && __cluster.getAttribute('data-dsh-strip-clamp') === '1') {
                      __cluster.style.removeProperty('transform');
                      __cluster.style.removeProperty('z-index');
                      __cluster.removeAttribute('data-dsh-strip-clamp');
                    }
                  }
                } catch (eC) {}

                // 🔴 R43③（v1.0.140，真机六犯，最重要的一条）：顶栏活命自愈。
                //   凡本补丁自己写过的「簇级平移」或「顶栏上拉」，只要实测把所属行推出了
                //   它自己的父容器（父容器一旦 overflow:hidden/auto 就是硬裁剪 —— 真机那张
                //   截图里整条顶栏只剩 y64~69pt 一条 5pt 残影，正是这个形态），本拍立即
                //   撤回全部本补丁写入。铁律：**任何自家补丁都不允许把顶栏藏起来**，
                //   宁可放弃对齐/钳制，也不留「修复即遮死」的终态。
                try {
                  var __heals = document.querySelectorAll('[data-dsh-strip-clamp], [data-dsh-strip-pull-n]');
                  for (var __hi = 0; __hi < __heals.length; __hi++) {
                    var __he = __heals[__hi];
                    var __heR = __he.getBoundingClientRect();
                    var __heP = __he.parentElement;
                    var __hePR = __heP ? __heP.getBoundingClientRect() : null;
                    //    判据用「与父容器盒子还能重叠多少」而不是「是否完全在内」：簇里放着
                    //    32pt 按钮、行只有 28pt 属于原生布局，底部本来就会外溢几 pt，不能误判；
                    //    真正要抓的是「被推出父容器导致可见高度腰斩」（真机那条 5pt 残影）。
                    if (__hePR && __hePR.height > 0 && __heR.height > 0) {
                      var __ovH = Math.min(__heR.bottom, __hePR.bottom) - Math.max(__heR.top, __hePR.top);
                      if (__ovH < __heR.height * 0.5) {
                        __he.style.removeProperty('margin-top');
                        __he.style.removeProperty('transform');
                        __he.style.removeProperty('z-index');
                        __he.removeAttribute('data-dsh-strip-pull-n');
                        __he.removeAttribute('data-dsh-strip-clamp');
                      }
                    }
                  }
                } catch (eH) {}

                // 🔴 R41b（v1.0.138，老总「开始页顶栏和会话页一样高度」对齐式校正）：
                //   标签条内容行（chrome 按钮行）比会话页内容行（header 顶+8）低超过 3pt
                //   即上拉至齐平；齐平即零动作。对齐目标取自会话页自身 → 会话页不压状态栏，
                //   对齐后的开始页必然也不压（同高传递安全性）。门槛：标签条宿主与 header
                //   距离 Δ<40（开始页形态）；会话页标签行距 header ~85pt 被挡，永不误伤。
                //   绝对值单拍重算（不累加，防 R38 类振荡）；拉力记 data-dsh-strip-pull-n。
                try {
                  var __tsh = document.querySelector('[class*="tabHostHeader"]');
                  if (__tsh) {
                    var __tr2 = __tsh.getBoundingClientRect();
                    if (__tr2.width > 0) {
                      var __hdr2 = document.querySelector('header');
                      var __hdrTop2 = __hdr2 ? Math.round(__hdr2.getBoundingClientRect().top) : -1;
                      var __gap = (__hdrTop2 >= 0) ? (__tr2.top - __hdrTop2) : 999;
                      if (__gap < 40) {
                        var __contentNow = Math.round(__tr2.top) + 14;
                        try {
                          var __chbs = __tsh.querySelectorAll('button');
                          for (var __cbi = 0; __cbi < __chbs.length; __cbi++) {
                            var __cbr = __chbs[__cbi].getBoundingClientRect();
                            if (__cbr.width > 0 && __cbr.top >= 0) { __contentNow = Math.round(__cbr.top); break; }
                          }
                        } catch (eCB) {}
                        var __target = __hdrTop2 + 8;
                        var __pullOld = parseFloat(__tsh.getAttribute('data-dsh-strip-pull-n') || '0') || 0;
                        var __natural = __contentNow + __pullOld;
                        var __delta = __natural - __target;
                        // 🔴 R43④（v1.0.140，真机六犯）：拉力三重封顶。
                        //   ①对齐是「微调」，单次 ≤24px —— 要拉几十 px 必然量错了元素；
                        //   ②父容器一旦是裁剪容器（overflow-x:hidden 会把 overflow-y 也算成
                        //     auto，正是真机把整条顶栏裁成 5pt 残影的机制），上拉量绝不允许
                        //     超过「行顶到父容器顶」的可用余量，超了就是自己把顶栏推出可见区；
                        //   ③父容器不裁剪时按 24px 常规上限。
                        var __pr = __tsh.parentElement ? __tsh.parentElement.getBoundingClientRect() : null;
                        var __headroom = 24;
                        var __clips = false;
                        try {
                          var __pcs = __tsh.parentElement ? getComputedStyle(__tsh.parentElement) : null;
                          if (__pcs) __clips = (__pcs.overflowY !== 'visible' || __pcs.overflowX !== 'visible');
                        } catch (ePC) {}
                        if (__clips && __pr && __pr.height > 0) {
                          __headroom = Math.max(0, Math.floor(__tr2.top - __pr.top));
                        }
                        var __cap = Math.max(0, Math.min(24, __headroom));
                        var __newPull = (__delta > 3) ? Math.min(__cap, Math.round(__delta)) : 0;
                        if (__newPull !== __pullOld) {
                          if (__newPull > 0) {
                            __tsh.style.setProperty('margin-top', (-__newPull) + 'px', 'important');
                            __tsh.setAttribute('data-dsh-strip-pull-n', String(__newPull));
                          } else {
                            __tsh.style.removeProperty('margin-top');
                            __tsh.removeAttribute('data-dsh-strip-pull-n');
                          }
                        }
                      } else if (__tsh.getAttribute('data-dsh-strip-pull-n')) {
                        __tsh.style.removeProperty('margin-top');
                        __tsh.removeAttribute('data-dsh-strip-pull-n');
                      }
                    }
                  }
                } catch (eT2) {}
              } catch (eG) {}
            }

            // 🔴 R35b（老总 2026-10-24 二次报障根治）：--dsh-statusbar 值守卫。
            //   R35 只让自己的公式改读 --dsh-sb-native，但 DSH 自有规则（文件工作区/停靠面板头部等）
            //   仍直读 --dsh-statusbar —— DSH 会在抽屉/工作区切换等时机把它重写回偏大的 75，
            //   所有读它的元素随之整体下移 16~22px（真机「打开右侧抽屉到文件工作区，按钮还是下移」同根）。
            //   守卫：MutationObserver 在微任务里回写（先于浏览器渲染，肉眼零闪）+ 300ms 兜底环；
            //   幂等：值对就不写，零自振荡。原生变量未下发（纯浏览器环境）时整段静默。
            // 🔴 R39（v1.0.137，老总 1.0.136 真机「还是下移/还是出屏」四犯根治）守卫 v2 三补：
            //   ① 毒写 A/B 实测（_probe_r39_poison）：DSH 若整段覆写 html[style]，会把 --dsh-sb-native
            //     一起抹掉 —— 旧 nativeVal() 两个来源全灭 → 守卫 bail → 75 永久滞留，顶栏/列垫/
            //     目录按钮/抽屉开关实测全体 +16pt（=75−59）。v2 给守卫加「记忆冻结」：首次拿到
            //     原生值就存 __dshSbMemory，此后两来源全灭也认得 59。
            //   ② fixLevel 从只修 --dsh-statusbar 扩为三变量全恢复（sb / sb-native / topshift）——
            //     P2 实测 sb-native 丢失后所有 calc(var(--dsh-sb-native, var(--dsh-statusbar))) 兜底链
            //     全部被 75 带偏，修一个漏两个等于没修。
            //   ③ 观察范围从 html/body 两层扩到全子树：P3 实测 DSH 写在深层容器上时旧守卫完全不设防，
            //     该容器子树全体 +16pt。任何元素内联 --dsh-statusbar ≠ 原生值一律就地回写。
            (function setupDshStatusBarGuard() {
              if (window.__dshStatusBarGuard) return;
              window.__dshStatusBarGuard = true;
              function rawNative() {
                var v = (typeof window.__dshNativeStatusBar === 'number' && window.__dshNativeStatusBar > 0) ? window.__dshNativeStatusBar : 0;
                if (!v) { try { v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-sb-native')); } catch (e0) {} }
                return (v > 0) ? v : 0;
              }
              function nativeVal() {
                var v = rawNative();
                if (v > 0) {
                  // 记忆冻结：首次拿到真值就记住，此后来源全灭（整段覆写）也认得它
                  if (!(window.__dshSbMemory > 0)) window.__dshSbMemory = v;
                  return v;
                }
                return (window.__dshSbMemory > 0) ? window.__dshSbMemory : 0;
              }
              function tsVal() {
                return (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 18;
              }
              function fixLevel(el) {
                try {
                  if (!el || !el.style) return;
                  var n = nativeVal(); if (!(n > 0)) return;
                  var cur = parseFloat(el.style.getPropertyValue('--dsh-statusbar'));
                  if (isNaN(cur) || Math.abs(cur - n) >= 0.5) el.style.setProperty('--dsh-statusbar', n + 'px');
                  // 🔴 R39②：三变量全恢复 —— 整段覆写后 sb-native/topshift 一并回写，兜底链不再被 75 带偏
                  var nat = el.style.getPropertyValue('--dsh-sb-native');
                  var natN = parseFloat(nat);
                  if (isNaN(natN) || Math.abs(natN - n) >= 0.5) el.style.setProperty('--dsh-sb-native', n + 'px');
                  var curTs = parseFloat(el.style.getPropertyValue('--dsh-topshift'));
                  if (isNaN(curTs) || Math.abs(curTs - tsVal()) >= 0.5) el.style.setProperty('--dsh-topshift', tsVal() + 'px');
                } catch (e1) {}
              }
              function fixAll() { fixLevel(document.documentElement); fixLevel(document.body); }
              // 🔴 R39③：深层容器毒写就地回写 —— 只动内联带状态栏三变量且值偏离原生的元素。
              //   R50 补漏：原版深层只回写 --dsh-statusbar 一个变量，DSH 换版后抽屉切换时机若把
              //   --dsh-sb-native / --dsh-topshift 毒到深层容器，panel 兜底链读容器内联错值 →
              //   首帧偏低 → 守卫恢复后上跳。按需回写（元素没写的变量绝不补写，防改变布局）。
              function fixDeep(el) {
                try {
                  if (!el || !el.style || el === document.documentElement || el === document.body) return;
                  var n = nativeVal(); if (!(n > 0)) return;
                  var cur = parseFloat(el.style.getPropertyValue('--dsh-statusbar'));
                  if (!isNaN(cur) && Math.abs(cur - n) >= 0.5) el.style.setProperty('--dsh-statusbar', n + 'px');
                  var natN = parseFloat(el.style.getPropertyValue('--dsh-sb-native'));
                  if (!isNaN(natN) && Math.abs(natN - n) >= 0.5) el.style.setProperty('--dsh-sb-native', n + 'px');
                  var curTs = parseFloat(el.style.getPropertyValue('--dsh-topshift'));
                  if (!isNaN(curTs) && Math.abs(curTs - tsVal()) >= 0.5) el.style.setProperty('--dsh-topshift', tsVal() + 'px');
                } catch (e3) {}
              }
              function boot() {
                if (!document.documentElement) { setTimeout(boot, 16); return; }
                try {
                  // 🔴 R53（v2.1.8，老总 2026-11-01：抽屉打开顶栏偶尔下移跳一下）：守卫此前只盯
                  //   attributes —— DSH 在抽屉切换时**新建**的容器若出生就带毒 inline（75px），
                  //   不会触发属性观察，要等 300ms 轮才被 fixDeep 清掉 → 首帧偏低再跳回，肉眼
                  //   就是「偶尔一下」。补 childList：新增节点在**渲染前微任务**里整树预检
                  //   （只扫 style 属性里真带 --dsh- 的元素，上限封顶，流式小文本节点零开销），
                  //   首帧即正确值，跳动根除。
                  // 🔴 R83（v2.2.12，2026-11-18 真机发烫归因 _diag/_heat_ab.cjs A/B 实测）：本观察者
                  //   占 shim 层 JS 总耗时 79%（桌面 WebKit 25s 实测 5.45s / 232 批 / 单批 worst
                  //   558ms；裸页面同位观察者仅 231ms）—— 手机发热第一元凶。两刀，毒写三路径
                  //   （R39① 整段覆写 / R39③ 深层容器 / R53 出生带毒）的「渲染前微任务同步回写」
                  //   语义一字不动：
                  //   ① fixDeepTree 的 JS TreeWalker 逐点 getAttribute（≤400 节点 × ≤24 新增 =
                  //      单批最坏近万次调用）换成原生选择器 '[style*="--dsh-"]' 一趟扫完，
                  //      同语义（只命中内联 style 真带 --dsh- 的元素，含根自身），快 10~50 倍；
                  //   ② 批末 fixAll() 去抖 120ms —— 每批必跑 fixAll 与 300ms 兜底环纯重复；
                  //      html/body 层毒写改在属性突变分支里**同步** fixLevel(t)（仍在同一微任务、
                  //      先于渲染，R39① 整段覆写语义不变），深层毒写仍在 childList 分支同步回写。
                  function fixDeepTree(root) {
                    try {
                      if (!root || root.nodeType !== 1) return;
                      if (nativeVal() <= 0) return;
                      fixDeep(root);
                      var hits = root.querySelectorAll('[style*="--dsh-"]');
                      for (var i = 0; i < hits.length && i < 200; i++) fixDeep(hits[i]);
                    } catch (eT) {}
                  }
                  var fixAllDue = false;
                  function scheduleFixAll() {
                    if (fixAllDue) return;
                    fixAllDue = true;
                    setTimeout(function () { fixAllDue = false; try { fixAll(); } catch (eF) {} }, 120);
                  }
                  var mo = new MutationObserver(function (muts) {
                    for (var i = 0; i < muts.length; i++) {
                      var m = muts[i];
                      if (m.type === 'childList' && m.addedNodes && m.addedNodes.length) {
                        for (var j = 0; j < m.addedNodes.length && j < 24; j++) fixDeepTree(m.addedNodes[j]);
                        continue;
                      }
                      var t = m.target;
                      if (t === document.documentElement || t === document.body) { try { fixLevel(t); } catch (eL) {} continue; }
                      fixDeep(t);
                    }
                    scheduleFixAll();
                  });
                  // R50：盯住右栏开合属性 —— 抽屉切换正是 DSH 毒写状态栏变量的高发时机，
                  // 属性一变同微任务先恢复三变量，渲染帧里永远只见正确值（零跳变窗口）。
                  // R53：childList 一并盯住 —— 新节点出生带毒也在渲染前清掉（见 fixDeepTree）。
                  mo.observe(document.documentElement, { attributes: true, attributeFilter: ['style', 'data-sidebar-right-open', 'data-sidebar-right-panel'], childList: true, subtree: true });
                  var watchBody = function () {
                    if (document.body) { fixAll(); }
                    else setTimeout(watchBody, 16);
                  };
                  watchBody();
                } catch (e2) {}
                setInterval(fixAll, 300);
              }
              boot();
            })();

            // 🔴 R54（v2.1.8 引入 → v2.1.9 加固 → v2.1.10 focus 打桩 → 🔴 v2.1.11 终版——老总
            //   2026-11-01 真机「还是会闪烁一下键盘」）：打桩仍晚于键盘动画启动的唯一窗口 =
            //   布防时机。现在把布防提前到 **pointerdown 捕获段**（早于一切官方处理器）：
            //   键盘收起态按住发送的那一刻，抑制窗 + prototype 桩 + 实例桩同时就位——
            //   之后任何 handler 里的 focus() 都是真 no-op，键盘动画无从启动。
            //   实例桩兜底：万一 Lexical/运行时替换过 prototype.focus，实例自有属性照样拦。
            //   用户手指点输入框走浏览器内部聚焦通道不经 .focus()，零影响。
            (function setupSendBlurGuard() {
              if (window.__dshSendBlurGuard) return;
              window.__dshSendBlurGuard = true;
              var hadFocus = false, suppressUntil = 0;
              var focusPatched = false, origFocus = null, stubbed = [];
              function isInput(el) {
                if (!el || !el.tagName) return false;
                var tag = el.tagName.toLowerCase();
                return tag === 'textarea' || (tag === 'input' && (el.getAttribute('type') || 'text') !== 'button' && (el.getAttribute('type') || 'text') !== 'submit') || el.isContentEditable === true;
              }
              function hitSend(e) {
                try {
                  var t = e.target;
                  if (!t || !t.closest) return null;
                  // 🔴 R104（v2.2.30）：删除 [class*="trailing"] button:last-of-type —— 今日 3083 实测该条
                  //   命中 2 个节点（模型选择器 dms-trigger 与发送钮 QV5bUW_primary），点「模型/权限」
                  //   会被误判成点发送，凭空武装 1200ms 抑制窗 + focus 桩 → 之后点会话框弹不出键盘。
                  return t.closest('[aria-label*="发送"], [class*="composerStack"] button[class*="_primary"]');
                } catch (e0) { return null; }
              }
              // 🔴 R104：composer 命中判定统一走 Layer A 的「结构 + 触点坐标」公共层，
              //   不再依赖官方 CSS Module 哈希类名（uWtHQG_input 换版即失效）。
              function dshHitComposer(el, e) {
                try { if (window.__dshInComposer && el && window.__dshInComposer(el)) return true; } catch (e1) { }
                try { if (window.__dshTapInComposer && window.__dshTapInComposer(e)) return true; } catch (e2) { }
                try { if (el && el.closest && el.closest('[class*="composerStack"]')) return true; } catch (e3) { }
                return false;
              }
              function activeBlur() {
                try {
                  if (Date.now() > suppressUntil) return; // 🔴 R76：抑制窗解除（含用户手势 disarm）后 pending blur 一律哑火
                  var el = document.activeElement;
                  if (el && isInput(el)) el.blur();
                } catch (eB) {}
              }
              function unpatchAll() {
                try { if (origFocus) HTMLElement.prototype.focus = origFocus; } catch (eU1) {}
                origFocus = null;
                for (var i = 0; i < stubbed.length; i++) {
                  try { stubbed[i].el.focus = stubbed[i].fn; } catch (eU2) {}
                }
                stubbed = [];
                focusPatched = false;
              }
              function patchFocus() {
                if (focusPatched) return;
                focusPatched = true;
                try {
                  origFocus = HTMLElement.prototype.focus;
                  HTMLElement.prototype.focus = function () {
                    try { if (Date.now() < suppressUntil && isInput(this)) return; } catch (eF) {}
                    return origFocus.apply(this, arguments);
                  };
                } catch (eP) { focusPatched = false; }
                try {
                  var inputs = document.querySelectorAll('[class*="composerStack"] [contenteditable="true"], [class*="composerStack"] textarea, [class*="composerStack"] input:not([type="button"]):not([type="submit"])');
                  for (var ii = 0; ii < inputs.length && ii < 8; ii++) {
                    var el = inputs[ii];
                    if (el.__dshOrigFocus) continue;
                    el.__dshOrigFocus = el.focus;
                    el.focus = function () { try { if (Date.now() < suppressUntil) return; } catch (eF2) {} return el.__dshOrigFocus.apply(this, arguments); };
                    stubbed.push({ el: el, fn: el.__dshOrigFocus });
                  }
                } catch (eI) {}
                setTimeout(unpatchAll, 1500);
              }
              function arm() {
                if (window.__dshVeto) { try { window.__dshVeto('B-arm', null, false); } catch (eV0) { } }
                suppressUntil = Date.now() + 1200;
                patchFocus();
                setTimeout(activeBlur, 120);
                setTimeout(activeBlur, 400);
                setTimeout(activeBlur, 900);
              }
              document.addEventListener('pointerdown', function (e) {
                try {
                  // 🔴 R76（v2.2.5）用户手势一票否决：抑制窗活动期间手指点到输入框 = 立即解除抑制。
                  //   v2.1.11 的 focusin 同步 blur 与三连主动 blur 分不清「页面自动重聚焦」和
                  //   「用户点会话框」——R72 排队流（收起态点发送 → 1.2s 内点会话框）全程在窗内
                  //   被误杀：键盘弹不出来 / 弹了秒收。用户手势命中即当场作废整个窗口。
                  // 🔴 R80（2026-11-16 老总「待发信息超过 2 条还是无法弹出键盘」）：R76 的手势一票否决
                  //   实现只认 isInput(e.target)——待发消息多、回合流式回写频繁时 composer 整卡会重挂载/重排，
                  //   用户点会话框那一刻点中的节点瞬时不在输入框上，这条判不命中 → 抑制窗整个 1200ms 窗口
                  //   不解防 → 随后前端 refocus 输入框被原型桩拦掉 focus() → 键盘永不弹。
                  //   放宽到命中整张 composer 卡（含输入框、工具栏、卡片空白）：用户点会话框任何部位都当场解防。
                  // 🔴 R104（v2.2.30）：旧判据写死哈希类名 [class*="uWtHQG_input"]，官方换版后命中 0；
                  //   且只看 e.target，重挂载瞬间点在已脱离节点上照样判不中 → 抑制窗不解防 →
                  //   前端 refocus 被桩吞掉 → 键盘弹不出。改用结构 + 触点坐标双通道（dshHitComposer）。
                  if (Date.now() < suppressUntil) {
                    var dshPT = e.target;
                    if (isInput(dshPT) || dshHitComposer(dshPT, e)) {
                      suppressUntil = 0; unpatchAll();
                    }
                  }
                  if (!hitSend(e)) { hadFocus = false; return; }
                  hadFocus = isInput(document.activeElement);
                  // 🔴 v2.1.11：布防提前到 pointerdown（原在 click，晚于官方 pointer 类处理器）
                  if (!hadFocus) arm();
                } catch (e1) { hadFocus = false; }
              }, true);
              document.addEventListener('click', function (e) {
                try {
                  if (!hitSend(e)) return;
                  if (hadFocus) return;
                  arm();
                } catch (e2) {}
              }, true);
              document.addEventListener('focusin', function (e) {
                try {
                  if (Date.now() > suppressUntil) return;
                  if (isInput(e.target)) {
                    e.target.blur();
                  }
                } catch (e3) {}
              }, true);
            })();

            // 🔴 R40（v1.0.137，老总 2026-10-24「多终端占用/同步丢失」重大故障）：前台重同步。
            //   协议考古实证（DSH Desktop 侧 node_modules 源码）：会话事件订阅走 /api/remote.mux
            //   WebSocket，前端 ConnectionController 唯一的外部重连开关是 window "online" 事件
            //   （watchBrowserNetwork 只挂了 online/offline 两个监听 → setNetworkAvailable(true) →
            //   attempt=0、abort 当代连接、立即重连）；退避循环全靠 setTimeout 驱动，WKWebView
            //   后台挂起 JS 后，回前台只能等最后一个退避 timer 自然到期（最长 10s），若正停在
            //   「等待网络恢复」分支则**永远卡死** —— 这就是「电脑端在跑（转圈）、手机端不转圈
            //   不显示不同步」的根因（占用锁本身无超时是官方设计，见 REGRESSION R40）。
            //   修法：原生 appDidBecomeActive 调 __dshForegroundResync()，合成 online 事件正中
            //   官方重连开关（零 hack，完全复用官方恢复路径）；隐藏不足 5 秒的秒切不打扰。
            //   长后台（>90s）：__dshLongBgResync 补发 online 后 1.5s location.reload() 冷恢复
            //   （官方语义：刷新/重连只从持久事件重建会话，不丢数据）。
            (function setupForegroundResync() {
              if (window.__dshForegroundResync) return;
              var hiddenAt = 0;
              document.addEventListener('visibilitychange', function () {
                if (document.visibilityState === 'hidden') hiddenAt = Date.now();
              }, true);
              window.__dshLastHiddenFor = function () { return hiddenAt ? (Date.now() - hiddenAt) : 0; };
              window.__dshForegroundResync = function () {
                try {
                  if (document.visibilityState !== 'visible') return 'skip-invisible';
                  var gap = window.__dshLastHiddenFor();
                  if (gap > 0 && gap < 5000) return 'skip-short-gap';
                  window.dispatchEvent(new Event('online'));
                  setTimeout(function () {
                    try { if (document.visibilityState === 'visible') window.dispatchEvent(new Event('online')); } catch (e) {}
                  }, 3000);
                  return 'resync';
                } catch (e) { return 'err'; }
              };
              window.__dshLongBgResync = function () {
                try {
                  window.dispatchEvent(new Event('online'));
                  // 🔴 R76（v2.2.5）：1.5s 强刷先给输入态让路——回前台立刻点会话框的用户，
                  //   重载会把键盘连草稿一起带走（「弹出来又被关闭」的偶发源之一）。
                  //   聚焦态 500ms 步进等最多 8s，脱离聚焦或到顶照刷；R40 主修（online 重同步先行）不变。
                  var waited = 0;
                  var kick = function () {
                    var ae = null;
                    try { ae = document.activeElement; } catch (eA) {}
                    var typing = !!ae && !!ae.tagName && (String(ae.tagName).toLowerCase() === 'textarea' || String(ae.tagName).toLowerCase() === 'input' || ae.isContentEditable === true);
                    // 🔴 R81 加固（v2.2.10 全面排查）：手指刚点过（3 秒内）也不刷。回前台第一下就点
                    //   会话框的用户，reload 正落在键盘弹出那一刻，表现就是「点了弹一下又没了」。
                    var dshTouching = (Date.now() - (window.__dshLastTouchAt || 0)) < 3000;
                    if ((!typing && !dshTouching) || waited >= 8000) { try { location.reload(); } catch (e) {} return; }
                    waited += 500;
                    setTimeout(kick, 500);
                  };
                  setTimeout(kick, 1500);
                  return 'reload';
                } catch (e) { return 'err'; }
              };
            })();

            // 🔴 R37（老总 2026-10-24：会话框 + 号弹层「闪退」根治）：真凶不是几何也不是焦点——
            //   会话回合运行期间（AI 流式输出中）会话被「写句柄」持有，+ 弹层打开瞬间的命令目录
            //   预热拉取被服务端以 session/writer-held 拒绝，前端把弹层状态直接置回关闭（reducer
            //   路径，不经过任何关闭回调，所以无声无息秒死）。取证链：console 归因探针 + 空闲会话
            //   对照（_probe_r37_idle 空闲全程存活）+ 传输层双零（fetch/xhr 包装器够不到 RPC 通道）。
            //   兜底层只能在 React 状态层：弹层挂载后 2.5s 内、无任何用户 dismissing 事件、且内容
            //   还是空的 open:false 一律判定「伪关闭」吞掉；吞掉后 600ms 仍是空壳就注入一条状态
            //   提示行；弹层保持打开、点外部正常关闭。锚定语义属性 data-trigger-menu（哈希类随版换）。
            (function setupTriggerMenuKeeper() {
              if (window.__dshTriggerMenuKeeper) return;
              window.__dshTriggerMenuKeeper = true;
              var DISMISS = 0;
              document.addEventListener('pointerdown', function () { DISMISS = Date.now(); }, true);
              document.addEventListener('keydown', function (e) { if (e && e.key === 'Escape') DISMISS = Date.now(); }, true);
              function hookMenu(el) {
                if (!el || el.__dshKept) return;
                // 🔴 openedAt 初值 = 挂载时刻：open:true 的 set 发生在 React 渲染出弹层之前
                //    （状态变更先于挂载），包装器在挂载时才装上、必然错过本层的 open:true ——
                //    不用挂载时刻兜底，本层首次打开的失败关闭永远没有 openedAt 可依。
                el.__dshKept = { openedAt: Date.now(), gen: undefined, hint: false };
                try {
                  var fk = Object.keys(el).find(function (k) { return k.indexOf('__reactFiber$') === 0; });
                  var f = fk ? el[fk] : null;
                  var hops = 0;
                  while (f && hops < 60) {
                    var pr = f.memoizedProps;
                    if (pr && pr.menu && typeof pr.menu === 'object' && typeof pr.menu.set === 'function' && !pr.menu.__dshKeptWrap) {
                      var orig = pr.menu.set;
                      // 🔴 判据只用「时机」（签名对照实证：失败关闭与合法 dismiss 关闭的参数完全同形
                      //    都是 open:false+groups:[]，groups/textLen 全是烟雾弹）——失败关闭在
                      //    open:true 后 33~65ms（弹层还没渲染出来人类不可能响应），合法 dismiss
                      //    实测 900ms+。开层后 200ms 内、且开层后无任何用户 pointerdown/Escape
                      //    的 open:false 一律判定伪关闭吞掉；generation 必须同代（防跨轮误吞）。
                      pr.menu.set = function () {
                        try {
                          var a0 = arguments[0];
                          if (a0 && typeof a0 === 'object') {
                            var meta = el.__dshKept;
                            if (a0.open === true) {
                              meta.openedAt = Date.now();
                              meta.gen = a0.generation;
                            } else if (a0.open === false && meta.openedAt
                                       && (Date.now() - meta.openedAt) < 200
                                       && DISMISS < meta.openedAt
                                       && (meta.gen === undefined || a0.generation === undefined || a0.generation === meta.gen)) {
                              setTimeout(function () {
                                try {
                                  if (!el.isConnected || el.__dshKept.hint) return;
                                  if (el.querySelectorAll('[role="menuitem"],[role="option"]').length > 0) return;
                                  var view = el.querySelector('[class*="viewport"]') || el;
                                  var tip = document.createElement('div');
                                  tip.setAttribute('data-dsh-cmd-hint', '');
                                  tip.style.cssText = 'padding:14px 16px;font-size:13px;opacity:.62;line-height:1.5;text-align:left;';
                                  tip.textContent = '会话回合运行中，指令目录暂不可用——回合结束后重新打开即可。';
                                  view.appendChild(tip);
                                  el.__dshKept.hint = true;
                                } catch (eH) {}
                              }, 600);
                              return undefined;
                            }
                          }
                        } catch (eK) {}
                        return orig.apply(this, arguments);
                      };
                      pr.menu.__dshKeptWrap = true;
                      return;
                    }
                    f = f.return; hops++;
                  }
                } catch (eF) {}
              }
              function arm() {
                if (!document.body) { setTimeout(arm, 16); return; }
                var mo = new MutationObserver(function (muts) {
                  for (var i = 0; i < muts.length; i++) {
                    var add = muts[i].addedNodes;
                    for (var j = 0; j < add.length; j++) {
                      var n = add[j];
                      if (!n || n.nodeType !== 1) continue;
                      if (n.hasAttribute && n.hasAttribute('data-trigger-menu') && n.closest('[data-composer-overlay]')) hookMenu(n);
                      else if (n.querySelectorAll) {
                        var hits = n.querySelectorAll('[data-trigger-menu]');
                        for (var k = 0; k < hits.length; k++) {
                          if (hits[k].closest('[data-composer-overlay]')) hookMenu(hits[k]);
                        }
                      }
                    }
                  }
                });
                mo.observe(document.documentElement, { childList: true, subtree: true });
              }
              arm();
            })();

                // 🔴 R41c（v1.0.138，老总「打开关闭抽屉一闪一闪一会高一会低」根治·挂载即矫）：
                //   闪烁机制：每次开/关抽屉 React 重挂载面板/标签条 → 新节点带着 DSH 自己的
                //   偏低间距先渲染一帧 → 300ms 守恒环下一拍才纠正 → 肉眼跳变。根治：childList
                //   观察器在**渲染前的微任务**里对新增的面板/列/标签条节点立即跑一遍全部矫正
                //   （列垫 + 簇钳制 + 行高对齐），第一帧即正确；突发挂载用微任务合并成一拍。
                //   🔴 R43⑤（v1.0.140）：选择器补 `header` —— 真机「打开后一闪一闪」的另一半是
                //   顶栏开关按钮的救援在动画收尾后 1~2 拍才写位移；把 header 纳入挂载即矫，
                //   会话切换/抽屉开合导致 header 重挂时，救援也在**首帧渲染前**落地，肉眼无跳变。
                try {
                  if (!window.__dshMountGuard) {
                    window.__dshMountGuard = true;
                    var __mtSel = 'header, [class*="rightbarCol"], [class*="sidebarCol"], [class*="panel"], [class*="tabHostHeader"], [class*="tabStrip"], [class*="stripChrome"], [data-sidebar-right-open]';
                    var __mtPend = false;
                    var __mtMo = new MutationObserver(function (muts) {
                      for (var mi = 0; mi < muts.length; mi++) {
                        var add = muts[mi].addedNodes;
                        for (var mj = 0; mj < add.length; mj++) {
                          var nd = add[mj];
                          if (!nd || nd.nodeType !== 1) continue;
                          var hit = false;
                          try { hit = nd.matches(__mtSel) || nd.querySelector(__mtSel); } catch (eM) {}
                          if (hit) { __mtPend = true; break; }
                        }
                        if (__mtPend) break;
                      }
                      if (__mtPend) {
                        Promise.resolve().then(function () {
                          __mtPend = false;
                          try { syncDrawerGeometry(); } catch (eG2) {}
                        });
                      }
                    });
                    var __mtArm = function () {
                      if (document.documentElement) __mtMo.observe(document.documentElement, { childList: true, subtree: true });
                      else setTimeout(__mtArm, 16);
                    };
                    __mtArm();
                  }
                } catch (eMT) {}

                // 监听 DOM 树中的 data-sidebar-right-open 变化
            function syncPanelNav() {
              syncDrawerGeometry();
              // R35b 重锚：面板开合属性在新旧前端可能挂在不同元素上，直接按属性找载体，
              // 找不到再退回旧哈希类；值必须 === 'true' 才算开（防 DSH 挂 false 态误判）。
              var panel = document.querySelector('[data-sidebar-right-open="true"], .dMHGga_panel[data-sidebar-right-open]');
              var isOpen = !!panel && String(panel.getAttribute('data-sidebar-right-open') || '') === 'true';
              toggleBackdrop(!!isOpen);

              if (panel && isOpen) {
                // v1.0.78：不再注入「返回对话」蓝按钮和右上角「✕」。
                // 面板自带的返回和关闭已经够用，这两颗是重复的，用户反馈画蛇添足。
                // 旧版本注入过的，这里顺手清掉。
                var stale = panel.querySelectorAll('.dsh-mobile-panel-nav, .dsh-mobile-back-to-chat-btn, .dsh-mobile-panel-close-btn');
                for (var si = 0; si < stale.length; si++) {
                  if (stale[si].parentNode) stale[si].parentNode.removeChild(stale[si]);
                }

                // 优化文件不可预览页面的操作按钮（将手机端无感的“电脑打开”改造为手机“保存/分享”+明确标注电脑端）
                var emptyContainer = panel.querySelector('[data-textpreview-unsupported]');
                if (emptyContainer) {
                  var mobileSaveBtn = emptyContainer.querySelector('.dsh-mobile-save-file-btn');
                  if (!mobileSaveBtn) {
                    var pathEl = panel.querySelector('[data-textpreview-path]');
                    var fullPath = pathEl ? (pathEl.getAttribute('title') || pathEl.textContent || '') : '';
                    
                    mobileSaveBtn = document.createElement('button');
                    mobileSaveBtn.className = 'dsh-mobile-save-file-btn';
                    mobileSaveBtn.setAttribute('type', 'button');
                    mobileSaveBtn.innerHTML = '📥 保存 / 分享到手机';
                    mobileSaveBtn.addEventListener('click', function(e) {
                      e.preventDefault();
                      e.stopPropagation();
                      if (fullPath && window.__dshFetchAndShareFile) {
                        window.__dshFetchAndShareFile(fullPath);
                      } else {
                        // 触发通用文件传输
                        var down = document.querySelector('.dsh-mobile-download-btn');
                        if (down) down.click();
                      }
                    });

                    // 插入到 slot 容器前面，作为最醒目的主按钮
                    var slot = emptyContainer.querySelector('[data-slot*="unpreviewable"]');
                    if (slot) {
                      emptyContainer.insertBefore(mobileSaveBtn, slot);
                    } else {
                      emptyContainer.appendChild(mobileSaveBtn);
                    }
                  }

                  // 给原有的电脑端打开按钮增加明确的提示
                  var pcBtn = emptyContainer.querySelector('.PPCmka_main');
                  if (pcBtn && !pcBtn.dataset.dshPcAnnotated) {
                    pcBtn.dataset.dshPcAnnotated = 'true';
                    pcBtn.innerHTML = '🖥️ 在电脑端打开';
                    pcBtn.addEventListener('click', function() {
                      // 轻提示
                      if (window.__dshToast) window.__dshToast('已通知电脑端打开该文件');
                    }, true);
                  }
                }
              }
            }

            // 🔴 R57（v2.1.9，老总 2026-11-01「顶栏还是微微下移」终诊）：观察器原来只盯属性 ——
            //   DSH 开抽屉走「重挂载新列」路径时，data-sidebar-right-open 早已在新节点上、
            //   不产生属性变化 → syncPanelNav 不触发 → 内联 padding-top(79px) 要等 300ms 环
            //   才补上 → 顶条从 DSH 初始位（真机 ~76，其自身 --dsh-statusbar=75 基准）掉到
            //   79 =「微微下移一下」，间歇出现（重挂载路径才中）。补 childList：抽屉列一挂载
            //   **当拍**就跑 syncDrawerGeometry（微任务、渲染前），首帧即终值，跳动根除。
            var obs = new MutationObserver(function (muts) {
              var drawerMounted = false, attrHit = false;
              try {
                for (var mi = 0; mi < muts.length; mi++) {
                  var mm = muts[mi];
                  if (mm.type === 'attributes') { attrHit = true; continue; }
                  if (mm.type !== 'childList' || !mm.addedNodes || !mm.addedNodes.length) continue;
                  for (var ni = 0; ni < mm.addedNodes.length; ni++) {
                    var nn = mm.addedNodes[ni];
                    if (nn.nodeType !== 1) continue;
                    var nc = (typeof nn.className === 'string') ? nn.className : '';
                    if (nc.indexOf('rightbarCol') >= 0 || nc.indexOf('sidebarCol') >= 0 ||
                        (nn.querySelector && nn.querySelector('[class*="rightbarCol"],[class*="sidebarCol"]'))) {
                      drawerMounted = true; break;
                    }
                  }
                  if (drawerMounted) break;
                }
              } catch (eM) {}
              if (drawerMounted) { try { syncDrawerGeometry(); } catch (eD) {} }
              if (attrHit || drawerMounted) syncPanelNav();
            });
            // document.body 此刻可能尚未创建，同样需要等待就绪（v1.0.70 修复）
            function observeBody() {
              if (!document.body) { setTimeout(observeBody, 16); return; }
              // 🔴 R57：childList 一并盯住（抽屉列重挂载当拍即写 padding，见上方注释）
              obs.observe(document.body, { attributes: true, subtree: true, attributeFilter: ['data-sidebar-right-open', 'data-sidebar-right-panel'], childList: true, subtree: true });
            }
            observeBody();
            setInterval(syncPanelNav, 300);
          })();

          // 🔴 R36（老总 2026-10-24 方案落地）：左侧目录改手势操控。
          //   按钮已按老总方案整排隐藏（见样式表 R36 规则），交互约定：
          //   ① 屏幕左缘（起点 ≤32px）从左往右滑 ≥56px = 打开目录；
          //   ② 左缘从右往左滑 ≥56px = 依次「关目录 → 关右侧面板 → 子页返回」，
          //      三者都不命中就什么都不做 —— 主会话页没有「返回」按钮，天然钳制在会话主界面，不能再退。
          //   🔴 R36b（老总 2026-10-24 二次报障）：之前「左滑关/返回」是全屏任意位置都触发，
          //      真机横滑扫内容就误关误返 —— 现在两个方向都只认左缘 32px 竖条，
          //      左缘以外任何位置的横滑一律不响应。
          //   🔴 R36c（老总 2026-10-24 三次报障）：插件页整页根 SECTION 自带 overflow-x，
          //      被横滚豁免把落点其上的所有手势掐死，且该页无任何返回钮 → 死胡同。
          //      修：①整页级容器（近全宽全高）不算横滚豁免；②左滑链路四连兜底：
          //      关目录 → 关右侧面板 → 子页返回 → 都扑空就拉开目录，任何页面必有出口。
          //   防误触：起点在输入框/可编辑区、或触摸目标处于横向滚动容器内、或纵向位移占比过大，一律放行。
          //   WKWebView allowsBackForwardNavigationGestures=false，与系统边缘返回手势零冲突。
          (function setupDshEdgeGestures() {
            if (window.__dshEdgeGestures) return;
            window.__dshEdgeGestures = true;
            var EDGE = 32, DIST = 56;
            var sx = 0, sy = 0, st = 0, track = false;
            var dirLock = 'none';
            var isEdgeCandidate = false;

            function visible(el) {
              if (!el) return false;
              var r = el.getBoundingClientRect();
              if (r.width < 4 || r.height < 4) return false;
              var cs = getComputedStyle(el);
              return cs.display !== 'none' && cs.visibility !== 'hidden';
            }
            function inHScroll(el) {
              var d = 0;
              var vw = window.innerWidth, vh = window.innerHeight;
              var cur = el;
              while (cur && cur !== document.body && cur !== document.documentElement && d < 20) {
                try {
                  var tag = cur.tagName;
                  if (tag === 'TABLE' || tag === 'PRE') {
                    if (cur.scrollWidth > cur.clientWidth + 2) return true;
                  }
                  var cs = getComputedStyle(cur);
                  var ox = cs.overflowX;
                  if (ox === 'auto' || ox === 'scroll') {
                    // 🔴 R36c：整页级容器（近全宽且近全高，如插件页 page 根 SECTION）不算横向滚动区 ——
                    //    它只是页面壳，算进豁免会把落点在它上面的所有手势全掐死
                    //    （真机死胡同实锤：插件页任何滑动都打不进来）。真横滚部件（代码块/轮播/tab 条）
                    //    高度远小于整页，不受影响。
                    var r0 = cur.getBoundingClientRect();
                    if (!(r0.width >= vw * 0.9 && r0.height >= vh * 0.6)) {
                      if (cur.scrollWidth > cur.clientWidth + 2) return true;
                    }
                  }
                } catch (e) {}
                cur = cur.parentElement;
                d++;
              }
              return false;
            }
            function isDirOpen() {
              var closers = document.querySelectorAll('header button[aria-label="收起目录"], header button[aria-label="收起侧边栏"], [class*="sidebarCol"] button[aria-label="收起侧边栏"], [class*="sidebarCol"] button[aria-label="收起目录"]');
              for (var i = 0; i < closers.length; i++) { if (visible(closers[i])) return true; }
              var col = document.querySelector('[class*="sidebarCol"], .CZPbNW_sidebarCol');
              if (col) {
                var cr = col.getBoundingClientRect();
                if (cr.left > -80 && cr.width > 120) return true;
              }
              return false;
            }
            function clickFirst(list) {
              for (var i = 0; i < list.length; i++) {
                if (list[i]) { list[i].click(); return true; }
              }
              return false;
            }
            function openDir() {
              // display:none 的按钮 programmatic click 依然生效（pointer-events 不影响事件派发）
              return clickFirst([
                document.querySelector('header button[aria-label="打开目录"]'),
                document.querySelector('[data-mobile-nav="fab"]'),
                document.querySelector('header button[aria-label="打开侧边栏"]'),
                document.querySelector('[aria-label="打开左侧侧边栏"]')
              ]);
            }
            function closeDir() {
              return clickFirst([
                document.querySelector('header button[aria-label="收起目录"]'),
                document.querySelector('header button[aria-label="收起侧边栏"]'),
                document.querySelector('[class*="sidebarCol"] button[aria-label="收起侧边栏"]'),
                document.querySelector('[class*="sidebarCol"] button[aria-label="收起目录"]')
              ]);
            }
            // 🔴 R101（2026-11-22，v2.2.27）：左抽屉「点外部关闭」确定性兜底（R98 自建遮罩方案作废
            //   替换）——官方层级坏法太绕（mask z1200>sidebarCol z71、backdrop 被页面压死），仿真
            //   实测「抬层级」路径要么盖抽屉要么关不掉，弃用。R101 终案：CSS 中和两层坏遮罩（抽屉
            //   原生可见），document 捕获级监听「抽屉开着 + 点击目标在抽屉外 + 非开关按钮」→
            //   closeDir()（点官方收起按钮，R98 已证可程序化关闭）。零新增视觉模块、零 z 写入。
            (function setupLeftDrawerOutsideClose() {
              function lbIsToggle(t) {
                try {
                  if (!t || !t.closest) return false;
                  return !!t.closest('button[aria-label*="侧边栏"], button[aria-label*="目录"], [data-mobile-nav="fab"]');
                } catch (eLt) { return false; }
              }
              document.addEventListener('click', function (eLc) {
                try {
                  window.__dshLbTrace = (window.__dshLbTrace || 0) + 1;
                  if (!isDirOpen()) { window.__dshLbNotOpen = (window.__dshLbNotOpen || 0) + 1; return; }
                  var t = eLc.target;
                  if (lbIsToggle(t)) { window.__dshLbToggle = (window.__dshLbToggle || 0) + 1; return; }
                  if (t && t.closest && t.closest('[class*="sidebarCol"]')) { window.__dshLbInside = (window.__dshLbInside || 0) + 1; return; }
                  closeDir();
                  window.__dshLbFired = (window.__dshLbFired || 0) + 1;
                } catch (eLd) { window.__dshLbErr = String(eLd).slice(0, 80); }
              }, true);
              window.__dshLbArmed = 1;
            })();
            function isRightPanelOpen() {
              var p = document.querySelector('[data-sidebar-right-open="true"], .dMHGga_panel[data-sidebar-right-open]');
              return !!p;
            }
            function openRightPanel() {
              return clickFirst([
                document.querySelector('header button[aria-label="打开右侧边栏"]'),
                document.querySelector('button[aria-label="打开右侧边栏"]'),
                document.querySelector('[data-sidebar-right-expand="true"]'),
                document.querySelector('[data-sidebar-right-toggle]')
              ]);
            }
            function closeRightPanel() {
              try { if (window.__dshCloseRightPanel) { window.__dshCloseRightPanel(); return true; } } catch (e) {}
              return clickFirst([
                document.querySelector('button[aria-label="收起右侧边栏"]'),
                document.querySelector('[data-sidebar-right-toggle]')
              ]);
            }
            function goBack() {
              // 只认顶区可见的「返回/后退」按钮；主会话页没有 → 返回 false = 手势到底（钳制）
              var cands = document.querySelectorAll('button, [role="button"]');
              var best = null, bestX = 1e9;
              for (var i = 0; i < cands.length; i++) {
                var el = cands[i];
                if (!visible(el)) continue;
                var r = el.getBoundingClientRect();
                if (r.top > 220 || r.left < 0) continue;
                var lb = (el.getAttribute('aria-label') || '') + ' ' + (el.textContent || '');
                if (lb.indexOf('返回对话') >= 0 || lb.indexOf('返回会话') >= 0) { best = el; break; }
                if (lb.indexOf('返回') >= 0 || lb.indexOf('后退') >= 0) {
                  if (r.left < bestX) { bestX = r.left; best = el; }
                }
              }
              if (best) { best.click(); return true; }
              return false;
            }
            document.addEventListener('touchstart', function (e) {
              if (!e.touches || e.touches.length !== 1) { track = false; return; }
              var t = e.touches[0];
              // 🌟 核心手势优化：如果触摸起点落在任何横向可滚动的表格、代码块或滑块文案上，
              //    100% 将控制权无条件让给 WebKit 原生横向滚动，手势逻辑彻底放行退出！
              var el = e.target;
              if (el && el.closest && el.closest('input, textarea, [contenteditable="true"]')) { track = false; return; }
              if (inHScroll(el)) { track = false; return; }

              sx = t.clientX; sy = t.clientY; st = Date.now();
              dirLock = 'none';
              var vw = window.innerWidth;
              var dirOpen = isDirOpen();
              var rPanelOpen = isRightPanelOpen();
              isEdgeCandidate = (sx <= EDGE) || dirOpen;
              isRightEdgeCandidate = (sx >= vw - 40) || rPanelOpen;
              track = true;
            }, { passive: true });

            document.addEventListener('touchmove', function (e) {
              if (!track) return;
              var t = e.touches && e.touches[0];
              if (!t) return;
              if (inHScroll(e.target)) { track = false; dirLock = 'none'; return; }

              var dx = t.clientX - sx, dy = t.clientY - sy;
              var adx = dx < 0 ? -dx : dx, ady = dy < 0 ? -dy : dy;

              // 智能方向锁：位移达到 6px 时判断意图
              if (dirLock === 'none' && (adx >= 6 || ady >= 6)) {
                if ((isEdgeCandidate || isRightEdgeCandidate) && adx >= ady) {
                  dirLock = 'horizontal';
                } else if (ady > adx * 1.4) {
                  dirLock = 'vertical';
                } else if ((isEdgeCandidate || isRightEdgeCandidate) && adx > ady * 1.4) {
                  dirLock = 'horizontal';
                }
              }

              // 🔴 根治核心：一旦判定为横向滑动手势，强行阻止默认滚动行为，彻底切断底层会话上下颠簸！
              if (dirLock === 'horizontal') {
                if (e.cancelable) {
                  e.preventDefault();
                }
                e.stopPropagation();
              }
            }, { passive: false });

            document.addEventListener('touchend', function (e) {
              if (!track) return;
              track = false;
              var t = e.changedTouches && e.changedTouches[0];
              if (!t) return;
              var dx = t.clientX - sx, dy = t.clientY - sy;
              var adx = dx < 0 ? -dx : dx, ady = dy < 0 ? -dy : dy;
              var wasHorizontal = (dirLock === 'horizontal');
              dirLock = 'none';
              var vw = window.innerWidth;

              if (Date.now() - st > 1200 || adx < DIST || (adx < ady * 1.5 && !wasHorizontal)) return;
              var el = e.target;
              if (el && el.closest && el.closest('input, textarea, [contenteditable="true"]')) return;
              if (inHScroll(el)) return;
              if (dx > 0 && sx <= EDGE) {
                if (!isDirOpen()) openDir();
                return;
              }
              if (dx < 0 && sx <= EDGE) {
                if (isDirOpen()) { closeDir(); return; }
                var panel = document.querySelector('[data-sidebar-right-open="true"], .dMHGga_panel[data-sidebar-right-open]');
                if (panel) { closeRightPanel(); return; }
                if (goBack()) return;
                // 🔴 R36c：无返回钮的页面（插件页等全屏页）左滑到头 = 逃生 —— 自动拉开目录给出口。
                //    老总 2026-10-24 实证死胡同：进插件页后按钮全无、任何手势都退不出去。
                //    严禁任何页面成为死胡同：这里保底必有一个可用出口。
                if (!isDirOpen()) openDir();
                return;
              } else if (dx < 0 && isDirOpen()) {
                closeDir();
                return;
              }

              // 🌟 屏幕右缘长滑手势：屏幕右侧向左长滑打开右侧抽屉，右侧抽屉打开时向右滑关闭
              if (dx < -DIST && sx >= vw - 40) {
                if (!isRightPanelOpen()) openRightPanel();
                return;
              }
              if (dx > DIST && isRightPanelOpen()) {
                closeRightPanel();
                return;
              }
            }, { passive: true });
            document.addEventListener('touchcancel', function () {
              track = false;
              dirLock = 'none';
            }, { passive: true });
          })();

          // 2.0 任务状态监听与上报桥接（自动驱动后台保活、通知与灵动岛）
          (function setupTaskStatusBridge() {
            if (window.__dshTaskStatusBridge) return;
            window.__dshTaskStatusBridge = true;
            var lastState = 'idle';
            var lastSession = '';

            function getSessionTitle() {
              var el = document.querySelector('[class*="crumbs"], .ank0OG_crumbCurrent, [class*="crumbCurrent"]');
              var t = el ? (el.textContent || '').trim() : '当前会话';
              if (t.indexOf('Generate the session') !== -1) return '新会话';
              return t;
            }

            function checkStatus() {
              try {
                if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.dshNativeBridge) return;
                var bridge = window.webkit.messageHandlers.dshNativeBridge;
                var currentTitle = getSessionTitle();
                var isRunning = !!document.querySelector('[class*="ReasoningRow"], [aria-label*="停止"], [aria-label*="取消生成"]');
                
                if (isRunning && lastState !== 'running') {
                  lastState = 'running';
                  lastSession = currentTitle;
                  bridge.postMessage({
                    channel: 'task',
                    action: 'start',
                    payload: { sessionTitle: currentTitle, stepText: '正在深度思考与执行中...', isFinished: false }
                  });
                } else if (!isRunning && lastState === 'running') {
                  lastState = 'finished';
                  bridge.postMessage({
                    channel: 'task',
                    action: 'finish',
                    payload: { sessionTitle: lastSession || currentTitle, stepText: '执行完毕', isFinished: true }
                  });
                }
              } catch (e) {}
            }

            setInterval(checkStatus, 1500);
          })();

          // 2.1 会话标题净化：解决弱模型复读提示词导致标题变成 Generate the session tit 的 bug
          (function setupSessionTitleCleaner() {
            if (window.__dshTitleCleaner) return;
            window.__dshTitleCleaner = true;

            function sanitizeNode(node) {
              if (!node || node.nodeType !== 1) return;
              if (node.children && node.children.length > 0) return;
              var text = (node.textContent || '').trim();
              if (text.indexOf('Generate the session') !== -1) {
                var idx = text.indexOf('(');
                if (idx !== -1 && text.indexOf(')', idx) !== -1) {
                  var suffix = text.substring(idx);
                  var newT = '新会话 ' + suffix;
                  if (node.textContent !== newT) node.textContent = newT;
                } else {
                  if (node.textContent !== '新会话') node.textContent = '新会话';
                }
              }
            }

            function scanAndClean() {
              try {
                // 仅定向顶栏标题区域，绝不扫描左侧目录会话列表，杜绝影响会话列表的正常渲染！
                var targets = document.querySelectorAll('header .ank0OG_crumbCurrent, header .ank0OG_crumbSeg, header [class*="crumbCurrent"]');
                for (var i = 0; i < targets.length; i++) {
                  sanitizeNode(targets[i]);
                }
              } catch (e) {}
            }

            scanAndClean();
            (window.__dshPoll || setInterval)(scanAndClean, 4000, true);
          })();

          // 2.1.1 修复一：切换会话防自动弹键盘（只有手指真实点击输入框才弹键盘）
          (function setupAutoFocusSuppressor() {
            if (window.__dshAutoFocusSuppressor) return;
            window.__dshAutoFocusSuppressor = true;

            var userTappedComposer = false;
            var tapTimer = null;
            // 🔴 R81（v2.2.10，老总「会话切出去再次点进来（已有待发消息>2）还是无法弹键盘」）：
            //   切回会话时 React 重挂载 composer 并自动 focus 一次；待发>2 让待发队列重排/流式回写
            //   把这次 mount 的 auto-focus 推得比手势晚（常 >1200ms），本层 1200ms 宽限已过期 →
            //   迟到的 focus() 被原型桩吞掉；一旦被拒，前端认为「已聚焦」不再重试 → 键盘永不弹。
            //   解法：宽限窗只认「用户点了 composer 卡」（含卡片空白/工具行，不只是输入框本体），
            //   窗口与 Layer A 对齐拉到 4000ms，覆盖延迟自动聚焦。点会话列表/抽屉不武装宽限，
            //   保住 2.1.1「切换会话不自动弹键盘」的原始语义。
            // 🔴 R104（v2.2.30）「点会话框弹不出键盘，必须先点一次权限按钮」的真凶：
            //   本层 focusin 只要判到「聚焦目标在 composer 里且没宽限」就**当场 blur**。
            //   而宽限判据写死官方哈希类名 uWtHQG_input —— 2026-11-30 实测 3083 命中 0
            //   （编辑器实为 QV5bUW_input 的 contenteditable div），于是手指点在会话框上
            //   根本武装不了宽限；且 React 重挂载瞬间 e.target 常是已脱离文档的旧节点，
            //   closest 也判不中 → userTappedComposer 永远 false → 前端 focus 立刻被本层
            //   blur 掉（activeElement 掉回 BODY）→ 键盘弹不出。
            //   点「权限」之所以能救：那一下落在还活着的 composerStack 后代节点上，
            //   把 4000ms 宽限顶开，随后的聚焦才保住。
            //   修法：① 一律走 Layer A 的「结构 + 触点坐标」公共判定（不赌哈希类名）；
            //        ② 补 pointerdown（iOS 上早于 touchstart/click 且必触发）；
            //        ③ focusin 若目标是可输入本体且在 composer 结构内，用坐标反查兜底一次，
            //           仍判不出「用户在场」才让路 → 保住原语义又不会误杀真实手指输入。
            function dshInComposerAny(el, e) {
              try { if (window.__dshInComposer && window.__dshInComposer(el)) return true; } catch (e0) { }
              try { if (e && window.__dshTapInComposer && window.__dshTapInComposer(e)) return true; } catch (e1) { }
              // 🔴 这里绝不做「坐标反查 composer」的兜底：聚焦事件的 target 一定在文档里、结构判据必然有效；
              //   用坐标反查会把「盖在会话框上方的抽屉/弹层输入框」误判成 composer，误 blur 反而制造
              //   「搜索框、重命名框点不出键盘」的新死点。
              try { if (el && el.closest && el.closest('[class*="composerStack"]')) return true; } catch (e4) { }
              return false;
            }
            function markUserTap(e) {
              var target = e.target;
              if (dshInComposerAny(target, e)) {
                if (window.__dshArm) { try { window.__dshArm('C', target); } catch (eA0) { } }
                userTappedComposer = true;
                clearTimeout(tapTimer);
                tapTimer = setTimeout(function() { userTappedComposer = false; }, 4000);
              }
            }

            document.addEventListener('pointerdown', markUserTap, { passive: true, capture: true });
            document.addEventListener('touchstart', markUserTap, { passive: true, capture: true });
            document.addEventListener('mousedown', markUserTap, { passive: true, capture: true });

            function dshComposerGrace() {
              return userTappedComposer;
            }
            window.__dshComposerGrace = dshComposerGrace;

            document.addEventListener('focusin', function(e) {
              if (dshComposerGrace()) return;
              var ae = e.target;
              if (!dshInComposerAny(ae, null)) return;
              // 🔴 R104：聚焦事件本身不带手势信息，Layer A 命中 composer 时会写下 composerTapUntil
              //   时间戳（只有手指真的落在会话卡上才写），这里作为第二证据源。
              //   绝不能用「用户刚摸过屏幕」这种全局在场判据：切会话点的正是会话列表项，
              //   一放宽就把 2.1.1「切换会话不自动弹键盘」放回来了。
              var now = Date.now();
              try { if (window.__dshComposerTapUntil && now < window.__dshComposerTapUntil) return; } catch (eG0) { }
              if (typeof ae.blur === 'function') {
                if (window.__dshVeto) { try { window.__dshVeto('C', ae, true); } catch (eV2) { } }
                ae.blur();
              }
            }, true);

            var origFocus = HTMLTextAreaElement.prototype.focus;
            HTMLTextAreaElement.prototype.focus = function() {
              var isComposer = dshInComposerAny(this, null);
              if (isComposer && !dshComposerGrace()) {
                return;
              }
              return origFocus.apply(this, arguments);
            };
          })();

          // 2.1.1 修复二：点击会话重命名自动关闭左侧目录抽屉（防遮挡重命名输入框）
          (function setupRenameDrawerCloser() {
            if (window.__dshRenameCloser) return;
            window.__dshRenameCloser = true;

            function closeLeftDrawer() {
              var closeBtns = [
                document.querySelector('header button[aria-label="收起目录"]'),
                document.querySelector('header button[aria-label="收起侧边栏"]'),
                document.querySelector('[class*="sidebarCol"] button[aria-label="收起侧边栏"]'),
                document.querySelector('[class*="sidebarCol"] button[aria-label="收起目录"]')
              ];
              for (var i = 0; i < closeBtns.length; i++) {
                if (closeBtns[i]) {
                  closeBtns[i].click();
                  return true;
                }
              }
              return false;
            }

            // 1. 用户点击菜单中的“重命名”项时，收起目录
            document.addEventListener('click', function(e) {
              var el = e.target;
              if (!el) return;
              var btn = el.closest ? el.closest('button, [role="menuitem"], a, [class*="item"]') : null;
              if (btn) {
                var text = (btn.textContent || '').trim();
                var aria = (btn.getAttribute('aria-label') || '').trim();
                if (text.indexOf('重命名') !== -1 || aria.indexOf('重命名') !== -1) {
                  setTimeout(closeLeftDrawer, 100);
                }
              }
            }, true);
          })();
        })();
        """,
        // 针对 iOS 15 的系统级兼容补丁（解决 iOS 15 白屏问题）：
        // 1. crypto.randomUUID 兜底（在局域网明文 HTTP 环境下 iOS 15 WebKit 会禁用原生 crypto.randomUUID，引发脚本崩溃白屏）
        // 2. String.prototype.replaceAll 补齐
        // ⚠️ v1.0.105 更正：本段历史上曾被注释为"正则先行/后行断言 RegExp Lookbehind 容错"，
        //    但实际代码从来没有、也不可能兜住 lookbehind——它是**语法层**特性，
        //    正则在解析期就抛 SyntaxError，任何运行期 polyfill 都救不了。
        //    lookbehind 需 iOS 16.4+（Safari/WebKit 16.4）。官方 DSH 前端自身即以此为门槛，
        //    App 侧的应对是"探测到不支持就给出版本提示"，见 sampleRoot()，而不是假装已兼容。
        """
        (function () {
          if (typeof window !== 'undefined') {
            if (!window.crypto) window.crypto = {};
            if (typeof window.crypto.randomUUID !== 'function') {
              window.crypto.randomUUID = function () {
                return '10000000-1000-4000-8000-100000000000'.replace(/[018]/g, function (c) {
                  return (c ^ (crypto.getRandomValues(new Uint8Array(1))[0] & (15 >> (c / 4)))).toString(16);
                });
              };
            }
          }
          if (typeof String.prototype.replaceAll !== 'function') {
            String.prototype.replaceAll = function (search, replace) {
              if (search instanceof RegExp) {
                if (!search.global) throw new TypeError('replaceAll must be called with a global RegExp');
                return this.replace(search, replace);
              }
              return this.split(search).join(replace);
            };
          }
        })();
        """,
        // Promise.withResolvers（iOS 17+）：页面用它发布 __DSH_BOOT_READY__。
        """
        if (typeof Promise.withResolvers !== 'function') {
          Promise.withResolvers = function () {
            var resolve, reject;
            var promise = new Promise(function (res, rej) { resolve = res; reject = rej; });
            return { promise: promise, resolve: resolve, reject: reject };
          };
        }
        """,
        // Array.prototype.at（iOS 15.4+）。
        """
        if (typeof Array.prototype.at !== 'function') {
          Object.defineProperty(Array.prototype, 'at', {
            value: function (i) {
              var n = this.length, k = Number(i) || 0;
              k = k < 0 ? n + k : k;
              return (k >= 0 && k < n) ? this[k] : undefined;
            },
            writable: true, configurable: true
          });
        }
        """,
        // Object.hasOwn（iOS 15.4+）。
        """
        if (typeof Object.hasOwn !== 'function') {
          Object.defineProperty(Object, 'hasOwn', {
            value: function (o, p) { return Object.prototype.hasOwnProperty.call(o, p); },
            writable: true, configurable: true
          });
        }
        """,
        // structuredClone（iOS 15.4+）：回退到 JSON 深拷贝。
        """
        if (typeof structuredClone !== 'function') {
          globalThis.structuredClone = function (v) {
            if (v === undefined) return undefined;
            return JSON.parse(JSON.stringify(v));
          };
        }
        """,
        // Array.prototype.flat / flatMap（iOS 12+ 通常存在，保险补齐）。
        """
        if (typeof Array.prototype.flatMap !== 'function') {
          Object.defineProperty(Array.prototype, 'flatMap', {
            value: function (fn, thisArg) {
              return this.reduce(function (acc, it, i, arr) {
                var v = fn.call(thisArg, it, i, arr);
                return acc.concat(Array.isArray(v) ? v : [v]);
              }, []);
            },
            writable: true, configurable: true
          });
        }
        """,
        // Array.prototype.toSorted/toReversed/toSpliced/with、findLast/findLastIndex
        // （ES2023，iOS 16.4 才进 Safari）。真机实证 iOS 16_3：
        // 插件 bundle 里 `groups.toSorted(...)` / `rows.toSorted(...)` 直接抛
        // "toSorted is not a function" → 插件树加载失败 → #root 空 = 白屏。
        """
        (function () {
          function def(target, name, fn) {
            if (typeof target[name] === 'function') return;
            try { Object.defineProperty(target, name, { value: fn, writable: true, configurable: true }); } catch (e) {}
          }
          def(Array.prototype, 'toSorted', function (cmp) {
            var a = Array.prototype.slice.call(this); return a.sort(cmp);
          });
          def(Array.prototype, 'toReversed', function () {
            return Array.prototype.slice.call(this).reverse();
          });
          def(Array.prototype, 'toSpliced', function () {
            var a = Array.prototype.slice.call(this);
            a.splice.apply(a, Array.prototype.slice.call(arguments)); return a;
          });
          def(Array.prototype, 'with', function (i, v) {
            var a = Array.prototype.slice.call(this), k = Number(i) || 0;
            k = k < 0 ? a.length + k : k;
            if (k < 0 || k >= a.length) throw new RangeError('Invalid index');
            a[k] = v; return a;
          });
          def(Array.prototype, 'findLast', function (fn, t) {
            for (var i = this.length - 1; i >= 0; i--) if (fn.call(t, this[i], i, this)) return this[i];
          });
          def(Array.prototype, 'findLastIndex', function (fn, t) {
            for (var i = this.length - 1; i >= 0; i--) if (fn.call(t, this[i], i, this)) return i;
            return -1;
          });
          def(Set.prototype, 'union', function (o) {
            var r = new Set(this), s = o[Symbol.iterator]();
            for (var n = s.next(); !n.done; n = s.next()) r.add(n.value);
            return r;
          });
          def(Set.prototype, 'intersection', function (o) {
            var r = new Set(), s = this[Symbol.iterator]();
            for (var n = s.next(); !n.done; n = s.next()) if (o.has(n.value)) r.add(n.value);
            return r;
          });
          def(Set.prototype, 'difference', function (o) {
            var r = new Set(), s = this[Symbol.iterator]();
            for (var n = s.next(); !n.done; n = s.next()) if (!o.has(n.value)) r.add(n.value);
            return r;
          });
          if (typeof Object.groupBy !== 'function') {
            Object.groupBy = function (it, fn) {
              var r = Object.create(null), i = 0, s = it[Symbol.iterator]();
              for (var n = s.next(); !n.done; n = s.next()) {
                var k = fn(n.value, i++); (r[k] || (r[k] = [])).push(n.value);
              }
              return r;
            };
          }
          if (typeof URL.canParse !== 'function') {
            URL.canParse = function (u, b) { try { new URL(u, b); return true; } catch (e) { return false; } };
          }
        })();
        """,
        // 把 Web 内容的异常具名带到原生侧并浮到错误浮层，白屏不再是哑的。
        """
        (function () {
          window.__dshReportError = function (parts) {
            try {
              window.webkit.messageHandlers.dshErrors.postMessage(String(parts));
            } catch (e) {}
          };
          window.addEventListener('error', function (e) {
            window.__dshReportError('JS错误: ' + (e.message || e) + ' @ ' + (e.filename || '').slice(-40) + ':' + (e.lineno || 0));
          });
          window.addEventListener('unhandledrejection', function (e) {
            var r = e.reason;
            var msg = (r && r.message ? r.message : String(r));
            // 拦截不可预览文件触发的 sidebarRight tab 注册缺失报错，杜绝弹窗
            if (msg.indexOf('no registered tab type claims') !== -1) {
              e.preventDefault();
              e.stopPropagation();
              return;
            }
            window.__dshReportError('未处理Promise拒绝: ' + msg);
          });
        })();
        """,
        // 关键探针：DSH 前端唯一数据通道是 ws(s)://.../api/remote.mux。
        // 若它在 iOS 上握手失败（401/挂起），页面就永远拿不到数据 = 白屏。
        // 这里把每一次 WebSocket 的建连结果与关闭码上报原生，用于判定真因。
        // 只上报，不改变任何行为。
        """
        (function () {
          if (window.__dshWsProbe) return;
          window.__dshWsProbe = true;
          var report = function (s) {
            try { window.webkit.messageHandlers.dshErrors.postMessage('WS ' + s); } catch (e) {}
          };
          var Native = window.WebSocket;
          if (typeof Native !== 'function') return;
          function Patched(url, protocols) {
            var ws = protocols === undefined ? new Native(url) : new Native(url, protocols);
            var shortUrl = String(url).replace(/^wss?:\\/\\//, '');
            report('连接中 ' + shortUrl);
            ws.addEventListener('open', function () { report('已连接 ' + shortUrl); });
            ws.addEventListener('error', function () { report('连接失败 ' + shortUrl); });
            ws.addEventListener('close', function (ev) {
              report('关闭 code=' + ev.code + ' reason=' + (ev.reason || '') + ' ' + shortUrl);
            });
            return ws;
          }
          Patched.prototype = Native.prototype;
          Patched.CONNECTING = Native.CONNECTING;
          Patched.OPEN = Native.OPEN;
          Patched.CLOSING = Native.CLOSING;
          Patched.CLOSED = Native.CLOSED;
          window.WebSocket = Patched;
        })();
        """,
        // 移动端工作台文件传输、原生分享与下载桥接：
        // 1. 拦截 `<a download="...">` 与 Blob/DataURL 点击，将二进制文件转送给原生保存/分享；
        // 2. 在交付物卡片（.JZoinq_file / [data-presented-files-row]）、文档预览栏（.YdIzba_header）、
        //    会话文件树（[data-files-entry="file"]）与正文文件链接旁，一键注入「分享」按钮；
        // 3. 点击「分享」按钮直接调起 iOS 本地原生 UIActivityViewController（存储到“文件”、隔空投送 AirDrop、微信分享等）；
        // 4. 支持直接请求服务端 /api/file?path=... 获取工作区任意文件的无损原始二进制数据。
        """
        (function () {
          if (window.__dshDownloadBridgeInjected) return;
          window.__dshDownloadBridgeInjected = true;

          function sendFileToNative(name, mime, base64) {
            try {
              window.webkit.messageHandlers.dshFileTransfer.postMessage({
                name: name || 'file.dat',
                mime: mime || 'application/octet-stream',
                base64: base64
              });
            } catch (err) {
              console.warn('[DSHios] File transfer bridge error:', err);
            }
          }

          // 核心工具：通过绝对路径直接从 DSH 服务端 /api/file 拉取原文件并转送原生分享
          function shareFileByPath(filePath, fileName) {
            if (!filePath) return;
            var name = fileName || filePath.split(/[\\\\/]/).pop() || 'file_' + Date.now();
            var apiUrl = new URL('api/file?path=' + encodeURIComponent(filePath), window.location.href).href;

            fetch(apiUrl).then(function(res) {
              if (!res.ok) throw new Error('HTTP ' + res.status);
              var mime = res.headers.get('content-type') || 'application/octet-stream';
              return res.blob().then(function(blob) {
                var reader = new FileReader();
                reader.onloadend = function() {
                  var b64 = (reader.result || '').split(',')[1] || '';
                  sendFileToNative(name, mime, b64);
                };
                reader.readAsDataURL(blob);
              });
            }).catch(function(err) {
              console.warn('[DSHios] Failed to fetch via /api/file:', err);
              // 如果是通过 dsh-resource:// 或相对路径，尝试反解真实路径重试
              if (filePath.startsWith('dsh-resource://file/')) {
                var prefix = 'dsh-resource://file/session/';
                var idx = filePath.indexOf(prefix);
                if (idx !== -1) {
                  var rest = filePath.substring(idx + prefix.length);
                  var slashIdx = rest.indexOf('/');
                  if (slashIdx !== -1) {
                    var encodedPath = rest.substring(slashIdx + 1);
                    var decoded = '';
                    try { decoded = decodeURIComponent(encodedPath); } catch(e) { decoded = encodedPath; }
                    if (decoded && decoded !== filePath) {
                      shareFileByPath(decoded, name);
                      return;
                    }
                  }
                }
              }
              // 严禁将界面上的「该格式文件暂时无法预览」等说明文字作为回退内容发送！
            });
          }

          // 拦截标准链接点击（包含 download 属性，或 blob: / data: 协议的下载）
          document.addEventListener('click', function (e) {
            var target = e.target && e.target.closest ? e.target.closest('a') : null;
            if (!target) return;
            var href = target.getAttribute('href') || '';
            var hasDownload = target.hasAttribute('download');
            var downloadName = target.getAttribute('download') || '';

            if (hasDownload || href.startsWith('blob:') || href.startsWith('data:')) {
              if (href.startsWith('data:')) {
                e.preventDefault();
                e.stopPropagation();
                var parts = href.split(',');
                var mime = (parts[0].match(/:(.*?);/) || [])[1] || 'application/octet-stream';
                var b64 = parts[1] || '';
                var fname = downloadName || 'download_' + Date.now();
                sendFileToNative(fname, mime, b64);
              } else if (href.startsWith('blob:')) {
                e.preventDefault();
                e.stopPropagation();
                fetch(href).then(function(res) {
                  var mime = res.headers.get('content-type') || 'application/octet-stream';
                  return res.blob().then(function(b) {
                    var reader = new FileReader();
                    reader.onloadend = function() {
                      var b64 = (reader.result || '').split(',')[1] || '';
                      var fname = downloadName || 'file_' + Date.now();
                      sendFileToNative(fname, mime, b64);
                    };
                    reader.readAsDataURL(b);
                  });
                }).catch(function(err) {
                  console.error('[DSHios] blob download error:', err);
                });
              }
            }
          }, true);

          // 动态注入 1：为每一张交付物卡片（.JZoinq_file / PresentedFileCard）注入原生「分享」按钮
          function enrichDeliverableCards() {
            var cards = document.querySelectorAll('.JZoinq_file');
            cards.forEach(function(card) {
              if (card.querySelector('.dsh-mobile-share-btn')) return;

              // 尝试从卡片中提取文件绝对路径与文件名
              var previewBtn = card.querySelector('button.JZoinq_cardPreview');
              var nameEl = card.querySelector('.JZoinq_fileName');
              var fileName = nameEl ? (nameEl.innerText || '').trim() : '';
              var filePath = previewBtn ? (previewBtn.getAttribute('title') || '') : '';
              if (!filePath && fileName) filePath = fileName;

              var shareBtn = document.createElement('button');
              shareBtn.type = 'button';
              shareBtn.className = 'dsh-mobile-share-btn';
              shareBtn.setAttribute('title', '分享 / 保存到手机');
              shareBtn.style.cssText = 'height:26px;padding:0 10px;font-size:12px;display:inline-flex;align-items:center;gap:4px;border-radius:13px;border:none;background:#007aff;color:#ffffff;font-weight:600;cursor:pointer;margin-left:auto;flex-shrink:0;z-index:10;position:relative;box-shadow:0 2px 6px rgba(0,122,255,0.35);';
              shareBtn.innerHTML = '<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"></path><polyline points="16 6 12 2 8 6"></polyline><line x1="12" y1="2" x2="12" y2="15"></line></svg><span>保存</span>';

              shareBtn.addEventListener('click', function(ev) {
                ev.preventDefault();
                ev.stopPropagation();
                // 优先取卡片上关联的绝对路径
                var currentPath = previewBtn ? (previewBtn.getAttribute('title') || '') : filePath;
                shareFileByPath(currentPath, fileName);
              });

              // 拦截整张卡片点击：如果文件是二进制/非文本（如 ipa, tipa, zip, exe, dmg, tar, gz 等），点击整张卡片直接触发保存/下载，
              // 彻底阻断 sidebarRight 侧栏打不开非文本文件的报错模态框！
              if (previewBtn) {
                previewBtn.addEventListener('click', function(e) {
                  var currentPath = previewBtn.getAttribute('title') || filePath || fileName;
                  var lower = (currentPath || '').toLowerCase();
                  var binExts = ['.ipa', '.tipa', '.zip', '.rar', '.7z', '.tar', '.gz', '.exe', '.dmg', '.apk', '.bin', '.iso', '.pkg', '.deb', '.pdf', '.mp4', '.mov', '.mp3'];
                  var isBinary = binExts.some(function(ext) { return lower.endsWith(ext); });
                  if (isBinary) {
                    e.preventDefault();
                    e.stopImmediatePropagation();
                    shareFileByPath(currentPath, fileName);
                  }
                }, true); // 捕获阶段拦截
              }

              // 将按钮添加到卡片头部或尾部操作区
              var fileBody = card.querySelector('.JZoinq_fileBody');
              if (fileBody) {
                fileBody.appendChild(shareBtn);
              } else {
                card.appendChild(shareBtn);
              }
            });
          }

          // 🔴 build 84：解析当前预览文件的完整路径（三类来源，供「打开」改道分享与保存按钮共用）
          function resolveCurrentPreviewPath() {
            var pathEl = document.querySelector('[data-textpreview-path], [class*="previewPath"]');
            var p = pathEl ? (pathEl.getAttribute('title') || pathEl.textContent || '') : '';
            if (p && /[\\\\/]/.test(p)) { return p.trim(); }
            var titleTab = document.querySelector('[data-dockkit-strip] [aria-selected="true"], [data-dockkit-strip] [class*="active"]');
            p = titleTab ? (titleTab.getAttribute('title') || titleTab.textContent || '') : '';
            if (p && /[\\\\/]/.test(p)) { return p.trim(); }
            var els = document.querySelectorAll('div, span');
            for (var i = 0; i < els.length && i < 3000; i++) {
              if (els[i].children.length !== 0) { continue; }
              var t = (els[i].textContent || '').trim();
              if (t.length > 5 && t.length < 300 && /^[A-Za-z]:[\\\\/]/.test(t)) { return t; }
            }
            return '';
          }
          // 动态注入 2：在不可预览文件页面（如 tipa/zip/exe/ipa）注入醒目的【📥 保存 / 分享到手机】按钮
          function enrichPreviewHeader() {
            var emptyContainer = document.querySelector('[data-textpreview-unsupported], [class*="unsupportedPreview"], [class*="unpreviewable"]');
            // 🔴 build 84：DSH 换版后上述类名/属性常失效（哈希类），
            //    补「该格式文件暂时无法预览」文本锚兜底（官方文案比类名稳定）。
            if (!emptyContainer) {
              var els2 = document.querySelectorAll('div, span');
              for (var j = 0; j < els2.length && j < 3000; j++) {
                if (els2[j].children.length !== 0) { continue; }
                var t2 = (els2[j].textContent || '').trim();
                if (t2 === '该格式文件暂时无法预览') {
                  emptyContainer = els2[j].parentElement || els2[j];
                  break;
                }
              }
            }
            if (emptyContainer && !emptyContainer.querySelector('.dsh-mobile-save-file-btn')) {
              var fullPath = resolveCurrentPreviewPath();
              var btn = document.createElement('button');
              btn.className = 'dsh-mobile-save-file-btn';
              btn.type = 'button';
              btn.innerHTML = '📥 保存 / 分享到手机';
              btn.style.cssText = 'display:inline-flex!important;align-items:center!important;justify-content:center!important;gap:6px!important;height:38px!important;padding:0 20px!important;border-radius:19px!important;background:#007aff!important;color:#fff!important;font-size:15px!important;font-weight:600!important;border:none!important;box-shadow:0 4px 12px rgba(0,122,255,0.35)!important;cursor:pointer!important;margin:16px auto!important;';
              btn.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation();
                if (fullPath) {
                  var cleanName = fullPath.split(/[\\\\/]/).pop() || fullPath;
                  shareFileByPath(fullPath, cleanName);
                }
              });
              emptyContainer.appendChild(btn);
            }
          }

          // 动态注入 3：向右侧边栏文件树的列表项追加轻量的分享图标
          function enrichFilesTree() {
            var fileRows = document.querySelectorAll('li[data-files-entry="file"]');
            fileRows.forEach(function(row) {
              if (row.querySelector('.dsh-mobile-tree-share')) return;
              var btn = document.createElement('button');
              btn.type = 'button';
              btn.className = 'dsh-mobile-tree-share';
              btn.setAttribute('title', '分享该文件');
              btn.style.cssText = 'width:24px;height:24px;border:none;background:transparent;color:var(--dsw-alias-label-tertiary, #888);display:inline-flex;align-items:center;justify-content:center;cursor:pointer;margin-left:auto;flex-shrink:0;';
              btn.innerHTML = '<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"></path><polyline points="16 6 12 2 8 6"></polyline><line x1="12" y1="2" x2="12" y2="15"></line></svg>';

              btn.addEventListener('click', function(ev) {
                ev.preventDefault();
                ev.stopPropagation();
                var labelEl = row.querySelector('[data-files-name]') || row.querySelector('span') || row;
                var fileName = labelEl ? (labelEl.innerText || '').trim() : '';
                var pathAttr = row.getAttribute('data-files-path') || row.getAttribute('title') || fileName;
                shareFileByPath(pathAttr, fileName);
              });

              var container = row.querySelector('button') || row;
              container.appendChild(btn);
            });
          }

          // 核心修复（问题 1）：在事件捕获阶段拦截点击二进制交付物卡片，直接调起手机分享/保存，杜绝 sidebarRight 报错弹窗
          document.addEventListener('click', function(e) {
            var card = e.target && e.target.closest ? e.target.closest('.JZoinq_file, [data-presented-file]') : null;
            if (!card) return;
            if (e.target.closest('.dsh-mobile-share-btn')) return;

            var previewBtn = card.querySelector('button.JZoinq_cardPreview');
            var nameEl = card.querySelector('.JZoinq_fileName');
            var fileName = nameEl ? (nameEl.innerText || '').trim() : '';
            var filePath = previewBtn ? (previewBtn.getAttribute('title') || '') : '';
            if (!filePath && fileName) filePath = fileName;

            var ext = (filePath.split('.').pop() || '').toLowerCase();
            var binaryExts = ['tipa', 'ipa', 'zip', 'exe', 'tar', 'gz', 'apk', 'dmg', 'bin', '7z', 'rar', 'iso'];
            if (binaryExts.indexOf(ext) !== -1 || ext === 'tipa' || ext === 'ipa') {
              e.preventDefault();
              e.stopPropagation();
              e.stopImmediatePropagation();
              var cleanName = fileName || filePath.split(/[\\\\/]/).pop() || filePath;
              shareFileByPath(filePath, cleanName);
            }
          }, true);

          (window.__dshPoll || setInterval)(function() {
            enrichDeliverableCards();
            enrichPreviewHeader();
            enrichFilesTree();
          }, 800, true);

          // 拦截试图在宿主电脑上打开外部程序/链接的操作（如在电脑端打开、WPS、浏览器、终端等），弹窗提醒用户在手机端禁止此操作
          (function interceptExternalDesktopLaunches() {
            function showMobileRestrictedAlert(toolName) {
              var name = toolName ? '【' + toolName + '】' : '';
              var msg = '手机端禁止打开电脑端外链或程序 ' + name + '，请在电脑端操作！';
              if (window.__dshToast) {
                window.__dshToast(msg);
              }
              alert(msg);
            }

            // 1. 拦截前端发起的 /open-in-app/open 请求（公网大模型网页不拦截，保护原生 fetch 避免触发 WAF 安全盾）
            var h = (location.hostname || '').toLowerCase();
            var isPublic = (h.indexOf('aliyun.com') !== -1 || h.indexOf('baidu.com') !== -1 || h.indexOf('doubao.com') !== -1 || h.indexOf('moonshot.cn') !== -1 || h.indexOf('tencent.com') !== -1 || h.indexOf('openai.com') !== -1);
            var origFetch = window.fetch;
            if (origFetch && !isPublic) {
              window.fetch = function(input, init) {
                var url = typeof input === 'string' ? input : (input && input.url ? input.url : '');
                if (url && (url.includes('/open-in-app/open') || url.includes('/open-in-terminal'))) {
                  showMobileRestrictedAlert('电脑外部程序');
                  return Promise.reject(new Error('Mobile access restricted'));
                }
                return origFetch.apply(this, arguments);
              };
            }

            // 2. 监听点击事件，拦截电脑端打开、新建终端、浏览网页等外链/外发按钮
            document.addEventListener('click', function(e) {
              var target = e.target;
              if (!target) return;

              // 检查是否是“在电脑端打开”分列按钮（.PPCmka_split、.PPCmka_main、.PPCmka_chevron）
              var pcSplitBtn = target.closest('.PPCmka_split, .PPCmka_main, .PPCmka_chevron, [data-open-target]');
              if (pcSplitBtn) {
                // 如果这是手机端的“保存/分享”自定义按钮，则允许正常执行
                if (target.closest('.dsh-mobile-save-file-btn') || target.closest('.dsh-mobile-share-btn') || target.closest('.dsh-mobile-download-btn')) {
                  return;
                }
                // 🔴 build 84：文件预览页的「打开」按钮改道原生分享/保存，不再弹「禁止打开」拦截
                //   （老总 2026-10-22 12:11 报障：文件 tab 打开 tipa 只弹拦截，问题反复出现；现在直接调起系统分享面板）
                var previewPath = resolveCurrentPreviewPath();
                if (previewPath) {
                  e.preventDefault();
                  e.stopImmediatePropagation();
                  shareFileByPath(previewPath, previewPath.split(/[\\\\/]/).pop() || previewPath);
                  return;
                }
                e.preventDefault();
                e.stopImmediatePropagation();
                showMobileRestrictedAlert('电脑外部应用');
                return;
              }

              // 检查新建终端、系统浏览器等按钮
              var btn = target.closest('button, a');
              if (btn) {
                var text = (btn.innerText || btn.getAttribute('aria-label') || btn.getAttribute('title') || '').trim();
                if (text === '新建终端' || text === '在系统浏览器中打开' || text.includes('在电脑端打开') || text === '浏览网页') {
                  e.preventDefault();
                  e.stopImmediatePropagation();
                  showMobileRestrictedAlert(text);
                  return;
                }
              }
            }, true);
          })();
        })();
        """,
        // v1.0.70 顶栏对齐与状态栏安全区修复（基于 2026-10-11 实测 DOM，追加在数组末尾以最高优先级生效）：
        // 1. 顶栏 padding-top 让出 iOS 状态栏/灵动岛，顶栏永远在状态栏以下；
        // 2. 左侧抽屉开关绝对定位钉在顶栏左上角 28x28，标题行全员 28px 同一水平线；
        // 3. 标题起点与左侧按钮之间保留 18px 间距，绝不重叠；右侧角落恢复 margin-left:auto 靠最右；
        // 4. 免费网页对话等第三方页面由原生侧顶部约束避让（见 updateTopSafeAreaFor）。
        """
        (function () {
          var css = [
            '/* ===== v1.0.73 顶栏修复：flex 自然排布（替换 v1.0.70 的绝对定位方案） ===== */',
            '/* v1.0.70 把左侧按钮 position:absolute 钉死坐标，只按「会话页」量测过；',
            '   首页/新会话页 DOM 结构不同，被钉到屏幕边缘外 → 顶栏消失、左右各卡半个按钮。',
            '   现在全部回到文档流，用 flex 对齐，两种页面共用同一套规则。 */',
            '',
            'html body [data-phase] header,',
            'html body .ank0OG_header {',
            '  position: sticky !important;',
            '  top: 0 !important;',
            '  z-index: 1020 !important;',
            '  display: flex !important;',
            '  flex-direction: column !important;',
            '  /* v1.0.104：顶栏纵向位置绝不再用固定像素猜。DSH 自带移动端样式表里',
            '     [data-mobile-nav=\"frame\"]{padding-top:env(safe-area-inset-top)} 之类的规则',
            '     权重比注入样式高，且真机 env() 有值、本地为 0，猜像素必然出错。',
            '     这里只保留结构，纵向位置统一交给运行时几何校正 __dshLayoutFix 实测修正。 */',
            '  padding: 2px 8px 0 8px !important;',
            '  min-height: 0 !important;',
            '  flex: none !important;',
            '  box-sizing: border-box !important;',
            '  max-width: 100vw !important;',
            '  overflow: visible !important;',
            '  background: transparent !important;',
            '}',
            '',
            '/* v1.0.104：顶部 36px 首行内部住着左右两个抽屉开关，绝对不能整块 display:none，',
            '   也不能给 pointer-events:none（会连带把开关点不动）。纵向压缩改由',
            '   __dshLayoutFix 用「标题行负 margin 上提」实现，这里只保证开关可点、无多余外边距。 */',
            'header .ank0OG_headerLeading,',
            '.ank0OG_headerLeading,',
            '[data-conversation-header-leading] {',
            '  pointer-events: auto !important;',
            '  margin: 0 !important;',
            '}',
            '',
            '/* 确保 overlayLayer 挂载层本身透明，杜绝首页与主界面全局发灰变暗 */',
            '.CZPbNW_overlayLayer,',
            '[class*=\"overlayLayer\"] {',
            '  background: transparent !important;',
            '  background-color: transparent !important;',
            '}',
            '',
            '/* 新建会话首页目录按钮（问题 4 彻底修复）：精准位于状态栏下方安全区（54px + 8px = 62px，v1.0.109 起再上移 --dsh-topshift），饱满居中不被截断 */',
            '[data-mobile-nav=\"fab\"] {',
            '  display: inline-flex !important;',
            '  visibility: visible !important;',
            '  opacity: 1 !important;',
            '  position: fixed !important;',
            '  top: calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 8px - var(--dsh-topshift, 0px)) !important;',
            '  left: 14px !important;',
            '  width: 38px !important;',
            '  height: 38px !important;',
            '  padding: 0 !important;',
            '  border: none !important;',
            '  border-radius: 8px !important;',
            '  background: var(--dsw-alias-interactive-bg-hover, rgba(125, 125, 125, 0.16)) !important;',
            '  color: var(--dsw-alias-label-primary, currentColor) !important;',
            '  box-shadow: none !important;',
            '  z-index: 99 !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '}',
            '',
            '/* 会话页时隐藏 fallback 浮动按钮，把空间交给顶栏内置侧栏按钮 */',
            '[data-phase=\"active\"] [data-mobile-nav=\"fab\"] {',
            '  display: none !important;',
            '}',
            '',
            '/* 侧栏收起时彻底隐藏抽屉内部残留的切换按钮，杜绝屏幕左边缘天上露出半个多余小按钮 */',
            '[data-sidebar-collapsed] [class*=\"WYye1W_toggle\"],',
            '[data-sidebar-collapsed] button[aria-label=\"打开侧边栏\"] {',
            '  display: none !important;',
            '  visibility: hidden !important;',
            '}',
            '',
            '[data-phase] header [class*=\"titleRow\"],',
            '.ank0OG_titleRow {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  height: auto !important;',
            '  min-height: 32px !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  width: 100% !important;',
            '  max-width: 100% !important;',
            '  box-sizing: border-box !important;',
            '  gap: 6px !important;',
            '  overflow: hidden !important;',
            '}',
            '',
            '/* 左侧抽屉开关回到文档流：不再绝对定位，与标题同一行自然排列 */',
            'header button[aria-label=\"打开目录\"],',
            'header button[aria-label=\"收起目录\"],',
            'header button[aria-label=\"打开侧边栏\"],',
            'header button[aria-label=\"收起侧边栏\"],',
            '[data-mobile-nav=\"toggle\"] {',
            '  /* v1.0.83：页面在具体会话里把这颗按钮收成 28px，新建会话页是 38px，两个页面大小不一致。',
            '     统一成页面自带的 38px。 */',
            '  width: 38px !important;',
            '  height: 38px !important;',
            '  min-width: 38px !important;',
            '  min-height: 38px !important;',
            '  position: static !important;',
            '  transform: none !important;',
            '  top: auto !important;',
            '  left: auto !important;',
            '  right: auto !important;',
            '  margin: 0 !important;',
            '  padding: 0 !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  flex: none !important;',
            '  order: -1 !important;',
            '  margin-left: 0 !important;',
            '  z-index: auto !important;',
            '}',
            '/* 🔴 R36（老总 2026-10-24 方案拍板）：主顶栏左侧目录按钮整排隐藏，开合全改屏幕手势',
            '   （左缘右滑开、左滑关/返回）。真机实证：侧栏内容被 DSH 写偏的 --dsh-statusbar 压低后，',
            '   主顶栏目录按钮（头部透明）正好压在打开后的侧栏子菜单上，历史靠「下移子菜单避让」',
            '   很别扭 —— 按钮一藏，重叠不存在。只藏按钮本身：headerLeading 36px 首行容器绝不整块',
            '   display:none（v1.0.104 铁律）；目录抽屉内部自带的收起开关保留作兜底；',
            '   display:none 的按钮 programmatic .click() 仍可触发，手势通道零障碍。',
            '   ⚠️ A/B 实证（_diag 逐属性对拍，2026-10-24）：visibility:hidden 与 pointer-events:none',
            '   都会弄哑 DSH 开关的程序化 click（React 合成事件过滤这两类目标），display 真机又',
            '   赢不过 DSH 侧 (0,3,1) 的高特异性规则 —— 唯一全胜组合是「盒子压 0 + overflow:hidden',
            '   + opacity:0」：视觉上彻底消失、无命中热区、click 通道毫发无损。切勿加回 visibility',
            '   或 pointer-events，手势开目录会当场失灵（0-size 方案 C 组实测 ✅）。 */',
            'html body header button[aria-label=\"打开目录\"],',
            'html body header button[aria-label=\"收起目录\"],',
            'html body header button[aria-label=\"打开侧边栏\"],',
            'html body header button[aria-label=\"收起侧边栏\"],',
            'html body header button[aria-label=\"打开右侧边栏\"],',
            'html body header button[aria-label=\"收起右侧边栏\"],',
            'html body [data-mobile-nav=\"toggle\"],',
            'html body [data-mobile-nav=\"fab\"] {',
            '  width: 0 !important;',
            '  height: 0 !important;',
            '  min-width: 0 !important;',
            '  min-height: 0 !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  border: none !important;',
            '  overflow: hidden !important;',
            '  opacity: 0 !important;',
            '}',
            '/* v1.0.85：侧栏收起后残留的开关按钮滑到屏幕左边外，还露一截。滑出屏幕的隐藏。 */',
            '',
            'html body [data-phase] header [class*=\"titleCluster\"],',
            'html body .ank0OG_titleCluster {',
            '  /* v1.0.75：原来 flex:1 把标题簇拉成 326px，标题只占左边 57px，右边空两百多像素。',
            '     按内容收缩后，margin-left:auto 把空位吃到左边，',
            '     标题、目录、智能体按钮整组靠右，贴近右侧边栏按钮。 */',
            '  flex: 0 1 auto !important;',
            '  width: auto !important;',
            '  margin-left: auto !important;',
            '  min-width: 0 !important;',
            '  height: auto !important;',
            '  min-height: 32px !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  overflow: hidden !important;',
            '  gap: 6px !important;',
            '  margin: 0 !important;',
            '  padding: 0 !important;',
            '}',
            '',
            '[data-phase] header [class*=\"headerUtilities\"],',
            '.ank0OG_headerUtilities {',
            '  min-height: 32px !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  flex: none !important;',
            '  margin-left: 0 !important;',
            '}',
            '[data-phase] header [class*=\"headerCorner\"],',
            '.ank0OG_headerCorner {',
            '  min-height: 32px !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 4px !important;',
            '  flex: none !important;',
            '  margin-left: auto !important;',
            '}',
            '/* 新建会话首页无需打开右侧边栏，隐藏右上角无用占位按钮 */',
            'header.ank0OG_headerBlank [class*=\"headerCorner\"],',
            'header.ank0OG_headerBlank .ank0OG_headerCorner {',
            '  display: none !important;',
            '}',
            '',
            '/* v1.0.83：打开目录被挪进标题行后也命中了这条，被压成 32px，',
            '   和页面自带的 38px 按钮叠在一起。把它排除，保留原始尺寸。',
            '   🔴 R32（v1.0.131(101)）：排除名单补上「后台任务」胶囊 —— 该规则特异性极高，',
            '   一直压过下方胶囊自己的 width:auto !important，真机上胶囊被硬钳成 32×32，',
            '   「1 个后台任务运行中」文字 span 从按钮右侧裸溢出，直接糊在子智能体徽标/',
            '   智能体团队按钮上（老总 2026-10-24 截图实锤）。不做此排除，下方所有',
            '   胶囊宽度约束全部无效。 */',
            '[data-phase] header [class*=\"titleRow\"] button:not([aria-label=\"打开目录\"]):not([aria-label=\"收起目录\"]):not([aria-label=\"打开侧边栏\"]):not([aria-label=\"收起侧边栏\"]):not([aria-label*=\"智能体团队\"]):not([aria-label*=\"后台任务\"]),',
            '[data-phase] header [class*=\"titleRow\"] [role=\"button\"]:not([aria-label=\"打开目录\"]):not([aria-label=\"收起目录\"]):not([aria-label=\"打开侧边栏\"]):not([aria-label=\"收起侧边栏\"]):not([aria-label*=\"智能体团队\"]):not([aria-label*=\"后台任务\"]),',
            'button[aria-label=\"更多操作\"],',
            'button[aria-label=\"打开右侧边栏\"],',
            'button[aria-label=\"收起右侧边栏\"],',
            'button[aria-label=\"文件浏览\"],',
            '.ank0OG_headerActions button:not([aria-label=\"打开目录\"]):not([aria-label=\"收起目录\"]):not([aria-label=\"打开侧边栏\"]):not([aria-label=\"收起侧边栏\"]):not([aria-label*=\"智能体团队\"]),',
            '.ank0OG_headerCorner button {',
            '  width: 32px !important;',
            '  height: 32px !important;',
            '  min-height: 32px !important;',
            '  min-width: 32px !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  justify-content: center !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  flex: none !important;',
            '}',
            '',
            '/* 彻底消灭与右侧抽屉开关重叠的文件夹图标（包括文件浏览、工作区文件） */',
            'button[aria-label=\"文件浏览\"],',
            'button[title=\"文件浏览\"],',
            'button[aria-label=\"工作区文件\"],',
            'button[aria-label*=\"文件树\"],',
            'button[aria-label*=\"浏览文件\"],',
            '[data-mobile-nav=\"files\"],',
            '.ank0OG_headerCorner button:has(svg path[d*=\"M20 20a2\"]),',
            '.ank0OG_headerCorner button:has(svg path[d*=\"M4 4h16\"]),',
            '.ank0OG_headerCorner button:has(svg [d*=\"M3 7v10\"]),',
            '.ank0OG_headerCorner > button:not([data-sidebar-right-expand]):not([aria-label=\"打开右侧边栏\"]):not([aria-label=\"收起右侧边栏\"]) {',
            '  display: none !important;',
            '  visibility: hidden !important;',
            '  width: 0 !important;',
            '  height: 0 !important;',
            '  padding: 0 !important;',
            '  margin: 0 !important;',
            '  pointer-events: none !important;',
            '}',
            '',
            '/* 智能体团队：左侧留足间距，杜绝最左侧数字被手机屏幕边缘切断，单行水平并排（老总铁律） */',
            'button[aria-label=\"智能体团队\"],',
            'button[aria-label*=\"智能体团队\"] {',
            '  margin-left: 6px !important;',
            '  width: auto !important;',
            '  min-width: max-content !important;',
            '  max-width: none !important;',
            '  white-space: nowrap !important;',
            '  flex: 0 0 auto !important;',
            '  display: inline-flex !important;',
            '  flex-direction: row !important;',
            '  align-items: center !important;',
            '  gap: 5px !important;',
            '  height: 28px !important;',
            '  padding: 0 10px !important;',
            '  position: static !important;',
            '  border-radius: 14px !important;',
            '  word-break: keep-all !important;',
            '}',
            'button[aria-label=\"智能体团队\"] *,',
            'button[aria-label*=\"智能体团队\"] * {',
            '  white-space: nowrap !important;',
            '  overflow: visible !important;',
            '  word-break: keep-all !important;',
            '}',
            '',
            '/* 后台任务胶囊指示器（🔴 R32 v1.0.131(101) 收紧）：',
            '   ① 宽度自适应（数字「1」永远完整显示，绝不截成省略号）；',
            '   ② 但必须硬钳 40vw 上限 + 按钮级单行省略 —— 这是 JS 死亡时的最后防线：',
            '      旧版只设 nowrap 不设 overflow，wrapper 一旦被冻结在旧宽度，长文本',
            '      「1 个后台任务运行中」会从按钮右侧裸溢出，直接糊在智能体团队按钮上；',
            '   ③ 子 span 同步钳制省略，保证截断发生在文字层而非整按钮裁切。 */',
            'button[aria-label*=\"后台任务\"],',
            '[data-job-indicator] button {',
            '  width: auto !important;',
            '  min-width: 28px !important;',
            '  max-width: 40vw !important;',
            '  padding: 0 6px !important;',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  flex: 0 0 auto !important;',
            '}',
            'button[aria-label*=\"后台任务\"] > span,',
            '[data-job-indicator] button > span {',
            '  min-width: 0 !important;',
            '  max-width: 100% !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '  flex: 0 1 auto !important;',
            '}',
            '',
            '[data-phase] header [class*=\"crumbs\"],',
            '.ank0OG_crumbs {',
            '  flex: 0 1 auto !important;',
            '  min-width: 0 !important;',
            '  max-width: 24vw !important;',
            '  min-height: 32px !important;',
            '  height: auto !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '',
            '[data-phase] header [class*=\"tabs\"],',
            '.ank0OG_tabs {',
            '  margin-top: 4px !important;',
            '  margin-bottom: 6px !important;',
            '  flex: none !important;',
            '  max-width: 100% !important;',
            '}',
            '',
            '/* 侧栏抽屉三段式布局（老总铁律）：',
            '   1. 顶部顶栏（图片 + deepseek HARNESS 字样 + 新会话 + 插件列表）固定内容；',
            '   2. 底部（余额/今日/柱状图/导出日志 + 齿轮【设置】按钮）固定吸底；',
            '   3. 中间会话列表内容区（regionArea）根据滑块纵向滚动！ */',
            '[class*=\"sidebarCol\"],',
            '.CZPbNW_sidebarCol {',
            '  /* 🔴 v1.0.110：老总「左侧侧边栏打开页面太宽了，缩到现在宽度的70%」。',
            '     真机实测自然宽 360.3pt（占屏 83.8%）× 0.70 = 252pt。',
            '     ⚠️ 这条规则实测**打不过 DSH 原生规则**（沙箱自然宽 374.5pt、DSH max-width 92%，',
            '     命中规则的只有我们这一条却完全不见效）—— 真正生效的是 shim_11 里 applyDrawerWidth()',
            '     写的**内联 !important**。这里同步成同一个值，只为「万一某机型上样式表能赢」时',
            '     不至于又变回 280px / 被 min-width 撑开。 */',
            '  width: 252px !important;',
            '  max-width: 252px !important;',
            '  min-width: 0 !important;',
            '  /* R35/R49：同右侧面板，改读原生专属变量，且不扣减 topshift，留出充裕状态栏避让。 */',
            '  padding-top: calc(var(--dsh-sb-native, var(--dsh-statusbar, 54px)) + 6px + 14px) !important;',
            '  padding-bottom: max(16px, env(safe-area-inset-bottom)) !important;',
            '  height: 100vh !important;',
            '  height: 100dvh !important;',
            '  max-height: 100vh !important;',
            '  max-height: 100dvh !important;',
            '  box-sizing: border-box !important;',
            '  overflow: hidden !important;',
            '  background: var(--dsw-alias-bg-base, #ffffff) !important;',
            '  z-index: 1200 !important;',
            '}',
            '/* 🔴 v1.0.123：抽屉被强制压到 252px 后，DSH 内部内容仍按原始 280px 排布 ——',
            '   实测 90 个元素右边界超出抽屉（bJOniG_root 280 / regionArea 272 / 会话行 256 /',
            '   账号行 270），结果就是：会话标题顶出抽屉右缘被硬切、右侧时间「1分钟」只剩一半、',
            '   齿轮按钮 right=266 被裁掉右半边、底栏右侧漏出主页面输入框。',
            '   三条通用规则把内容真正收进抽屉（一律 [class*=\"xxx\"]，不写任何哈希类名）：',
            '   ① 抽屉内一切元素 max-width 不超过抽屉；② flex 容器允许收缩（min-width:0），',
            '      否则子项按内容撑宽；③ 单行文字一律省略号，绝不顶出抽屉。 */',
            '[class*=\"sidebarCol\"] * {',
            '  max-width: 100% !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*=\"sidebarCol\"] [class*=\"root\"],',
            '[class*=\"sidebarCol\"] [class*=\"Area\"],',
            '[class*=\"sidebarCol\"] [class*=\"List\"],',
            '[class*=\"sidebarCol\"] [class*=\"list\"],',
            '[class*=\"sidebarCol\"] [class*=\"Section\"],',
            '[class*=\"sidebarCol\"] [class*=\"Row\"],',
            '[class*=\"sidebarCol\"] [class*=\"row\"],',
            '[class*=\"sidebarCol\"] [class*=\"Body\"] {',
            '  min-width: 0 !important;',
            '}',
            '/* 🔴 v1.0.132（老总 2026-11-29 真机截图「左侧侧边栏两层背景宽度不一致高度不一致」）：',
            '   官方抽屉是「容器（sidebarCol，白底）+ 内容根（*root*，自带圆角/阴影/半透明白纱',
            '   rgba(252,253,254,0.7) z10050、高度按内容自适应）」两层白面。注入层把容器改到',
            '   252px + padding-top 79px + 100dvh 后，内容根仍按官方自适应高走 → 两层白面宽度/',
            '   高度双双脱钩，边缘错位露出（真机实测：内容根 79..872pt 带阴影，容器白底全高，',
            '   零注入官方页在 WebKit 430x932 单层对齐无此问题）。',
            '   修法 = 内容根强制填满容器内容区（宽 100% + min-height 100% + 不透明白 + 去阴影',
            '   圆角），白面收敛为容器唯一一层，几何脱钩在结构上不可能再发生。 */',
            '[class*=\"sidebarCol\"] [class*=\"root\"] {',
            '  width: 100% !important;',
            '  max-width: 100% !important;',
            '  min-height: 100% !important;',
            '  background: var(--dsw-alias-bg-base, #ffffff) !important;',
            '  box-shadow: none !important;',
            '  border-radius: 0 !important;',
            '}',
            '[class*=\"sidebarCol\"] [class*=\"sessionRow\"],',
            '[class*=\"sidebarCol\"] [class*=\"projectRow\"],',
            '[class*=\"sidebarCol\"] [class*=\"rowText\"],',
            '[class*=\"sidebarCol\"] [class*=\"label\"],',
            '[class*=\"sidebarCol\"] [class*=\"Label\"],',
            '[class*=\"sidebarCol\"] [class*=\"title\"],',
            '[class*=\"sidebarCol\"] [class*=\"ooter\"] {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '[class*=\"sidebarCol\"] [class*=\"sessionRow\"] *,',
            '[class*=\"sidebarCol\"] [class*=\"projectRow\"] * {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '[class*=\"sidebarCol\"] .cm-footer-stack,',
            '[class*=\"sidebarCol\"] .cm-peak-progress,',
            '[class*=\"sidebarCol\"] .cm-foot {',
            '  width: 100% !important;',
            '  max-width: 100% !important;',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '}',
            '[class*=\"sidebarCol\"] .cm-peak-rail-label {',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            '@media (prefers-color-scheme: dark) {',
            '  [class*=\"sidebarCol\"],',
            '  .CZPbNW_sidebarCol,',
            '  [class*=\"WYye1W_root\"],',
            '  .WYye1W_root {',
            '    background: #18181b !important;',
            '  }',
            '}',
            '[class*=\"WYye1W_root\"],',
            '.WYye1W_root {',
            '  width: 100% !important;',
            '  height: 100% !important;',
            '  max-height: 100% !important;',
            '  display: flex !important;',
            '  flex-direction: column !important;',
            '  overflow: hidden !important;',
            '  padding: 0 !important;',
            '  box-sizing: border-box !important;',
            '}',
            '[class*=\"WYye1W_logoRow\"],',
            '.WYye1W_logoRow {',
            '  flex: none !important;',
            '  margin: 0 !important;',
            '  padding: 0 10px 10px 10px !important;',
            '  position: static !important;',
            '}',
            '[class*=\"WYye1W_newSession\"],',
            '.WYye1W_newSession {',
            '  flex: none !important;',
            '  margin-bottom: 6px !important;',
            '}',
            '[class*=\"WYye1W_panelList\"],',
            '.WYye1W_panelList {',
            '  flex: none !important;',
            '}',
            '/* 中间会话列表内容区：独立纵向惯性滑动 */',
            '[class*=\"WYye1W_regionArea\"],',
            '.WYye1W_regionArea {',
            '  flex: 1 1 auto !important;',
            '  min-height: 0 !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  overscroll-behavior: contain !important;',
            '}',
            '/* 底部操作区与设置：固定吸底，绝不溢出屏幕外 */',
            '[class*=\"WYye1W_footArea\"],',
            '.WYye1W_footArea {',
            '  flex: none !important;',
            '  margin: 0 !important;',
            '  padding: 10px 10px 0 10px !important;',
            '  border-top: 1px solid var(--dsw-alias-border-l1, rgba(0,0,0,0.08)) !important;',
            '  position: static !important;',
            '  background: inherit !important;',
            '}',
            '[class*=\"WYye1W_newSession\"],',
            '[class*=\"WYye1W_panelRow\"] {',
            '  padding-left: 10px !important;',
            '  padding-right: 10px !important;',
            '  font-size: 13px !important;',
            '}',
            '/* 移动端触摸屏隐藏电脑端键盘快捷键 Ctrl+Alt+N，彻底释放“新会话”按钮文字空间 */',
            '[class*=\"WYye1W_newSessionShortcut\"] {',
            '  display: none !important;',
            '}',
            '[class*=\"WYye1W_newSessionLabelMask\"],',
            '[class*=\"WYye1W_newSessionContent\"] {',
            '  width: 100% !important;',
            '  max-width: 100% !important;',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  gap: 8px !important;',
            '}',
            '[class*=\"WYye1W_newSessionLabel\"] {',
            '  display: inline-block !important;',
            '  opacity: 1 !important;',
            '  font-size: 13px !important;',
            '  font-weight: 500 !important;',
            '}',
            '[class*=\"WYye1W_logoRow\"] {',
            '  padding: 0 8px !important;',
            '}',
            '',
            '/* 会话消息内容区 (viewArea) 底部常驻充足裕量，避免输入框遮挡 */',
            '[class*=\"viewArea\"],',
            '.ank0OG_viewArea {',
            '  padding-bottom: 160px !important;',
            '  box-sizing: border-box !important;',
            '}',
            '',
            '/* 底部 dock 统计条与操作栏：UI 页面布局不改，保持原有自然结构，随整页上移自然完整呈现 */',
            '[data-slot=\"conversation.composer.dock\"],',
            '.z4IYsq_root,',
            '[data-composer-stats=\"true\"] {',
            '  margin-bottom: 8px !important;',
            '}',
            '',
            '/* 输入框底栏容器：底栏紧随整体上移，下方保留充足舒适的两行呼吸空间 */',
            '[class*=\"ank0OG_footArea\"],',
            '[class*=\"footArea\"],',
            '.ank0OG_footArea,',
            '[data-conversation-footer],',
            '[class*=\"inputContainer\"],',
            '[class*=\"promptInputArea\"] {',
            '  padding-bottom: max(16px, env(safe-area-inset-bottom)) !important;',
            '  box-sizing: border-box !important;',
            '}',
            '',
            '/* ===== 🔴 v1.0.110 撤销「键盘弹起时隐藏统计/费用条」这条老规则 =====',
            '   老总 2026-10-16：「键盘弹出会话框，下面的插件显示用量/token/上下文的插件不显示，为什么。宽度是够的，预留了」。',
            '   真因（三态复现 _probe_kbattr.cjs）：原生侧 keyboardFrameWillChange 在键盘弹起时会给 body 打上',
            '   data-keyboard-open=\"true\"（ViewController.swift 第 4138 行），而下面这几条规则一撞，',
            '   就把整个 dock 槽位 display:none —— 而该槽位里装的正好是整排「用量/token/上下文」：',
            '     · [data-slot=\"conversation.composer.dock\"] 的 innerText 实测 =',
            '       「1 轮 32 步·303 tok/s | 2.2M tok·缓存命中 79% | 费用明细 | CPU 52.19% · 内存 48.70% |',
            '        本会话 ¥3.3461 · 命中 78.6% · 输入 472K · 缓存 1.7M · 输出 4.2K | gemini-gateway:...」',
            '   实测三态（430x932 dsf3，会话页 vh=592，v1.0.109 构建）：',
            '     ① 未打标记 → .cm-stat-dock y468..490 / .cm-session-cost y493..513 / .cm-model-top y516..536，display 正常；',
            '     ② 打上标记 → 三者全部 y=0 h=0（最近 display:none 祖先 = DIV），',
            '                  [data-slot=\"conversation.composer.dock\"] 与 .z4IYsq_root 双双 display:none；',
            '     ③ 摘掉标记 → 三者原样恢复（y468..536）。',
            '   这条规则的历史意图是「杜绝穿透键盘完成条」，而那个问题早已由 shim_16 的键盘两态 + 座位钉底解决，',
            '   现在它只剩副作用。老总明确要求显示，故整块撤销。',
            '   （保留下面两条不带键盘前缀的规则：它们只在「费用明细」细展浮层里命中，与键盘无关。） */',
            '[class*=\"costMeter\"][class*=\"detail\"],',
            '.dsh-cost-meter-bar button {',
            '  display: none !important;',
            '}',
            '/* 聊天主界面底栏（输入框外层容器）：适度紧凑上移，消除多余虚假空白 */',
            '.ank0OG_inputRoot,',
            '[class*=\"ank0OG_inputRoot\"],',
            '[class*=\"inputRoot\"] {',
            '  margin-bottom: max(6px, calc(env(safe-area-inset-bottom) + 2px)) !important;',
            '}',
            '',
            '/* ===== v1.0.108 会话页「底栏床垫」（老总 2026-10-16：会话记录穿过聊天框从底部露出）=====',
            '   会话页 seat 下沿到屏幕底那 46pt 必须有实心底色，否则滚动的消息就从缝里顶出来。',
            '   底色/厚度都由 shim_14 的 fixBottom 运行时实测写入（--dsh-pagebg 取 DSH 自己的页面底色，',
            '   亮/暗主题自动跟随），这里只留一条属性选择器做兜底：',
            '   React 重渲染会把 seat 的内联样式整条抹掉，而 data-dsh-bed 属性 + CSS 变量不会 ——',
            '   有这条规则，抹掉之后到下一趟校正（≤320ms）之间也不会突然漏光。 */',
            '[data-dsh-bed=\"1\"] {',
            '  bottom: 0 !important;',
            '  padding-bottom: var(--dsh-bed, 46px) !important;',
            '  background-color: var(--dsh-pagebg, transparent) !important;',
            '}',
            '',
            '/* ===== v1.0.115 设置页开关被拉成「通栏白条」（老总 2026-10-18）=====',
            '   老总原话：「显示代码工作视图，下面一长条白色。这里应该是按钮吧，暗黑模式下应该是灰色按钮开关？」',
            '   🔴 这不是我们注入层引入的，是 **DSH 官方自己的移动端适配规则**把开关拉满了',
            '     （_diag_switch_rule.cjs 全量扫命中清单，只有它带 !important）：',
            '       @media (max-width:1023px){',
            '         [aria-modal=\"true\"] [class$=\"_section\"] [class$=\"_row\"] > :last-child {',
            '           width:100% !important; max-width:none !important; } }',
            '     它本意是让「行内最后一个控件」在手机上通栏（对下拉/按钮是合理的），',
            '     但 `:last-child` 把开关也一起吃了 ⇒ 36px 的开关撑成整行 390px 的白条。',
            '   🔴 尺寸/配色 A/B 铁证（_cmp_switch.cjs，同一份 DSH）：',
            '     桌面 1280 暗色（官方）：36x20，轨道 rgb(249,250,251)、滑块 rgb(15,17,21)',
            '     桌面 1280 亮色（官方）：36x20，轨道 rgb(15,17,21)、滑块 rgb(255,255,255)',
            '     手机 430  暗色（官方）：**390x20**（就是老总看到的那条），父行 flex/column/align:stretch',
            '     ⇒ 颜色本来就是主题相关变量、暗色下官方就是白轨道，**颜色一个字都不许改**；',
            '       真正错的只有宽度，而窄屏下桌面那套 flex/row 变成了 column+stretch。',
            '   修法：把宽度锁回官方桌面口径 36x20。⚠️ 特异性必须压过官方那条 (0,4,0)：',
            '     本组第一条照抄它的形状（4 属性 + 1 元素 = (0,4,1)）才能赢；',
            '     只写 `button[role=\"switch\"]`（0,1,1）**打不过** —— 实测仍然 390px。',
            '   效果：宽度锁死后 stretch 对它失效，自动左对齐，与上方「字号大小」输入框、',
            '         「工作步骤展示」下拉按钮同一竖线。 */',
            '[aria-modal=\"true\"] [class$=\"_section\"] [class$=\"_row\"] > button[role=\"switch\"],',
            '[class$=\"_row\"] > button[role=\"switch\"],',
            'button[role=\"switch\"] {',
            '  flex: 0 0 auto !important;',
            '  width: 36px !important;',
            '  min-width: 36px !important;',
            '  max-width: 36px !important;',
            '  height: 20px !important;',
            '  min-height: 20px !important;',
            '  max-height: 20px !important;',
            '}',
          ].join('\\n');
          function inject() {
            var root = document.head || document.documentElement;
            if (!root) { setTimeout(inject, 30); return; }
            var old = document.getElementById('dsh-ios-header-fix');
            if (old && old.parentNode) old.parentNode.removeChild(old);
            var style = document.createElement('style');
            style.id = 'dsh-ios-header-fix';
            style.textContent = css;
            root.appendChild(style);
          }
          inject();
          // 🔴 v1.0.109：老总 2026-10-16「顶栏距离 iOS 系统状态栏还有空间，整体 UI 从顶栏开始上移一格文字间距」。
          //   量测依据（老总真机截图 1290x2796 = 430x932@3x，逐行像素剖面 _prof.cjs / _linepitch.cjs）：
          //     · 安全区 top = 59pt；他的系统状态栏（状态栏增强主题）文字最下沿 = y45.0pt
          //       （「周五 10/16 九月初七」那一行，实测带 y105..135px）；
          //     · 我们的顶栏顶 = 57pt → 中间空出 12pt 纯色带（亮色主题下是一条肉眼明显的白富余）。
          //   取值 12pt：正好吃掉这段空白；顶栏内图标（x 11.7..38.3pt）落到 48..71pt，
          //   与状态栏文字（止于 45pt）仍留 3pt 呼吸、零重叠。
          //   ⚠️ 不能取「一整格正文行距」的 22pt（实测正文行距 = 22.0pt）—— 那会把顶栏图标
          //      直接压到「周五 10/16 九月初七」上（对照图已附）。
          //   值定义在这里（而不是 shim_14）：因为 __dshSetStatusBar 给抽屉/面板写的是**内联**
          //   padding-top，样式表压不过它，必须在这一处统一扣减，shim_14 再从全局读。
          //
          // 🔴 v1.0.110：老总 2026-10-16 再提「顶栏还可以上移一刚文字间距。距离 iOS 顶栏还有空间。」
          //   同一坐标系复量（老总新截图 clipboard-...e77b7b14.jpg，x40..130 窗口 _linepitch.cjs）：
          //     · iOS 状态栏日期行「周六 10/17 九月初八」像素带 y101..125px（全宽）/ 103..121px（左窗）
          //       → 内容下沿 125px = 41.7pt；
          //     · 我们的顶栏图标绘制带 y186..227px = 62.0..75.7pt
          //       （🔴 同一窗口跑沙箱 v1.0.109 会话页渲染图 v110_sess_kbdown.png 得 186..227px，
          //        与老总截图**逐像素一致** → 证明老总运行的确实就是 v1.0.109，下面的差值可直接换算）；
          //     · 当前间隙 = 186 − 125 = 61px = 20.3pt（确实还有空间，老总判断正确）。
          //   🔴 v1.0.111（老总 2026-10-17 07:21，附微信顶栏截图对比）：「顶栏太靠上了。需要下移半格文字高度吧。」
          //   「一格」在 v1.0.109 时已与老总对齐为 12pt（他当时认可 12pt 的位移量），故「半格」= 6pt。
          //   TOP_SHIFT 24 → 18（顶栏顶 33 → 39pt；图标带 150..191px → 168..209px，实测）。
          //   上移量→间隙对照（1pt = 3px，图标带/间隙均为实测或按实测等比外推）：
          //     TOP_SHIFT=0                  → 顶栏顶 57pt（= v1.0.108，与 iOS 安全区底 59pt 基本齐平）
          //     TOP_SHIFT=12（v1.0.109）      → 图标带 186..227px，间隙 61px = 20.3pt  ← 老总说「还有空间」
          //     TOP_SHIFT=18（v1.0.111 本轮） → 图标带 168..209px，间隙 43px = 14.3pt  ← 老总说「下移半格」
          //     TOP_SHIFT=24（v1.0.110）      → 图标带 150..191px，间隙 25px =  8.3pt  ← 老总说「太靠上」
          //     TOP_SHIFT=30                 → 图标带 132..173px，间隙  7px =  2.3pt  ← 安全极限
          //     TOP_SHIFT=36（反例）          → 图标带 114..155px，**重叠 11px = 3.7pt**，压到「九月初八」底缘
          //   修改这一个值即可全局联动（fixTop 的 col.margin-top / fixFab 的 top /
          //   抽屉与右侧面板的内联 padding-top / --dsh-topshift CSS 变量），无需改别处。
          window.__dshTopShift = 18;
          // v1.0.76：原生侧把状态栏高度（CSS 像素）下发到这里。
          // 写成 CSS 变量，顶栏 padding 用它，换机型、转屏都跟着变。
          window.__dshSetStatusBar = function (px) {
            var h = Math.max(0, px || 0);
            // 🔴 R85：原生值到达/变更属于布局相关事件，主动刷新统一脏标记 ——
            //   否则 scan 门控任务（弹层钳制等）会因「脏标记陈旧竞态」错过这次变化。
            try { if (typeof window.__dshPageDirtyAt === 'number') { window.__dshPageDirtyAt = Date.now(); } } catch (eSbD) {}
            document.documentElement.style.setProperty('--dsh-statusbar', h + 'px');
            // 🔴 v1.0.128：原生专属状态栏变量。DSH 自己也会写 --dsh-statusbar 且写得偏大（实测 75），
            //   CSS 直修的列顶公式必须用原生下发的这份，绝不能被 DSH 的值带偏。
            document.documentElement.style.setProperty('--dsh-sb-native', h + 'px');
            // v1.0.109：把整体上移量也广播成 CSS 变量，让样式表那几处 calc() 一起跟随。
            var shift = (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 0;
            document.documentElement.style.setProperty('--dsh-topshift', shift + 'px');
            // 原生下发的才是真·安全区高度（iPhone 14 Pro Max = 59）。DSH 自己也会写同名
            // 变量、而且写得比我们大（实测 75），会把几何校正的目标带偏，所以这里单独存一份。
            window.__dshNativeStatusBar = h;
            // v1.0.104：顶栏纵向位置禁止在这里写死（旧版写 margin-top:4px 会覆盖运行时几何校正，
            // 而且真机多出来的那段空白根本不是 header 撑的，写死必然对不上）。
            var headers = document.querySelectorAll('header');
            for (var i = 0; i < headers.length; i++) {
              // 🔴 v1.0.115：只把**主顶栏**清透明（治顶栏发灰）。住在滚动容器里的页面内
              //   吸顶条（如插件页 pageHead）必须保留底色，否则滚上去的内容会从它下面透出来。
              if (headers[i].dataset && headers[i].dataset.dshPageHead === '1') continue;
              var hp = headers[i].parentElement;
              if (hp) {
                var hpcs = null;
                try { hpcs = getComputedStyle(hp); } catch (e) {}
                if (hpcs && (hpcs.overflowY === 'auto' || hpcs.overflowY === 'scroll')) continue;
              }
              headers[i].style.setProperty('background', 'transparent', 'important');
            }
            if (window.__dshLayoutFix) { try { window.__dshLayoutFix(); } catch (e) {} }
            // 侧栏外层让出状态栏高度，内部子容器（.dMHGga_panel、.YdIzba_header 等）严禁重复叠加 padding-top，保持顶栏高度不变！
            var cols = document.querySelectorAll('[class*=\"sidebarCol\"], .CZPbNW_sidebarCol, [class*=\"rightbarCol\"], .CZPbNW_rightbarCol');
            for (var j = 0; j < cols.length; j++) {
              cols[j].style.setProperty('padding-top', (h + 6 - shift) + 'px', 'important');
            }
            // 清理子容器可能叠加的多余 padding-top，保证打开文件页面时顶栏与主会话绝对平齐！
            var subCols = document.querySelectorAll('.dMHGga_session, .dMHGga_panel, .YdIzba_header');
            for (var sj = 0; sj < subCols.length; sj++) {
              subCols[sj].style.setProperty('padding-top', '0px', 'important');
            }
            // 🔴 v1.0.108 撤销「把 body / 空标签容器 / frame / root 全部清成透明」这条老逻辑。
            //    A/B 实测（2026-10-16，430x932 dsf3 iPhone UA，暗色）：
            //      官方原版：body / [data-mobile-nav=frame] / .ank0OG_root / .CZPbNW_frame 四层**都自带
            //                rgb(21,21,23)**（页面底色由 DSH 自己铺），全屏均匀、无接缝；
            //      我们的构建：这四层被清成 rgba(0,0,0,0)，而顶栏几何校正把 .ank0OG_root 整体下推 57px
            //                （fixTop 的 margin-top），于是 0..57 那条（状态栏下方）没有任何元素铺色，
            //                直接透出 WebView 自身的底色 → 本机 Edge 是 #121212、真机 iOS 是近纯黑，
            //                与页面底色 #151517 之间出现一条**横向色阶断层**。
            //                实测实拍：老总截图 y0..55 = #010103（纯黑）、y60 起 = #16151a（DSH 页面底）。
            //    这正是老总 2026-10-16 报的「暗黑模式下颜色灰色不是和背景一致的黑色，有分层，不好看」。
            //    结论：这几层的底色是 DSH 的原生皮肤，**绝不能替它清掉**；一律交还 DSH 自己管。
            //    （历史遗留注释说「新建会话页的灰是 body 和空标签容器的底色」——真凶不是这几层，
            //      已由 A/B 证伪：官方同处就是同一个灰，属 DSH 皮肤色。）
          };
          // 确保 overlayLayer 挂载层全透明，杜绝首页全局暗淡发灰
          function ensureSidebarOverlay() {
            var layers = document.querySelectorAll('[class*=\"overlayLayer\"]');
            for (var i = 0; i < layers.length; i++) {
              layers[i].style.setProperty('background', 'transparent', 'important');
              layers[i].style.setProperty('background-color', 'transparent', 'important');
            }
          }
          // ===== 🔴 v1.0.113 右侧面板顶部留白：把官方重复的那一段压掉 =====
          //   老总 2026-10-17 09:20「留白问题也要修复」（承接上一轮「具体截图看看」，
          //   说明图 v1.0.111_右侧面板顶部留白_具体说明.png）。
          //   实测链（沙箱 430x932 dsf3 iPhone UA + __dshSetStatusBar(59)，进会话 → 开右侧面板；
          //   面板在手机上以**全屏浮层**呈现：width:100vw、data-sidebar-right-panel=\"fullscreen\"）：
          //     [data-dockkit-surface=\"true\"]             padding-top: 65px  ← 状态栏让位（59+6），**必须保留**
          //       └ [role=\"tablist\"][data-dockkit-strip]  padding-top: 65px  ← 重复的一段，纯浪费
          //           └ [data-dockkit-strip-tabs]「开始」   y = 116pt
          //   ⇒ 两段 65 叠在一起，状态栏（59pt）到「开始」那一行之间空了 57pt，这就是老总看到的那块空白。
          //   A/B 矩阵实测（_probe_panel_matrix.cjs，1:1 线性）：
          //     surface 65→12 / 65→20 ：把 _surface 的状态栏让位也一起压掉了（strip 的 65 会顶上来）
          //       →「开始」落到 63 / 71，63 < 我们顶栏底 115 ⇒ 内容钻进状态栏/顶栏下面，❌ 不可取
          //     strip   65→12        ：「开始」116 → **71pt** ✅（= 状态栏 59 + 12pt 呼吸，正合适）
          //       （strip 的盒高会跟着缩，所以不是 65+12=77，实测就是 71）
          //   ⇒ 取 **strip 的 padding-top = 12px**，_surface 的 65 原样不动。
          //   🔴 定位用 **data-* 语义属性**（data-dockkit-*），不依赖 CSS Modules 哈希类名；
          //      用 [data-sidebar-right-panel] 限定在右侧面板内，避免误伤其它 tablist；找不到静默跳过。
          //   🔴 幂等：只在「读回内联值 ≠ 目标」时才写（读内联属性不触发布局重算），
          //      绝不重蹈旧 fixBottom「读回自己写的值再算一次」的累加覆辙。
          var PANEL_STRIP_PT = 12;
          function tightenRightPanelTop() {
            try {
              var strips = document.querySelectorAll('[data-sidebar-right-panel] [role=\"tablist\"][data-dockkit-strip]');
              for (var i = 0; i < strips.length; i++) {
                var el = strips[i];
                if (el.style.getPropertyValue('padding-top') === PANEL_STRIP_PT + 'px' &&
                    el.style.getPropertyPriority('padding-top') === 'important') continue;
                el.style.setProperty('padding-top', PANEL_STRIP_PT + 'px', 'important');
              }
            } catch (e) {}
          }
          // ===== 🔴 v1.0.115 一：弹层/面板内不许横向溢出（老总 2026-10-18）=====
          //   老总原话：「打开设置，里面的页面还是可以左右滑动超出屏幕范围。需要固定。
          //             任何弹出页面内容，滑动不许超出屏幕范围。」
          //   实测根因（_probe_settings_overflow.cjs / _probe_settings_dom.cjs，430x932 dsf3 iPhone UA）：
          //     设置面板 [class*=\"options\"] 的 scrollWidth=450 > clientWidth=414 → 出现横向滚动条，能左右滑。
          //     450 是这么来的：每行 [class*=\"rowText\"] 计算宽 390px，但它是 **content-box**，
          //     又带 padding-right:48px → 实际占位 390+48 = **438px**，比父级 row(390) 宽 48px，
          //     7 行叠加把 section 撑到 438，再加面板左右 padding 就变成 450。
          //   ⇒ 修法（_fix_probe_r1.cjs 实测）：只要把「content-box + 有横向 padding」改成 border-box，
          //     横向滚动条**自然消失**（越界元素 7 → 0，可横滑容器 1 → 0），布局肉眼零变化
          //     （收掉的只是那 48px 不可见的留白），不需要 overflow:hidden 强裁。
          //   🔴 范围限定在「浮层根」内（position fixed/absolute 且宽≈视口），绝不碰主界面。
          //   🔴 幂等：读回内联值才写；同一根 700ms 内不重扫（性能铁律：先收集、扫完统一写）。
          var __dshOverlayScanAt = (typeof WeakMap === 'function') ? new WeakMap() : null;
          var __dshOverlayLastRun = 0;
          function fixOverlayOverflow() {
            try {
              // 🔴 性能铁律：本函数由 applySidebarInset 驱动，而后者在 MutationObserver
              //   （流式输出时每 300ms 一次）里也会跑。候选池要上百次 getComputedStyle
              //   → 必须整体节流，不能只节流单根，否则每 300ms 白扫一遍。
              var now0 = Date.now();
              if (now0 - __dshOverlayLastRun < 400) return;
              __dshOverlayLastRun = now0;
              // ===== 🔴 v1.0.122：全局横向收口（老总 2026-10-19「任何界面都超出屏幕范围」）=====
              //   之前只在「浮层根」内做 border-box 修正，主界面和表头右侧那 4px 没人管。
              //   `overflow-x: clip` 与 `hidden` 的关键区别：**clip 不创建滚动容器**，
              //   所以不会把 html/body 变成 scroll container、也不会破坏 sticky 顶栏；
              //   DSH 主界面本来就靠内部滚动容器，html 自己不滚，这条只裁横向。
              //   一次性注入 + id 去重，幂等。
              try {
                if (!document.getElementById('__dsh-xclip')) {
                  var __xs = document.createElement('style');
                  __xs.id = '__dsh-xclip';
                  __xs.textContent = 'html, body { overflow-x: clip !important; max-width: 100vw !important; }';
                  (document.head || document.documentElement).appendChild(__xs);
                }
              } catch (e) {}
              // ===== 🔴 v1.0.123：通用「右侧出血」钳制（取代 1.0.122 只盯 headerCorner 的补丁）=====
              //   老总 2026-10-19：「1.0.122 已经是这个包了，还是有 UI 溢出屏幕的问题」。
              //   1.0.122 只把顶栏那个按钮推回来 8px，别的元素出血没人管 —— DSH 一换版，
              //   只要把别的按钮/角标/浮标放到 right > 视口，就又是一次「超出屏幕」。
              //   这里改成通用扫描：**任何** 元素只要「左边在视口内、右边超出视口」，一律推进来。
              //   🔴 五条安全线，绝不误伤（逐条都是踩过的坑）：
              //     ① left < 0 不管 —— 抽屉收起态就是 left:-150，属正常离屏；
              //     ② left >= vw 不管 —— 右侧面板收起态就是 left:vw，属正常离屏；
              //     ③ width > vw 不管 —— 横向滚动容器/超宽图，推进来会真的错乱；
              //     ④ 祖先里有 overflow-x: auto/scroll 不管 —— 可横滑区域，越界是本意；
              //     ⑤ transform 不是纯位移矩阵不管 —— 带 scale/rotate 的元素直接改会毁掉原效果；
              //     ⑥ 出血量 > 120px 不管 —— 那是刻意的飞出动画，不是 4~8px 的贴边出血。
              //   🔴 位移一律 transform: translateX（margin 在 flex 里会 1:3 放大，1.0.122 实测）。
              //   🔴 幂等：位移量从当前 computed matrix 累加，收敛后 ov=0 自然不再动。
              //   🔴 性能：全表扫描很贵，1.5 秒最多一次；且先收集、后统一写，读写绝不交错。
              try {
                var __bleedNow = Date.now();
                if (!window.__dshBleedAt || __bleedNow - window.__dshBleedAt > 1500) {
                  window.__dshBleedAt = __bleedNow;
                  var __vw = window.innerWidth || 430;
                  var __all = document.body ? document.body.getElementsByTagName('*') : [];
                  var __hits = [];
                  var __n = __all.length;
                  if (__n > 3000) __n = 3000;
                  for (var __bi = 0; __bi < __n; __bi++) {
                    var __el = __all[__bi];
                    if (!__el || __el.nodeType !== 1) continue;
                    var __bq = __el.getBoundingClientRect();
                    if (__bq.width < 8 || __bq.height < 8) continue;
                    var __ov = __bq.right - __vw;
                    if (__ov <= 0.5) continue;
                    // ① ② ③ ⑥
                    if (__bq.left < 0 || __bq.left >= __vw - 1) continue;
                    if (__bq.width > __vw) continue;
                    if (__ov > 120) continue;
                    var __bcs = getComputedStyle(__el);
                    if (__bcs.display === 'none' || __bcs.visibility === 'hidden') continue;
                    // 🔴 R51①（v2.1.7，老总 2026-10-31 真机：右抽屉滑出的页面整体左移出屏）：
                    //   抽屉载体（rightbarCol/panel 全屏层）整个子树一律不钳。抽屉开合是
                    //   CSS transition: transform .24s（translateX(105%)→none）动画，中途帧
                    //   天然满足下面全部安全线（left 在屏内 / 宽=vw 不大于 / 纯位移矩阵 /
                    //   ov≤120），守卫会在动画中途往抽屉页面级容器（paneBody/tabHost/guide）
                    //   写 translateX(-N) !important；动画结束后 inline important 压过 CSS
                    //   transform:none → 页面永久左移，且下一轮 left<0 被①当「正常离屏」
                    //   永不自愈（沙箱 _probe_r51_stress 开#8 实锤 paneBody 被写 -59.52px）。
                    try {
                      if (__el.closest && __el.closest('[class*="rightbarCol"],[data-sidebar-right-open],.dMHGga_panel,[data-sidebar-right-panel]')) continue;
                    } catch (eR51a) {}
                    // 🔴 R51②：动画进行中的元素（transform 过渡还没停）本轮旁观 ——
                    //   getAnimations 只返回正在跑的过渡/动画，静止元素返回空，零误伤。
                    var __fly51 = false;
                    try {
                      if (__el.getAnimations) {
                        var __ans51 = __el.getAnimations();
                        for (var __a51 = 0; __a51 < __ans51.length; __a51++) {
                          var __tp51 = null;
                          try { __tp51 = __ans51[__a51].transitionProperty; } catch (eR51b) {}
                          if ((__tp51 && String(__tp51).indexOf('transform') >= 0) || __ans51[__a51].animationName) { __fly51 = true; break; }
                        }
                      }
                    } catch (eR51c) {}
                    if (__fly51) continue;
                    // ⑤ 只接受纯位移矩阵
                    var __bt = __bcs.transform;
                    var __btx = 0;
                    if (__bt && __bt !== 'none') {
                      // ⚠️ Swift 多行字符串里「反斜杠 + 左圆括号」是插值起始语法，
                      //   正则里的圆括号反斜杠必须双写，否则会被当成表达式求值而编译失败。
                      var __bm = __bt.match(/^matrix\\(([^)]*)\\)$/);
                      if (!__bm) continue;
                      var __bp = __bm[1].split(',');
                      if (__bp.length < 6) continue;
                      var __okT = Math.abs(parseFloat(__bp[0]) - 1) < 0.01 && Math.abs(parseFloat(__bp[1])) < 0.01
                               && Math.abs(parseFloat(__bp[2])) < 0.01 && Math.abs(parseFloat(__bp[3]) - 1) < 0.01;
                      if (!__okT) continue;
                      __btx = parseFloat(__bp[4]) || 0;
                    }
                    // ④ 祖先可横滑则放行
                    var __par = __el.parentElement;
                    var __scrollable = false;
                    var __depth = 0;
                    while (__par && __par !== document.body && __depth < 12) {
                      var __pcs = getComputedStyle(__par);
                      if (__pcs.overflowX === 'auto' || __pcs.overflowX === 'scroll') { __scrollable = true; break; }
                      __par = __par.parentElement;
                      __depth++;
                    }
                    if (__scrollable) continue;
                    __hits.push([__el, __ov, __btx]);
                  }
                  for (var __hj = 0; __hj < __hits.length; __hj++) {
                    var __h = __hits[__hj];
                    __h[0].style.setProperty('transform', 'translateX(' + (__h[2] - __h[1]) + 'px)', 'important');
                    try { __h[0].setAttribute('data-dsh-bleed', '1'); } catch (eR51d) {}
                  }
                  // 🔴 R51③ 补偿可撤销（R45 血训：救援的终态必须可撤销，把补偿当永久资产必然过拉）：
                  //   本守卫写过的元素（data-dsh-bleed 标记）每拍复查 —— 自然位已不再越界、
                  //   或元素进了抽屉子树（本守卫的禁区）→ 撤掉补偿、摘掉标记。环境恢复即还原。
                  try {
                    var __mks51 = document.querySelectorAll('[data-dsh-bleed]');
                    for (var __m51 = 0; __m51 < __mks51.length && __m51 < 40; __m51++) {
                      var __me51 = __mks51[__m51];
                      var __mtf51 = __me51.style.getPropertyValue('transform') || '';
                      if (!__mtf51) { __me51.removeAttribute('data-dsh-bleed'); continue; }
                      var __mtx51 = 0, __ms51 = __mtf51, __mk51;
                      while ((__mk51 = __ms51.indexOf('translateX(')) >= 0) {
                        var __mv51 = parseFloat(__ms51.substring(__mk51 + 11));
                        if (!isNaN(__mv51)) __mtx51 += __mv51;
                        __ms51 = __ms51.substring(__mk51 + 11);
                      }
                      var __mr51 = __me51.getBoundingClientRect();
                      var __inD51 = false;
                      try { __inD51 = !!(__me51.closest && __me51.closest('[class*="rightbarCol"],[data-sidebar-right-open],.dMHGga_panel,[data-sidebar-right-panel]')); } catch (eR51e) {}
                      if (__inD51 || __mr51.right - __mtx51 <= __vw + 1) {
                        __me51.style.removeProperty('transform');
                        __me51.removeAttribute('data-dsh-bleed');
                      }
                    }
                  } catch (eR51f) {}
                  // 🔴 R51④ 旧毒自愈：v2.1.6(7) 及之前写入的毒位移没有标记可循 ——
                  //   抽屉子树里「页面级宽容器（≥0.9vw）+ inline translateX + 视觉上还与视口相交」
                  //   的组合只可能是本守卫历史误写（DSH 停泊非活动 pane 不用 inline transform，
                  //   沙箱取证 tfs=[]；整块在屏外的停泊态不碰）。装机即自动清毒，无需重装系统。
                  try {
                    var __dw51 = document.querySelectorAll('[class*="rightbarCol"] [style*="translateX"], [data-sidebar-right-open] [style*="translateX"], .dMHGga_panel [style*="translateX"]');
                    for (var __d51 = 0; __d51 < __dw51.length && __d51 < 24; __d51++) {
                      var __de51 = __dw51[__d51];
                      var __dr51 = __de51.getBoundingClientRect();
                      if (__dr51.width < (window.innerWidth || 430) * 0.9) continue;
                      if (__dr51.right <= 0 || __dr51.left >= (window.innerWidth || 430)) continue;
                      __de51.style.removeProperty('transform');
                      __de51.removeAttribute('data-dsh-bleed');
                    }
                  } catch (eR51g) {}
                  window.__dshBleedN = __hits.length;
                }
              } catch (e) {}
              var vw = window.innerWidth || 430;
              var hosts = document.querySelectorAll('[class*=\"overlayLayer\"], body > div');
              // 🔴 候选池必须**同时包含挂载层自身**：实测设置面板的根 [class*=\"overlay\"]
              //   就是 body > div 的直接子级（position:fixed、430 宽、全屏），
              //   只扫 children 会全部落到它的 static 子容器上，一个根都找不出来 → 修复静默失效。
              var pool = [];
              for (var hp = 0; hp < hosts.length; hp++) {
                pool.push(hosts[hp]);
                var hc = hosts[hp].children;
                for (var hq = 0; hq < hc.length; hq++) pool.push(hc[hq]);
              }
              var roots = [];
              for (var i = 0; i < pool.length; i++) {
                var c = pool[i];
                if (!c || c.nodeType !== 1) continue;
                var cs;
                try { cs = getComputedStyle(c); } catch (e) { continue; }
                if (cs.display === 'none' || cs.visibility === 'hidden') continue;
                if (cs.position !== 'fixed' && cs.position !== 'absolute') continue;
                var cr = c.getBoundingClientRect();
                if (cr.width >= vw - 2 && cr.height > 200) roots.push(c);
              }
              if (!roots.length) return;
              var now = Date.now();
              for (var k = 0; k < roots.length; k++) {
                var root = roots[k];
                if (__dshOverlayScanAt) {
                  var last = __dshOverlayScanAt.get(root) || 0;
                  if (now - last < 700) continue;
                  __dshOverlayScanAt.set(root, now);
                }
                // 先收集（只读），再统一写 —— 避免 DOM 读写交错触发反复重排
                var targets = [];
                var all = root.querySelectorAll('*');
                for (var m = 0; m < all.length; m++) {
                  var el = all[m];
                  if (el.dataset && el.dataset.dshBoxFixed === '1') continue;
                  var s;
                  try { s = getComputedStyle(el); } catch (e) { continue; }
                  if (s.display === 'none') continue;
                  var pl = parseFloat(s.paddingLeft) || 0;
                  var pr = parseFloat(s.paddingRight) || 0;
                  if (s.boxSizing !== 'content-box' || (pl + pr) <= 0) continue;
                  targets.push(el);
                }
                for (var t = 0; t < targets.length; t++) {
                  var e2 = targets[t];
                  e2.style.setProperty('box-sizing', 'border-box', 'important');
                  if (e2.dataset) e2.dataset.dshBoxFixed = '1';
                }
                // 兜底：改完还超宽的横向滚动容器（官方故意留的横滑区），一律禁横向滑
                var scrollers = root.querySelectorAll('[class*=\"options\"], [class*=\"row\"], [class*=\"section\"]');
                for (var sc = 0; sc < scrollers.length; sc++) {
                  var se = scrollers[sc];
                  if (se.scrollWidth <= se.clientWidth + 2) continue;
                  var scs;
                  try { scs = getComputedStyle(se); } catch (e) { continue; }
                  if (scs.overflowX !== 'auto' && scs.overflowX !== 'scroll') continue;
                  se.style.setProperty('overflow-x', 'hidden', 'important');
                }
              }
            } catch (e) {}
          }
          // ===== 🔴 v1.0.115 二：页面内 header 被压扁，标题/按钮压住下面的卡片（老总 2026-10-18）=====
          //   老总原话：「打开 插件 按钮。弹出页面和按钮选项重叠。」（配图 2/3张）
          //   实测（_ab_plugins_head.cjs 官方 vs 注入 A/B）：
          //     官方原版：插件页 <header class=\"u9Hv6q_pageHead\"> height=**60px**，min-height=auto → 正常
          //     全量注入：同一个 header height=**8px**，min-height=**0px** → 塌成只剩 padding-top 8px
          //     而它里面住着「插件」标题 + 说明 + 添加插件按钮（实测内容高 100px，52+16+32），
          //     且 sticky + z=19 → 这 100px 全部浮在滚动列表上方 ⇒ 与「官方/已安装」卡片重叠。
          //   机制：父级 [class*=\"page\"] 是 display:flex; flex-direction:column; overflow:auto，
          //     内容 2012px 远超 893px → 所有 item 按 flex-shrink 压缩，pageHead 是 flex:0 1 auto；
          //     官方靠 min-height:auto（=内容高，不可压），我们的 `min-height:0` 让它能被压到 0。
          //   ⇒ 修法（_probe_head_mechanism.cjs 四个候选实测，1/2/3/4 全部把 8px → 108px，卡片顶 109 → 209，零重叠）：
          //     min-height:fit-content + flex-shrink:0。
          //   🔴 只救「住在滚动容器里的 header」，主顶栏不在滚动容器内 → 天然不受影响，绝不误伤。
          function restorePageHeadHeight() {
            try {
              var heads = document.querySelectorAll('header');
              for (var i = 0; i < heads.length; i++) {
                var hd = heads[i];
                var par = hd.parentElement;
                if (!par) continue;
                var pcs;
                try { pcs = getComputedStyle(par); } catch (e) { continue; }
                var scrollable = (pcs.overflowY === 'auto' || pcs.overflowY === 'scroll');
                if (!scrollable) continue;               // 主顶栏：父级不可滚 → 跳过
                if (hd.dataset) hd.dataset.dshPageHead = '1';   // 打标：__dshSetStatusBar 见标即跳过
                if (hd.style.getPropertyValue('min-height') !== 'fit-content' ||
                    hd.style.getPropertyPriority('min-height') !== 'important' ||
                    hd.style.getPropertyValue('flex-shrink') !== '0') {
                  hd.style.setProperty('min-height', 'fit-content', 'important');
                  hd.style.setProperty('flex-shrink', '0', 'important');
                }
                // 🔴 v1.0.115 补：这类 header 是**吸顶条**，必须有底色。
                //   实测（_cmp_scroll_115.cjs 三态滚动截图）：高度修好后往下滑，
                //   卡片文字仍会从吸顶条区域**透上来**（「在本机使用 SenseVoice 转写录音…」
                //   浮在「插件」标题行里）—— 因为 __dshSetStatusBar 里那条
                //   `header { background: transparent }` 是为**主顶栏**写的（治顶栏发灰），
                //   却把所有 <header> 都清了。主顶栏确实要透明，页面内吸顶条不行。
                //   取页面底色（上溯第一个不透明祖先），让滚动内容被真正挡住。
                var bgOk = hd.style.getPropertyPriority('background-color') === 'important' &&
                           hd.style.getPropertyValue('background-color') !== '' &&
                           hd.style.getPropertyValue('background-color') !== 'transparent';
                if (!bgOk) {
                  var bg = null;
                  var n = par;
                  while (n && n !== document.documentElement) {
                    var ncs;
                    try { ncs = getComputedStyle(n); } catch (e) { break; }
                    var bc = ncs.backgroundColor;
                    if (bc && bc !== 'transparent' && bc !== 'rgba(0, 0, 0, 0)') { bg = bc; break; }
                    n = n.parentElement;
                  }
                  if (bg) hd.style.setProperty('background-color', bg, 'important');
                }
              }
            } catch (e) {}
          }
          // ===== 🔴 v1.0.115 三（通用版）：官方「行尾控件通栏」规则成片误伤小控件 =====
          //   老总 2026-10-18：「只能改 ios app 里面。不止这一个按钮这种情况。要通用性」
          //   起因只是「显示代码工作视图」的开关被拉成 390x20 通栏白条，但深挖发现
          //   **同一条官方规则一共误伤了 9 个控件**（_cmp_controls.cjs，430x932 dsf3）：
          //     完全权限 110 / 中文 82 / 字号 14px 95 / 简洁 82 / 应用内侧边栏 138 /
          //     排队发送 110 / 详细 82 / 开关 x2 = 36x20
          //   —— 这 9 个宽度是**桌面 1280 官方原版实测值**，手机 430 下全部被拉成 390。
          //   真凶（全量扫 CSSOM，唯一带 !important 的尺寸规则；MODE=official A/B 同样 390，
          //   ⇒ 不是我们注入层引入的，是 DSH 自己的移动端适配缺陷）：
          //     @media (max-width:1023px){
          //       [aria-modal=\"true\"] [class$=\"_section\"] [class$=\"_row\"] > :last-child {
          //         width:100% !important; max-width:none !important; } }
          //   它本意对「文本框 / 长按钮」通栏是合理的，但 `:last-child` 把胶囊下拉、开关、
          //   数字输入组一起吃了。
          //
          //   🔴 通用修法分两层，**主路径是运行时判定，不是 CSS 一刀切**：
          //     ① `findFullWidthSelectors()` 运行时遍历 CSSOM，动态抓出「width:100% !important
          //        + max-width:none」的规则并取其 selectorText —— 官方以后改哈希类名/改结构，
          //        这里自动跟随，绝不写死 `_section` / `_row` 这些类名；
          //     ② `fixStretchedControls()` 对命中元素逐个判：只有**可交互控件**才复位宽度，
          //        纯文本块一律放过。
          //   🔴 为什么不能用 CSS 一刀切（踩过的坑）：官方同一条规则对 `<row> > :first-child`
          //     **也**写了 width:100%，而 first-child 是「标签 + 说明」的文本块，
          //     给它 fit-content 会把「繁忙时的发送行为」的描述挤到两行（实测 44 → 62px 高）。
          //     ⇒ 用 CSS 只会把文本块和控件一起改，必须按元素性质分流。
          //   🔴 判据「可交互」（_classify_stretch.cjs 实测，9 行首 vs 9 行尾）：
          //     行首文本块：自身**无任何属性**（无 role/tabindex/aria），子元素只有 DIV，固有宽 76~433；
          //     行尾控件  ：自身或**内部**有 button/input（胶囊下拉内部是 BUTTON、数字框内部是 INPUT），
          //                 固有宽 20~138（占行宽 5%~35%）。
          //     ⇒ 「自身或内部存在可交互元素」是唯一能干净分开两者的判据（单看宽度会误判
          //       「语言」那一行：它的文本块固有宽只有 76px，比任何控件都窄）。
          //   🔴 值取 fit-content 实测像素：实测 9/9 精确等于桌面 1280 官方宽度。
          //   🔴 幂等：dataset.dshCtl 打标 + 读回宽度判「已不通栏」即跳过。
          //   🔴 性能：读写严格分离（统一写 → 统一读 → 统一裁决），全程只触发一次重排。
          function findFullWidthSelectors() {
            var out = [];
            function scan(rules) {
              for (var i = 0; i < rules.length; i++) {
                var r = rules[i];
                // 4 = @media，12 = @supports：都要钻进去找
                if ((r.type === 4 || r.type === 12) && r.cssRules) { scan(r.cssRules); continue; }
                if (!r.selectorText || !r.style) continue;
                if (r.style.getPropertyValue('width') !== '100%') continue;
                if (r.style.getPropertyPriority('width') !== 'important') continue;
                if (r.style.getPropertyValue('max-width') !== 'none') continue;
                if (out.indexOf(r.selectorText) < 0) out.push(r.selectorText);
              }
            }
            var sheets = document.styleSheets || [];
            for (var s = 0; s < sheets.length; s++) {
              var rs = null;
              try { rs = sheets[s].cssRules; } catch (e) { continue; }   // 跨域样式表直接跳过
              if (rs) { try { scan(rs); } catch (e) {} }
            }
            return out;
          }
          // ── 🔴 v1.0.116：两条「坑」的根治（老总：不可能解决不了）─────────────────
          //   坑 A「CSS 一刀切会连行首文本块一起改」
          //     → 改用 **`:has()`** 精确分流：只在「内部真的有控件」时才命中。
          //       行首文本块内部只有 DIV ⇒ `:has(button)` 天然不匹配 ⇒ 不再需要任何
          //       JS 逐元素判定。「要通用性」= CSS 天生通用，不枚举任何控件类型。
          //   坑 B「写死像素会量到偏小（108 而官方 110）」
          //     → **根本不量**。值固定 `fit-content`，由浏览器按当时字体/字号/语言实时算。
          //       桌面 1280 官方就是 flex row + align-items:center 的 shrink-to-fit，
          //       与 `fit-content` 数学等价（_cmp_controls.cjs 实测 9/9 精确相等）。
          //       既然不测量，就永远不受「字体还没加载完」影响，也不会过时。
          //   🔴 为什么这套比 JS 逐元素判定更强：
          //     ① 零 JS、零重排（不动任何 el.style，只插一个 <style>）；
          //     ② 零时机依赖 —— 官方 CSS 晚 append 也自动落进同一条 cascade；
          //     ③ 纯 CSS 生效，MutationObserver 反复触发也不抖（内容未变即不重建）。
          //   🔴 特异性：`html body` 前缀 + `:has()` 参数 → 实测压过官方 (0,4,0)；
          //     `:has()` 不支持时整条规则被浏览器丢弃 ⇒ 自动退回官方原样，绝不更坏，
          //     此时由 fallback（老 JS 判定）接管，两条路径互不干扰。
          //   🔴 兼容：`:has()` 需 Safari/iOS 15.4+；工程部署目标 iOS 14.0、真机地板 iOS 16.3，不支持时自动退回官方原样。
          var __dshHasOk = false;
          try { __dshHasOk = !!(window.CSS && CSS.supports && CSS.supports('selector(:has(*))')); } catch (e) {}
          var __dshStretchCssAt = 0;
          // 「行尾到底该不该通栏」的唯一判据：**里面有真控件**，或者自身就是控件。
          var __dshCtlHas = [':has(button)', ':has(input)', ':has(select)', ':has(textarea)',
                             ':has(a[href])', ':has([role])', ':has([tabindex])', ':has([aria-haspopup])'];
          var __dshCtlSelf = ':is(button,input,select,textarea,a[href],[role],[tabindex],[aria-haspopup])';
          function buildStretchFixCss() {
            var sels = findFullWidthSelectors();
            if (!sels.length) return null;          // 官方 CSS 还没注入 → 不写任何兜底规则
            var out = [];
            for (var i = 0; i < sels.length; i++) {
              var parts = String(sels[i]).split(',');
              for (var j = 0; j < parts.length; j++) {
                var p = parts[j].replace(/\\s+/g, ' ').trim();
                if (!p) continue;
                for (var h = 0; h < __dshCtlHas.length; h++) out.push('html body ' + p + __dshCtlHas[h]);
                // 自身即控件（行尾直接放 button/input 的情况）：剥掉末尾 child 伪类再套 :is()
                var q = p.replace(/:(last|first)-child$/, '');
                if (q && /[a-zA-Z\\]\\)]/.test(q)) out.push('html body ' + q + __dshCtlSelf);
              }
            }
            if (!out.length) return null;
            return '@media (max-width: 1023px) {\\n' + out.join(',\\n') + ' {\\n' +
                   '  width: -webkit-fit-content !important;\\n' +
                   '  width: fit-content !important;\\n' +
                   '  max-width: none !important;\\n' +
                   '} }';
          }
          function refreshStretchFixCss() {
            try {
              var now = Date.now();
              if (now - __dshStretchCssAt < 600) return;
              __dshStretchCssAt = now;
              var text = buildStretchFixCss();
              if (!text) return;
              var id = 'dsh-ios-stretch-fix';
              var old = document.getElementById(id);
              if (old && old.textContent === text) return;        // 幂等：内容一致不重建
              if (old && old.parentNode) old.parentNode.removeChild(old);
              var st = document.createElement('style');
              st.id = id;
              st.textContent = text;
              (document.head || document.documentElement).appendChild(st);
            } catch (e) {}
          }
          var __dshStretchAt = 0;
          // 🔴 fallback：仅当浏览器不支持 `:has()` 时才走（本项目不会触发，纯保险）
          function fixStretchedControlsFallback() {
            try {
              // 节流与宽屏判定已由主入口 fixStretchedControls 统一处理
              var sels = findFullWidthSelectors();
              if (!sels.length) return;                  // 官方 CSS 还没注入，下一轮再来
              // ── ① 收集（纯只读）──────────────────────────────────────────
              var seen = [];
              for (var s = 0; s < sels.length; s++) {
                var list;
                try { list = document.querySelectorAll(sels[s]); } catch (e) { continue; }
                for (var i = 0; i < list.length; i++) {
                  if (seen.indexOf(list[i]) < 0) seen.push(list[i]);
                }
              }
              var todo = [];
              for (var k = 0; k < seen.length; k++) {
                var el = seen[k];
                if (!el || el.nodeType !== 1) continue;
                var tag = el.tagName;
                // 排除「通栏是官方本意」的文本输入类
                if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') continue;
                var role = el.getAttribute('role');
                if (role === 'textbox' || role === 'searchbox') continue;
                if (role === 'switch') continue;         // switch 走上面那条专用 36x20 规则
                if (el.hasAttribute('contenteditable')) continue;
                // 🔴 核心判据：可交互控件才复位；纯文本块（行首标签）绝不动
                var interactive = false;
                try {
                  interactive = el.matches('button,input,select,textarea,a[href],[role],[tabindex],[aria-haspopup]') ||
                    !!el.querySelector('button,input,select,textarea,a[href],[role],[tabindex],[aria-haspopup]');
                } catch (e) { continue; }
                if (!interactive) continue;
                var par = el.parentElement;
                if (!par) continue;
                var pw = par.getBoundingClientRect().width;
                if (!(pw > 40)) continue;
                var w = el.getBoundingClientRect().width;
                if (w < pw - 8) continue;                // 已经不通栏 → 幂等跳过
                if (el.dataset && el.dataset.dshCtl === '1') continue;
                todo.push({ el: el, pw: pw });
              }
              if (!todo.length) return;
              // ── ② 统一写 fit-content（写）─────────────────────────────────
              for (var a = 0; a < todo.length; a++) {
                var e1 = todo[a].el;
                e1.style.setProperty('width', '-webkit-fit-content', 'important');
                e1.style.setProperty('width', 'fit-content', 'important');
                e1.style.setProperty('max-width', 'none', 'important');
              }
              // ── ③ 统一读回固有宽度（读，一次重排）────────────────────────
              //   这一步只用于「裁决」，不作为最终值。
              for (var b = 0; b < todo.length; b++) {
                todo[b].fw = Math.round(todo[b].el.getBoundingClientRect().width);
              }
              // ── ④ 统一裁决（写）────────────────────────────────────────────
              for (var c = 0; c < todo.length; c++) {
                var it = todo[c];
                var rat = it.fw / it.pw;
                // 固有宽度本来就接近满宽（≥85%）或测不出 → 说明它确实该占满，交还官方 100%
                if (!(it.fw >= 12) || rat > 0.85) {
                  it.el.style.removeProperty('width');
                  it.el.style.removeProperty('max-width');
                  continue;
                }
                // 🔴 终值**必须保持 fit-content，绝不写死像素**：实测写死会在字体加载完成前
                //   量到偏小的值（108 而官方 110 / 80 而 82 / 135 而 138），
                //   一旦写死就再也回不来；fit-content 由浏览器按当时内容算，字体/字号/语言
                //   变化都会自动跟随，且实测精确等于桌面 1280 官方宽度。
                if (it.el.dataset) it.el.dataset.dshCtl = '1';
              }
            } catch (e) {}
          }
          // 主入口：统一节流 + 宽屏判定，再按能力分流（CSS `:has()` 优先，JS 兜底）
          function fixStretchedControls() {
            try {
              var now = Date.now();
              if (now - __dshStretchAt < 600) return;
              __dshStretchAt = now;
              // 官方那条规则住在 @media (max-width:1023px) 里，宽屏下不生效 → 宽屏直接跳过，
              // 绝不在宽屏上写任何宽度（那会把官方本来正确的布局改坏）；顺手撤掉我们的样式表。
              if ((window.innerWidth || 0) > 1023) {
                var oldW = document.getElementById('dsh-ios-stretch-fix');
                if (oldW && oldW.parentNode) oldW.parentNode.removeChild(oldW);
                return;
              }
              if (__dshHasOk) { refreshStretchFixCss(); return; }   // 主路径：纯 CSS
              fixStretchedControlsFallback();                        // 兜底：老 JS 判定
            } catch (e) {}
          }
          function scheduleStretchFix() {
            // 官方 CSS 可能晚于 documentStart 注入（hydration 后才 append），
            // 故 DOMContentLoaded 后补几拍；稳态由 applySidebarInset（MutationObserver 驱动）兜底。
            var step = function (i) {
              if (i > 3) return;
              setTimeout(function () {
                try { fixStretchedControls(); } catch (e) {}
                step(i + 1);
              }, i === 0 ? 120 : (i === 1 ? 600 : 1400));
            };
            step(0);
          }
          try {
            if (document.readyState === 'loading') {
              document.addEventListener('DOMContentLoaded', scheduleStretchFix);
            } else {
              scheduleStretchFix();
            }
          } catch (e) {}
          // ===== 🔴 v1.0.124：会话框底部按钮「圆圈 / 方框 / +号」垂直对齐校准 =====
          //   老总：「以前版本修改了的按钮（圆圈，方框，+号）不居中问题又出现了」。
          //   两层原因：
          //   ① 旧修复写的是 .uWtHQG_add 这类 CSS Module 哈希类名，DSH 换版后命中数=0（已换 CSS 修掉）；
          //   ② 就算图标自身居中了，按钮之间仍然错位：实测 DSH 的原生行容器 padding 是
          //      「上 2 / 下 6」，而发送大圆按钮（34px）是贴行顶锚定的，小按钮（28px）是按内容区
          //      居中的 → 两者中心恒定差 2px，肉眼就是「圆圈比 + 号高一点」。
          //   这里用纯视觉位移 translateY 校准：目标中心取本行所有按钮中心的中位数，
          //   逐个把偏差补平。幂等（偏差 < 0.5px 就撤掉 transform，不再动），
          //   不做任何布局改动，也不写死任何像素（换版/换机型自适应）。
          function alignComposerButtons() {
            // 🔴 v1.0.131(94)：**本函数已停用（保留空壳防调用点报错）**。
            //   老总 2026-10-23 12:33 最后强调：「会话框底原生的 + 完全权限 和
            //   模型选择按钮。不是悬浮，是和会话框一体的。」
            //
            //   本函数原本给 composerStack 里所有 button 写
            //   `transform: translateY(±Npx) !important` 去强行把中线拉齐 ——
            //   **这一掰就把原生按钮掰出了官方基线**，视觉上像浮在会话框上面，
            //   而不是长在会话框里。这正是老总说的「不是悬浮」。
            //
            //   现在插件已全部搬出会话框（胶囊进 tab 栏，见 shim_27 / 插件 v1.3.0 与 v1.6.0），
            //   底排只剩 `+ / 完全权限 / 模型选择 / 语音 / 齿轮 / 发送` 六个原生按钮，
            //   官方 flex 本来就把它们排成一行 —— 不需要、也**不允许** App 侧再动一个像素。
            return;
          }
          /* 🔴 v1.0.127：composer 底排按钮「越界钳制」——通用兜底，不依赖任何哈希类名。
             CSS 那条（button[aria-label*="选择模型"]）只管模型选择器这一种；
             这里按几何判据兜住未来变体：composerStack 里任何 button 只要右缘越过
             父容器右缘 >1px 且父容器不是横向滚动容器 → max-width:100% 钳回父宽。
             与 fixOverlayOverflow 同一哲学：不做单点补丁，做通用钳制，DSH 换版不复发。

             🔴 v1.0.131(91) 复核：曾一度停用（怀疑它是真机错乱元凶之一），实测证明它是
               防挤爆的最后安全网 —— 375 窄屏撬爆用例（撤回/重优 两个 60px 硬宽按钮）靠它
               把越界按钮 max-width 钳回才不顶出屏幕。它只在「已经越界」时动手（幂等），
               不越界绝不碰元素，不是布局错乱的来源（真凶是 po 胶囊 transform 搬位 +
               standardControls padding-right:48px + nowrap，三处已在(91)拆除）。→ 恢复。 */
          function fixComposerClamp() {
            try {
              var host = document.querySelector('[class*=\"composerStack\"]');
              if (!host) return;
              var bs = host.querySelectorAll('button, [role=\"button\"]');
              for (var i = 0; i < bs.length; i++) {
                var b = bs[i];
                var par = b.parentElement;
                if (!par || par === host) continue;
                var pq = par.getBoundingClientRect();
                var bq = b.getBoundingClientRect();
                if (bq.width < 20 || pq.width < 20) continue;
                if (bq.right <= pq.right + 1) continue;   // 没越界，不动（天然幂等）
                var pcs = null;
                try { pcs = getComputedStyle(par); } catch (e2) { continue; }
                if (pcs.overflowX === 'auto' || pcs.overflowX === 'scroll') continue; // 滚动容器是设计意图
                b.style.setProperty('max-width', '100%', 'important');
                b.style.setProperty('min-width', '0', 'important');
                b.style.setProperty('box-sizing', 'border-box', 'important');
                var spans = b.querySelectorAll('span');
                for (var k = 0; k < spans.length; k++) {
                  var scs = null;
                  try { scs = getComputedStyle(spans[k]); } catch (e3) { continue; }
                  if (scs.display === 'none') continue;
                  spans[k].style.setProperty('min-width', '0', 'important');
                  spans[k].style.setProperty('overflow', 'hidden', 'important');
                  spans[k].style.setProperty('text-overflow', 'ellipsis', 'important');
                  spans[k].style.setProperty('white-space', 'nowrap', 'important');
                }
                var svgs = b.querySelectorAll('svg');
                for (var m = 0; m < svgs.length; m++) svgs[m].style.setProperty('flex', '0 0 auto', 'important');
              }
            } catch (e) {}
          }
          // 🔴 R61（v2.1.13）：移动端插件悬浮面板/Dock/弹窗/浮动卡片防出屏通用几何与属性双通道钳制
          // 老总报障：顶栏点击插件 dsh purge，弹出页面超出屏幕范围（顶栏插入状态栏、
          // 左右出血、底栏不可见不可滚），其他类似插件也要做这种预防，禁止任何卡片内容溢出屏幕。
          // 解法：双通道兜底：
          // 1. 语义选择器遍历：包含已知与通配插件卡片/面板/Dock；
          // 2. 几何全局动态扫描：在移动端，任何非抽屉、非输入框、非顶栏的 fixed/absolute 浮动元素，
          //    若其宽度超屏、或左右超出、或侵入状态栏顶部、或底部超出视口，一律自动钳制回安全视口，
          //    并把内部滚动容器设为可平滑滚动，坚决杜绝任何卡片与内容被物理截断！
          function fixFloatingPluginDocks() {
            try {
              var vw = window.innerWidth || 430;
              var vh = window.innerHeight || 932;
              if (vw > 1023) return;
              var sb = (typeof window.__dshNativeStatusBar === 'number' && window.__dshNativeStatusBar > 0)
                ? window.__dshNativeStatusBar
                : (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-statusbar')) || 54);
              var topSafe = Math.max(60, sb + 12);
              var bottomSafe = 24;

              function bindCardClose(card) {
                if (!card || card.nodeType !== 1) return;
                if (card.querySelector('.dsh-floating-card-close')) return;

                var closeBtn = document.createElement('button');
                closeBtn.className = 'dsh-floating-card-close';
                closeBtn.type = 'button';
                closeBtn.setAttribute('aria-label', '关闭');
                closeBtn.innerHTML = '✕';

                function handleCardDismiss(e) {
                  if (e) {
                    try { e.preventDefault(); } catch(eP) {}
                    try { e.stopPropagation(); } catch(eS) {}
                  }
                  // 1. 触发卡片自带的“收起/关闭”按钮
                  var innerClose = card.querySelector('.dshp-dock-head button, button[aria-label*="关"], button[aria-label*="close" i], [class*="close"], [data-action*="close"]');
                  if (innerClose && innerClose !== closeBtn && typeof innerClose.click === 'function') {
                    try { innerClose.click(); } catch(eClk) {}
                  }
                  // 2. 触发顶栏的对应开关按钮（R64：按标题匹配芯片，禁盲目点第一个 .on 关错面板）
                  try {
                    var onChips = document.querySelectorAll('.dshp-tab-btn.on, .dshp-hero-chip button.on');
                    var headB2 = card.querySelector('.dshp-dock-head b, .dshp-dock-head strong');
                    var tt2 = headB2 ? (headB2.textContent || '').trim() : '';
                    var chipHit = null;
                    for (var ci3 = 0; ci3 < onChips.length; ci3++) {
                      var ct3 = (onChips[ci3].textContent || '').trim();
                      if (tt2 && ct3 && (ct3 === tt2 || ct3.indexOf(tt2) !== -1 || tt2.indexOf(ct3) !== -1)) { chipHit = onChips[ci3]; break; }
                    }
                    if (!chipHit && card.classList.contains('dshp-dock') && onChips.length === 1) chipHit = onChips[0];
                    if (chipHit && typeof chipHit.click === 'function') chipHit.click();
                  } catch(eTop) {}
                  // 3. 强制隐藏当前卡片及所属遮罩
                  card.style.setProperty('display', 'none', 'important');
                  card.setAttribute('data-open', '0');
                  card.setAttribute('data-hide', '1');
                  card.classList.add('dsh-closed-card');
                  var pMask = card.closest('[class*="overlayLayer"], .dshp-auth-mask, [class*="modalMask"]');
                  if (pMask && pMask !== document.body) {
                    pMask.style.setProperty('display', 'none', 'important');
                    pMask.setAttribute('data-open', '0');
                    pMask.setAttribute('data-dsh-closed', '1');
                  }
                }

                closeBtn.addEventListener('click', handleCardDismiss, true);
                closeBtn.addEventListener('touchend', handleCardDismiss, true);

                var headEl = card.querySelector('.dshp-dock-head, [class*="dock-head"]');
                if (headEl && headEl.parentNode === card) {
                  headEl.appendChild(closeBtn);
                } else {
                  card.appendChild(closeBtn);
                }
              }

              // 🔴 R64(v2.1.17)：重开即清标记 —— ✕ 关闭写入的 dsh-closed-card/data-hide/内联 display
              //   必须在插件重新打开时清除，否则常驻挂载型面板会「关了打不开、刷新才恢复」。
              //   重开信号：① React 把 data-open 翻回 '1'；② 顶栏同标题芯片重新处于 .on。
              function chipOnForTitle(card) {
                try {
                  var headB = card.querySelector('.dshp-dock-head b, .dshp-dock-head strong');
                  var tt = headB ? (headB.textContent || '').trim() : '';
                  if (!tt) return false;
                  var chips = document.querySelectorAll('.dshp-tab-btn.on, .dshp-hero-chip button.on');
                  for (var ci2 = 0; ci2 < chips.length; ci2++) {
                    var ct = (chips[ci2].textContent || '').trim();
                    if (ct && (ct === tt || ct.indexOf(tt) !== -1 || tt.indexOf(ct) !== -1)) return true;
                  }
                } catch (eCh2) {}
                return false;
              }
              function clearCloseMarkers(el) {
                try {
                  el.classList.remove('dsh-closed-card');
                  el.removeAttribute('data-hide');
                  el.removeAttribute('data-dsh-closed');
                  el.style.removeProperty('display');
                  var mk = el.closest ? el.closest('[data-dsh-closed="1"]') : null;
                  if (mk && mk !== el && mk !== document.body) {
                    mk.style.removeProperty('display');
                    mk.removeAttribute('data-dsh-closed');
                  }
                } catch (eCl2) {}
              }
              function reopenSignal(el) {
                try {
                  if (el.getAttribute('data-open') === '1') return true;
                  if (el.classList.contains('dshp-dock') && chipOnForTitle(el)) return true;
                } catch (eRs2) {}
                return false;
              }

              // 通道一：选择器定向收拢（只针对根面板，绝不匹配任何内部子节点）
              var docks = document.querySelectorAll('.dshp-dock, .aYQbCq_panel, [class*="ActivityPanel_panel"], [class*="activityPanel"], [data-plugin-dock], [data-plugin-panel], [data-agent-teams-panel]');
              for (var i = 0; i < docks.length; i++) {
                var d = docks[i];
                if (!d || d.nodeType !== 1) continue;
                if ((d.classList.contains('dsh-closed-card') || d.getAttribute('data-hide') === '1') && reopenSignal(d)) {
                  clearCloseMarkers(d);
                } else if (d.getAttribute('data-open') === '0' || d.getAttribute('data-hide') === '1' || d.classList.contains('dsh-closed-card')) {
                  d.style.setProperty('display', 'none', 'important');
                  continue;
                }
                var dcs = null;
                try { dcs = getComputedStyle(d); } catch (eCs) { continue; }
                if (dcs.display === 'none' || dcs.visibility === 'hidden') continue;

                d.style.setProperty('position', 'fixed', 'important');
                d.style.setProperty('top', topSafe + 'px', 'important');
                d.style.setProperty('bottom', 'auto', 'important');
                d.style.setProperty('left', '10px', 'important');
                d.style.setProperty('right', '10px', 'important');
                d.style.setProperty('width', 'auto', 'important');
                d.style.setProperty('max-width', (vw - 20) + 'px', 'important');
                d.style.setProperty('min-width', '0', 'important');
                d.style.setProperty('height', 'auto', 'important');
                d.style.setProperty('max-height', (vh - topSafe - bottomSafe) + 'px', 'important');
                d.style.setProperty('margin', '0 auto', 'important');
                d.style.setProperty('transform', 'none', 'important');
                d.style.setProperty('box-sizing', 'border-box', 'important');
                d.style.setProperty('border-radius', '14px', 'important');
                d.style.setProperty('overflow', 'hidden', 'important');
                d.style.setProperty('z-index', '10050', 'important');

                var bodies = d.querySelectorAll('.dshp-dock-body, .aYQbCq_body, [class*="aYQbCq_body"]');
                for (var b = 0; b < bodies.length; b++) {
                  var bd = bodies[b];
                  bd.style.setProperty('overflow-y', 'auto', 'important');
                  bd.style.setProperty('-webkit-overflow-scrolling', 'touch', 'important');
                  bd.style.setProperty('overscroll-behavior', 'contain', 'important');
                  bd.style.setProperty('flex', '1 1 auto', 'important');
                  bd.style.setProperty('min-height', '0', 'important');
                }

                var panels = d.querySelectorAll('.dshp-panel, .dshp-root');
                for (var p = 0; p < panels.length; p++) {
                  var pn = panels[p];
                  pn.style.setProperty('max-height', 'none', 'important');
                  pn.style.setProperty('overflow-y', 'visible', 'important');
                }

                bindCardClose(d);

                var resizers = d.querySelectorAll('.dshp-dock-resize, .dshp-dock-resize-l, .dshp-dock-resize-r, .dshp-dock-resize-b, [class*="dock-resize"]');
                for (var r = 0; r < resizers.length; r++) {
                  resizers[r].style.setProperty('display', 'none', 'important');
                }
              }

              // 通道二：全屏浮动卡片/面板几何防出屏巡检（排除子面板与普通卡片）
              try {
                var candidates = document.querySelectorAll('[class*="overlayLayer"] > div, body > div > [class*="card"]:not([class*="composerStack"] *), [data-dockkit-surface]');
                for (var cIdx = 0; cIdx < candidates.length; cIdx++) {
                  var cand = candidates[cIdx];
                  if (!cand || cand.nodeType !== 1) continue;
                  if ((cand.classList.contains('dsh-closed-card') || cand.getAttribute('data-hide') === '1') && reopenSignal(cand)) {
                    clearCloseMarkers(cand);
                  } else if (cand.getAttribute('data-open') === '0' || cand.getAttribute('data-hide') === '1' || cand.classList.contains('dsh-closed-card')) {
                    cand.style.setProperty('display', 'none', 'important');
                    continue;
                  }
                  if (cand.closest && (cand.closest('.dshp-dock') || cand.closest('[class*="sidebarCol"]') || cand.closest('[class*="rightbarCol"]') || cand.closest('[data-sidebar-right-open]') || cand.closest('[class*="composerStack"]') || cand.closest('[class*="header"]'))) continue;
                  if (cand.getAttribute('role') === 'dialog' && cand.querySelector('img')) continue;
                  var ccs = null;
                  try { ccs = getComputedStyle(cand); } catch (eCc) { continue; }
                  if (ccs.display === 'none' || ccs.visibility === 'hidden') continue;
                  if (ccs.position !== 'fixed' && ccs.position !== 'absolute') continue;

                  var cr = cand.getBoundingClientRect();
                  if (cr.top < topSafe && cr.height > 100 && cr.width > 200) {
                    cand.style.setProperty('top', topSafe + 'px', 'important');
                  }
                  if (cr.right > vw || cr.left < 0 || cr.width > vw) {
                    cand.style.setProperty('left', '10px', 'important');
                    cand.style.setProperty('right', '10px', 'important');
                    cand.style.setProperty('width', 'auto', 'important');
                    cand.style.setProperty('max-width', (vw - 20) + 'px', 'important');
                    cand.style.setProperty('box-sizing', 'border-box', 'important');
                  }
                  cand.style.setProperty('bottom', 'auto', 'important');
                  cand.style.setProperty('max-height', (vh - topSafe - bottomSafe) + 'px', 'important');

                  bindCardClose(cand);
                }
              } catch (eCand) {}

              // 保护会话框卡片：如果 dshp-rewind 被误插入卡片内，自动搬迁至 dock 流
              try {
                var cardEl = document.querySelector('[class*="composerStack"] [class*="_card"]');
                if (cardEl) {
                  var rws = cardEl.querySelectorAll('.dshp-rewind, [class*="dshp-rewind"]');
                  for (var ri = 0; ri < rws.length; ri++) {
                    var rwEl = rws[ri];
                    var wrap = (rwEl.closest && rwEl.closest('.dshp-rewind-wrap')) || rwEl;
                    var dockEl = document.querySelector('[class*="composerStack"] [class*="dock"]');
                    if (dockEl && !dockEl.contains(wrap)) {
                      dockEl.appendChild(wrap);
                    }
                  }
                }
              } catch (eRw) {}
            } catch (e) {}
          }
          function guardPeakAlert() {
            try {
              var alerts = document.querySelectorAll('.cm-peak-alert');
              if (!alerts.length) return;
              var sb = document.querySelector('[class*="sidebarCol"]');
              var open = false;
              if (sb) {
                var q = sb.getBoundingClientRect();
                open = (q.x > -60 && q.width > 120 && q.height > 200);
              }
              for (var i = 0; i < alerts.length; i++) {
                var el = alerts[i];
                if (open) el.style.setProperty('display', 'none', 'important');
                else if (el.style.getPropertyValue('display') === 'none') el.style.removeProperty('display');
              }
            } catch (e) {}
          }
          /* 🔴 v1.0.125：非会话页（插件页 / 设置页等）左上角 fixed「打开目录」按钮与页面自己的
             页头（g9WTEG_pageHead，语义锚 [class*="pageHead"]）相撞 —— 实测（430x932 暗色，
             抽屉关闭，triage6_1020.js）：
               fab   = (14..52, 42..80) z=99 position:fixed
               h1    = (36..190, 42..70)「插件」
             两矩形在 x36..52 相交 → 按钮压住标题；更狠的是 elementFromPoint 在 fab 中心
             命中的是 pageHead 本身（isFab=false）→ **按钮被页头盖住，点不动**。
             官方桌面版没这个问题（侧栏常驻，标题跟在侧栏右边）。
             修法与桌面版对齐：页头标题整体右移 56px 给 fab 让位（padding-left），
             同时把 fab 的 z-index 抬到页头之上，保证可点。不相交时全部还原（幂等，不污染会话页）。 */
          function fixPageHeadFab() {
            try {
              /* 🔴 作用域铁律：本函数与 setP/num/sbHeight 隔着一个 IIFE 边界（4154 行），
                 绝不能直接调它们 —— ReferenceError 会被 try/catch 静默吞掉，
                 实测表现为「函数每 3 秒都跑、却什么都没写进去」。全部自包含。 */
              var setPI = function (el, prop, val) { try { el.style.setProperty(prop, val, 'important'); } catch (e) {} };
              var ph = document.querySelector('[class*="pageHead"]');
              if (!ph) return;
              var fab = null;
              var cands = document.querySelectorAll('button');
              for (var i = 0; i < cands.length; i++) {
                var b = cands[i];
                var cs = getComputedStyle(b);
                if (cs.position !== 'fixed' || cs.display === 'none' || cs.visibility === 'hidden') continue;
                var q = b.getBoundingClientRect();
                if (q.width < 10 || q.height < 10 || q.x > 100 || q.y > 220) continue;
                var lb = b.getAttribute('aria-label') || '';
                if (lb.indexOf('目录') >= 0 || lb.indexOf('侧边栏') >= 0) { fab = b; break; }
              }
              if (!fab) { if (ph.style.paddingLeft) ph.style.removeProperty('padding-left'); return; }
              var fq = fab.getBoundingClientRect(), pq = ph.getBoundingClientRect();
              var overlap = !(fq.right < pq.x + 4 || fq.x > pq.right - 4 || fq.bottom < pq.y + 4 || fq.y > pq.bottom - 4);
              if (overlap) {
                setPI(ph, 'padding-left', '56px');
                /* 🔴 fab 点不动的真凶（实测 diag_z.js）：fab 挂在 MnhYfG_overlayLayer（z=20）里，
                   它自己的 z=1000 被关在这个 stacking context 内出不来；而 pageHead z=999
                   直接参与根 context → 20 < 999，pageHead 永远盖住 fab。
                   抬 fab 没用，必须把 pageHead 降到 overlayLayer(20) 之下。
                   pageHead 只需要盖住滚动内容（z=auto），19 足够；overlayLayer 里的浮层
                   （fab、弹出菜单）本来就设计在页头之上 —— 这正是官方桌面版的层序。 */
                setPI(ph, 'z-index', '19');
              } else {
                if (ph.style.paddingLeft) ph.style.removeProperty('padding-left');
                if (ph.style.zIndex) ph.style.removeProperty('z-index');
              }
            } catch (e) {}
          }
          /* 🔴 v1.0.125：顶栏兜底硬钳制。fixTop() 只在找到 <header> 时才清
             [data-mobile-nav="frame"] 的 padding-top（DSH 官方塞的是 env(safe-area-inset-top)，
             真机 59px）—— 一旦某类页面没有 header（DSH 换版随时可能出现），59px 就没人清，
             整页内容连同左上角按钮一起下坠 59px，表现就是「顶栏离状态栏一大截、按钮压标题」
             （老总 2026-10-20 截图实测：标题 y≈122，正常应 ≈47，差值正好 59）。
             这里与 fixTop 解耦：只要有 frame 就清 padding，有 centerCol 就把列顶硬校到
             want = 状态栏高 - 2 - TOP_SHIFT。公式是绝对值（幂等），谁来都不会越校越偏。 */
          // 🔴 v1.0.131(94)：顶栏「标题 × 右侧模块」防重叠。
          //   纯 CSS 拿不到右侧模块宽度（「智能体团队」「任务运行中」徽标宽度随状态变化，
          //   且被强制 min-width:max-content 不许收缩），只能实测后写进 CSS 变量，
          //   由 [class*="crumbs"] 的 right / max-width 消费。JS 死时 CSS 里 96px 兜底。
          /* 🔴 R32b（v1.0.132(102)）：标题预留「单一真值」化 —— 胶囊在场时预留只由
             恒定车位算术决定（右缘 hw-102、冻结宽度 window.__dshJobsW），其余一切
             实时矩形候选（utilities 流内瞬时态等）全不采信。
             老总 2026-10-24 双截图实锤：后台任务运行期间标题在「只剩省略号 / 展开完全」
             两态间高频横跳。根因：DSH 流式输出每 ~300ms 重渲染一次，胶囊 wrapper 被打回
             流内一帧（内联样式清零），当拍 utilities 实测矩形被瞬时态污染（430 档量出
             378px→顶格 298，标题只剩 62px），下一拍 shim 冻回绝对定位又量回 249px ——
             两个值逐拍互写。探针 _probe_r33_flicker.js 节点级重挂载复现（62↔111px 翻转）。
             曾经试过「预留变小须双拍确认」的防抖——实测持续流式下瞬时值反复出现会把
             确认计数反复清零，防抖失效甚至把坏值锁死，故废弃，改为上面的单一真值方案。 */
          function fixHeaderFit() {
            try {
              var row = document.querySelector('[data-phase] header [class*="titleRow"]');
              if (row === null) return;
              var rb = row.getBoundingClientRect();
              if (!(rb.width > 0)) return;
              var right = 0;
              var hdr = row.closest ? row.closest('header') : null;
              if (!hdr) hdr = document.querySelector('header');
              var jb2 = (hdr !== null) ? hdr.querySelector('button[aria-label*="后台任务"]') : null;
              var jobsW = (jb2 !== null || (window.__dshJobsW || 0) > 0) ? (parseFloat(window.__dshJobsW) || 0) : 0;
              if (jb2 !== null && jobsW > 10) {
                /* 胶囊在场：单一真值 = 恒定车位算术（含 8px 安全间隙）。
                   车位右缘恒定 hw-102、冻结宽度 jobsW → 左缘 = hw-102-jw 是恒等式，
                   与流内/绝对定位状态、React 重挂载、流式输出完全无关 → 预留天然稳定。
                   输入先取整：重挂载瞬时帧的 rb.right/hw2 带 2~3px 亚像素漂移，
                   不取整会被 ceil 放大成 3px 的可见抖动（探针实测 249↔252）。 */
                var hw2 = Math.round(hdr.getBoundingClientRect().width);
                if (hw2 > 100) {
                  right = (Math.round(rb.right) - (hw2 - 102 - jobsW)) + 8;
                }
              } else {
                /* 无胶囊（jobsW≤10 视为无）：流内候选 + 团队/徽标 wrapper 实测（R32 逻辑）。
                   utilities 只在无胶囊时采信 —— 它就是胶囊的父容器，胶囊在场时其流内
                   矩形被瞬时态污染，是横跳的唯一直接来源。 */
                var cands = [];
                var utils = row.querySelector('[class*="headerUtilities"]');
                if (utils !== null) cands.push(utils);
                var acts = row.querySelector('[class*="headerActions"]');
                if (acts !== null) cands.push(acts);
                if (hdr !== null) {
                  var tb2 = hdr.querySelector('button[aria-label*="智能体团队"]');
                  if (tb2 !== null && tb2.parentElement !== null && tb2.parentElement !== acts) cands.push(tb2.parentElement);
                  var bb2 = hdr.querySelector('button[aria-label*="子智能体"]');
                  if (bb2 !== null && bb2.parentElement !== null) cands.push(bb2.parentElement);
                }
                for (var ci = 0; ci < cands.length; ci++) {
                  try {
                    /* 🔴 R32c：流内矩形一律不采信，只认已被 moveAgentBadge 冻结的
                       绝对定位态。老总双截图（10:39:53/55，无胶囊+流式输出）实锤第二个
                       横跳源：React 重挂载把 headerActions 打回流内、被流式内容挤压到
                       左端（left≈124 → 预留顶格 298 → 标题只剩「老总...」），下一拍冻回
                       又展完。流内帧 right=0 → 过渡态守卫沿用上次值，横跳死。 */
                    var cpos = getComputedStyle(cands[ci]).position;
                    if (cpos !== 'absolute') continue;
                    var cb = cands[ci].getBoundingClientRect();
                    if (cb.width > 0 && cb.left > rb.left + 40) {
                      var cand = (rb.right - cb.left) + 8;   // 标题与右侧模块至少 8px 安全间隙
                      if (cand > right) right = cand;
                    }
                  } catch (ce) {}
                }
              }
              if (!(right > 0)) {
                /* 🔴 v1.0.131(95)：过渡态绝不回落到 96px。
                   切会话 / 打开新会话的瞬间，右侧模块（智能体团队、任务运行中）还没挂载，
                   量到的宽度是 0 —— 旧逻辑此时回落到 96px，于是标题先变宽、铺满顶栏，
                   等数据加载完右侧模块出现，标题又缩回 216px。
                   这就是老总看到的「加载几秒钟整体错位，加载完再跳回来」。
                   正确做法：读不到就**沿用上次值**，一个字节都不改。 */
                return;
              }
              // 🔴 右侧模块必须有上限：实测「智能体团队 + 任务运行中」在 393 下可占 181px。
              //   注意：右侧限宽不能与 --dsh-head-right 互相推导（会形成 14px 的死循环重叠，
              //   实测四档恒差 14px），所以右侧用独立的 30vw 上限（见 CSS）。
              //   🔴 R32：上限从 55vw 收紧为 vw-132 —— 胶囊固定车位右缘 hw-102、最宽 40vw，
              //   其左缘最深到 hw-102-40vw；预留必须能盖住它（vw-102-(40vw)+8 ≤ vw-132 恒成立），
              //   同时保证标题自身最少剩 ~70px 可用宽度，超出部分由标题省略号截断。
              var vw = window.innerWidth || 375;
              var cap = Math.round(vw - 132);
              if (right > cap) right = cap;
              if (right < 96) right = 96;   // 不低于历史预留，保持原有居中观感
              var vNum = Math.ceil(right);
              var root = document.documentElement;
              var cur = parseFloat(root.style.getPropertyValue('--dsh-head-right')) || 0;
              /* 🔴 R32b：≤2px 的残余亚像素抖动直接吞掉（标题宽变化 ≤2px，碰不到任何
                 字符截断边界）；真实状态变化（任务出现/结束 ≥20px）照常写入。
                 无条件写但等值/近值跳过 = 稳态零写入。曾试过「变小双拍确认」，
                 持续流式下瞬时值反复出现把确认计数反复清零，防抖失效甚至锁死坏值
                （探针实测 reserve 卡死 298），已废弃。 */
              if (Math.abs(vNum - cur) > 4 && root.style.getPropertyValue('--dsh-head-right') !== vNum + 'px') {
                root.style.setProperty('--dsh-head-right', vNum + 'px');
              }
            } catch (e) {}
          }

          function fixTopChrome() {
            try {
              /* 🔴 同上：跨 IIFE 边界，setP/num/sbHeight 一律不可用，全自包含。 */
              var setPI = function (el, prop, val) { try { el.style.setProperty(prop, val, 'important'); } catch (e) {} };
              /* 🔴 v1.0.126：遍历**所有** frame 清 padding——真机取证（老总 2026-10-20 会话页截图
                 像素对拍：tab 下划线 172pt vs 沙箱 113pt，差 58.6pt ≈ 恰好一个状态栏 59）
                 表明存在「清了又被 React 重挂载刷回」的拉锯，querySelector 只取第一个会漏。
                 dsh-anywhere 代理层的 env() padding（唯一源头）已删，这里是 App 侧兜底。 */
              var frames = document.querySelectorAll('[data-mobile-nav="frame"]');
              for (var fi = 0; fi < frames.length; fi++) {
                var fpt = '0px';
                try { fpt = getComputedStyle(frames[fi]).paddingTop; } catch (e2) {}
                if (fpt !== '0px') setPI(frames[fi], 'padding-top', '0px');
              }
              var col = document.querySelector('[class*="centerCol"]');
              if (!col) return;
              /* 🔴 v1.0.128 页面隔离：centerCol 必须住在 DSH 移动框架里才动手。
                 WorkBuddy 等其它 React 应用若恰好有同名语义类，绝不能被我们推移
                 （真机实锤：fixTop 在 WorkBuddy 页做手术 → 子任务面板与标题重叠）。 */
              var inFrame = null;
              try { inFrame = col.closest ? col.closest('[data-mobile-nav="frame"]') : null; } catch (e6) {}
              if (!inFrame) return;
              var sb = parseFloat(window.__dshNativeStatusBar);
              if (!(sb > 0)) {
                /* 🔴 v1.0.128：优先读原生专属变量 --dsh-sb-native；DSH 自己会写
                   --dsh-statusbar 且偏大（实测 75），直接用它会把目标带偏低估。 */
                var v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-sb-native'));
                if (!(v > 0)) v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-statusbar'));
                sb = v > 0 ? v : 59;
              }
              var shift = (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 18;
              var want = sb - 2 - shift;
              /* 🔴 v1.0.131(96) 增量补偿稳态 —— 根治「上滑/切会话/读旧会话整页错位几秒再跳回」。
                 (95) 的修法是「目标值 want 没变就 return」，但 want = sb-2-shift 是常数，
                 条件恒真 → 短路永久命中 → 把加载中途测到的那一帧永久锁死：
                 实测 94 顶栏在 y=27（正确），95 被锁死在 y=-12（缩进状态栏，反而更糟）。
                 (94) 的修法是每轮「清 margin → 重测 → 再写」，清与写之间必然存在一帧
                 没有 margin 的裸奔状态，上滑/切会话高频触发时就是肉眼可见的整页上下跳。
                 (96) 两头都不要：不清任何属性，只读当前实测位置，在现有 margin 之上补残差。
                 天然位置加载中是 39、加载完是 0 都无所谓 —— 实测 top 恒等于 want，
                 既不裸奔跳变，也不锁死错位。 */
              var cur = col.getBoundingClientRect().top;
              if (!(cur > -600 && cur < 1200)) return;
              var curMt = parseFloat(col.style.marginTop);
              if (!(curMt > -600 && curMt < 1200)) curMt = 0;
              var target = curMt + (want - cur);
              /* 已经对齐 → 一个属性都不碰（稳态零写入，杜绝清-量-写那一帧跳变） */
              if (Math.abs(target - curMt) <= 0.5) {
                window.__dshMtWant = want;
                if (col.dataset) col.dataset.dshMt = '1';
                return;
              }
              setPI(col, 'margin-top', target + 'px');
              window.__dshMtWant = want;
              if (col.dataset) col.dataset.dshMt = '1';
            } catch (e) {}
          }
          /* 🔴 v1.0.126（老总 2026-10-20：「打开插件按钮，侧边栏和返回按钮还是遮挡」）：
             插件**详情**页没有 <header> 也没有 pageHead（实测 hdrTop=null），fixTop /
             fixPageHeadFab 在这类页面全部提前 return → 整页零修复。
             实测铁证（430x932 模拟 env=59）：返回行（aria-label="返回插件"，全宽
             x=24..406, y=67..83）与 [data-mobile-nav="fab"]（fixed x=14..52, y=47..85）
             重叠 28x16 —— fab 正好盖住返回箭头左半。
             修法：fab 是浮动按钮，把它垂直下移到该行下方 8px（只动 fab 一个元素的内联
             top，不碰 DSH 文档流）；列表页 fab 与 pageHead 标题并排、不与全宽行重叠，
             完全不受影响。内联 !important 压过代理层样式表的 top: calc(env()+12px)。 */
          function fixFabRows() {
            try {
              var setPI = function (el, prop, val) { try { el.style.setProperty(prop, val, 'important'); } catch (e) {} };
              var fab = document.querySelector('[data-mobile-nav="fab"]');
              if (!fab) return;
              var cs = null;
              try { cs = getComputedStyle(fab); } catch (e1) { return; }
              if (cs.display === 'none' || cs.visibility === 'hidden' || cs.position !== 'fixed') return;
              var fq = fab.getBoundingClientRect();
              if (fq.width < 8 || fq.y > 220) return;
              var rows = document.querySelectorAll('button, [role="button"], a');
              for (var i = 0; i < rows.length; i++) {
                var el = rows[i];
                var ecs = null;
                try { ecs = getComputedStyle(el); } catch (e4) { continue; }
                if (ecs.display === 'none' || ecs.visibility === 'hidden' || ecs.position === 'fixed') continue;
                var q = el.getBoundingClientRect();
                if (q.width < 200 || q.left > 60 || q.y > 220) continue;
                var ox = Math.min(fq.right, q.right) - Math.max(fq.x, q.x);
                var oy = Math.min(fq.bottom, q.bottom) - Math.max(fq.y, q.y);
                if (ox > 6 && oy > 6) {
                  setPI(fab, 'top', (q.bottom + 8) + 'px');
                  return;
                }
              }
            } catch (e) {}
          }
          
function applySidebarInset() {
            ensureSidebarOverlay();
            try { tightenRightPanelTop(); } catch (e) {}
            try { restorePageHeadHeight(); } catch (e) {}
            try { alignComposerButtons(); } catch (e) {}
            try { fixComposerClamp(); } catch (e) {}   // v1.0.127 底排按钮越界钳制
            try { guardPeakAlert(); } catch (e) {}
            try { fixPageHeadFab(); } catch (e) {}
            try { fixHeaderFit(); } catch (e) {}   // v1.0.131(94) 顶栏标题 × 右侧模块防重叠
            try { fixTopChrome(); } catch (e) {}
            try { fixFabRows(); } catch (e) {}
            try { fixOverlayOverflow(); } catch (e) {}
            try { fixFloatingPluginDocks(); } catch (e) {}
            try { if (window.__dshMobilePolishRun) window.__dshMobilePolishRun(); } catch (e) {}
            // 🔴 v1.0.123：出血钳制不能只靠 MutationObserver 驱动 —— 页面静止不变化时
            //   一次都不会再跑，刚进页面那一下的出血就一直留在屏幕上（老总看到的就是这个）。
            //   装一个 3 秒兜底定时器（只装一次），保证任何静态页面也会收敛。
            try {
              if (!window.__dshBleedT) {
                window.__dshBleedT = setInterval(function () {
                  try { guardPeakAlert(); } catch (e) {}
                  try { fixPageHeadFab(); } catch (e) {}
                  try { fixHeaderFit(); } catch (e) {}
                  try { fixTopChrome(); } catch (e) {}
                  try { fixFabRows(); } catch (e) {}
                  try { fixComposerClamp(); } catch (e) {}
                  try { fixOverlayOverflow(); } catch (e) {}
                  try { fixFloatingPluginDocks(); } catch (e) {}
                }, 3000);
              }
            } catch (e) {}
            try { fixStretchedControls(); } catch (e) {}   // v1.0.115 通用：行内控件被通栏
            // 🔴 v1.0.110 性能：优先读原生下发的缓存值 window.__dshNativeStatusBar，
            //   避免在 MutationObserver 回调（流式输出时每 300ms 一次）里调 getComputedStyle
            //   —— 那会强制样式重算，属老总明令禁止的「注入层拖慢页面」。
            var h = (typeof window.__dshNativeStatusBar === 'number') ? window.__dshNativeStatusBar
                  : parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-statusbar'));
            if (!(h > 0)) return;
            // 🔴 v1.0.110 修一个隐患：这里原先是 `(h + 6)`，**没有扣减 __dshTopShift**。
            //   __dshSetStatusBar 写的是 `h + 6 - shift`，而本函数在 DOMContentLoaded / 观察器
            //   回调里也会跑，一旦跑在 __dshSetStatusBar 之后，就会用 `h + 6` 把正确值覆盖掉
            //   → 抽屉顶部比顶栏矮一整个 shift（v1.0.109 是 12pt，v1.0.110 是 24pt，v1.0.111 起是 18pt）。
            //   现在统一按 `h + 6 - shift` 写，并改用「读回内联值」判等（比 dataset 鲁棒：
            //   React 复用元素只改 style 时 dataset 残留、dataset 判等会漏写，而读回不会）。
            var shift = (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 0;
            var padTop = (typeof window.__dshNativeStatusBar === 'number' && window.__dshNativeStatusBar > 0)
              ? ((window.__dshNativeStatusBar + 6 + 14) + 'px')
              : ((h + 6 + 14) + 'px');
            var cols = document.querySelectorAll('[class*=\"sidebarCol\"], .CZPbNW_sidebarCol, [class*=\"rightbarCol\"], .CZPbNW_rightbarCol');
            for (var i = 0; i < cols.length; i++) {
              if (cols[i].style.getPropertyValue('padding-top') !== padTop ||
                  cols[i].style.getPropertyPriority('padding-top') !== 'important') {
                cols[i].style.setProperty('padding-top', padTop, 'important');
              }
            }
            var subCols = document.querySelectorAll('.dMHGga_session, .dMHGga_panel, .YdIzba_header');
            for (var si = 0; si < subCols.length; si++) {
              subCols[si].style.setProperty('padding-top', '0px', 'important');
            }
          }
          // ===== 🔴 v1.0.110 左侧抽屉宽度：缩到「现在宽度的 70%」（老总 2026-10-16）=====
          //   老总原话：「左侧侧边栏打开页面太宽了，缩到现在宽度的70%」。
          //   「现在的宽度」量测（老总真机截图 clipboard-...0cd2aa15.jpg，横向扫描 _hscan.cjs，
          //     y=1200px 与 y=1800px 两处一致）：右边界 x = 1081px = 360.3pt，占屏宽 430pt 的 83.8%。
          //   ⚠️ 为什么必须走内联 !important：我们样式表里本来就写着
          //     `[class*=\"sidebarCol\"] { width: 280px !important; }`，但实测**完全打不过 DSH**
          //     （沙箱 430x932 实测自然宽 374.5pt、max-width 395.6px=92%，命中规则只有我们那一条
          //      却不见效）—— DSH 原生规则的权重/来源更高。唯一稳压的办法就是运行时写内联 !important
          //     （和 shim_11 处理 fab 的 z-index 是同一套路）。
          //   取值：真机自然宽 360.3pt × 0.70 = 252.2 → 取 252px（= 屏宽的 58.6%）。
          //     用固定 px 而不是「自然宽 × 0.7」的动态算法，是为了**幂等**：每次写入都是同一个值，
          //     绝不可能像旧 fixBottom 那样「读回自己写的值再乘一次」把抽屉越缩越小。
          //     （换机型时按 252/430 的比例缩放即可，注释里给了换算依据。）
          //   幂等实现：只在「读回的内联值 ≠ 目标值」时才写（读内联属性不触发布局重算）。
          var DRAWER_W = 252;   // = 360.3pt(实测自然宽) × 0.70
          function applyDrawerWidth() {
            try {
              var els = document.querySelectorAll('[class*=\"sidebarCol\"], .CZPbNW_sidebarCol');
              for (var i = 0; i < els.length; i++) {
                var el = els[i];
                // v1.0.131 玩家兼容守卫：仅当抽屉是 overlay 定位（absolute/fixed）时才强制 252。
                //   旧版 DSH 前端（如 172.16.0.74）抽屉是 push 布局参与者（static）—— 强制 252
                //   会与原生宽打架，主内容被推出右屏裁 24pt（玩家截图实锤：侧栏 276=252+24
                //   padding，发送钮切半；Safari 无注入 300 自然宽一切正常，与 iOS 版本无关）。
                //   push 态一律跳过本轮保持原生宽；样式未加载时 position 暂为 static 同样跳过，
                //   下轮复判。新版前端抽屉 absolute 照旧收敛 252，行为零变化。
                var __dshDrawerPos = "";
                try { __dshDrawerPos = getComputedStyle(el).position; } catch (e) {}
                if (__dshDrawerPos !== "absolute" && __dshDrawerPos !== "fixed") continue;
                if (el.style.getPropertyValue('width') === DRAWER_W + 'px' &&
                    el.style.getPropertyPriority('width') === 'important') continue;
                el.style.setProperty('width', DRAWER_W + 'px', 'important');
                el.style.setProperty('min-width', DRAWER_W + 'px', 'important');
                el.style.setProperty('max-width', DRAWER_W + 'px', 'important');
                window.__dshDrawerW = DRAWER_W;
              }
            } catch (e) {}
          }
          function shiftTitleCluster() {
            try { applySidebarInset(); } catch (e) {}
            try { applyDrawerWidth(); } catch (e) {}
            // v1.0.104：绝不能再隐藏顶部首行（leading）——左右两个抽屉开关就住在里面，
            // 隐藏它等于把\"打开侧边栏/文件\"的入口一起干掉。纵向压缩交给 __dshLayoutFix 的负 margin。
            var rows = document.querySelectorAll('[class*=\"titleRow\"]');
            for (var i = 0; i < rows.length; i++) {
              var row = rows[i];
              var cluster = row.querySelector('[class*=\"titleCluster\"]');
              var header = row.closest('header') || row;
              var dir = header.querySelector('button[aria-label=\"打开目录\"], button[aria-label=\"收起目录\"], button[aria-label=\"打开侧边栏\"], button[aria-label=\"收起侧边栏\"]');
              // 目录按钮保持在顶栏左侧最前，不插入到 cluster 内部挤压标题与智能体团队
              if (dir && row && row.firstChild !== dir && dir.parentNode !== cluster) {
                row.insertBefore(dir, row.firstChild);
              }
              if (dir && dir.dataset.dshDirStyled !== '1') {
                dir.dataset.dshDirStyled = '1';
                dir.style.setProperty('margin-left', '0', 'important');
                dir.style.setProperty('margin-right', '6px', 'important');
                dir.style.setProperty('flex', 'none', 'important');
              }
              if (cluster && cluster.dataset.dshClusterStyled !== '1') {
                cluster.dataset.dshClusterStyled = '1';
                cluster.style.setProperty('flex', '1 1 auto', 'important');
                cluster.style.setProperty('width', 'auto', 'important');
                cluster.style.setProperty('padding-left', '0', 'important');
                cluster.style.setProperty('display', 'flex', 'important');
                cluster.style.setProperty('align-items', 'center', 'important');
                cluster.style.setProperty('justify-content', 'center', 'important');
                cluster.style.setProperty('margin', '0 auto', 'important');
                cluster.style.setProperty('gap', '6px', 'important');
              }
            }
            var stray = document.querySelectorAll('button[aria-label=\"打开侧边栏\"], button[aria-label=\"收起侧边栏\"]');
            for (var s = 0; s < stray.length; s++) {
              var off = stray[s].getBoundingClientRect().right < 0;
              var targetVis = off ? 'hidden' : '';
              if (stray[s].dataset.dshVis !== targetVis) {
                stray[s].dataset.dshVis = targetVis;
                stray[s].style.setProperty('visibility', targetVis, 'important');
              }
            }
            var filesBtns = document.querySelectorAll('[data-mobile-nav=\"files\"], button[aria-label=\"工作区文件\"], button[aria-label=\"文件浏览\"]');
            for (var f = 0; f < filesBtns.length; f++) {
              if (filesBtns[f].parentNode) filesBtns[f].parentNode.removeChild(filesBtns[f]);
            }
            // 确保右上角区域内只有唯一右侧抽屉开关，移除其它重叠子节点
            var corners = document.querySelectorAll('.ank0OG_headerCorner, [class*=\"headerCorner\"]');
            for (var c = 0; c < corners.length; c++) {
              var btns = corners[c].querySelectorAll('button');
              if (btns.length > 1) {
                for (var b = 0; b < btns.length - 1; b++) {
                  btns[b].style.setProperty('display', 'none', 'important');
                }
              }
            }
          }
          shiftTitleCluster();
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', shiftTitleCluster, { once: true });
          }

          // 🔴 v1.0.110 抽屉宽度/内边距的对外桥 + 持续兜底。
          //   本 IIFE 与后面那个「顶栏智能体修复」IIFE 是各自独立的闭包，后者访问不到
          //   applyDrawerWidth / applySidebarInset，所以在这里挂一个 window 入口给它调。
          //   另外补三种触发时机，覆盖 React 重建（会抹掉内联样式）：
          //     ① 观察器（由后面那个 IIFE 的 MutationObserver 驱动，见 __dshApplyDrawerWidth 调用）；
          //     ② 任意点击后 350ms（老总点 fab 展开抽屉，滑入动画约 300ms 完成）；
          //     ③ 60 秒内的低频兜底（1s × 60），确保冷启动阶段万无一失。
          // 🔴 R84（v2.2.12，桌面 hero 改版 rknsbt）：抽屉内容不得超列宽。桌面给抽屉内部件
          //   写死内联宽度（quietBars 实测 280px），塞进 App 钳制的 252px 抽屉列 → 出列 8px
          //   （闸门 [抽屉] 内部零出血 quietBars +8 实锤，裸页面无此宽度=桌面侧新行为）。
          //   🔴 两版方案踩坑记录：样式表规则先被页面 head 管理清掉（R85 遮罩同款病），
          //      改成样式表 max-width:100%!important 又被既有 398px!important 规则后序压住
          //      （同权重比顺序=互删互插温床）—— 最终形态=「内联 !important 直写」
          //      （内联 important 恒赢样式表 important，一次写稳、__dshFitMw 标记防churn），
          //      由 __dshApplyDrawerWidth 每次调用对超列子元素就地钳制 + 主拍脏标记驱动。
          function fitDrawerChildren() {
            try {
              var cols = document.querySelectorAll('[class*="sidebarCol"], [class*="rightbarCol"]');
              for (var ci = 0; ci < cols.length && ci < 3; ci++) {
                var col = cols[ci];
                var cr = col.getBoundingClientRect();
                if (!(cr.width > 40)) { continue; }
                var all = col.getElementsByTagName('*');
                var lim = Math.min(all.length, 220);
                for (var i = 0; i < lim; i++) {
                  var el = all[i];
                  var stAttr = el.getAttribute && el.getAttribute('style');
                  if (!stAttr || stAttr.indexOf('width') < 0) { continue; }
                  if (el.__dshFitMw === '1') { continue; }
                  var r = el.getBoundingClientRect();
                  if (r.width > cr.width + 0.5 && r.right > cr.right - 0.5) {
                    el.style.setProperty('max-width', '100%', 'important');
                    el.__dshFitMw = '1';
                  }
                }
              }
            } catch (eFd) {}
          }
          window.__dshApplyDrawerWidth = function () {
            try { applySidebarInset(); } catch (e) {}
            try { applyDrawerWidth(); } catch (e) {}
            try { fitDrawerChildren(); } catch (eFc) {}
          };
          try {
            if (window.__dshPoll) { window.__dshPoll(function () { try { window.__dshApplyDrawerWidth(); } catch (eDw) {} }, 800, true); }
          } catch (eDwP) {}
          try {
            document.addEventListener('click', function () {
              setTimeout(function () { try { window.__dshApplyDrawerWidth(); } catch (e) {} }, 350);
            }, true);
          } catch (e) {}
          (function drawerTicks() {
            var n = 0;
            var t = setInterval(function () {
              try { window.__dshApplyDrawerWidth(); } catch (e) {}
              if (++n >= 60) clearInterval(t);
            }, 1000);
          })();

          // v1.0.83：锁屏与后台切回毫秒级自愈支持 (搭配 dsh-anywhere)
          window.__dshFastResume = function () {
            try {
              // 触发一次合成点击与按键事件，打通挂起的微任务队列
              window.dispatchEvent(new Event('pageshow'));
              window.dispatchEvent(new Event('focus'));
              document.dispatchEvent(new Event('visibilitychange'));
            } catch (e) {}
          };
        })();

        // ===== v1.0.106 顶栏「智能体」按钮与标题重叠修复 =====
        // 实测（430x932 iPhone 视口 + 真机 UA，会话页）：DSH 官方把标题 .ank0OG_crumbs 绝对定位到
        // left:54px、横跨 256px（实测 x66~322），而左侧那排图标按钮排在 x56~180 ——
        // 标题直接把「1 个子智能体」徽标（容器仅 32px，内部文字实测 70px 溢出到 x35~105）
        // 和「智能体团队」按钮（x94~134）整排压住，视觉上一团糊。
        // 老总方案：标题不动；智能体按钮右移；「智能体」三个字隐藏。
        // 一律用内联 !important —— DSH 原生样式权重更高，写在 <style> 里打不过。
        (function () {
          if (window.__dshHeaderAgentFix) return;
          window.__dshHeaderAgentFix = 1;

          // 「智能体」三个字隐藏：顶栏动作区里那个 \"1 个子智能体\" 徽标，容器只有 32px，
          // 文字却要 70px → 溢出到标题底下。藏掉文字（保留徽标与其中箭头，不影响点击）。
          function hideAgentBadgeText() {
            try {
              var header = document.querySelector('header');
              if (!header) return;
              var acts = header.querySelector('[class*=\"headerActions\"]');
              if (!acts) return;
              var spans = acts.querySelectorAll('button > span');
              for (var i = 0; i < spans.length; i++) {
                var sp = spans[i];
                var t = (sp.textContent || '').trim();
                if (!t || t.indexOf('子智能体') === -1) continue;
                if (sp.dataset.dshAgentTxtHidden === '1') continue;
                sp.dataset.dshAgentTxtHidden = '1';
                sp.style.setProperty('display', 'none', 'important');
              }
            } catch (e) {}
          }

          // 智能体按钮右移：脱离标题行文档流，落到标题右侧（实测标题文字止于 x293），
          // 紧贴右侧抽屉开关（32px）左边并留 10px 间距。
          function shiftAgentButtonRight() {
            try {
              // 🔴 v1.0.131(97)：彻底停用绝对定位钉死智能体团队（老总 19:27 反馈）。
              // 旧逻辑把智能体团队强行钉在 right:44px，与后台任务指示器直接重叠。
              // 现代 DSH 顶栏在 headerActions 内自然流式排列，严禁使用 absolute 暴力抢位。
              var header = document.querySelector('header');
              if (!header) return;
              var btns = header.querySelectorAll('button[aria-label*="智能体团队"]');
              for (var j = 0; j < btns.length; j++) {
                var wrap = btns[j].parentElement;
                if (!wrap) continue;
                if (wrap.style.position === 'absolute') {
                  wrap.style.removeProperty('position');
                  wrap.style.removeProperty('left');
                  wrap.style.removeProperty('right');
                  wrap.style.removeProperty('top');
                  wrap.style.removeProperty('transform');
                  wrap.style.removeProperty('margin');
                  wrap.style.removeProperty('z-index');
                }
              }
            } catch (e) {}
          }

          function fixHeaderAgent() {
            hideAgentBadgeText();
            shiftAgentButtonRight();
          }

          fixHeaderAgent();
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', fixHeaderAgent);
          }
          window.addEventListener('load', fixHeaderAgent);

          // DSH 是 React 应用，切换会话时 header 会被整棵重建（内联样式一并丢失），
          // 因此必须持续兜底：MutationObserver 去抖 + 启动阶段额外补 30 秒。
          // 🔴 v1.0.107 修正一个「从来就没生效过」的静默缺陷：本脚本在 documentStart 执行，
          //    此刻 document.documentElement 还是 null（实测 de=false / readyState=loading），
          //    直接 observe 会抛 TypeError: parameter 1 is not of type 'Node' 并被下面的 catch 吞掉
          //    → 观察器从头到尾没装上（实测 fires=0）。必须等 documentElement 就绪再观察
          //    （shim_00 的 watchdog 早就用同样的等待模式修过，shim_11/14/15/16 当年漏了）。
          var pending = 0;
          (function startObserve() {
            if (!document.documentElement) { setTimeout(startObserve, 16); return; }
            try {
              new MutationObserver(function () {
                if (pending) return;
                pending = setTimeout(function () {
                  pending = 0;
                  fixHeaderAgent();
                  // v1.0.110：抽屉宽度/内边距一起兜底（React 重建会连内联样式一并抹掉）
                  try { if (window.__dshApplyDrawerWidth) window.__dshApplyDrawerWidth(); } catch (e) {}
                }, 300);
              }).observe(document.documentElement, { childList: true, subtree: true });
            } catch (e) {}
          })();
          var ticks = 0;
          var iv = setInterval(function () {
            fixHeaderAgent();
            try { if (window.__dshApplyDrawerWidth) window.__dshApplyDrawerWidth(); } catch (e) {}
            if (++ticks >= 30) clearInterval(iv);
          }, 1000);
        })();
""",
        // 键盘避让统一由原生 webViewBottomConstraint 丝滑驱动，绝不在 JS 层面触发额外重排与跳动
        """
        (function () {
          window.__dshSetKeyboardInset = function (px) {};
        })();
        """,
        // ================= v1.0.104：运行时几何校正（顶栏紧贴状态栏 / 底栏留两行空白）=================
        // 踩过的坑（必须记住）：
        //  1. DSH 自带的移动端样式表（data-mobile-nav 那套）用的是 !important，而且选择器权重比
        //     注入样式高，例如：
        //       [data-mobile-nav="frame"]{ padding-top: env(safe-area-inset-top,0px) !important }
        //       [data-phase] header > :first-child { min-height: 36px !important }
        //       html body [data-phase] header { padding: 8px 12px 0 !important }
        //     结果：注入样式里写 padding-top/margin-top/display 全被压掉，改了等于没改。
        //  2. env(safe-area-inset-top) 在真机 iPhone 上有值（14 Pro Max = 59），
        //     而本机桌面 Chromium 恒为 0 —— 所以「本地截图看着好了」是假象，真机必然还差一大截。
        // 结论：不再猜任何固定像素。本段直接读真实 DOM 几何，算出偏差，用「内联 !important」
        //       修正（内联 !important 优先级高于任何样式表 !important，谁也压不掉），
        //       无论那段空白是哪个容器撑出来的，都能被拉回正确位置。
        """
        (function () {
          if (window.__dshLayoutFix) { try { window.__dshLayoutFix(); } catch (e) {} return; }
          var TOP_BREATH = 6;    // 顶栏标题行与状态栏下沿之间的呼吸间距（CSS px = pt）
          // 🔴 v1.0.109：「整体 UI 从顶栏起再上移一格文字间距」（老总 2026-10-16）。
          //   v1.0.110 老总再提「顶栏还可以上移一刚文字间距」→ 12 改 24（顶栏顶 45 → 33pt）。
          //   v1.0.111 老总又提「顶栏太靠上了，下移半格文字高度」→ 24 改 18（顶栏顶 33 → 39pt）。
          //   取值与完整量测依据见 shim_11 里的 window.__dshTopShift（定义在那边，因为
          //   __dshSetStatusBar 给抽屉/面板写的是内联 padding-top，必须由它统一扣减）。
          //   这里的 18 只是「全局值还没广播过来」时的兜底，正常路径不会用到。
          var TOP_SHIFT = (typeof window.__dshTopShift === 'number') ? window.__dshTopShift : 18;
          // v1.0.105：底栏留白改为「按机型安全区自适应」= Home Indicator 安全区 + 固定呼吸间距。
          // 安全区由原生按机型下发（iPhone 全面屏 34 / iPad 全面屏 20 / 有 Home 键机型 0，
          // 见文件末尾 iOSSafeArea 对照表）；取不到时兜底 34，
          // 保证 34 + 12 = 46，与历史验证过的结果完全一致，不改变现有 iPhone 表现。
          var SAFE_BOTTOM_FALLBACK = 34;
          var BOT_BREATH_EXTRA = 12;
          function num(v) { var n = parseFloat(v); return isNaN(n) ? 0 : n; }
          function sbHeight() {
            // 优先用原生下发的真实安全区高度；其次读 CSS 变量；最后兜底 54。
            var n = num(window.__dshNativeStatusBar);
            if (n > 0) return n;
            var v = num(getComputedStyle(document.documentElement).getPropertyValue('--dsh-statusbar'));
            return v > 0 ? v : 54;
          }
          // 底栏距屏幕底部的留白（自适应）：优先原生下发的真实底部安全区，
          // 其次读 CSS 变量，最后兜底 34（全面屏 iPhone 主流值）。
          //   ⚠️ 必须用 __dshSafeAreaReady 区分「原生还没下发」和「原生下发的就是 0」——
          //      有 Home 键机型（iPhone SE / 6s~8）底部安全区**就是 0**，
          //      若按 `b > 0` 判断会把 0 当成\"没值\"，错误套用全面屏的 34，SE 上凭空多出 34px 空白。
          function botBreath() {
            try {
              if (window.__dshSafeAreaReady === 1 && window.__dshSafeArea) {
                var sb = window.__dshSafeArea.bottom;
                if (typeof sb === 'number' && isFinite(sb) && sb >= 0) return sb + BOT_BREATH_EXTRA;
              }
            } catch (e) {}
            var v = num(getComputedStyle(document.documentElement).getPropertyValue('--dsh-safe-bottom'));
            return (v > 0 ? v : SAFE_BOTTOM_FALLBACK) + BOT_BREATH_EXTRA;
          }
          function setP(el, prop, val) { try { el.style.setProperty(prop, val, 'important'); } catch (e) {} }
          // 取「DSH 自己的页面底色」：从底栏座位往上找第一个**不透明**的祖先底色。
          // 实测链路：composerSeat(透明) → scrollBody(透明) → centerCol(透明) → .ank0OG_root(rgb(21,21,23))。
          // 亮色主题自动拿到 DSH 的浅底，不需要我们猜颜色。
          function opaqueBg(el) {
            var bg = '';
            try { bg = getComputedStyle(el).backgroundColor || ''; } catch (e) { return ''; }
            if (!bg || bg === 'transparent') return '';
            var m = bg.match(/^rgba?\\(([^)]+)\\)$/);
            if (!m) return '';
            var p = m[1].split(',').map(function (s) { return parseFloat(s); });
            if (p.length >= 4 && !(p[3] >= 0.999)) return '';   // 半透明不能当底色，会继续透
            return bg;
          }
          function pageBg() {
            try {
              var n = document.querySelector('.ank0OG_composerSeat, [class*=\"composerSeat\"]');
              for (var i = 0; n && i < 8; i++) {
                var bg = opaqueBg(n);
                if (bg) return bg;
                n = n.parentElement;
              }
            } catch (e) {}
            return 'transparent';
          }
          // 🔴 v1.0.115：只认「DSH 主顶栏」，绝不碰页面内吸顶条。
          //   老总 2026-10-18 报「打开插件按钮，弹出页面和按钮选项重叠」。
          //   真凶就在本函数的**第三候选 `document.querySelector('header')`**：
          //   插件页/设置页是**全屏浮层**，此时主顶栏（[data-phase] header / .ank0OG_header）
          //   **根本不在 DOM 里**，于是第一个 header 命中的是页面内的
          //   `<header class=\"u9Hv6q_pageHead\">`（插件标题行）→ 被当成主顶栏做全套装校：
          //     min-height:0px（官方 auto）→ 被 flex 压成 8px；
          //     background:transparent → 滚动时卡片文字从它下面透上来；
          //     padding-top:8px / z-index / 甚至当成 col 写死 height=vh-colTop。
          //   实测（_probe_bg_which.cjs）：触发一次 __dshSetStatusBar 后该 header
          //   内联值由 `min-height:fit-content` + `rgb(21,21,23)` → `0px` + `transparent`。
          //   判据：**住在「真能纵向滚动」的祖先里 ⇒ 页面内吸顶条，不是主顶栏**。
          //   主顶栏的祖先链（centerCol overflow:hidden / frame / root）都不满足。
          function isInnerHeader(hd) {
            var n = hd.parentElement, d = 0;
            while (n && d < 12) {
              var c = null;
              try { c = getComputedStyle(n); } catch (e) { break; }
              if ((c.overflowY === 'auto' || c.overflowY === 'scroll') &&
                  n.scrollHeight > n.clientHeight + 4) return true;
              n = n.parentElement; d++;
            }
            return false;
          }
          function pickHeader() {
            var list = [];
            var a = document.querySelector('[data-phase] header');
            if (a) list.push(a);
            var b = document.querySelector('header.ank0OG_header');
            if (b) list.push(b);
            var all = document.querySelectorAll('header');
            for (var i = 0; i < all.length; i++) {
              if (list.indexOf(all[i]) < 0) list.push(all[i]);
            }
            for (var j = 0; j < list.length; j++) {
              if (!isInnerHeader(list[j])) return list[j];
            }
            return null;   // 找不到真主顶栏就什么都不做（绝不把浮层里的 header 当主顶栏）
          }
          function fixTop() {
            var header = pickHeader();
            if (!header) return;
            // 真凶就在这：[data-mobile-nav=\"frame\"] 被 DSH 塞了 padding-top: env(safe-area-inset-top)
            // （真机 59~75px）。它只把内容整体往下推，却不缩减自身高度，
            // 于是整列比屏幕高出 75px —— 顶栏下方多一大段空白 + 输入框整块被顶出屏幕底部，
            // 两个毛病是同一个原因。这里直接清零，状态栏高度改由我们自己按真实几何预留。
            var frame = header.closest('[data-mobile-nav=\"frame\"]');
            if (frame) {
              setP(frame, 'padding-top', '0px');
              setP(frame, 'box-sizing', 'border-box');
              setP(frame, 'overflow', 'hidden');
            }
            setP(header, 'position', 'sticky');
            setP(header, 'top', '0px');
            // 🔴 v1.0.108：顶栏 z-index 是「新建会话左上角按钮点不动」的元凶，必须分页处置。
            //    实测（2026-10-16，430x932 暗色，elementFromPoint + 真点实验）：
            //      官方原版：顶栏 z-index 是 auto（不建层叠上下文）；fab 是 position:absolute + z-index:21，
            //                且 fab 住在 DSH 自己的 [class*=\"overlayLayer\"] 里（该层 position:absolute + z-index:20）
            //                → 官方层序 = overlayLayer(20) 在顶栏(auto)之上，**官方本来就要求 fab 压在顶栏之上**；
            //                点 fab 中心 (31,49) 命中 svg/BUTTON，抽屉正常打开（实测 sbX -150 → 0）。
            //      我们的构建：把顶栏钉成 sticky + z-index:1020，把 fab 那 38x38 整块罩住
            //                （顶栏 y57..97，fab y65..103，重叠 32px），标题行 .ank0OG_titleRow 正好盖住按钮中心
            //                → 点击被标题行吞掉，抽屉纹丝不动（实测点前点后 sbX 都是 -150）。
            //    修法：**只降顶栏，绝不动 fab**（fab 保持官方 z-index:21 —— 抬它会让它冒到各种
            //         弹出层之上，那是另一种错）。目标值动态取「overlayLayer 的 z-index - 1」，
            //         DSH 改了我们也跟着走。
            // 🔴 v1.0.122（老总 2026-10-19：「任何界面都超出屏幕范围」）：
            //    原实现在「fab 不可见」（= 会话页）时把顶栏钉死在 1020，而设置面板这类浮层的
            //    宿主层（overlayLayer）只有 1000 → 顶栏直接压在面板上面。
            //    实测（393x852 WebKit + iOS16.3 UA，elementFromPoint）：面板顶部 y=20 / y=38
            //    两处命中的都是 `_727C8a_titleRow`（顶栏标题行），不是面板自己的 `tklpSG_nav`；
            //    把顶栏降到 999 后两处立刻回到 `tklpSG_nav` —— 严格因果，不是玄学。
            //    故把会话页的默认值从 1020 下调到 **999**（低于浮层基准 1000），
            //    fab 可见时的分支一字不动（仍是 overlayLayer.zIndex - 1 = 19，
            //    「新建会话按钮点不动」那个历史问题不受影响）。
            var zTarget = '999';
            try {
              var fabEl = document.querySelector('[data-mobile-nav=\"fab\"]');
              var fabVisible = !!fabEl && getComputedStyle(fabEl).display !== 'none' && getComputedStyle(fabEl).visibility !== 'hidden';
              if (fabVisible) {
                var ol = document.querySelector('[class*=\"overlayLayer\"]');
                var olZ = ol ? parseInt(getComputedStyle(ol).zIndex, 10) : NaN;
                zTarget = (isFinite(olZ) && olZ > 0) ? String(Math.max(1, olZ - 1)) : '10';
              }
            } catch (e) {}
            setP(header, 'z-index', zTarget);
            setP(header, 'display', 'flex');
            setP(header, 'flex-direction', 'column');
            setP(header, 'min-height', '0px');
            setP(header, 'max-width', '100vw');
            setP(header, 'box-sizing', 'border-box');
            setP(header, 'background', 'transparent');
            // 顶栏 padding-top 必须钉成 8px：几何目标就是按「顶栏顶 + 8 = 标题行顶」算的，
            // 左右内边距仍保留 DSH 自己的 12px。
            setP(header, 'padding-top', '8px');
            // 顶部首行（36px 占位层）里住着左右两个抽屉开关，绝不可隐藏；
            // 直接把首行高度压成 0（内联 !important 能压过 DSH 样式表里的 min-height:36px），
            // 标题行随即上提到「顶栏顶 + padding-top」，而两个开关是绝对定位挂在顶栏上的，
            // 位置完全不受影响 —— 比用标题行负 margin 更确定、也不会被 React 重渲染冲掉。
            var leading = header.querySelector('.ank0OG_headerLeading, [data-conversation-header-leading], [class*=\"headerLeading\"]');
            if (leading) {
              setP(leading, 'min-height', '0px');
              setP(leading, 'height', '0px');
              setP(leading, 'max-height', '0px');
              setP(leading, 'overflow', 'visible');
              setP(leading, 'pointer-events', 'auto');
            }
            // 几何校正（实测 → 修正）：
            // 注意两个坑：
            //   1. 不能用 offsetTop —— 顶栏的 offsetParent 是 .ank0OG_root，
            //      外层 frame 的 padding 撑不动它，测出来永远是常数，校正必然失效；
            //      必须用 getBoundingClientRect().top 拿真实视口坐标。
            //   2. 不能给 header 加负 margin —— 顶栏所在整列 .CZPbNW_centerCol 带
            //      overflow:hidden，负 margin 会把顶栏（连同左右两个抽屉开关）裁掉。
            //      正确做法是把位移加在「整列」上，列的裁剪框跟着一起上移，既不裁切，
            //      也不影响绝对定位的侧栏。
            var col = header;
            while (col && col.parentElement) {
              if (frame && col.parentElement === frame) break;
              if (col.parentElement === document.body || col.parentElement === document.documentElement) break;
              col = col.parentElement;
            }
            if (!col) col = header;
            // 🔴 v1.0.128：增量 margin 公式退役（老总真机实锤「顶栏高度越来越差距越大」）。
            //   旧公式 margin += (want - headerTop) 是**增量法**，与本 shim 之外 v1.0.126 新增的
            //   fixTopChrome（绝对法，直接写 want）形成**同属性双写入者**：React 重挂载 / 键盘
            //   resize / sticky 吸顶瞬间读到的都是过渡值，增量法把过渡偏差**累加进 margin**
            //   （fixBottom 当年 46→92→138 是同一个病），越用越低、永不回头。
            //   现在位移统一由 fixTopChrome 的绝对法负责（清-量-设，幂等），本函数只管结构：
            //   sticky / z-index / padding / leading 压 0 / 列高钉死。CSS 直修（--dsh-sb-native
            //   公式）是第三重兜底，JS 全死时顶栏位置也不丢。
            var vh = window.innerHeight || document.documentElement.clientHeight || 0;
            var colTop = col.getBoundingClientRect().top;
            if (vh > 0 && colTop >= 0 && colTop < vh) {
              var hpx = (vh - colTop) + 'px';
              if (col.style.height !== hpx) {
                setP(col, 'height', hpx);
                setP(col, 'max-height', hpx);
                setP(col, 'box-sizing', 'border-box');
                setP(col, 'overflow', 'hidden');
              }
            }
          }
          function fixBottom() {
            var seat = document.querySelector('.ank0OG_composerSeat, [class*=\"composerSeat\"]');
            if (!seat) return;
            var vh = window.innerHeight || document.documentElement.clientHeight || 0;
            if (!vh) return;
            // 🔴 绝不能再用「增量公式」mb = mb + delta —— 2026-10-16 实测锁定两条致命后果：
            //   ① 键盘弹起时 vh 突变（932→592），sticky 底栏那一帧读到的 bottom 还是旧值，
            //      算出 +46 假偏差写死 margin-bottom（46→92），此后无人纠正 → 输入框一直悬空 92px。
            //   ② 更狠：会话页滚到中间时，margin-bottom 对该元素位置**毫无影响**（它不在滚动内容末端），
            //      于是每一趟校正都读回同一个 delta=+46 并再累加一次 ——
            //      实测连跑 6 趟 mb 46 → 322，而输入框位置纹丝不动；
            //      真实使用中每次滚动/流式输出引发的 DOM 变动都会触发一趟 → 
            //      **输入框会一路往天上爬**，这正是老总报的「聊天框可以一直上下滑到天上」。
            // 正解 = 幂等写入：值对了就不写，写多少次结果都一样，与滚动位置无关。
            var need = botBreath();
            var sbx = seat.parentElement;
            var room = (sbx && sbx.scrollHeight - sbx.clientHeight > 4) ? 1 : 0;
            var mb = num(getComputedStyle(seat).marginBottom);
            var isSession = (window.location && window.location.pathname && window.location.pathname.indexOf('/session') !== -1)
                            || seat.dataset.dshBed === '1';
            if (room || isSession) {
              // 有滚动余量或处于会话态：用 sticky 自身的 inset 定位 —— 绝对值，天然幂等，
              // 🔴 v1.0.108「底栏床垫」+ v1.0.131(96)「稳态常驻」：
              //    根治「读旧会话等待期几秒钟会话框错位再跳回」（老总 16:00 反馈）。
              //    旧逻辑在 room==0 时立刻扒掉 padding-bottom 和 background，读旧会话那 2 秒由于网络请求中消息未渲染，
              //    被误判为无余量并拆除床垫，回包后又装回 → 视觉猛烈跳动。
              //    现改为：只要建立过床垫或处于会话态，保持常驻稳态，不反复拆装。
              var pbg = pageBg();
              // ⚠️ 必须**保留 DSH 自己的 padding-bottom**（实测 = 2px），不能拿 need 直接顶掉它：
              //    否则内容框整体下移 2px（实测 卡片 675→677、统计条 769→771、费用条 856→858、
              //    屏幕最底部那行文字 932→934 被顶出屏），凭空多出一个 2px 位移。
              //    先记一次「DSH 原值」，之后每趟都按 need + 原值 幂等写入。
              if (seat.dataset.dshOwnPadB === undefined) {
                seat.dataset.dshOwnPadB = String(num(getComputedStyle(seat).paddingBottom));
              }
              var bedPad = need + num(seat.dataset.dshOwnPadB);
              try { document.documentElement.style.setProperty('--dsh-pagebg', pbg); } catch (e) {}
              try { document.documentElement.style.setProperty('--dsh-bed', bedPad + 'px'); } catch (e) {}
              if (seat.dataset.dshBed !== '1') seat.dataset.dshBed = '1';
              if (seat.style.bottom !== '0px') setP(seat, 'bottom', '0px');
              if (seat.style.paddingBottom !== bedPad + 'px') setP(seat, 'padding-bottom', bedPad + 'px');
              if (seat.dataset.dshBedBg !== pbg) { seat.dataset.dshBedBg = pbg; setP(seat, 'background', pbg); }
              if (mb !== 0) setP(seat, 'margin-bottom', '0px');
            } else {
              // 无滚动余量（首页/新会话页）：sticky 失效（内容不满一屏），只能用 margin 撑；
              if (mb !== need) setP(seat, 'margin-bottom', need + 'px');
              if (seat.style.bottom !== '0px') setP(seat, 'bottom', '0px');
            }
          }
          function fixFab() {
            // 首页左上角目录按钮：DSH 自带规则是 top: calc(var(--dsh-statusbar,54px) - 24px)，
            // 正好压进状态栏里被切掉半截。改为状态栏下沿 + TOP_BREATH，饱满完整呈现。
            // v1.0.109：必须与 fixTop 的 TOP_SHIFT 同步上移，否则顶栏上去了、目录按钮留在原地 → 错位。
            var fabs = document.querySelectorAll('[data-mobile-nav=\"fab\"]');
            for (var i = 0; i < fabs.length; i++) {
              setP(fabs[i], 'top', (sbHeight() + TOP_BREATH - TOP_SHIFT) + 'px');
              setP(fabs[i], 'border-radius', '8px');
              setP(fabs[i], 'background', 'var(--dsw-alias-interactive-bg-hover, rgba(125,125,125,0.16))');
              /* 🔴 v1.0.126（老总 2026-10-20：「打开插件按钮，侧边栏和返回按钮还是遮挡」）：
                 插件**详情**页没有 header/pageHead，返回行（aria-label="返回xxx"，全宽
                 x=24..406 y=67..83）被本函数钉的 fab（x=14..52 y=47..85）压住左端 28x16，
                 返回箭头点不到。避让直接做在这里（fixFabRows 与本函数抢 top 会互相刷掉）：
                 与顶区全宽行按钮重叠时，fab 下移到该行下方 8px，幂等、目标值恒定。 */
              try {
                var fq = fabs[i].getBoundingClientRect();
                var rows = document.querySelectorAll('button, [role=\"button\"], a');
                for (var k = 0; k < rows.length; k++) {
                  var el = rows[k];
                  var ecs = null;
                  try { ecs = getComputedStyle(el); } catch (e4) { continue; }
                  var q = el.getBoundingClientRect();
                  if (q.width < 200 || q.left > 60 || q.y > 220) continue;
                  var ox = Math.min(fq.right, q.right) - Math.max(fq.x, q.x);
                  var oy = Math.min(fq.bottom, q.bottom) - Math.max(fq.y, q.y);
                  if (ox > 6 && oy > 6) { setP(fabs[i], 'top', (q.bottom + 8) + 'px'); break; }
                }
              } catch (e5) {}
            }
          }
          // 单趟：只跑一次，绝不循环。
          // 血的教训：底栏是 position:sticky 吸在滚动容器底部，在同一段同步 JS 里改完
          // margin-bottom 后立刻重测量，浏览器还没重算 sticky 位置，读到的仍是旧值，
          // 循环三次就等于把同一个偏差加了三次（46 → 92 → 138），底栏被顶到屏幕中间。
          // 必须跨帧收敛。
          function passOnce() {
            // 🔴 v1.0.121 页面隔离铁律（老总 2026-10-19：「9009 页面固定了，无法上下滑动」）：
            //   本段全部是 DSH 主控页专用补丁 —— fixTop() 会沿 DOM 往上找到顶栏所在的那一列，
            //   随后强制写内联 height = 视口高 - 列顶 / max-height 同值 / overflow: hidden。
            //   自建仪表盘（9009 端口服务台等）与外部网页没有 #root，一旦被误命中：
            //   body > .container 就被钉成一屏高（实测 898px）并裁掉全部溢出 → 整页只剩一屏、永远滑不动。
            //   实测取证（_diag/wk_bisect.js，Playwright WebKit 430x932 真机等价）：
            //     零 shim / 其它 16 个 shim 任意单个 → scrollHeight 8909、container 8853、可滚 600px
            //     仅注入本段                        → scrollHeight 956、container 898、overflow hidden、只能滚 24px
            //   ⚠️ 判定必须放在这里，绝不能放在 IIFE 顶端：documentStart 阶段 DSH 的 #root 还没挂载，
            //      放顶端会把整个补丁一次性 return 掉，布局补丁在 DSH 上永不生效（已实测踩过这个坑）。
            //      passOnce 是每趟几何校正的汇总入口，此时 DOM 已就绪，判定才准确。
            if (!document.getElementById('root')) return;
            // 🔴 v1.0.128：#root 不再是充分判据（老总真机实锤「子任务显示重叠」）。
            //   WorkBuddy 等其它 React 应用同样有 #root —— fixTop 会把它们的 header 当主顶栏
            //   做全套手术（sticky / padding / 列高钉死 / overflow:hidden），子任务弹出面板
            //   与页面标题直接叠在一起。必须「#root + DSH 特征」同时成立才算 DSH 主控页：
            //   DSH 特征 = 官方移动端布局标记 data-mobile-nav（dsh-anywhere 客户端注入）
            //   或 DSH 专有组件锚点 composerStack / headerCorner（CSS Module 局部名稳定）。
            //   外部大模型网页 / 自建仪表盘 / WorkBuddy 一律零命中 → 整段补丁完全不碰。
            if (!document.querySelector('[data-mobile-nav=\"frame\"], [class*=\"composerStack\"], [class*=\"headerCorner\"]')) return;
            // v1.0.109：把「整体上移量」广播成 CSS 变量，供 shim_00 / shim_11 的抽屉、面板顶部留白一起跟随。
            // documentStart 阶段 documentElement 还是 null → 必须判空（§10.3 的老坑，漏判会被 catch 吞掉）。
            try { if (document.documentElement) document.documentElement.style.setProperty('--dsh-topshift', TOP_SHIFT + 'px'); } catch (e) {}
            try { fixFab(); } catch (e) {}
            try { fixTop(); } catch (e) {}
            try { fixBottom(); } catch (e) {}
          }
          var settleTimer = null;
          function settle(left) {
            passOnce();
            if (left > 0) {
              if (settleTimer) clearTimeout(settleTimer);
              settleTimer = setTimeout(function () { settle(left - 1); }, 90);
            }
          }
          window.__dshLayoutFix = function () { settle(5); };
          // 频率闸：几何校正要读 rect（会强制重排），流式输出期间 DOM 变动极密，
          // 必须限流，绝不允许变成每帧一次重排。250ms 内最多跑一趟，页面不可见时直接跳过。
          var lastRun = 0;
          function run() {
            if (document.hidden) return;
            var now = Date.now();
            if (now - lastRun < 250) return;
            lastRun = now;
            passOnce();
          }
          run();
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run, { once: true });
          window.addEventListener('load', run);
          // 🔴 resize 必须走「跨帧收敛」，不能只跑单趟 passOnce —— 与上面 fixBottom 注释是同一个坑：
          //    键盘弹出/收起会让 window.innerHeight 突变（932 → 592）。在 vh 突变那一帧，
          //    sticky 底栏的 getBoundingClientRect().bottom 读到的还是旧值，
          //    单趟的增量公式会算出 +46 的假偏差并写死 margin-bottom（46 → 92），
          //    此后再没人纠正它 —— 实测键盘弹起后 7 秒纹丝不动，输入框一直悬空 92px。
          //    改为 settle(3) 后：+50ms 内即收敛回 46px。
          //    连发保护 60ms：键盘弹出动画期间 resize 可能连发多次，交已在跑的那串 settle 收敛，
          //    避免同一瞬间堆多趟同步校正（每趟都要读 rect 强制重排）。
          var lastResizeSettle = 0;
          window.addEventListener('resize', function () {
            var now = Date.now();
            if (now - lastResizeSettle < 60) return;
            lastResizeSettle = now;
            settle(3);
          });
          window.addEventListener('orientationchange', function () { setTimeout(run, 260); });
          var ticks = 0;
          var timer = setInterval(function () { ticks++; run(); if (ticks >= 30) clearInterval(timer); }, 400);
          // SPA 切换路由/面板时自动重算；只监听子节点变化（我们只改内联样式，不会自触发）
          // 🔴 v1.0.107 修正一个「从来就没生效过」的静默缺陷：本脚本在 documentStart 执行，
          //    此刻 document.documentElement 还是 null（实测 de=false / readyState=loading），
          //    直接 observe 会抛 TypeError: parameter 1 is not of type 'Node' 并被下面的 catch 吞掉
          //    → 观察器从头到尾没装上（实测 fires=0）。必须等 documentElement 就绪再观察
          //    （shim_00 的 watchdog 早就用同样的等待模式修过，shim_11/14/15/16 当年漏了）。
          (function startObserve() {
            if (!document.documentElement) { setTimeout(startObserve, 16); return; }
            try {
              var pending = false;
              var mo = new MutationObserver(function () {
                if (pending) return;
                pending = true;
                setTimeout(function () { pending = false; run(); }, 320);
              });
              mo.observe(document.documentElement, { childList: true, subtree: true });
            } catch (e) {}
          })();
          // 点进会话/换路由时 React 会把 composerSeat 的内联样式整条抹掉（实测变成「(空)」），
          // 单等下一次 DOM 变动不保险（安静页面可以十几秒没有任何变动）→ 输入框会停在 0pt 贴着屏底。
          // 「点进会话」这条路本身就是一次点击，所以在点击后补一趟（settle 已幂等，重复触发零副作用）。
          try { document.addEventListener('click', function () { setTimeout(function () { settle(2); }, 320); }, true); } catch (e) {}
        })();
        """,
        // ===== shim_15（v1.0.104 引入，v1.0.106 性能重写）：窄屏长文本溢出自动降级（DSH-MOBILE-FIT v1）=====
        // 症状：iPhone 430 宽下会话里的长文件路径显示成 "E:\desktop\所有skill\deepseek-harn..."、
        //       错误信息被截断 —— DSH 前端在窄屏下对长文本不做换行/省略，撑破后被
        //       祖先的 overflow:hidden 裁掉。
        // 设计原则：**通用**。DSH 用 CSS Modules，类名带哈希且随版本变，硬编码类名就是
        //       "改几十遍"的根源；这里改为运行时读真实几何，自动给溢出元素打
        //       data-dsh-fit 标记，再由注入的 CSS 让它们换行。对任何 DSH 实例
        //       （本机 / 官方 / 他人）都有效，找不到目标时静默跳过，绝不报错。
        // 与 shim_14 的分工：shim_14 管 safe-area（顶栏/底栏留白），本 shim 管横向文本溢出，
        //       两者改的是不同属性，实测共存无冲突。
        """
        (function () {
          if (window.__dshMobileFit) return;
          window.__dshMobileFit = 1;
          var LIMIT = 760;
          // 故意藏在屏外的浮层不参与标记，避免把抽屉/菜单误判成溢出
          var SKIP = /rightbar|drawer|Drawer|portal|Portal|overlay|Overlay|popover|Popover|menu|Menu|tooltip|Tooltip|lightbox|Lightbox|dialog|Dialog|modal|Modal/;
          var CSS = '@media (max-width: ' + LIMIT + 'px) {'
            + 'html,body{max-width:100% !important;overflow-x:clip !important}'
            + '[data-dsh-fit="1"],pre,code,kbd,samp,textarea,'
            + '[class*="_text_"],[class*="_fileLink"],[class*="_filePath"],[class*="_path"],'
            + '[class*="_summary"],[class*="_rowText"],[class*="_rowSub"],[class*="_rowDesc"],'
            + '[class*="_desc"],[class*="_tips"],[class*="_hint"],[class*="_error"]{'
            + 'overflow-wrap:anywhere !important;word-break:break-word !important;'
            + 'min-width:0 !important;max-width:100% !important}'
            // 🔴 v1.0.131 build 81 修正：此处原有 [class*="_summary"]，把时间线摘要（VmGLcq_summary/Os3hAG_summary）的 nowrap 干成 pre-wrap
            //    → 长摘要折行，而官方未展开态行盒被 contain:size+height:24px 定死 → 第二行溢出压下行，
            //    就是老总 2026-10-22 10:04 真机截图的「多行文字互相叠印」。
            + 'pre,[class*="_text_"]{white-space:pre-wrap !important}'
            + '[class*="header"],[class*="Header"],[class*="row"],[class*="Row"],'
            + '[class*="body"],[class*="Body"],[class*="content"],[class*="Content"],'
            + '[class*="col"],[class*="Col"],[class*="_main"],[class*="_inner"]{min-width:0 !important}'
            + '[data-dsh-fit="1"] *{overflow-wrap:anywhere !important}'
            + '}';
          function injectCss() {
            try {
              if (document.querySelector('style[data-dsh-mobile-fit]')) return;
              var st = document.createElement('style');
              st.setAttribute('data-dsh-mobile-fit', '1');
              st.textContent = CSS;
              (document.head || document.documentElement).appendChild(st);
            } catch (e) {}
          }
          // ===== v1.0.106 性能重写（老总反馈「切换会话几乎没响应」）=====
          // 旧实现两个致命点：
          //   ① 「边扫边 setAttribute」——每写一个属性就把布局打脏，下一个 getBoundingClientRect()
          //      又强制整页重排（布局抖动）。首页约 400 节点无所谓，会话页实测 9344 个节点 →
          //      单次 mark() 冷调用实测：1x CPU 1291ms（longtask 峰值 1366ms）、
          //      6x CPU 14820ms（longtask 峰值 15624ms）—— 这就是「切换会话几乎没响应」。
          //   ② 触发器是「整文档 MutationObserver（260ms 去抖）+ 600ms×30 次轮询」——
          //      切换会话时 DOM 连续大变更，mark 被连续叫起，卡顿叠加。
          // 现改为：
          //   ① 只扫「直接含文字节点」的叶子元素（真正会溢出的是文字盒），跳过绝大多数布局包装层，
          //      实测待测元素从 9344 降到 2052；再对 pre/code/img/video/canvas/table 等无文字
          //      子节点的原生标签兜底放行，避免漏掉代码块与媒体。
          //   ② 按时间预算切片：每片最多占用主线程约 8ms 就交还（用 rAF 摊到多帧），
          //      任何单帧都不会产生长任务，主线程始终能响应触摸。
          //   ③ 先收集 hits、扫完再统一写入（消除布局抖动，这是最大的一笔开销）。
          //   ④ 不再逐元素 getComputedStyle（display:none 的元素 rect 本就是 0，用尺寸判断足够）。
          //   ⑤ 触发改为「DOM 安静 600ms 后」的停留式去抖 + 执行次数硬上限，取消 600ms×30 轮询。
          // A/B 实测（同一会话页 9344 节点，残留越界元素两边同为 38 = 修复效果等价）：
          //   单次同步阻塞  1x: 1291ms → 33ms     6x: 14820ms → 102ms
          //   longtask 峰值 1x: 1366ms → 167ms    6x: 15624ms → 796ms
          var BUDGET = 8;     // 每片最多占用主线程毫秒数
          var DWELL = 600;    // DOM 安静多久后才开始扫（停留式去抖）
          var MAX_RUNS = 8;   // 全生命周期最多执行次数
          var HARD_CAP = 40000; // 尺寸保护：节点数异常膨胀时放弃（正常会话页 ~9k）
          var NATIVE = /^(PRE|CODE|KBD|SAMP|TEXTAREA|IMG|VIDEO|CANVAS|SVG|TABLE|INPUT|SELECT)$/;

          var raf = window.requestAnimationFrame || function (f) { setTimeout(f, 16); };

          function scan() {
            try {
              if (window.innerWidth > LIMIT) return;
              var vw = document.documentElement.clientWidth || window.innerWidth;
              var all = document.querySelectorAll('body *:not([data-dsh-fit])');
              var n = all.length;
              if (!n || n > HARD_CAP) return;
              var hits = [];
              var i = 0, probed = 0, frames = 0;
              function now() { try { return performance.now(); } catch (x) { return Date.now(); } }
              function slice() {
                frames++;
                var t0 = now();
                try {
                  for (; i < n; i++) {
                    var e = all[i];
                    var cn = (typeof e.className === 'string') ? e.className : '';
                    if (cn && SKIP.test(cn)) continue;
                    // 只关心「直接含文字节点」的元素（真正会溢出的文字盒）；
                    // 少数无文字子节点的原生媒体/代码标签兜底放行。
                    if (!NATIVE.test(e.tagName)) {
                      var hasText = false;
                      for (var c = e.firstChild; c; c = c.nextSibling) {
                        if (c.nodeType === 3) { hasText = true; break; }
                      }
                      if (!hasText) continue;
                    }
                    probed++;
                    var r = e.getBoundingClientRect();
                    // display:none / visibility:hidden 的元素尺寸为 0，一并跳过
                    if (r.width < 8 || r.height < 4) continue;
                    if (Math.round(r.right - vw) > 2) hits.push(e);
                    else if (e.scrollWidth > e.clientWidth + 4 && e.clientWidth > 60) hits.push(e);
                    if ((i & 31) === 31 && now() - t0 > BUDGET) { i++; break; }
                  }
                } catch (x) {}
                window.__dshFitStat = { total: n, probed: probed, frames: frames, hits: hits.length };
                if (i < n) { raf(slice); return; }
                // 扫完统一写入：一次重排搞定，杜绝逐元素写属性导致的抖动
                for (var k = 0; k < hits.length; k++) {
                  try { hits[k].setAttribute('data-dsh-fit', '1'); } catch (x) {}
                }
              }
              slice();
            } catch (err) {}
          }

          var timer = 0, runs = 0;
          function schedule() {
            if (timer) clearTimeout(timer);
            timer = setTimeout(function () { timer = 0; run(); }, DWELL);
          }
          function run() {
            if (runs >= MAX_RUNS) return;
            runs++;
            scan();
          }
          function boot() { injectCss(); schedule(); }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
          else boot();
          window.addEventListener('load', boot);
          window.addEventListener('resize', schedule, { passive: true });
          window.addEventListener('orientationchange', function () { setTimeout(schedule, 300); });
          // 🔴 v1.0.107 修正一个「从来就没生效过」的静默缺陷：本脚本在 documentStart 执行，
          //    此刻 document.documentElement 还是 null（实测 de=false / readyState=loading），
          //    直接 observe 会抛 TypeError: parameter 1 is not of type 'Node' 并被下面的 catch 吞掉
          //    → 观察器从头到尾没装上（实测 fires=0）。必须等 documentElement 就绪再观察
          //    （shim_00 的 watchdog 早就用同样的等待模式修过，shim_11/14/15/16 当年漏了）。
          (function startObserve() {
            if (!document.documentElement) { setTimeout(startObserve, 16); return; }
            try { new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true }); } catch (e) {}
          })();
          // 首屏只补两次（旧实现 600ms×30 = 连跑 18 秒，是切换会话卡顿的主因之一）
          setTimeout(run, 1500);
          setTimeout(run, 5000);
          window.__dshMobileFitMark = scan;
        })();
        """,
        // ===== shim_16（v1.0.107）：老总 2026-10-16 反馈的四个界面问题 =====
        // ① 设置 → 插件市场，更新弹出界面超出屏幕范围
        //    根因：窄屏下 DSH 仍会渲染按桌面宽度计算的浮层，某些 popover 被定位到视口之外
        //    （left 为负 / right 超过 100vw）被裁掉。而 shim_00 的 installMobileLayoutWatchdog()
        //    只覆盖 menu/modal/popup/dropdown/dialog/_portal_ 关键词，**popover/tooltip/sheet/
        //    overlay/layer/picker/popper 这一类它根本不管** → 越界后无人回收（实测已确认）。
        //    修法：在**不越过 watchdog 管辖**的前提下，把「部分可见但越界」的浮层强制收回视口内
        //    （写 left/right，无效时再用 margin-left 硬拽）。完全在屏外的（抽屉、右侧边栏、
        //    屏外隐藏层）一律不碰 —— 判据是「纵向与视口有交集 + 横向部分越界」。
        // ② 「优化」按钮与齿轮图标没有上下居中对齐
        //    注：这两个按钮（.dsh-po-btn-opt / .dsh-po-btn-gear）来自 DSH 插件，不属本 App 代码，
        //    只能在注入层做布局矫正。修法：强制同一行 + 同高 + 垂直中心对齐；若已被换行，
        //    直接把齿轮钉回「优化」右侧同一水平线。
        // ③ 会话聊天框能一直上下滑到天上
        //    根因：composerSeat 是 scrollBody（display:flex;column）里的 sticky;bottom:0 元素。
        //    当会话内容不足一屏时容器没有滚动余量，sticky 失效 → composer 紧跟内容停在中间/上方。
        //    实测新会话页 composer 在 y=399..625（屏高 932），下方空 307px。
        //    修法：内容不足一屏时给 composerSeat 加 margin-top:auto，把它推到底部；
        //    并给滚动容器加 overscroll-behavior:contain。键盘弹出时的位置仍由 DSH 自己处理。
        // ④ 标题左侧的「⌄」（= 子智能体徽标，文字已隐藏只剩箭头）应移到智能体按钮旁
        //    修法：把它收成紧凑图标，绝对定位到智能体团队按钮左侧（right:82px），标题完全不动。
        // 全部走内联 !important；DSH 是 React 应用，切会话/开面板会重建 DOM 并丢掉内联样式，
        // 故统一用 MutationObserver（600ms 停留去抖）持续兜底。
        """
        (function () {
          if (window.__dshMobilePolish) return;
          window.__dshMobilePolish = 1;
          var LIMIT = 760;
          function nowMs() { try { return performance.now(); } catch (e) { return Date.now(); } }
          function vw() { return document.documentElement.clientWidth || window.innerWidth; }
          function vh() { return document.documentElement.clientHeight || window.innerHeight; }
          function isSmall() { return vw() <= LIMIT; }
          function S(el, k, v) { try { el.style.setProperty(k, v, 'important'); } catch (e) {} }

          // ---------- ② 「优化」与齿轮：同一行 + 同高 + 垂直中心对齐 ----------
          function alignOptGear() {
            try {
              var opt = document.querySelector('.dsh-po-btn-opt');
              var gear = document.querySelector('.dsh-po-btn-gear');
              if (!opt || !gear) return;
              var a = opt.getBoundingClientRect();
              var b = gear.getBoundingClientRect();
              if (a.width < 6 || b.width < 6) return;
              var sameRow = Math.abs(a.top - b.top) < 1.5;
              var sameH = Math.abs(a.height - b.height) < 1.5;
              // 已钉过的情况不能提前返回 —— 必须每轮复查，跟着「优化」走
              if (sameRow && sameH && opt.dataset.dshPoOk === '1' && gear.dataset.dshGearPinned !== '1') return;
              var h = Math.round(Math.max(a.height, b.height, 22));
              var list = [opt, gear];
              for (var i = 0; i < list.length; i++) {
                var el = list[i];
                S(el, 'display', 'inline-flex');
                S(el, 'align-items', 'center');
                S(el, 'justify-content', 'center');
                S(el, 'box-sizing', 'border-box');
                S(el, 'height', h + 'px');
                S(el, 'min-height', h + 'px');
                S(el, 'line-height', '1');
                S(el, 'vertical-align', 'middle');
                S(el, 'margin-top', '0');
                S(el, 'margin-bottom', '0');
              }
              // 让「胶囊」永不换行：真机反馈齿轮会掉到第二行，元凶是 opt→上溯某一层 flex-wrap:wrap，
              // 逐层压成 nowrap（限定 4 层，避免影响 composer 整体布局）
              // v1.0.129 变更：这里原本逐层内联写死 flex-wrap:nowrap!important —— 这正是
              // 「撤回/重优一出现整行爆开、发送钮被推出屏」的帮凶（内联 !important 永远压过
              // 样式表，CSS 侧的换行修法因此完全失效）。现在换行交给主 CSS 数组的
              // 「底排防挤爆」规则统一管（撑爆才实际换行，静止态零变化），本函数只负责
              // 对齐与间距；齿轮万一掉行仍由下面的绝对定位兜底钉回「优化」右侧。
              var up = opt.parentElement;
              for (var k2 = 0; up && k2 < 4; k2++) {
                S(up, 'align-items', 'center');
                if (up === gear.parentElement) S(up, 'column-gap', '6px');
                up = up.parentElement;
              }
              // 复查：仍不在同一水平线（确实被换行）→ 把齿轮钉到「优化」右侧同一水平中线。
              // 必须钉「水平中线」（top 取 opt 的垂直中心 + translateY(-50%)），这才叫「上下居中对齐」。
              var a2 = opt.getBoundingClientRect();
              var b2 = gear.getBoundingClientRect();
              if (Math.abs(a2.top - b2.top) > 1.5) {
                var host = gear.offsetParent || opt.parentElement;
                if (host) {
                  var hs = null;
                  try { hs = getComputedStyle(host); } catch (x) {}
                  if (hs && hs.position === 'static') S(host, 'position', 'relative');
                  var hr = host.getBoundingClientRect();
                  S(gear, 'position', 'absolute');
                  S(gear, 'left', Math.round(a2.right - hr.left + 6) + 'px');
                  S(gear, 'top', Math.round(a2.top + a2.height / 2 - hr.top) + 'px');
                  S(gear, 'transform', 'translateY(-50%)');
                  S(gear, 'margin', '0');
                  S(gear, 'z-index', '5');
                  gear.dataset.dshGearPinned = '1';
                }
              } else if (gear.dataset.dshGearPinned === '1') {
                // 排布已恢复正常 → 撤掉之前的绝对定位，交还给 DSH 原生流式布局（避免留下僵死坐标）
                S(gear, 'position', 'static');
                S(gear, 'left', 'auto');
                S(gear, 'top', 'auto');
                S(gear, 'transform', 'none');
                S(gear, 'z-index', 'auto');
                try { delete gear.dataset.dshGearPinned; } catch (x) {}
              }
              opt.dataset.dshPoOk = '1';
            } catch (e) {}
          }

          // ---------- ③ 聊天框贴底（消除「滑到天上」）----------
          function pinComposer() {
            try {
              if (!isSmall()) return;
              var sb = document.querySelector('[class*="scrollBody"]');
              if (!sb) return;
              var seat = document.querySelector('[class*="composerSeat"]');
              if (!seat || seat.parentElement !== sb) return;
              var cs = null;
              try { cs = getComputedStyle(sb); } catch (e) { return; }
              if (cs.display.indexOf('flex') === -1) return;
              // 容器没有滚动余量 = 内容不足一屏 → 此时 sticky 失效，composer 会浮到中间
              if ((sb.scrollHeight - sb.clientHeight) > 4) return;
              var gap = Math.round(sb.getBoundingClientRect().bottom - seat.getBoundingClientRect().bottom);
              var mb = 0;
              try { mb = parseFloat(getComputedStyle(seat).marginBottom) || 0; } catch (e) {}
              if (gap > mb + 4) {
                S(seat, 'margin-top', 'auto');
                seat.dataset.dshPinned = '1';
              }
              S(sb, 'overscroll-behavior', 'contain');
            } catch (e) {}
          }

          // ---------- ④ 子智能体徽标（那个「⌄」）+ 智能体团队按钮：统一精确摆位 ----------
          // 注意：不能用固定 right 值 —— 实测这两个按钮的 offsetParent 只有 418px 宽（视口 430），
          // 固定 right 会系统性偏 12px。所以这里用「先给 0、量出真实位置、再按目标纠偏」的方式。
          function placeAbs(el, targetRight, forceWidth) {
            try {
              S(el, 'position', 'absolute');
              S(el, 'left', 'auto');
              S(el, 'top', '50%');
              S(el, 'transform', 'translateY(-50%)');
              S(el, 'margin', '0');
              S(el, 'z-index', '6');
              if (forceWidth) {
                S(el, 'width', forceWidth + 'px');
                S(el, 'min-width', '0');
                S(el, 'padding', '0');
                S(el, 'box-sizing', 'border-box');
              }
              S(el, 'right', '0px');
              var r = el.getBoundingClientRect();
              if (r.width < 2) return false;
              S(el, 'right', Math.round(r.right - targetRight) + 'px');
              return true;
            } catch (e) { return false; }
          }

          function moveAgentBadge() {
            try {
              if (!isSmall()) return;
              var header = document.querySelector('header');
              if (!header) return;
              var hw = header.getBoundingClientRect().width;
              if (hw < 300) return;
              // 标题容器收窄 28px：实测标题文字只用到 x≈293，容器到 322，收窄不影响标题显示，
              // 但能给右侧那排动作按钮让出位置（否则 430 宽下根本排不下）。
              var nav = header.querySelector('nav');
              if (nav) {
                var nr = nav.getBoundingClientRect();
                if (nr.width > 210) S(nav, 'width', '228px');
              }
              var jobs = header.querySelector('button[aria-label*="后台任务"]');
              var badge = header.querySelector('button[aria-label*="子智能体"]');
              var team = header.querySelector('button[aria-label*="智能体团队"]');
              // 🔴 v1.0.131(97)：动态计算右侧模块间距，根治「后台任务与智能体按钮重叠」（老总 17:38/19:27 反馈）。
              // 右侧抽屉开关占用最右侧 38px (hw - 42)；
              // 从右往左动态摆放：
              // 1. 团队按钮 (width 32px) 放置在 hw - 48；
              // 2. 徽标按钮 (width 22px) 放置在 hw - 74；
              // 3. 后台任务按钮/胶囊：动态测量其实际渲染宽度 jw，放置在 (hw - 78 - jw)，留足 6px 间隙！
              // 这样无论后台任务是 22px 还是 152px，绝对不会与智能体按钮发生重叠碰撞！
              if (team && team.parentElement && team.parentElement !== header) {
                placeAbs(team.parentElement, hw - 46, 32);
              }
              if (badge && badge.parentElement && badge.parentElement !== header) {
                if (badge.dataset.dshBadgeTight !== '1') {
                  S(badge, 'width', '22px');
                  S(badge, 'min-width', '0');
                  S(badge, 'padding', '0');
                  S(badge, 'box-sizing', 'border-box');
                  badge.dataset.dshBadgeTight = '1';
                }
                placeAbs(badge.parentElement, hw - 72, 22);
              }
              if (jobs && jobs.parentElement && jobs.parentElement !== header) {
                var jwrap = jobs.parentElement;
                /* 🔴 R32（v1.0.131(101)）：placeAbs 会把 wrapper 宽度冻结在上一帧测量值，
                   而按钮在冻结宽度内被裁剪/溢出后，getBoundingClientRect 量到的永远是
                   冻结值 —— 「转圈圈时 32px → 长文本渲染后仍 32px」的死循环（探针
                   _probe_r23_trace.js 逐 tick 实锤：wrapper 恒 32px、right:72px 不再更新）。
                   修法：测量前先解冻 wrapper（width:auto → 绝对定位收缩包住按钮自然宽度），
                   同一 JS 任务内量完立即写回，不产生中间帧，零抖动。 */
                if (jwrap.style.width) S(jwrap, 'width', 'auto');
                var jw = jobs.getBoundingClientRect().width;
                if (!(jw > 10)) jw = 32;
                /* 🔴 R32：胶囊宽度上限 40vw —— 「1 个后台任务运行中」在 375~430 全档完整显示，
                   数字永不截断；更极端文本由按钮级 overflow+ellipsis 省略号兜底（见 CSS）。 */
                var capJw = Math.round(hw * 0.4);
                if (jw > capJw) jw = capJw;
                /* 🔴 R32：右缘恒定 hw-102（= 子智能体徽标左缘 hw-94 再留 8px 安全间隙）。
                   旧公式 hw-(48+jw) 的右缘随 jw 漂移：jw 小（转圈圈 28~32px）时右缘落在
                   hw-76~hw-80，直接压住徽标车位 [hw-94,hw-72] 并啃到团队按钮 [hw-78,hw-46]；
                   jw 大（满文本 130px+）时又把整颗胶囊推到标题区正上方。
                   固定车位后胶囊只会向左伸展，与右侧按钮列恒保 8px，徽标出现/消失也不跳位。 */
                placeAbs(jwrap, hw - 102, Math.round(jw));
                /* 🔴 R32b：把冻结宽度持久化，供 fixHeaderFit 算术推导标题预留
                   （车位左缘 = hw-102-jw 是恒等式，React 流式重挂载打回流内的瞬时态
                   再也污染不了预留 → 标题不再「省略/展开」横跳）。 */
                window.__dshJobsW = Math.round(jw);
              }
              if (!jobs) {
                /* 🔴 R32b：胶囊消失须三拍确认才清账 —— 流式重挂载的瞬时卸载只有一拍，
                   立即清账会让标题预留闪落闪涨。连续 3 拍不见胶囊才认定真消失
                   （任务结束/切会话），此后标题预留回落、恢复流内候选实测。 */
                window.__dshJobsMiss = (window.__dshJobsMiss || 0) + 1;
                if (window.__dshJobsMiss >= 3) window.__dshJobsW = 0;
              } else {
                window.__dshJobsMiss = 0;
              }
            } catch (e) {}
          }

          // ---------- ① 越界浮层回收 ----------
          // ⚠️ 管辖划分（关键，避免两处同时写 left/right 互相打架）：
          //   shim_00 的 installMobileLayoutWatchdog() 负责 [role=listbox|dialog] 与
          //   menu / modal / popup / dropdown / dialog / _portal_ 名单；本函数**只补它漏掉的**浮层类型。
          //   因此下面的 OVER_SEL 里刻意不含上述关键词，WD_SEL 命中则直接跳过。
          //   🔴 R111（2026-12-06）：会话右键菜单 [role="menu"] 已从 shim_00 TARGET_SELECTOR 移除，
          //      定位交还 DSH 原生；但本 skip list **刻意保留** [role="menu"]，让越界回收也不碰它。
          //      两条注入通道一致放手，才算真正「零干预」。
          var OVER_SEL = '[role="tooltip"],'
            + '[class*="popover" i],[class*="tooltip" i],[class*="sheet" i],[class*="picker" i],'
            + '[class*="overlay" i],[class*="layer" i],[class*="floating" i],'
            + '[class*="popper" i]:not([class*="_portal_"]),'
            + '[data-radix-popper-content-wrapper],[data-floating-ui-portal],[data-popper-placement]';
          // shim_00 watchdog 管辖的名单：元素「自身」命中即跳过（防双写）
          var WD_SEL = '[role="menu"],[role="listbox"],[role="dialog"],[data-menu-material],[data-menu-surface],'
            + '[class*="menu"],[class*="modal"],[class*="popup"],[class*="dropdown"],[class*="dialog"]';

          function clampOverlays() {
            try {
              if (!isSmall()) return;
              var w = vw();
              var hgt = vh();
              if (w < 200 || hgt < 200) return;
              var cands = [];
              var seen = null;
              try { seen = new WeakSet(); } catch (e) { seen = null; }
              function push(e) {
                if (!e || e.nodeType !== 1) return;
                if (seen) { if (seen.has(e)) return; seen.add(e); }
                cands.push(e);
              }
              var list = null;
              try { list = document.querySelectorAll(OVER_SEL); } catch (e) {}
              if (list) { for (var i = 0; i < list.length; i++) push(list[i]); }
              // 浅层兜底：浮层几乎都挂在 portal 容器下（body 浅层）；深挖会白扫几千个正常元素
              (function shallow(root, depth) {
                var kids = root.children;
                for (var j = 0; j < kids.length; j++) {
                  var c = kids[j];
                  push(c);
                  if (depth > 1) shallow(c, depth - 1);
                }
              })(document.body, 7);

              var t0 = nowMs();
              var hits = null;
              var n = cands.length > 3000 ? 3000 : cands.length;
              for (var k = 0; k < n; k++) {
                // 时间预算保护：单次最多占用主线程约 30ms，剩下的交给下一轮
                if ((k & 127) === 127 && nowMs() - t0 > 30) break;
                var e = cands[k];
                if (e.closest && e.closest('[data-mobile-nav]')) continue;   // App 自身 chrome
                var isW = false;
                try { isW = e.matches(WD_SEL); } catch (x) {}
                if (isW) continue;                                          // 归 shim_00 watchdog 管
                if (e.children.length === 0) continue;                      // 空容器不是浮层
                var s = null;
                try { s = getComputedStyle(e); } catch (x) { continue; }
                if (s.position !== 'fixed' && s.position !== 'absolute') continue;
                if (s.display === 'none' || s.visibility === 'hidden' || s.opacity === '0') continue;
                if (s.pointerEvents === 'none') continue;
                var b = e.getBoundingClientRect();
                if (b.width < 80 || b.height < 28) continue;
                // 纵向必须与视口有交集（否则是屏外隐藏层，别去动它）
                if (b.bottom <= 8 || b.top >= hgt - 8) continue;
                // 水平方向完全在屏外（抽屉 / 右侧边栏 / 屏外隐藏层）→ 一律不碰
                if (b.right <= 8 || b.left >= w - 8) continue;
                // 未越界（留 4px 容差避开亚像素噪声）→ 不动
                if (b.left >= -4 && b.right <= w + 4) continue;
                (hits || (hits = [])).push(e);
              }
              if (!hits) return;
              // 先收集、后统一写入（避免边读边写造成布局抖动）
              for (var m = 0; m < hits.length; m++) {
                var el = hits[m];
                var r = el.getBoundingClientRect();
                if (r.left >= -4 && r.right <= w + 4) continue;
                S(el, 'box-sizing', 'border-box');
                S(el, 'max-width', (w - 16) + 'px');
                S(el, 'max-height', (hgt - 24) + 'px');
                S(el, 'overflow-y', 'auto');
                if (r.left < -4) {
                  S(el, 'left', '8px');
                  S(el, 'right', 'auto');
                } else {
                  S(el, 'right', '8px');
                  S(el, 'left', 'auto');
                }
                el.dataset.dshClamped = '1';
              }
              // 第二趟：若该浮层其实靠父级 / transform 定位（写 left/right 无效），
              // 用 margin-left 把它硬拽回视口内（margin 位移不会破坏已有 transform）。
              for (var q = 0; q < hits.length; q++) {
                var e2 = hits[q];
                if (e2.dataset.dshClamped !== '1') continue;
                var r2 = e2.getBoundingClientRect();
                var dx = 0;
                if (r2.left < -4) dx = 8 - r2.left;
                else if (r2.right > w + 4) dx = (w - 8) - r2.right;
                if (dx !== 0) S(e2, 'margin-left', Math.round(dx) + 'px');
              }
            } catch (e) {}
          }

          // ---------- 调度 ----------
          // cheap()（②③④）几乎零成本，可以每次都跑，保证 React 重建后立即复位；
          // clampOverlays() 要扫浅层候选，较重，限「每轮交互」内的次数。
          // ⚠️ runs 必须在每次点击时清零：老总是「打开 App 很久之后」才点设置→插件市场，
          //    若总次数一次性用光，弹层出现时回收逻辑已经不跑了。
          var timer = 0, runs = 0, MAX_RUNS = 10, DWELL = 600;
          function cheap() { alignOptGear(); pinComposer(); moveAgentBadge(); }
          function full() { cheap(); if (runs < MAX_RUNS) { runs++; clampOverlays(); } }
          function run() { full(); }
          function schedule() {
            if (timer) clearTimeout(timer);
            timer = setTimeout(function () { timer = 0; run(); }, DWELL);
          }
          function boot() { cheap(); schedule(); }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
          else boot();
          window.addEventListener('load', boot);
          window.addEventListener('resize', schedule, { passive: true });
          window.addEventListener('orientationchange', function () { setTimeout(schedule, 300); });
          // 🔴 v1.0.107 修正一个「从来就没生效过」的静默缺陷：本脚本在 documentStart 执行，
          //    此刻 document.documentElement 还是 null（实测 de=false / readyState=loading），
          //    直接 observe 会抛 TypeError: parameter 1 is not of type 'Node' 并被下面的 catch 吞掉
          //    → 观察器从头到尾没装上（实测 fires=0）。必须等 documentElement 就绪再观察
          //    （shim_00 的 watchdog 早就用同样的等待模式修过，shim_11/14/15/16 当年漏了）。
          (function startObserve() {
            if (!document.documentElement) { setTimeout(startObserve, 16); return; }
            try { new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true }); } catch (e) {}
          })();
          // 弹层多数是「点出来的」→ 点击后单独补一次，并重置 clamp 预算（保证弹层出现时它一定在跑）
          try { document.addEventListener('click', function () { runs = 0; setTimeout(schedule, 260); }, true); } catch (e) {}
          setTimeout(run, 1200);
          setTimeout(run, 3500);
          window.__dshMobilePolishRun = full;
        })();
        """
        ,
        """
        // ===== shim_18（v1.0.131）：会话页时间线「多行文字互相重叠」根治 =====
        // 老总 2026-10-21 02:06 截图报障：运行命令/思考行标题超过两行就重叠。
        // 根因链（四证据闭环，详录 REGRESSION.md R22）：
        //   ① 时间线行（思考/运行命令/工具调用）行盒被 contain:size 定死 24px；
        //   ② 行内文字用 TextShimmer 渲染，running 时多渲染一层「装饰副本」
        //      （span[inert]，浅灰 shimmer 色——与截图第二行颜色更浅吻合）；
        //   ③ 副本文字经 [data-shimmer-text]::after 渲染，继承链上无 white-space:nowrap
        //      → 长标题在副本里折成两行（真实内容链全程 nowrap+ellipsis 永不折）；
        //   ④ 副本层靠 overflow:clip + mask-image + transform 动画裁剪，iOS WebKit
        //      合成层上该组合会失效 → 折出来的第二行溢出 24px 行盒压到下一行。
        // 修法：iOS 上整层禁用装饰副本（只损失扫光动画，反而减轻 WebKit 合成负担）；
        //       并给副本文字与行内真实文字补 nowrap 兜底。
        // 铁律合规：全用 React 稳定属性锚定（data-shimmer/data-shimmer-text/inert），
        //       零 CSS Module 哈希类名；带 isDSH 判据 + 3s 定时器兜底。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            // 1) 装饰副本层整层隐藏（含扫光动画），幽灵文字从此不存在
            'span[data-shimmer] > span[inert] { display: none !important; }',
            // 2) 副本文字（::after 继承 span 的 white-space）强制单行，双保险
            'span[data-shimmer-text] { white-space: nowrap !important; }',
            // 3) 行内真实文字兜底钳制（无论 DSH 哪套模块 CSS 是否到位都不许折行）
            'span[data-shimmer] span[class*="_label"],',
            // 🔴 build 81 修正：原选择器写成了 span[data-shimmer] span[class*="_summary"]，但 DOM 里 summary/summaryText 是
            //   TextShimmer(span[data-shimmer]) 的【祖先】而不是后代 → 该条兜底从来命中 0 次，
            //   这是 shim_18 当年修完仍然叠印的真正原因。现去掉祖先限定。
            '[class*="_summaryText"],',
            '[class*="_summary"] {',
            '  min-width: 0 !important;',
            '  max-width: 100% !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            // 4) 🔴 build 81 新增：真机上真正折行的是 TextShimmer 内部层级：
            //    .content 是 display:flex 且子项 min-width:0 允许收缩，.text 自身无 nowrap
            //    → 窄屏下长摘要在组件内部折成 2 行，而官方未展开态行盒被 contain:size + height:24px 定死
            //    → 第二行溢出 18px 压到下一行（真机截图多行叠印的实测根因）。
            //    这里把 shimmer 组件内所有层级统一锁单行，恢复官方「单行截断」设计。
            '[data-shimmer], [data-shimmer] span, [data-shimmer] span[class*="_text"] {',
            '  white-space: nowrap !important;',
            '}',
            // 5) 🔴 build 81 根治（真机叠印的最后一环）：官方 .VmGLcq_row 只写了 overflow:hidden，没有 display:flex；
            //    而 summary 带的 flex:auto 是给 flex 容器用的。结果 block row 里 summary 是 inline、
            //    里面又是 display:block 的 summaryText → inline 裹 block 会被拆成两个行盒（实测摘要高 38px），
            //    而未展开态行盒由 contain:size + height:24px 定死 → 第二行溢出 18px，
            //    压到下一行，就是老总 2026-10-22 10:04 真机截图那团互相叠印的文字。
            //    修法：row 改 flex（summary 成 flex item，flex:auto 生效，自动吸收余下宽）
            //    + summary/summaryText 锁单行截断 → 实测行高回到 24px、summary 20px 单行、右缘卡边零溢出。
            //    锚点全用 React 稳定属性 data-variant（think/others），零 CSS Module 哈希类名。
            '[data-variant="think"] [class*="_row"], [data-variant="others"] [class*="_row"] {',
            '  display: flex !important;',
            '  align-items: center !important;',
            '  overflow: hidden !important;',
            '}',
            '[data-variant="think"] [class*="_summary"], [data-variant="others"] [class*="_summary"],',
            '[data-variant="think"] [class*="_summaryText"], [data-variant="others"] [class*="_summaryText"] {',
            '  min-width: 0 !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  white-space: nowrap !important;',
            '}',
            // ── 排队消息行（QueueDock）防叠印：预览单行省略号，长文字绝不折行 ──
            '[data-queue-dock] [class*="_row"] {',
            '  flex-wrap: nowrap !important;',
            '  min-width: 0 !important;',
            '}',
            '[data-queue-dock] [class*="_preview"], [data-queue-dock] [class*="_preview"] * {',
            '  min-width: 0 !important;',
            '  max-width: 100% !important;',
            '  overflow: hidden !important;',
            '  white-space: nowrap !important;',
            '  text-overflow: ellipsis !important;',
            '}',
            '[data-queue-dock] [class*="_preview"] {',
            '  flex: 1 1 auto !important;',
            '}',
            // ── 排队条叠印真凶：官方 panel:before 毛玻璃只写了无前缀 backdrop-filter，
            // iOS<=16 WKWebView 只认 -webkit-backdrop-filter → 模糊失效 → 底层 GoalBar 透视。
            // 补前缀恢复官方「叠层+毛玻璃」设计；panel 再兜底一层同色背景双保险。
            '[data-queue-dock] {',
            '  position: relative !important;',
            '  z-index: 2 !important;',
            '}',
            '[data-queue-dock] [class*="_panel"]:before {',
            '  -webkit-backdrop-filter: var(--dsw-menu-backdrop-filter, blur(20px)) !important;',
            '  backdrop-filter: var(--dsw-menu-backdrop-filter, blur(20px)) !important;',
            '}',
            '[data-queue-dock] [class*="_panel"] {',
            '  background: var(--dsw-specific-menu, #232326) !important;',
            '  -webkit-backdrop-filter: var(--dsw-menu-backdrop-filter, blur(20px)) !important;',
            '  backdrop-filter: var(--dsw-menu-backdrop-filter, blur(20px)) !important;',
            '}',
            // ── v1.0.131(89) 运行命令/工具调用行锁单行（老总真机 23:05：「命令输出超过一行的还是重叠」）──
            //   因果实锤（Chromium 摘注入对比）：__dshMobileFit build 81 的 [class*="_text_"] pre-wrap 通配
            //   命中行标题 _text_1rdzk_17（同元素还挂 VmGLcq_title），长命令在官方 24px 定高
            //   _row_k7ery_26（overflow:hidden）行盒里折出第二行 → 与相邻行叠印。
            //   摘掉注入 ws 由 pre-wrap 恢复 normal —— 因果闭合。
            //   data-disclosure-row 是 React 语义属性（跨版本稳定），未展开态锁单行+省略号；
            //   展开态（祖先 data-expanded）还回 pre-wrap，展开阅读不受影响。
            '[data-disclosure-row="true"] [class*="_text_"] {',
            '  white-space: nowrap !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '  min-width: 0 !important;',
            '}',
            '[data-expanded] [data-disclosure-row="true"] [class*="_text_"],',
            '[data-disclosure-row="true"][data-expanded] [class*="_text_"] {',
            '  white-space: pre-wrap !important;',
            '}'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            if (!isDSH()) { return; }
            if (document.getElementById('dsh-ios-shimmer-fix')) { return; }
            try {
              var st = document.createElement('style');
              st.id = 'dsh-ios-shimmer-fix';
              st.textContent = CSS;
              document.head.appendChild(st);
            } catch (e) {}
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();
        """
        ,
        """
        // ===== shim_19（v1.0.131）：插件 toast 弹窗整治（老总 2026-10-21 08:32 报障）=====
        // 症状：Our Free Model 的「插件已热重载（第 N 次）」toast 全宽压在底部，
        //       盖住费用明细与输入区，驻留 12 秒（holdMs:12000），且插件反复热重载反复弹。
        // 结构（插件自有稳定类名，非 CSS Module 哈希，跨版本安全）：
        //   .ofm_toasts（宿主，fixed right:18 bottom:18 z-index:1200 max-width:380px）
        //   .ofm_toast / .ofm_toasttitle / .ofm_toastbody / .ofm_toastactions / .ofm_toastclose
        // 整治：① 「插件已热重载」纯信息提示 2 秒自动收走（版本信息面板里本就有）；
        //       ② 全部 toast 紧凑化：宽 ≤64vw、11px 字号、容器不挡点击（卡片自持）；
        //       ③ 公告/升级/错误（warn/urgent）toast 内容与驻留不动，只压样式。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            '.ofm_toasts { pointer-events: none !important; }',
            '.ofm_toast {',
            '  max-width: 64vw !important;',
            '  font-size: 11px !important;',
            '  line-height: 15px !important;',
            '  padding: 8px 10px 8px 12px !important;',
            '  pointer-events: auto !important;',
            '}',
            '.ofm_toast .ofm_toasttitle { font-size: 11px !important; }',
            '.ofm_toast .ofm_toastbody { font-size: 11px !important; }',
            '.ofm_toast .ofm_toastactions .ofm_btn { font-size: 11px !important; padding: 3px 8px !important; }'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            if (!isDSH()) { return; }
            if (!document.getElementById('dsh-ios-ofm-toast-fix')) {
              try {
                var st = document.createElement('style');
                st.id = 'dsh-ios-ofm-toast-fix';
                st.textContent = CSS;
                document.head.appendChild(st);
              } catch (e) {}
            }
            // 「插件已热重载」提示 2 秒自动收走；记录已启动收走的卡片防重复定时
            try {
              var toasts = document.querySelectorAll('.ofm_toast');
              for (var i = 0; i < toasts.length; i++) {
                var card = toasts[i];
                if (card.__dshSwept) { continue; }
                var body = card.querySelector('.ofm_toastbody');
                var txt = body ? (body.textContent || '') : '';
                if (txt.indexOf('插件已热重载') !== -1) {
                  card.__dshSwept = true;
                  (function (c) { setTimeout(function () { try { c.remove(); } catch (e) {} }, 2000); })(card);
                }
              }
            } catch (e) {}
          }
          apply();
          setInterval(function () { apply(); }, 1000);
        })();

        """
        ,
        """
        // ===== shim_20（v1.0.131）：会话框周边第三方插件手机端布局收敛 =====
        // 老总 2026-10-21 08:41 双截图报障：手机窄屏把插件全堆在会话框装不下——
        //   ① 积分胶囊（dcc-btn）24px 高与行内控件不齐；
        //   ② 优化/撤回/齿轮换行后第二行右端与发送按钮重叠（发送钮垂直居中于两行高的
        //      trailing 容器，第二行右端正好进入其范围）；
        //   ③ 费用明细按钮（cm-stat-entry）与网关/余额胶囊（cm-bbox）大灰边框
        //      在底部统计行格格不入。
        // 锚点全部为插件自有稳定类名/语义后缀（dcc- / cm- / standardControls），零构建哈希。
        // 只做收敛不挪位：桌面端零影响（这些规则只随 App 注入）。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            // ① 积分胶囊对齐行高（24 → 28，居中）
            '.dcc-btn { height: 28px !important; align-self: center !important; border-radius: 8px !important; }',
            // ②（v1.0.131(91) 删除）原 `standardControls { padding-right: 48px }`：
            //   这条硬给工具行右侧扣掉 48px —— 真机 430pt 下工具行本就紧张（+ 语音 盾 模型 优化 齿轮 发送），
            //   再扣 48px 直接把元素挤成叠印（老总 03:47 截图 W@tON/模型按钮错乱）。布局交回官方。
            // ③ 费用明细按钮融入统计行：去大灰框，降为小字轻按钮（纯视觉，不挪位）
            '.cm-stat-entry {',
            '  font-size: 11px !important;',
            '  padding: 3px 9px !important;',
            '  border: none !important;',
            '  background: transparent !important;',
            '  box-shadow: none !important;',
            '  color: var(--dsw-alias-label-tertiary) !important;',
            '  flex: none !important;',
            '  margin-right: 4px !important;',
            '  white-space: nowrap !important;',
            '}',
            // ③ 网关/余额胶囊同步淡化：去边框去底色小字号，信息保留可点
            '.cm-bbox {',
            '  border: none !important;',
            '  background: transparent !important;',
            '  box-shadow: none !important;',
            '  font-size: 11px !important;',
            '  padding: 0 2px !important;',
            '  gap: 4px !important;',
            '}',
            '.cm-bbox .cm-mm-title, .cm-bbox .cm-gw-sub { font-size: 11px !important; }'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            // 🔴 v1.0.131(91)：style id 由 dsh-ios-composer-fit 改为独立 dsh-ios-visual-fit ——
            //   旧 id 与 shim_24 撞车（shim_24 拆除器每 tick 删它、本块每 3s 插回来，互删互插）。
            //   本块只剩纯视觉收敛（胶囊行高/费用明细淡化），不再影响布局。
            if (!isDSH()) { return; }
            if (document.getElementById('dsh-ios-visual-fit')) { return; }
            try {
              var st = document.createElement('style');
              st.id = 'dsh-ios-visual-fit';
              st.textContent = CSS;
              document.head.appendChild(st);
            } catch (e) {}
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();

        """
        ,
        """
        // ===== shim_21（v1.0.131）：插件条上移一行（老总 2026-10-21 11:09 定案方案）=====
        // 老总要求：原会话框内容（输入框 / ＋ / 优化 / 齿轮 / 模型选择器 / 发送钮）一律不动，
        // 第三方插件元素（积分胶囊 dcc-root、费用明细 cm-stat-entry、网关/余额 cm-bbox）
        // 统一挪到输入卡【顶部新增的一行插件条】上，不再跟会话框控件挤同一行。
        // 几何依据（2026-10-21 11:00 Chromium 实测 430×932）：
        //   VERcba_card(16,790,396×98, position:relative)
        //     ├ VERcba_row(846) → VERcba_tools(851, 189×28) 内含 dcc-root 胶囊
        //     └ VERcba_dock(888, 396×40) 内含 cm-stat-entry / cm-bbox
        //   锚点：dcc-root 的最近 positioned 祖先 = _card；cm-* 的 = composerSeat（顶部与 _card 同高）。
        // 只用插件自有稳定类名（dcc-/cm-）+ 语义后缀 [class*="_card"]，零构建哈希。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            // ① 输入卡顶部腾出 34px 插件条（卡片高度自适应增长，内部控件相对位置不变）
            '[class*="composerStack"] [class*="_card"] { padding-top: 34px !important; }',
            // ②（v1.0.131(90) 移除）dcc-root 实为官方「模型选择器」而非积分胶囊 —— 老总真机
            //   02:06 报「模型选择按钮成了悬浮按钮、看不到」：它被引擎 absolute 搬到插件条位。
            //   老总定调「这个按钮应该固定在会话框」→ dcc-root 全链退出插件条机制，回原生流。
            // ③ 费用明细 → 插件条右侧
            '.cm-stat-entry {',
            '  position: absolute !important;',
            '  right: 12px !important;',
            '  top: 7px !important;',
            '  z-index: 3 !important;',
            '}',
            // ④ 网关/余额胶囊 → 插件条中右（限宽防撞胶囊）
            '.cm-bbox {',
            '  position: absolute !important;',
            '  right: 92px !important;',
            '  top: 7px !important;',
            '  z-index: 3 !important;',
            '  max-width: 150px !important;',
            '}',
            // ⑤ 插件条内元素禁止撑高输入卡（v1.0.131(90)：dcc-root 已回原生流，不再限高）
            '.cm-stat-entry, .cm-bbox { max-height: 24px !important; }'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            // 🔴 v1.0.131(91) 停用（老总 2026-10-23 03:47：「会话框所有按钮位置和插件完全错乱重叠、
            //   模型选择按钮都没了……可能悬浮会话框根本逻辑有问题，你自己修改新方案」）：
            //   「插件条搬位」整套机制是在劫持官方布局 —— shim_21 撑 padding-top、shim_23 用
            //   transform 把优化胶囊视觉上移 85px（但仍占工具行 85px 布局宽度）、shim_24 引擎再
            //   absolute 抢位，三者叠加。真机装了 dsh-po-capsule 后工具行被挤爆 → W@tON/模型按钮叠印。
            //   沙箱永远复现不出（沙箱没装该插件）—— 这正是「沙箱绿真机错」的老根。
            //   新方案：不再搬任何元素，布局全权交回 DSH 官方；本块只负责拆掉自己过去的注入。
            try {
              var old = document.getElementById('dsh-ios-plugin-strip');
              if (old) { old.remove(); }
            } catch (e) {}
            return;
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();

        """
        ,
        """
        // ===== shim_22（v1.0.131）：插件条融合去底 + 模型选择器限宽防压发送钮 =====
        // 老总 2026-10-21 12:18 反馈两点：
        //   ① 插件和胶囊背景模块和会话框格格不入（费用明细白底浮块、积分胶囊白底描边）
        //   ② 模型下箭头和发送确认按钮重叠
        // 实测依据（2026-10-21 12:16 Chromium 430x932，注入 shim_21 后）：
        //   .cm-stat-entry bg=rgb(255,255,255) border=rgba(0,0,0,0.04) 1px radius=8px → 白卡上白块
        //   .dcc-root 本身透明但内层子元素带白底胶囊
        //   ofm 模型选择器 trigger(ofTiQG_trigger) 右缘 378 > 发送钮 primary 左缘 370 → 重叠 8px
        //     （trigger 溢出 standardControls 容器右缘 358，属 flex 溢出，必须直接限宽 trigger）
        // 修复：插件条三元素全部透明融入；模型选择器 max-width:150px（右缘 357，与发送钮留 13px）。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            // ① 费用明细：去白底/边框/阴影，淡化成次要文字融入插件条
            '.cm-stat-entry {',
            '  background: transparent !important;',
            '  border: none !important;',
            '  box-shadow: none !important;',
            '  font-size: 11px !important;',
            '  color: var(--dsw-alias-label-tertiary, #8a8f99) !important;',
            '}',
            // ② 网关/余额胶囊：同步透明
            '.cm-bbox {',
            '  background: transparent !important;',
            '  border: none !important;',
            '  box-shadow: none !important;',
            '}'
            // ③（v1.0.131(90) 移除）dcc-root=模型选择器，已回原生流，官方外观不再剥离
            // ④（v1.0.131(94) 删除）原「模型选择器限宽 150px」规则整条移除 ——
            //    老总 2026-10-23 12:33：「会话框底原生的 + 完全权限 和 模型选择按钮。
            //    不是悬浮，是和会话框一体的。」原生按钮的宽度归官方 flex，
            //    App 侧既不限宽也不改 flex；插件全部搬走后实测模型按钮有全宽 303px。
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            // 🔴 v1.0.131(91) 停用（同 shim_21：布局劫持整套下线，交回官方原生布局）
            try {
              var old = document.getElementById('dsh-ios-plugin-strip-merge');
              if (old) { old.remove(); }
            } catch (e) {}
            return;
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();

        """
        ,
        """
        // ===== shim_23（v1.0.131）：插件条整体背景模块 + 一行水平对齐（含 prompt 插件胶囊）=====
        // 老总 2026-10-21 14:18 反馈：插件条元素没有水平一致，要一行排过去 + 背景模块，包括 prompt 插件。
        // 实测依据（2026-10-21 14:30 Chromium 430x932，注入 shim_21/22 后）：
        //   dcc-root 高 24 顶 769（中心 781）、cm-stat-entry 高 36 顶 771（中心 789）→ 中心差 8px 不齐
        //   dsh-po-capsule（prompt 优化+齿轮）在输入行 [110,852,85x26]，定位祖先 static 可 transform 1:1 平移
        // 方案：
        //   ① 卡片 padding-top 34→40，顶部放 36px 高浅灰圆角背景条（::before，z:1，插件元素 z:3）
        //   ② dcc(积分)/po(prompt 插件)/cm(费用明细) 三元素中心统一、一行排过去、间距 8px 零重叠
        //   ③ 坐标基准：dcc 祖先=_card(left16)；cm-* 祖先=composerSeat(left0) —— left 差 16 已校准
        //   ④ 输入行只剩 +/盾牌/模型选择器/发送钮，sc y=851 与 primary y=846 逐像素不变
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            // ① 插件条背景模块（卡片顶 4px 起 36px 高浅灰圆角条）
            //    ⚠️ 注意：本块 v1.0.131(91) 起 apply() 已停用（只拆旧注入、不再注入 CSS）——
            //    R56 的会话栈按钮收缩三件套已迁往主样式表（活），勿在这里加布局规则。
            '[class*="composerStack"] [class*="_card"] {',
            '  position: relative !important;',
            '  padding-top: 40px !important;',
            '}',
            '[class*="composerStack"] [class*="_card"]::before {',
            '  content: " " !important;',
            '  position: absolute !important;',
            '  left: 6px !important;',
            '  right: 6px !important;',
            '  top: 4px !important;',
            '  height: 36px !important;',
            '  background: rgba(15, 23, 42, 0.05) !important;',
            '  border-radius: 18px !important;',
            '  z-index: 1 !important;',
            '  pointer-events: none !important;',
            '}',
            // ②（v1.0.131(90) 移除）dcc-root=模型选择器，退出插件条回会话框原生位
            // ③ prompt 插件胶囊（优化+齿轮）：transform 1:1 平移进插件条，第 2 位
            '[class*="composerStack"] .dsh-po-capsule {',
            '  position: relative !important;',
            '  transform: translate(24px, -85px) !important;',
            '  height: 26px !important;',
            '  z-index: 3 !important;',
            '}',
            // ④ 费用明细：第 2 位（v1.0.131(90) dcc 退出后左移补位 227→117：po 胶囊占 24..109，+8 间距；
            //   引擎态会被 layout() inline 覆盖，此处仅为静态兜底）
            '.cm-stat-entry {',
            '  position: absolute !important;',
            '  left: 117px !important;',
            '  right: auto !important;',
            '  top: 4px !important;',
            '  height: 36px !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  white-space: nowrap !important;',
            '  z-index: 3 !important;',
            '}',
            // ⑤ 网关/余额：第 4 位（出现时自动入列）
            '.cm-bbox {',
            '  position: absolute !important;',
            '  left: 291px !important;',
            '  right: auto !important;',
            '  top: 9px !important;',
            '  height: 26px !important;',
            '  max-height: 26px !important;',
            '  display: inline-flex !important;',
            '  align-items: center !important;',
            '  z-index: 3 !important;',
            '}'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            // 🔴 v1.0.131(91) 停用（关键一条）：本块把 dsh-po-capsule 用
            //   transform:translate(24px,-85px) 视觉上移到插件条，**但仍占工具行 85px 布局宽度**
            //   → 真机工具行被挤爆（老总 03:47 截图 W@tON/模型按钮叠印、hero 模型按钮被挤没）。
            //   布局交回官方，本块只负责拆掉自己过去的注入。
            try {
              var old = document.getElementById('dsh-ios-plugin-strip-unified');
              if (old) { old.remove(); }
            } catch (e) {}
            return;
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();

        """
        ,
        """
        // ===== shim_24（v1.0.131）：插件条自动排队引擎 + 模型选择器自适应（通用摆放逻辑）=====
        // 老总 2026-10-21 15:28 反馈：①模型选择器压发送钮 ②插件条内优化胶囊压费用明细
        //   ③提问：其他玩家装别的插件怎么办，有没有摆放逻辑。
        // 根因（2026-10-21 15:20 Chromium 实测）：
        //   语音按钮插入 tools 后 sc 起点 110→150 右移 40px；而 dsh-po-capsule 在 shim_23 里用
        //   transform 上移到插件条【但仍占 flex 布局 85px 宽】→ sc 内容宽溢出
        //   → model 247..397 压 primary 370（重叠 27px）、poCapsule 174..259 压 cmStat 227（重叠 32px）。
        // 通用摆放逻辑（不写死任何插件坐标，任意插件自适应）：
        //   ① 插件元素一律脱流（absolute），不参与输入行 flex 布局 → 模型选择器自然左移、不压发送钮
        //   ② 自动发现：输入卡顶部 40px 插件带内、非 DSH 原生前缀的元素全部纳入（不认具体插件类名）
        //   ③ 从左到右按原有视觉顺序流式排布，间距 8px，垂直中心统一对齐插件条中线
        //   ④ 超出卡片右边界自动压缩 max-width（保底 60px），绝不越界、绝不重叠
        //   ⑤ 模型选择器 max-width:100% + flex:1 1 auto → 无论前面插件多宽都不越界
        //   ⑥ 幂等：inline 值不变就不写；每 900ms 复算（插件热重载/会话切换后自动归位）
        (function () {
          if (window.top !== window) { return; }
          // DSH 原生前缀：这些是框架自身构建产物，不是第三方插件，不纳入排队
          var NATIVE = ['VERcba_', '_727C8a_', 'ank0OG_', 'CZPbNW_', 'WBG7Rq_', 'NwyCaq_', 'VYXhfG_', 'dMHGga_', 'ZiQlkq_', 'YdIzba_', 'PPCmka_', 'WYye1W_', 'bqwwaa_', 'bqwvaa_', 'z4IYsq_', 'tklpSG_', 'JZoinq_', '7aoaqW_', 'ZKHwIG_', 'dsh-mobile-', 'dsh-ios-'];
          // 已知插件类名（优先纳入，保证插件未挂载时也不报错）
          // 🔴 v1.0.131(90)：移除 '.dcc-root' —— 它不是积分胶囊，是官方「模型选择器」！
          //   老总真机 02:06：「模型选择按钮成了悬浮按钮、点击打开错位重叠、应该固定在会话框」。
          //   根因：10-21 把它误判为第三方积分胶囊收入插件条，引擎 layout() 给它写
          //   position:absolute + data-dsh-pos 搬到卡片顶部 = 悬浮。模型选择器退出插件条机制。
          // 🔴 v1.0.131(93)：移除 '.dsh-po-capsule' —— 提示词优化胶囊（dsh-prompt-optimizer
          //   v1.5.0）已把自己的 slot 从 conversation.input.right 迁到
          //   conversation.session.header.actions（会话头部 tab 行右侧），会话框里不再有它。
          //   规范见 PLUGIN_LAYOUT_RULES.md「插件永不占会话框、永不压缩原生按钮」。
          //   插件自己合规后，shim 不得再接管它 —— 否则 releaseHijack 每 tick 清它的 inline
          //   （展开态的宽度/flex/display）会与插件自身渲染互相踩踏。
          var KNOWN = ['.cm-stat-entry', '.cm-bbox'];
          var GAP = 14, PAD_L = 14, PAD_R = 12, BAND = 40, MIN_W = 60;
          var CSS = [
            // 模型选择器自适应：永不越界压发送钮（老总 15:28 第一条）
            // 🔴 v1.0.131(89)：flex 0 0 auto 改 0 1 auto —— 真机 23:05 模型 pill 被钉在窄条上
            //   只剩「i-3.8」（不收缩 → 溢出父容器被裁）。改可收缩后：有富余显示全名，
            //   撤回/重优等挤占时优雅缩+省略号，绝不越父、绝不压发送钮（配合 label ellipsis）。
            '[class*="composerStack"] [class*="standardControls"] { min-width: 0 !important; }',
            '[class*="composerStack"] [class*="standardControls"] [class*="_trigger"] {',
            '  max-width: none !important;',
            '  min-width: 0 !important;',
            '  flex: 0 1 auto !important;',
            '  overflow: hidden !important;',
            '  text-overflow: ellipsis !important;',
            '}',
            // 🔴 v1.0.131(88) 兜底：引擎还没标位（data-dsh-pos）的插件元素一律退回原生 dock 流，
            //   禁止 shim_23 的静态 left/top（祖先 composerSeat 顶部 = 官方排队条那一行）把它们
            //   甩到排队消息行上叠印。引擎写入的是 inline !important，优先级高于本表，已标位者不受影响。
            // 🔴 v1.0.131(90)：dcc-root（模型选择器）改【无条件】static —— 旧装机真机上它已被
            //   引擎标位+写 inline，:not([data-dsh-pos]) 选择器放不过它；无条件规则压新注入，
            //   旧 inline 由 releaseDccRoot() 清（inline !important 优先级高于样式表，只能 JS 清）。
            '.dcc-root {',
            '.cm-stat-entry:not([data-dsh-pos]),',
            '.cm-stat-dock:not([data-dsh-pos]),',
            '.cm-bbox:not([data-dsh-pos]),',
            '.dsh-po-capsule:not([data-dsh-pos]) {',
            '  position: static !important;',
            '  left: auto !important;',
            '  right: auto !important;',
            '  top: auto !important;',
            '  transform: none !important;',
            '}'
          ].join('\\n');
          function isNativeCls(c) {
            for (var i = 0; i < NATIVE.length; i++) { if (c.indexOf(NATIVE[i]) === 0) { return true; } }
            return false;
          }
          function visible(el) {
            try {
              var cs = getComputedStyle(el);
              if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) === 0) { return false; }
              var r = el.getBoundingClientRect();
              return r.width > 8 && r.height > 8;
            } catch (e) { return false; }
          }
          function setImp(el, prop, val) {
            var cur = el.style.getPropertyValue(prop);
            var prio = el.style.getPropertyPriority(prop);
            if (cur !== val || prio !== 'important') { el.style.setProperty(prop, val, 'important'); }
          }
          function collect(card) {
            var out = [], seen = [];
            function grab(el) {
              if (!el || seen.indexOf(el) >= 0) { return; }
              if (!visible(el)) { return; }
              var dup = false;
              for (var k = 0; k < seen.length; k++) {
                if (seen[k].contains(el) || el.contains(seen[k])) { dup = true; break; }
              }
              if (dup) { return; }
              out.push(el); seen.push(el);
            }
            // v1.0.131b 抓取 v2：通配根类（不写死完整类名，插件热重载/小版本改后缀也抓得到）
            // 🔴 v1.0.131(88) 真凶：官方排队条 [data-queue-dock]（x1ZYoW_dock）在 composerStack 里
            //   DOM 更靠前，旧写法 querySelector('[class*="composerStack"] [class*="_dock"]') 命中排队条
            //   而不是会话框 dock（VERcba_dock）→ 费用明细/网关被判「不在 dock 内」踢出排队引擎，
            //   退回 shim_23 静态 left/top（祖先 composerSeat 顶部 = 排队条那一行）→ 正好叠在排队行上。
            //   实锤（Chromium 430x932 有排队条时）：cm inline left/top 均为空、computed top=4px、
            //   offsetParent=composerSeat(y608) → 渲染 y614，排队条 y610，同一行。
            //   修法：遍历所有 _dock，跳过排队条自身与其后代，取真正的会话框 dock。
            var qdEl = document.querySelector('[data-queue-dock]');
            var dockEl = null;
            (function () {
              var ds = document.querySelectorAll('[class*="composerStack"] [class*="_dock"]');
              for (var di = 0; di < ds.length; di++) {
                var d = ds[di];
                if (d.hasAttribute && d.hasAttribute('data-queue-dock')) { continue; }
                if (qdEl && qdEl.contains(d)) { continue; }
                dockEl = d; break;
              }
            })();
            // 归集作用域：card 与 dock 的共同父级（VERcba_root）。费用明细/网关挂在 dock 里、
            //   dock 又是 card 的兄弟，旧判据 card.contains 恒 false，只能靠 dockEl —— 一并纳入 blockEl。
            var blockEl = card.parentElement;
            // v1.0.131(90)：sels 移除 dcc-root —— 模型选择器不是插件，永不入列（见 KNOWN 注释）
            // v1.0.131(93)：sels 移除 dsh-po-capsule —— 优化胶囊已迁到会话头部（见 KNOWN 注释），
            //   不再属于会话框插件条的管辖对象；留在表里只是隐患（将来谁再放回底部就会被误抓搬位）。
            var sels = ['.cm-stat-entry', '[class*="cm-stat"]', '.cm-bbox', '[class*="cm-bbox"]'];
            for (var s = 0; s < sels.length; s++) {
              var cand = document.querySelectorAll(sels[s]);
              for (var c = 0; c < cand.length; c++) {
                var el = cand[c];
                // 只收会话框卡片内 / dock 内的，侧栏余额部件（cm-foot 等）不碰
                // v1.0.131(88)：排队条子树一律不碰（官方排队消息行绝不入插件条）
                if (qdEl && qdEl.contains(el)) { continue; }
                if (!(card.contains(el) || (blockEl && blockEl.contains(el)) || (dockEl && dockEl.contains(el)))) { continue; }
                // 通配防重：祖先若也是插件根（父子双命中），只取最外层
                var p2 = el.parentElement, skip = false;
                while (p2 && p2 !== card && p2 !== blockEl && p2 !== dockEl && p2 !== document.body) {
                  var pc = (p2.className || '').toString();
                  if (pc.indexOf('cm-stat') >= 0 || pc.indexOf('cm-bbox') >= 0 || pc.indexOf('dcc-root') >= 0 || pc.indexOf('dsh-po-capsule') >= 0) { skip = true; break; }
                  p2 = p2.parentElement;
                }
                if (skip) { continue; }
                grab(el);
              }
            }
            // v1.0.131b 抓取 v2：dock 全部直接子元素（费用明细 / 网关余额等挂载即入列）
            if (dockEl) {
              var kids = dockEl.children;
              for (var k2 = 0; k2 < kids.length; k2++) {
                // 老总 2026-10-22 微调 #4 防线：宽面板（如系统监控 sm-root）/高面板绝不入列，
                //   只允许 pill 级（<=280x46）统计件上带，防止 shim_25 dock 面板被拽散
                var kr = kids[k2].getBoundingClientRect();
                if (kr.width > 280 || kr.height > 46) { continue; }
                grab(kids[k2]);
              }
            }
            // 自动发现：卡片内、插件带垂直范围内、非原生前缀、尺寸合理的独立控件
            var cr = card.getBoundingClientRect();
            var top = cr.top - 2, bot = cr.top + BAND + 2;
            var all = card.querySelectorAll('*');
            for (var i = 0; i < all.length && out.length < 10; i++) {
              var el = all[i];
              if (seen.indexOf(el) >= 0) { continue; }
              var cn = (el.className || '').toString();
              if (!cn || isNativeCls(cn)) { continue; }
              // 🔴 v1.0.131(90)：dcc-* 是官方模型选择器（老总真机 02:06 悬浮根因之一）——
              //   89 改 trigger 可收缩后 dcc-root 宽 96 正好落进 16..280 抓取区间被自动发现捞中。
              //   模型选择器固定在会话框，任何形态都不入插件条。
              if (cn.indexOf('dcc-') >= 0) { continue; }
              var r = el.getBoundingClientRect();
              if (r.width < 16 || r.width > 280 || r.height < 14 || r.height > 46) { continue; }
              var cy2 = r.top + r.height / 2;
              if (cy2 < top || cy2 > bot) { continue; }
              var dup = false;
              for (var k = 0; k < seen.length; k++) {
                if (seen[k].contains(el) || el.contains(seen[k])) { dup = true; break; }
              }
              if (dup) { continue; }
              out.push(el); seen.push(el);
            }
            return out;
          }
          // 🔴 v1.0.131(90)：dcc-root（模型选择器）幂等释放 —— 旧装机真机上它已被引擎
          //   标位 + 写 inline（position:absolute/left/top/transform/max-width/height/z-index
          //   + data-dsh-pos），inline !important 优先级高于样式表，必须 JS 清；
          //   清完交回官方 VERcba_tools 流（老总 02:06：「这个按钮应该固定在会话框」）。
          //   与 collect()/CSS 兜底三路并发：新装机不抓（源头）、旧装机清残留（本函数）、
          //   CSS 无条件 static 兜底（防 JS 通道死亡时新注入漏网）。
          function releaseDccRoot() {
            // 🔴 v1.0.131(93)：**本函数已停用（保留空壳防调用点报错）**。
            //   它原本的作用是清 90 版之前引擎写在 dcc-root 上的 inline 绝对定位残留。
            //   但插件 v1.2.0 起已把 dcc 迁到会话头部，旧 inline 是写在旧 DOM 节点上的，
            //   插件重渲染后就是新节点，不带任何旧 inline —— 这里已经没有东西可清。
            //   而它按 `el.style.cssText` 判据会把插件**自己写的** inline 一并清掉
            //   （display / background / border / height），真机上直接导致积分胶囊消失。
            //   结论：dcc 的样式归插件，shim 一个字节都不碰。
            return;
          }
          function layout() {
            var card = document.querySelector('[class*="composerStack"] [class*="_card"]');
            if (!card) { return; }
            var cr = card.getBoundingClientRect();
            if (cr.width < 120) { return; }
            var items = collect(card);
            if (!items.length) { return; }
            items.sort(function (a, b) { return a.getBoundingClientRect().left - b.getBoundingClientRect().left; });
            var cy = cr.top + 22;          // 插件条垂直中心（背景条 top4 h36 → 中心 22）
            var maxRight = cr.right - PAD_R;
            // 老总 2026-10-22 四条微调 #1/#4：两段式布局——先全部脱流量宽，再整体水平居中；
            //   总宽超限时间距从 14px 逐级收缩到 4px，末项右缘绝不越过卡片右缘（费用明细不再被裁掉）
            var ws = [];
            for (var i0 = 0; i0 < items.length; i0++) {
              setImp(items[i0], 'position', 'absolute');
              // 清掉 shim_23 遗留的 transform 位移（脱流后 left/top 全权接管，叠加会漂 85px）
              setImp(items[i0], 'transform', 'none');
              ws.push(items[i0].getBoundingClientRect().width);
            }
            var sumW = 0;
            for (var i1 = 0; i1 < ws.length; i1++) { sumW += ws[i1]; }
            var n = items.length, avail = cr.width - PAD_L - PAD_R, gap = GAP;
            var total = sumW + GAP * (n - 1);
            if (total > avail && n > 1) { gap = Math.max(4, (avail - sumW) / (n - 1)); total = sumW + gap * (n - 1); }
            var x = cr.left + Math.max(PAD_L, (cr.width - total) / 2);
            for (var i = 0; i < items.length; i++) {
              var el = items[i];
              var r = el.getBoundingClientRect();
              var w = r.width, h = r.height;
              // 保底预留式钳制：给后续每项留 MIN_W+4，本项只用到「刚好够后面」的上限，
              //   保证末项也完整落在卡片右缘内（费用明细绝不再被挤出去）
              var reserve = (items.length - i - 1) * (MIN_W + 4);
              var cap = maxRight - x - reserve;
              if (cap < MIN_W) { cap = MIN_W; }
              if (w > cap) { w = cap; setImp(el, 'max-width', w + 'px'); }
              var anc = el.offsetParent || card;
              var ar = anc.getBoundingClientRect();
              setImp(el, 'left', Math.round(x - ar.left) + 'px');
              setImp(el, 'top', Math.round(cy - h / 2 - ar.top) + 'px');
              // v1.0.131(88)：打标「已被引擎接管」，CSS 兜底规则据此放行（未标位者退回原生 dock 流）
              try { if (!el.hasAttribute('data-dsh-pos')) { el.setAttribute('data-dsh-pos', '1'); } } catch (e) {}
              // v1.0.131b：dock 类部件（费用明细/网关）入列时顺带 inline 去底融入
              //   （真机 CSS 通道可能死亡，inline !important 优先级最高，双保险）
              var cn3 = (el.className || '').toString();
              if (cn3.indexOf('cm-stat') >= 0 || cn3.indexOf('cm-bbox') >= 0) {
                setImp(el, 'background', 'transparent');
                setImp(el, 'border', 'none');
                setImp(el, 'box-shadow', 'none');
              }
              x += w + gap;
            }
            // 老总 2026-10-22 微调 #2：模型选择器向右补位填满空洞（量到发送钮左缘-10px，只放不收、绝不压钮）
            //   必须同步加宽左侧对齐的非 button 祖先容器，否则 v1.0.127 fixComposerClamp
            //   会按「trigger 越出父容器」把 max-width 钳回 100% 父宽，补位失效。
            try {
              var tg = document.querySelector('[class*="composerStack"] [class*="standardControls"] [class*="_trigger"]');
              var prim = document.querySelector('[class*="composerStack"] [class*="_primary"]');
              if (tg && prim && visible(tg) && visible(prim)) {
                var tr = tg.getBoundingClientRect(), pr = prim.getBoundingClientRect();
                var want = Math.round(Math.min(pr.left - tr.left - 10, cr.right - tr.left - 8));
                if (want > tr.width + 2 && want > 120 && want < 340) {
                  var el2 = tg, guard2 = 0;
                  while (el2 && el2 !== card && guard2 < 6) {
                    var r2 = el2.getBoundingClientRect();
                    var btn2 = (el2.tagName === 'BUTTON' || el2.getAttribute('role') === 'button');
                    if (!btn2 && r2.width < want && Math.abs(r2.left - tr.left) < 4) { setImp(el2, 'width', want + 'px'); }
                    el2 = el2.parentElement; guard2++;
                  }
                  setImp(tg, 'width', want + 'px');
                  setImp(tg, 'max-width', 'none');
                }
              }
            } catch (e) {}
          }
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function injectCSS() {
            // 🔴 v1.0.131(91) 停用：插件条排队引擎整体下线（老总 03:47「根本逻辑有问题」）。
            //   引擎的核心是「把插件元素 absolute 搬进插件条 + 写 inline 抢位」，与官方工具行
            //   的 flex 布局天然打架；真机装插件后元素增减即崩（沙箱无插件 → 永远测不出）。
            //   本块改为「拆除器」：不再注入任何 CSS，只清掉自己历史上写过的注入与 inline。
            try {
              var old = document.getElementById('dsh-ios-composer-fit');
              if (old) { old.remove(); }
            } catch (e) {}
            return;
          }
          // 🔴 v1.0.131(91) 全局拆除：清掉引擎/静态摆位在真机上留下的所有 inline 残留。
          //   旧装机（≤90）真机元素身上带 inline !important（position:absolute / transform /
          //   width / max-width / data-dsh-pos），inline 优先级高于任何样式表 —— 不停掉它们，
          //   即使不再注入 CSS，元素也仍被钉在错位坐标上。这是「装新包装完还是错乱」的隐形元凶。
          function releaseHijack() {
            try {
              // 🔴 v1.0.131(93)：**移除 dsh-po-capsule 与 dcc-root 两项**。
              //   这两个插件都已迁到会话头部（插件侧合规），会话框里早就不该有它们。
              //   继续留在这里的后果（老总 11:36 真机「积分胶囊不见了」）：
              //   本拆除器把 dcc 的 display / height / background / border 一并抹掉，
              //   而插件不会重渲染补回 → 胶囊直接塌陷消失。
              //   插件自己的视觉样式从此不归 shim 管。
              var sels = ['[data-dsh-pos]',
                          '.cm-stat-entry', '[class*="cm-stat"]', '.cm-bbox', '[class*="cm-bbox"]'];
              var props = ['position', 'left', 'right', 'top', 'bottom', 'transform',
                           'max-width', 'max-height', 'min-width', 'min-height', 'height', 'width',
                           'z-index', 'display', 'align-items', 'justify-content', 'order', 'flex',
                           'background', 'border', 'box-shadow', 'margin', 'padding',
                           'overflow', 'overflow-x', 'overflow-y', 'text-overflow', 'white-space', 'box-sizing'];
              var seenEl = [];
              for (var s = 0; s < sels.length; s++) {
                var list = document.querySelectorAll(sels[s]);
                for (var i = 0; i < list.length; i++) {
                  var el = list[i];
                  // 🔴 v1.0.131(92)：停靠中的模型选择器（shim_27 搬去顶栏 tab 行右侧）跳过，
                  //   否则本拆除器每 tick 把停靠样式清空 → 按钮弹回底部，与 shim_27 死循环互删。
                  if (el.getAttribute('data-dsh-modeldock') === '1') { continue; }
                  if (seenEl.indexOf(el) >= 0) { continue; }
                  seenEl.push(el);
                  try { el.removeAttribute('data-dsh-pos'); } catch (e1) {}
                  if (!el.getAttribute('style')) { continue; }
                  for (var p = 0; p < props.length; p++) {
                    try { el.style.removeProperty(props[p]); } catch (e2) {}
                  }
                  if (el.getAttribute('style') === '') { el.removeAttribute('style'); }
                }
              }
            } catch (e) {}
          }
          // 卡片本体的 padding-top/position 也清（旧件 shim_23 曾撑着 40px 插件条高度；
          // 若历史上被 inline 化，不清就永远留一条空白带）
          function releaseCard() {
            try {
              var cards = document.querySelectorAll('[class*="composerStack"] [class*="_card"]');
              for (var i = 0; i < cards.length; i++) {
                var c = cards[i];
                if (!c.getAttribute('style')) { continue; }
                ['padding-top', 'position'].forEach(function (p) {
                  try { c.style.removeProperty(p); } catch (e) {}
                });
                if (c.getAttribute('style') === '') { c.removeAttribute('style'); }
              }
            } catch (e) {}
          }
          // 🔴 v1.0.131(91) 极窄屏（≤380px）底排改两行：
          //   375 实测（_tree375.js，2026-10-23 04:30）结构 = VERcba_row(flex nowrap space-between 341 宽)
          //     ├ VERcba_tools(左半：添加 28 + 语音 0 + 模式 44 + Lobster 104，内容需 ≈192)
          //     └ VERcba_trailing(右半：优化 83 + gemini 47 + 发送 34，内容需 ≈170)
          //   官方 nowrap + space-between 在 341 宽里塞不下 362 的内容 → 两侧互相压缩，
          //   tools 掉到 131 而内容仍要 192 → 模式胶囊(44)与 Lobster(104) 自身叠印 36x28，
          //   Lobster 再压到优化胶囊 16x22（闸门 375 段红项实测就是这个）。
          //   🔴 只给 trailing 写 flex-basis:100% 是**错的**：父行 nowrap 下它只是把 tools 压得更狠。
          //   必须让父行真正换行：row flex-wrap:wrap + 两侧各占满一行。
          //   阈值卡 380：393/430（老总真机）完全不触发，官方原布局分毫不动。幂等（值不变不写）。
          function narrowTrailingRow() {
            try {
              var vw = window.innerWidth || 430;
              var tr = document.querySelector('[class*="composerStack"] [class*="VERcba_trailing"]');
              if (!tr) { return; }
              var row = tr.parentElement;
              var tools = document.querySelector('[class*="composerStack"] [class*="VERcba_tools"]');
              var clear = function (el, props) {
                if (!el) { return; }
                for (var i = 0; i < props.length; i++) { try { el.style.removeProperty(props[i]); } catch (e) {} }
                if (el.getAttribute('style') === '') { el.removeAttribute('style'); }
              };
              if (vw > 380) {
                if (tr.getAttribute('data-dsh-narrow') === '1') {
                  tr.removeAttribute('data-dsh-narrow');
                  if (row) { row.removeAttribute('data-dsh-narrow'); }
                  if (tools) { tools.removeAttribute('data-dsh-narrow'); }
                  clear(tr, ['flex-basis', 'justify-content']);
                  clear(row, ['flex-wrap', 'justify-content']);
                  clear(tools, ['flex-basis']);
                }
                return;
              }
              tr.setAttribute('data-dsh-narrow', '1');
              setImp(tr, 'flex-basis', '100%');
              setImp(tr, 'justify-content', 'flex-end');
              if (row) {
                row.setAttribute('data-dsh-narrow', '1');
                setImp(row, 'flex-wrap', 'wrap');
                setImp(row, 'justify-content', 'flex-start');
              }
              if (tools) {
                tools.setAttribute('data-dsh-narrow', '1');
                setImp(tools, 'flex-basis', '100%');
              }
            } catch (e) {}
          }
          function tick() {
            if (!isDSH()) { return; }
            injectCSS();          // 已改为纯拆除（删旧 style 标签），不再注入
            releaseDccRoot();     // 模型选择器残留（90 起）
            releaseHijack();      // v1.0.131(91)：cm-*/po/dcc 全部 inline 残留
            releaseCard();        // v1.0.131(91)：卡片 padding-top/position 回落
            narrowTrailingRow();  // v1.0.131(91)：≤380px 极窄屏 trailing 独占一行
            // 🔴 v1.0.131(91)：layout() 不再调用 —— 引擎搬位整体停用，布局交回 DSH 官方
          }
          tick();
          (window.__dshPoll || setInterval)(tick, 900, true);
        })();


""",
"""
        // ===== shim_25（v1.0.131 build 79）：会话框下方统计 dock 区 —— 主题面板化 + 防溢出 =====
        // 老总 2026-10-22 01:27 实机截图：运行中/结束后，会话卡下方的统计 dock（ueqFMa 轮次/tok pill、
        // sm-dock CPU/内存、cm-session-cost 本会话费用、cm-corner 网关 pill）直接悬在页面底色上，
        // 暗黑下 CPU 数值是浅色主题的深蓝 --sm-accent(#2470d8) 几乎看不清；主题反复切换后同样出现。
        // 实测（2026-10-22 01:40 Chromium 430×932 复现）：VERcba_dock 在卡片正下方 flex wrap，
        //   子项 = ueqFMa_pill(轮次) + sm-root(CPU/内存) + cm-session-cost(本会话) + cm-corner(网关 pill)，
        //   运行结束统计仍驻留；内容 4 行时 dock 高约 110px，底缘顶到屏幕。
        // 定案三件事：
        //   ① dock 容器挂 DSH 主题面板底（--dsw-alias-* 自动跟主题，切换即时生效，暗黑深色面板不再悬浮）；
        //   ② sm 插件变量整体映射到 DSH 主题变量（不再赌 body[data-ds-dark-theme] 是否被前端正确设置）；
        //   ③ max-height 收口 + 纵向可滚，极端多行时不再溢出屏幕。
        (function () {
          if (window.top !== window) { return; }
          var CSS = [
            '[class*="composerStack"] [class*="dock"]:not([class*="sm-"]) {',
            '  background: var(--dsw-alias-bg-layer-1, rgba(127,127,127,0.14)) !important;',
            '  border-radius: 12px !important;',
            '  margin: 2px 10px 6px !important;',
            '  padding: 2px 10px 4px !important;',
            '  box-sizing: border-box !important;',
            '  max-height: 126px !important;',
            '  overflow-y: auto !important;',
            '  -webkit-overflow-scrolling: touch !important;',
            '  row-gap: 1px !important;',
            '  font-size: 11px !important;',
            '  line-height: 1.35 !important;',
            '  /* 🔴 R56（v2.1.8）：换行规则从旧版哈希类 .uWtHQG_dock 收编到本语义规则 ——',
            '     DSH 换版后 dock 哈希已漂移（CHtLlW_dock），旧规则命中 0 → flexWrap=nowrap，',
            '     长统计会话 + R52 迁入的回退按钮 40px 时整行 +5px 出屏（闸门「撬爆后零越界」',
            '     实锤）。dock 语义片段稳定，换行/收缩在这里钉死。 */',
            '  flex-wrap: wrap !important;',
            '  max-width: calc(100vw - 20px) !important;',
            '}',
            '[class*="composerStack"] [class*="dock"]:not([class*="sm-"]) > * {',
            '  flex: 0 1 auto !important;',
            '  min-width: 0 !important;',
            '  max-width: 100% !important;',
            '}',
            '[class*="composerStack"] [class*="dock"]:not([class*="sm-"]) * {',
            '  font-size: 11px !important;',
            '  line-height: 1.35 !important;',
            '}',
            '[class*="composerStack"] .sm-root {',
            '  --sm-text-primary: var(--dsw-alias-label-primary, #e9effb) !important;',
            '  --sm-text-secondary: var(--dsw-alias-label-secondary, #b5c3dc) !important;',
            '  --sm-text-tertiary: var(--dsw-alias-label-tertiary, #8595b1) !important;',
            '  --sm-accent: #5b9bff !important;',
            '  --sm-hover: rgba(91,155,255,0.12) !important;',
            '  --sm-active: rgba(91,155,255,0.2) !important;',
            '  --sm-surface: var(--dsw-alias-bg-layer-1, #10151d) !important;',
            '  --sm-card: var(--dsw-alias-bg-layer-2, #1a2130) !important;',
            '  --sm-border: var(--dsw-alias-border-l1, #33456a) !important;',
            '  --sm-border-strong: var(--dsw-alias-border-l1, #5a7099) !important;',
            '}'
          ].join('\\n');
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function apply() {
            if (!isDSH()) { return; }
            if (document.getElementById('dsh-ios-dock-theme')) { return; }
            try {
              var st = document.createElement('style');
              st.id = 'dsh-ios-dock-theme';
              st.textContent = CSS;
              document.head.appendChild(st);
            } catch (e) {}
          }
          apply();
          (window.__dshPoll || setInterval)(function () { apply(); }, 3000, true);
        })();
""",
"""
        // ===== shim_26（v1.0.131 build 81）：会话消息流「长文本行叠印」自愈 =====
        // 老总 2026-10-22 10:04 真机截图：运行中会话的步骤行（思考/读取/搜索文件内容）长摘要 wrap
        // 成多行后，行距塌到约 10px < 字号 13px，多行文字互相咬合叠印；短摘要单行不受影响。
        // 已排除：①官方 CSS 本身设计为单行 nowrap（summary 类 white-space:nowrap + ellipsis）；
        //        ②代理层实际下发的 JS/CSS 与磁盘原版逐字一致；③App 侧 25 个 shim 与 460 行 CSS
        //        均不碰消息流；④沙箱静态复现（官方 17 块 CSS + 真 DOM 结构 + 430px + App CSS 注入）
        //        行高 24px 全正常、不复现。
        // 定案：只在真机运行态出现（会话页渲染进程过载 / 流式重绘），页面层无法稳定复现，
        //      故改为通用自愈——扫描会话流内「含直接文本 且 computed line-height < 字号*1.12」的元素，
        //      按 1.5 倍字号补回行高。正常行 20px/13px 零命中、零外观变化；只救被压塌的行。
        //      幂等：命中后打 data-dsh-lh 标记，不再重复处理（前端换版重建 DOM 时自动重扫）。
        // 附带两条无害兜底：
        //   ① 关掉 TextShimmer 装饰副本层（[data-shimmer-text]::after 用 content:attr 复制全文，
        //      真机上副本层定位一旦失效就与正文叠印；关掉只损失流式扫光动画，正文不受影响）；
        //   ② 禁用 iOS 自动字号（text-size-adjust），防止 WebView 自行放大字体而 CSS 行高不跟。
        (function () {
          if (window.__dshLineFix) { return; }
          window.__dshLineFix = 1;
          var MAX_SCAN = 1500;
          var MIN_RATIO = 1.12;
          var TARGET_RATIO = 1.5;
          function hasOwnText(el) {
            var nodes = el.childNodes;
            for (var i = 0; i < nodes.length; i++) {
              var n = nodes[i];
              if (n.nodeType === 3 && n.nodeValue && n.nodeValue.replace(/\\s+/g, '').length > 1) { return true; }
            }
            return false;
          }
          function fixOnce() {
            var flow = document.querySelector('[data-slot="conversation.chat.flow"]');
            if (!flow) { return; }
            var els = flow.querySelectorAll('span, div, p, li, a, code, strong, em');
            var hits = 0;
            for (var i = 0; i < els.length && hits < MAX_SCAN; i++) {
              var el = els[i];
              if (el.getAttribute('data-dsh-lh') === '1') { continue; }
              if (!hasOwnText(el)) { continue; }
              var cs = null;
              try { cs = getComputedStyle(el); } catch (e) { continue; }
              if (!cs || cs.display === 'none' || cs.visibility === 'hidden') { continue; }
              var fs = parseFloat(cs.fontSize);
              var lh = parseFloat(cs.lineHeight);
              if (!fs || !isFinite(fs) || fs < 10) { continue; }
              if (!isFinite(lh) || lh <= 0) { continue; }
              if (lh >= fs * MIN_RATIO) { continue; }
              try {
                el.style.setProperty('line-height', Math.round(fs * TARGET_RATIO) + 'px', 'important');
                el.setAttribute('data-dsh-lh', '1');
                hits++;
              } catch (e) {}
            }
            if (hits > 0) { window.__dshLineFixHits = (window.__dshLineFixHits || 0) + hits; }
          }
          function installCss() {
            if (document.getElementById('dsh-ios-linefix')) { return; }
            try {
              var st = document.createElement('style');
              st.id = 'dsh-ios-linefix';
              st.textContent = '[data-shimmer-text]::after { content: none !important; }'
                + 'html, body { -webkit-text-size-adjust: 100% !important; text-size-adjust: 100% !important; }';
              document.head.appendChild(st);
            } catch (e) {}
          }
          function boot() {
            installCss();
            fixOnce();
            setTimeout(fixOnce, 1200);
            setTimeout(fixOnce, 4000);
          }
          if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', boot); } else { boot(); }
          window.addEventListener('load', boot);
          (window.__dshPoll || setInterval)(function () { installCss(); fixOnce(); }, 3000, true);
        })();
""",
"""
        // ===== shim_27（v1.0.131 build 92）：模型选择器停靠区 —— 搬离会话框底排 =====
        // 老总 2026-10-23 08:53 原话：「模型按钮不见了，我自己创建的两个模型放在其他位置可以吗。
        //   不要放在会话框底部，占用原生按钮的位置。还在底部和费用明细一起？或者还在顶栏下面，
        //   对话，轨迹，系统监控 的旁边位置。你觉得哪个方案？」
        //
        // 定案：**顶栏下面 · tab 行右侧**（不选「底部和费用明细一起」）。
        //   否决费用明细那行的硬理由（实测 _models_probe.js 2026-10-23 08:54）：
        //     费用明细 dock（VERcba_dock）在无会话数据时 computed display = **none** ——
        //     整块压根不渲染。模型按钮放那里 = 新会话/空会话时跟着消失，
        //     正好重演老总刚骂过的「新建会话，模型选择按钮都没了」。
        //     tab 行是常驻导航（对话/轨迹/系统监控），空会话也在，右侧本来空着。
        //
        // 「模型按钮不见了」的真正原因（不是被隐藏，是被挤扁）：
        //   官方模型选择器 ofTiQG_root 实测只有 **5px 宽**，内部 ofTiQG_triggerLabel **宽 0** ——
        //   被同在底排的 dcc-root(插件模型，104px) 压缩到不可见。91 拆掉搬位层后交回官方
        //   flex，官方自己在这个宽度下也保不住它。
        //
        // 实现（先用 _dock_exp.js 在沙箱实验验证，再落到这里）：
        //   ① 两个选择器 fixed 停靠到顶栏下方右侧：官方最右（right:12），插件排在它左边（gap 8）；
        //   ② fixed 脱离 flex 压缩后标签自然展开（实测 label 0 → 110px），同时把底部原生
        //      按钮位置全部让出来（实测 tools 228→116、trailing 258）；
        //   ③ 🔴 实测隐患：两者的下拉都是 position:fixed 且位置由前端按「原始位置」算 ——
        //      停靠后菜单跑到屏幕中下部（ofTiQG_menu y=413 / dcc-panel y=640，而按钮在 y=83）。
        //      故 fixMenus() 每个 tick 把**已打开**的菜单钉回「按钮下方 6px、右端对齐」，
        //      关闭态一律不碰。
        //   ④ 与 91 的拆除器解耦：releaseHijack / releaseDccRoot 原本会清 dcc 的全部 inline，
        //      现已跳过 [data-dsh-modeldock="1"]，否则每 900ms 互删互插。
        (function () {
          if (window.top !== window) { return; }
          if (window.__dshModelDock) { return; }
          window.__dshModelDock = 1;
          var TAG = 'data-dsh-modeldock';
          var MTAG = 'data-dsh-menufix';
          var RIGHT = 12, GAP = 8, H = 28, MENU_GAP = 6;
          // 🔴 v1.0.131(93) 关键收窄：只允许本 shim 写/清**定位类**属性。
          //   旧版这个清单里有 display / padding / margin / background / border / box-shadow /
          //   flex / align-items / height —— 那些是**插件自己的视觉样式**。
          //   真机症状（老总 11:36）：「积分胶囊」整块消失：releaseHijack 把它 display/height
          //   抹了，dockOne 又不恢复 display → 元素塌陷不可见，且插件不会重渲染补回来。
          //   现在只碰这 8 个定位属性，插件长什么样永远是插件自己的事。
          var DOCK_PROPS = ['position', 'left', 'right', 'top', 'bottom', 'z-index', 'transform', 'max-width', 'overflow'];
          function isDSH() {
            try {
              if (!document.getElementById('root')) { return false; }
              return !!document.querySelector('[data-mobile-nav="frame"], [class*="composerStack"], [class*="headerCorner"]');
            } catch (e) { return false; }
          }
          function setP(el, p, v) { try { el.style.setProperty(p, v, 'important'); } catch (e) {} }
          function clearP(el, ps) {
            if (!el) { return; }
            for (var i = 0; i < ps.length; i++) { try { el.style.removeProperty(ps[i]); } catch (e) {} }
            if (el.getAttribute('style') === '') { el.removeAttribute('style'); }
          }
          // 停靠锚点：优先取「对话/轨迹/系统监控」tab 行的垂直中心与最右缘（真机有，最准）；
          // 取不到（首页/沙箱无 tab 行）时按「状态栏 + 38」兜底 —— 实测真机 tab 行中心就在 97pt。
          // 🔴 为什么要 tabRight：430 宽下两个模型按钮共约 292px，而 tab 行（对话/轨迹/系统监控）
          //   本身占到 x≈215 —— 硬塞同一行会压住「系统监控」。故拿到 tabRight 后做空间判断，
          //   放不下就整体下移到 tab 行下方一行（见 dock() 的二次校正）。
          function anchorInfo() {
            var out = { rowFound: false, cy: 0, tabRight: 0, tabBottom: 0, vw: window.innerWidth || 430 };
            try {
              var cands = document.querySelectorAll('[role="tab"], button');
              var right = 0, bottom = 0, cy = 0;
              for (var i = 0; i < cands.length; i++) {
                var t = (cands[i].textContent || '').trim();
                if (t === '对话' || t === '轨迹' || t === '系统监控') {
                  var r = cands[i].getBoundingClientRect();
                  if (r.width > 8 && r.height > 8) {
                    if (r.right > right) { right = r.right; }
                    if (r.bottom > bottom) { bottom = r.bottom; }
                    cy = r.y + r.height / 2;
                    out.rowFound = true;
                  }
                }
              }
              if (out.rowFound) {
                out.cy = cy; out.tabRight = Math.round(right); out.tabBottom = Math.round(bottom);
                return out;
              }
            } catch (e) {}
            var sb = parseFloat(window.__dshNativeStatusBar);
            if (!(sb > 0)) {
              try { sb = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-sb-native')); } catch (e2) {}
            }
            if (!(sb > 0)) { try { sb = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--dsh-statusbar')); } catch (e3) {} }
            if (!(sb > 0)) { sb = 59; }
            out.cy = sb + 38;
            return out;
          }
          // 把**插件**元素钉到 tab 行右侧（只对插件用，原生按钮永不调用本函数）
          // 🔴 只写 8 个定位属性：不写 display / width / height / padding / margin / flex /
          //   align-items —— 任何一项都可能把插件自己的胶囊样式压塌（真机上「积分胶囊消失」
          //   就是这么来的）。position:fixed 后宽度自然按内容撑开，正好是我们要的。
          function dockOne(el, rightPx, topPx, maxW) {
            if (!el) { return; }
            setP(el, 'position', 'fixed');
            setP(el, 'z-index', '60');
            setP(el, 'top', topPx + 'px');
            setP(el, 'right', rightPx + 'px');
            setP(el, 'left', 'auto');
            setP(el, 'bottom', 'auto');
            setP(el, 'transform', 'none');
            setP(el, 'max-width', (maxW > 0 ? Math.round(maxW) : 180) + 'px');
            // 只有这一条裁剪是必须的（max-width 压缩后超出的内容会跑到屏外）；
            // 它不是改样式，只是把超出部分剪掉。其余外观全归插件。
            setP(el, 'overflow', 'hidden');
            try { el.setAttribute(TAG, '1'); } catch (e) {}
          }
          // 内部标签被压成 0 宽时恢复（只在停靠后需要，还原时一并清掉）
          // 🔴 不写死 max-width：宽度改由「容器压缩」决定，标签用 flex 自动收缩 + 省略号，
          //   否则容器被压到 96px 时标签仍按 110px 撑，反而溢出。
          function widenLabel(root) {
            if (!root) { return; }
            var lab = root.querySelector('[class*="triggerLabel"]');
            var eff = root.querySelector('[class*="triggerEffort"]');
            var fixOne = function (x) {
              if (!x) { return; }
              setP(x, 'width', 'auto');
              setP(x, 'max-width', 'none');
              setP(x, 'min-width', '0');
              setP(x, 'flex', '0 1 auto');
              setP(x, 'overflow', 'hidden');
              setP(x, 'white-space', 'nowrap');
              setP(x, 'text-overflow', 'ellipsis');
              setP(x, 'display', 'block');
            };
            fixOne(lab);
            fixOne(eff);
          }
          function releaseLabels(root) {
            if (!root) { return; }
            var lab = root.querySelector('[class*="triggerLabel"]');
            var eff = root.querySelector('[class*="triggerEffort"]');
            clearP(lab, DOCK_PROPS);
            clearP(eff, DOCK_PROPS);
          }
          // 已打开下拉的定位纠偏 —— 只处理可见且尺寸正常的菜单，关闭态一律不碰。
          // 🔴 v1.0.131(93)：**只纠偏插件自己的面板**。
          //   官方模型选择器（ofTiQG）已彻底退出停靠机制（见 pickers 注释），
          //   它的下拉本来就是官方算好的位置，再纠偏只会干扰。
          function fixMenus() {
            try {
              var pairs = [
                { btn: document.querySelector('[class*="dcc-btn"]') || document.querySelector('[class*="dcc-root"]'),
                  sels: ['[class*="dcc-panel"]'] }
              ];
              for (var k = 0; k < pairs.length; k++) {
                var btn = pairs[k].btn;
                if (!btn) { continue; }
                var m = null;
                for (var s = 0; s < pairs[k].sels.length && !m; s++) { m = document.querySelector(pairs[k].sels[s]); }
                if (!m) { continue; }
                var cs = null;
                try { cs = getComputedStyle(m); } catch (e1) { continue; }
                if (cs.display === 'none' || cs.visibility === 'hidden') { continue; }
                var mq = m.getBoundingClientRect();
                if (mq.width < 60 || mq.height < 30) { continue; }
                var bq = btn.getBoundingClientRect();
                if (bq.width < 4) { continue; }
                var wantTop = Math.round(bq.bottom + MENU_GAP);
                var wantLeft = Math.round(bq.right - mq.width);
                var maxLeft = window.innerWidth - 8 - mq.width;
                if (wantLeft > maxLeft) { wantLeft = Math.round(maxLeft); }
                if (wantLeft < 8) { wantLeft = 8; }
                if (Math.abs(mq.top - wantTop) > 1.5) { setP(m, 'top', wantTop + 'px'); setP(m, 'bottom', 'auto'); }
                if (Math.abs(mq.left - wantLeft) > 1.5) { setP(m, 'left', wantLeft + 'px'); setP(m, 'right', 'auto'); }
                try { m.setAttribute(MTAG, '1'); } catch (e2) {}
              }
            } catch (e) {}
          }
          function releaseMenus() {
            try {
              var ms = document.querySelectorAll('[' + MTAG + ']');
              for (var i = 0; i < ms.length; i++) {
                clearP(ms[i], ['top', 'left', 'right', 'bottom']);
                ms[i].removeAttribute(MTAG);
              }
            } catch (e) {}
          }
          // 🔴 v1.0.131(94) 终局（老总 12:01 真机纠正）：
          //   「对话 轨迹 系统监控，旁边可以放。**轨迹 系统监控 就是 dsh 插件
          //    （dsh-system-monitor-plugin）生成的啊，不是官方原生按钮**。
          //    所以积分胶囊和提示词插件按钮！也可以做到放这里啊。」
          //
          //   归属厘清：会话区域 tab 栏（「对话/轨迹/系统监控」那一行）由
          //   `conversation.view` 槽的注册项渲染 —— 「轨迹」是官方 ui-trajectory、
          //   「系统监控」是第三方插件 dsh-system-monitor-plugin。所以那一行本来就是
          //   「官方 + 插件共用」的地盘，插件往里放东西不需要任何官方 slot。
          //   容器带稳定语义属性 data-conversation-tabs（不是 CSS Module 哈希类名）。
          //
          //   两个插件已自行改造（credits v1.3.0 / prompt-optimizer v1.6.0）：
          //   注册位留在 conversation.session.header.actions（降级位），组件里用
          //   ReactDOM.createPortal 把胶囊投进 [data-conversation-tabs]。
          //   电脑端实测 1440/1280/1024 三档：胶囊 parentElement 就是 tab 栏、
          //   紧挨「系统监控」、align-self:center 不被拉伸、零重叠、不出屏；
          //   原生模型选择器 303px 全宽 position:relative 完全未被动过。
          //
          //   因此 **App 侧从此不再搬任何插件**：插件自己就在正确位置，App 再 fixed
          //   一次等于把 tablist 里的元素拽出来，位置反而错 —— 这是 92/93 两次翻车
          //   的同一个教训：**位置归插件，App 只做兜底**。
          //   原生按钮（ofTiQG）依旧零干预，它本来就该待在会话框里、是整体原生的一部分。
          function pickers() {
            // 故意返回空：App 侧不再搬运任何插件元素（见上）。
            // 保留函数是为了让 restore() / dock() / fixMenus() 的调用点不必改。
            return { dcc: null, po: null };
          }
          function restore() {
            var P = pickers();
            [P.dcc, P.po].forEach(function (el) {
              if (!el) { return; }
              if (el.getAttribute(TAG) !== '1') { return; }
              clearP(el, DOCK_PROPS);
              el.removeAttribute(TAG);
            });
            releaseMenus();
          }
          // 🔴 老总 2026-10-23 11:37 真机纠正：「顶部位置不对，不是说了在下面系统监控旁边。
          //   不是最上面的顶栏」+「模型选择按钮呢，直接不见了。这不是原生按钮吗？？？」
          //
          //   所以本版 shim_27 有两条硬边界：
          //   ① **原生模型选择器（ofTiQG）零干预** —— 不 fixed、不 widenLabel、不 restore。
          //      它本来就该待在会话框底排，插件搬走后自然拿到完整宽度。
          //   ② **只搬插件**（dcc 插件模型胶囊 / po 提示词优化胶囊），落到
          //      「对话 · 轨迹 · 系统监控」那一行的右侧空白处（= 老总要的「系统监控旁边」）。
          //   取不到 tab 行时**完全不动**，让插件留在它自己的 header.actions 里。
          var MIN_W = 56;
          function dock() {
            if (!isDSH()) { restore(); return; }
            // 只在有会话框的页面上停靠（设置页/插件页没有 composer，元素自然不存在）
            var card = document.querySelector('[class*="composerStack"] [class*="_card"]');
            if (!card) { restore(); return; }
            var P = pickers();
            if (!P.dcc && !P.po) { restore(); return; }
            var info = anchorInfo();
            // 🔴 没有 tab 行 → 一律不搬（宁可留在插件原生落点，也不制造错位）
            if (!info.rowFound) { restore(); return; }
            var cy = info.cy;
            if (!(cy > 0 && cy < 260)) { restore(); return; }
            var avail = Math.round(info.vw - info.tabRight - RIGHT - 10);
            if (!(avail > 40)) { restore(); return; }

            // ① 量自然宽 + 实际高（临时放开上限，同步读写不会闪）
            //   🔴 高度用实测值而不是写死 28：dockOne 不再强设 height，用真实高度才能垂直居中
            var items = [];
            if (P.dcc) { items.push(P.dcc); }
            if (P.po) { items.push(P.po); }
            var nat = [], natH = [];
            for (var i = 0; i < items.length; i++) {
              setP(items[i], 'max-width', '180px');
              var w = 0, hh = 0;
              try { var q0 = items[i].getBoundingClientRect(); w = q0.width; hh = q0.height; } catch (e) {}
              nat.push(Math.max(0, Math.round(w)));
              natH.push(Math.round(hh) || 26);
            }
            var hMax = 26;
            for (var hI = 0; hI < natH.length; hI++) { if (natH[hI] > hMax) { hMax = natH[hI]; } }
            var top = Math.round(cy - hMax / 2);
            var totalGap = GAP * Math.max(0, items.length - 1);
            var need = totalGap;
            var sum = 0;
            for (var j = 0; j < nat.length; j++) { need += nat[j]; sum += nat[j]; }
            if (sum <= 0) { sum = 1; }

            // ② 放不下就**等比压缩**（每项保底 MIN_W，靠省略号收尾），绝不出屏、绝不压 tab
            var caps = nat.slice();
            if (need > avail) {
              var room = Math.max(0, avail - totalGap);
              for (var n = 0; n < caps.length; n++) {
                caps[n] = Math.max(MIN_W, Math.floor(room * nat[n] / sum));
              }
            }

            // ③ 从右往左排：最右紧贴屏幕右缘，其余依次左移
            var acc = RIGHT;
            for (var k = items.length - 1; k >= 0; k--) {
              dockOne(items[k], acc, top, caps[k]);
              acc += caps[k] + GAP;
            }
            fixMenus();
          }
          function boot() {
            dock();
            setTimeout(dock, 1500);
            setTimeout(dock, 4000);
            setInterval(dock, 900);
          }
          if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', boot); } else { boot(); }
          window.addEventListener('load', boot);
        })();
""",
    ]

    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .default }

    /// 🔴 R90（v2.2.17，2026-11-21 真机「暗黑模式下弹卡白底白字反了」）：显式跟随系统外观并
    ///    在 trait 变化时同步 —— `.unspecified` 在窗口未挂载前创建的 WebView 会缓存 light
    ///    trait 且不随窗口真实 trait 刷新 → 页面 prefers-color-scheme 恒 light → ZCode 弹层
    ///    白底白字（页面主色走网关种子类名所以主 UI 是暗的，弹层走媒体查询才暴露此病）。
    ///    显式值不会被错误缓存，trait 变化（系统切换深浅色 / 进出倍圈）实时同步。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isViewLoaded, traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            syncWebViewInterfaceStyle()
        }
    }

    private func syncWebViewInterfaceStyle() {
        if isViewLoaded {
            webView.overrideUserInterfaceStyle = (traitCollection.userInterfaceStyle == .dark) ? .dark : .light
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        loadInitialURL()
        startNetworkWatch()
        // 2.0 原生增强：请求系统本地横幅通知权限（任务完成通知）
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil)
        // 键盘避让（v1.0.70）：压缩 WebView 高度而不是让 WebKit 把整页顶出屏幕。
        // 效果：顶栏钉在原位不动，会话内容在剩余空间内滚动，输入框始终悬在键盘正上方。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardFrameWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardFrameWillChange(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil)

        // 自动检查更新（v1.0.83）：启动 3 秒后静默检查仓库最新构建
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.checkForAppUpdates(manual: false)
        }
    }

    // MARK: - 键盘避让（v1.0.70）

    /// 🔴 R105（v2.2.31）只读取证探针：把原生键盘事件 / accessory 自检结果打到 3090 网关日志，
    ///   与页面侧 dsh-anywhere-hub 的 `DSHKB assist` 信标同通道、同一时间轴，从此「弹不出键盘」
    ///   不再靠猜：**有 assist 无 kbshow ⇒ focus 真落地了但键盘事务被原生层吞掉**；
    ///   两者都有 ⇒ 键盘确实弹出，问题在别处。发送失败一律静默，绝不干扰主流程。
    private func dshBeacon(_ msg: String) {
        guard let host = webView?.url?.host, !host.isEmpty else { return }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = host
        comps.port = 3090
        comps.path = "/zcode-rc-api/__beacon"
        comps.queryItems = [URLQueryItem(name: "m", value: "DSHKB " + msg + " b=" + AppDelegate.Version.build)]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 3.0)
        req.httpMethod = "POST"
        DispatchQueue.global(qos: .utility).async {
            URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
        }
    }

    /// 键盘弹出/收起/移动：把键盘与视图重叠的高度写进底部约束（同步键盘动画曲线）。
    /// 收起键盘时采用 0.32s 弹簧阻尼平滑缓动下降，解决下降太快、太生硬、无过渡的问题！
    @objc private func keyboardFrameWillChange(_ note: Notification) {
        guard let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let kbInView = view.convert(endFrame, from: nil)
        let isHide = note.name == UIResponder.keyboardWillHideNotification || kbInView.minY >= view.bounds.height - 1
        let overlap: CGFloat = isHide ? 0 : max(0, view.bounds.height - kbInView.minY)
        let kbWasVisible = isKeyboardVisible
        isKeyboardVisible = overlap > 0
        keyboardOverlap = overlap
        if kbWasVisible != isKeyboardVisible {
            dshBeacon("kbshow=\(isKeyboardVisible ? 1 : 0) ov=\(Int(overlap.rounded()))")
        }

        let kbStatusJS = "document.body && document.body.setAttribute('data-keyboard-open', '\(!isHide)');"
        webView.evaluateJavaScript(kbStatusJS) { _, _ in }

        // 🔴 R69/R71（v2.2.1）：键盘动效根治点（第四版，前三次都栽在同一处）。
        //
        // 为什么前三版都不行（实测结论，不是猜）：
        //   · 页面外壳是 `flex h-dvh flex-col overflow-hidden`（页面包里查到的原类名），
        //     任何「先缩短 WebView、再靠 transform 把输入框拖回去」的方案都会被这层 overflow 裁掉，
        //     WebView 变矮后 508pt 以外的东西**原生层就画不出来** —— 所以必须让 WebView 在
        //     动画期间保持原高，位移全部发生在「向屏幕上方」这一侧（永远不会被裁）。
        //   · 逐帧改 WebView 高度 = 每帧一次整页重排（几百条消息 + 状态条），慢机单帧 20~40ms，
        //     这就是老总说的「卡卡」。
        //
        // 现在的顺序（补丁页 kb-v9+/v34 就绪时）：
        //   弹键盘：① 通知页面 `__zcrcKbWill(h, ms)` → 页面在合成层把输入区上滑 h（GPU，不重排）；
        //          ② 系统键盘同时升起，两者同曲线同长，输入框一路贴着键盘；
        //          ③ 键盘落定后 WebView 高度**一次性**换到终值（整页只重排这一下）。
        //   收键盘：① 先把高度一次性还原（重排一次）；② 页面此刻用 transform 继续把输入区按在原位；
        //          ③ `__zcrcKbWill(0, ms)` 合成层滑回底部。
        // 老页面（补丁过旧 / 非 ZCode 页面）没有这套协议，仍走原来的逐帧动画，行为一点不变。
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curveRaw = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
        let animDuration = max(duration, 0.12)
        let kbMs = Int((animDuration * 1000).rounded())
        let kbPx = Int(overlap.rounded())

        if motionPatchReady {
            kbEventSeq += 1
            let seq = kbEventSeq
            // ① 上锁：这段窗口里页面的 resize 兜底逻辑不许自己再起动画
            webView.evaluateJavaScript(
                "try{window.__zcrcKbHold&&window.__zcrcKbHold(\(kbMs));}catch(e){}",
                completionHandler: nil)
            if isHide {
                // 收键盘：先一次性还原高度，页面在 resize 里把输入区按在原位（同步、paint 前）
                UIView.performWithoutAnimation {
                    self.webViewBottomConstraint.constant = 0
                    self.view.layoutIfNeeded()
                }
                webView.evaluateJavaScript(
                    "try{window.__zcrcKbWill(0,\(kbMs));}catch(e){}",
                    completionHandler: nil)
            } else {
                // 弹键盘：先让页面开始上滑，键盘落定后再一次性换高
                webView.evaluateJavaScript(
                    "try{window.__zcrcKbWill(\(kbPx),\(kbMs));}catch(e){}",
                    completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + animDuration + 0.02) { [weak self] in
                    guard let self, self.kbEventSeq == seq else { return }
                    UIView.performWithoutAnimation {
                        self.webViewBottomConstraint.constant = -overlap
                        self.view.layoutIfNeeded()
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + animDuration + 0.06) { [weak self] in
                guard let self, self.kbEventSeq == seq else { return }
                self.settleScrollAfterKeyboard()
            }
            return
        }

        webViewBottomConstraint.constant = -overlap
        view.setNeedsLayout()
        webView.evaluateJavaScript(
            "try{window.__zcrcKbWill&&window.__zcrcKbWill(\(kbPx),\(kbMs));}catch(e){}",
            completionHandler: nil)

        // 收起键盘也走系统给的时长/曲线（原 0.32s 弹簧比系统慢 70ms，主观就是「回收慢半拍/发闷」）。
        view.setNeedsLayout()
        let options: UIView.AnimationOptions = [
            UIView.AnimationOptions(rawValue: curveRaw << 16), .beginFromCurrentState, .allowUserInteraction
        ]
        UIView.animate(withDuration: animDuration, delay: 0, options: options, animations: {
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            self?.settleScrollAfterKeyboard()
        })
    }

    /// 键盘动画收尾（v1.0.129）：DSH 页面把整页偏移钉回 0，并让页内按新视口高重排。
    ///
    /// 键盘改变的是 WebView 高度（不是滚动位置），顶栏/底栏位置由页内布局决定；
    /// 但 WebKit 聚焦输入框时会自作主张 scrollIntoView，把整页顶上去且**不回弹** ——
    /// 那正是老总看到的「弹键盘一个位置、收键盘又一个位置、还能上下滑」。
    /// 这里在动画结束的瞬间清一次偏移，双保险再延迟 120ms 清一次（WebKit 的
    /// scrollIntoView 有时比动画更晚落地）。
    private func settleScrollAfterKeyboard() {
        guard pageScrollLocked else { return }
        webView?.scrollView.contentOffset = .zero
        webView?.evaluateJavaScript("try{window.__dshLayoutFix&&window.__dshLayoutFix();}catch(e){}") { _, _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.pageScrollLocked else { return }
            self.webView?.scrollView.contentOffset = .zero
        }
    }

    /// 判定当前页面是不是 DSH 自身页面：与最近一次「标记为 DSH 服务」的地址同主机即为自身页面。
    /// `dshServiceHost` 尚未标记时（冷启动 / 重试 / 清缓存路径不会更新它）默认按自身页面处理，
    /// 避免 DSH 页被当成外部网页、顶部被多推一个安全区（v1.0.70 的「顶部多一块空白」就是这么来的）。
    /// 通用性判据：当前加载的页面是否为 DSH 自身主控页面
    /// 无论任何玩家使用何种 IP、域名、内网穿透、任意端口（3083、8956、8888 等任意端口均 100% 自动支持）：
    /// 1. 外部公网大模型（通义千问、文心一言等），100% 判定为外部页面；
    /// 2. 加载时由用户操作或入口显式指定的 isCurrentServiceDSH 具有权威判定；
    /// 3. 与当前激活或配置的主控地址同 host，且非已知外部公网网页，即为自身服务。
    private func isOwnServicePage(url: URL?) -> Bool {
        guard let url = url else { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }

        // 1. 任何外部 http(s) 公网域名（无论是不是知名大模型），都不可能是用户的局域网/自建 DSH 服务
        let publicWebKeywords = [
            "aliyun.", "baidu.", "doubao.", "moonshot.", "tencent.",
            "chatglm.", "xfyun.", "openai.", "chatgpt.", "claude.", "google.", "grok."
        ]
        if publicWebKeywords.contains(where: { host.contains($0) }) {
            return false
        }

        // 1.5 路径层权威信号：/dsh/ 是 DSH 前端固定挂载路径（隧道、网关、dsh-anywhere 全走这里）。
        //     用户从快捷卡片或外链打开时 markAsDSHService 为 false，但路径已经说明它就是 DSH 页面，
        //     否则白屏诊断与状态栏留白会被整段跳过（v1.0.120 实测隧道地址踩到过这个坑）。
        let path = url.path.lowercased()
        if path.contains("/dsh") { return true }

        // 1.8 🔴 v1.0.130：动态 host 匹配**优先于**生命周期标记（自愈被污染的归属）。
        //   isCurrentServiceDSH 会被「重试」「清缓存重载」两条路径写坏成 false（它们加载的
        //   明明就是 DSH 地址，v1.0.130 之前却传 false），一旦写坏，DSH 页被当外部网页
        //   整体下推一个状态栏（59pt）。外部公网大模型网页绝不可能与用户主控地址同 host
        //   —— 同 host 即 DSH 页，这里顺手把标记掰回 true，永不复发。
        if let svc = dshServiceHost?.lowercased(), !svc.isEmpty, host == svc {
            isCurrentServiceDSH = true
            return true
        }

        // 2. 权威生命周期标记：由用户操作或入口显式指定的属性（切换到外部网页时明确为 false）
        if let isDSH = isCurrentServiceDSH {
            return isDSH
        }

        // 3. 动态匹配：只要是用户当前连接的电脑端主控地址（无论端口是 3083、8956 还是任意端口）
        if let svc = dshServiceHost?.lowercased(), !svc.isEmpty {
            return host == svc
        }
        var hosts = ["localhost", "127.0.0.1"]
        for raw in [defaultURL, UserDefaults.standard.string(forKey: Keys.lastURL)] {
            if let h = raw.flatMap({ URL(string: $0)?.host?.lowercased() }), !h.isEmpty { hosts.append(h) }
        }
        return hosts.contains(host)
    }

    /// 🔴 R110（2026-12-03）**已停用**：全 App 统一避让状态栏（见 updateTopSafeAreaFor），
    /// 顶部约束恒为 0，不再需要"哪一页可以全屏"的判据。本函数保留只作历史判据存档
    /// （2.2.33/34/35 三版在此打补丁），**禁止再被任何布局路径调用**——再引入特批
    /// 就等于把外部网页重新顶回状态栏。要恢复沉浸式，必须先解决顶栏背景与状态栏的贴合。
    /// v2.2.32（2026-12-02 老总报障）：只有「DSH 主控页」才允许顶部 0 全屏（页内顶栏 CSS 自绘留白）；
    /// 其余一律让开 iOS 状态栏。旧判据 isOwnServicePage 只比 host，9009 / 19999 等自建页与 DSH 同
    /// host 就被当成自身页 → 内容钻进状态栏/灵动岛，超出屏幕。这里把判据收紧到「同 host + 同端口」。
    /// 避让量直接用 view.safeAreaInsets.top：灵动岛 ≈59pt、刘海 ≈44pt、8P 及更早 ≈20pt，系统自动区分机型。
    private func isFullBleedDSHPage(url: URL?) -> Bool {
        guard let url = url, let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let lowerPath = url.path.lowercased()

        // 🔴 R108（2026-12-03）：v2.2.33 只比 host+端口，在 liugw / 9060 隧道下
        //   9009、19999、数独、CLI 与 DSH 主控同 host + 同 443 端口，被全判成"全屏 DSH 页"
        //   → constant 设成负值抵消安全区 → 装机后外部网页仍顶进状态栏。
        //   唯一可靠判据：网关 URL 格式 `域名/?password=XXX&<服务路径>`，服务路径是 query 里
        //   跳过 password/token 后的第一个裸段；只有 dsh / dsh/... 才是主控全屏页。
        let query = url.query ?? ""
        if query.lowercased().contains("password=") {
            var svc = ""
            for seg in query.split(separator: "&") {
                let s = seg.lowercased()
                if s.hasPrefix("password=") || s.hasPrefix("token=") || s.hasPrefix("_pcf=") { continue }
                // 业务参数可能带 ?（例 &dsh/?foo=bar），服务路径取 ? 之前
                svc = s.split(separator: "?").first.map(String.init) ?? s
                break
            }
            // 只有 DSH 主控路径全屏；9009/、19999/、sudoku/、cli/ 等一律避让状态栏
            return svc == "dsh" || svc.hasPrefix("dsh/")
        }

        // 老格式 /dsh/xxx（dsh-anywhere 直挂）——仅路径本身就是 /dsh 开头才算全屏
        if lowerPath == "/dsh" || lowerPath.hasPrefix("/dsh/") { return true }

        // 直连主控：host+端口 配对命中任一「被标记过是主控」的地址（无隧道服务路径时）。
        // 🔴 R109（2026-12-03）：v2.2.34 曾把 Keys.lastURL 也当候选——但 loadURLString 对
        //   快捷卡片/地址框加载的**外部页**（markAsDSHService:false）同样写 lastURL，
        //   于是 9009 直连页「自己匹配自己」被判成主控全屏页 → 又顶回物理顶。
        //   候选只收三类：mainDSHURL（隧道/直连登录标记）、defaultURL、以及
        //   persistKnownDSHPair 持久化的 knownDSHPairs（历史主控地址 host:port 集合，
        //   兼容「隧道登录后 mainDSHURL=网关:443，直连局域网 IP:3083 也要能认出主控页」）。
        //   lastURL 绝不入列——它可能是任何外部页自己。
        let rawMain = UserDefaults.standard.string(forKey: "DSHios.mainDSHURL") ?? defaultURL
        var mainPairs: [(String, Int)] = []
        for u in [URL(string: rawMain), URL(string: defaultURL)] {
            guard let u = u, let h = u.host?.lowercased(), !h.isEmpty else { continue }
            let p = u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80)
            mainPairs.append((h, p))
        }
        if let savedPairs = UserDefaults.standard.stringArray(forKey: "DSHios.knownDSHPairs") {
            for raw in savedPairs {
                let parts = raw.split(separator: ":")
                if parts.count == 2, let p = Int(parts[1]), !parts[0].isEmpty {
                    mainPairs.append((parts[0].lowercased(), p))
                }
            }
        }
        let pagePort = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        if mainPairs.contains(where: { $0.0 == host && $0.1 == pagePort }) { return true }
        // dshServiceHost 是运行时标记、不带端口，只在没有其它候选时按同 host 兜底
        if let svc = dshServiceHost?.lowercased(), !svc.isEmpty, host == svc {
            return mainPairs.isEmpty
        }
        return false
    }

    /// 🔴 R109：把「确认是主控」的地址持久化成 host:port 对（isFullBleedDSHPage 直连分支候选）。
    /// 只在 markAsDSHService==true 的加载路径调用；去重、上限 8 条（新地址挤掉最旧的）。
    private func persistKnownDSHPair(_ url: URL) {
        guard let h = url.host?.lowercased(), !h.isEmpty else { return }
        let p = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        let pair = "\(h):\(p)"
        var arr = UserDefaults.standard.stringArray(forKey: "DSHios.knownDSHPairs") ?? []
        arr.removeAll { $0 == pair }
        arr.insert(pair, at: 0)
        if arr.count > 8 { arr = Array(arr.prefix(8)) }
        UserDefaults.standard.set(arr, forKey: "DSHios.knownDSHPairs")
    }
    /// 外部网页 / 自建仪表盘（9009、19999 等）顶部避让 iOS 状态栏/灵动岛；
    /// DSH 页面保持全屏，由页内顶栏 CSS 自行让出安全区。
    ///
    /// 🔴 R107（2026-12-02）：锚点已是 safeAreaLayoutGuide.topAnchor（天然在状态栏之下），
    ///   所以「外部网页」的 constant 恒为 0 即可，不再手动加 safeAreaInsets.top
    ///   —— 那会把 webView 再往下推一个状态栏高度（双重留白），且首屏读到 0 时形同虚设。
    ///   「DSH 主控页」才需要用**负** constant 把顶部抵消回屏幕物理顶（全屏诉求）。
    private func updateTopSafeAreaFor(url: URL?) {
        // 🔴 R110（2026-12-03 老总令）：**整个 App 零例外让出状态栏，不再区分页面**。
        //   2.2.33 / 2.2.34 / 2.2.35 连续三版都在"谁是 DSH 主控页"上打补丁（隧道 password
        //   query 服务路径、直连 host:port 配对、lastURL、mainDSHURL、knownDSHPairs、DOM 探针），
        //   判定腿越多越容易漏：任一条腿写错，外部网页就又被顶回物理顶、内容压进状态栏。
        //   老总定调「你要整个 app 都限制呀，任何页面」——那就干脆取消特批：
        //   webView 顶边永远贴 safeAreaLayoutGuide.topAnchor（系统天然避开灵动岛/刘海/状态栏），
        //   constant 恒为 0。任何页面（DSH 主控、9009 仪表盘、数独、外部大模型页）都进不了状态栏。
        guard webViewTopConstraint != nil else { return }
        guard webViewTopConstraint.constant != 0 else { return }
        webViewTopConstraint.constant = 0
        UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
    }

    /// 顶部约束偏移量。R110 起**恒为 0**：全 App 统一避让状态栏，不存在全屏特例。
    /// 保留该函数是为了让所有历史调用点（键盘/旋转/滚动锁/DOM 探针）行为一致，
    /// 避免再出现"某条路径单独算负值贴回物理顶"的漏网腿。
    private func topConstant(_ isFullBleed: Bool) -> CGFloat {
        return 0
    }

    /// 整页滚动锁（v1.0.129）—— 只对 DSH 主控页生效。
    ///
    /// 老总真机实锤：顶栏、底栏（含会话框）会跟着整页一起上下滑。
    /// 正确行为：顶栏/底栏钉死，只有中间会话内容区自己滚；键盘弹出与收起
    /// 各自停在一个固定位置，整页绝不许再动。
    ///
    /// 判据**只认页内探针的 DOM 回报**（#root + DSH 移动框架特征），
    /// 绝不按 host/端口猜 —— 9009 自建仪表盘、公网大模型网页可能与 DSH 同域，
    /// 按 host 猜必然误锁（老总的仪表盘必须能自由滚）。
    ///
    /// 双通道保证：
    /// ① 页内 CSS 通道：html/body 固定 + overflow hidden，frame 高度跟随视口，
    ///    键盘压缩视口时整页自动收高，不会靠滚动去够输入框；
    /// ② 原生通道（这里）：把 WKScrollView 偏移恒定钉回 0 + 关掉橡皮筋，
    ///    即使页内 JS 全死、CSS 没生效，整页也拖不动。
    private func updatePageScrollLock(domIsDSH: Bool? = nil) {
        if let flag = domIsDSH { domConfirmsDSHPage = flag }
        // 🔴 R110（2026-12-03 老总令）：全 App 一律让出状态栏，DOM 探针只负责滚动锁，
        //   **不再有任何「掰回物理顶」的分支**。历史上这条腿（DOM 确认 + URL 判据双确认 +
        //   负 constant）正是外部页被顶进状态栏的漏网路径之一：URL 腿一旦误判，
        //   这里就把已经正确避让的 webView 重新推回物理顶。现在只兜底归零，方向单向。
        if webViewTopConstraint != nil, webViewTopConstraint.constant != 0 {
            isCurrentServiceDSH = true
            webViewTopConstraint.constant = 0
            UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
        }
        let shouldLock = domConfirmsDSHPage
        guard let sv = webView?.scrollView else { return }
        let changed = (shouldLock != pageScrollLocked)
        pageScrollLocked = shouldLock
        sv.bounces = !shouldLock
        sv.alwaysBounceVertical = !shouldLock
        sv.alwaysBounceHorizontal = false
        sv.isScrollEnabled = !shouldLock
        if changed {
            sv.showsVerticalScrollIndicator = !shouldLock
            if shouldLock { sv.contentOffset = .zero }
        } else if shouldLock && (sv.contentOffset.y != 0 || sv.contentOffset.x != 0) {
            // 新页面首帧 / 键盘动画过程中可能带进偏移，锁定期一律清零
            sv.contentOffset = .zero
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        // webView 可能尚未创建（viewDidLoad 之前系统就会回调一次）
        guard webView != nil, webViewTopConstraint != nil else { return }
        // 🔴 R90 兜底：视图挂窗后安全区首次变化时再同步一次外观（trait 传播时序保险）
        syncWebViewInterfaceStyle()
        // 旋转/刘海变化时，外部网页页面的顶部避让量跟着刷新
        updateTopSafeAreaFor(url: webView.url)
        // 状态栏高度随机型变化（无刘海 20pt、刘海 47pt、灵动岛 59pt），
        // 把系统给的真实值下发给页面，顶栏按它留白，不写死像素。
        publishStatusBarHeight()
    }

    /// 把状态栏高度下发给页内脚本。
    /// `env(safe-area-inset-top)` 在这个 WKWebView 里取到的是 0（viewport-fit=cover 不可靠），
    /// 所以改用原生侧的 `safeAreaInsets.top`，它由系统按机型、横竖屏、刘海/灵动岛实时给出。
    ///
    /// v1.0.79 修正：之前除以了 `UIScreen.scale`，把 59pt 缩成约 20px 下发，
    /// 侧栏内容只让出 20px，顶进了状态栏（用户截图：标志被电量图标压住）。
    /// CSS 像素在 viewport width=device-width 下就等于 pt，不能再除。
    private func publishStatusBarHeight() {
        let insets = view.safeAreaInsets
        // 竖屏判断：用视图自身宽高，不依赖已弃用的 statusBarOrientation
        let isPortrait = view.bounds.height >= view.bounds.width
        let bottomValue = iOSSafeArea.effectiveBottom(systemBottom: insets.bottom)
        // 🔴 R110（2026-12-03）：webView 顶边现在**恒贴 safeAreaLayoutGuide.topAnchor**，
        //   页面可视区本来就从状态栏下沿开始，页内不再需要为状态栏留白。
        //   下发 0 才能让 DSH 顶栏贴合安全区下沿；若仍下发 59，顶栏会在安全区下再空一大截。
        //   （v1.0.79 的「不能除 scale」结论仍然有效，只是现在这个值恒为 0。）
        let px = 0
        let bp = Int(bottomValue.rounded())
        let deviceId = iOSSafeArea.machineIdentifier
        let summary = iOSSafeArea.debugSummary(systemTop: insets.top, systemBottom: insets.bottom, isPortrait: isPortrait)
        // 保持 __dshSetStatusBar 既有语义不变（页内 shim 依赖它），额外挂 __dshSafeArea 供按需取用。
        // __dshSafeAreaReady 表示"这一次下发是权威值"，页内据此区分「未下发」与「下发为 0」
        // （有 Home 键机型 bottom 合法值就是 0，不能当成缺省）。
        let js = "(function(){try{"
            + "if(window.__dshSetStatusBar)window.__dshSetStatusBar(\(px));"
            + "document.documentElement.style.setProperty('--dsh-sb-native','\(px)px');"
            + "window.__dshSafeArea={top:\(px),bottom:\(bp),device:\"\(deviceId)\"};"
            + "window.__dshSafeAreaReady=1;"
            + "window.__dshSafeAreaDebug=\"\(summary)\";"
            + "}catch(e){}})();"
        webView.evaluateJavaScript(js) { _, _ in }
    }

    deinit {
        navigationTimer?.invalidate()
        menuAutoHideTimer?.invalidate()
        pathMonitor?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UI

    private func setupUI() {
        view.backgroundColor = .systemBackground

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // iOS 15+ 用新 API 显式允许内容 JS；iOS 14 默认即允许（废弃的 javaScriptEnabled 与两个 KVC 私有键已移除）
        if #available(iOS 15.0, *) {
            config.defaultWebpagePreferences.allowsContentJavaScript = true
        }
        // 绑定持久化数据存储，确保静态资源磁盘缓存生效
        config.websiteDataStore = WKWebsiteDataStore.default()
        // 电脑端一些老页面（如 8210 TTS）没写 <meta name="viewport">，
        // WKWebView 会按 980px 桌面宽渲染再整体缩小 → UI/按钮比例怪。
        // 在每个页面文档开头注入标准移动端 viewport 修正（仅当页面自己没写时生效）。
        let viewportFix = WKUserScript(source: """
            (function() {
              var meta = document.querySelector('meta[name="viewport"]');
              if (!meta) {
                meta = document.createElement('meta');
                meta.name = 'viewport';
                document.head.appendChild(meta);
              }
              // 彻底禁用全局双击放大与误触放大，锁定视口，确保移动端绝不出现全页面缩放失控
              meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';
            })();
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(viewportFix)
        // iOS 16 的 WebKit 缺少桌面端构建默认可用的一部分较新 Web API，
        // 任一缺失都会让首个内联脚本抛错 → #root 永远空 = 白屏。
        // 在文档开始前注入最小语义等价的 polyfill（仅在原生缺失时生效）。
        // 严格遵循 1.0.70 黄金基线：直接注入兼容补丁，绝不在外层套闭包，确保 Polyfill 100% 暴露到全局作用域
        for src in Self.iosCompatShims {
            config.userContentController.addUserScript(
                WKUserScript(source: src,
                             injectionTime: .atDocumentStart,
                             forMainFrameOnly: false))
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.delegate = self
        // 🟢 2026-11-09 老总令「App 不是自适应暗黑吗，白天模式哪里去了」：
        //   撤回 11-08 的「WebView 恒暗」——改回跟随系统外观（白天白 / 夜里黑）。
        //   页面侧同步撤回恒暗（网关 v31 种子 zcode-theme=system、插件 meta 改 light dark），
        //   各模块仍同一套外观，不会再一黑一白。
        //   🔴 R90（v2.2.17）：.unspecified 改为「显式跟随系统 + trait 变化同步」——
        //      unspecified 在窗口未挂载前创建的 WebView 会缓存 light trait 且不再刷新，
        //      prefers-color-scheme 恒 light → 暗黑模式下 ZCode 弹层白底白字（真机实锤）。
        webView.overrideUserInterfaceStyle = (traitCollection.userInterfaceStyle == .dark) ? .dark : .light
        // 🟢 R72（v2.2.2）键盘必弹根修：WKWebView 默认只认「用户手势内同步 focus()」
        //   （keyboardDisplayRequiresUserAction 默认 true），待发送排队后点会话框，
        //   链路上任何一环吞掉聚焦键盘就永远不弹。关掉限制后页面/原生任何聚焦都弹键盘；
        //   「点发送不弹键盘」的诉求由插件侧发送抑制兜底（v1.2.8 条件化抑制）。
        //   该属性不是公开 API，直接赋值 CI 编译报 exit 65（build 156 教训），必须走 KVC。
        // 🔴 R74（v2.2.3）安装闪退根修：该键是 UIWebView 时代属性，部分 iOS 的 WKWebView
        //   根本没有这个键，直接 KVC → NSUnknownKeyException → viewDidLoad 当场闪退
        //   （v2.2.2(157) 真机「安装即闪退」实锤；R72 教训②「iOS 14+ 实测可用」已被推翻——
        //   当晚手机信标只验证了页面侧修复，App 侧 KVC 从未上过真机）。
        //   只有 setter 真实存在才赋值；不存在就跳过，键盘弹不弹交给插件 v1.2.8 手势同步聚焦兜底。
        if webView.responds(to: Selector(("setKeyboardDisplayRequiresUserAction:"))) {
            webView.setValue(false, forKey: "keyboardDisplayRequiresUserAction")
        }
        // 🟢 R73（v2.2.2）：移除键盘上方系统辅助条（↑↓完成，约 90px），内容贴键盘顶。
        Self.dshRemoveFormAccessoryBar()
        // 🔴 R105（v2.2.31）真机自检：连续两次读 accessory **必须是同一实例**。旧写法每次
        //   新建 UIView → UIKit 按身份比较 → 键盘建立过程中反复拆宿主 → 事务中途 abort、
        //   键盘不弹（点一次原生按钮才救活）。结果打回网关，装机后一眼看出修复有没有落地。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            let a = self.webView.inputAccessoryView
            let b = self.webView.inputAccessoryView
            self.dshBeacon("acc same=\((a !== nil && a === b) ? 1 : 0) h=\(Int((a?.bounds.height ?? -1).rounded()))")
        }
        // 彻底禁止 WKWebView 原生缩放手势与双击放大页面（除灯箱图片手势由 JS 专属接管）
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.bouncesZoom = false
        config.userContentController.add(Self.makeErrorBridge(owner: self), name: "dshErrors")
        // 🔴 R91（v2.2.18，2026-11-21）：换版缓存混载自动自愈桥——页面侧比对「本页已加载
        //    chunk」vs「服务器当前 HTML 引用 chunk」，不一致即缓存混载（桌面已换版）→
        //    页面 postMessage 本桥 → 原生限频清缓存重载（R87 决策树的自动化，根治每次
        //    桌面换版后手机端白屏/样式错配的固定疼痛）。
        config.userContentController.add(Self.makeCacheHealBridge(owner: self), name: "dshCacheHeal")
        // v1.0.129：页内探针回报「这是不是 DSH 主控页」，原生据此决定锁不锁整页滚动
        config.userContentController.add(Self.makePageKindBridge(owner: self), name: "dshPage")
        config.userContentController.add(Self.makeFileTransferBridge(owner: self), name: "dshFileTransfer")
        config.userContentController.add(Self.makeVoiceInputBridge(owner: self), name: "dshVoiceInput")
        config.userContentController.add(Self.makeAppUpdateBridge(owner: self), name: "dshAppUpdate")
        // 2.0 原生统一增强桥接（任务状态/OCR/灵动岛通信）
        config.userContentController.add(Self.makeNativeBridge(owner: self), name: "dshNativeBridge")
        // v1.0.74：禁止侧滑返回上一个 URL。页面内的返回（抽屉、会话切换）走页面自己的逻辑，
        // WebView 的历史回退会跳出当前服务地址，用户明确不要。
        webView.allowsBackForwardNavigationGestures = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // 丝滑滚动体验：启用原生惯性加速与回弹（同 Hermes Studio），消除粘滞感
        webView.scrollView.decelerationRate = .fast
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = false
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        // 首帧到达前保持透明：加载期间露出的是原生加载态，不会白屏闪一下。
        webView.alpha = 0
        view.addSubview(webView)
        self.webView = webView

        let activity = UIActivityIndicatorView(style: .large)
        activity.hidesWhenStopped = true
        activity.color = .secondaryLabel
        activity.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activity)
        self.activityIndicator = activity

        // 顶/底约束只创建一次并持有引用：键盘避让（压缩高度）与外部网页安全区都靠动态改它们实现
        // 🔴 R107（2026-12-02）：顶部锚点从 view.topAnchor 改为 view.safeAreaLayoutGuide.topAnchor。
        //   旧锚点是屏幕物理顶，靠 constant=view.safeAreaInsets.top 手动下推；首屏 insets 常读到 0、
        //   didCommit 时序早、DOM 探针又会把 constant 掰回 0，三重叠加导致 9009/19999/外网页
        //   实际仍顶进状态栏。改用 safeAreaLayoutGuide 后系统天然避让状态栏/灵动岛/刘海，
        //   只有 DSH 主控页才用负 constant 抵消回物理顶（页内顶栏 CSS 自绘留白）。
        webViewTopConstraint = webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        webViewBottomConstraint = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            webViewTopConstraint,
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webViewBottomConstraint,

            activity.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        setupErrorOverlay()
        setupMenuButton()
    }

    /// 加载失败时的错误浮层（白屏根因修复：以前 didFail 只是停转圈，界面空白无提示）。
    private func setupErrorOverlay() {
        let overlay = UIView()
        overlay.backgroundColor = .systemBackground
        overlay.isHidden = true
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)

        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 12
        container.alignment = .center
        container.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(container)

        let icon = UIImageView(image: UIImage(systemName: "wifi.exclamationmark"))
        icon.tintColor = .systemRed
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let title = UILabel()
        title.text = "无法连接到 DSH"
        title.font = .preferredFont(forTextStyle: .title2)
        title.textAlignment = .center

        let detail = UILabel()
        detail.numberOfLines = 0
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.textColor = .secondaryLabel
        detail.textAlignment = .left   // 🔴 v1.0.142 文案规范：多行说明靠左
        detail.lineBreakMode = .byWordWrapping

        let hint = UILabel()
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.textAlignment = .left   // 🔴 v1.0.142 文案规范：编号提示 1-2-3 靠左对齐
        hint.text = """
        请确认：
        1. 电脑端 DSH 正在运行（支持官方原版）
        2. 手机与电脑在同一局域网 WiFi
        3. 电脑端已安装并启用协同插件（dsh-anywhere）
        """

        let retryButton = UIButton(type: .system)
        retryButton.setTitle("重试", for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        let changeButton = UIButton(type: .system)
        changeButton.setTitle("换一个地址", for: .normal)
        changeButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        changeButton.addTarget(self, action: #selector(openMenuDirectly), for: .touchUpInside)

        // 连不上时直接扫码：扫电脑端显示的地址二维码，自动填地址并连接（v1.0.71）
        let scanButton = UIButton(type: .system)
        scanButton.setTitle("📷 扫码连接（无需手动输入）", for: .normal)
        scanButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        scanButton.tintColor = .systemBlue
        scanButton.addTarget(self, action: #selector(scanFromErrorOverlay), for: .touchUpInside)

        let guideButton = UIButton(type: .system)
        guideButton.setTitle("📖 查看官方 DSH 连接教程与说明", for: .normal)
        guideButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        guideButton.setImage(UIImage(systemName: "book.pages"), for: .normal)
        guideButton.tintColor = .systemBlue
        guideButton.addTarget(self, action: #selector(openConnectionGuide), for: .touchUpInside)

        container.addArrangedSubview(icon)
        container.addArrangedSubview(title)
        container.addArrangedSubview(detail)
        container.addArrangedSubview(hint)
        container.addArrangedSubview(retryButton)
        container.addArrangedSubview(scanButton)
        container.addArrangedSubview(changeButton)
        container.addArrangedSubview(guideButton)

        // v1.0.86：内容比屏幕高时，纯 centerY 会把整块顶出屏幕上方（真机上提示跑到天上）。
        // 改成上下都挂约束、优先级让位给内容高度：内容少时居中，内容多时贴安全区、不再溢出。
        container.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let centerY = container.centerYAnchor.constraint(equalTo: overlay.centerYAnchor)
        centerY.priority = .defaultHigh
        let topLimit = container.topAnchor.constraint(greaterThanOrEqualTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 16)
        let bottomLimit = container.bottomAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -16)

        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            centerY,
            topLimit,
            bottomLimit,
            container.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 32),
            container.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -32)
        ])

        self.errorOverlay = overlay
        self.errorTitleLabel = title
        self.errorDetailLabel = detail
    }

    /// 加载 16 帧 DeepSeek Q萌小胖鲸动态循环图片（吐水泡泡+呼吸摇摆）
    private static func createAnimatedFatWhaleFrames() -> [UIImage] {
        var frames: [UIImage] = []
        for i in 0..<16 {
            if let img = UIImage(named: "WhaleAnim_\(i)")?.withRenderingMode(.alwaysOriginal) {
                frames.append(img)
            }
        }
        return frames
    }

    /// 优先使用 DeepSeek 萌系小胖鲸圆形切片，回退到原生绘制
    private static func createCuteWhaleImage(size: CGSize, alpha: CGFloat = 1.0) -> UIImage {
        if let firstAnim = UIImage(named: "WhaleAnim_0") {
            return firstAnim.withRenderingMode(.alwaysOriginal)
        }
        if let mascot = UIImage(named: "WhaleMascot") {
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let cgCtx = ctx.cgContext
                cgCtx.setAlpha(alpha)
                let rect = CGRect(origin: .zero, size: size)
                // 绘制圆形裁剪
                let circle = UIBezierPath(ovalIn: rect)
                circle.addClip()
                // 填充柔和浅海蓝微质感底色
                UIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 1.0).setFill()
                circle.fill()
                mascot.draw(in: rect)
                // 绘制细腻的半透明白微边框
                let stroke = UIBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                stroke.lineWidth = 1.5
                UIColor.white.withAlphaComponent(0.92).setStroke()
                stroke.stroke()
            }
        }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.setAlpha(alpha)

            // 绘制底板与小鲸鱼：可爱圆润身体 + 呆萌小圆眼 + 微笑小嘴 + 翘起的小尾巴
            // 采用 DeepSeek 经典品牌蓝 (#4D6BFE) 与海天蓝渐变
            let w = size.width
            let h = size.height

            // 鲸鱼身体主轮廓
            let bodyPath = UIBezierPath()
            // 从尾巴上方开始
            bodyPath.move(to: CGPoint(x: w * 0.88, y: h * 0.35))
            // 尾巴凹槽
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.95, y: h * 0.22), controlPoint: CGPoint(x: w * 0.92, y: h * 0.26))
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.48), controlPoint: CGPoint(x: w * 0.85, y: h * 0.38))
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.96, y: h * 0.62), controlPoint: CGPoint(x: w * 0.90, y: h * 0.58))
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.80, y: h * 0.55), controlPoint: CGPoint(x: w * 0.88, y: h * 0.64))
            
            // 下腹部（丰满可爱的圆弧肚皮）
            bodyPath.addCurve(to: CGPoint(x: w * 0.16, y: h * 0.60),
                              controlPoint1: CGPoint(x: w * 0.60, y: h * 0.78),
                              controlPoint2: CGPoint(x: w * 0.30, y: h * 0.78))
            
            // 圆滚滚的头部
            bodyPath.addCurve(to: CGPoint(x: w * 0.18, y: h * 0.28),
                              controlPoint1: CGPoint(x: w * 0.04, y: h * 0.50),
                              controlPoint2: CGPoint(x: w * 0.06, y: h * 0.30))
            
            // 萌萌的头顶与背鳍
            bodyPath.addCurve(to: CGPoint(x: w * 0.55, y: h * 0.30),
                              controlPoint1: CGPoint(x: w * 0.30, y: h * 0.24),
                              controlPoint2: CGPoint(x: w * 0.45, y: h * 0.26))
            // 背鳍
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.62, y: h * 0.16), controlPoint: CGPoint(x: w * 0.56, y: h * 0.20))
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.68, y: h * 0.36), controlPoint: CGPoint(x: w * 0.66, y: h * 0.25))
            
            // 连回尾柄
            bodyPath.addQuadCurve(to: CGPoint(x: w * 0.88, y: h * 0.35), controlPoint: CGPoint(x: w * 0.78, y: h * 0.40))
            bodyPath.close()

            // 填充鲸鱼身体主色
            UIColor(red: 0.25, green: 0.45, blue: 0.98, alpha: 1.0).setFill()
            bodyPath.fill()

            // 可爱腮红（粉萌腮红圈）
            let blushPath = UIBezierPath(ovalIn: CGRect(x: w * 0.20, y: h * 0.48, width: w * 0.12, height: h * 0.08))
            UIColor(red: 1.0, green: 0.48, blue: 0.65, alpha: 0.85).setFill()
            blushPath.fill()

            // 灵动大眼睛（黑圆珠 + 亮闪闪高光）
            let eyePath = UIBezierPath(ovalIn: CGRect(x: w * 0.22, y: h * 0.34, width: w * 0.10, height: w * 0.10))
            UIColor(red: 0.08, green: 0.10, blue: 0.18, alpha: 1.0).setFill()
            eyePath.fill()

            // 眼睛白色高光小点
            let sparklePath = UIBezierPath(ovalIn: CGRect(x: w * 0.235, y: h * 0.35, width: w * 0.038, height: w * 0.038))
            UIColor.white.setFill()
            sparklePath.fill()

            // 可爱小鱼鳍（侧胸鳍）
            let finPath = UIBezierPath()
            finPath.move(to: CGPoint(x: w * 0.38, y: h * 0.52))
            finPath.addQuadCurve(to: CGPoint(x: w * 0.48, y: h * 0.68), controlPoint: CGPoint(x: w * 0.46, y: h * 0.56))
            finPath.addQuadCurve(to: CGPoint(x: w * 0.38, y: h * 0.52), controlPoint: CGPoint(x: w * 0.40, y: h * 0.65))
            finPath.close()
            UIColor(red: 0.18, green: 0.36, blue: 0.88, alpha: 0.9).setFill()
            finPath.fill()

            // 喷出的小水花（头顶萌萌的三瓣小水滴）
            let spout1 = UIBezierPath(ovalIn: CGRect(x: w * 0.34, y: h * 0.12, width: w * 0.05, height: h * 0.08))
            let spout2 = UIBezierPath(ovalIn: CGRect(x: w * 0.41, y: h * 0.06, width: w * 0.06, height: h * 0.10))
            let spout3 = UIBezierPath(ovalIn: CGRect(x: w * 0.49, y: h * 0.10, width: w * 0.05, height: h * 0.08))
            UIColor(red: 0.45, green: 0.78, blue: 1.0, alpha: 0.9).setFill()
            spout1.fill()
            spout2.fill()
            spout3.fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    /// 右缘悬浮菜单按钮（半透明、可滑动、不用自动隐藏）。
    ///
    /// 旧实现把它钉死在右下角 40×40，正好压在页面的输入框/发送键上，点不动（用户报障）。
    /// 现在改成「从右缘滑出」：
    /// - 收起态只露出 `menuCollapsedPeek` 宽的一条把手，几乎不占页面热区；
    /// - 手指在按钮上左右拖动可跟手展开/收起（`UIPanGestureRecognizer`），点一下也能切换；
    /// - 展开后静置 `menuAutoHideDelay` 秒自动收起，不遮挡页面；
    /// - 选右缘是因为 iOS 的「侧滑返回」手势占用左缘，放左缘会和系统手势打架。
    /// 🔴 R57（v2.1.9，老总 2026-11-01 令「回退上个版本」）：v2.1.8 的自由拖放抢占了右缘
    ///   出抽屉手势、长滑把悬浮球拖到屏中间还不回弹 —— 本文件整段回退到 v2.1.7 黄金基线
    ///   （trailing 钉右缘 + 两档滑出 + 3 秒自动收起），一行不动。
    private func setupMenuButton() {
        let button = UIButton(type: .custom)
        // 彻底消除任何投影或多重图层错位：单体透明圆角容器，绝不产生双重圆
        button.backgroundColor = .clear
        button.layer.cornerRadius = Self.menuButtonSide / 2
        button.clipsToBounds = true
        button.layer.shadowOpacity = 0.0
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(menuTapped), for: .touchUpInside)
        button.accessibilityLabel = "DSH 菜单"
        button.accessibilityHint = "向左滑出或点击打开菜单"

        // 装载 16 帧 DeepSeek Q 萌小胖鲸高清循环动画
        let animFrames = Self.createAnimatedFatWhaleFrames()
        if !animFrames.isEmpty, let animImage = UIImage.animatedImage(with: animFrames, duration: 1.25) {
            button.setImage(animImage, for: .normal)
        } else {
            let staticImage = Self.createCuteWhaleImage(size: CGSize(width: Self.menuButtonSide, height: Self.menuButtonSide))
            button.setImage(staticImage, for: .normal)
        }
        button.imageView?.contentMode = .scaleAspectFit
        button.contentHorizontalAlignment = .fill
        button.contentVerticalAlignment = .fill

        view.addSubview(button)

        self.menuTrailingConstraint = button.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: Self.menuCollapsedConstant)
        // 🔴 R58：centerY 常驻引用，供右缘手势全程跟手指高度
        self.menuCenterYConstraint = button.centerYAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -56)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.menuButtonSide),
            button.heightAnchor.constraint(equalToConstant: Self.menuButtonSide),
            self.menuTrailingConstraint,
            // 竖直位置比正中略高：首启 hero 页的输入卡大约在 y=410 起，
            // 上移 56pt 后把手完全落在它上方，不与输入框/发送键抢触点。
            self.menuCenterYConstraint
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(menuPanned(_:)))
        button.addGestureRecognizer(pan)

        // 🌟 长按小鲸鱼悬浮球：直接呼出当前网页的快捷添加/管理（符合老总「长按才有选择」铁律）
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(menuLongPressed(_:)))
        longPress.minimumPressDuration = 0.45
        button.addGestureRecognizer(longPress)

        // 添加右侧全屏幕边缘滑动手势：屏幕右边缘任何位置向左滑，均可呼出悬浮鲸鱼按钮
        let edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(rightEdgePanned(_:)))
        edgePan.edges = .right
        edgePan.cancelsTouchesInView = false
        view.addGestureRecognizer(edgePan)

        // 🔴 R75（老总 2026-11-12「鲸鱼要在右侧屏幕任何滑动就出来，不能只按住图标拖」）：
        //   UIScreenEdgePanGestureRecognizer 的系统机制要求起手贴死物理边缘且初始方向横向，
        //   沿右缘竖滑它根本不 begin → 鲸鱼唤不出。补一条右缘条带竖向 pan：
        //   起手在条带内、竖向位移占优即接管，鲸鱼全程跟手指高度并保持展开。
        //   横向滑动仍归 edgePan（短滑鲸鱼/长滑抽屉两档），鲸鱼本体拖动仍归 menuPanned；
        //   放行判定见 gestureRecognizerShouldBegin（不 begin 就不影响网页任何触摸）。
        let stripPan = UIPanGestureRecognizer(target: self, action: #selector(rightStripPanned(_:)))
        stripPan.cancelsTouchesInView = true
        stripPan.delegate = self
        view.addGestureRecognizer(stripPan)
        self.rightStripPan = stripPan

        self.menuButton = button
        self.setMenuExpanded(false, animated: false)
    }

    /// 🔴 R58+R60：小鲸鱼垂直位置跟手指。纵向任意高度都可以，只避开状态栏/底部手势条
    ///   半颗按钮的距离；横向吸附右缘不动（老总 2026-11-01 定版）。
    ///   🔴 R60 换算修正：centerY 锚在 **safeAreaLayoutGuide 中心**（真机 ≠ view 中心，
    ///   差 (insets.top-insets.bottom)/2 ≈ 12.5pt，正是「滑动出来高度位置不对」），常量必须
    ///   相对安全区中心换算，否则真机永远差半截。
    private func updateWhaleY(_ touchY: CGFloat) {
        guard let cy = menuCenterYConstraint else { return }
        let half = Self.menuButtonSide / 2
        let minY = view.safeAreaInsets.top + half + 4
        let maxY = view.bounds.height - view.safeAreaInsets.bottom - half - 4
        let clampedY = min(max(touchY, minY), maxY)
        let safeMidY = view.safeAreaInsets.top + (view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom) / 2
        cy.constant = clampedY - safeMidY
    }

    /// 右屏幕边缘左滑唤醒手势：在屏幕右边缘任意高度向左滑，即可流畅拉出小鲸鱼悬浮按钮
    @objc private func rightEdgePanned(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard let button = menuButton, let constraint = menuTrailingConstraint else { return }
        switch gesture.state {
        case .began:
            menuAutoHideTimer?.invalidate()
            menuAutoHideTimer = nil
            // 🔴 R58：起手即跟手指高度
            updateWhaleY(gesture.location(in: view).y)
            view.layoutIfNeeded()
        case .changed:
            let translationX = gesture.translation(in: view).x // 向左滑 translationX < 0
            // 长滑（≥52pt）留给右侧面板：小鲸鱼不再跟着出来，停在收起态。
            if translationX < -52 {
                constraint.constant = Self.menuCollapsedConstant
                button.alpha = 0.20
                view.layoutIfNeeded()
                break
            }
            // 🔴 R58（老总 2026-11-01：纵向高度任意位置短滑都可以）：滑动全程垂直跟手指，
            //   不再只在 began 取一次高度（之前从屏幕下部起滑会跟不上，被钳在离底 100pt）。
            updateWhaleY(gesture.location(in: view).y)
            // 短滑：从收起态逐渐拉向展开态（横向吸附右缘不动）
            let base = Self.menuCollapsedConstant
            let targetConstant = max(Self.menuExpandedConstant, base + translationX)
            constraint.constant = targetConstant
            let progress = min(1.0, max(0.0, -translationX / (Self.menuButtonSide)))
            button.alpha = 0.20 + (progress * 0.70)
            view.layoutIfNeeded()
        case .ended, .cancelled:
            let translationX = gesture.translation(in: view).x
            let velocityX = gesture.velocity(in: view).x
            // 两档：长滑（≥52pt）打开右侧面板，小鲸鱼弹回收起；
            // 短滑（≥12pt）维持原行为，拉出小鲸鱼。
            if translationX < -52 {
                setMenuExpanded(false, animated: true)
                webView?.evaluateJavaScript(
                    "(function(){var b=document.querySelector('header button[aria-label=\"打开右侧边栏\"], button[aria-label=\"打开右侧边栏\"], [data-sidebar-right-expand=\"true\"], [data-sidebar-right-toggle]');if(b)b.click();})();",
                    completionHandler: nil)
            } else if translationX < -12 || velocityX < -200 {
                setMenuExpanded(true, animated: true)
            } else {
                setMenuExpanded(false, animated: true)
            }
        default:
            break
        }
    }

    /// 收起 / 展开悬浮按钮。收起态隐藏一半（22pt 在屏内），透明度 20%，3 秒后自动隐藏。
    private func setMenuExpanded(_ expanded: Bool, animated: Bool) {
        guard let button = menuButton, let constraint = menuTrailingConstraint else { return }
        menuButtonExpanded = expanded
        let constant = expanded
            ? Self.menuExpandedConstant
            : Self.menuCollapsedConstant
        constraint.constant = constant
        // 用户要求：收起态半屏隐藏一半，透明度 20%；展开态清晰可见 0.90
        let targetAlpha: CGFloat = expanded ? 0.90 : 0.20

        let apply = {
            button.alpha = targetAlpha
            self.view.layoutIfNeeded()
        }

        // 保持单体按钮与动画图像 100% 绝对同轴对齐，不再使用单独偏移引入错位
        button.imageEdgeInsets = .zero

        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.5, options: [.curveEaseOut], animations: apply)
        } else {
            apply()
        }

        menuAutoHideTimer?.invalidate()
        menuAutoHideTimer = nil
        if expanded {
            // 用户要求：展开后 3 秒自动隐藏一半
            menuAutoHideTimer = Timer.scheduledTimer(
                withTimeInterval: Self.menuAutoHideDelay, repeats: false) { [weak self] _ in
                self?.setMenuExpanded(false, animated: true)
            }
        }
    }

    /// 在按钮上左右拖动：跟手移动，松手后按位置决定展开或收起。
    ///
    /// 注意方向：按钮贴右缘，**向左滑（dx < 0）才是把它拉出来**，向右滑是推回屏外。
    /// 🔴 R60（老总 2026-11-01「任意高度短滑不行」第二真因）：鲸鱼展开时从**鲸鱼本体**起滑
    ///   的手势走的是本 pan（不是右缘 edgePan）——旧实现只有横向，纵向不跟 → 从鲸鱼上
    ///   起滑换高度永远不生效。补：本 pan 全程垂直跟手（updateWhaleY），横向仍吸附右缘。
    @objc private func menuPanned(_ gesture: UIPanGestureRecognizer) {
        guard let constraint = menuTrailingConstraint else { return }
        let base = menuButtonExpanded
            ? Self.menuExpandedConstant
            : Self.menuCollapsedConstant
        // 约束值的合法区间：[展开值(小), 收起值(大)]。
        let lower = Self.menuExpandedConstant
        let upper = Self.menuCollapsedConstant
        switch gesture.state {
        case .began:
            menuAutoHideTimer?.invalidate()
            menuAutoHideTimer = nil
        case .changed:
            let dx = gesture.translation(in: view).x
            constraint.constant = min(max(base + dx, lower), upper)
            // 🔴 R60：纵向跟手指（从鲸鱼上起滑也能换高度）
            updateWhaleY(gesture.location(in: view).y)
            view.layoutIfNeeded()
        case .ended, .cancelled, .failed:
            let dx = gesture.translation(in: view).x
            let velocity = gesture.velocity(in: view).x
            // 左滑过半、或左滑速度够快 → 展开；否则收起。
            let threshold = Self.menuButtonSide / 2
            let expand = (dx < -threshold) || (velocity < -400)
            setMenuExpanded(expand, animated: true)
        default:
            break
        }
    }

    /// 🔴 R75：右缘条带竖滑唤鲸。只有 shouldBegin 放行（条带内起手 + 竖向主导）才会进来：
    ///   began 即展开并跟手指高度，changed 全程跟手；松手保持展开（3 秒后照旧自动收起）。
    @objc private func rightStripPanned(_ gesture: UIPanGestureRecognizer) {
        guard let button = menuButton, let constraint = menuTrailingConstraint else { return }
        switch gesture.state {
        case .began:
            menuAutoHideTimer?.invalidate()
            menuAutoHideTimer = nil
            constraint.constant = Self.menuExpandedConstant
            button.alpha = 0.90
            updateWhaleY(gesture.location(in: view).y)
            view.layoutIfNeeded()
        case .changed:
            updateWhaleY(gesture.location(in: view).y)
            view.layoutIfNeeded()
        case .ended, .cancelled:
            setMenuExpanded(true, animated: true)
        default:
            break
        }
    }

    // MARK: - 扫码连接（v1.0.71）

    /// 打开扫码界面：扫到地址二维码后自动填地址并连接，省掉手动输入。
    private func presentQRScanner() {
        let scanner = QRAddressScannerViewController()
        scanner.onResult = { [weak self] address in
            guard let self else { return }
            // 局域网/本机地址：扫到即连（零点击）；公网地址再确认一次，防止误扫到微信等二维码跳到外站
            if QRAddressParser.isTrustedLocalAddress(address) || self.isCurrentServiceAddress(address) {
                self.hideError()
                self.loadURLString(address)
            } else {
                self.confirmConnect(to: address)
            }
        }
        scanner.modalPresentationStyle = .fullScreen
        present(scanner, animated: true)
    }

    /// 扫到的地址与当前 DSH 服务同主机（换端口/换路径也算同一台机器）时视为可信。
    private func isCurrentServiceAddress(_ address: String) -> Bool {
        guard let scannedHost = URL(string: address)?.host?.lowercased() else { return false }
        let known = [dshServiceHost,
                     URL(string: defaultURL)?.host,
                     URL(string: UserDefaults.standard.string(forKey: Keys.lastURL) ?? "")?.host]
            .compactMap { $0?.lowercased() }
            .filter { !$0.isEmpty }
        return known.contains(scannedHost)
    }

    /// 公网地址扫到后的二次确认（防误扫）
    private func confirmConnect(to address: String) {
        let alert = UIAlertController(
            title: "识别到连接地址",
            message: "\(address)\n\n这不是局域网地址，确认连接吗？",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "连接", style: .default) { [weak self] _ in
            self?.hideError()
            self?.loadURLString(address)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 错误浮层上的扫码入口：先收起浮层再扫码，扫到即连。
    @objc private func scanFromErrorOverlay() {
        presentQRScanner()
    }

    /// 展示当前连接地址的二维码，方便用另一台手机扫码自动填地址。
    private func showCurrentAddressQRCode() {
        let address = webView.url?.absoluteString
            ?? UserDefaults.standard.string(forKey: Keys.lastURL)
            ?? defaultURL
        present(QRCodeDisplayViewController(address: address), animated: true)
    }

    /// 屏幕底部轻量浮层 Toast 提示，不阻断用户操作
    private func showToast(message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let container = UIView()
            container.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
            container.layer.cornerRadius = 18
            container.layer.masksToBounds = true
            container.translatesAutoresizingMaskIntoConstraints = false

            let label = UILabel()
            label.text = message
            label.font = .systemFont(ofSize: 13.5, weight: .medium)
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false

            container.addSubview(label)
            self.view.addSubview(container)

            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

                container.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
                container.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -85),
                container.leadingAnchor.constraint(greaterThanOrEqualTo: self.view.leadingAnchor, constant: 28),
                container.trailingAnchor.constraint(lessThanOrEqualTo: self.view.trailingAnchor, constant: -28)
            ])

            container.alpha = 0
            container.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 1.0, options: [], animations: {
                container.alpha = 1
                container.transform = .identity
            }) { _ in
                UIView.animate(withDuration: 0.3, delay: 1.8, options: .curveEaseOut, animations: {
                    container.alpha = 0
                    container.transform = CGAffineTransform(translationX: 0, y: 10)
                }) { _ in
                    container.removeFromSuperview()
                }
            }
        }
    }

    /// 错误浮层上的「换一个地址」：不经过悬浮按钮的展开态，直接弹菜单。
    @objc private func openMenuDirectly() {
        presentMenuSheet()
    }

    /// 点一下：无论当前是展开还是收起，直接弹出菜单（避免用户误以为无响应）。
    /// 长按悬浮球：直接弹出当前页快捷管理（长按才有选择）
    @objc private func menuLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()

        let currentURL = webView.url?.absoluteString ?? ""
        guard let cur = URL(string: currentURL), (cur.scheme == "http" || cur.scheme == "https") else {
            presentMenuSheet()
            return
        }

        let isDefaultDSH = (cur.port == 3083 || cur.port == 3081 || cur.port == 3082) && (cur.host == "192.168.1.100" || cur.host == "127.0.0.1" || cur.host == "localhost")
        if isDefaultDSH {
            showToast(message: "当前是 DSH 本地主控，无需重复添加快捷方式")
            return
        }

        let services = ServiceStore.load()
        let isAlreadySaved = services.contains {
            let u = $0.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let c = currentURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return u == c || (URL(string: $0.url)?.host == cur.host && cur.host != nil)
        }

        let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = (pageTitle?.isEmpty == false && (pageTitle?.count ?? 0) < 18) ? pageTitle! : (cur.host ?? "网页")
        if name.contains("DeepSeek") { name = "DeepSeek网页版" }
        else if name.contains("豆包") { name = "豆包网页版" }
        else if name.contains("Kimi") { name = "Kimi网页版" }
        else if name.contains("通义") { name = "通义千问网页版" }
        else if name.contains("文心") { name = "文心一言网页版" }
        else if name.contains("元宝") { name = "腾讯元宝网页版" }
        else if name.contains("ChatGPT") { name = "ChatGPT网页版" }
        else if name.contains("Claude") { name = "Claude网页版" }

        let sheet = UIAlertController(title: "网页快捷方式设置", message: "当前网页：\(name)\n\(currentURL)", preferredStyle: .actionSheet)

        if !isAlreadySaved {
            sheet.addAction(UIAlertAction(title: "⭐ 将当前页面添加为快捷打开", style: .default) { [weak self] _ in
                ServiceStore.add(ServiceItem(name: name, url: currentURL, note: "网页快捷方式", resolverURL: nil))
                self?.showToast(message: "已添加「\(name)」到快捷服务！\n在「切换服务」首屏即可直接打开。")
            })
        } else {
            sheet.addAction(UIAlertAction(title: "🗑 从快捷服务中移除当前页面", style: .destructive) { [weak self] _ in
                var all = ServiceStore.load()
                all.removeAll {
                    let u = $0.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let c = currentURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return u == c || (URL(string: $0.url)?.host == cur.host && cur.host != nil)
                }
                ServiceStore.save(all)
                self?.showToast(message: "已从快捷服务中移除「\(name)」")
            })
        }

        sheet.addAction(UIAlertAction(title: "📡 全部服务与快捷方式管理…", style: .default) { [weak self] _ in
            self?.openServiceList()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = menuButton
        present(sheet, animated: true)
    }

    @objc private func menuTapped() {
        // fisharchive.cc 果冻 Q 弹物理动效 (Jelly Spring Animation)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseIn], animations: {
            self.menuButton?.transform = CGAffineTransform(scaleX: 1.25, y: 0.78)
        }) { _ in
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.35, initialSpringVelocity: 1.5, options: [], animations: {
                self.menuButton?.transform = .identity
            })
        }
        if !menuButtonExpanded {
            setMenuExpanded(true, animated: false)
        }
        presentMenuSheet()
    }

    private func presentMenuSheet() {
        let sheet = UIAlertController(title: "DSH", message: nil, preferredStyle: .actionSheet)

        // 🌟 动态快捷添加：如果当前浏览的是网页，且未被加入快捷服务，直接置顶推荐添加！
        let currentURL = webView.url?.absoluteString ?? ""
        if let cur = URL(string: currentURL), (cur.scheme == "http" || cur.scheme == "https") {
            let services = ServiceStore.load()
            let isAlreadySaved = services.contains {
                let u = $0.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let c = currentURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return u == c || (URL(string: $0.url)?.host == cur.host && cur.host != nil)
            }
            let isDefaultDSH = (cur.port == 3083 || cur.port == 3081 || cur.port == 3082) && (cur.host == "192.168.1.100" || cur.host == "127.0.0.1" || cur.host == "localhost")
            if !isAlreadySaved && !isDefaultDSH {
                let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                var name = (pageTitle?.isEmpty == false && (pageTitle?.count ?? 0) < 18) ? pageTitle! : (cur.host ?? "网页")
                if name.contains("DeepSeek") { name = "DeepSeek网页版" }
                else if name.contains("豆包") { name = "豆包网页版" }
                else if name.contains("Kimi") { name = "Kimi网页版" }
                else if name.contains("通义") { name = "通义千问网页版" }
                else if name.contains("文心") { name = "文心一言网页版" }
                else if name.contains("元宝") { name = "腾讯元宝网页版" }
                else if name.contains("ChatGPT") { name = "ChatGPT网页版" }
                else if name.contains("Claude") { name = "Claude网页版" }
                
                sheet.addAction(UIAlertAction(title: "⭐ 将当前页面「\(name)」添加为快捷打开", style: .default) { [weak self] _ in
                    ServiceStore.add(ServiceItem(name: name, url: currentURL, note: "网页快捷方式", resolverURL: nil))
                    self?.showToast(message: "已添加「\(name)」到快捷服务！\n随时可在「切换服务」首屏直接打开。")
                })
            }
        }

        // 1. 原生 OCR 离线文本识别（拍照或相册提取文本回填输入框）
        sheet.addAction(UIAlertAction(title: "📸 拍照识字 / 提取文本 (Vision 离线 OCR)", style: .default) { [weak self] _ in
            self?.presentNativeOCRActionSheet()
        })

        // 2. 切换服务与连接通道（二级菜单）
        sheet.addAction(UIAlertAction(title: "📡 切换服务与连接通道 ›", style: .default) { [weak self] _ in
            self?.presentConnectionsSubmenu()
        })

        // 2. 立即刷新当前页面
        sheet.addAction(UIAlertAction(title: "⚡ 立即刷新当前页面", style: .default) { [weak self] _ in
            self?.webView.reloadFromOrigin()
        })

        // 3. 免费网页版（二级菜单）
        sheet.addAction(UIAlertAction(title: "🌐 免费网页版（主流AI模型）›", style: .default) { [weak self] _ in
            self?.presentFreeWebActionSheet()
        })

        // 4. 邮件反馈与建议（发送到开发者邮箱）
        sheet.addAction(UIAlertAction(title: "✉️ 邮件反馈与建议 (发送到开发者邮箱)…", style: .default) { [weak self] _ in
            self?.presentFeedbackSheet()
        })

        // 5. 维护与工具（二级菜单）
        sheet.addAction(UIAlertAction(title: "⚙️ 维护与工具 (缓存清理/检查更新/教程) ›", style: .default) { [weak self] _ in
            self?.presentToolsSubmenu()
        })

        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = menuButton
        present(sheet, animated: true)
    }

    /// 二级子菜单：切换服务与连接通道
    private func presentConnectionsSubmenu() {
        let sheet = UIAlertController(title: "选择服务与连接方式", message: nil, preferredStyle: .actionSheet)

        let services = ServiceStore.load()
        let activeURL = UserDefaults.standard.string(forKey: "DSHios.activeServiceURL") ?? ""
        let currentURL = webView.url?.absoluteString ?? UserDefaults.standard.string(forKey: Keys.lastURL) ?? ""
        let activeComps = URLComponents(string: activeURL)
        let currentComps = URLComponents(string: currentURL)

        for item in services.prefix(8) {
            let isSelected: Bool = {
                if !activeURL.isEmpty {
                    if item.url == activeURL { return true }
                    if let itemComps = URLComponents(string: item.url), let activeComps {
                        if itemComps.host == activeComps.host && itemComps.port == activeComps.port && itemComps.path == activeComps.path {
                            return true
                        }
                    }
                }
                if !currentURL.isEmpty {
                    if item.url == currentURL { return true }
                    if let itemComps = URLComponents(string: item.url), let currentComps {
                        if itemComps.host == currentComps.host && itemComps.port == currentComps.port && itemComps.path == currentComps.path {
                            return true
                        }
                    }
                }
                return false
            }()

            let title = isSelected ? "🔴 \(item.name) (当前·点击刷新)" : item.name
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                UserDefaults.standard.set(item.url, forKey: "DSHios.activeServiceURL")
                if isSelected {
                    self.webView.reloadFromOrigin()
                    return
                }
                ServiceResolver.resolve(item) { url in
                    let isWeb = url.contains("doubao.com") || url.contains("deepseek.com") || url.contains("kimi.moonshot.cn") || url.contains("tongyi.aliyun.com") || url.contains("yiyan.baidu.com") || url.contains("yuanbao.tencent.com") || url.contains("chatglm.cn") || url.contains("xinghuo.xfyun.cn") || url.contains("chatgpt.com") || url.contains("claude.ai") || url.contains("grok.com") || url.contains("gemini.google.com") || (item.note?.contains("网页") == true)
                    self.loadURLString(url, markAsDSHService: !isWeb)
                }
            }
            if isSelected {
                if action.responds(to: NSSelectorFromString("titleTextColor")) {
                    action.setValue(UIColor.systemRed, forKey: "titleTextColor")
                }
            }
            sheet.addAction(action)
        }

        sheet.addAction(UIAlertAction(title: "📷 扫码连接（扫二维码自动填地址）", style: .default) { [weak self] _ in
            self?.presentQRScanner()
        })
        sheet.addAction(UIAlertAction(title: "🔳 当前地址二维码（给别人扫）", style: .default) { [weak self] _ in
            self?.showCurrentAddressQRCode()
        })
        sheet.addAction(UIAlertAction(title: "手动输入地址…", style: .default) { [weak self] _ in
            self?.promptForURL()
        })
        sheet.addAction(UIAlertAction(title: "全部服务管理…", style: .default) { [weak self] _ in
            self?.openServiceList()
        })
        sheet.addAction(UIAlertAction(title: "‹ 返回主菜单", style: .cancel) { [weak self] _ in
            self?.presentMenuSheet()
        })
        sheet.popoverPresentationController?.sourceView = menuButton
        present(sheet, animated: true)
    }

    /// 二级子菜单：维护、教程与工具
    private func presentToolsSubmenu() {
        let sheet = UIAlertController(title: "系统维护与实用工具", message: nil, preferredStyle: .actionSheet)

        // 快捷服务与节点管理入口（可在列表中添加/排序/编辑快捷方式）
        sheet.addAction(UIAlertAction(title: "📡 全部服务与快捷方式管理…", style: .default) { [weak self] _ in
            self?.openServiceList()
        })

        sheet.addAction(UIAlertAction(title: "⚡ 立即回源刷新当前页面", style: .default) { [weak self] _ in
            self?.webView.reloadFromOrigin()
        })
        sheet.addAction(UIAlertAction(title: "🧹 清除网页缓存并重载", style: .default) { [weak self] _ in
            self?.clearWebCacheAndReload()
        })
        let currentAppVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.88"
        sheet.addAction(UIAlertAction(title: "🚀 检查更新 (当前 v\(currentAppVer))…", style: .default) { [weak self] _ in
            self?.checkForAppUpdates(manual: true)
        })
        sheet.addAction(UIAlertAction(title: "📖 连接说明与教程…", style: .default) { [weak self] _ in
            self?.openConnectionGuide()
        })
        sheet.addAction(UIAlertAction(title: "ℹ️ 关于 DSHios", style: .default) { [weak self] _ in
            self?.showAbout()
        })
        sheet.addAction(UIAlertAction(title: "‹ 返回主菜单", style: .cancel) { [weak self] _ in
            self?.presentMenuSheet()
        })
        sheet.popoverPresentationController?.sourceView = menuButton
        present(sheet, animated: true)
    }

    /// v1.0.83：布局编辑层。给每个按钮描边、标名字，按住拖动，松手记住位置。
    /// 打开后注入到当前页面，刷新或换页时按开关重新注入。
    private func applyLayoutEditMode() {
        let on = UserDefaults.standard.bool(forKey: Keys.layoutEdit)
        let js = on ? Self.layoutEditOnJS : Self.layoutEditOffJS
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private static let layoutEditOffJS = "(function(){var e=document.getElementById('dsh-layout-edit');if(e)e.remove();document.querySelectorAll('[data-dsh-moved]').forEach(function(n){n.style.position='';n.style.left='';n.style.top='';n.style.zIndex='';n.removeAttribute('data-dsh-moved');});})();"

    private static let layoutEditOnJS = """
    (function () {
      if (document.getElementById('dsh-layout-edit')) return;
      var box = document.createElement('div');
      box.id = 'dsh-layout-edit';
      box.style.cssText = 'position:fixed;left:0;top:0;width:0;height:0;z-index:2147483000;';
      document.documentElement.appendChild(box);

      function labelOf(el) {
        var t = el.getAttribute('aria-label') || (el.innerText || '').trim();
        return t.replace(/\\s+/g, ' ').slice(0, 10) || el.tagName.toLowerCase();
      }
      function candidates() {
        var sel = 'header, [class*="titleRow"], [class*="composerSeat"], [class*="composerStack"], [class*="uWtHQG_input"], [class*="sidebarCol"], button, [role="button"], a, input, textarea';
        var list = Array.prototype.filter.call(document.querySelectorAll(sel), function (el) {
          if (el.closest('#dsh-layout-edit') || el.closest('#dsh-layout-bar')) return false;
          var r = el.getBoundingClientRect();
          return r.width > 8 && r.height > 8 && r.width < window.innerWidth + 4 && r.bottom > 0 && r.right > 0 && r.top < window.innerHeight && r.left < window.innerWidth;
        });
        // 大块在前、小按钮在后：后画的框在上层，按钮不会被整块挡住拖不动。
        list.sort(function (a, b) { return (b.getBoundingClientRect().width * b.getBoundingClientRect().height) - (a.getBoundingClientRect().width * a.getBoundingClientRect().height); });
        return list;
      }
      function paint() {
        box.innerHTML = '';
        var idx = 0;
        candidates().forEach(function (el) {
          idx += 1;
          var num = idx;
          var r = el.getBoundingClientRect();
          var f = document.createElement('div');
          f.style.cssText = 'position:fixed;border:1px dashed #ff2d55;border-radius:6px;pointer-events:auto;background:rgba(255,45,85,0.06);';
          f.style.left = r.left + 'px';
          f.style.top = r.top + 'px';
          f.style.width = r.width + 'px';
          f.style.height = r.height + 'px';
          var tag = document.createElement('span');
          tag.textContent = num + ' ' + labelOf(el);
          tag.style.cssText = 'position:absolute;left:0;top:-14px;font:10px sans-serif;color:#fff;background:#ff2d55;padding:0 3px;border-radius:3px;white-space:nowrap;';
          f.appendChild(tag);
          var sx = 0, sy = 0, sl = 0, st = 0, moved = false;
          f.addEventListener('touchstart', function (e) {
            var t = e.touches[0]; sx = t.clientX; sy = t.clientY;
            var er = el.getBoundingClientRect(); sl = er.left; st = er.top; moved = false;
          }, { passive: true });
          f.addEventListener('touchmove', function (e) {
            var t = e.touches[0];
            var dx = t.clientX - sx, dy = t.clientY - sy;
            if (Math.abs(dx) + Math.abs(dy) > 3) moved = true;
            if (!moved) return;
            e.preventDefault();
            el.style.setProperty('position', 'fixed', 'important');
            el.style.setProperty('left', Math.round(sl + dx) + 'px', 'important');
            el.style.setProperty('top', Math.round(st + dy) + 'px', 'important');
            el.style.setProperty('margin', '0', 'important');
            el.style.setProperty('z-index', '2147482000', 'important');
            el.setAttribute('data-dsh-moved', '1');
            f.style.left = Math.round(sl + dx) + 'px';
            f.style.top = Math.round(st + dy) + 'px';
          }, { passive: false });
          f.addEventListener('touchend', function (e) {
            if (moved) { e.preventDefault(); e.stopPropagation(); }
          }, true);
          box.appendChild(f);
        });
      }
      paint();

      var bar = document.createElement('div');
      bar.id = 'dsh-layout-bar';
      bar.style.cssText = 'position:fixed;left:8px;bottom:8px;z-index:2147483646;display:flex;gap:6px;';
      function btn(text, bg) {
        var b = document.createElement('button');
        b.textContent = text;
        b.style.cssText = 'font:13px sans-serif;color:#fff;border:none;border-radius:8px;padding:6px 10px;';
        b.style.background = bg;
        return b;
      }
      var copy = btn('复制位置', '#ff2d55');
      copy.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        var lines = ['按钮 左 上 宽 高'];
        candidates().forEach(function (el) {
          var r = el.getBoundingClientRect();
          lines.push(labelOf(el) + ' ' + Math.round(r.left) + ' ' + Math.round(r.top) + ' ' + Math.round(r.width) + ' ' + Math.round(r.height));
        });
        var text = lines.join('\\n');
        if (navigator.clipboard) navigator.clipboard.writeText(text).catch(function () {});
        copy.textContent = '已复制';
        setTimeout(function () { copy.textContent = '复制位置'; }, 1200);
      }, true);
      var refresh = btn('重标', '#444');
      refresh.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); paint(); }, true);
      bar.appendChild(copy); bar.appendChild(refresh);
      document.documentElement.appendChild(bar);
      box.__bar = bar;
    })();
    """

    /// 免费网页版（主流 AI 模型）专属界面：轻点直接进入打开链接，长按弹出快捷打开设置（老总交互定版）
    private func presentFreeWebActionSheet(category: String = "domestic") {
        let vc = FreeWebListViewController(
            initialCategory: category,
            onSelect: { [weak self] url in
                self?.loadURLString(url, markAsDSHService: false)
            },
            onAddShortcut: { [weak self] item in
                let cleanName = item.name.replacingOccurrences(of: #"^\d+\.\s*"#, with: "", options: .regularExpression)
                ServiceStore.add(ServiceItem(name: "\(cleanName)网页版", url: item.url, note: item.subtitle, resolverURL: nil))
                self?.showToast(message: "已添加「\(cleanName)网页版」到快捷打开！\n在「切换服务」中可随时直达。")
            },
            onRemoveShortcut: { [weak self] item in
                let cleanName = item.name.replacingOccurrences(of: #"^\d+\.\s*"#, with: "", options: .regularExpression)
                var all = ServiceStore.load()
                all.removeAll {
                    let u = $0.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let itm = item.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return u == itm || u.hasPrefix(itm) || itm.hasPrefix(u)
                }
                ServiceStore.save(all)
                self?.showToast(message: "已从快捷服务中移除「\(cleanName)」")
            })

        // 彻底根治「忽大忽小、位置不固定、还要上下滑动多下」：
        // 废除系统的 sheetPresentationController 动态拉伸（.medium/.large 会弹来弹去忽大忽小），
        // 直接由 FreeWebListViewController 自带的底部固定面板展示：位置固定、高度固定440pt、8大模型双列宫格零滑动一屏全收录！
        present(vc, animated: false)
    }

    @objc private func openConnectionGuide() {
        let guide = ConnectionGuideViewController(onOpenInputURL: { [weak self] in
            self?.promptForURL()
        })
        let nav = UINavigationController(rootViewController: guide)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    /// 清空 WKWebView 的磁盘/内存缓存后重新加载。
    /// 用途：服务端已修好但客户端仍在用缓存里的旧入口包时，一键恢复。
    private func clearWebCacheAndReload() {
        let target = webView.url?.absoluteString
            ?? UserDefaults.standard.string(forKey: Keys.lastURL)
            ?? defaultURL
        let dataStore = webView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                // 🔴 v1.0.130 顶栏根治：旧注释「重载不改变页面归属判定」是假的——
                //   写死 markAsDSHService:false 恰恰**改变**了归属判定（isCurrentServiceDSH → false），
                //   DSH 页随后被当外部网页整体下推 59pt（见 retryTapped 内注释）。
                //   清缓存重载的目标就是当前页，归属必须继承，绝不重置。
                self.loadURLString(target, markAsDSHService: self.isCurrentServiceDSH ?? true)
            }
        }
    }

    private func openServiceList() {
        let currentURL = webView.url?.absoluteString ?? UserDefaults.standard.string(forKey: Keys.lastURL) ?? defaultURL
        let settings = SettingsViewController(
            currentURL: currentURL,
            onSave: { _ in },
            onSelect: { [weak self] newURL in
                self?.loadURLString(newURL)
            })
        let nav = UINavigationController(rootViewController: settings)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private func promptForURL() {
        let alert = UIAlertController(title: "服务地址", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = "http://192.168.1.100:3083/"
            tf.text = UserDefaults.standard.string(forKey: Keys.lastURL) ?? self.defaultURL
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.keyboardType = .URL
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "加载", style: .default) { [weak self] _ in
            guard let text = alert.textFields?.first?.text, !text.isEmpty else { return }
            self?.loadURLString(text)
        })
        present(alert, animated: true)
    }

    /// 精确解析 iOS 物理硬件标识符（如 iPhone15,3 -> iPhone 14 Pro Max，iPhone11,8 -> iPhone XR）
    private static func getExactDeviceModel() -> String {
        #if targetEnvironment(simulator)
        let identifier = ProcessInfo().environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "Simulator"
        #else
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        #endif

        let modelMap: [String: String] = [
            // iPhone 系列
            "iPhone10,1": "iPhone 8", "iPhone10,4": "iPhone 8",
            "iPhone10,2": "iPhone 8 Plus", "iPhone10,5": "iPhone 8 Plus",
            "iPhone10,3": "iPhone X", "iPhone10,6": "iPhone X",
            "iPhone11,2": "iPhone XS",
            "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max",
            "iPhone11,8": "iPhone XR",
            "iPhone12,1": "iPhone 11",
            "iPhone12,3": "iPhone 11 Pro",
            "iPhone12,5": "iPhone 11 Pro Max",
            "iPhone12,8": "iPhone SE (2nd gen)",
            "iPhone13,1": "iPhone 12 mini",
            "iPhone13,2": "iPhone 12",
            "iPhone13,3": "iPhone 12 Pro",
            "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,4": "iPhone 13 mini",
            "iPhone14,5": "iPhone 13",
            "iPhone14,2": "iPhone 13 Pro",
            "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,6": "iPhone SE (3rd gen)",
            "iPhone14,7": "iPhone 14",
            "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15",
            "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16",
            "iPhone17,4": "iPhone 16 Plus",
            // iPad 系列
            "iPad11,1": "iPad mini (5th gen)", "iPad11,2": "iPad mini (5th gen)",
            "iPad14,1": "iPad mini (6th gen)", "iPad14,2": "iPad mini (6th gen)",
            "iPad11,3": "iPad Air (3rd gen)", "iPad11,4": "iPad Air (3rd gen)",
            "iPad13,1": "iPad Air (4th gen)", "iPad13,2": "iPad Air (4th gen)",
            "iPad13,16": "iPad Air (5th gen)", "iPad13,17": "iPad Air (5th gen)",
            "iPad14,8": "iPad Air 11-inch (M2)", "iPad14,9": "iPad Air 11-inch (M2)",
            "iPad14,10": "iPad Air 13-inch (M2)", "iPad14,11": "iPad Air 13-inch (M2)",
            "iPad8,1": "iPad Pro 11-inch (1st gen)", "iPad8,2": "iPad Pro 11-inch (1st gen)",
            "iPad8,3": "iPad Pro 11-inch (1st gen)", "iPad8,4": "iPad Pro 11-inch (1st gen)",
            "iPad8,9": "iPad Pro 11-inch (2nd gen)", "iPad8,10": "iPad Pro 11-inch (2nd gen)",
            "iPad13,4": "iPad Pro 11-inch (3rd gen)", "iPad13,5": "iPad Pro 11-inch (3rd gen)",
            "iPad13,6": "iPad Pro 11-inch (3rd gen)", "iPad13,7": "iPad Pro 11-inch (3rd gen)",
            "iPad14,3": "iPad Pro 11-inch (4th gen)", "iPad14,4": "iPad Pro 11-inch (4th gen)",
            "iPad16,3": "iPad Pro 11-inch (M4)", "iPad16,4": "iPad Pro 11-inch (M4)",
            "iPad8,5": "iPad Pro 12.9-inch (3rd gen)", "iPad8,6": "iPad Pro 12.9-inch (3rd gen)",
            "iPad8,7": "iPad Pro 12.9-inch (3rd gen)", "iPad8,8": "iPad Pro 12.9-inch (3rd gen)",
            "iPad8,11": "iPad Pro 12.9-inch (4th gen)", "iPad8,12": "iPad Pro 12.9-inch (4th gen)",
            "iPad13,8": "iPad Pro 12.9-inch (5th gen)", "iPad13,9": "iPad Pro 12.9-inch (5th gen)",
            "iPad13,10": "iPad Pro 12.9-inch (5th gen)", "iPad13,11": "iPad Pro 12.9-inch (5th gen)",
            "iPad14,5": "iPad Pro 12.9-inch (6th gen)", "iPad14,6": "iPad Pro 12.9-inch (6th gen)",
            "iPad16,5": "iPad Pro 13-inch (M4)", "iPad16,6": "iPad Pro 13-inch (M4)"
        ]

        if let exactName = modelMap[identifier] {
            return exactName
        }
        if identifier.starts(with: "iPhone") || identifier.starts(with: "iPad") {
            return identifier
        }
        let fallback = UIDevice.current.model
        return fallback.isEmpty ? "iOS 设备" : fallback
    }

    /// 原生设备运行环境信息检测（解决多系统版本诊断与 iOS 15 兼容排查）
    private static func getDeviceInfoSummary() -> String {
        let device = UIDevice.current
        let systemVersion = device.systemVersion
        let exactModel = getExactDeviceModel()
        let name = device.name
        
        var freeDiskGB = "未知"
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let freeSize = attrs[.systemFreeSize] as? Int64 {
            freeDiskGB = String(format: "%.1f GB", Double(freeSize) / 1024.0 / 1024.0 / 1024.0)
        }
        
        let screen = UIScreen.main
        let bounds = screen.bounds
        let scale = screen.scale
        let res = "\(Int(bounds.width * scale))×\(Int(bounds.height * scale)) (@\(Int(scale))x)"
        
        // 严格只显示精确硬件型号，彻底删除任何括号后缀（如 (iPhone) / (iPad)）
        return "设备: \(exactModel)\n系统: iOS \(systemVersion)\n屏幕: \(res)\n可用存储: \(freeDiskGB)"
    }

    /// 反馈与建议页面入口（严禁收集或传递用户私密访问地址与密码凭据）
    private func presentFeedbackSheet() {
        let feedbackVC = FeedbackViewController()
        let nav = UINavigationController(rootViewController: feedbackVC)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    /// 仓库默认分支已切到 personal（DSHios 源码分支），根地址即可直达本项目；
    /// 发布包在 Releases。GitHub 在中国大陆经常直连不通，所以同时提供国内镜像入口。
    /// 关于页的铁律：地址只能由按钮承载 —— UIAlertController.message 里的裸 URL 点不动，
    /// 看着像链接却是死的，一律禁止。
    private static let projectRepoURL = "https://github.com/liushQAQ/IOS/tree/personal"
    private static let projectReleasesURL = "https://github.com/liushQAQ/IOS/releases/latest"
    private static let projectReleasesMirrorURL = "https://gh-proxy.com/https://github.com/liushQAQ/IOS/releases/latest"

    /// 关于（v2.1.18 起改为独立页面）：
    /// 老总令「关于说明改这个地址，高亮可以打开直接跳转 Safari」——
    /// 地址在正文里高亮（.link 属性），点击由系统直接跳 Safari，不再用弹窗承载。
    /// 地址常量仍是本文件的 projectReleasesURL / projectReleasesMirrorURL / projectRepoURL，
    /// 严禁在任何页面硬编码裸 URL（[关于·R65] 机械拦截地址回退与假链接回潮）。
    /// 更新说明同步（R107 / v2.2.33）：版本号与文案在 VERSION、AppDelegate.Version、
    /// SettingsViewController.logContent、latest.json 四处同版；关于页正文只保留可点击的
    /// 发布页/镜像/源码入口，具体更新说明由检查更新的弹窗读 latest.json 展示（不再重复堆长文案）。
    private func showAbout() {
        let about = AboutViewController(releasesURLString: Self.projectReleasesURL,
                                       mirrorURLString: Self.projectReleasesMirrorURL,
                                       repoURLString: Self.projectRepoURL)
        about.onCheckUpdate = { [weak self] in
            self?.checkForAppUpdates(manual: true)
        }
        about.onOpenGuide = { [weak self] in
            self?.openConnectionGuide()
        }
        let nav = UINavigationController(rootViewController: about)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private static func openExternalURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Loading

    private func loadInitialURL() {
        // 跨版本防覆盖铁律：优先读取本地持久化沙盒中用户已配置/正在使用的地址，绝不覆盖冲掉用户已有 URL！
        let saved = DSHPersistenceCenter.loadLastURL() ?? UserDefaults.standard.string(forKey: Keys.lastURL)
        if let urlString = saved, !urlString.isEmpty {
            loadURLString(urlString)
        } else {
            // 首次启动无任何历史地址：不再自动加载写死的内网示例 IP，
            // 等视图挂上窗口后直接弹出地址输入让用户填写（promptForURL 会用示例 IP 作预填）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.promptForURL()
            }
        }
    }

    @objc private func retryTapped() {
        // 白屏或加载失败后重试：直接清空本地 WebKit 资源缓存并重新加载，杜绝手机端死锁未修复的旧 JS 缓存
        clearWebCacheAndReload()
    }

    /// R40：进入后台的时刻。回前台时据此判断是否需要长后台冷恢复（>90s reload 兜底）
    private var backgroundedAtForResync: Date?

    // MARK: - 补丁版本自愈（v2.2.1 / R70）

    /// App 期望的网关注入补丁最低版本（对应 mobilefix.js 末尾的 window.__zcrcRev = 'vNN'）。
    /// 页面里的版本比它旧（或根本没有）说明用户看的是后台挂了很久的旧页面 ——
    /// 补丁改了也永远不会生效，这正是「明明改了还是毫无动画」的真因。
    private static let expectedPatchRev = 42
    private var didCheckPatchRev = false
    private var lastPatchReloadAt = Date.distantPast

    private func refreshStalePatchPageIfNeeded() {
        guard !didCheckPatchRev else { return }
        guard webView.url != nil, hasLoadedOnce else { return }
        didCheckPatchRev = true
        let js = """
        (function(){try{
          var p=(location.pathname||'');
          if(p.indexOf('/rc')<0&&p.indexOf('/remote/v4')<0&&!window.__zcrcMotion) return 'skip';
          return 'rev:'+(window.__zcrcRev||'');
        }catch(e){return 'skip'}})()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let s = result as? String, s.hasPrefix("rev:") else { return }
            let raw = String(s.dropFirst(4))
            let n = Int(raw.replacingOccurrences(of: "v", with: "")) ?? 0
            guard n < Self.expectedPatchRev else { return }
            guard Date().timeIntervalSince(self.lastPatchReloadAt) > 120 else { return }
            self.lastPatchReloadAt = Date()
            NSLog("[zcrc] stale patch page rev=%@ < v%d → reload", raw, Self.expectedPatchRev)
            self.webView.reload()
        }
    }

    @objc private func appDidEnterBackground() {
        if isDictating {
            stopVoiceDictation()
        }
        backgroundedAtForResync = Date()
        
        // 切后台向系统申请一次短时延时保活（系统实际只授予约 30 秒，到点由上面的过期回调收回；
        // WebSocket 后台仍会断，回前台走现有重连与 R40 长后台冷恢复）。
        if backgroundTaskId == .invalid {
            backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "DSH-Execution-KeepAlive") { [weak self] in
                guard let self = self else { return }
                if self.backgroundTaskId != .invalid {
                    UIApplication.shared.endBackgroundTask(self.backgroundTaskId)
                    self.backgroundTaskId = .invalid
                }
            }
        }
    }

    /// - Parameter markAsDSHService: 加载的是 DSH 服务地址时为 true（记录其 host 用于页面归属判定）；
    ///   打开外嵌免费网页对话等第三方站点时必须传 false，避免把第三方 host 误认成 DSH。
    private func loadURLString(_ raw: String, markAsDSHService: Bool = true) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var finalString = trimmed
        if !finalString.lowercased().hasPrefix("http://"),
           !finalString.lowercased().hasPrefix("https://") {
            finalString = "http://" + finalString
        }
        guard let url = URL(string: finalString) else {
            showError(detail: "地址无效：\(finalString)")
            return
        }
        isCurrentServiceDSH = markAsDSHService
        if markAsDSHService {
            dshServiceHost = url.host
            persistKnownDSHPair(url) // 🔴 R109：主控地址入 knownDSHPairs，外部页绝不入列
            UserDefaults.standard.set(trimmed, forKey: "DSHios.mainDSHURL")
        }

        // v2.1.20 线路兜底链：手动选服务/输地址 → 从主线路起步（index=0）；
        // 兜底切换走 loadForFailover，不进这里，链状态不被重置。
        // loadInitialURL 带入的「上次生效地址」若本身是备用线路，起点会对齐到它，
        // 免去每次启动先撞 3 次已知坏线路。
        failoverRetryWork?.cancel()
        failoverRetryWork = nil
        failoverMarkDSH = markAsDSHService
        failoverChain = buildFailoverChain(for: finalString)
        let canon = canonicalURLString(finalString)
        failoverIndex = failoverChain.firstIndex(where: { $0.lowercased() == canon.lowercased() }) ?? 0
        failoverFails = 0

        // 双轨固化存储，跨版本覆盖安装升级永不丢失当前使用的 URL
        UserDefaults.standard.set(trimmed, forKey: Keys.lastURL)
        UserDefaults.standard.set(trimmed, forKey: "DSHios.activeServiceURL")
        DSHPersistenceCenter.saveLastURL(trimmed)
        hideError()
        stopWhiteScreenDiagnostics()
        stopEarlyRevealProbe()
        revealFallbackWork?.cancel()
        revealFallbackWork = nil
        webErrors = []
        terminateCount = 0
        hasLoadedOnce = false
        isTokenRetryInFlight = false
        if !trimmed.contains("dsh-pocket-retry=1") { isPocketRetryInFlight = false }

        // 1.0.70 黄金逻辑：新地址开始加载先隐藏旧内容，由系统原生处理请求与超时
        UIView.animate(withDuration: 0.12) {
            self.webView.alpha = 0
        }
        webView.load(URLRequest(url: url))
        // 注意：这里**不能**武装探测。webView.load 之后旧文档仍留在内存里（直到新响应提交），
        // 此刻探测 #root 会立刻命中旧页面导致提前显形，等于改动了 URL 切换的观感。
        // 正确时机是 didCommit（新文档已提交）——见 webView(_:didCommit:)。
    }

    // MARK: - v2.1.20 线路兜底引擎

    /// 地址规范化：补 scheme、去多余尾斜杠（路径大小写不动），比较时再统一小写。
    private func canonicalURLString(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.lowercased().hasPrefix("http://"), !t.lowercased().hasPrefix("https://") {
            t = "http://" + t
        }
        while t.count > 8 && t.hasSuffix("/") { t = String(t.dropLast()) }
        return t
    }

    /// 组装线路链：[主线路, 备1..备N]。按地址匹配服务条目取其 fallbacks；
    /// 匹配不上（如手输的临时地址）就只有主线路一条，行为与旧版完全一致。
    private func buildFailoverChain(for urlString: String) -> [String] {
        let main = canonicalURLString(urlString)
        var chain = [main]
        let norm: (String) -> String = { [weak self] s in self?.canonicalURLString(s) ?? s }
        let item = ServiceStore.load().first { it in
            let iu = norm(it.url)
            return iu.lowercased() == main.lowercased() || Self.sameEndpoint(iu, main)
        }
        for fb in (item?.fallbacks ?? []) {
            let f = norm(fb.url)
            if !chain.contains(where: { $0.lowercased() == f.lowercased() }) {
                chain.append(f)
            }
        }   // v2.1.21 备用线路不限条数（去重后全量入链）；v2.1.22 每条带名称、按库顺序入链
        return chain
    }

    /// host+port+path 归一比较（容错「http://ip:3090/rc」与「ip:3090/rc」这类输入差异）。
    private static func sameEndpoint(_ a: String, _ b: String) -> Bool {
        guard let ua = URLComponents(string: a), let ub = URLComponents(string: b),
              let ha = ua.host, let hb = ub.host else { return false }
        return ha.lowercased() == hb.lowercased() && ua.port == ub.port && ua.path == ub.path
    }

    /// 兜底/重试专用加载：与 loadURLString 相同的状态清理，但**不碰**链状态
    /// （chain/index/fails 由 handleLoadFailure 统一管理，这里重置会把切换进度抹掉）。
    private func loadForFailover(_ raw: String) {
        var final = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !final.lowercased().hasPrefix("http://"), !final.lowercased().hasPrefix("https://") {
            final = "http://" + final
        }
        guard let url = URL(string: final) else { return }
        isCurrentServiceDSH = failoverMarkDSH
        if failoverMarkDSH {
            dshServiceHost = url.host
            persistKnownDSHPair(url) // 🔴 R109：兜底线路是主控时同样入列
            UserDefaults.standard.set(final, forKey: "DSHios.mainDSHURL")
        }
        UserDefaults.standard.set(final, forKey: Keys.lastURL)
        UserDefaults.standard.set(final, forKey: "DSHios.activeServiceURL")
        DSHPersistenceCenter.saveLastURL(final)
        hideError()
        stopWhiteScreenDiagnostics()
        stopEarlyRevealProbe()
        revealFallbackWork?.cancel()
        revealFallbackWork = nil
        webErrors = []
        terminateCount = 0
        hasLoadedOnce = false
        isTokenRetryInFlight = false
        isPocketRetryInFlight = false
        UIView.animate(withDuration: 0.12) { self.webView.alpha = 0 }
        activityIndicator.startAnimating()
        webView.load(URLRequest(url: url))
    }

    /// 加载失败统一入口（didFail / didFailProvisionalNavigation / 连接超时）。
    /// 规范：同一线路累计 3 次失败 → 切下一条；链尽 → 停在错误浮层，下次手动重试从主线路开始。
    /// 没配备用线路的服务（链长 1）维持旧版行为：失败直接弹错误浮层。
    private func handleLoadFailure(_ detail: String, transientError: Error? = nil) {
        // R99（v2.2.27）：-1005（NSURLErrorNetworkConnectionLost）= 瞬时闪断（Wi-Fi/VPN 冷启动收尾期常见，
        // Safari 同样自动重试），页面明明能进却先盖错误浮层 = 3090/rc 首载「中断一次再进才正常」的根因。
        // 静默自动重试至多 2 次（隔 1.2s；didCommit 网络腿成功即复位额度），用尽才走下方原流程。
        if (transientError as NSError?)?.code == NSURLErrorNetworkConnectionLost, connLostAutoRetriesLeft > 0 {
            connLostAutoRetriesLeft -= 1
            showToast("网络闪断，正在自动重连…")
            let target = failoverChain.indices.contains(failoverIndex)
                ? failoverChain[failoverIndex]
                : (UserDefaults.standard.string(forKey: Keys.lastURL) ?? "")
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.loadForFailover(target)
            }
            failoverRetryWork?.cancel()
            failoverRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
            return
        }
        guard failoverChain.count > 1 else {
            showError(detail: detail)
            return
        }
        failoverRetryWork?.cancel()
        failoverRetryWork = nil
        failoverFails += 1
        if failoverFails < failoverMaxFails {
            // 第 2/3 次尝试：同一线路，隔 1 秒再发（避免连环轰炸）
            let target = failoverChain[failoverIndex]
            showToast("线路\(failoverIndex + 1)连接失败（\(failoverFails)/3），正在重试…")
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.loadForFailover(target)
            }
            failoverRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
            return
        }
        failoverFails = 0
        let next = failoverIndex + 1
        if next < failoverChain.count {
            failoverIndex = next
            showToast("线路\(failoverIndex)不可用，自动切换到线路\(next + 1)…")
            loadForFailover(failoverChain[next])
        } else {
            // 全链耗尽：给出终态说明，回退起点让手动重试从主线路开始
            failoverIndex = 0
            showError(detail: "全部 \(failoverChain.count) 条线路均连接失败（每条尝试 \(failoverMaxFails) 次）。\n\(detail)")
        }
    }

    /// 顶部轻提示条：2.8s 自动消失，不挡操作。
    private func showToast(_ text: String) {
        failoverToast?.removeFromSuperview()
        let bar = UILabel()
        bar.text = text
        bar.font = .preferredFont(forTextStyle: .footnote)
        bar.textColor = .white
        bar.backgroundColor = UIColor(white: 0, alpha: 0.75)
        bar.textAlignment = .center
        bar.numberOfLines = 0
        bar.layer.cornerRadius = 10
        bar.clipsToBounds = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
        ])
        failoverToast = bar
        bar.alpha = 0
        UIView.animate(withDuration: 0.2) { bar.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak bar] in
            UIView.animate(withDuration: 0.25, animations: { bar?.alpha = 0 }) { _ in
                bar?.removeFromSuperview()
            }
        }
    }

    // MARK: - 联网即加载 (1.0.70 零干扰黄金逻辑)

    @objc private func appDidBecomeActive() {
        // 2.0 原生增强：回到前台立即释放后台延时任务
        if backgroundTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskId)
            backgroundTaskId = .invalid
        }
        if let btn = menuButton {
            view.bringSubviewToFront(btn)
            btn.isUserInteractionEnabled = true
        }
        setMenuExpanded(false, animated: false)

        if !errorOverlay.isHidden || webView.url == nil || !hasLoadedOnce {
            retryTapped()
        }

        // 🔴 R40（v1.0.137，多终端同步丢失根治）：前台重同步。DSH 前端订阅走 /api/remote.mux
        // WebSocket，唯一的外部重连开关是 window "online" 事件；WKWebView 后台挂起 JS 后
        // 退避 timer 全停，回前台不踢一脚就永远停在旧订阅上（电脑转圈、手机不动的根因）。
        // 合成 online 完全复用官方恢复路径；短隐藏（<5s）页面自己会跳过。
        webView.evaluateJavaScript(
            "window.__dshForegroundResync ? window.__dshForegroundResync() : ''",
            completionHandler: nil)
        // 长后台（>90s）：连接早已断透，online 之后直接冷恢复（官方语义：reload 从持久事件重建会话）
        if let leftAt = backgroundedAtForResync, Date().timeIntervalSince(leftAt) > 90 {
            webView.evaluateJavaScript(
                "window.__dshLongBgResync ? window.__dshLongBgResync() : ''",
                completionHandler: nil)
        }
        backgroundedAtForResync = nil

        // R70：老页面自愈 —— 网关补丁改过而页面还是旧的，检查更新式地强制重载一次。
        refreshStalePatchPageIfNeeded()
    }

    /// 网络可达性监听：网络从无到有时自动加载，无需手动点刷新。
    private func startNetworkWatch() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async {
                // 只在「失败态」或「尚未加载」时自动重连，已经正常加载的不打断
                if !self.errorOverlay.isHidden || self.webView.url == nil || !self.hasLoadedOnce {
                    self.retryTapped()
                }
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        self.pathMonitor = monitor
    }

    // MARK: - Error overlay

    /// webView 只在内容就绪后显形，加载中/失败时露出的是原生加载态或错误提示。
    private func revealWebView() {
        guard webView.alpha < 1 else { return }
        UIView.animate(withDuration: 0.18) {
            self.webView.alpha = 1
        }
    }

    private func showError(detail: String) {
        // v1.0.106：已经明确报错就不必再提前显形探测了。
        stopEarlyRevealProbe()
        revealFallbackWork?.cancel()
        revealFallbackWork = nil
        // 白屏 / 系统版本诊断路径已显式设过标题，这里不要覆盖；其余一律回到默认标题。
        let presetTitles: Set<String> = ["页面白屏", "系统版本过低"]
        if !presetTitles.contains(errorTitleLabel.text ?? "") {
            errorTitleLabel.text = "无法连接到 DSH"
        }
        errorDetailLabel.text = detail
        errorOverlay.isHidden = false
        errorOverlay.alpha = 0
        UIView.animate(withDuration: 0.2) {
            self.errorOverlay.alpha = 1
        }
    }

    private func hideError() {
        errorOverlay.isHidden = true
        // 回到默认标题，避免下一次连接类错误沿用「页面白屏」。
        errorTitleLabel.text = "无法连接到 DSH"
    }

    /// 把 WKWebView 的 NSError 翻译成用户可读的提示。
    private func readableMessage(for error: Error) -> String {
        let nsError = error as NSError
        let code = nsError.code
        let domain = nsError.domain
        switch (domain, code) {
        case (NSURLErrorDomain, NSURLErrorCannotFindHost):
            return "找不到主机：地址中的 IP/域名无法解析"
        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            return "无法连接：电脑端服务未启动或端口不对（当前地址需电脑端 DSH 在线）"
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
            return "网络连接中断"
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
            return "设备未联网或不在同一局域网"
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            return "连接超时：服务无响应"
        case (NSURLErrorDomain, -1200):
            return "TLS/证书错误（本地址为明文 HTTP，一般不会出现）"
        default:
            return "错误 [\(domain) \(code)]：\(nsError.localizedDescription)"
        }
    }

    /// 导航超时保护：服务端无响应时 WKWebView 默认要等很久，这里兜底提示。
    /// v1.0.106：只拦「服务器压根没响应」这一种情况。收到响应头 / 导航提交即取消（见
    /// decidePolicyFor navigationResponse 与 didCommit），不再把慢机上的客户端 JS 解析耗时误判成超时。
    /// 实测 DSH 已装插件 bundle 合计 11.5MB，慢机上解析执行要 20~40 秒，原 20 秒阈值必然误报。
    private func startNavigationTimeout() {
        navigationTimer?.invalidate()
        // v2.1.20：配了备用线路的服务用 5s 连接超时（5s×3 后自动切下一条）；
        // 单线路服务维持 30s 原节奏，行为零变化。
        let interval: TimeInterval = failoverChain.count > 1 ? 5 : 30
        navigationTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, self.errorOverlay.isHidden else { return }
            self.activityIndicator.stopAnimating()
            if self.failoverChain.count > 1 {
                self.handleLoadFailure("连接超时：\(Int(interval)) 秒内未收到任何响应")
            } else {
                self.showError(detail: "连接超时：\(Int(interval)) 秒内未收到任何响应，请确认电脑端 DSH 在线、地址与端口正确")
            }
        }
    }

    private func stopNavigationTimeout() {
        navigationTimer?.invalidate()
        navigationTimer = nil
    }
}

// MARK: - WKNavigationDelegate

// MARK: - 🔴 R75 右缘条带竖滑手势（方向放行判定）
extension ViewController: UIGestureRecognizerDelegate {
    /// 只对 rightStripPan 做放行判定（本文件其它手势均未设 delegate，不会走到这里）。
    /// 三闸：① 起手在右缘条带内（物理右缘往左 rightStripWidth）；② 不在鲸鱼本体上
    /// （那里归 menuPanned 管）；③ 竖向位移占优（横向让给 edgePan：短滑鲸鱼/长滑抽屉）。
    /// 不放行 = 手势不 begin，网页自身触摸（滚动/点击/滑动）完全不受影响。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === rightStripPan, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        guard menuButton != nil else { return false }
        let loc = gestureRecognizer.location(in: view)
        guard loc.x >= view.bounds.width - Self.rightStripWidth else { return false }
        if let button = menuButton, button.convert(button.bounds, to: view).contains(loc) { return false }
        let t = pan.translation(in: view)
        return abs(t.y) > abs(t.x) && abs(t.y) >= 10
    }
}

extension ViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // DSH Pocket（3083）在 Safari/WKWebView 的 http://纯IP 源上 cookie 存不进 cookie jar
        // （dsh-pocket issue #91）→ 握手永远完不成 → 503 错误页/白屏。
        // 绕过：手动截获响应的 Set-Cookie，直接塞进 WKHTTPCookieStore ——
        // store 层写入不受 ITP 限制，后续请求会正常携带。
        if let httpRes = navigationResponse.response as? HTTPURLResponse,
           let url = navigationResponse.response.url,
           let fields = httpRes.allHeaderFields as? [String: String] {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !cookies.isEmpty {
                let store = webView.configuration.websiteDataStore.httpCookieStore
                for c in cookies { store.setCookie(c, completionHandler: nil) }
            }
            // 识别 Pocket 握手过渡页（200 + x-dsh-pocket-handshake: transition）：
            // cookie 已手动入库，meta refresh 之前的下一次 GET / 就能带上，无需干预。
            // v1.0.106：服务器已经回了响应头 = 网络这一腿通了，"连接超时"的使命到此结束。
            // 若不在这里取消，慢机上「服务端 30ms 响应、客户端 JS 要跑 30 秒」会被误判成连接超时并弹假错误页。
            stopNavigationTimeout()
        }
        decisionHandler(.allow)
    }

    /// 导航 scheme 白名单：主框架与子框架一律只放行 http/https/about，
    /// 拦截 javascript:/file:/data: 等方案（createWebViewWith 的 target=_blank 走同一判定）。
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        if scheme == "http" || scheme == "https" || scheme == "about" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activityIndicator.startAnimating()
        startNavigationTimeout()
        // v1.0.120：新导航开始，撤销上一次的显形兜底任务，避免旧页面残留计时器提前显形新页面。
        revealFallbackWork?.cancel()
        revealFallbackWork = nil
        // v1.0.106：新导航开始——此刻 #root 仍属于上一个文档，先撤掉探测，
        // 待 didCommit 新文档接手后再重新武装，避免把旧页面误判成新页面首帧。
        stopEarlyRevealProbe()
        // v1.0.129：新文档开始加载 → 上一条「这是 DSH 页」的探针结论作废，先解锁，
        // 由新文档的探针重新回报。绝不能把 DSH 的锁带给外部网页 / 自建仪表盘。
        updatePageScrollLock(domIsDSH: false)
    }

    /// v1.0.70：导航已提交（此时 webView.url 已是新页面）——
    /// 外部网页（免费网页对话等第三方站点）顶部避开 iOS 状态栏/灵动岛；DSH 页面保持全屏。
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateTopSafeAreaFor(url: webView.url)
        // R107 时序兜底：didCommit 时刻 safeAreaInsets 可能尚未就绪，延迟再刷一次，
        // 确保外部页真正贴到 safeAreaLayoutGuide、DSH 页抵消回物理顶。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            if let u = self.webView?.url { self.updateTopSafeAreaFor(url: u) }
        }
        // v1.0.106：导航已提交（首字节已到、新文档已接手）——网络腿完成，取消连接超时保护，
        // 避免把后续纯客户端 JS 解析耗时（慢机上可达 30 秒）误报成"连接超时"。
        stopNavigationTimeout()
        // v2.1.20：网络腿成功 = 当前线路可用，重置连续失败计数；
        // failoverIndex 保持不动（记住线路），下次启动从它起步。
        failoverFails = 0
        // R99：网络腿活了一次 = 闪断重试额度复位（只在真成功后补弹药，防无限循环）。
        connLostAutoRetriesLeft = 2
        // v1.0.106：此刻起 #root 一定属于新文档，武装首屏探测，出首帧即显形，不再死等 didFinish。
        startEarlyRevealProbe()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        stopNavigationTimeout()
        // v1.0.120：DSH 页面的转圈与首屏探针必须活到「插件 bundle 解析完、#root 真正挂载」为止，
        // 这里不再无条件下线（否则慢机上直接露出一片白）。普通网页由 finishEarlyReveal 统一收尾。
        let isOwnPage = isOwnServicePage(url: webView.url)
        if !isOwnPage {
            activityIndicator.stopAnimating()
            stopEarlyRevealProbe()
        }
        // 完成即隐藏错误层（meta-refresh 握手页二跳也会走到这里）
        hideError()
        hasLoadedOnce = true
        // R71：页面每次加载完成都重新探一次补丁协议（网关补丁 mtime 热读，可能刚更新过）。
        motionPatchReady = false
        webView.evaluateJavaScript("typeof window.__zcrcKbWill === 'function'") { [weak self] ret, _ in
            self?.motionPatchReady = (ret as? Bool) ?? false
        }
        // 首屏下发一次状态栏高度：safeAreaInsets 可能在页面脚本注入之前就定了，
        // 不补这一次，顶栏会一直停在默认留白上。
        publishStatusBarHeight()
        // v1.0.105 双保险：首屏可能早于视图完成布局（此时 safeAreaInsets 还是 0），
        // 延迟再补发一次，让页内 shim 无论何时接管都能拿到正确的顶/底安全区。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.publishStatusBarHeight()
        }
        // 布局编辑开着时，每次页面加载完成重新挂上编辑层。
        if UserDefaults.standard.bool(forKey: Keys.layoutEdit) {
            applyLayoutEditMode()
        }
        // 内容首帧就绪后才显形：加载过程只显示原生加载态，永不白屏
        if isOwnPage {
            // DSH 页面：didFinish 之后插件 bundle 还要解析数十秒，此处不能直接显形。
            confirmFirstPaintOrKeepLoading()
        } else {
            finishEarlyReveal()
        }
        detectStaleTokenPage()
        detectPocketHandshakeBlocked()
        startWhiteScreenDiagnostics()
    }

    /// 3083 Pocket 握手失败兜底：代理重试计数耗尽后回 503「无法完成登录握手」页。
    /// 正常情况下 cookie 已由 decidePolicyFor 手动入库，不应走到这里；若走到
    /// （如 cookie 被系统清理），清计数参数重载一次。官方入口：/?dsh-pocket-retry=1。
    private func detectPocketHandshakeBlocked() {
        guard !isPocketRetryInFlight else { return }
        webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 300) : ''") {
            [weak self] result, _ in
            guard let self,
                  let text = result as? String,
                  text.contains("无法完成登录握手") else { return }
            self.isPocketRetryInFlight = true
            if var comps = URLComponents(url: self.webView.url ?? URL(string: self.defaultURL)!, resolvingAgainstBaseURL: false) {
                let items = (comps.queryItems ?? []).filter { $0.name != "dsh-pocket-retry" }
                comps.queryItems = items + [URLQueryItem(name: "dsh-pocket-retry", value: "1")]
                if let retryURL = comps.url { self.loadURLString(retryURL.absoluteString); return }
            }
            self.loadURLString(self.defaultURL)
        }
    }

    /// 电脑端 DSH 重启后 token 会变：外网打开时 3081 直接回 401 文字页
    /// （"dsh web authentication required…"），用户看到的就是白屏。
    /// 这里在页面加载完成后读正文，命中特征就自动换最新 token 重试一次。
    private func detectStaleTokenPage() {
        guard !isTokenRetryInFlight else { return }
        webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 300) : ''") {
            [weak self] result, _ in
            guard let self,
                  let text = result as? String,
                  text.contains("dsh web authentication required") else { return }
            self.retryWithFreshToken()
        }
    }

    /// 找到当前地址对应的带 resolver 的服务条目（外网入口），重新换票后重载。
    private func retryWithFreshToken() {
        let current = webView.url?.absoluteString ?? UserDefaults.standard.string(forKey: Keys.lastURL) ?? ""
        guard let item = ServiceStore.load().first(where: {
            $0.resolverURL?.isEmpty == false && current.contains(hostOf($0.url))
        }) else {
            showError(detail: "DSH 已重启，token 失效。请回到局域网打开一次「DSH 外网」自动换票，或重启电脑端 DSH 后重试")
            return
        }
        isTokenRetryInFlight = true
        ServiceResolver.resolve(item) { [weak self] freshURL in
            guard let self else { return }
            self.isTokenRetryInFlight = false
            // 只有换到的地址和当前不一样才值得重载，避免 401 页原地打转
            if freshURL != current {
                self.loadURLString(freshURL)
            } else {
                self.showError(detail: "token 已失效且暂换不到新票（需手机与电脑同一局域网）。回到局域网点开「DSH 外网」即可自动换票")
            }
        }
    }

    private func hostOf(_ urlString: String) -> String {
        URL(string: urlString)?.host ?? urlString
    }

    /// Web 内容进程被系统回收（内存压力/后台）时自动重连，避免只剩空白页。
    /// 插件 bundle 合计十几 MB，iOS 上内存压力大时很容易被回收：
    /// 一旦发生，#root 永远渲染不完 = 白屏。这里计数并上报，便于定位。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        terminateCount += 1
        recordWebError("内容进程被系统回收（第 \(terminateCount) 次），已自动重载")
        activityIndicator.startAnimating()
        startNavigationTimeout()
        webView.reloadFromOrigin()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        activityIndicator.stopAnimating()
        stopNavigationTimeout()
        // v2.1.20：统一走兜底引擎（没配备用线路的服务在引擎内直接回落为原 showError）
        handleLoadFailure(readableMessage(for: error), transientError: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        activityIndicator.stopAnimating()
        stopNavigationTimeout()
        // v2.1.20：连接阶段失败（DNS/超时/拒绝）——兜底切换的主入口
        handleLoadFailure(readableMessage(for: error), transientError: error)
    }

    // MARK: - 原生语音输入（SFSpeechRecognizer + AVAudioEngine）

    private func toggleVoiceDictation() {
        if isDictating {
            stopVoiceDictation()
            return
        }

        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard authStatus == .authorized else {
                    self.notifyWebVoiceState(active: false, text: nil)
                    let alert = UIAlertController(title: "未开启语音识别权限", message: "请在 iOS 系统「设置 → 隐私与安全性 → 语音识别」中允许本应用使用语音识别。", preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "好", style: .default))
                    self.present(alert, animated: true)
                    return
                }

                AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if granted {
                            self.startVoiceDictation()
                        } else {
                            self.notifyWebVoiceState(active: false, text: nil)
                            let alert = UIAlertController(title: "未开启麦克风权限", message: "请在 iOS 系统「设置 → 隐私与安全性 → 麦克风」中允许本应用访问麦克风。", preferredStyle: .alert)
                            alert.addAction(UIAlertAction(title: "好", style: .default))
                            self.present(alert, animated: true)
                        }
                    }
                }
            }
        }
    }

    private func startVoiceDictation() {
        if audioEngine.isRunning {
            stopVoiceDictation()
        }

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            notifyWebVoiceState(active: false, text: nil)
            return
        }

        do {
            recognitionTask?.cancel()
            recognitionTask = nil

            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.recognitionRequest = request

            let inputNode = audioEngine.inputNode
            lastRecognizedText = ""
            isDictating = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            notifyWebVoiceState(active: true, text: nil)

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self = self else { return }
                if let result = result {
                    let fullText = result.bestTranscription.formattedString
                    // 2026-10-31 语音重复修复：协议从「增量」改为「全量」。
                    // 旧逻辑发 delta（fullText 去掉上一次前缀），但 SFSpeech 会**回改**已识别
                    // 内容（如「以后更新」→「以后更新了什么」→ 再改掉「了什么」），一旦
                    // fullText 不再以旧前缀开头，delta 退化成整段全文；网页端又是光标处
                    // 追加插入 → 同一句话重复多遍、顺序颠倒。现在每次回调都发完整识别
                    // 文本，由网页端只替换自己插在输入框末尾的那段（见 __dshVoiceStateUpdate）。
                    if !fullText.isEmpty && fullText != self.lastRecognizedText {
                        self.lastRecognizedText = fullText
                        DispatchQueue.main.async {
                            self.notifyWebVoiceState(active: self.isDictating, text: fullText)
                        }
                    }
                }

                if error != nil || (result?.isFinal ?? false) {
                    DispatchQueue.main.async {
                        if self.isDictating {
                            self.stopVoiceDictation()
                        }
                    }
                }
            }

            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                self?.recognitionRequest?.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            stopVoiceDictation()
        }
    }

    private func stopVoiceDictation() {
        isDictating = false
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        notifyWebVoiceState(active: false, text: nil)
    }

    private func notifyWebVoiceState(active: Bool, text: String?) {
        let activeStr = active ? "true" : "false"
        if let text = text,
           let data = try? JSONSerialization.data(withJSONObject: [text]),
           let jsonArr = String(data: data, encoding: .utf8) {
            let js = "if (window.__dshVoiceStateUpdate) { window.__dshVoiceStateUpdate(\(activeStr), \(jsonArr)[0]); }"
            webView.evaluateJavaScript(js, completionHandler: nil)
        } else {
            let js = "if (window.__dshVoiceStateUpdate) { window.__dshVoiceStateUpdate(\(activeStr), null); }"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

// MARK: - WKUIDelegate

extension ViewController: WKUIDelegate {
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            // 与导航 scheme 白名单同一判定：只把 http/https/about 的新窗口请求装回当前 WebView。
            let scheme = navigationAction.request.url?.scheme?.lowercased()
            if scheme == "http" || scheme == "https" || scheme == "about" {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    // 补齐 JavaScript 弹窗与确认框支持（解决第三方登录弹窗、确认框被吞问题）
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }
}

// MARK: - UIScrollViewDelegate (彻底封死 WebView 原生页面缩放)

extension ViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return nil
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView.zoomScale != 1.0 {
            scrollView.setZoomScale(1.0, animated: false)
        }
    }
    /// 键盘避让兜底（v1.0.73 重写）。
    ///
    /// v1.0.70 在键盘可见期间把 contentOffset 强制钉回 .zero，本意是防 WebKit 把整页顶出屏幕。
    /// 实测副作用：WebKit 聚焦输入框时本来会自动把输入框滚进可视区，被这里锁死 →
    /// 输入框停在键盘后面，用户看不到自己输入的内容（P1-1）。
    ///
    /// 现在只在「整页被顶到屏幕上方」（contentOffset.y < 0，顶栏被顶出状态栏）时才钳回 0，
    /// 正向滚动一律放行，让输入框能滚到键盘正上方。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // v1.0.129：DSH 主控页整页锁死 —— 顶栏/底栏（含会话框）纹丝不动，
        // 只有中间会话内容区自己滚。内容区滚动改的是元素自己的 scrollTop，
        // 根本不经过外层 WKScrollView，所以列表照常跟手滚，不受这里影响。
        if pageScrollLocked {
            if scrollView.contentOffset.y != 0 || scrollView.contentOffset.x != 0 {
                scrollView.contentOffset = .zero
            }
            return
        }
        // 键盘可见期间防 WebKit 把整页顶出屏幕（仅在整页被顶出屏幕上方 contentOffset.y < 0 时钳回 0）
        // 正向滚动（contentOffset.y > 0）一律放行，无论是 9009 仪表盘、外部网页还是内部输入框均能自由滑动！
        guard isKeyboardVisible else { return }
        guard !scrollView.isTracking, !scrollView.isDragging, !scrollView.isDecelerating else { return }
        if scrollView.contentOffset.y < 0 {
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: 0)
        }
    }
}

// MARK: - 远程仓库自动/手动检查更新与巨魔(TrollStore)自动安装 (v1.0.87 弹簧缓动与反馈建议版)

extension ViewController: UIDocumentInteractionControllerDelegate {
    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        return self
    }

    private struct AppReleaseInfo: Decodable {
        let version: String
        let build: Int?
        let title: String?
        let changelog: String?
        let tipa_url: String?
        let public_tipa_url: String?
        /// 备用下载地址（可选）：主地址是自己搭的统计网关时，用它在网关不可达时兜底。
        let tipa_url_fallback: String?
        /// 🔴 2026-11-09 R68：服务端下发的「多线路下载列表」（全球 CDN + 公益镜像 + 仓库直链，按推荐顺序）。
        /// 真因：以前只有一条主地址，且主地址指向单一节点，玩家外网下载全挤在那一条上，
        /// 节点被限速/抖动时整条下载就慢到几十 KB/s 甚至卡死。现在按此列表逐条尝试、谁快用谁。
        let tipa_mirrors: [String]?
        /// 包体字节数（可选）：用于进度条与「慢线路」判据；缺省时退回 HTTP 头里的长度。
        let size_bytes: Int?
        /// 包体 md5（可选）：下载完整后校验，防止镜像给错文件/截断文件装出坏包。
        let md5: String?
        let release_url: String?

        private enum CodingKeys: String, CodingKey {
            case version, build, title, changelog
            case tipa_url, public_tipa_url, tipa_url_fallback, release_url
            case tipa_mirrors, size_bytes, md5
        }

        /// 🔴 2026-11-08 加固：元数据字段容错解码。
        /// 真因：releases/latest.json 的 changelog 曾被写成字符串数组 ["a","b"]，
        /// 而这里声明的是 String? → JSONDecoder 抛 typeMismatch → 整个对象解码失败
        /// → 四个更新源全部被判失败 → 手机上「检查更新」永远检测不到新版本（或只报网络中断）。
        /// 现约定：changelog 接受字符串或字符串数组（数组按换行拼接），build 接受数字或数字字符串，
        /// 其余字段缺一个也不拖垮整体（各自独立 try?）。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decode(String.self, forKey: .version)) ?? "0"
            title = try? c.decode(String.self, forKey: .title)
            tipa_url = try? c.decode(String.self, forKey: .tipa_url)
            public_tipa_url = try? c.decode(String.self, forKey: .public_tipa_url)
            tipa_url_fallback = try? c.decode(String.self, forKey: .tipa_url_fallback)
            release_url = try? c.decode(String.self, forKey: .release_url)
            tipa_mirrors = try? c.decode([String].self, forKey: .tipa_mirrors)
            md5 = try? c.decode(String.self, forKey: .md5)

            if let n = try? c.decode(Int.self, forKey: .size_bytes) {
                size_bytes = n
            } else if let s = try? c.decode(String.self, forKey: .size_bytes) {
                size_bytes = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                size_bytes = nil
            }

            if let n = try? c.decode(Int.self, forKey: .build) {
                build = n
            } else if let s = try? c.decode(String.self, forKey: .build) {
                build = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                build = nil
            }

            if let s = try? c.decode(String.self, forKey: .changelog) {
                changelog = s
            } else if let arr = try? c.decode([String].self, forKey: .changelog) {
                changelog = arr.joined(separator: "\n")
            } else {
                changelog = nil
            }
        }
    }

    /// 国内 4G / WiFi 免代理极速实时镜像列表（排除 jsDelivr 等强缓存 CDN，确保获取到最新构建）
    /// 🔴 2026-11-08 加固：第一候选改为自家统计网关（/dl/latest.json 服务器本地直出，
    ///   不依赖任何镜像）；剔除已失效的 raw.gitmirror.com。候选并发请求取最快成功者，
    ///   网关不可达的设备自动落后续镜像，互不拖慢。
    private static let updateMetadataMirrorURLs: [String] = [
        "https://liu-gw.tail2a9309.ts.net:8443/dl/latest.json",
        "https://ghfast.top/https://raw.githubusercontent.com/liushQAQ/IOS/personal/releases/latest.json",
        "https://gh-proxy.com/https://raw.githubusercontent.com/liushQAQ/IOS/personal/releases/latest.json",
        "https://raw.githubusercontent.com/liushQAQ/IOS/personal/releases/latest.json"
    ]

    /// 固定别名：自家统计网关（Tailscale Funnel 公网可达）服务器本地直出「当前最新 tipa」。
    /// 不随版本变化、不依赖任何第三方加速镜像；检查更新全部失败时用它兜底。
    static let stableLatestTipaURL = "https://liu-gw.tail2a9309.ts.net:8443/dl/latest.tipa"

    /// 将 GitHub 原始 TIPA 下载地址转换为国内免代理高速镜像地址列表
    private static func mirrorCandidates(for rawURL: String) -> [String] {
        guard !rawURL.isEmpty else { return [] }
        guard let host = URL(string: rawURL)?.host?.lowercased() else { return [rawURL] }

        // 已经是加速镜像域名 → 原样使用，绝不二次套前缀。
        let mirrorHosts = ["ghfast.top", "gh-proxy.com", "ghproxy.net"]
        if mirrorHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return [rawURL]
        }

        // 🔴 v1.0.114：只给 GitHub 系域名套加速前缀。
        //   旧逻辑用 `rawURL.contains("gh-proxy.com")` 判断「是否已是代理」，那是纯字符串匹配：
        //   当时恰好因为 Tailscale 地址的 query 里带了 `?m=gh-proxy.com` 才侥幸命中，
        //   一旦换掉那个参数，就会给 https://liu-gw.xxx.ts.net/... 套上 GitHub 加速前缀 → 全部 404。
        //   改成解析 host 后，局域网地址 / 自建网关 / 对象存储一律直连，不受影响。
        let githubHosts = [
            "github.com",
            "raw.githubusercontent.com",
            "objects.githubusercontent.com",
            "codeload.github.com",
            "release-assets.githubusercontent.com"
        ]
        let isGitHub = githubHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        guard isGitHub else { return [rawURL] }

        return [
            "https://ghfast.top/\(rawURL)",
            "https://gh-proxy.com/\(rawURL)",
            rawURL
        ]
    }

    /// 把「服务端下发的多线路列表」+「主下载地址」+「备用地址」合成一条完整的候选链：
    /// 顺序 = 服务端推荐顺序 → 主地址派生镜像 → 备用地址派生镜像，全程去重。
    /// 🔴 2026-11-09 R68：`extra`（latest.json 的 tipa_mirrors）必须排最前 —— 里面是全球 CDN，
    ///   同一份包由 CDN 边缘节点分发，不看任何单台机器的上行，玩家越多也不会互相拖慢。
    /// 🔴 上次成功过的线路优先一次（同一台设备重装/换网时少走弯路），失败后自动退回推荐顺序。
    private static let lastGoodTipaHostKey = "dsh.lastGoodTipaHost"

    private static func candidateChain(primary: String, fallback: String?, extra: [String] = []) -> [String] {
        var out: [String] = []
        for u in extra where !u.isEmpty && !out.contains(u) {
            out.append(u)
        }
        for u in mirrorCandidates(for: primary) where !out.contains(u) {
            out.append(u)
        }
        if let fb = fallback, !fb.isEmpty, fb != primary {
            for u in mirrorCandidates(for: fb) where !out.contains(u) {
                out.append(u)
            }
        }
        // 上次实测成功的线路提到第一位（仅提升，不删减任何候选）
        if let good = UserDefaults.standard.string(forKey: lastGoodTipaHostKey), !good.isEmpty,
           let idx = out.firstIndex(where: { URL(string: $0)?.host?.lowercased() == good }), idx > 0 {
            let hit = out.remove(at: idx)
            out.insert(hit, at: 0)
        }
        return out
    }

    private static func rememberGoodTipaHost(_ urlString: String) {
        if let host = URL(string: urlString)?.host?.lowercased(), !host.isEmpty {
            UserDefaults.standard.set(host, forKey: lastGoodTipaHostKey)
        }
    }

    func checkForAppUpdates(manual: Bool = false) {
        let currentVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.87"
        let currentBuildStr = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        let currentBuild = Int(currentBuildStr) ?? 0

        var loadingAlert: UIAlertController?
        if manual {
            let alert = UIAlertController(title: "正在检查更新", message: "正在通过国内加速节点检查仓库最新构建…", preferredStyle: .alert)
            present(alert, animated: true)
            loadingAlert = alert
        }

        // 🔴 R95（v2.2.24，2026-11-22）：更新清单第一候选 = 自家电脑的 dshstat 直取
        //   （当前服务地址的主机 + :9071/dl/latest.json —— dshstat 的 LOCAL_RELEASES 就是
        //   仓库 releases 目录，服务器本地直出**永远新鲜**的清单）。动机：ghfast 等加速
        //   CDN 按地区边缘缓存清单，桌面已换版而手机边缘仍是旧清单 → App 永远下到旧版
        //   （老总真机「下载几次一直 2.2.20」实锤）。局域网直取 1ms 级、无 CDN 层；
        //   失败自动落回 ②③④ 镜像竞速（现有逻辑不变）。外部网/玩家设备无 9071 →
        //   该候选自然失败落回，零副作用。
        var lanManifestURL: String? = nil
        if let saved = DSHPersistenceCenter.loadLastURL() ?? UserDefaults.standard.string(forKey: Keys.lastURL),
           let svcHost = URL(string: saved)?.host, !svcHost.isEmpty {
            lanManifestURL = "http://\(svcHost):9071/dl/latest.json"
        }
        let mirrorURLs = ([lanManifestURL].compactMap { $0 } + Self.updateMetadataMirrorURLs).map { $0 }
        let lock = NSLock()
        var bestInfo: AppReleaseInfo?
        var completedCount = 0
        var hasDispatched = false
        var lastError: Error?
        /// 拿到 200 但内容解析不动时的实证文本（区分「网络断」和「元数据格式坏」）
        var lastDecodeDetail: String?
        /// 每个更新源的实测结果（主机名 + 状态/错误），失败时直接摊给用户看，不再只报「网络中断」
        var sourceNotes: [String] = []
        let total = mirrorURLs.count
        let ts = Int(Date().timeIntervalSince1970)

        func finishWithResult(info: AppReleaseInfo?) {
            lock.lock()
            if hasDispatched {
                lock.unlock()
                return
            }
            hasDispatched = true
            let decodeDetailSnapshot = lastDecodeDetail
            let errorSnapshot = lastError
            let notesSnapshot = sourceNotes
            lock.unlock()

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let done = {
                    if let valid = info {
                        self.handleFetchedReleaseInfo(valid, currentVer: currentVer, currentBuild: currentBuild, manual: manual)
                    } else if manual {
                        let msg = decodeDetailSnapshot
                            ?? errorSnapshot?.localizedDescription
                            ?? "所有加速节点均未响应，请检查网络连接。"
                        let detail = notesSnapshot.prefix(4).joined(separator: "\n")
                        let alert = UIAlertController(
                            title: "检查更新失败",
                            message: "无法连接更新源：\(msg)\n\n【各源实测】\n\(detail)",
                            preferredStyle: .alert)
                        // 🔴 2026-11-09：镜像全挂时的兜底 —— 固定别名 latest.tipa 由自家网关直出，
                        //   不经过任何第三方镜像，浏览器下载后交给巨魔安装即可，永不依赖检查更新。
                        alert.addAction(UIAlertAction(title: "🚀 浏览器下载最新包（必通）", style: .default) { _ in
                            if let u = URL(string: Self.stableLatestTipaURL) {
                                UIApplication.shared.open(u)
                            }
                        })
                        alert.addAction(UIAlertAction(title: "确定", style: .cancel))
                        self.present(alert, animated: true)
                    }
                }
                if let loading = loadingAlert {
                    loading.dismiss(animated: true, completion: done)
                } else {
                    done()
                }
            }
        }

        for urlStr in mirrorURLs {
            let sep = urlStr.contains("?") ? "&" : "?"
            guard let url = URL(string: "\(urlStr)\(sep)_t=\(ts)") else {
                lock.lock()
                completedCount += 1
                if completedCount >= total && !hasDispatched {
                    lock.unlock()
                    finishWithResult(info: bestInfo)
                } else {
                    lock.unlock()
                }
                continue
            }

            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6)
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

            URLSession.shared.dataTask(with: req) { data, resp, error in
                var validInfo: AppReleaseInfo?
                let httpStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let isOK = (200...299).contains(httpStatus)
                if error == nil, isOK, let data = data,
                   let decoded = try? JSONDecoder().decode(AppReleaseInfo.self, from: data) {
                    validInfo = decoded
                }

                let host = URL(string: urlStr)?.host ?? urlStr
                let note: String
                if let err = error {
                    note = "\(host) → \(err.localizedDescription)"
                } else if !isOK {
                    note = "\(host) → HTTP \(httpStatus)"
                } else if validInfo == nil {
                    note = "\(host) → HTTP \(httpStatus) 内容解析失败"
                } else {
                    note = "\(host) → OK build=\(validInfo?.build ?? 0)"
                }

                lock.lock()
                completedCount += 1
                sourceNotes.append(note)
                if let err = error { lastError = err }
                // 200 却解不出来 = 元数据格式问题（例如 changelog 写成了数组），不是网络问题
                if validInfo == nil, error == nil, isOK, let d = data,
                   String(data: d, encoding: .utf8) != nil {
                    let head = String(decoding: d.prefix(160), as: UTF8.self)
                    lastDecodeDetail = "更新源返回 HTTP \(httpStatus) 但内容无法解析：\(head)"
                }

                if let info = validInfo {
                    let incomingBuild = info.build ?? 0
                    let currentBestBuild = bestInfo?.build ?? -1
                    if incomingBuild > currentBestBuild {
                        bestInfo = info
                    }

                    // 如果已经获取到确切高于当前版本的最新版本，立刻完成响应
                    if incomingBuild > currentBuild {
                        lock.unlock()
                        finishWithResult(info: info)
                        return
                    }
                }

                if completedCount >= total {
                    lock.unlock()
                    finishWithResult(info: bestInfo)
                } else {
                    lock.unlock()
                }
            }.resume()
        }
    }

    private func handleFetchedReleaseInfo(_ info: AppReleaseInfo, currentVer: String, currentBuild: Int, manual: Bool) {
        let remoteVer = info.version
        let remoteBuild = info.build ?? 0

        let hasNewVersion: Bool = {
            if remoteBuild > currentBuild { return true }
            if remoteBuild == currentBuild && remoteVer.compare(currentVer, options: .numeric) == .orderedDescending {
                return true
            }
            return remoteVer.compare(currentVer, options: .numeric) == .orderedDescending
        }()

        let tipaURL = info.tipa_url ?? info.public_tipa_url ?? ""
        let tipaFallback = info.tipa_url_fallback
        let mirrors = info.tipa_mirrors ?? []

        if hasNewVersion {
            presentNewVersionPrompt(info: info, currentVer: currentVer, currentBuild: currentBuild,
                                    tipaURL: tipaURL, fallbackURL: tipaFallback, mirrors: mirrors)
        } else if manual {
            let alert = UIAlertController(
                title: "✅ 当前已是最新版本",
                message: "当前版本：v\(currentVer) (Build \(currentBuild))\n仓库最新：v\(remoteVer) (Build \(remoteBuild))\n\n如有强制重装需求，也可通过国内加速通道重装最新包。",
                preferredStyle: .alert)
            if !tipaURL.isEmpty {
                alert.addAction(UIAlertAction(title: "🚀 重新下载并用巨魔安装 (免代理加速)", style: .default) { [weak self] _ in
                    self?.downloadAndInstallTIPA(remoteURLString: tipaURL, fallbackURL: tipaFallback, filename: "DSHios-public-\(remoteVer)-\(remoteBuild).tipa", mirrors: mirrors, expectedMD5: info.md5)
                })
            }
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
        }
    }

    private func presentNewVersionPrompt(info: AppReleaseInfo, currentVer: String, currentBuild: Int,
                                         tipaURL: String, fallbackURL: String?, mirrors: [String]) {
        let remoteVer = info.version
        let remoteBuild = info.build ?? 0
        let notes = info.changelog ?? info.title ?? "包含最新的移动端布局优化与功能修复。"

        let alert = UIAlertController(
            title: "🎉 发现新版本 v\(remoteVer) (Build \(remoteBuild))",
            message: "当前：v\(currentVer) (\(currentBuild))\n\n【更新说明】\n\(notes)",
            preferredStyle: .alert
        )

        // 🔴 v1.0.131(97)：老总明确要求「更新说明和关于这里123456靠左对齐」。
        // UIAlertController 的 message 默认是居中对齐，遍历视图层级设置 textAlignment = .left。
        Self.alignAlertMessageLeft(alert)

        if !tipaURL.isEmpty {
            alert.addAction(UIAlertAction(title: "🚀 极速下载并用巨魔安装 (推荐·零报错)", style: .default) { [weak self] _ in
                self?.downloadAndInstallTIPA(remoteURLString: tipaURL, fallbackURL: fallbackURL, filename: "DSHios-public-\(remoteVer)-\(remoteBuild).tipa", mirrors: mirrors, expectedMD5: info.md5)
            })
            alert.addAction(UIAlertAction(title: "⚡ 巨魔一键直连安装", style: .default) { [weak self] _ in
                self?.installViaTrollStore(remoteURLString: tipaURL, fallbackURL: fallbackURL, mirrors: mirrors)
            })
        }

        if let rel = info.release_url, let relURL = URL(string: rel) {
            alert.addAction(UIAlertAction(title: "🌐 打开仓库页面", style: .default) { _ in
                UIApplication.shared.open(relURL)
            })
        }

        alert.addAction(UIAlertAction(title: "稍后提醒", style: .cancel))
        present(alert, animated: true)
    }

    /// 递归遍历 UIAlertController 的视图树，将 message 对应的 UILabel 设置为靠左对齐
    private static func alignAlertMessageLeft(_ alert: UIAlertController) {
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if let label = sub as? UILabel {
                    // 仅将包含多行内容或说明文本的 UILabel 设置为左对齐，标题保持居中
                    if label.numberOfLines == 0 || (label.text?.contains("\n") == true) || (label.text?.contains("【") == true) {
                        label.textAlignment = .left
                    }
                }
                walk(sub)
            }
        }
        walk(alert.view)
    }

    func installViaTrollStore(remoteURLString: String, fallbackURL: String? = nil, mirrors: [String] = []) {
        let candidates = Self.candidateChain(primary: remoteURLString, fallback: fallbackURL, extra: mirrors)
        guard !candidates.isEmpty else { return }

        // 巨魔直接打开 URL 遇到 301 重定向时会直接弹错 301；
        // 这里先用 URLSession 做一次「1 字节 Range」预解析，解析出跟随重定向后的真实 200 终点直链。
        // 🔴 v1.0.114：改成逐个候选探测 —— 旧逻辑只探第一条，那条加速镜像一挂，
        //   「巨魔一键直连安装」整条路径就不可用（还没轮到下载通道兜底）。
        func probe(_ index: Int) {
            guard index < candidates.count, let reqURL = URL(string: candidates[index]) else {
                downloadAndInstallTIPA(remoteURLString: remoteURLString, fallbackURL: fallbackURL, filename: "DSHios-public-latest.tipa", mirrors: mirrors)
                return
            }
            // 🔴 v1.0.114：这里原来发 HEAD，但统计网关（dshstat/1.0）只实现了 GET，对 HEAD 直接回 501
            //   → 被下方 `statusCode < 400` 判成「不可达」→ 第一个候选就被跳过 → 统计地址一次都没被请求，
            //   下载/更新人数全统计不到（而且还会一路退到公开仓库直链，白瞎自建网关）。
            //   改成 GET + `Range: bytes=0-0`：只取 1 字节（实测终点回 206、Content-Length=1），
            //   既能拿到「跟随 302 之后的真实 200 终点直链」交给巨魔（否则巨魔遇 301/302 直接报错），
            //   又能让统计网关真的记到这一次下载。判定仍用 `< 400`（206 天然通过）。
            var req = URLRequest(url: reqURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            URLSession.shared.dataTask(with: req) { [weak self] _, resp, error in
                let http = resp as? HTTPURLResponse
                let reached = (error == nil) && (http.map { $0.statusCode < 400 } ?? false)
                let finalTarget = ((http?.url?.absoluteString).flatMap { $0.isEmpty ? nil : $0 }) ?? candidates[index]
                DispatchQueue.main.async {
                    if reached {
                        self?.openTrollStoreInstall(target: finalTarget,
                                                    fallbackRemote: remoteURLString,
                                                    fallbackURL: fallbackURL,
                                                    mirrors: mirrors)
                    } else {
                        probe(index + 1)
                    }
                }
            }.resume()
        }
        probe(0)
    }

    /// 用巨魔（或其分支 apple-magnifier）唤起安装；两个 scheme 都打不开时回落到 App 内极速下载。
    /// 🔴 R102（2026-11-29，v2.2.28）「无法跳转巨魔安装」根修：
    ///   旧写法把 `UIApplication.open` 回 true 当成「巨魔接手」。但 TrollStore ≥1.3 是去「劫持」系统自带的
    ///   apple-magnifier 协议，且必须先在 巨魔 → 设置 → Security → URL Scheme Enabled 打开并 Rebuild 图标缓存
    ///   才生效；开关没开时这个 scheme 归苹果放大镜组件，open() 照样回 true → App 判定成功 → 既不下载也不
    ///   提示，用户看到的就是「点了没反应」。`trollstore://` 在 TS2 上根本没注册（官方刻意不留独立 scheme
    ///   以免被越狱检测识别），永远回 false。唯一硬判据：真被别的 App 接手，本 App 必然离开前台。
    private func openTrollStoreInstall(target: String, fallbackRemote: String, fallbackURL: String?, mirrors: [String] = []) {
        guard let encoded = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            downloadAndInstallTIPA(remoteURLString: fallbackRemote, fallbackURL: fallbackURL, filename: "DSHios-public-latest.tipa", mirrors: mirrors)
            return
        }
        openTrollStoreScheme(["apple-magnifier://install?url=\(encoded)",
                              "trollstore://install?url=\(encoded)"],
                             index: 0, target: target,
                             fallbackRemote: fallbackRemote, fallbackURL: fallbackURL, mirrors: mirrors)
    }

    /// 逐个 scheme 尝试 + 前台态复核：open 回 true 后 1.8 秒本 App 仍在前台 = 假成功，继续降级。
    private func openTrollStoreScheme(_ schemes: [String], index: Int, target: String,
                                      fallbackRemote: String, fallbackURL: String?, mirrors: [String]) {
        guard index < schemes.count, let url = URL(string: schemes[index]) else {
            downloadAndInstallTIPA(remoteURLString: fallbackRemote, fallbackURL: fallbackURL, filename: "DSHios-public-latest.tipa", mirrors: mirrors)
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] opened in
            guard let self = self else { return }
            guard opened else {
                self.openTrollStoreScheme(schemes, index: index + 1, target: target,
                                          fallbackRemote: fallbackRemote, fallbackURL: fallbackURL, mirrors: mirrors)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                guard UIApplication.shared.applicationState == .active else { return }
                self.openTrollStoreScheme(schemes, index: index + 1, target: target,
                                          fallbackRemote: fallbackRemote, fallbackURL: fallbackURL, mirrors: mirrors)
            }
        }
    }

    /// 下载并安装 tipa。
    /// 🔴 2026-11-09 R68（玩家外网下载太慢的真因与解法）：
    ///   ① 真因 A —— 只有一条主地址：所有人都挤在同一个公益镜像节点上，节点一限速整批人跟着慢。
    ///      解法：用服务端下发的 `tipa_mirrors` 多线路列表（全球 CDN 在前），下载时逐条试。
    ///   ② 真因 B —— 老逻辑只在「报错 / 非 2xx」时换源，而慢线路不会报错，只会以几十 KB/s 爬，
    ///      于是用户看到「进度条卡在 3%」半天不动。解法：加限速看门狗 —— 12 秒内没跑到 8%、
    ///      或连续 8 秒一个字节没增加，立刻掐掉换下一条，并把这条拉黑一段时间。
    ///   ③ 真因 C —— 镜像可能返回截断包/错包，装上去就是坏包。解法：下载完用 latest.json 的 md5 校验，
    ///      不匹配直接丢弃换源，绝不把坏包交给巨魔。
    private func downloadAndInstallTIPA(remoteURLString: String, fallbackURL: String? = nil, filename: String,
                                        mirrors: [String] = [], expectedMD5: String? = nil) {
        let candidates = Self.candidateChain(primary: remoteURLString, fallback: fallbackURL, extra: mirrors)
        guard !candidates.isEmpty else { return }

        let progressAlert = UIAlertController(title: "正在下载最新包", message: "正在挑选最快线路…\n进度：0%", preferredStyle: .alert)
        present(progressAlert, animated: true)

        let destURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: destURL)

        // 慢线路黑名单：本轮内被看门狗掐掉的线路不再重试（同一网络下它大概率还是慢）
        var deadHosts: Set<String> = []
        // 记住「虽然慢但真的在下」的那条：万一所有线路都达不到速度门槛，最后用它硬着头皮下完，
        // 绝不出现「每条都嫌慢 → 全部放弃 → 用户一个包都拿不到」。
        var slowBestURL: String?
        var slowBestBytes: Int64 = 0
        var slowLastResortURL: String?
        var currentTask: URLSessionDownloadTask?

        func hostOf(_ s: String) -> String { (URL(string: s)?.host ?? "").lowercased() }

        func tryDownload(index: Int) {
            var idx = index
            // 跳过本轮已确认慢/挂的线路
            while idx < candidates.count && deadHosts.contains(hostOf(candidates[idx])) {
                idx += 1
            }
            guard idx < candidates.count, let url = URL(string: candidates[idx]) else {
                // 所有线路都试过了：还有「慢但在下」的线路就硬着头皮下完，否则才报失败
                if let best = slowBestURL, slowLastResortURL == nil, let bestIdx = candidates.firstIndex(of: best) {
                    slowLastResortURL = best
                    deadHosts.remove(hostOf(best))
                    DispatchQueue.main.async {
                        progressAlert.message = "线路都很慢，正在用相对最快的一条继续下…"
                    }
                    tryDownload(index: bestIdx)
                    return
                }
                DispatchQueue.main.async {
                    progressAlert.dismiss(animated: true) { [weak self] in
                        let alert = UIAlertController(title: "下载失败",
                                                      message: "所有线路都试过了（共 \(candidates.count) 条）仍无法下载，请稍后重试或换个网络（WiFi ↔ 蜂窝）。",
                                                      preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "好", style: .default))
                        self?.present(alert, animated: true)
                    }
                }
                return
            }

            let currentURLString = candidates[idx]
            let lineNo = idx + 1
            var observation: NSKeyValueObservation?
            var watchdog: Timer?
            var lastBytes: Int64 = 0
            var lastGrowth = Date()
            let startedAt = Date()
            var finished = false

            func giveUp(reason: String) {
                if finished { return }
                finished = true
                watchdog?.invalidate()
                watchdog = nil
                observation?.invalidate()
                currentTask?.cancel()
                if lastBytes > slowBestBytes {
                    slowBestBytes = lastBytes
                    slowBestURL = currentURLString
                }
                deadHosts.insert(hostOf(currentURLString))
                DispatchQueue.main.async {
                    progressAlert.message = "线路 \(lineNo) \(reason)，正在自动切换下一条…"
                }
                tryDownload(index: idx + 1)
            }

            let task = URLSession.shared.downloadTask(with: url) { [weak self] localURL, resp, error in
                if finished { return }
                finished = true
                watchdog?.invalidate()
                watchdog = nil
                observation?.invalidate()

                let statusOK = (resp as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
                if error != nil || !statusOK || localURL == nil {
                    tryDownload(index: idx + 1)
                    return
                }
                guard let localURL = localURL else { return }
                do {
                    try? FileManager.default.removeItem(at: destURL)
                    try FileManager.default.moveItem(at: localURL, to: destURL)
                } catch {
                    tryDownload(index: idx + 1)
                    return
                }
                // md5 校验：服务端给了指纹就必须对得上，否则视为坏包换源（绝不把截断包交给巨魔）
                if let want = expectedMD5?.lowercased(), !want.isEmpty {
                    let got = (try? Self.md5HexOfFile(destURL)) ?? ""
                    if got != want {
                        try? FileManager.default.removeItem(at: destURL)
                        deadHosts.insert(hostOf(currentURLString))
                        tryDownload(index: idx + 1)
                        return
                    }
                }
                Self.rememberGoodTipaHost(currentURLString)
                DispatchQueue.main.async {
                    progressAlert.dismiss(animated: true) {
                        self?.openDownloadedTIPA(fileURL: destURL, remoteURLString: currentURLString)
                    }
                }
            }

            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                let got = progress.completedUnitCount
                if got > lastBytes {
                    lastBytes = got
                    lastGrowth = Date()
                }
                DispatchQueue.main.async {
                    let pct = Int(max(0, min(1, progress.fractionCompleted)) * 100)
                    progressAlert.message = "线路 \(lineNo)/\(candidates.count) 下载中…\n进度：\(pct)%（卡住会自动换线）"
                }
            }

            // 看门狗：慢就换，不等它自己超时（最后兜底那轮不再掐，否则会无限循环）
            let isLastResort = (slowLastResortURL == currentURLString)
            let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
                if finished || isLastResort { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                if Date().timeIntervalSince(lastGrowth) >= 8 {
                    giveUp(reason: "8 秒无数据")
                    return
                }
                // 10 秒还没跑到 60 KB/s → 按这道门槛换线（4.9MB 的包 60KB/s 要 80 秒，太慢）
                if elapsed >= 10 && Double(lastBytes) / elapsed < 60_000 {
                    giveUp(reason: "速度过慢")
                    return
                }
                if elapsed >= 180 {
                    giveUp(reason: "超时")
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            watchdog = timer
            currentTask = task
            task.resume()
        }

        tryDownload(index: 0)
    }

    /// 文件 md5（十六进制小写）。用流式读取，避免 5MB 包整块读进内存。
    private static func md5HexOfFile(_ url: URL) throws -> String {
        guard let stream = InputStream(url: url) else { return "" }
        stream.open()
        defer { stream.close() }
        var ctx = Insecure.MD5()
        let bufSize = 64 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: bufSize)
            if n < 0 { return "" }
            if n == 0 { break }
            ctx.update(data: Data(buf[0..<n]))
        }
        return ctx.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func openDownloadedTIPA(fileURL: URL, remoteURLString: String) {
        // 🔴 R102：这里原来先试 apple-magnifier://install?url=file://…，两处必输：
        //   ① 沙箱隔离，巨魔进程读不到本 App 的 tmp 文件；② 同 R102 假成功陷阱（URL Scheme 开关没开时
        //   这个 scheme 归苹果放大镜，open() 回 true 但什么都没发生）。改为把已校验的包落到「文件」App
        //   可见的 Documents/Updates，再给确定性「手选包安装」指引面板。
        let staged = Self.stageTipaForInstall(fileURL)
        presentTrollStoreInstallGuide(packageURL: staged ?? fileURL,
                                      stagedForFiles: staged != nil,
                                      remoteURLString: remoteURLString)
    }

    /// 把下载好的包复制到 Documents/Updates/<原文件名>。Info.plist 开了 UIFileSharingEnabled，
    /// 「文件 → 我的 iPhone → DSHios → Updates」即可看到，巨魔内置选包器能选到。只保留最新一个包。
    private static func stageTipaForInstall(_ fileURL: URL) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("Updates", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(fileURL.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: fileURL, to: dest)
            if let olds = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for u in olds where u.lastPathComponent != dest.lastPathComponent && u.pathExtension == "tipa" {
                    try? FileManager.default.removeItem(at: u)
                }
            }
            return dest
        } catch {
            return nil
        }
    }

    private func presentTrollStoreInstallGuide(packageURL: URL, stagedForFiles: Bool, remoteURLString: String) {
        let name = packageURL.lastPathComponent
        let location = stagedForFiles
            ? "包已存到手机本地：\n「文件」App → 我的 iPhone → DSHios → Updates → \(name)"
            : "包已下载到：\n\(packageURL.path)"
        let message = location
            + "\n\n① 长按旧版 DSH 图标 → 删除 App\n   （旧版是签名装的，巨魔不覆盖别的签名，硬装会报 171）"
            + "\n② 打开巨魔 → Install App → 选中上面这个 \(name) → 装"
            + "\n③ 装完重开 DSH，侧边栏重叠等修复即生效"
            + "\n\n【一次性设置，之后才能一键直装】\n巨魔 → 设置 → Security → URL Scheme Enabled 打开 → 点 Rebuild Now"
        let alert = UIAlertController(title: "📦 包已就绪，请用手选包安装",
                                      message: message, preferredStyle: .alert)
        Self.alignAlertMessageLeft(alert)
        alert.addAction(UIAlertAction(title: "🔄 已开好开关，重试一键唤起巨魔", style: .default) { [weak self] _ in
            self?.openTrollStoreInstall(target: remoteURLString, fallbackRemote: remoteURLString, fallbackURL: nil, mirrors: [])
        })
        alert.addAction(UIAlertAction(title: "📤 分享此包给巨魔", style: .default) { [weak self] _ in
            self?.presentShareForFile(packageURL)
        })
        alert.addAction(UIAlertAction(title: "复制保存路径", style: .default) { _ in
            UIPasteboard.general.string = packageURL.path
        })
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }

    private func presentShareForFile(_ fileURL: URL) {
        let docController = UIDocumentInteractionController(url: fileURL)
        docController.delegate = self
        if !docController.presentOpenInMenu(from: menuButton?.bounds ?? view.bounds, in: menuButton ?? view, animated: true) {
            let act = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            act.popoverPresentationController?.sourceView = menuButton ?? view
            present(act, animated: true)
        }
    }
}

// MARK: - iOS 设备安全区标准值对照表（Apple 公开规范，v1.0.105）

/// 机型 → 安全区标准值（竖屏，单位 pt）。
///
/// **为什么需要它**：`view.safeAreaInsets` 由系统实时给出、平时最准，但在这些场景会读到 0：
///   ① 页面极早阶段视图尚未完成布局；② 部分 iPad 分屏 / 老旧系统上安全区上报滞后。
/// 读到 0 就会把「顶栏应留 59pt」错算成 0 → 顶栏贴进状态栏（历史截图：标志被电量图标压住）。
///
/// **取值策略（重要，勿改）**：
///   - **系统值 > 0 一律以系统值为准** —— 横屏、分屏、新机型、未来机型都能自动跟上，无需改代码；
///   - **仅在系统值异常为 0 且处于竖屏时**，才按机型查本表兜底；
///   - 横屏 iPhone 状态栏本就隐藏（系统值 0 是正确的），**不做兜底**，否则会凭空多出留白。
///
/// 数据来源：Apple Human Interface Guidelines 与各机型公开实测值。
enum iOSSafeArea {

    struct Inset {
        /// 状态栏 / 刘海 / 灵动岛预留高度
        let top: CGFloat
        /// Home Indicator 预留高度
        let bottom: CGFloat
    }

    /// 当前硬件标识符，如 "iPhone15,3"（iPhone 14 Pro Max）
    static var machineIdentifier: String {
        #if targetEnvironment(simulator)
        return ProcessInfo().environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "Simulator"
        #else
        var info = utsname()
        uname(&info)
        return Mirror(reflecting: info.machine).children.reduce("") { acc, el in
            guard let v = el.value as? Int8, v != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(v)))
        }
        #endif
    }

    /// 机型对应的中文名（用于设置页/日志核对；未知机型返回标识符本身）
    static var machineDisplayName: String {
        let id = machineIdentifier
        if let n = displayNames[id] { return n }
        if id.hasPrefix("iPhone") { return "iPhone (未知机型 \(id))" }
        if id.hasPrefix("iPad") { return "iPad (未知机型 \(id))" }
        return id
    }

    /// iPhone 全系竖屏标准安全区
    static let iPhone: [String: Inset] = [
        // ── 有 Home 键：顶 20 / 底 0 ──
        "iPhone8,1": Inset(top: 20, bottom: 0),   // 6s
        "iPhone8,2": Inset(top: 20, bottom: 0),   // 6s Plus
        "iPhone8,4": Inset(top: 20, bottom: 0),   // SE 1
        "iPhone9,1": Inset(top: 20, bottom: 0),   // 7
        "iPhone9,2": Inset(top: 20, bottom: 0),   // 7 Plus
        "iPhone9,3": Inset(top: 20, bottom: 0),   // 7
        "iPhone9,4": Inset(top: 20, bottom: 0),   // 7 Plus
        "iPhone10,1": Inset(top: 20, bottom: 0),  // 8
        "iPhone10,2": Inset(top: 20, bottom: 0),  // 8 Plus
        "iPhone10,4": Inset(top: 20, bottom: 0),  // 8
        "iPhone10,5": Inset(top: 20, bottom: 0),  // 8 Plus
        "iPhone12,8": Inset(top: 20, bottom: 0),  // SE 2
        "iPhone14,6": Inset(top: 20, bottom: 0),  // SE 3
        // ── 刘海屏：底 34 ──
        "iPhone10,3": Inset(top: 44, bottom: 34), // X
        "iPhone10,6": Inset(top: 44, bottom: 34), // X
        "iPhone11,2": Inset(top: 44, bottom: 34), // XS
        "iPhone11,4": Inset(top: 44, bottom: 34), // XS Max
        "iPhone11,6": Inset(top: 44, bottom: 34), // XS Max
        "iPhone11,8": Inset(top: 48, bottom: 34), // XR
        "iPhone12,1": Inset(top: 48, bottom: 34), // 11
        "iPhone12,3": Inset(top: 44, bottom: 34), // 11 Pro
        "iPhone12,5": Inset(top: 44, bottom: 34), // 11 Pro Max
        "iPhone13,1": Inset(top: 50, bottom: 34), // 12 mini
        "iPhone13,2": Inset(top: 47, bottom: 34), // 12
        "iPhone13,3": Inset(top: 47, bottom: 34), // 12 Pro
        "iPhone13,4": Inset(top: 47, bottom: 34), // 12 Pro Max
        "iPhone14,2": Inset(top: 47, bottom: 34), // 13 Pro
        "iPhone14,3": Inset(top: 47, bottom: 34), // 13 Pro Max
        "iPhone14,4": Inset(top: 50, bottom: 34), // 13 mini
        "iPhone14,5": Inset(top: 47, bottom: 34), // 13
        "iPhone14,7": Inset(top: 47, bottom: 34), // 14
        "iPhone14,8": Inset(top: 47, bottom: 34), // 14 Plus
        // ── 灵动岛：顶 59（16 Pro 为 62）/ 底 34 ──
        "iPhone15,2": Inset(top: 59, bottom: 34), // 14 Pro
        "iPhone15,3": Inset(top: 59, bottom: 34), // 14 Pro Max
        "iPhone15,4": Inset(top: 59, bottom: 34), // 15
        "iPhone15,5": Inset(top: 59, bottom: 34), // 15 Plus
        "iPhone16,1": Inset(top: 59, bottom: 34), // 15 Pro
        "iPhone16,2": Inset(top: 59, bottom: 34), // 15 Pro Max
        "iPhone17,1": Inset(top: 62, bottom: 34), // 16 Pro
        "iPhone17,2": Inset(top: 62, bottom: 34), // 16 Pro Max
        "iPhone17,3": Inset(top: 59, bottom: 34), // 16
        "iPhone17,4": Inset(top: 59, bottom: 34), // 16 Plus
        "iPhone17,5": Inset(top: 59, bottom: 34), // 16e
    ]

    /// 带 Home Indicator 的 iPad（2018 年 iPad Pro 及之后的全面屏款）
    static let iPadWithIndicator: Set<String> = [
        "iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4", "iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8",
        "iPad8,9", "iPad8,10", "iPad8,11", "iPad8,12",
        "iPad13,1", "iPad13,2", "iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7",
        "iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11", "iPad13,16", "iPad13,17", "iPad13,18", "iPad13,19",
        "iPad14,1", "iPad14,2", "iPad14,3", "iPad14,4", "iPad14,5", "iPad14,6",
        "iPad14,8", "iPad14,9", "iPad14,10", "iPad14,11",
        "iPad16,3", "iPad16,4", "iPad16,5", "iPad16,6",
    ]

    /// 机型标识 → 展示名（用于核对「检测到的是什么机器」）
    static let displayNames: [String: String] = [
        "iPhone14,6": "iPhone SE (3rd gen)",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,8": "iPhone XR",
        "iPhone10,3": "iPhone X", "iPhone10,6": "iPhone X",
        "iPhone12,8": "iPhone SE (2nd gen)",
        "iPad14,1": "iPad mini (6th gen)", "iPad14,2": "iPad mini (6th gen)",
        "iPad16,3": "iPad Pro 11-inch (M4)", "iPad16,4": "iPad Pro 11-inch (M4)",
        "iPad16,5": "iPad Pro 13-inch (M4)", "iPad16,6": "iPad Pro 13-inch (M4)",
        "iPad14,3": "iPad Pro 11-inch (4th gen)", "iPad14,4": "iPad Pro 11-inch (4th gen)",
        "iPad14,5": "iPad Pro 12.9-inch (6th gen)", "iPad14,6": "iPad Pro 12.9-inch (6th gen)",
        "iPad13,18": "iPad (10th gen)", "iPad13,19": "iPad (10th gen)",
        "iPad14,8": "iPad Air 11-inch (M2)", "iPad14,9": "iPad Air 11-inch (M2)",
        "iPad14,10": "iPad Air 13-inch (M2)", "iPad14,11": "iPad Air 13-inch (M2)",
    ]

    /// 按机型给出竖屏标准安全区；未知机型返回 nil
    static func standard() -> Inset? {
        let id = machineIdentifier
        if id.hasPrefix("iPhone") { return iPhone[id] }
        if id.hasPrefix("iPad") {
            // 现代 iPad 竖屏：状态栏 24pt；全面屏款底部另有 20pt Home Indicator
            return Inset(top: 24, bottom: iPadWithIndicator.contains(id) ? 20 : 0)
        }
        return nil
    }

    /// 实际生效的顶部预留：系统值优先，系统值异常为 0 且竖屏时用机型表兜底。
    static func effectiveTop(systemTop: CGFloat, isPortrait: Bool) -> CGFloat {
        if systemTop > 1 { return systemTop }
        guard isPortrait else { return systemTop }
        return standard()?.top ?? systemTop
    }

    /// 实际生效的底部预留：系统值优先，异常为 0 时用机型表兜底。
    static func effectiveBottom(systemBottom: CGFloat) -> CGFloat {
        if systemBottom > 1 { return systemBottom }
        return standard()?.bottom ?? systemBottom
    }

    /// 一行摘要，便于在日志 / 设置页核对"检测到什么机型、取到什么值"
    static func debugSummary(systemTop: CGFloat, systemBottom: CGFloat, isPortrait: Bool) -> String {
        let id = machineIdentifier
        let std = standard()
        let effTop = effectiveTop(systemTop: systemTop, isPortrait: isPortrait)
        let effBottom = effectiveBottom(systemBottom: systemBottom)
        return "device=\(id)(\(machineDisplayName)) portrait=\(isPortrait) "
            + "system=(\(Int(systemTop)),\(Int(systemBottom))) "
            + "standard=\(std.map { "(\(Int($0.top)),\(Int($0.bottom)))" } ?? "nil") "
            + "effective=(\(Int(effTop)),\(Int(effBottom)))"
    }

    /// 设置页自检摘要：只讲"检测到啥机型、标准值是多少"，不掺入运行时系统值
    static func selfCheckSummary() -> String {
        let id = machineIdentifier
        guard let s = standard() else {
            return "\(machineDisplayName)（\(id)）· 未知机型，按系统实时安全区自适应"
        }
        return "\(machineDisplayName)（\(id)）· 标准安全区 顶 \(Int(s.top))pt / 底 \(Int(s.bottom))pt"
    }
}

// MARK: - 2.0 ActivityKit 灵动岛与锁屏实时活动数据模型
#if canImport(ActivityKit)
@available(iOS 16.1, *)
public struct DSHTaskAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var stepText: String
        public var isFinished: Bool
        public var updatedAt: Date
        
        public init(stepText: String, isFinished: Bool, updatedAt: Date = Date()) {
            self.stepText = stepText
            self.isFinished = isFinished
            self.updatedAt = updatedAt
        }
    }
    
    public var sessionTitle: String
    
    public init(sessionTitle: String) {
        self.sessionTitle = sessionTitle
    }
}
#endif

