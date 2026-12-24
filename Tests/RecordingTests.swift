import AppKit
import AVFoundation
import ScreenCaptureKit

// Synthetic H.264 frames and a generated mono tone. No capture device or
// playback, no general pasteboard, and no permission prompts.
private enum TestMedia {
    static func movie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let picture = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:160,AVVideoHeightKey:96])
        let audio = AVAssetWriterInput(mediaType:.audio,outputSettings:[
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:48000,AVNumberOfChannelsKey:1,AVEncoderBitRateKey:64000])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:picture,sourcePixelBufferAttributes:nil)
        writer.add(picture)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? RecordingError.noVideo }
        writer.startSession(atSourceTime:.zero)
        for i in 0..<10 {
            var pixels: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil,160,96,kCVPixelFormatType_32BGRA,nil,&pixels) == kCVReturnSuccess)
            let frame = pixels!
            CVPixelBufferLockBaseAddress(frame,[])
            memset(CVPixelBufferGetBaseAddress(frame),Int32(i*21),CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame,[])
            try await wait(for:picture)
            precondition(adaptor.append(frame,withPresentationTime:CMTime(value:Int64(i),timescale:10)))
            try await wait(for:audio)
            precondition(audio.append(tone(firstSample:i*4800)))
        }
        picture.markAsFinished()
        audio.markAsFinished()
        writer.endSession(atSourceTime:CMTime(value:1,timescale:1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingError.noVideo }
    }

    static func wait(for input: AVAssetWriterInput) async throws {
        for _ in 0..<500 {
            if input.isReadyForMoreMediaData { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        throw RecordingError.timedOut
    }

    static func tone(firstSample: Int) -> CMSampleBuffer {
        let frames = 4800
        let samples = (firstSample..<(firstSample+frames)).map { i in Int16(8400 * sin(Double(i) * .pi * 880 / 48000)) }
        var format: CMAudioFormatDescription?
        var spec = AudioStreamBasicDescription(mSampleRate:48000,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsPacked | kAudioFormatFlagIsSignedInteger,
            mBytesPerPacket:2,mFramesPerPacket:1,mBytesPerFrame:2,mChannelsPerFrame:1,mBitsPerChannel:16,mReserved:0)
        precondition(CMAudioFormatDescriptionCreate(allocator:nil,asbd:&spec,layoutSize:0,layout:nil,
            magicCookieSize:0,magicCookie:nil,extensions:nil,formatDescriptionOut:&format) == noErr)
        var data: CMBlockBuffer?
        let bytes = frames * MemoryLayout<Int16>.size
        precondition(CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:nil,blockLength:bytes,blockAllocator:nil,
            customBlockSource:nil,offsetToData:0,dataLength:bytes,flags:0,blockBufferOut:&data) == noErr)
        samples.withUnsafeBytes { source in
            precondition(CMBlockBufferReplaceDataBytes(with:source.baseAddress!,blockBuffer:data!,
                offsetIntoDestination:0,dataLength:bytes) == noErr)
        }
        var output: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:48000),
                                       presentationTimeStamp:CMTime(value:Int64(firstSample),timescale:48000),
                                       decodeTimeStamp:.invalid)
        var size = 2
        precondition(CMSampleBufferCreateReady(allocator:nil,dataBuffer:data,formatDescription:format,
             sampleCount:frames,sampleTimingEntryCount:1,sampleTimingArray:&timing,
             sampleSizeEntryCount:1,sampleSizeArray:&size,sampleBufferOut:&output) == noErr)
        return output!
    }

    static func verifyAudio(_ file: URL) async throws {
        let asset = AVURLAsset(url:file)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        let video = try await asset.loadTracks(withMediaType:.video)
        precondition(audio.count == 1 && video.count == 1)
        let length = try await asset.load(.duration).seconds
        let audioLength = try await audio[0].load(.timeRange).duration.seconds
        let videoLength = try await video[0].load(.timeRange).duration.seconds
        print("Three-part synthetic movie, video \(videoLength) s, audio \(audioLength) s")
        precondition(abs(length-3) < 0.1 && abs(audioLength-videoLength) < 0.055)
        let check = try AVAssetReader(asset:asset)
        let read = AVAssetReaderTrackOutput(track:audio[0],outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false])
        check.add(read)
        precondition(check.startReading())
        var audible = Set<Int>()
        while let buffer = read.copyNextSampleBuffer() {
            let second = Int(buffer.presentationTimeStamp.seconds.rounded(.down))
            if let block = buffer.dataBuffer {
                var decoded = [Int16](repeating:0,count:CMBlockBufferGetDataLength(block)/2)
                let code = decoded.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:$0.count,destination:$0.baseAddress!)
                }
                precondition(code == noErr)
                if decoded.contains(where:{ abs(Int($0)) > 3000 }) { audible.insert(second) }
            }
        }
        precondition(audible.isSuperset(of:[0,1,2]) && check.status == .completed)
    }
}

@MainActor private final class DummyClip: RecordingClip {
    var onStarted: (() -> Void)?
    var onFinished: ((Error?) -> Void)?
    var started = 0
    var stopped = 0
    func start() throws { started += 1 }
    func stop() { stopped += 1 }
}

