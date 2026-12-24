import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

struct RecordingScreen: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let points: CGSize
    let scale: CGFloat
    @MainActor init?(_ screen: NSScreen) {
        guard let id = screen.recordingID else { return nil }
        self.id = id
        name = screen.localizedName
        points = screen.frame.size
        scale = screen.backingScaleFactor
    }
}

@MainActor final class RecordingControl: NSObject, ObservableObject, NSWindowDelegate {
    private let defaults: UserDefaults
    private let prefs: Preferences
    private let keys: HotKeys
    @Published var options: RecordingOptions {
        didSet { defaults.set(try? JSONEncoder().encode(options),forKey:RecordingOptions.key) }
    }
    @Published var sound = RecordingSound()
    @Published private(set) var last: RecordingResult?
    @Published private(set) var paneHeight = RecordingLayout.height(hasMovie:false)
    @Published private(set) var screens: [RecordingScreen] = []
    @Published var displayID: CGDirectDisplayID = 0
    @Published private(set) var phase: RecordingPhase = .idle {
        didSet { if phase != oldValue { changed?() } }
    }
    private var preparation: Task<Void,Never>?
    private var session: RecordingSession?
    private var sourceDisplay: RecordingScreen?
    private var sourceWindow: CGWindowID?
    private var windowCheck: Task<Void,Never>?
    private let selection = RecordingSelection()
    private let countdown = RecordingCountdown()
    private var window: NSWindow?
    private var terminating = false
    var willStart: (() -> Bool)?
    var changed: (() -> Void)?
    var access: ((Bool) -> Void)?
    var saved: ((RecordingResult) -> Void)?
    var busy: Bool { phase != .idle }
    var visible: Bool { window?.isVisible == true }
    var duration: TimeInterval { session?.elapsed ?? 0 }
    var title: String { phase.title(elapsed:duration) }

    init(defaults: UserDefaults, prefs: Preferences, keys: HotKeys) {
        self.defaults = defaults
        self.prefs = prefs
        self.keys = keys
        options = RecordingOptions.load(defaults)
        super.init()
        refresh()
    }

    func refresh() {
        screens = NSScreen.screens.compactMap { RecordingScreen($0) }
        if let sourceDisplay, !screens.contains(sourceDisplay) {
            interrupt("显示器配置已改变，录制已停止。")
        } else if phase == .selecting { selection.cancelIfReconfigured() }
        if visible && !busy { _ = prepareWindow() }
        if !screens.contains(where:{ $0.id == displayID }) {
            displayID = NSScreen.main?.recordingID ?? screens.first?.id ?? 0
        }
    }

    func present() {
        guard !busy, !terminating else { return }
        refresh()
        if let file = last?.primary, !FileManager.default.fileExists(atPath:file.path) { last = nil }
        let box = prepareWindow()
        NSApp.activate()
        if box.isMiniaturized { box.deminiaturize(nil) }
        box.makeKeyAndOrderFront(nil)
    }

