import AppKit
import SwiftUI
import ScreenCaptureKit

extension NSScreen {
    var recordingID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum RecordingChoice: Equatable {
    case display(CGDirectDisplayID, CGRect?)
    case window(CGWindowID)

    // Flipped, display-local points match SCStreamConfiguration.sourceRect.
    // Never expand a drag across the display boundary into another screen.
    static func drag(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect {
        let rect = CGRect(x:min(start.x,end.x),y:min(start.y,end.y),
                          width:abs(end.x-start.x),height:abs(end.y-start.y)).intersection(bounds)
        guard !rect.isNull else { return .zero }
        return CGRect(x:ceil(rect.minX),y:ceil(rect.minY),
                      width:max(0,floor(rect.maxX)-ceil(rect.minX)),
                      height:max(0,floor(rect.maxY)-ceil(rect.minY)))
    }

    func resolve(in content: SCShareableContent) throws -> RecordingTarget {
        switch self {
        case let .display(id,rect):
            guard let screen = content.displays.first(where:{ $0.displayID == id }) else { throw RecordingError.target }
            let filter = SCContentFilter(display:screen,excludingWindows:[])
            if let rect, !CGRect(origin:.zero,size:filter.contentRect.size).contains(rect) { throw RecordingError.target }
            return RecordingTarget(filter:filter,crop:rect,displayID:id)
        case let .window(id):
            guard let win = content.windows.first(where:{ $0.windowID == id && $0.isOnScreen }) else {
                throw RecordingError.target
            }
            return RecordingTarget(filter:SCContentFilter(desktopIndependentWindow:win),windowID:id)
        }
    }
}

private final class SelectionPanel: NSPanel {
    var dismiss: (() -> Void)?
    var switchToWindow: (() -> Void)?
    // AppKit normally constrains a new panel to the visible frame. The
    // selector must own even the pixels above visibleFrame.maxY.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss?() }
        else if event.keyCode == 49, !event.isARepeat, let switchToWindow { switchToWindow() }
        else { super.keyDown(with:event) }
    }
    override func rightMouseDown(with event: NSEvent) { dismiss?() }

    init(frame: CGRect, dismiss: @escaping () -> Void) {
        self.dismiss = dismiss
        super.init(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        title = "Better Cut · 选择录制范围"
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        level = .screenSaver
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle,.fullScreenAuxiliary]
    }
}

private struct WindowChoice {
    let id: CGWindowID
    let globalRect: CGRect
    let application: String
}

@MainActor final class RecordingSelection {
    private var panels: [SelectionPanel] = []
    private var callback: ((RecordingChoice?) -> Void)?
    private var previousPresentation: NSApplication.PresentationOptions?
    private var lostFocus: NSObjectProtocol?
    private var originalBounds: [CGDirectDisplayID:CGRect] = [:]
    var active: Bool { callback != nil }

    private static var displays: [CGDirectDisplayID:CGRect] {
        Dictionary(NSScreen.screens.compactMap { screen in
            screen.recordingID.map { ($0,screen.frame) }
        },uniquingKeysWith:{ first,_ in first })
    }

    func cancelIfReconfigured() {
        if active, originalBounds != Self.displays { cancel() }
    }

    func cancel() { finish(nil) }

    // A nil rect hands control to the system's interactive window picker.
    // Escape cancels the entire operation and never reaches screencapture.
    func chooseScreenshot() async throws -> CGRect? {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { answer in
            do {
                try present(windows:nil,onWindowMode:{ answer.resume(returning:nil) }) { choice in
                    guard case let .display(id,rect?) = choice, CGDisplayIsActive(id) != 0 else {
                        answer.resume(throwing:CancellationError())
                        return
                    }
                    let origin = CGDisplayBounds(id).origin
                    answer.resume(returning:rect.offsetBy(dx:origin.x,dy:origin.y))
                }
            } catch { answer.resume(throwing:error) }
        }
    }

