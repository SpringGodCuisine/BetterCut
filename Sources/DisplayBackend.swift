import AppKit
import IOKit.graphics

@MainActor
protocol DisplayBackend {
    func read() -> [MonitorInfo]
    func set(_ mode: ScreenMode, on id: CGDirectDisplayID, permanent: Bool) throws
}

private enum DisplayError: LocalizedError {
    case disconnected, mirrored, unavailable, changed, configuration(CGError)

    var errorDescription: String? {
        switch self {
        case .disconnected: return "显示器已断开或发生变化，请重新选择。"
        case .mirrored: return "显示器正在镜像。请先在系统设置中关闭镜像。"
        case .unavailable: return "这台显示器当前无法使用所选模式，请重新选择。"
        case .changed: return "显示模式已被其他程序更改，请重新选择。"
        case .configuration(let error):
            return "macOS 未能切换显示模式（\(error.rawValue)）。请退出全屏应用后重试。"
        }
    }
}

private extension CGDisplayMode {
    var screenMode: ScreenMode {
        // Zero is unspecified or variable. Do not substitute a screen's maximum frame rate.
        let hz = Int(exactly: (refreshRate * 1000).rounded()) ?? 0
        return ScreenMode(width:width, height:height, pixelWidth:pixelWidth,
                          pixelHeight:pixelHeight, milliHz:max(0,hz))
    }

    var desktopChoice: Bool {
        let excluded = UInt32(kDisplayModeNeverShowFlag | kDisplayModeInterlacedFlag |
                              kDisplayModeRequiresPanFlag | kDisplayModeNotGraphicsQualityFlag)
        return isUsableForDesktopGUI() && ioFlags & excluded == 0 &&
               width > 0 && height > 0 && pixelWidth > 0 && pixelHeight > 0
    }
}

/// One transaction changes one display. Never use CGRestorePermanentDisplayConfiguration,
/// which could reset other displays or discard another app's session changes.
@MainActor
final class MacDisplayBackend: DisplayBackend {
    private struct Trial {
        let uid: String
        let original: CGDisplayMode
        let requested: ScreenMode
    }

    private var seen: [CGDirectDisplayID: (uid:String, current:ScreenMode)] = [:]
    private var trials: [CGDirectDisplayID: Trial] = [:]

    private func identity(_ id: CGDirectDisplayID) -> String? {
        guard CGDisplayIsOnline(id) != 0, CGDisplayIsActive(id) != 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil,uuid) else { return nil }
        return text as String
    }

    private func available(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String:true] as CFDictionary
        let list = CGDisplayCopyAllDisplayModes(id,options) ?? CGDisplayCopyAllDisplayModes(id,nil)
        return list as? [CGDisplayMode] ?? []
    }

    func read() -> [MonitorInfo] {
        var present: [CGDirectDisplayID: (uid:String, current:ScreenMode)] = [:]
        let displays = NSScreen.screens.compactMap { screen -> MonitorInfo? in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value,
                  let uid = identity(id), let current = CGDisplayCopyDisplayMode(id) else { return nil }
            let selected = current.screenMode
            var unique: Set<ScreenMode> = [selected]
            var modes = [selected]
            let visible = available(id)
            for option in visible where option.desktopChoice {
                let choice = option.screenMode
                if unique.insert(choice).inserted { modes.append(choice) }
            }
            for extra in ScaledModes.read(id,publicModes:visible) where unique.insert(extra.mode).inserted {
                modes.append(extra.mode)
            }
            present[id] = (uid,selected)
            return MonitorInfo(id:id, uid:uid, name:screen.localizedName,
                isMain:CGDisplayIsMain(id) != 0, builtIn:CGDisplayIsBuiltin(id) != 0,
                mirrored:CGDisplayIsInMirrorSet(id) != 0, current:selected, modes:modes)
        }
        seen = present
        trials = trials.filter {
            present[$0.key]?.uid == $0.value.uid && present[$0.key]?.current == $0.value.requested
        }
        return displays
    }

    func set(_ mode: ScreenMode, on id: CGDirectDisplayID, permanent: Bool) throws {
        guard let (uid, expected) = seen[id], identity(id) == uid,
              let current = CGDisplayCopyDisplayMode(id) else { throw DisplayError.disconnected }
        guard current.screenMode == expected else { throw DisplayError.changed }
        guard CGDisplayIsInMirrorSet(id) == 0 else { throw DisplayError.mirrored }

        let trial = trials[id]
        let restoring = !permanent && trial?.original.screenMode == mode
        enum Target { case quartz(CGDisplayMode), scaled(Int32) }
        let selected: Target
        if current.screenMode == mode {
            // Keep must still commit, even though preview already shows this mode.
            selected = .quartz(current)
        } else if permanent {
            throw DisplayError.changed
        } else {
            let options = available(id)
            if let extra = ScaledModes.read(id,publicModes:options).first(where:{ $0.mode == mode }) {
                selected = .scaled(extra.number)
            } else if restoring, let trial, trial.uid == uid, current.screenMode == trial.requested {
                // A dynamic HiDPI mode can disappear after switching away. Retain the
                // original object for this preview only, never reusing a reassigned ID.
                let originalID = trial.original.ioDisplayModeID
                if let native = options.first(where: { $0.ioDisplayModeID == originalID && $0.screenMode == mode }) {
                    selected = .quartz(native)
                } else if let equivalent = options.first(where: { $0.desktopChoice && $0.screenMode == mode }) {
                    selected = .quartz(equivalent)
                } else {
                    guard !options.contains(where: { $0.ioDisplayModeID == originalID }) else {
                        throw DisplayError.unavailable
                    }
                    selected = .quartz(trial.original)
                }
            } else if let fresh = options.first(where: { $0.desktopChoice && $0.screenMode == mode }) {
                selected = .quartz(fresh)
            } else {
                throw DisplayError.unavailable
            }
        }

        var transaction: CGDisplayConfigRef?
        let start = CGBeginDisplayConfiguration(&transaction)
        guard start == .success, let transaction else { throw DisplayError.configuration(start) }
        guard identity(id) == uid, CGDisplayIsInMirrorSet(id) == 0,
              CGDisplayCopyDisplayMode(id)?.screenMode == current.screenMode else {
            CGCancelDisplayConfiguration(transaction)
            throw DisplayError.changed
        }
        let change: CGError
        switch selected {
        case .quartz(let option):
            change = CGConfigureDisplayWithDisplayMode(transaction,id,option,nil)
        case .scaled(let number):
            change = ScaledModes.configure(transaction,display:id,number:number)
        }
        guard change == .success else {
            CGCancelDisplayConfiguration(transaction)
            throw DisplayError.configuration(change)
        }
        // Complete consumes the transaction even on failure. App-only changes are
        // reverted by Quartz if Better Cut terminates before confirmation.
        let result = CGCompleteDisplayConfiguration(transaction,permanent ? .permanently : .forAppOnly)
        guard result == .success else { throw DisplayError.configuration(result) }

        seen[id] = (uid,mode)
        if permanent || restoring {
            trials[id] = nil
        } else {
            trials[id] = Trial(uid:uid,original:current,requested:mode)
        }
    }
}