    // An unconstrained ScrollView can report zero as its minimum height.
    // Use an explicit AppKit content rect on creation AND when reopening.
    func prepareWindow(availableHeight: CGFloat? = nil) -> NSWindow {
        let screen = window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x:0,y:0,width:1024,height:768)
        paneHeight = RecordingLayout.fittingHeight(hasMovie:last?.primary != nil,
                                                   visibleHeight:availableHeight ?? visible.height)
        let size = NSSize(width:RecordingLayout.width,height:paneHeight)
        let box: NSWindow
        if let existing = window {
            box = existing
            box.setContentSize(size)
        } else {
            let host = NSHostingController(rootView:RecordingPane(control:self,prefs:prefs,keys:keys))
            host.sizingOptions = []
            box = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable],
                           backing:.buffered,defer:false)
            box.contentViewController = host
            box.setContentSize(size)
            box.title = "Better Cut · 录屏"
            box.isReleasedWhenClosed = false
            box.titlebarAppearsTransparent = true
            box.titlebarSeparatorStyle = .none
            box.delegate = self
            box.center()
            window = box
        }
        var frame = box.frame
        frame.origin.x = max(visible.minX,min(frame.minX,visible.maxX-frame.width))
        frame.origin.y = max(visible.minY,min(frame.minY,visible.maxY-frame.height))
        if box.frame != frame { box.setFrame(frame,display:true) }
        box.contentView?.layoutSubtreeIfNeeded()
        return box
    }

    func windowWillClose(_ notification: Notification) {
        if phase.cancellable { cancel(reopen:false) }
        if !busy { sound = RecordingSound() }
    }

    func hide() {
        if !busy { sound = RecordingSound() }
        window?.orderOut(nil)
    }

    func begin() {
        guard !busy, !terminating, willStart?() == true else { return }
        if options.area == .region {
            // Intercept the next click in this event cycle. Waiting for disk
            // or ScreenCaptureKit first leaves the Apple menu exposed.
            phase = .selecting
            do {
                try selection.present(windows:nil) { [weak self] choice in
                    guard let self, self.phase == .selecting else { return }
                    guard let choice else { self.cancel(reopen:NSApp.isActive); return }
                    self.requestSource(for:choice)
                }
                hide()
            } catch { fail(error) }
        } else {
            requestSource(for:options.area == .screen ? .display(displayID,nil) : nil)
        }
    }

    private func requestSource(for choice: RecordingChoice?) {
        let options = options, sound = sound, folder = prefs.folder
        phase = .preparing
        preparation = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                if sound.microphone { try await Self.authorizeMicrophone() }
                try Task.checkCancellation()
                let files = try await Task.detached(priority:.userInitiated) {
                    try RecordingFiles(folder:folder)
                }.value
                try Task.checkCancellation()
                let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
                try Task.checkCancellation()
                self.access?(true)
                if let choice {
                    self.hide()
                    self.prepare(choice,content:content,options:options,sound:sound,files:files)
                } else {
                    let panelNumber = self.window?.windowNumber
                    let candidates = content.windows.filter { Int($0.windowID) != panelNumber }
                    self.phase = .selecting
                    try self.selection.present(windows:candidates) { [weak self] choice in
                        guard let self, self.phase == .selecting else { return }
                        guard let choice else { self.cancel(reopen:NSApp.isActive); return }
                        self.prepare(choice,content:content,options:options,sound:sound,files:files)
                    }
                    self.hide()
                }
            } catch {
                if !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private static func authorizeMicrophone() async throws {
        var status = AVCaptureDevice.authorizationStatus(for:.audio)
        if status == .notDetermined {
            let allowed = await AVCaptureDevice.requestAccess(for:.audio)
            status = allowed ? .authorized : .denied
        }
        guard status == .authorized else { throw RecordingError.microphoneDenied }
        guard AVCaptureDevice.default(for:.audio) != nil else { throw RecordingError.microphone }
    }

    func prepare(_ choice: RecordingChoice, content: SCShareableContent, options: RecordingOptions,
                         sound: RecordingSound, files: RecordingFiles) {
        guard phase == .selecting || phase == .preparing || phase == .idle else { return }
        phase = .preparing
        preparation = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let target = try choice.resolve(in:content)
                let config = try target.configuration(options:options,sound:sound)
                let screen: NSScreen?
                if let id = target.displayID {
                    screen = NSScreen.screens.first { $0.recordingID == id }
                    self.sourceDisplay = self.screens.first { $0.id == id }
                } else {
                    screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                    self.sourceWindow = target.windowID
                }
                guard let screen else { throw RecordingError.target }
                if options.delay > 0 {
                    for count in (1...options.delay).reversed() {
                        self.phase = .countdown(count)
                        self.countdown.show(count,on:screen,sound:sound) { [weak self] in self?.cancel() }
                        try await Task.sleep(for:.seconds(1))
                    }
                }
                self.countdown.hide()
                self.phase = .preparing
                try await Task.sleep(for:.milliseconds(150))
                if let win = target.windowID, !Self.windowExists(win) { throw RecordingError.target }
                if let id = target.displayID, CGDisplayIsActive(id) == 0 { throw RecordingError.target }
                let session = RecordingSession(files:files) { url in
                    if let win = target.windowID, !Self.windowExists(win) { throw RecordingError.target }
                    if #available(macOS 15.0, *) {
                        return SystemRecordingClip(target:target,configuration:config,file:url)
                    }
                    return try CompatibilityRecordingClip(target:target,configuration:config,file:url)
                }
                session.onChange = { [weak self] phase in self?.phase = phase }
                session.onCompletion = { [weak self] result in self?.finish(result) }
                self.session = session
                self.preparation = nil
                self.watchWindow()
                session.start()
            } catch {
                if !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private static func windowExists(_ id: CGWindowID) -> Bool {
        guard let entries = CGWindowListCopyWindowInfo([.optionIncludingWindow],id) as? [[String:Any]]
        else { return false }
        return entries.contains { $0[kCGWindowNumber as String] as? CGWindowID == id }
    }

    private func watchWindow() {
        guard let id = sourceWindow else { return }
        windowCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
                guard self?.sourceWindow == id else { return }
                if !Self.windowExists(id) {
                    self?.stop()
                    return
                }
            }
        }
    }

    func stop() {
        if phase.cancellable { cancel() }
        else { session?.stop() }
    }
    func pauseOrResume() { session?.pauseOrResume() }

    private func cancel(reopen: Bool = true) {
        guard phase.cancellable else { return }
        preparation?.cancel()
        selection.hide()
        countdown.hide()
        clear()
        if reopen { present() }
    }

    func interrupt(_ reason: String) {
        if phase.cancellable { cancel(reopen:false) }
        else { session?.stop(reason:reason) }
    }

    // Keep the main run loop alive while the recording is being finalized.
    func shouldQuit() -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        terminating = true
        if phase.cancellable {
            cancel(reopen:false)
            return .terminateNow
        }
        session?.stop()
        return .terminateLater
    }

    private func clear() {
        sourceDisplay = nil
        sourceWindow = nil
        windowCheck?.cancel()
        windowCheck = nil
        session = nil
        preparation = nil
        phase = .idle
    }

    private func finish(_ result: RecordingResult) {
        clear()
        if result.primary != nil { last = result }
        sound = RecordingSound()
        if let warning = result.warning {
            let alert = NSAlert()
            alert.messageText = result.files.isEmpty ? "录屏未完成" : "请检查已保留的录屏"
            alert.informativeText = warning
            if !result.files.isEmpty { alert.addButton(withTitle:"在访达中显示") }
            alert.addButton(withTitle:"好")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn, !result.files.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(result.files)
            }
        } else if !terminating { saved?(result) }
        if terminating { NSApp.reply(toApplicationShouldTerminate:true) }
    }

    private func fail(_ error: Error) {
        selection.hide()
        countdown.hide()
        clear()
        present()
        let detail = error as NSError
        if detail.domain == SCStreamError.errorDomain, detail.code == SCStreamError.Code.userDeclined.rawValue {
            access?(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "无法开始录屏"
        alert.informativeText = error.localizedDescription
        if let error = error as? RecordingError, case .microphoneDenied = error {
            alert.addButton(withTitle:"打开麦克风设置")
            alert.addButton(withTitle:"取消")
            if alert.runModal() == .alertFirstButtonReturn,
               let link = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(link)
            }
        } else {
            alert.addButton(withTitle:"好")
            alert.runModal()
        }
    }
}
