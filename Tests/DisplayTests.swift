import AppKit

// All mode changes go to this in-memory backend. No NSScreen or CGDisplay calls.
@MainActor
private final class TestDisplays: DisplayBackend {
    struct Write: Equatable {
        let id: CGDirectDisplayID
        let mode: ScreenMode
        let permanent: Bool

        init(_ id: CGDirectDisplayID, _ mode: ScreenMode, permanent: Bool = false) {
            self.id = id
            self.mode = mode
            self.permanent = permanent
        }
    }

    var screens: [MonitorInfo]
    var writes: [Write] = []
    var rejectNext = false
    var ignoreNext = false

    init(_ list: [MonitorInfo]) { screens = list }
    func read() -> [MonitorInfo] { screens }
    func set(_ mode: ScreenMode, on id: CGDirectDisplayID, permanent: Bool) throws {
        writes.append(Write(id, mode, permanent: permanent))
        if rejectNext {
            rejectNext = false
            throw CocoaError(.featureUnsupported)
        }
        if ignoreNext { ignoreNext = false; return }
        guard let i = screens.firstIndex(where: { $0.id == id }) else { preconditionFailure("Offline screen") }
        let old = screens[i]
        precondition(!old.mirrored && old.modes.contains(mode), "Unexpected display change")
        screens[i] = MonitorInfo(id: id, uid: old.uid, name: old.name, isMain: old.isMain, builtIn: old.builtIn,
                                 mirrored: false, current: mode, modes: old.modes)
    }
}

@main @MainActor
struct DisplayTests {
    private static func mode(_ w: Int, _ h: Int, _ rate: Int, _ density: Int = 1) -> ScreenMode {
        ScreenMode(width: w, height: h, pixelWidth: w * density, pixelHeight: h * density, milliHz: rate)
    }

