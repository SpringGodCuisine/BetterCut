import AppKit

private let editorTeal = NSColor(srgbRed: 0, green: 0.52, blue: 0.46, alpha: 1)
private let editorAccent = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.29, green: 0.86, blue: 0.76, alpha: 1) : editorTeal
}

@MainActor
private final class EditorWindow: NSWindow {
    var shortcut: ((NSEvent) -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) {
        if let delegate = delegate as? CutEditor { delegate.escape() }
    }
}

private final class EditorScrollView: NSScrollView {
    var pinch: ((NSEvent) -> Void)?
    override func magnify(with event: NSEvent) { pinch?(event) }
}

@MainActor
private final class EditorButton: NSButton {
    var chosen = false { didSet { needsDisplay = true } }
    var swatch: NSColor?
    var primary = false
    var hovered = false { didSet { needsDisplay = true } }
    var actionBlock: (() -> Void)?

    init(_ symbol: String, _ hint: String, title: String = "", width: CGFloat = 32, action: @escaping () -> Void) {
        super.init(frame: .zero)
        self.title = title
        toolTip = hint
        setAccessibilityLabel(hint)
        isBordered = false
        if !symbol.isEmpty {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        }
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        actionBlock = action
        target = self
        self.action = #selector(fireAction)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func fireAction() { actionBlock?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner as? EditorButton === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted == true
        if let swatch {
            let d: CGFloat = hovered && isEnabled ? 17 : 15
            let circle = NSBezierPath(ovalIn: CGRect(x: (bounds.width-d)/2, y: (bounds.height-d)/2, width: d, height: d))
            swatch.withAlphaComponent(isEnabled ? 1 : 0.26).setFill()
            circle.fill()
            NSColor.labelColor.withAlphaComponent(0.14).setStroke()
            circle.stroke()
            if chosen && isEnabled {
                let ring = NSBezierPath(ovalIn: CGRect(x: bounds.midX - 10.5, y: bounds.midY - 10.5, width: 21, height: 21))
                NSColor.labelColor.setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return
        }
        let fill = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        if primary {
            editorTeal.withAlphaComponent(pressed ? 0.68 : hovered ? 0.88 : 1).setFill()
            fill.fill()
        } else if chosen || !title.isEmpty || (hovered && isEnabled) || pressed {
            let ink = chosen ? editorAccent : NSColor.labelColor
            ink.withAlphaComponent(pressed ? 0.20 : chosen ? 0.14 : hovered ? 0.10 : 0.055).setFill()
            fill.fill()
        }
        let color: NSColor = !isEnabled ? .disabledControlTextColor : primary ? .white : chosen ? editorAccent : .labelColor
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                  .foregroundColor: color])
        let symbol = image?.withSymbolConfiguration(.init(hierarchicalColor: color))
        let iconWidth = symbol?.size.width ?? 0
        let groupWidth = iconWidth + (title.isEmpty ? 0 : 5 + text.size().width)
        let x = ((bounds.width - groupWidth) / 2).rounded()
        if let symbol {
            let point = CGPoint(x: x, y: ((bounds.height - symbol.size.height) / 2).rounded())
            symbol.draw(in: CGRect(origin: point, size: symbol.size), from: .zero,
                        operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        text.draw(at: CGPoint(x: x + iconWidth + 5, y: ((bounds.height - text.size().height) / 2).rounded()))
    }
}

@MainActor
final class CutEditor: NSWindowController, NSWindowDelegate {
    private let canvas: EditorCanvas
    private let scroller = EditorScrollView()
    private let page = NSView()
    private let paper = NSImageView()
    private let hint = NSTextField(labelWithString: "")
    private let percent = NSButton()
    private let onCopy: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onClose: () -> Void
    private var tools: [EditorButton] = []
    private var colors: [EditorButton] = []
    private var thickness: EditorButton!
    private var undoButton: EditorButton!
    private var redoButton: EditorButton!
    private var fitting = true
    private var fitScale: CGFloat = 1
    private let weights: [CGFloat] = [0.58, 1, 1.7]

