import AppKit
import AVFoundation
import ScreenCaptureKit

enum RecordingArea: String, CaseIterable, Codable {
    case region = "选定区域", window = "单个窗口", screen = "整个屏幕"
    var title: String {
        switch self {
        case .region: return "区域录屏"
        case .window: return "窗口录屏"
        case .screen: return "全屏录屏"
        }
    }
    var symbol: String {
        switch self {
        case .region: return "rectangle.dashed"
        case .window: return "macwindow"
        case .screen: return "display"
        }
    }
    var startTitle: String {
        switch self {
        case .region: return "选择区域并录制"
        case .window: return "选择窗口并录制"
        case .screen: return "开始录制"
        }
    }
}

struct RecordingOptions: Codable, Equatable {
    enum Quality: String, CaseIterable, Codable {
        case native = "原始清晰度", compact = "最高 1080p"
        // H.264 output has a fixed size throughout the recording, including
        // when a window moves to a different screen or resizes.
        func pixels(for points: CGSize, scale: CGFloat) throws -> CGSize {
            let w = points.width * scale, h = points.height * scale
            guard w.isFinite, h.isFinite, min(w,h) > 0 else { throw RecordingError.small }
            let limit: CGSize = self == .native ? CGSize(width:4096,height:2304) : CGSize(width:1920,height:1080)
            let factor = min(1, limit.width/max(w,h), limit.height/min(w,h))
            let size = CGSize(width:floor(w*factor/2)*2, height:floor(h*factor/2)*2)
            guard min(size.width,size.height) >= 32 else { throw RecordingError.small }
            return size
        }
    }
    var area: RecordingArea = .region
    var quality: Quality = .native
    var fps = 30
    var delay = 3
    var cursor = true
    var clicks = false

    static let key = "recording.options.v1"
    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey:key),
              let saved = try? JSONDecoder().decode(Self.self,from:data),
              [30,60].contains(saved.fps), [0,3,5].contains(saved.delay) else { return Self() }
        return saved
    }
}

// Sound choices belong to the current recording. Never persist them in defaults.
struct RecordingSound: Equatable {
    var system = false
    var microphone = false
    var label: String {
        switch (system,microphone) {
        case (false,false): return "静音"
        case (true,false): return "系统声音"
        case (false,true): return "麦克风"
        case (true,true): return "系统声音和麦克风"
        }
    }
}

enum RecordingError: LocalizedError {
    case small, target, noVideo, disk, microphone, microphoneDenied, timedOut, failed(String)
    var errorDescription: String? {
        switch self {
        case .small: return "录制范围太小，请重新选择大一点的区域或窗口。"
        case .target: return "所选窗口或显示器已不可用，请重新选择录制范围。"
        case .noVideo: return "没有录到可播放的画面，请选择其他窗口或稍后再试。"
        case .disk: return "保存位置的可用空间不足。请清理空间或选择其他文件夹。"
        case .microphone: return "没有可用的麦克风。请接入麦克风，或关闭麦克风选项。"
        case .microphoneDenied: return "请在「系统设置 → 隐私与安全性 → 麦克风」中允许 Better Cut，或关闭麦克风选项。"
        case .timedOut: return "等待录屏服务响应超时。请检查录屏权限和可用空间。"
        case .failed(let message): return message
        }
    }
}

struct RecordingTarget {
    private static let black = CGColor(gray:0,alpha:1)
    let filter: SCContentFilter
    var crop: CGRect?
    var windowID: CGWindowID?
    var displayID: CGDirectDisplayID?

    @MainActor
    func configuration(options: RecordingOptions, sound: RecordingSound) throws -> SCStreamConfiguration {
        let scale = CGFloat(filter.pointPixelScale)
        let size = try options.quality.pixels(for:crop?.size ?? filter.contentRect.size,scale:scale)
        let config = SCStreamConfiguration()
        config.streamName = "Better Cut"
        config.width = Int(size.width)
        config.height = Int(size.height)
        if let crop { config.sourceRect = crop }
        config.minimumFrameInterval = CMTime(value:1,timescale:CMTimeScale(options.fps))
        config.queueDepth = 4
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = true
        config.backgroundColor = Self.black
        config.showsCursor = options.cursor
        config.capturesAudio = sound.system
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        if #available(macOS 15.0, *) {
            config.captureMicrophone = sound.microphone
            config.showMouseClicks = options.cursor && options.clicks
            if config.showMouseClicks { config.pixelFormat = kCVPixelFormatType_32BGRA }
        }
        return config
    }
}

@MainActor protocol RecordingClip: AnyObject {
    var onStarted: (() -> Void)? { get set }
    var onFinished: ((Error?) -> Void)? { get set }
    func start() throws
    func stop()
}

// One stream per continuous stretch. Pausing releases capture and microphone.
// Don't publish the file when stopCapture returns. The writer finishes later.
@available(macOS 15.0, *)
@MainActor final class SystemRecordingClip: NSObject, RecordingClip, SCRecordingOutputDelegate {
    var onStarted: (() -> Void)?
    var onFinished: ((Error?) -> Void)?
    private let stream: SCStream
    private var output: SCRecordingOutput!
    private var started = false
    private var ready = false
    private var stopping = false
    private var completed = false
    private var interrupted: Error?
    private var watchdog: Task<Void,Never>?
    private let relay = StreamRelay()

    init(target: RecordingTarget, configuration: SCStreamConfiguration, file: URL) {
        stream = SCStream(filter:target.filter,configuration:configuration,delegate:relay)
        super.init()
        relay.sink = { [weak self] error in self?.interruptedBySystem(error) }
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = file
        settings.videoCodecType = .h264
        settings.outputFileType = .mp4
        if #available(macOS 27.0, *) { settings.mixesAudioWithMicrophone = true }
        output = SCRecordingOutput(configuration:settings,delegate:self)
    }

    func start() throws {
        try stream.addRecordingOutput(output)
        armWatchdog()
        stream.startCapture { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.finish(error)
                } else {
                    self.ready = true
                    if self.completed || self.stopping { self.endStream() }
                }
            }
        }
    }

    func stop() {
        guard !completed, !stopping else { return }
        stopping = true
        armWatchdog()
        if ready { endStream() }
    }

    private func endStream() {
        stream.stopCapture { [weak self] error in
            if let error { Task { @MainActor in self?.interruptedBySystem(error) } }
        }
    }

    private func armWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            guard let self, !completed else { return }
            endStream()
            finish(interrupted ?? RecordingError.timedOut)
        }
    }

    private func interruptedBySystem(_ error: Error) {
        guard !completed else { return }
        if !stopping { interrupted = error }
        stopping = true
        armWatchdog()
    }

    private func finish(_ error: Error?) {
        guard !completed else { return }
        completed = true
        watchdog?.cancel()
        if !stopping && ready { stream.stopCapture(completionHandler:nil) }
        let callback = onFinished
        onStarted = nil
        onFinished = nil
        callback?(error ?? interrupted)
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard !self.stopping, !self.completed, !self.started else { return }
            self.started = true
            self.watchdog?.cancel()
            self.onStarted?()
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(nil) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(error) }
    }
}

private final class StreamRelay: NSObject, SCStreamDelegate {
    @MainActor var sink: ((Error) -> Void)?
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.sink?(error) }
    }
}
