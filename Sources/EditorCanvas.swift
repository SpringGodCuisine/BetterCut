import AppKit

enum EditorTool: Int, CaseIterable {
    case arrow, box, pen, text, cover

    var symbol: String {
        ["arrow.up.right", "rectangle", "pencil.tip", "textformat", "square.fill"][rawValue]
    }
    var name: String { ["箭头", "矩形", "画笔", "文字", "遮挡"][rawValue] }
    var hint: String {
        ["拖动绘制箭头，按住 ⇧ 锁定方向", "拖动框选，按住 ⇧ 绘制正方形", "拖动自由绘制",
         "点一下添加文字，按回车确认", "拖动添加不透明黑块，导出后无法还原"][rawValue]
    }
}

// Marks and exports both use the source image's pixel coordinates, with y increasing upwards.
struct EditorMark {
    let tool: EditorTool
    let color: NSColor
    let width: CGFloat
    var points: [CGPoint]
    var text = ""

    var font: NSFont { .systemFont(ofSize: max(10, width * 6.5), weight: .semibold) }

    func draw(in context: CGContext) {
        guard let from = points.first, let to = points.last else { return }
        let box = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                         width: abs(to.x - from.x), height: abs(to.y - from.y))
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        switch tool {
        case .pen:
            if points.count == 1 {
                context.fillEllipse(in: CGRect(x: from.x - width / 2, y: from.y - width / 2, width: width, height: width))
            } else {
                context.addLines(between: points)
                context.strokePath()
            }
        case .arrow:
            let length = hypot(to.x - from.x, to.y - from.y)
            guard length > 0 else { return }
            let tipLength = min(length * 0.6, 4 * width)
            context.translateBy(x: to.x, y: to.y)
            context.rotate(by: atan2(to.y - from.y, to.x - from.x))
            context.move(to: CGPoint(x: -length, y: 0))
            context.addLine(to: CGPoint(x: -tipLength * 0.6, y: 0))
            context.strokePath()
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: -tipLength, y: tipLength / 2))
            context.addLine(to: CGPoint(x: -tipLength * 0.8, y: 0))
            context.addLine(to: CGPoint(x: -tipLength, y: -tipLength / 2))
            context.closePath()
            context.fillPath()
        case .box:
            context.stroke(box)
        case .cover:
            // Round outwards and turn off antialiasing so even the edges are fully opaque.
            context.setShouldAntialias(false)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(box.integral)
        case .text:
            let ink: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            context.setShadow(offset: CGSize(width: 0, height: -width / 4), blur: width * 0.6,
                              color: NSColor.black.withAlphaComponent(0.4).cgColor)
            (text as NSString).draw(at: from, withAttributes: ink)
        }
    }

    static func flatten(_ marks: [EditorMark], over source: CGImage) -> CGImage? {
        guard !marks.isEmpty else { return source }
        let space = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: source.width, height: source.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        for mark in marks { mark.draw(in: context) }
        return context.makeImage()
    }
}

@MainActor
final class EditorCanvas: NSView, NSTextFieldDelegate {
    let source: CGImage
    var tool: EditorTool = .arrow { didSet { window?.invalidateCursorRects(for: self) } }
    var color = NSColor.systemRed
    var weight: CGFloat = 1
    var scale: CGFloat = 1
    var historyChanged: (() -> Void)?

