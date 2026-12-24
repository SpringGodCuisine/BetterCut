import AppKit
import AVFoundation
import ScreenCaptureKit

// Explicit integration test. The only eligible source is a new opaque window
// owned by this test process. No desktop filter, system audio or microphone.
@main @MainActor struct WindowRecordingTests {
    static func main() async {
        do {
            if #available(macOS 15, *) {
                try await run(native:true)
                try await run(native:true,ultrawide:true)
            }
            if #available(macOS 14.4, *) { try await run(native:false) }
        }
        catch { print(error); exit(1) }
    }

    @available(macOS 14.4, *)
    static func run(native: Bool,ultrawide: Bool = false) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect:CGRect(x:24,y:24,width:256,height:144),
                              styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.backgroundColor = .systemTeal
        window.hasShadow = false
        window.animationBehavior = .none
        window.title = "Better Cut · 录屏测试"
        window.orderBack(nil)
        window.display()
        defer { window.close() }
        try await Task.sleep(for:.milliseconds(250))
        let content = try await SCShareableContent.currentProcess
        guard let owned = content.windows.first(where:{
            Int($0.windowID) == window.windowNumber &&
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        }) else { throw RecordingError.target }
        let target = try RecordingChoice.window(owned.windowID).resolve(in:content)
        let filter = target.filter
        if let display = content.displays.first {
            // Check crop geometry without passing a display to a stream.
            let box = CGRect(x:48,y:32,width:112,height:76)
            let region = try RecordingChoice.display(display.displayID,box).resolve(in:content)
            let regionConfig = try region.configuration(options:RecordingOptions(),sound:RecordingSound())
            precondition(regionConfig.sourceRect == box && regionConfig.width > 0)
            print("Checked local crop, output",regionConfig.width,regionConfig.height)
        }
        if #available(macOS 15, *) {
            for system in [true,false] {
                for microphone in [true,false] {
                    let prefs = RecordingOptions(fps:60,cursor:true,clicks:true)
                    let audio = RecordingSound(system:system,microphone:microphone)
                    let flags = try target.configuration(options:prefs,sound:audio)
                    precondition(flags.capturesAudio == system && flags.captureMicrophone == microphone)
                    precondition(flags.minimumFrameInterval.timescale == 60 && flags.showMouseClicks)
                }
            }
        }
        let config = try target.configuration(options:RecordingOptions(area:.window,cursor:false),sound:RecordingSound())
        if ultrawide {
            // Stress the native encoder with the user's current HiDPI output
            // dimensions. Only the synthetic window is used as the input.
            config.width = 4096
            config.height = 1716
            config.minimumFrameInterval = CMTime(value:1,timescale:60)
        }
        print("Test window \(filter.contentRect) -> \(config.width) × \(config.height)")
        precondition(!config.capturesAudio && !config.showsCursor)
        if #available(macOS 15, *) { precondition(!config.captureMicrophone) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        if native && !ultrawide {
            // Exercise the same controller used after a user picks a window.
            let name = "BetterCut.MovieTests." + UUID().uuidString
            let suite = UserDefaults(suiteName:name)!
            defer { suite.removePersistentDomain(forName:name) }
            let prefs = Preferences(defaults:suite)
            prefs.folder = folder
            let control = RecordingControl(defaults:suite,prefs:prefs,keys:HotKeys(defaults:suite))
            let options = RecordingOptions(area:.window,delay:0,cursor:false)
            let box = control.prepareWindow(availableHeight:800)
            let initialHeight = box.contentView!.bounds.height
            precondition(initialHeight == RecordingLayout.height(hasMovie:false))
            box.close()
            let place = try RecordingFiles(folder:folder)
            var saved: RecordingResult?
            control.saved = { saved = $0 }
            control.prepare(.window(owned.windowID),content:content,options:options,sound:RecordingSound(),files:place)
            for _ in 0..<200 where control.phase != .recording { try await Task.sleep(for:.milliseconds(50)) }
            guard control.phase == .recording else { throw RecordingError.timedOut }
            try await Task.sleep(for:.milliseconds(1160))
            precondition(control.duration > 1 && control.phase == .recording)
            control.stop()
            control.stop()
            for _ in 0..<260 where control.busy { try await Task.sleep(for:.milliseconds(50)) }
            guard let saved, let url = saved.primary, saved.warning == nil, saved.duration >= 1,
                  control.phase == .idle, control.last?.primary == url else { throw RecordingError.noVideo }
            let reopened = control.prepareWindow(availableHeight:800)
            try await Task.sleep(for:.milliseconds(200))
            precondition(reopened.contentView!.bounds.height == RecordingLayout.height(hasMovie:true))
            precondition(reopened.contentView!.bounds.height > initialHeight)
            precondition(reopened.contentViewController!.view.bounds.height == reopened.contentView!.bounds.height)
            precondition(ScreenCaptureTag.contains(url))
            reopened.close()
            try FileManager.default.removeItem(at:url)
            print("Controller recorded and finalized one clip successfully.")
        }
        let batch = try RecordingFiles(folder:folder)
        let session = RecordingSession(files:batch) { url in
            if #available(macOS 15, *), native {
                return SystemRecordingClip(target:target,configuration:config,file:url)
            }
            return try CompatibilityRecordingClip(target:target,configuration:config,file:url)
        }
        var saved: RecordingResult?
        session.onCompletion = { saved = $0 }
        session.onChange = { print("session", $0) }
        func wait(_ desired: RecordingPhase) async throws {
            for _ in 0..<320 {
                if session.phase == desired { return }
                if let result = saved { throw RecordingError.failed(result.warning ?? "Unexpected stop") }
                try await Task.sleep(for:.milliseconds(50))
            }
            throw RecordingError.timedOut
        }
        window.backgroundColor = .systemRed
        window.display()
        session.start()
        try await wait(.recording)
        try await Task.sleep(for:.milliseconds(1050))
        session.pauseOrResume()
        try await wait(.paused)
        window.backgroundColor = .systemGreen
        window.display()
        let pausedAt = session.elapsed
        try await Task.sleep(for:.milliseconds(800))
        precondition(session.elapsed == pausedAt)
        window.backgroundColor = .systemBlue
        window.display()
        session.pauseOrResume()
        try await wait(.recording)
        try await Task.sleep(for:.milliseconds(1050))
        session.stop()
        for _ in 0..<320 where saved == nil { try await Task.sleep(for:.milliseconds(50)) }
        guard let saved, saved.warning == nil, let file = saved.primary else {
            throw RecordingError.failed(saved?.warning ?? "Movie not saved")
        }
        let contents = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        precondition(saved.files.count == 1 && contents == [file.lastPathComponent])
        precondition(ScreenCaptureTag.contains(file))
        let asset = AVURLAsset(url:file)
        let tracks = try await asset.loadTracks(withMediaType:.video)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        let duration = try await asset.load(.duration).seconds
        let size = try await tracks[0].load(.naturalSize)
        print("Video \(size) duration \(duration), audio tracks \(audio.count)")
        precondition(tracks.count == 1 && audio.isEmpty && duration > 1.8 && duration < 2.8)
        precondition(Int(size.width) == config.width && Int(size.height) == config.height)
        let generator = AVAssetImageGenerator(asset:asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for time in [0.35,1.65] {
            let (image,_) = try await generator.image(at:CMTime(seconds:time,preferredTimescale:600))
            let color = NSBitmapImageRep(cgImage:image).colorAt(x:image.width/2,y:image.height/2)!.usingColorSpace(.sRGB)!
            print("Sample \(time) red \(color.redComponent), blue \(color.blueComponent)")
            precondition(time < 1 ? color.redComponent > color.blueComponent : color.blueComponent > color.redComponent)
        }
    }
}
