import AppKit
import SwiftUI
import Combine

/// 可以成为 key window 的无边框面板（borderless NSPanel 默认不能成为 key，
/// 不子类化的话滑块交互和 Esc 关闭会不正常）。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []
    private var signalSources: [DispatchSourceSignal] = []

    private lazy var panel: NSPanel = {
        let panel = KeyablePanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentViewController = NSHostingController(rootView: PanelView(model: model))
        return panel
    }()

    private lazy var model = PanelModel()

    private var eventMonitors: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 先清理上次异常退出可能遗留的聚合设备，再初始化面板
        AudioDeviceManager.shared.cleanupStaleAggregates()
        _ = model
        installSignalHandlers()
        observeRunningState()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = statusImage(running: false)
            button.toolTip = "MultiOut 多设备同播"
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        // 隐藏调试入口：./MultiOut --debug-show 启动后自动弹出面板，便于截图验证位置
        if CommandLine.arguments.contains("--debug-show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showPanel()
            }
        }
    }

    private func observeRunningState() {
        model.$isRunning
            .receive(on: RunLoop.main)
            .sink { [weak self] running in
                guard let self, let button = self.statusItem?.button else { return }
                button.image = self.statusImage(running: running)
                button.toolTip = running
                    ? "MultiOut 多设备同播 · 同播中（点击管理）"
                    : "MultiOut 多设备同播"
            }
            .store(in: &cancellables)
    }

    private func statusImage(running: Bool) -> NSImage? {
        let image = NSImage(systemSymbolName: running ? "hifispeaker.2.fill" : "hifispeaker.2",
                            accessibilityDescription: "MultiOut 多设备同播")
        image?.isTemplate = true
        return image
    }

    // MARK: - 面板

    @objc private func togglePanel(_ sender: AnyObject?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
            return
        }
        if panel.isVisible { hidePanel() } else { showPanel() }
    }

    /// 右键菜单：系统输出被意外占用时，给用户一个不用打开面板的兜底入口
    private func showMenu() {
        hidePanel()
        let menu = NSMenu()
        menu.addItem(withTitle: model.isRunning ? "关闭同播" : "开启同播",
                     action: #selector(menuToggle), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "显示面板…", action: #selector(menuShowPanel), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 MultiOut", action: #selector(menuQuit), keyEquivalent: "q").target = self
        if let button = statusItem?.button {
            menu.popUp(positioning: nil,
                       at: NSPoint(x: 0, y: button.bounds.height + 4),
                       in: button)
        }
    }

    @objc private func menuToggle() { model.startStop() }
    @objc private func menuShowPanel() { showPanel() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    private func showPanel() {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        model.refresh()

        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero

        let fitting = panel.contentViewController?.view.fittingSize ?? NSSize(width: 380, height: 240)
        let anchorY = buttonFrame.minY - 6
        // 纵向也要留出边界：设备特别多时，宁可压缩高度也不要把面板顶到屏幕外
        let availableHeight = visible.height > 0 ? max(180, anchorY - visible.minY - 12) : fitting.height
        let contentSize = NSSize(width: fitting.width, height: min(fitting.height, availableHeight))
        panel.setContentSize(contentSize)

        var originX = buttonFrame.midX - contentSize.width / 2
        if visible.width > 0 {
            originX = min(max(originX, visible.minX + 4), visible.maxX - contentSize.width - 4)
        }
        // 面板顶边固定在菜单栏图标底边之下，永远不会盖住菜单栏
        panel.setFrameTopLeftPoint(NSPoint(x: originX, y: anchorY))
        panel.makeKeyAndOrderFront(nil)
        installMonitorsIfNeeded()
    }

    private func hidePanel() {
        panel.orderOut(nil)
        removeMonitors()
    }

    private func installMonitorsIfNeeded() {
        guard eventMonitors.isEmpty else { return }
        // 点击面板外任意位置关闭
        eventMonitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hidePanel()
        } as Any)
        eventMonitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            // 状态栏图标上的点击交给按钮自己的 action 处理开关，这里跳过避免“关了又开”
            let isStatusBarClick = event.window === self.statusItem?.button?.window
            if !isStatusBarClick && event.window !== self.panel {
                self.hidePanel()
            }
            return event
        } as Any)
        // Esc 关闭
        eventMonitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, event.keyCode == 53 else { return event }
            self.hidePanel()
            return nil
        } as Any)
    }

    private func removeMonitors() {
        eventMonitors.forEach { NSEvent.removeMonitor($0) }
        eventMonitors.removeAll()
    }

    // MARK: - 生命周期

    /// 被 kill / 注销 / 终端 Ctrl-C 时尽量把系统输出还回去；
    /// SIGKILL 无法拦截，那种情况靠下次启动时的残留清理兜底。
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.model.shutdown()
                self?.removeMonitors()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeMonitors()
        model.shutdown()
    }
}
