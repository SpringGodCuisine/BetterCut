import AppKit

/// Compile with Sources/PinnedCut.swift. Exercises a hidden panel using generated pixels only.
@main @MainActor
struct PinnedCutTests {
    static func main() {
        _ = NSApplication.shared
        let context = CGContext(data: nil, width: 640, height: 320, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var calls: [String] = []
        let controller = PinnedCut(image: context.makeImage()!,
                                   onCopy: { calls.append("copy") }, onSave: { calls.append("save") },
                                   onEdit: { calls.append("edit") }, onClose: { calls.append("close") })
        let panel = controller.window!
        let view = panel.contentView!
        precondition(!panel.canBecomeKey && !panel.canBecomeMain && panel.level == .floating)
        panel.setFrame(NSRect(x: 200, y: 200, width: 240, height: 120), display: false)
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 2, pressure: 1)!
        let menu = view.menu(for: event)!
        func choose(_ item: NSMenuItem) {
            precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
        }
        for title in ["复制图片", "标注图片", "保存图片", "恢复初始大小"] {
            choose(menu.item(withTitle: title)!)
        }
        precondition(calls == ["copy", "edit", "save"])
        let restored = panel.frame
        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                             wheel1: 50, wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: scroll)!)
        precondition(panel.frame.width > restored.width && panel.frame.height > restored.height)
        precondition(panel.screen!.visibleFrame.contains(panel.frame))
        choose(menu.item(withTitle: "恢复初始大小")!)
        precondition(panel.frame.size == restored.size)
        choose(menu.item(withTitle: "不透明度")!.submenu!.item(withTitle: "60%")!)
        precondition(abs(panel.alphaValue - 0.6) < 0.001)
        let controls = view.subviews.first(where: { $0 is NSVisualEffectView })!
        view.mouseEntered(with: event)
        precondition(!controls.isHidden)
        view.mouseExited(with: event)
        precondition(controls.isHidden)
        view.mouseDown(with: event)
        precondition(calls == ["copy", "edit", "save", "close"] && !panel.isVisible)
        print("PinnedCut tests passed")
    }
}