/// Quartz hides some real 2× modes as soon as they stop being current. On
/// systems offering the 212-byte CGS mode table, resolve those entries by
/// their dimensions and refresh rate on every transaction, never by saved ID.
/// These are optional, undocumented symbols; unknown layouts fall back to CG.
enum ScaledModes {
    private typealias Count = @convention(c) (UInt32,UnsafeMutablePointer<Int32>) -> Int32
    private typealias Describe = @convention(c) (UInt32,Int32,UnsafeMutableRawPointer,Int32) -> Int32
    private typealias Configure = @convention(c) (CGDisplayConfigRef?,UInt32,Int32) -> Int32
    private static func symbol<T>(_ name:String,as type:T.Type) -> T? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern:-2),name) else { return nil }
        return unsafeBitCast(address,to:T.self)
    }
    private static let count = symbol("CGSGetNumberOfDisplayModes",as:Count.self)
    private static let describe = symbol("CGSGetDisplayModeDescriptionOfLength",as:Describe.self)
    private static let configure = symbol("CGSConfigureDisplayMode",as:Configure.self)

    static func decode(_ words:[UInt32]) -> (mode:ScreenMode,number:Int32)? {
        guard words.count == 53, words[46] == 212, words[0] <= UInt32(Int32.max),
              words[52] == Float(2).bitPattern, words[2] >= 640, words[3] >= 480,
              words[2] <= 16384, words[3] <= 16384, words[50] == 2*words[2], words[51] == 2*words[3] else { return nil }
        let required = UInt32(kDisplayModeValidFlag | kDisplayModeSafeFlag)
        let invalid = UInt32(kDisplayModeNeverShowFlag | kDisplayModeRequiresPanFlag |
                             kDisplayModeNotGraphicsQualityFlag | kDisplayModeInterlacedFlag)
        guard words[48] & required == required, words[48] & invalid == 0 else { return nil }
        let rate = Int((Double(words[47]) * 1000 / 65536).rounded())
        guard rate > 0 && rate < 1_000_000 else { return nil }
        let mode = ScreenMode(width:Int(words[2]),height:Int(words[3]),
                              pixelWidth:Int(words[50]),pixelHeight:Int(words[51]),milliHz:rate)
        return (mode, Int32(words[0]))
    }

    static func read(_ id:CGDirectDisplayID, publicModes:[CGDisplayMode]) -> [(mode:ScreenMode,number:Int32)] {
        guard let count, let describe, configure != nil else { return [] }
        var total:Int32 = 0
        guard count(id,&total) == 0, (1...4096).contains(total) else { return [] }
        // Require a corresponding safe 1× UI size and rate on this display.
        let supported = Set(publicModes.filter { $0.desktopChoice }.map(\.screenMode))
        var extra:[(mode:ScreenMode,number:Int32)] = []
        for index in 0..<total {
            var words = [UInt32](repeating:0,count:53)
            let status = words.withUnsafeMutableBytes { describe(id,index,$0.baseAddress!,212) }
            guard status == 0, let match = decode(words) else { continue }
            let m = match.mode
            let base = ScreenMode(width:m.width,height:m.height,pixelWidth:m.width,
                                  pixelHeight:m.height,milliHz:m.milliHz)
            if supported.contains(base) && !supported.contains(m) { extra.append(match) }
        }
        return extra
    }

    static func configure(_ transaction: CGDisplayConfigRef, display:CGDirectDisplayID, number:Int32) -> CGError {
        guard let configure else { return .notImplemented }
        return CGError(rawValue:configure(transaction,display,number)) ?? .failure
    }
}
