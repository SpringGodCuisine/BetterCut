import AppKit
import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

private final class FakeLogin: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registrationResult: SMAppService.Status = .enabled
    var calls: [Bool] = []
    var failing = false
    func register() throws {
        calls.append(true)
        if failing { throw CocoaError(.fileWriteNoPermission) }
        status = registrationResult
    }
    func unregister() throws {
        calls.append(false)
        if failing { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}


@MainActor private final class TrialDisplay:DisplayBackend {
    let standard = ScreenMode(width:1920,height:804,pixelWidth:3840,pixelHeight:1608,milliHz:75000)
    let smaller = ScreenMode(width:1720,height:720,pixelWidth:3440,pixelHeight:1440,milliHz:60000)
    var staged = false
    func read() -> [MonitorInfo] {
        [MonitorInfo(id:1,uid:"trial",name:"E35Q40",isMain:true,builtIn:false,mirrored:false,
                     current:staged ? smaller : standard,modes:[standard,smaller])]
    }
    func set(_ mode:ScreenMode,on id:CGDirectDisplayID,permanent:Bool) throws { staged = mode == smaller }
}

@main @MainActor
struct StudioTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let suite = "BetterCut.Tests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
        let service = FakeLogin()
        let login = LoginItem(service:service)
        let studio = try Studio(defaults:preferences,resources:root.appendingPathComponent("build"),login:login)
        let example = studio.example
        precondition(example.width == 1800 && example.height == 780)
        precondition(example.preview.width == 800)
        let imported = try Shot.open(example.png)
        precondition(imported.width == example.width && imported.height == example.height)
        do {
            _ = try Shot.open(Data([42,43,44]))
            fatalError("invalid image must be rejected")
        } catch CutError.invalidImage {}
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try example.copy(to:board)
        precondition(board.data(forType:.png) == example.png)
        guard let tiff = board.data(forType:.tiff), NSBitmapImageRep(data:tiff)?.pixelsWide == example.width else {
            fatalError("TIFF representation missing")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let subdir = dir.appendingPathComponent("截屏",isDirectory:true)
        precondition(studio.prefs.defaultFolder && studio.prefs.folder.path == SaveLocation.desktop.path)
        precondition(studio.prefs.folderLabel == "桌面")
        precondition(preferences.object(forKey:"folder") == nil)
        do {
            _ = try example.save(in:subdir)
            fatalError("Should not create a directory")
        } catch CocoaError.fileNoSuchFile {}
        precondition(!FileManager.default.fileExists(atPath:subdir.path))
        let capture = try Shot(png:example.png,isScreenCapture:true)
        let file = try capture.save(in:dir)
        precondition(Shot.hasCaptureTag(file))
        let annotated = try Shot(image:capture.original(),isScreenCapture:capture.isScreenCapture)
        let tagged = root.appendingPathComponent("build/CaptureTest.png")
        try annotated.write(to:tagged,options:.atomic)
        precondition(Shot.hasCaptureTag(tagged))
        do {
            try SaveLocation.checkDirectory(file)
            fatalError("Existing file must not be used as a directory")
        } catch CocoaError.fileWriteFileExists {}
        let date = Date()
        let first = try example.save(in:dir,at:date)
        let next = try imported.save(in:dir,at:date)
        precondition(!Shot.hasCaptureTag(first) && !Shot.hasCaptureTag(next))
        let firstData = try Data(contentsOf:first)
        precondition(first != next && firstData == example.png)
        precondition(CaptureProcess.arguments(for:.window,shadows:false,output:first).suffix(4) == ["-i","-W","-o",first.path])
        precondition(CaptureProcess.arguments(for:.region,shadows:true,output:first).suffix(2) == ["-i",first.path])
        precondition(CaptureProcess.arguments(for:.screen,shadows:true,output:first).suffix(2) == ["-m",first.path])
        let bounds = CGRect(x:-1720,y:-80,width:860,height:360)
        let specified = CaptureProcess.arguments(for:.region,shadows:true,output:first,region:bounds)
        precondition(specified.contains("-R-1720,-80,860,360") && !specified.contains("-i"))
        let cancelled = CaptureProcess()
        cancelled.cancel()
        do {
            _ = try cancelled.capture(.screen,shadows:false)
            fatalError("canceled capture attempted")
        } catch is CancellationError {}
        precondition(studio.prefs.autoCopy && !studio.prefs.autoSave && studio.prefs.keepRecent && studio.prefs.showPreview)
        studio.prefs.folder = dir
        precondition(Preferences(defaults:preferences).folder.path == dir.path)
        studio.prefs.folder = SaveLocation.desktop

        let panel = Dashboard(studio:studio,keys:studio.keys,prefs:studio.prefs)
        try snapshot(panel,"Dashboard")
        precondition(studio.keys.label(for:.record) == "⌥⌘6")
        precondition(!studio.recorder.busy && !studio.recorder.visible && studio.recorder.phase == .idle)
        let customSuite = "BetterCut.Keys.\(UUID().uuidString)"
        let custom = UserDefaults(suiteName:customSuite)!
        defer { custom.removePersistentDomain(forName:customSuite) }
        func oldShortcut(key: String,code: Int) throws -> Data {
            try JSONSerialization.data(withJSONObject:["region",["code":code,"modifiers":optionKey | cmdKey,"key":key]])
        }
        custom.set(try oldShortcut(key:"6",code:kVK_ANSI_6),forKey:"cut.shortcuts.v1")
        let occupied = HotKeys(defaults:custom)
        precondition(occupied.label(for:.region) == "⌥⌘6" && occupied.label(for:.record) == "未设置")
        custom.removeObject(forKey:"cut.shortcuts.includesRecording")
        custom.set(try oldShortcut(key:"8",code:kVK_ANSI_8),forKey:"cut.shortcuts.v1")
        let upgraded = HotKeys(defaults:custom)
        precondition(upgraded.label(for:.region) == "⌥⌘8" && upgraded.label(for:.record) == "⌥⌘6")
        precondition(upgraded.label(for:.window) == "未设置")
        custom.set(try oldShortcut(key:"8",code:kVK_ANSI_8),forKey:"cut.shortcuts.v1")
        precondition(HotKeys(defaults:custom).label(for:.record) == "未设置")
        precondition(CaptureProcess.arguments(for:.record,shadows:false,output:first).isEmpty)
        let recorder = RecordingPane(control:studio.recorder,prefs:studio.prefs,keys:studio.keys)
        let live = studio.recorder.prepareWindow(availableHeight:812)
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        live.contentView?.layoutSubtreeIfNeeded()
        let expected = RecordingLayout.height(hasMovie:false)
        precondition(live.contentView!.bounds.size == CGSize(width:438,height:expected))
        precondition(live.contentViewController!.view.bounds.height == expected)
        precondition(live.frame.height > expected)
        try snapshot(recorder,"Recording")
        live.close()
        let compact = studio.recorder.prepareWindow(availableHeight:432)
        precondition(compact.contentView!.bounds.height == 370)
        try snapshot(recorder,"RecordingCompact")
        compact.close()
        let reopenedBox = studio.recorder.prepareWindow(availableHeight:812)
        precondition(reopenedBox.contentView!.bounds.height == expected)
        print("Real AppKit recording window, compact display, close and reopen checks passed")
        studio.recorder.options.area = .screen
        studio.recorder.options.fps = 60
        studio.recorder.sound = RecordingSound(system:true,microphone:true)
        studio.recorder.options.clicks = true
        try snapshot(recorder,"RecordingDark",dark:true)
        let reopened = RecordingControl(defaults:preferences,prefs:studio.prefs,keys:studio.keys)
        precondition(reopened.options == studio.recorder.options && reopened.sound == RecordingSound())
        studio.recorder.options.area = .window
        try snapshot(recorder,"RecordingWindow")
        studio.recorder.options = RecordingOptions()
        studio.recorder.sound = RecordingSound()
        let movieNotice = Feedback(message:"录屏已保存 · 01:23",symbol:"film",file:dir.appendingPathComponent("Sample.mp4"))
        try snapshot(PreviewCard(shot:nil,feedback:movieNotice,action:{_ in},close:{}),"RecordingNotice")
        let displayPane = DisplayPane(control:studio.displays,image:studio.example.preview)
        try snapshot(displayPane.frame(width:510,height:536),"Display")
        if let current = studio.displays.draft { studio.displays.setHiDPI(!current.isHiDPI) }
        try snapshot(displayPane.frame(width:510,height:536),"DisplayDark",dark:true)
        studio.displays.reset()
        let displayWindow = DisplayWindow(control:studio.displays,image:studio.example.preview)
        precondition(displayWindow.window!.contentView!.bounds.width >= 438)
        displayWindow.close()
        let fake = TrialDisplay()
        let trial = DisplayControl(backend:fake)
        let trialWindow = DisplayWindow(control:trial,image:example.preview)
        trial.chooseSize(fake.smaller.size)
        trial.apply()
        precondition(trial.confirming && fake.staged)
        try snapshot(DisplayPane(control:trial,image:example.preview).frame(width:438,height:325),"Confirmation")
        trialWindow.close()
        precondition(!trial.confirming && !fake.staged)
        try snapshot(panel,"DashboardDark",dark:true)
        try snapshot(PreviewCard(shot:example,feedback:Feedback(message:"已复制到剪贴板"),action:{_ in},close:{}),"Preview")
        try snapshot(SettingsPane(studio:studio,keys:studio.keys,prefs:studio.prefs),"Settings")
        precondition(!login.enabled && !login.pending && service.calls.isEmpty)
        login.setEnabled(true)
        login.setEnabled(true)
        precondition(login.enabled && service.calls == [true])
        service.failing = true
        login.setEnabled(false)
        precondition(login.enabled && login.failure != nil)
        service.failing = false
        login.setEnabled(false)
        precondition(!login.enabled && login.failure == nil)
        service.registrationResult = .requiresApproval
        login.setEnabled(true)
        precondition(!login.enabled && login.pending)
        login.setEnabled(false)
        precondition(login.status == .notRegistered)
        service.failing = true
        login.setEnabled(true)
        precondition(!login.enabled && login.failure != nil)
        service.status = .enabled
        login.refresh()
        precondition(login.enabled && login.failure == nil)
        service.status = .notRegistered
        login.refresh()
        precondition(!login.enabled && service.calls == [true,false,false,true,false,true])
        print("Mock login-item switch and default folder checks passed")
        for _ in 0...7 { studio.recent.append(try Shot(png:example.png)) }
        precondition(studio.recent.shots.count == 6)
        let oldest = studio.recent.shots[5]
        studio.recent.select(oldest)
        precondition(studio.recent.current?.id == oldest.id)
        studio.recent.remove(oldest)
        precondition(studio.recent.current?.id == studio.recent.shots[0].id)
        studio.permitted = true
        studio.delay = 3
        try snapshot(panel,"History")
        studio.clearRecent()
        precondition(studio.recent.current == nil && studio.recent.shots.isEmpty)
        print("Image, PNG, pasteboard, file, history, preferences, capture arguments, cancellation and UI checks passed")
        let text = try example.text()
        print("Vision OCR: \(text)")
        precondition(text.contains("山") || text.localizedCaseInsensitiveContains("ALPINE"))
    }

    static func snapshot<V:View>(_ view:V, _ name:String, dark:Bool = false) throws {
        let screen = NSHostingView(rootView:view.environment(\.colorScheme,dark ? .dark : .light))
        let size = screen.fittingSize
        let w = NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        w.backgroundColor = .windowBackgroundColor
        let base = NSView(frame:w.contentView!.bounds)
        base.wantsLayer = true
        base.layer?.backgroundColor = dark ? NSColor(white:0.16,alpha:1).cgColor : NSColor(white:0.93,alpha:1).cgColor
        w.contentView = base
        screen.frame = base.bounds
        base.addSubview(screen)
        base.layoutSubtreeIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(0.12))
        base.displayIfNeeded()
        let rep = base.bitmapImageRepForCachingDisplay(in:base.bounds)!
        base.cacheDisplay(in:base.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/\(name).png"))
        print("Rendered \(name) \(size.width) × \(size.height) pt")
        w.close()
    }
}