@main @MainActor struct RecordingTests {
    static func main() async throws {
        try geometry()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("BetterCutTests-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:folder) }
        let absent = folder.appendingPathComponent("截屏")
        do {
            _ = try RecordingFiles(folder:absent)
            fatalError("Must not create missing folders")
        } catch CocoaError.fileNoSuchFile {}
        precondition(!fm.fileExists(atPath:absent.path))
        let start = Date()
        var movie = try RecordingFiles(folder:folder,date:start)
        let sample = movie.newPart()
        try await TestMedia.movie(at:sample)
        let bytes = try Data(contentsOf:sample)
        let first = await movie.finalize()
        guard let file = first.primary, first.warning == nil else { fatalError("First clip did not save") }
        precondition(ScreenCaptureTag.contains(file))
        precondition(file.lastPathComponent.hasPrefix("Better Cut 录屏 ") && file.pathExtension == "mp4")
        var duplicate = try RecordingFiles(folder:folder,date:start)
        for _ in 0..<3 { try bytes.write(to:duplicate.newPart()) }
        let second = await duplicate.finalize()
        if let warning = second.warning { fatalError(warning) }
        precondition(second.files.count == 1 && second.primary != file)
        precondition(second.files.allSatisfy(ScreenCaptureTag.contains))
        let unchanged = try Data(contentsOf:file)
        precondition(unchanged == bytes)
        let contents = try fm.contentsOfDirectory(atPath:folder.path)
        precondition(contents.count == 2 && contents.allSatisfy { !$0.hasPrefix(".") })
        try await TestMedia.verifyAudio(second.primary!)

        var partial = try RecordingFiles(folder:folder,date:start)
        try bytes.write(to:partial.newPart())
        try Data([77,80,52]).write(to:partial.newPart())
        try Data().write(to:partial.newPart())
        let kept = await partial.finalize()
        precondition(kept.files.count == 2 && kept.warning != nil)
        precondition(kept.files.allSatisfy(ScreenCaptureTag.contains))
        let recovered = try Data(contentsOf:kept.files[1])
        precondition(recovered == Data([77,80,52]))
        try await stateMachine(folder:folder,bytes:bytes)
        print("Recording format, selection, timing, audio decoding, duplicate filenames, interrupted clips and transitions passed")
    }

    static func geometry() throws {
        let native = RecordingOptions.Quality.native
        let small = RecordingOptions.Quality.compact
        let ultrawide = try native.pixels(for:CGSize(width:1920,height:804),scale:2)
        let scaled = try small.pixels(for:CGSize(width:2048,height:858),scale:2)
        let rotated = try native.pixels(for:CGSize(width:2160,height:3840),scale:2)
        let odd = try small.pixels(for:CGSize(width:95,height:55),scale:1)
        precondition(ultrawide == CGSize(width:3840,height:1608))
        precondition(scaled == CGSize(width:1920,height:804))
        precondition(rotated == CGSize(width:2304,height:4096))
        precondition(odd == CGSize(width:94,height:54))
        do {
            _ = try native.pixels(for:CGSize(width:0,height:100),scale:2)
            fatalError("Invalid target accepted")
        } catch RecordingError.small {}
        let bounds = CGRect(x:0,y:0,width:1920,height:804)
        let drag = RecordingChoice.drag(from:CGPoint(x:840.7,y:430.3),to:CGPoint(x:-148,y:26.8),in:bounds)
        precondition(drag == CGRect(x:0,y:27,width:840,height:403))
        let end = RecordingChoice.drag(from:CGPoint(x:100,y:150),to:CGPoint(x:2010,y:850),in:bounds)
        precondition(end == CGRect(x:100,y:150,width:1820,height:654))
        precondition(RecordingClock.label(65.4) == "01:05" && RecordingClock.label(3750) == "1:02:30")
        precondition(RecordingClock.label(.nan) == "00:00" && RecordingClock.label(-5) == "00:00")
        precondition(RecordingPhase.countdown(3).cancellable && !RecordingPhase.recording.cancellable)
    }

    static func stateMachine(folder: URL,bytes: Data) async throws {
        for stopPhase in [RecordingPhase.starting,.recording,.pausing,.paused] {
            let clip = DummyClip()
            let batch = try RecordingFiles(folder:folder)
            let session = RecordingSession(files:batch) { file in
                try bytes.write(to:file,options:.withoutOverwriting)
                return clip
            }
            var output: [RecordingResult] = []
            session.onCompletion = { output.append($0) }
            session.start()
            session.start()
            precondition(clip.started == 1 && session.phase == .starting)
            if stopPhase != .starting { clip.onStarted?() }
            if stopPhase == .pausing || stopPhase == .paused { session.pauseOrResume() }
            if stopPhase == .paused { clip.onFinished?(nil) }
            precondition(session.phase == stopPhase)
            session.stop()
            session.stop()
            precondition(clip.stopped == 1)
            clip.onStarted?()
            clip.onFinished?(nil)
            clip.onFinished?(nil)
            precondition(session.phase == .saving)
            for _ in 0..<100 where output.isEmpty { try await Task.sleep(for:.milliseconds(20)) }
            precondition(output.count == 1 && output[0].warning == nil && output[0].files.count == 1)
        }
    }
}
