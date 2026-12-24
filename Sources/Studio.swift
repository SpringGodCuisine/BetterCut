import AppKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Studio: NSObject, NSApplicationDelegate, ObservableObject {
    let prefs: Preferences
    let login: LoginItem
    let displays = DisplayControl(backend:MacDisplayBackend())
    private var displayWindow: DisplayWindow?
    private var displayRefresh: Task<Void,Never>?
    let keys: HotKeys
    let recorder: RecordingControl
    private var movieClock: Task<Void,Never>?
    let example: Shot
    let logo: NSImage
    let preview = Preview()
    @Published var recent = History()
    @Published var delay = 0
    @Published var feedback: Feedback?
    @Published var permitted = false
    @Published private(set) var checkingAccess = false
    @Published private(set) var verifiedByKit = false
    private var previousPreflight = false
    @Published private(set) var shotHeight: CGFloat = 143

    private var status: NSStatusItem!
    private let popover = NSPopover()
    private var settings: NSWindow?
    private var pins: [UUID:PinnedCut] = [:]
    private var editors: [UUID:CutEditor] = [:]
    private var countdown: Task<Void,Never>?
    private var capture: CaptureProcess?
    private let stillSelection = RecordingSelection()
    private var feedbackTask: Task<Void,Never>?
    private var pendingExport = 0
    private var recognizing = false

    init(defaults: UserDefaults = .standard, resources: URL = Bundle.main.resourceURL!, login: LoginItem? = nil) throws {
        self.login = login ?? LoginItem()
        self.prefs = Preferences(defaults:defaults)
        self.keys = HotKeys(defaults:defaults)
        self.recorder = RecordingControl(defaults:defaults,prefs:prefs,keys:keys)
        self.example = try Shot(png:Data(contentsOf:resources.appendingPathComponent("Sample.png")))
        self.logo = NSImage(contentsOf:resources.appendingPathComponent("Logo.png")) ?? NSImage()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureMenu()
        configureRecording()
        NotificationCenter.default.addObserver(self,selector:#selector(screensChanged),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(buttonClicked)
        status.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        restoreIcon()
        popover.animates = false
        popover.behavior = .transient
        keys.start { [weak self] in self?.startCapture($0) }
        let controller = NSHostingController(rootView:Dashboard(studio:self,keys:keys,prefs:prefs))
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        // Show where the controls live at first launch. Don't request capture access here.
        if !UserDefaults.standard.bool(forKey:"didShowDashboard") || !keys.conflicts.isEmpty {
            UserDefaults.standard.set(true,forKey:"didShowDashboard")
            DispatchQueue.main.asyncAfter(deadline:.now()+0.32) { [weak self] in self?.showDashboard() }
        }
    }

    private func configureMenu() {
        let menu = NSMenu()
        func submenu(_ title:String) -> NSMenu {
            let item = NSMenuItem()
            let child = NSMenu(title:title)
            item.submenu = child
            menu.addItem(item)
            return child
        }
        let appMenu = submenu("Better Cut")
        appMenu.addItem(withTitle:"录屏…",action:#selector(recordAction),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"显示器…",action:#selector(openDisplays),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"设置…",action:#selector(openSettings),keyEquivalent:",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"退出 Better Cut",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = submenu("编辑")
        for (title,action,key) in [("撤销","undo:","z"), ("重做","redo:","Z"), ("剪切","cut:","x"),
                                   ("复制","copy:","c"), ("粘贴","paste:","v"), ("全选","selectAll:","a")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let windows = submenu("窗口")
        windows.addItem(withTitle:"关闭",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        NSApp.mainMenu = menu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { refreshPermission() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        recorder.shouldQuit()
    }
    func applicationWillTerminate(_ notification: Notification) {
        movieClock?.cancel()
        countdown?.cancel()
        stillSelection.cancel()
        capture?.cancel()
        displayRefresh?.cancel()
        displays.revert()
        keys.stop()
    }

    private func restoreIcon() {
        if recorder.busy { updateRecordingIcon(); return }
        guard let button = status?.button else { return }
        button.contentTintColor = nil
        button.font = NSFont.menuBarFont(ofSize:0)
        let image = NSImage(systemSymbolName:"viewfinder",accessibilityDescription:"Better Cut")?
            .withSymbolConfiguration(.init(pointSize:16,weight:.semibold))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = "Better Cut"
    }

    @objc private func buttonClicked() {
        if recorder.busy {
            if NSApp.currentEvent?.type == .rightMouseUp { recordingMenu() }
            else { recorder.stop() }
            return
        }
        if countdown != nil || capture != nil {
            countdown?.cancel()
            stillSelection.cancel()
            capture?.cancel()
            return
        }
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover.close()
            let quick = NSMenu()
            quick.addItem(withTitle:"录屏…",action:#selector(recordAction),keyEquivalent:"").target = self
            quick.addItem(withTitle:"显示器…",action:#selector(openDisplays),keyEquivalent:"").target = self
            quick.addItem(withTitle:"设置…",action:#selector(openSettings),keyEquivalent:",").target = self
            if !pins.isEmpty {
                quick.addItem(withTitle:"关闭所有贴图",action:#selector(closePins),keyEquivalent:"").target = self
            }
            quick.addItem(.separator())
            quick.addItem(withTitle:"退出 Better Cut",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
            if let button = status.button { quick.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.maxY+4),in:button) }
        } else if popover.isShown { popover.close() }
        else { showDashboard() }
    }

    func showDashboard() {
        if recorder.busy { recordingMenu(); return }
        guard let button = status?.button, !popover.isShown else { return }
        refreshPermission()
        displays.refresh()
        preview.hide()
        // Leave room for the status bar, popover arrow and Dock on small modes.
        let available = button.window?.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 780
        let thumb = max(42,min(143,available-421))
        if shotHeight != thumb {
            shotHeight = thumb
            popover.contentSize = NSSize(width:364,height:394+thumb)
        }
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func screensChanged() {
        displayRefresh?.cancel()
        displayRefresh = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            self?.displays.refresh()
            self?.recorder.refresh()
            self?.stillSelection.cancelIfReconfigured()
            self?.displayWindow?.fit()
        }
    }

    @objc func openDisplays() {
        guard !recorder.busy else { return }
        popover.close()
        preview.hide()
        if displayWindow == nil { displayWindow = DisplayWindow(control:displays,image:example.preview) }
        displayWindow?.present()
    }

    @objc func openSettings() {
        guard !recorder.busy else { return }
        popover.close()
        login.refresh()
        refreshPermission()
        if settings == nil {
            let host = NSHostingController(rootView:SettingsPane(studio:self,keys:keys,prefs:prefs))
            let win = NSWindow(contentViewController:host)
            win.title = "Better Cut 设置"
            win.styleMask = [.titled,.closable,.miniaturizable]
            win.isReleasedWhenClosed = false
            win.center()
            settings = win
        }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    func openFolder() {
        popover.close()
        do {
            try SaveLocation.checkDirectory(prefs.folder)
            if !NSWorkspace.shared.open(prefs.folder) { openSettings() }
        } catch { openSettings() }
    }

    private func refreshPermission() {
        // Never trigger a system consent prompt just by opening the menu.
        let allowed = CGPreflightScreenCaptureAccess()
        if previousPreflight && !allowed { verifiedByKit = false }
        previousPreflight = allowed
        permitted = allowed || verifiedByKit
    }

    // Only invoked on an explicit authorization or capture action. Some systems
    // return a stale preflight answer after the user changes the permission.
    // ScreenCaptureKit can check actual display access without capturing a frame.
    private func checkAccess(verify: Bool = false, _ allowed: @escaping () -> Void) {
        guard !checkingAccess else { return }
        if !verify && CGPreflightScreenCaptureAccess() {
            permitted = true
            allowed()
            return
        }
        checkingAccess = true
        Task {
            defer { checkingAccess = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
                verifiedByKit = !content.displays.isEmpty
                permitted = verifiedByKit
                if permitted { allowed() } else { report(RecordingError.target) }
            } catch {
                verifiedByKit = false
                permitted = false
                let cause = error as NSError
                if cause.domain == SCStreamError.errorDomain, cause.code == SCStreamError.Code.userDeclined.rawValue {
                    permissionHelp()
                } else { report(error) }
            }
        }
    }

    func authorize() {
        popover.close()
        checkAccess(verify:true) { [weak self] in self?.notice(Feedback(message:"已验证截屏和录屏权限")) }
    }
    private func permissionHelp() {
        let info = NSAlert()
        info.messageText = "Better Cut 尚未获得当前版本的录屏权限"
        info.informativeText = "请在「系统设置 → 隐私与安全 → 录屏与系统录音」中允许 Better Cut，并按提示退出重开。若开关已打开但仍无法截屏，请移除原来的 Better Cut 条目，再添加个人「应用程序」文件夹中的当前版本。"
        info.addButton(withTitle:"打开系统设置")
        info.addButton(withTitle:"稍后")
        NSApp.activate()
        if info.runModal() == .alertFirstButtonReturn,
           let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func startCapture(_ mode: CutCommand) {
        if mode == .record { recordAction(); return }
        guard !recorder.busy || recorder.phase == .recording || recorder.phase == .paused else { return }
        if displays.confirming { displayWindow?.present(); return }
        guard countdown == nil, capture == nil, NSApp.modalWindow == nil else { return }
        let needsSettle = popover.isShown || settings?.isVisible == true || recorder.visible
        recorder.hide()
        popover.close()
        settings?.orderOut(nil)
        preview.hide()
        checkAccess { [weak self] in self?.performCapture(mode,needsSettle:needsSettle) }
    }

    private func performCapture(_ mode: CutCommand, needsSettle: Bool) {
        guard !displays.confirming, countdown == nil, capture == nil else { return }
        let seconds = delay
        delay = 0
        countdown = Task { [weak self] in
            guard let self else { return }
            defer { self.countdown = nil; self.capture = nil; self.restoreIcon() }
            do {
                if seconds > 0 {
                    for n in (1...seconds).reversed() {
                        if !recorder.busy {
                            status.button?.imagePosition = .imageLeading
                            status.button?.title = " \(n)"
                            status.button?.toolTip = "点按取消截屏"
                        }
                        try await Task.sleep(for:.seconds(1))
                    }
                    restoreIcon()
                }
                let region: CGRect?
                if mode == .region {
                    region = try await stillSelection.chooseScreenshot()
                    try Task.checkCancellation()
                } else { region = nil }
                let target: CutCommand = mode == .region && region == nil ? .window : mode
                if mode == .region || needsSettle || seconds > 0 { try await Task.sleep(for:.milliseconds(110)) }
                else { try await Task.sleep(for:.milliseconds(34)) }
                let job = CaptureProcess()
                self.capture = job
                let shadows = prefs.showShadows
                let shot = try await Task.detached(priority:.userInitiated) {
                    try job.capture(target,shadows:shadows,region:region)
                }.value
                try Task.checkCancellation()
                if let shot { self.receive(shot) }
            } catch is CancellationError {
                // Escape/cancel keeps the previous clipboard intact.
            } catch {
                self.verifiedByKit = false
                self.refreshPermission()
                if !self.permitted { self.permissionHelp() }
                else { self.report(error) }
            }
        }
    }

    private func receive(_ shot:Shot) {
        if prefs.keepRecent { recent.append(shot) }
        var message = "截屏完成"
        var copyError: Error?
        if prefs.autoCopy {
            do { try shot.copy(); message = "已复制到剪贴板" }
            catch { copyError = error }
        }
        if (prefs.showPreview && recorder.phase != .recording) || copyError != nil || (!prefs.keepRecent && !prefs.autoCopy && !prefs.autoSave) {
            showPreview(shot,message:message)
        }
        if prefs.autoSave { save(shot,automatic:true) }
        if let error = copyError { report(error) }
    }

    private func showPreview(_ shot: Shot, message: String) {
        preview.show(Feedback(message:message),shot:shot) { [weak self] in self?.run($0,with:shot) }
    }

    func clearRecent() { recent = History(); preview.hide() }

    func run(_ command:CutAction, with shot:Shot) {
        do {
            switch command {
            case .copy:
                try shot.copy()
                notice(Feedback(message:"已复制到剪贴板"))
            case .save: save(shot)
            case .text: recognize(shot)
            case .edit:
                let image = try shot.original()
                popover.close()
                preview.hide()
                let id = UUID()
                let captured = shot.isScreenCapture
                let editor = CutEditor(image:image,onCopy:{ [weak self] in self?.export($0,copy:true,captured:captured) },
                    onSave:{ [weak self] in self?.export($0,copy:false,captured:captured) },
                    onClose:{ [weak self] in self?.editors.removeValue(forKey:id) })
                editors[id] = editor
                editor.present()
            case .pin:
                let image = try shot.original()
                popover.close()
                preview.hide()
                let id = UUID()
                let pin = PinnedCut(image:image,onCopy:{ [weak self] in self?.run(.copy,with:shot) },
                    onSave:{ [weak self] in self?.run(.save,with:shot) },
                    onEdit:{ [weak self] in self?.run(.edit,with:shot) },
                    onClose:{ [weak self] in self?.pins.removeValue(forKey:id) })
                pins[id] = pin
                pin.present()
            }
        } catch { report(error) }
    }

    @objc private func closePins() {
        for pin in Array(pins.values) { pin.close() }
    }

    private func export(_ image:CGImage, copy:Bool, captured:Bool) {
        if copy { pendingExport += 1 }
        let token = pendingExport
        let lastChange = NSPasteboard.general.changeCount
        Task {
            do {
                let shot = try await Task.detached(priority:.userInitiated) { try Shot(image:image,isScreenCapture:captured) }.value
                if prefs.keepRecent && recent.current?.png != shot.png { recent.append(shot) }
                if copy {
                    guard token == pendingExport, NSPasteboard.general.changeCount == lastChange else { return }
                    run(.copy,with:shot)
                } else { save(shot) }
            } catch { report(error) }
        }
    }

    private func save(_ shot: Shot, automatic: Bool = false) {
        let folder = prefs.folder
        Task {
            do {
                let url = try await Task.detached(priority:.userInitiated) { try shot.save(in:folder) }.value
                if !automatic { notice(Feedback(message:"已保存到「\(FileManager.default.displayName(atPath:folder.path))」",file:url)) }
            } catch {
                if !prefs.keepRecent { showPreview(shot,message:"未保存，请重新选择文件夹") }
                let info = NSAlert()
                info.messageText = "无法保存到指定文件夹"
                info.informativeText = error.localizedDescription
                info.addButton(withTitle:"选择其他文件夹…")
                info.addButton(withTitle:"取消")
                NSApp.activate()
                if info.runModal() == .alertFirstButtonReturn {
                    let dialog = NSSavePanel()
                    dialog.allowedContentTypes = [.png]
                    dialog.nameFieldStringValue = "Better Cut.png"
                    if dialog.runModal() == .OK, let url = dialog.url {
                        do { try shot.write(to:url,options:.atomic); notice(Feedback(message:"已保存",file:url)) }
                        catch { report(error) }
                    }
                }
            }
        }
    }
    private func recognize(_ shot:Shot) {
        guard !recognizing else { return }
        recognizing = true
        let change = NSPasteboard.general.changeCount
        notice(Feedback(message:"正在识别文字…",symbol:"text.viewfinder"))
        Task {
            defer { recognizing = false }
            do {
                let words = try await Task.detached(priority:.userInitiated) { try shot.text() }.value
                let board = NSPasteboard.general
                guard board.changeCount == change else {
                    notice(Feedback(message:"剪贴板有新内容，请重新提取",symbol:"info.circle"))
                    return
                }
                board.clearContents()
                guard board.setString(words,forType:.string) else { throw CutError.clipboard }
                notice(Feedback(message:"已复制 \(words.count) 个字符"))
            } catch { report(error) }
        }
    }
    func importFile() {
        popover.close()
        let dialog = NSOpenPanel()
        dialog.title = "打开图片"
        dialog.allowedContentTypes = [.image]
        dialog.prompt = "打开"
        dialog.allowsMultipleSelection = false
        NSApp.activate()
        guard dialog.runModal() == .OK, let file = dialog.url else { return }
        load(captured:Shot.hasCaptureTag(file)) { try Data(contentsOf:file,options:.mappedIfSafe) }
    }
    func pasteImage() {
        let board = NSPasteboard.general
        guard let data = board.data(forType:.png) ?? board.data(forType:.tiff) else { report(CutError.noImage); return }
        load { data }
    }
    func drop(_ provider:NSItemProvider) {
        provider.loadDataRepresentation(forTypeIdentifier:UTType.image.identifier) { [weak self] data,error in
            Task { @MainActor in
                guard let data else { self?.report(error ?? CutError.invalidImage); return }
                self?.load { data }
            }
        }
    }
    private func load(captured:Bool = false, _ data:@escaping @Sendable () throws -> Data) {
        Task {
            do {
                let shot = try await Task.detached(priority:.userInitiated) { try Shot.open(data(),isScreenCapture:captured) }.value
                if prefs.keepRecent {
                    recent.append(shot)
                    showDashboard()
                } else {
                    run(.edit,with:shot)
                }
            } catch { report(error) }
        }
    }

    private func notice(_ result: Feedback) {
        if popover.isShown {
            feedbackTask?.cancel()
            feedback = result
            feedbackTask = Task { [weak self] in
                try? await Task.sleep(for:.seconds(3))
                if !Task.isCancelled { self?.feedback = nil }
            }
        } else { preview.show(result) }
    }

    private func report(_ error: Error) {
        let info = NSAlert()
        info.messageText = "Better Cut"
        info.informativeText = error.localizedDescription
        info.addButton(withTitle:"好")
        NSApp.activate()
        info.runModal()
    }
}

extension Studio {
    private func configureRecording() {
        recorder.willStart = { [weak self] in
            guard let self, !self.checkingAccess, self.capture == nil, self.countdown == nil else { return false }
            if self.displays.confirming { self.displayWindow?.present(); return false }
            self.popover.close()
            self.settings?.orderOut(nil)
            self.displayWindow?.window?.orderOut(nil)
            self.preview.hide()
            return true
        }
        recorder.changed = { [weak self] in self?.recordingChanged() }
        recorder.access = { [weak self] allowed in
            self?.verifiedByKit = allowed
            self?.permitted = allowed
            if !allowed { self?.permissionHelp() }
        }
        recorder.saved = { [weak self] result in
            guard let file = result.primary else { return }
            let clock = RecordingClock.label(result.duration)
            self?.notice(Feedback(message:"录屏已保存 · \(clock)",symbol:"film",file:file))
        }
        for event in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(recordingInterrupted),
                                                              name:event,object:nil)
        }
    }

    @objc private func recordingInterrupted() {
        stillSelection.cancel()
        recorder.interrupt("屏幕休眠或用户切换，录制已停止。")
    }

    @objc func recordAction() {
        if recorder.busy { recorder.stop(); return }
        guard countdown == nil, capture == nil, !checkingAccess, NSApp.modalWindow == nil else { return }
        if displays.confirming { displayWindow?.present(); return }
        popover.close()
        preview.hide()
        recorder.present()
    }

    private func recordingChanged() {
        movieClock?.cancel()
        movieClock = nil
        guard recorder.busy else { restoreIcon(); return }
        updateRecordingIcon()
        if recorder.phase == .recording {
            movieClock = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                    guard let self, self.recorder.phase == .recording else { return }
                    let label = " " + self.recorder.title
                    if self.status.button?.title != label { self.status.button?.title = label }
                }
            }
        }
    }

    private func updateRecordingIcon() {
        guard let button = status?.button else { return }
        let phase = recorder.phase
        let paused = phase == .paused || phase == .pausing
        let finishing = phase == .saving || phase == .stopping
        let icon = finishing ? "arrow.down.circle.fill" : phase.cancellable ? "xmark.circle.fill" :
                    paused ? "pause.circle.fill" : "stop.circle.fill"
        let action = finishing ? recorder.title : phase.cancellable ? "点按取消录屏" :
                    paused ? "录屏已暂停，点按停止并保存，右键继续" : "点按停止并保存录屏，右键暂停"
        button.image = NSImage(systemSymbolName:icon,accessibilityDescription:action)?
            .withSymbolConfiguration(.init(pointSize:16,weight:.bold))
        button.image?.isTemplate = true
        button.contentTintColor = paused ? .systemOrange : finishing ? .labelColor : .systemRed
        button.font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.semibold)
        button.imagePosition = .imageLeading
        button.title = " " + recorder.title
        button.toolTip = action
    }

    @objc private func pauseMovie() { recorder.pauseOrResume() }

    private func recordingMenu() {
        guard let button = status?.button else { return }
        let menu = NSMenu()
        let phase = recorder.phase
        let info = phase == .paused ? "已暂停" : phase == .recording ? "正在录制" : "录屏"
        menu.addItem(withTitle:"\(info) · \(recorder.title) · \(recorder.sound.label)",action:nil,keyEquivalent:"")
        if phase == .saving || phase == .stopping {
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.maxY+4),in:button)
            return
        }
        menu.addItem(.separator())
        if phase == .recording || phase == .paused {
            let item = menu.addItem(withTitle:phase == .recording ? "暂停录制" : "继续录制",
                                    action:#selector(pauseMovie),keyEquivalent:"")
            item.target = self
            item.image = NSImage(systemSymbolName:phase == .recording ? "pause.fill" : "play.fill",accessibilityDescription:nil)
        }
        let stop = menu.addItem(withTitle:phase.cancellable ? "取消录屏" : "停止并保存",
                                action:#selector(stopMovie),keyEquivalent:"")
        stop.image = NSImage(systemSymbolName:phase.cancellable ? "xmark" : "stop.fill",accessibilityDescription:nil)
        stop.target = self
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.maxY+4),in:button)
    }

    @objc private func stopMovie() { recorder.stop() }
}