    init(image: CGImage, onCopy: @escaping (CGImage) -> Void, onSave: @escaping (CGImage) -> Void,
         onClose: @escaping () -> Void) {
        self.onCopy = onCopy
        self.onSave = onSave
        self.onClose = onClose
        canvas = EditorCanvas(source: image)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1080, height: 720)
        let rect = NSRect(x: 0, y: 0, width: min(1024, screen.width - 48), height: min(716, screen.height - 66))
        let panel = EditorWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
        panel.title = "Better Cut · 标注"
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 740, height: 360)
        super.init(window: panel)
        panel.delegate = self
        panel.shortcut = { [weak self] in self?.handle($0) ?? false }
        panel.center()
        buildInterface(panel.contentView!)
        canvas.historyChanged = { [weak self] in self?.refresh() }
        canvas.color = colors[0].swatch!
        refresh()
        layoutImage()
    }

    required init?(coder: NSCoder) { fatalError() }
    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeFirstResponder(canvas)
    }
    func windowWillClose(_ notification: Notification) { onClose() }
    func windowDidResize(_ notification: Notification) { layoutImage() }

    private func group(_ views: [NSView], spacing: CGFloat = 2) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = spacing
        stack.alignment = .centerY
        return stack
    }

    private func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 19).isActive = true
        return line
    }

    private func toolbar() -> [NSView] {
        undoButton = EditorButton("arrow.uturn.backward", "撤销  ⌘Z") { [weak self] in self?.canvas.undoMark() }
        redoButton = EditorButton("arrow.uturn.forward", "重做  ⇧⌘Z") { [weak self] in self?.canvas.redoMark() }
        tools = EditorTool.allCases.map { tool in
            EditorButton(tool.symbol, "\(tool.name)  \(tool.rawValue + 1)") { [weak self] in self?.select(tool) }
        }
        let inks: [(String, NSColor)] = [
            ("红色", NSColor(srgbRed: 0.98, green: 0.24, blue: 0.28, alpha: 1)),
            ("橙色", NSColor(srgbRed: 1, green: 0.63, blue: 0.08, alpha: 1)),
            ("绿色", NSColor(srgbRed: 0.05, green: 0.72, blue: 0.46, alpha: 1)),
            ("蓝色", NSColor(srgbRed: 0.17, green: 0.48, blue: 0.98, alpha: 1)),
            ("黑色", .black), ("白色", .white)
        ]
        colors = inks.map { name, color in
            let button = EditorButton("", name, width: 24) { [weak self] in
                self?.canvas.finishText()
                self?.canvas.color = color
                self?.refresh()
            }
            button.swatch = color
            return button
        }
        thickness = EditorButton("line.3.horizontal.decrease", "线条粗细和字号") { [weak self] in self?.pickThickness() }
        let save = EditorButton("square.and.arrow.down", "保存图片  ⌘S", title: "保存", width: 78) { [weak self] in
            self?.export(copy: false)
        }
        let copy = EditorButton("doc.on.doc", "复制图片  ⌘C", title: "复制", width: 78) { [weak self] in
            self?.export(copy: true)
        }
        copy.primary = true
        return [group([group([undoButton, redoButton]), separator(), group(tools), separator(), group(colors), thickness], spacing: 11),
                group([save, copy], spacing: 8)]
    }

    private func footer() -> [NSView] {
        let dimensions = NSTextField(labelWithString: "\(canvas.source.width) × \(canvas.source.height) px")
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        dimensions.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        let smaller = EditorButton("minus", "缩小  ⌘−") { [weak self] in self?.zoom(0.8) }
        let larger = EditorButton("plus", "放大  ⌘+") { [weak self] in self?.zoom(1.25) }
        let fit = EditorButton("arrow.down.right.and.arrow.up.left", "适应窗口  ⌘0") { [weak self] in self?.fit() }
        percent.isBordered = false
        percent.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        percent.toolTip = "原始大小  ⌘1"
        percent.target = self
        percent.action = #selector(actualSize)
        percent.widthAnchor.constraint(equalToConstant: 52).isActive = true
        return [dimensions, hint, group([smaller, percent, larger, separator(), fit])]
    }

    private func buildInterface(_ root: NSView) {
        let top = toolbar(), bottom = footer()
        scroller.drawsBackground = true
        scroller.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 0.10, alpha: 1) : NSColor(white: 0.91, alpha: 1)
        }
        scroller.hasVerticalScroller = true
        scroller.hasHorizontalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = page
        scroller.pinch = { [weak self] event in
            guard let self, event.magnification != 0 else { return }
            self.fitting = false
            let point = self.page.convert(event.locationInWindow, from: nil)
            self.layoutImage(scale: self.canvas.scale * (1 + event.magnification), focus: point)
        }
        let size = CGSize(width: canvas.source.width, height: canvas.source.height)
        paper.image = NSImage(cgImage: canvas.source, size: size)
        paper.imageScaling = .scaleAxesIndependently
        paper.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowBlurRadius = 12
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.17)
        paper.shadow = shadow
        page.addSubview(paper)
        page.addSubview(canvas)

        for view in top + bottom + [scroller] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in top { view.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 25).isActive = true }
        for view in bottom { view.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -20).isActive = true }
        NSLayoutConstraint.activate([
            top[0].leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            top[1].trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            bottom[0].leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            bottom[1].centerXAnchor.constraint(equalTo: root.centerXAnchor),
            bottom[2].trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroller.topAnchor.constraint(equalTo: root.topAnchor, constant: 53),
            scroller.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -40),
            scroller.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])
    }

    private func refresh() {
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
        hint.stringValue = canvas.tool.hint
        for (i, button) in tools.enumerated() { button.chosen = canvas.tool.rawValue == i }
        for button in colors {
            button.chosen = button.swatch == canvas.color
            button.isEnabled = canvas.tool != .cover
        }
        thickness.isEnabled = canvas.tool != .cover
    }

    private func select(_ tool: EditorTool) {
        canvas.finishText()
        canvas.tool = tool
        window?.makeFirstResponder(canvas)
        refresh()
    }

    private func pickThickness() {
        let menu = NSMenu()
        for (i, name) in ["细", "中", "粗"].enumerated() {
            let item = menu.addItem(withTitle: name, action: #selector(setThickness(_:)), keyEquivalent: "")
            item.tag = i
            item.target = self
            item.state = weights[i] == canvas.weight ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: thickness.bounds.maxY + 4), in: thickness)
    }

    @objc private func setThickness(_ sender: NSMenuItem) {
        canvas.finishText()
        canvas.weight = weights[sender.tag]
    }

    private func layoutImage(scale: CGFloat? = nil, focus: CGPoint? = nil) {
        window?.contentView?.layoutSubtreeIfNeeded()
        let viewport = scroller.contentSize
        guard viewport.width > 0, viewport.height > 0 else { return }
        let w = CGFloat(canvas.source.width), h = CGFloat(canvas.source.height)
        let visible = scroller.documentVisibleRect
        let point = focus ?? CGPoint(x: visible.midX, y: visible.midY)
        let pixel = CGPoint(x: (point.x - canvas.frame.minX) / canvas.scale,
                            y: (point.y - canvas.frame.minY) / canvas.scale)
        fitScale = min((viewport.width - 48) / w, (viewport.height - 48) / h, 2)
        let limit = max(1, min(8, 8192 / max(w, h)))
        let factor = fitting ? fitScale : max(min(0.05, fitScale), min(limit, scale ?? canvas.scale))
        if factor != canvas.scale { canvas.finishText() }
        canvas.scale = factor
        page.setFrameSize(NSSize(width: max(viewport.width, w * factor + 48),
                                 height: max(viewport.height, h * factor + 48)))
        canvas.frame = CGRect(x: (page.bounds.width - w * factor) / 2, y: (page.bounds.height - h * factor) / 2,
                              width: w * factor, height: h * factor)
        paper.frame = canvas.frame
        canvas.needsDisplay = true
        let target = CGPoint(x: canvas.frame.minX + pixel.x * factor - (point.x - visible.minX),
                             y: canvas.frame.minY + pixel.y * factor - (point.y - visible.minY))
        scroller.contentView.scroll(to: fitting ? .zero : target)
        scroller.reflectScrolledClipView(scroller.contentView)
        percent.title = "\(Int((100 * factor).rounded()))%"
    }

    private func fit() { fitting = true; layoutImage() }
    private func zoom(_ ratio: CGFloat) { fitting = false; layoutImage(scale: canvas.scale * ratio) }
    @objc private func actualSize() { fitting = false; layoutImage(scale: 1) }

    private func export(copy: Bool) {
        guard let image = canvas.exported() else {
            let alert = NSAlert()
            alert.messageText = "无法生成图片"
            alert.informativeText = "请尝试较小的图片。"
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        if copy { onCopy(image) } else { onSave(image) }
    }

    fileprivate func escape() {
        if canvas.cancelDraft() { window?.makeFirstResponder(canvas) }
        else { window?.performClose(nil) }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if canvas.isTyping && !(flags == .command && key == "s") { return false }
        if event.keyCode == 53 { escape(); return true }
        if flags.isEmpty, let n = Int(key), let tool = EditorTool(rawValue: n - 1) {
            select(tool)
            return true
        }
        if flags == [.command, .shift] && key == "z" { canvas.redoMark(); return true }
        if flags == [.command, .shift] && key == "+" { zoom(1.25); return true }
        guard flags == .command else { return false }
        switch key {
        case "c": export(copy: true)
        case "s": export(copy: false)
        case "z": canvas.undoMark()
        case "w": window?.performClose(nil)
        case "0": fit()
        case "1": actualSize()
        case "-", "_": zoom(0.8)
        case "=", "+": zoom(1.25)
        default: return false
        }
        return true
    }
}
