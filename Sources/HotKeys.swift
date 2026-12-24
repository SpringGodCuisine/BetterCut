import AppKit
import Carbon.HIToolbox
import SwiftUI

enum CutCommand: String, CaseIterable, Codable {
    case region, window, screen, record
    static let screenshots: [Self] = [.region,.window,.screen]

    var title: String {
        switch self {
        case .region: return "区域截屏"
        case .window: return "窗口截屏"
        case .screen: return "全屏截屏"
        case .record: return "打开或停止录屏"
        }
    }

    var symbol: String {
        switch self {
        case .region: return "rectangle.dashed"
        case .window: return "macwindow"
        case .screen: return "display"
        case .record: return "record.circle"
        }
    }
}

private struct CutShortcut: Codable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    static let defaults: [CutCommand: CutShortcut] = [
        .region: .init(code: UInt32(kVK_ANSI_4), modifiers: UInt32(optionKey | cmdKey), key: "4"),
        .window: .init(code: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey | cmdKey), key: "5"),
        .screen: .init(code: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey | cmdKey), key: "3"),
        .record: .init(code: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey | cmdKey), key: "6")
    ]

    private static let modifierKeys: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]

    var label: String {
        Self.modifierKeys.compactMap { modifiers & UInt32($0.1) != 0 ? $0.2 : nil }.joined() + key
    }

    static func recorded(_ event: NSEvent) -> CutShortcut? {
        let flags = event.modifierFlags
        // Avoid taking over ordinary typing and single-Command editing shortcuts.
        guard flags.contains(.control) || flags.contains(.option)
                || flags.contains([.command, .shift]) else { return nil }
        let modifiers = modifierKeys.reduce(UInt32(0)) {
            flags.contains($1.0) ? $0 | UInt32($1.1) : $0
        }
        let key: String
        switch Int(event.keyCode) {
        case kVK_Space: key = "Space"
        case kVK_LeftArrow: key = "←"
        case kVK_RightArrow: key = "→"
        case kVK_UpArrow: key = "↑"
        case kVK_DownArrow: key = "↓"
        default:
            guard let chars = event.characters(byApplyingModifiers: []), chars.count == 1,
                  let value = chars.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(value) else { return nil }
            if (0xF704...0xF717).contains(value.value) {
                key = "F\(value.value - 0xF704 + 1)"
            } else {
                guard value.properties.generalCategory != .privateUse else { return nil }
                key = chars.uppercased()
            }
        }
        return .init(code: UInt32(event.keyCode), modifiers: modifiers, key: key)
    }

    // Some macOS shortcuts preempt an application even if registration succeeds.
    var reservedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return entries.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true
                && $0[kHISymbolicHotKeyCode] as? UInt32 == code
                && $0[kHISymbolicHotKeyModifiers] as? UInt32 == modifiers
        }
    }
}

private let cutHotKeySignature: OSType = 0x42744374 // BtCt

