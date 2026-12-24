import AVFoundation
import ScreenCaptureKit

// macOS 14 has SCStream but predates SCRecordingOutput. Use the same selection,
// session clock and pause/save paths, with an AVAssetWriter for each clip.
@MainActor final class CompatibilityRecordingClip: RecordingClip {
    var onStarted: (() -> Void)?
    var onFinished: ((Error?) -> Void)?
    private let stream: SCStream
    private let output: StreamWriter
    private var ready = false
    private var stopping = false
    private var ended = false
    private var timeout: Task<Void,Never>?

    init(target: RecordingTarget, configuration: SCStreamConfiguration, file: URL) throws {
        output = try StreamWriter(configuration,file:file)
        stream = SCStream(filter:target.filter,configuration:configuration,delegate:output)
        output.started = { [weak self] in
            guard let self, !self.stopping, !self.ended else { return }
            self.timeout?.cancel()
            self.onStarted?()
        }
        output.failed = { [weak self] error in self?.finish(error) }
    }

    func start() throws {
        try stream.addStreamOutput(output,type:.screen,sampleHandlerQueue:output.queue)
        if output.hasAudio { try stream.addStreamOutput(output,type:.audio,sampleHandlerQueue:output.queue) }
        try output.begin()
        armTimeout()
        stream.startCapture { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.finish(error); return }
                self.ready = true
                if self.stopping || self.ended { self.endStream() }
            }
        }
    }

    func stop() {
        guard !stopping, !ended else { return }
        stopping = true
        armTimeout()
        if ready { endStream() }
    }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            self?.finish(RecordingError.timedOut)
        }
    }

    private func endStream() {
        stream.stopCapture { [weak self] error in
            Task { @MainActor in self?.finish(error) }
        }
    }

    private func finish(_ error: Error?) {
        guard !ended else { return }
        ended = true
        timeout?.cancel()
        if !stopping || error != nil { stream.stopCapture(completionHandler:nil) }
        output.end { [weak self] writeError in self?.onFinished?(error ?? writeError) }
    }
}

// Both audio and video callbacks, including finalization, are serialized here.
// Retain only the latest video buffer so a static desktop can fill the last gap.
private final class StreamWriter: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label:"studio.harbor.bettercut.writer",qos:.userInitiated)
    @MainActor var started: (() -> Void)?
    @MainActor var failed: ((Error) -> Void)?
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    var hasAudio: Bool { audio != nil }
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let interval: CMTime
    private var startTime: CMTime?
    private var lastTime = CMTime.invalid
    private var beganAt: TimeInterval = 0
    private var last: CVPixelBuffer?
    private var ended = false
    private var failedToWrite = false

    init(_ config: SCStreamConfiguration, file: URL) throws {
        writer = try AVAssetWriter(outputURL:file,fileType:.mp4)
        interval = config.minimumFrameInterval
        video = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:config.width, AVVideoHeightKey:config.height,
            AVVideoCompressionPropertiesKey:[
                AVVideoAverageBitRateKey:max(1_000_000,min(48_000_000,config.width*config.height*4)),
                AVVideoExpectedSourceFrameRateKey:Int(interval.timescale),
                AVVideoMaxKeyFrameIntervalDurationKey:2
            ]
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video,sourcePixelBufferAttributes:nil)
        guard writer.canAdd(video) else { throw RecordingError.noVideo }
        writer.add(video)
        if config.capturesAudio {
            let sound = AVAssetWriterInput(mediaType:.audio,outputSettings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:config.sampleRate,
                AVNumberOfChannelsKey:config.channelCount, AVEncoderBitRateKey:160_000
            ])
            guard writer.canAdd(sound) else { throw RecordingError.failed("无法开启系统声音。") }
            sound.expectsMediaDataInRealTime = true
            writer.add(sound)
            audio = sound
        } else { audio = nil }
        super.init()
    }

    func begin() throws {
        guard writer.startWriting() else { throw writer.error ?? RecordingError.noVideo }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.failed?(error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ended, !failedToWrite, sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready else { return }
        let pts = sampleBuffer.presentationTimeStamp
        guard pts.isNumeric else { return }
        if writer.status == .failed { fail(); return }
        if type == .audio {
            guard let startTime, pts >= startTime, let audio, audio.isReadyForMoreMediaData else { return }
            if !audio.append(sampleBuffer) { fail() }
            return
        }
        guard type == .screen, let frame = sampleBuffer.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              video.isReadyForMoreMediaData, !lastTime.isValid || pts > lastTime else { return }
        let first = startTime == nil
        if first {
            writer.startSession(atSourceTime:pts)
            startTime = pts
            beganAt = ProcessInfo.processInfo.systemUptime
        }
        guard adaptor.append(frame,withPresentationTime:pts) else { fail(); return }
        last = frame
        lastTime = pts
        if first { Task { @MainActor in self.started?() } }
    }

    private func fail() {
        failedToWrite = true
        let error = writer.error ?? RecordingError.noVideo
        Task { @MainActor in self.failed?(error) }
    }

    func end(_ done: @MainActor @escaping (Error?) -> Void) {
        queue.async { [self] in
            guard !ended else { return }
            ended = true
            guard let startTime, let last, writer.status == .writing else {
                if writer.status == .writing { writer.cancelWriting() }
                let error = writer.error ?? RecordingError.noVideo
                Task { @MainActor in done(error) }
                return
            }
            let elapsed = CMTime(seconds:ProcessInfo.processInfo.systemUptime - beganAt,preferredTimescale:60_000)
            let end = max(lastTime + interval,startTime + elapsed)
            if end - interval > lastTime, video.isReadyForMoreMediaData {
                _ = adaptor.append(last,withPresentationTime:end - interval)
            }
            video.markAsFinished()
            audio?.markAsFinished()
            writer.endSession(atSourceTime:end)
            writer.finishWriting { [self] in
                let error: Error? = writer.status == .completed ? nil : writer.error ?? RecordingError.noVideo
                Task { @MainActor in done(error) }
            }
        }
    }
}