    func present(windows: [SCWindow]?, onWindowMode: (() -> Void)? = nil,
                 completion: @escaping (RecordingChoice?) -> Void) throws {
        guard !active, !NSScreen.screens.isEmpty else { throw RecordingError.target }
        var choices: [WindowChoice]?
        if let windows {
            // Quartz supplies front-to-back order. Avoid taking or caching any
            // desktop snapshots just to highlight a window under the pointer.
            let ordered = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String:Any]] ?? []
            let candidates = windows.filter {
                $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width >= 40 && $0.frame.height >= 40
            }
            let byID = Dictionary(candidates.map { ($0.windowID,$0) },uniquingKeysWith:{ first,_ in first })
            choices = ordered.compactMap { item -> WindowChoice? in
                guard let id = item[kCGWindowNumber as String] as? CGWindowID, let win = byID[id] else { return nil }
                return WindowChoice(id:id,globalRect:win.frame,application:win.owningApplication?.applicationName ?? "窗口")
            }
            if choices?.isEmpty != false { throw RecordingError.target }
        }
        callback = completion
        originalBounds = Self.displays
        NSApp.activate()
        // Limit this to the selection gesture. No persistent Dock, menu,
        // accessibility or global event settings are changed.
        let old = NSApp.presentationOptions
        if !old.contains(.fullScreen) {
            previousPresentation = old
            var selecting = old.subtracting([.autoHideDock,.autoHideMenuBar,.autoHideToolbar])
            selecting.formUnion([.hideMenuBar,.hideDock])
            NSApp.presentationOptions = selecting
        }
        for screen in NSScreen.screens {
            guard let id = screen.recordingID else { continue }
            let panel = SelectionPanel(frame:screen.frame) { [weak self] in self?.finish(nil) }
            panel.backgroundColor = NSColor.black.withAlphaComponent(0.015)
            let view = ChoiceView(frame:CGRect(origin:.zero,size:screen.frame.size),id:id,
                                  windows:choices,scale:screen.backingScaleFactor,still:onWindowMode != nil)
            if let onWindowMode {
                panel.title = "Better Cut · 选择截屏范围"
                panel.switchToWindow = { [weak self] in
                    guard let self, self.active else { return }
                    self.hide()
                    onWindowMode()
                }
            }
            view.pick = { [weak self] in self?.finish($0) }
            panel.contentView = view
            panel.setFrame(screen.frame,display:true)
            panel.orderFrontRegardless()
            panel.setFrame(screen.frame,display:true)
            panel.displayIfNeeded()
            panels.append(panel)
            view.updatePointer()
        }
        guard !panels.isEmpty else { hide(); throw RecordingError.target }
        let active = panels.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? panels.first
        active?.makeKey()
        lostFocus = NotificationCenter.default.addObserver(forName:NSApplication.didResignActiveNotification,
                                                          object:NSApp,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    private func finish(_ choice: RecordingChoice?) {
        let done = callback
        hide()
        done?(choice)
    }

    func hide() {
        callback = nil
        if let lostFocus { NotificationCenter.default.removeObserver(lostFocus) }
        lostFocus = nil
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        if let previousPresentation { NSApp.presentationOptions = previousPresentation }
        previousPresentation = nil
        originalBounds = [:]
    }
}

private final class ChoiceView: NSView {
    let id: CGDirectDisplayID
    private let windows: [WindowChoice]?
    private let scale: CGFloat
    private let still: Bool
    private var windowHover: WindowChoice?
    private var anchor: NSPoint?
    private var rect: CGRect?
    private var tooSmall = false
    var pick: ((RecordingChoice?) -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, id: CGDirectDisplayID, windows: [WindowChoice]?, scale: CGFloat, still: Bool) {
        self.still = still
        self.id = id
        self.windows = windows
        self.scale = scale
        super.init(frame:frame)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeAlways,.mouseEnteredAndExited,.mouseMoved],
                                       owner:self,userInfo:nil))
        setAccessibilityLabel(still ? "拖动选择截屏范围，按空格选择窗口，按 Esc 取消" :
            windows == nil ? "拖动选择录制范围，按 Esc 取消" : "点选要录制的窗口，按 Esc 取消")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds,cursor:windows == nil ? .crosshair : .pointingHand) }
    override func mouseMoved(with event: NSEvent) { updatePointer() }
    override func mouseEntered(with event: NSEvent) { updatePointer() }
    override func mouseExited(with event: NSEvent) {
        guard windows != nil else { return }
        rect = nil
        windowHover = nil
        needsDisplay = true
    }

    func updatePointer() {
        guard let windows, let panel = window else { return }
        let local = convert(panel.mouseLocationOutsideOfEventStream,from:nil)
        let origin = CGDisplayBounds(id).origin
        let point = CGPoint(x:origin.x+local.x,y:origin.y+local.y)
        let hit = bounds.contains(local) ? windows.first(where:{ $0.globalRect.contains(point) }) : nil
        if hit?.id != windowHover?.id {
            windowHover = hit
            rect = hit?.globalRect.offsetBy(dx:-origin.x,dy:-origin.y).intersection(bounds)
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if windows != nil { updatePointer() }
        else {
            anchor = convert(event.locationInWindow,from:nil)
            tooSmall = false
            rect = nil
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { updatePointer(); return }
        rect = RecordingChoice.drag(from:anchor,to:convert(event.locationInWindow,from:nil),in:bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if windows != nil {
            updatePointer()
            if let hover = windowHover { pick?(.window(hover.id)) }
            return
        }
        guard anchor != nil else { return }
        mouseDragged(with:event)
        anchor = nil
        guard let rect, min(rect.width,rect.height) >= (still ? 1 : 40) else {
            tooSmall = true
            self.rect = nil
            needsDisplay = true
            return
        }
        pick?(.display(id,rect))
    }
    override func rightMouseDown(with event: NSEvent) { pick?(nil) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        bounds.fill(using:.copy)
        var text = windows == nil ? "拖动选择区域，松开后录制" : "点选要录制的窗口"
        if still { text = "拖动选择截屏范围，按空格选择窗口" }
        if tooSmall { text = "区域太小，请重新拖动" }
        if let rect, min(rect.width,rect.height) > 1 {
            // Keep highlighted pixels hit-testable so clicks stay in the selector.
            NSColor.black.withAlphaComponent(0.012).setFill()
            rect.fill(using:.copy)
            let line = NSBezierPath(rect:rect)
            NSColor.white.setStroke()
            line.lineWidth = 3
            line.stroke()
            NSColor(srgbRed:0.02,green:0.70,blue:0.61,alpha:1).setStroke()
            line.lineWidth = 1.6
            line.stroke()
            if let win = windowHover { text = "录制 " + String(win.application.prefix(26)) }
            else { text = "\(Int(rect.width*scale)) × \(Int(rect.height*scale)) 像素" }
        }
        let label = NSAttributedString(string:text + "    ·    Esc 取消",
            attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:14,weight:.medium),.foregroundColor:NSColor.white])
        let size = label.size()
        let w = size.width + 34
        let x = max(8,min(bounds.width-w-8,(rect?.midX ?? bounds.midX) - w/2))
        let y = max(8,min(bounds.height-48,rect.map { $0.minY > 56 ? $0.minY-48 : $0.maxY+10 } ?? 53))
        NSColor(white:0.08,alpha:0.9).setFill()
        NSBezierPath(roundedRect:CGRect(x:x,y:y,width:w,height:38),xRadius:19,yRadius:19).fill()
        label.draw(at:CGPoint(x:x+17,y:y+(38-size.height)/2))
    }
}