@MainActor
final class HotKeys: ObservableObject {
    @Published private(set) var conflicts: Set<CutCommand> = []
    @Published private var shortcuts: [CutCommand: CutShortcut]
    private var references: [CutCommand: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var action: ((CutCommand) -> Void)?
    private let defaults: UserDefaults
    private let key = "cut.shortcuts.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved = defaults.data(forKey:key).flatMap {
            try? JSONDecoder().decode([CutCommand: CutShortcut].self, from: $0)
        } ?? CutShortcut.defaults
        // Migrate v1 custom shortcuts once. Respect cleared keys and never
        // take over a combination that is already assigned to a screenshot.
        if !defaults.bool(forKey:"cut.shortcuts.includesRecording"),
           let candidate = CutShortcut.defaults[.record], saved[.record] == nil,
           !saved.values.contains(where:{ $0.code == candidate.code && $0.modifiers == candidate.modifiers }) {
            saved[.record] = candidate
            defaults.set(try? JSONEncoder().encode(saved),forKey:key)
        }
        defaults.set(true,forKey:"cut.shortcuts.includesRecording")
        shortcuts = saved
    }

    func label(for command: CutCommand) -> String {
        shortcuts[command]?.label ?? "未设置"
    }

    func start(_ handler: @escaping (CutCommand) -> Void) {
        stop()
        action = handler
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == cutHotKeySignature,
                  CutCommand.allCases.indices.contains(Int(id.id)) else {
                return OSStatus(eventNotHandledErr)
            }
            // The Carbon application target dispatches on the main event loop.
            let owner = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            let command = CutCommand.allCases[Int(id.id)]
            return MainActor.assumeIsolated {
                guard owner.references[command] != nil else { return OSStatus(eventNotHandledErr) }
                owner.action?(command)
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        registerAll()
    }

    func stop() {
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        action = nil
    }

    deinit { MainActor.assumeIsolated { stop() } }

    func reset() {
        unregisterAll()
        shortcuts = CutShortcut.defaults
        defaults.removeObject(forKey: key)
        registerAll()
    }

    // Temporarily release our own shortcuts so the recorder can see a repeated
    // or duplicate shortcut without triggering a capture.
    fileprivate func unregisterAll() {
        for ref in references.values { UnregisterEventHotKey(ref) }
        references.removeAll()
    }

    private func register(_ shortcut: CutShortcut, for command: CutCommand) -> EventHotKeyRef? {
        guard eventHandler != nil, !shortcut.reservedBySystem,
              let index = CutCommand.allCases.firstIndex(of: command) else { return nil }
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: cutHotKeySignature, id: UInt32(index))
        let status = RegisterEventHotKey(shortcut.code, shortcut.modifiers, id,
                                        GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive),
                                        &reference)
        return status == noErr ? reference : nil
    }

    fileprivate func registerAll() {
        var failed: Set<CutCommand> = []
        if action != nil {
            for (command, shortcut) in shortcuts where references[command] == nil {
                references[command] = register(shortcut, for: command)
                if references[command] == nil { failed.insert(command) }
            }
        }
        if failed != conflicts { conflicts = failed }
    }

    // A rejected shortcut leaves the previous setting intact.
    fileprivate func record(_ event: NSEvent, for command: CutCommand) -> String? {
        if [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)) {
            shortcuts[command] = nil
        } else {
            guard let candidate = CutShortcut.recorded(event) else { return "请用 ⌃、⌥ 或 ⇧⌘" }
            if let other = shortcuts.first(where: {
                $0.key != command && $0.value.code == candidate.code && $0.value.modifiers == candidate.modifiers
            }) {
                return "已用于\(other.key.title)"
            }
            if action != nil {
                guard let ref = register(candidate, for: command) else { return "快捷键已被占用" }
                references[command] = ref
            }
            shortcuts[command] = candidate
        }
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: key)
        return nil
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let command: CutCommand
    @ObservedObject var hotKeys: HotKeys

    func makeNSView(context: Context) -> RecorderButton {
        RecorderButton(command: command, hotKeys: hotKeys)
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RecorderButton, context: Context) -> CGSize? {
        CGSize(width: 120, height: 28)
    }

    final class RecorderButton: NSButton {
        private let command: CutCommand
        private let hotKeys: HotKeys
        private var monitor: Any?

        init(command: CutCommand, hotKeys: HotKeys) {
            self.command = command
            self.hotKeys = hotKeys
            super.init(frame: NSRect(x: 0, y: 0, width: 120, height: 28))
            bezelStyle = .push
            target = self
            action = #selector(beginRecording)
            toolTip = "点按后按下快捷键，Delete 清除，Esc 取消"
            refresh()
        }

        required init?(coder: NSCoder) { fatalError() }

        func refresh() {
            guard monitor == nil else { return }
            let conflict = hotKeys.conflicts.contains(command)
            title = (conflict ? "⚠︎ " : "") + hotKeys.label(for: command)
            setAccessibilityLabel("\(command.title)快捷键，\(title)")
            bezelColor = nil
            contentTintColor = conflict ? .systemOrange : nil
            font = .systemFont(ofSize: 14, weight: .medium)
        }

        @objc private func beginRecording() {
            guard monitor == nil, let window else { return }
            title = "按下快捷键…"
            contentTintColor = nil
            bezelColor = NSColor(srgbRed: 0, green: 0.52, blue: 0.46, alpha: 1)
            font = .systemFont(ofSize: 12, weight: .medium)
            setAccessibilityLabel("\(command.title)，\(title)")
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self else { return event }
                guard event.type == .keyDown, event.window === self.window else {
                    self.finish()
                    if event.type == .leftMouseDown, event.window === self.window,
                       self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                        return nil
                    }
                    return event
                }
                if !event.isARepeat {
                    if event.keyCode == kVK_Escape {
                        self.finish()
                    } else if let message = self.hotKeys.record(event, for: self.command) {
                        self.title = message
                        self.setAccessibilityLabel(message)
                    } else {
                        self.finish()
                    }
                }
                return nil
            }
            guard monitor != nil else { refresh(); return }
            NotificationCenter.default.addObserver(self, selector: #selector(finish),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            hotKeys.unregisterAll()
        }

        @objc private func finish() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            hotKeys.registerAll()
            refresh()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { finish() }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}