    static func main() {
        let initial = mode(1920,804,75000,2)
        // Simulate an entry omitted by the public Quartz list while another
        // mode is active. Reject malformed or non-desktop CGS records.
        var record = [UInt32](repeating:0,count:53)
        record[0] = 61; record[2] = 1920; record[3] = 804
        record[46] = 212; record[47] = 75 << 16; record[48] = 0x200003
        record[50] = 3840; record[51] = 1608; record[52] = Float(2).bitPattern
        precondition(ScaledModes.decode(record)?.mode == initial)
        record[47] = 60 << 16
        precondition(ScaledModes.decode(record)?.mode == mode(1920,804,60000,2))
        for index in [2,3,46,47,48,50,51,52] {
            var bad = record; bad[index] = 0
            precondition(ScaledModes.decode(bad) == nil)
        }
        precondition(ScaledModes.decode([1,2,3]) == nil)
        let normal = mode(1920,804,75000)
        let lower = mode(1720,720,60000,2)
        let faster = mode(1720,720,75000,2)
        let ultra = mode(3440,1440,60000)
        let fractional = mode(1920,804,59940)
        let automatic = mode(1280,720,0)
        let modes = [initial,normal,lower,faster,ultra,fractional,automatic,lower]
        func monitor(_ active: ScreenMode, id: CGDirectDisplayID = 1, uid: String = "first",
                     mirrored: Bool = false, options: [ScreenMode]? = nil) -> MonitorInfo {
            MonitorInfo(id: id, uid: uid, name: "Sample", isMain: id == 1, builtIn: false,
                        mirrored: mirrored, current: active, modes: options ?? modes)
        }
        let main = monitor(initial)
        let other = monitor(normal,id: 2,uid: "second",options: [normal,ultra])
        precondition(initial.isHiDPI && !normal.isHiDPI && initial.size.label == normal.size.label)
        precondition(initial.size.backing == "3840 × 1608")
        precondition(fractional.rateLabel == "59.94 Hz" && normal.rateLabel == "75 Hz")
        precondition(mode(1920,804,59941).rateLabel == "59.941 Hz" && automatic.rateLabel == "系统自动")
        precondition(main.sizes(hiDPI: true) == [lower.size,initial.size])
        precondition(main.variants(lower.size) == [faster,lower])
        precondition(main.variants(initial.size) == [initial])
        // Other-rate suggestions may change size, but must stay in the chosen
        // density and prefer the matching aspect ratio over the closest width.
        let mixed = monitor(initial,options:modes + [mode(1920,1080,60000,2)])
        precondition(mixed.otherRates(for:initial) == [lower])
        precondition(mixed.otherRates(for:lower).isEmpty)
        precondition(monitor(initial,options:[normal]).choices.contains(initial))
        let scaled = (6...14).map { mode(160 * $0,90 * $0,60000) }
        let presets = monitor(scaled[2],options: scaled + [normal]).presets(for:scaled[5])
        precondition(presets.count == 5 && presets.first == scaled[0].size && presets.last == scaled.last?.size)
        precondition(presets.contains(scaled[2].size) && presets.contains(scaled[5].size))

        let backend = TestDisplays([other,main])
        let control = DisplayControl(backend: backend)
        precondition(control.selected?.id == main.id && control.draft == initial && !control.canApply)
        control.chooseRate(60000)  // The low-density rate must not leak into HiDPI.
        control.chooseSize(mode(999,777,60000).size)
        control.apply()
        precondition(control.draft == initial && backend.writes.isEmpty)
        control.setHiDPI(false)
        precondition(control.draft == normal)
        control.chooseRate(59940)
        precondition(control.draft == fractional)
        control.chooseSize(ultra.size)
        control.setHiDPI(true)
        precondition(control.draft == initial) // No HiDPI at 3440 × 1440.
        control.setHiDPI(false)
        precondition(control.draft == ultra) // Toggling back recovers the exact prior selection.
        control.refresh()
        precondition(control.draft == ultra && control.canApply)
        control.selectMonitor(2)
        control.setHiDPI(true)
        precondition(control.draft == normal && !control.canApply && backend.writes.isEmpty)
        control.selectMonitor(1)
        control.chooseSize(lower.size)
        precondition(control.draft == faster)
        control.chooseRate(60000)
        precondition(control.draft == lower && control.canApply && backend.writes.isEmpty)
        control.apply()
        precondition(control.confirming && control.secondsLeft == 15 && !control.canApply)
        control.selectMonitor(2)
        control.reset()
        control.setHiDPI(false)
        control.apply()
        control.refresh()
        precondition(control.selected?.id == 1 && control.draft == lower && control.confirming)
        control.keep()
        control.revert()
        precondition(!control.confirming && !control.canApply && control.selected?.current == lower)
        precondition(backend.writes == [.init(1,lower),.init(1,lower,permanent:true)])
        control.chooseRate(75000)
        control.apply()
        control.revert()
        precondition(backend.writes.suffix(2) == [.init(1,faster),.init(1,lower)])
        precondition(control.draft == lower && !control.confirming && control.secondsLeft == 0)

        // No write to a mirror set or to an ID that has been reassigned to another device.
        backend.writes = []
        backend.screens = [monitor(lower,mirrored:true)]
        control.refresh()
        control.chooseRate(75000)
        control.apply()
        precondition(!control.canApply && backend.writes.isEmpty)
        backend.screens = []
        control.refresh()
        precondition(control.selected == nil && control.draft == nil && !control.canApply)
        backend.screens = [main]
        control.refresh()
        control.setHiDPI(false)
        backend.screens = [monitor(initial,uid:"replacement")]
        control.apply()
        precondition(backend.writes.isEmpty && !control.confirming)
        control.setHiDPI(false)
        control.apply()
        backend.screens = [monitor(normal,uid:"third")]
        control.revert()
        precondition(backend.writes == [.init(1,normal)] && !control.confirming)
        control.setHiDPI(true)
        control.apply()
        backend.screens = [monitor(ultra,uid:"third")]
        control.keep() // A different app has set another mode. Do not overwrite it.
        precondition(backend.writes == [.init(1,normal),.init(1,initial)])
        precondition(control.draft == ultra && !control.confirming)
        control.setHiDPI(true)
        control.apply()
        backend.screens = [other]
        control.refresh()
        control.revert()
        precondition(!control.confirming && control.selected?.id == 2 && backend.writes.count == 3)

        backend.screens = [main]
        backend.writes = []
        control.refresh()
        backend.rejectNext = true
        control.setHiDPI(false)
        control.apply()
        precondition(!control.confirming && control.warning && control.selected?.current == initial)
        backend.ignoreNext = true
        control.setHiDPI(false)
        control.apply()
        precondition(!control.confirming && control.warning && control.selected?.current == initial)
        control.setHiDPI(false)
        control.apply()
        backend.rejectNext = true
        control.keep()
        precondition(backend.writes.suffix(2) == [.init(1,normal,permanent:true),.init(1,initial)])
        precondition(!control.confirming && control.warning && control.selected?.current == initial)

        // A missing choice between opening the menu and applying cannot be tried.
        backend.writes = []
        control.setHiDPI(false)
        backend.screens = [monitor(initial,options:[initial])]
        control.apply()
        precondition(backend.writes.isEmpty && !control.confirming && control.draft == initial)
        backend.screens = [main]
        control.refresh()
        control.setHiDPI(false)
        control.apply()
        backend.rejectNext = true
        control.revert()
        precondition(control.warning && !control.confirming && control.draft == normal)
        precondition(backend.writes == [.init(1,normal),.init(1,initial)])

        let timed = TestDisplays([main])
        let preview = DisplayControl(backend: timed,previewSeconds:1)
        preview.setHiDPI(false)
        preview.apply()
        precondition(preview.confirming && preview.secondsLeft == 1)
        RunLoop.main.run(until:Date().addingTimeInterval(1.5))
        precondition(timed.writes == [.init(1,normal),.init(1,initial)])
        precondition(!preview.confirming && preview.draft == initial && !preview.canApply)
        print("Display selection, HiDPI, refresh rates, hot-plug, failed commits and timed rollback passed (mock only)")
    }
}
