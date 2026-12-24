import AppKit
import Combine

@MainActor
final class DisplayControl: ObservableObject {
    private struct Trial {
        let id: CGDirectDisplayID
        let uid: String
        let original: ScreenMode
        let target: ScreenMode
        let deadline: ContinuousClock.Instant
    }
    private let backend: DisplayBackend
    let previewSeconds: Int
    @Published private(set) var monitors: [MonitorInfo] = []
    @Published private(set) var draft: ScreenMode?
    @Published private(set) var secondsLeft = 0
    @Published private(set) var message: String?
    @Published private(set) var warning = false
    @Published private var trial: Trial?
    @Published private var selectedID: CGDirectDisplayID?
    private var ticker: Task<Void,Never>?
    private var switching = false
    private var priorDensity: ScreenMode?

    init(backend: DisplayBackend, previewSeconds: Int = 15) {
        self.backend = backend
        self.previewSeconds = max(1,previewSeconds)
        refresh()
    }

    var selected: MonitorInfo? { monitors.first { $0.id == selectedID } }
    var confirming: Bool { trial != nil }
    var original: ScreenMode? { trial?.original }
    var canApply: Bool {
        guard let info = selected, let draft, !info.mirrored, !confirming, !switching else { return false }
        return info.current != draft && info.modes.contains(draft)
    }

    private func note(_ text: String?, error: Bool = false) {
        message = text
        warning = error
    }

    /// Re-read when a display is reconnected or another utility changes modes.
    /// Do not move a pending edit to another monitor, even if macOS reuses an ID.
    func refresh() {
        guard !switching else { return }
        let old = selected
        let fresh = backend.read()
        monitors = fresh
        if let trial {
            guard let active = matching(trial, in:fresh), active.current == trial.target else {
                finish(fresh,text:"显示配置已在外部改变，预览已结束。",error:true)
                return
            }
            return
        }
        if let old, let same = fresh.first(where:{ $0.id == old.id && $0.uid == old.uid }) {
            if old.current != same.current || old.mirrored != same.mirrored ||
                draft.map({ !same.choices.contains($0) }) != false {
                let edited = draft != old.current
                reset()
                if edited { note("显示配置已改变，请重新选择。",error:true) }
            }
        } else {
            selectedID = (fresh.first { $0.isMain } ?? fresh.first)?.id
            reset()
        }
    }

    func selectMonitor(_ id:CGDirectDisplayID) {
        guard !confirming, !switching, monitors.contains(where:{ $0.id == id }) else { return }
        selectedID = id
        reset()
    }

    func reset() {
        guard !confirming, !switching else { return }
        draft = selected?.current
        priorDensity = nil
        note(nil)
    }
    func chooseSize(_ size: ScreenSize) {
        guard !confirming, !switching, let info = selected, !info.mirrored, let draft,
              let next = info.nearest(size,to:draft.milliHz) else { return }
        self.draft = next
        priorDensity = nil
        note(nil)
    }
    func chooseRate(_ rate: Int) {
        guard !confirming, !switching, let info = selected, !info.mirrored, let draft,
              let next = info.variants(draft.size).first(where:{ $0.milliHz == rate }) else { return }
        self.draft = next
        priorDensity = nil
        note(nil)
    }
    func setHiDPI(_ enabled:Bool) {
        guard !confirming, !switching, let info = selected, !info.mirrored, let draft,
              draft.isHiDPI != enabled else { return }
        if let priorDensity, priorDensity.isHiDPI == enabled, info.choices.contains(priorDensity) {
            self.draft = priorDensity
        } else if let mode = info.changingDensity(of:draft,to:enabled) {
            self.draft = mode
        } else { return }
        priorDensity = draft
        note(nil)
    }

    func apply() {
        guard canApply, let info = selected, let draft else { return }
        let snapshot = backend.read()
        guard let live = snapshot.first(where:{ $0.id == info.id && $0.uid == info.uid }),
              !live.mirrored, live.current == info.current, live.modes.contains(draft) else {
            finish(snapshot,text:"显示器或可用模式已改变，请重新选择。",error:true)
            return
        }
        switching = true
        note(nil)
        do {
            try backend.set(draft,on:info.id,permanent:false)
            let fresh = backend.read()
            let test = Trial(id:info.id,uid:info.uid,original:info.current,target:draft,
                             deadline:ContinuousClock.now.advanced(by:.seconds(previewSeconds)))
            guard matching(test,in:fresh)?.current == draft else {
                finish(fresh,text:"系统未切换到选定模式，已刷新当前设置。",error:true)
                return
            }
            monitors = fresh
            secondsLeft = previewSeconds
            trial = test
            switching = false
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(125)) } catch { return }
                    guard self?.tick() == true else { return }
                }
            }
        } catch {
            finish(backend.read(),text:"预览失败。\(error.localizedDescription)",error:true)
        }
    }

    private func tick() -> Bool {
        guard let trial else { return false }
        let remaining = ContinuousClock.now.duration(to:trial.deadline)
        if remaining <= .zero { revert(); return false }
        let parts = remaining.components
        let countdown = Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
        if secondsLeft != countdown { secondsLeft = countdown }
        return true
    }
    private func matching(_ test:Trial, in list:[MonitorInfo]) -> MonitorInfo? {
        list.first { $0.id == test.id && $0.uid == test.uid && !$0.mirrored }
    }
    func keep() {
        guard let trial, !switching else { return }
        guard ContinuousClock.now < trial.deadline else { revert(); return }
        let live = backend.read()
        guard matching(trial,in:live)?.current == trial.target else {
            finish(live,text:"显示配置已改变，没有保存预览设置。",error:true)
            return
        }
        switching = true
        do {
            // Even though the display already shows the preview, commit a new
            // transaction so the selection can outlive this process.
            try backend.set(trial.target,on:trial.id,permanent:true)
            let fresh = backend.read()
            let accepted = matching(trial,in:fresh)?.current == trial.target
            finish(fresh,text:accepted ? "已保留显示设置" : "系统未保留选定模式，请检查当前设置。",error:!accepted)
        } catch {
            switching = false
            restore(trial,afterFailure:true)
        }
    }
    func revert() {
        guard let trial, !switching else { return }
        restore(trial,afterFailure:false)
    }

    private func restore(_ test:Trial, afterFailure:Bool) {
        switching = true
        let live = backend.read()
        guard let screen = matching(test,in:live), screen.current == test.target else {
            finish(live,text:"显示配置已改变，已停止预览。",error:true)
            return
        }
        do {
            try backend.set(test.original,on:test.id,permanent:false)
            let fresh = backend.read()
            if matching(test,in:fresh)?.current == test.original {
                finish(fresh,text:afterFailure ? "保存失败，已还原原设置。" : "已还原原设置",error:afterFailure)
            } else {
                finish(fresh,text:"未能确认还原结果，请检查系统显示设置。",error:true)
            }
        } catch {
            finish(backend.read(),text:"还原失败，请退出 Better Cut 结束临时模式。",error:true)
        }
    }

    private func finish(_ fresh:[MonitorInfo], text:String, error:Bool = false) {
        ticker?.cancel()
        ticker = nil
        switching = false
        trial = nil
        secondsLeft = 0
        monitors = fresh
        if selected == nil { selectedID = (fresh.first { $0.isMain } ?? fresh.first)?.id }
        reset()
        note(text,error:error)
    }
}