    private var marks: [EditorMark] = []
    private var undone: [EditorMark] = []
    private var draft: EditorMark?
    private var input: NSTextField?
    var canUndo: Bool { !marks.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    var isTyping: Bool { input != nil }
    override var acceptsFirstResponder: Bool { true }

    init(source: CGImage) {
        self.source = source
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: tool == .text ? .iBeam : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        for mark in marks { mark.draw(in: context) }
        if input == nil { draft?.draw(in: context) }
        context.restoreGState()
    }

    private func pixel(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(0, p.x / scale), CGFloat(source.width)),
                       y: min(max(0, p.y / scale), CGFloat(source.height)))
    }

    override func mouseDown(with event: NSEvent) {
        finishText()
        window?.makeFirstResponder(self)
        let baseWidth = min(18, max(2, CGFloat(max(source.width, source.height)) / 400))
        let mark = EditorMark(tool: tool, color: color, width: baseWidth * weight, points: [pixel(event)])
        draft = mark
        if tool == .text { startText(mark) }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let first = draft?.points.first, input == nil else { return }
        var next = pixel(event)
        let delta = CGPoint(x: next.x - first.x, y: next.y - first.y)
        if event.modifierFlags.contains(.shift) {
            if draft?.tool == .arrow {
                let step = CGFloat.pi / 4
                let angle = (atan2(delta.y, delta.x) / step).rounded() * step
                let len = hypot(delta.x, delta.y)
                next = CGPoint(x: first.x + cos(angle) * len, y: first.y + sin(angle) * len)
            } else if draft?.tool == .box || draft?.tool == .cover {
                let side = min(abs(delta.x), abs(delta.y))
                next = CGPoint(x: first.x + (delta.x < 0 ? -side : side),
                               y: first.y + (delta.y < 0 ? -side : side))
            }
        }
        if draft?.points.last == next { return }
        if draft?.tool != .pen, draft?.points.count == 2 { draft?.points.removeLast() }
        draft?.points.append(next)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard input == nil else { return }
        mouseDragged(with: event)
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .pen || mark.points.count > 1 { commit(mark) }
        needsDisplay = true
    }

    private func startText(_ mark: EditorMark) {
        guard let point = mark.points.first else { return }
        let field = NSTextField()
        field.font = .systemFont(ofSize: mark.font.pointSize * scale, weight: .semibold)
        field.placeholderString = "文字"
        field.textColor = mark.color
        field.isBordered = false
        field.backgroundColor = mark.color.isEqual(NSColor.white) ? .black : .white
        field.usesSingleLineMode = true
        field.focusRingType = .none
        field.delegate = self
        field.frame.origin = CGPoint(x: point.x * scale, y: point.y * scale)
        input = field
        addSubview(field)
        sizeInput()
        window?.makeFirstResponder(field)
    }

    private func sizeInput() {
        guard let field = input, let point = draft?.points.first else { return }
        let size = field.intrinsicContentSize
        let width = min(bounds.width, max(70, size.width + 12))
        let height = min(bounds.height, size.height + 2)
        let x = min(bounds.maxX - width, point.x * scale)
        let y = max(0, min(bounds.maxY - height, point.y * scale - height / 2))
        field.frame = CGRect(x: x, y: y, width: width, height: height)
    }

    func controlTextDidChange(_ obj: Notification) { sizeInput() }
    func controlTextDidEndEditing(_ obj: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelDraft()
        } else if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finishText()
        } else {
            return false
        }
        window?.makeFirstResponder(self)
        return true
    }

    func finishText() {
        guard let field = input, var mark = draft else { return }
        mark.text = field.stringValue
        mark.points = [CGPoint(x: field.frame.minX / scale, y: field.frame.minY / scale)]
        cancelDraft()
        if !mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { commit(mark) }
    }

    @discardableResult
    func cancelDraft() -> Bool {
        guard draft != nil else { return false }
        draft = nil
        input?.delegate = nil
        input?.removeFromSuperview()
        input = nil
        needsDisplay = true
        return true
    }

    private func commit(_ mark: EditorMark) {
        marks.append(mark)
        undone.removeAll()
        needsDisplay = true
        historyChanged?()
    }

    func undoMark() {
        finishText()
        if cancelDraft() { return }
        guard let last = marks.popLast() else { return }
        undone.append(last)
        needsDisplay = true
        historyChanged?()
    }

    func redoMark() {
        finishText()
        guard let last = undone.popLast() else { return }
        marks.append(last)
        needsDisplay = true
        historyChanged?()
    }

    func exported() -> CGImage? {
        finishText()
        // A copy shortcut may arrive before mouse-up. Include the visible mark, especially a cover.
        if let draft { return EditorMark.flatten(marks + [draft], over: source) }
        return EditorMark.flatten(marks, over: source)
    }
}
