import AppKit

// Test only our own selector. Never capture any pixels or synthesize clicks.
// The AppKit windows briefly appear to check actual screen-space hit testing.
@main @MainActor
struct SelectionTests {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        DispatchQueue.main.async {
            Task { @MainActor in
                do {
                    try await exercise()
                    print("Display edges, Apple menu location, cancel and presentation restoration passed")
                    exit(0)
                } catch {
                    print("Selection test failed",error)
                    exit(1)
                }
            }
        }
        application.run()
    }

    static func exercise() async throws {
        let before = NSApp.presentationOptions
        let selector = RecordingSelection()
        var completed = 0
        defer { selector.hide() }
        try selector.present(windows:nil) { _ in completed += 1 }
        try await Task.sleep(for:.milliseconds(200))
        selector.cancelIfReconfigured()
        let panels = NSApp.windows.filter { $0.isVisible && $0.title == "Better Cut · 选择录制范围" }
        var failed = false
        for screen in NSScreen.screens {
            let frame = screen.frame
            guard let panel = panels.first(where: { $0.frame == frame }) else {
                failed = true
                print("Missing covering panel",frame)
                continue
            }
            let corners = [
                CGPoint(x:frame.minX+0.5,y:frame.maxY-0.5),
                CGPoint(x:frame.minX+20,y:frame.maxY-12),
                CGPoint(x:frame.maxX-0.5,y:frame.maxY-0.5),
                CGPoint(x:frame.minX+0.5,y:frame.minY+0.5),
                CGPoint(x:frame.maxX-0.5,y:frame.minY+0.5),
                CGPoint(x:frame.midX,y:frame.minY+2)
            ]
            print("Screen",frame,"selector",panel.frame,"active",NSApp.isActive,"key",panel.isKeyWindow)
            for point in corners {
                let own = NSWindow.windowNumber(at:point,belowWindowWithWindowNumber:0) == panel.windowNumber
                let local = panel.convertPoint(fromScreen:point)
                let hits = panel.contentView!.hitTest(local) != nil
                print("Location",point,"top window owned",own,"view hit",hits)
                if !hits || !own { failed = true }
            }
        }
        if panels.isEmpty || !selector.active || !NSApp.presentationOptions.contains([.hideMenuBar,.hideDock]) { failed = true }
        selector.cancel()
        selector.cancel()
        guard !failed, completed == 1, NSApp.presentationOptions == before, !selector.active,
              panels.allSatisfy({ !$0.isVisible }) else { throw RecordingError.target }
    }
}