@MainActor final class RecordingCountdown {
    private var panel: SelectionPanel?
    func show(_ count: Int, on screen: NSScreen, sound: RecordingSound, cancel: @escaping () -> Void) {
        let label = HStack(spacing:13) {
            Text("\(count)").font(.system(size:35,weight:.bold,design:.rounded)).monospacedDigit().frame(width:33)
            VStack(alignment:.leading,spacing:4) {
                Text("即将录制 · \(sound.label)").font(.system(size:14,weight:.semibold))
                Text("按 Esc 或点按取消").font(.system(size:12)).opacity(0.74)
            }
        }.foregroundStyle(.white).padding(.horizontal,22).padding(.vertical,14)
            .background(Color(white:0.08).opacity(0.9),in:RoundedRectangle(cornerRadius:18))
            .onTapGesture(perform:cancel)
        let host = NSHostingView(rootView:label)
        let size = host.fittingSize
        let frame = NSRect(x:screen.frame.midX-size.width/2,y:screen.frame.midY-size.height/2,
                           width:size.width,height:size.height)
        if panel == nil {
            panel = SelectionPanel(frame:frame,dismiss:cancel)
            panel?.title = "Better Cut · 录屏倒计时"
            NSApp.activate()
            panel?.makeKeyAndOrderFront(nil)
        }
        panel?.contentView = host
    }
    func hide() { panel?.orderOut(nil); panel = nil }
}
