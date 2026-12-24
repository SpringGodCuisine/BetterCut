import Foundation
import ScreenCaptureKit

enum RecordingPhase: Equatable {
    case idle, preparing, selecting, countdown(Int)
    case starting, recording, pausing, paused, stopping, saving

    var cancellable: Bool {
        switch self {
        case .preparing,.selecting,.countdown: return true
        default: return false
        }
    }

    func title(elapsed: TimeInterval) -> String {
        switch self {
        case .idle: return "录屏"
        case .preparing: return "准备录制"
        case .selecting: return "选择范围"
        case .countdown(let n): return "\(n)"
        case .starting: return "正在启动"
        case .recording,.paused: return RecordingClock.label(elapsed)
        case .pausing: return "正在暂停"
        case .stopping: return "正在停止"
        case .saving: return "正在保存"
        }
    }
}

@MainActor final class RecordingSession {
    typealias MakeClip = (URL) throws -> RecordingClip
    private let makeClip: MakeClip
    private var files: RecordingFiles
    private var clip: RecordingClip?
    private var began: TimeInterval?
    private var accumulated: TimeInterval = 0
    private var interruption: String?
    private var monitor: Task<Void,Never>?
    private(set) var phase: RecordingPhase = .idle { didSet { onChange?(phase) } }
    var onChange: ((RecordingPhase) -> Void)?
    var onCompletion: ((RecordingResult) -> Void)?
    var elapsed: TimeInterval {
        accumulated + (began.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
    }

    init(files: RecordingFiles, makeClip: @escaping MakeClip) {
        self.files = files
        self.makeClip = makeClip
    }

    func start() {
        guard (phase == .idle || phase == .paused), clip == nil else { return }
        phase = .starting
        do {
            let recording = try makeClip(files.newPart())
            clip = recording
            recording.onStarted = { [weak self,weak recording] in
                guard let self, self.clip === recording, self.phase == .starting else { return }
                self.began = ProcessInfo.processInfo.systemUptime
                self.phase = .recording
                self.checkStorage()
            }
            recording.onFinished = { [weak self,weak recording] error in
                guard let self, self.clip === recording else { return }
                self.endedPart(error)
            }
            try recording.start()
        } catch {
            endedPart(error)
        }
    }

    func pauseOrResume() {
        if phase == .recording {
            freezeTime()
            phase = .pausing
            clip?.stop()
        } else if phase == .paused {
            start()
        }
    }

    func stop(reason: String? = nil) {
        guard ![.idle,.stopping,.saving].contains(phase) else { return }
        interruption = reason
        freezeTime()
        let alreadyStopping = phase == .pausing
        phase = .stopping
        if let clip {
            if !alreadyStopping { clip.stop() }
        } else { save() }
    }

    private func freezeTime() {
        accumulated = elapsed
        began = nil
        monitor?.cancel()
        monitor = nil
    }

    private func checkStorage() {
        let folder = files.folder
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(4)) } catch { return }
                let low = await Task.detached(priority:.utility) {
                    do { try RecordingFiles.checkSpace(in:folder); return false }
                    catch { return true }
                }.value
                guard !Task.isCancelled, self?.phase == .recording else { return }
                if low { self?.stop(reason:RecordingError.disk.localizedDescription); return }
            }
        }
    }

    private func endedPart(_ error: Error?) {
        freezeTime()
        clip?.onStarted = nil
        clip?.onFinished = nil
        clip = nil
        if phase == .pausing, error == nil {
            phase = .paused
            return
        }
        if let error, interruption == nil {
            let code = error as NSError
            // The user may stop via the macOS sharing indicator.
            if code.domain != SCStreamError.errorDomain || code.code != SCStreamError.Code.userStopped.rawValue {
                interruption = error.localizedDescription
            }
        }
        save()
    }

    private func save() {
        guard phase != .saving else { return }
        phase = .saving
        let batch = files
        Task {
            let result = await batch.finalize()
            let messages = [interruption,result.warning].compactMap { $0 }
            onCompletion?(RecordingResult(files:result.files,duration:result.duration,
                                           warning:messages.isEmpty ? nil : messages.joined(separator:"\n")))
            onCompletion = nil
            onChange = nil
        }
    }
}
