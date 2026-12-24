import AppKit

/// Floating, nonactivating reference image. The owner retains this controller until onClose.
@MainActor
final class PinnedCut: NSWindowController, NSWindowDelegate {
    private var onClose: (() -> Void)?

    init(image: CGImage, onCopy: @escaping () -> Void, onSave: @escaping () -> Void,
         onEdit: @escaping () -> Void, onClose: @escaping () -> Void) {
        let panel = PinPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.title = "Better Cut 贴图"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.contentView = PinView(image: image, onCopy: onCopy, onSave: onSave, onEdit: onEdit)
        self.onClose = onClose
        super.init(window: panel)
        panel.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        guard let panel = window, let view = panel.contentView as? PinView,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let count = NSApp.windows.filter { $0 is PinPanel && $0.isVisible }.count
        let inset = 20 + CGFloat(count % 8) * 24
        let area = screen.visibleFrame
        view.resize(on: screen, around: NSPoint(x: area.maxX - inset, y: area.maxY - inset),
                    anchor: NSPoint(x: 1, y: 1))
        panel.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        let callback = onClose
        onClose = nil
        callback?()
    }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PinButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class PinView: NSImageView {
    private let onCopy: () -> Void
    private let onSave: () -> Void
    private let onEdit: () -> Void
    private let pixels: NSSize
    private var scale: CGFloat = 1
    private let controls = NSVisualEffectView()

    init(image: CGImage, onCopy: @escaping () -> Void, onSave: @escaping () -> Void,
         onEdit: @escaping () -> Void) {
        self.onCopy = onCopy
        self.onSave = onSave
        self.onEdit = onEdit
        pixels = NSSize(width: image.width, height: image.height)
        super.init(frame: .zero)
        self.image = NSImage(cgImage: image, size: pixels)
        imageScaling = .scaleProportionallyUpOrDown
        imageFrameStyle = .none
        setAccessibilityLabel("贴图，拖动移动，滚动缩放，双击关闭")
        controls.material = .popover
        controls.blendingMode = .withinWindow
        controls.state = .active
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 14
        controls.layer?.masksToBounds = true
        controls.isHidden = true
        addSubview(controls)

        // The last buttons disappear first when the image is narrow.
        let actions: [(String, String, Selector)] = [
            ("xmark", "关闭贴图", #selector(dismissPin)),
            ("ellipsis", "更多操作", #selector(showActions)),
            ("doc.on.doc", "复制图片", #selector(copyPin)),
            ("pencil.tip", "标注图片", #selector(editPin))
        ]
        for (symbol, title, action) in actions {
            let button = PinButton(frame: .zero)
            button.title = ""
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            button.isBordered = false
            button.contentTintColor = action == #selector(editPin)
                ? NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.27, green: 0.88, blue: 0.77, alpha: 1)
                        : NSColor(srgbRed: 0, green: 0.45, blue: 0.40, alpha: 1)
                } : .labelColor
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.target = self
            button.action = action
            controls.addSubview(button)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited,
                                                              .inVisibleRect, .enabledDuringMouseDrag],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let count = max(0, min(controls.subviews.count, Int((bounds.width - 12) / 28)))
        let width = CGFloat(count * 28)
        controls.frame = NSRect(x: bounds.maxX - width - 6, y: bounds.maxY - 34, width: width, height: 28)
        for (index, button) in controls.subviews.enumerated() {
            button.isHidden = index >= count
            button.frame = NSRect(x: width - CGFloat(index + 1) * 28, y: 0, width: 28, height: 28)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseEntered(with event: NSEvent) { controls.isHidden = false }
    override func mouseExited(with event: NSEvent) { controls.isHidden = true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dismissPin()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let window, let screen = window.screen else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 220 : event.scrollingDeltaY / 9
        zoom(on: screen, event: event, by: exp(min(1, max(-1, dy))))
    }

    override func magnify(with event: NSEvent) {
        guard let screen = window?.screen else { return }
        zoom(on: screen, event: event, by: 1 + event.magnification)
    }

    private func zoom(on screen: NSScreen, event: NSEvent, by factor: CGFloat) {
        guard let window else { return }
        let point = event.locationInWindow
        let anchor = NSPoint(x: point.x / bounds.width, y: point.y / bounds.height)
        resize(on: screen, around: window.convertPoint(toScreen: point), anchor: anchor, requested: scale * factor)
    }

    // Keep the point beneath the pointer fixed during zoom and never crop the image.
    func resize(on screen: NSScreen, around point: NSPoint, anchor: NSPoint, requested: CGFloat? = nil) {
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let fit = min(area.width / pixels.width, area.height / pixels.height)
        let initial = min(1 / screen.backingScaleFactor, fit * 0.5)
        let minimum = 72 / max(pixels.width, pixels.height)
        scale = min(fit, 4, max(requested ?? initial, minimum))
        let width = max(40, (pixels.width * scale).rounded())
        let height = max(40, (pixels.height * scale).rounded())
        let x = min(area.maxX - width, max(area.minX, point.x - anchor.x * width))
        let y = min(area.maxY - height, max(area.minY, point.y - anchor.y * height))
        window?.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        add("复制图片", "doc.on.doc", #selector(copyPin))
        add("标注图片", "pencil.tip", #selector(editPin))
        add("保存图片", "square.and.arrow.down", #selector(savePin))
        menu.addItem(.separator())
        add("恢复初始大小", "arrow.up.left.and.arrow.down.right", #selector(resetSize))
        let opacity = NSMenu()
        for value in [100, 80, 60, 40, 20] {
            let item = opacity.addItem(withTitle: "\(value)%", action: #selector(changeOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = Int(((window?.alphaValue ?? 1) * 100).rounded()) == value ? .on : .off
        }
        let item = menu.addItem(withTitle: "不透明度", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        item.submenu = opacity
        menu.addItem(.separator())
        add("关闭贴图", "xmark", #selector(dismissPin))
        return menu
    }

    @objc private func showActions(_ sender: NSButton) {
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func changeOpacity(_ item: NSMenuItem) { window?.alphaValue = CGFloat(item.tag) / 100 }
    @objc private func resetSize() {
        guard let window, let screen = window.screen else { return }
        resize(on: screen, around: NSPoint(x: window.frame.midX, y: window.frame.midY),
               anchor: NSPoint(x: 0.5, y: 0.5))
    }
    @objc private func copyPin() { onCopy() }
    @objc private func savePin() { onSave() }
    @objc private func editPin() { onEdit() }
    @objc private func dismissPin() { window?.close() }
}
