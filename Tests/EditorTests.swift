import AppKit

// Runs against an offscreen editor using synthetic input, without touching the system clipboard.
@main @MainActor
struct EditorTests {
    static func main() {
        _ = NSApplication.shared
        let context = CGContext(data: nil, width: 800, height: 450, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 450))
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 385, width: 800, height: 65))
        let source = context.makeImage()!
        var copied: CGImage?
        var saved: CGImage?
        var closed = false
        let controller = CutEditor(image: source, onCopy: { copied = $0 }, onSave: { saved = $0 },
                                   onClose: { closed = true })
        let panel = controller.window!
        let content = panel.contentView!
        let scroller = content.subviews.compactMap { $0 as? NSScrollView }.first!
        let canvas = scroller.documentView!.subviews.compactMap { $0 as? EditorCanvas }.first!
        panel.makeFirstResponder(canvas)
        func key(_ chars: String, _ modifiers: NSEvent.ModifierFlags = .command, code: UInt16 = 0) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: code)!
            if modifiers.isEmpty { panel.sendEvent(event) } else { precondition(panel.performKeyEquivalent(with: event)) }
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            let local = CGPoint(x: x * canvas.scale, y: y * canvas.scale)
            let point = canvas.convert(local, to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: 1, pressure: 1)!
        }
        func drag(_ x: CGFloat, _ y: CGFloat, _ toX: CGFloat, _ toY: CGFloat) {
            canvas.mouseDown(with: mouse(.leftMouseDown, x, y))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, toX, toY))
            canvas.mouseUp(with: mouse(.leftMouseUp, toX, toY))
        }

        precondition(!canvas.canUndo && !canvas.canRedo)
        key("5", [])
        precondition(canvas.tool == .cover)
        drag(70.6, 260.1, 160.9, 290.6)
        key("c")
        let bitmap = NSBitmapImageRep(cgImage: copied!)
        precondition(bitmap.pixelsWide == 800 && bitmap.pixelsHigh == 450)
        for (x, y) in [(70, 159), (78, 173), (160, 189)] {
            let black = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            precondition(black.alphaComponent == 1 && black.redComponent + black.greenComponent + black.blueComponent == 0)
        }
        precondition(bitmap.colorAt(x: 70, y: 190)!.usingColorSpace(.deviceRGB)!.redComponent > 0.99)
        key("z")
        precondition(!canvas.canUndo && canvas.canRedo)
        key("s")
        precondition(saved === source)
        key("z", [.command, .shift])
        precondition(canvas.canUndo && !canvas.canRedo)
        key("1", [])
        drag(180, 195, 98, 250)
        key("2", [])
        drag(320, 120, 610, 310)
        key("3", [])
        drag(370, 183, 466, 183)
        key("4", [])
        drag(365, 225, 365, 225)
        let field = panel.firstResponder as! NSTextView
        field.insertText("Better Cut 标注", replacementRange: NSRange(location: 0, length: 0))
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(!canvas.isTyping)
        key("s")
        let output = NSBitmapImageRep(cgImage: saved!)
        for (x, y) in [(139, 222), (320, 210), (420, 183)] {
            let red = output.colorAt(x: x, y: 449-y)!.usingColorSpace(.deviceRGB)!
            precondition(red.redComponent > red.greenComponent)
        }
        precondition((216..<234).contains { y in
            (365..<460).contains { x in
                let ink = output.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                return ink.redComponent > ink.greenComponent
            }
        })
        let scale = canvas.scale
        key("+")
        precondition(canvas.scale > scale)
        key("0")
        precondition(canvas.scale == scale)
        key("1")
        precondition(canvas.scale == 1)
        key("z")
        key("1", [])
        drag(220, 115, 300, 140)
        precondition(!canvas.canRedo)
        key("", [], code: 53)
        precondition(closed)
        print("Editor tests passed")
    }
}
