import AppKit
import SwiftUI
import Combine

@MainActor
final class DisplayWindow: NSWindowController, NSWindowDelegate {
    private let control: DisplayControl
    private var observed: AnyCancellable?
    private var wasConfirming = false

    init(control:DisplayControl, image:CGImage) {
        self.control = control
        let view = DisplayPane(control:control,image:image)
        let host = NSHostingController(rootView:view)
        host.sizingOptions = []
        let box = NSWindow(contentRect:NSRect(x:0,y:0,width:510,height:536),
                           styleMask:[.titled,.closable,.miniaturizable,.resizable],
                           backing:.buffered,defer:false)
        box.contentViewController = host
        box.contentMinSize = NSSize(width:438,height:325)
        box.contentMaxSize = NSSize(width:740,height:720)
        box.setContentSize(NSSize(width:510,height:536))
        box.title = "Better Cut · 显示器"
        box.titlebarAppearsTransparent = true
        box.titlebarSeparatorStyle = .none
        box.isReleasedWhenClosed = false
        super.init(window:box)
        box.delegate = self
        observed = control.objectWillChange
            .receive(on:RunLoop.main)
            .sink { [weak self] in self?.updateConfirmation() }
        box.center()
    }
    @available(*,unavailable)
    required init?(coder:NSCoder) { fatalError() }

    func present() {
        control.refresh()
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        fit()
    }
    func fit() {
        guard let box = window, box.isVisible else { return }
        let screen = box.screen ?? NSScreen.main
        guard let screen else { return }
        let area = screen.visibleFrame.insetBy(dx:6,dy:6)
        var frame = box.frame
        frame.size.width = min(frame.width,area.width)
        frame.size.height = min(frame.height,area.height)
        frame.origin.x = max(area.minX,min(frame.minX,area.maxX-frame.width))
        frame.origin.y = max(area.minY,min(frame.minY,area.maxY-frame.height))
        if box.frame != frame { box.setFrame(frame,display:true) }
    }
    private func updateConfirmation() {
        guard control.confirming != wasConfirming else { return }
        wasConfirming = control.confirming
        window?.level = wasConfirming ? .floating : .normal
        if wasConfirming { window?.makeKeyAndOrderFront(nil) }
        fit()
    }
    func windowWillClose(_ notification: Notification) {
        if control.confirming { control.revert() }
        control.reset()
    }
    func windowWillMiniaturize(_ notification: Notification) { control.revert() }
    func windowDidBecomeKey(_ notification: Notification) { control.refresh() }
}
