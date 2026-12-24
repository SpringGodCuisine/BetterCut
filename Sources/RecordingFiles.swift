import AVFoundation
import Foundation

struct RecordingResult {
    let files: [URL]
    let duration: TimeInterval
    let warning: String?
    var primary: URL? { files.first }
}

struct RecordingFiles {
    let folder: URL
    let name: String
    private let token = UUID().uuidString
    private(set) var parts: [URL] = []

    init(folder: URL, date: Date = Date()) throws {
        try SaveLocation.checkDirectory(folder)
        try Self.checkSpace(in:folder)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        name = "Better Cut 录屏 " + formatter.string(from:date)
        self.folder = folder
        // Check actual write access before capturing anything. Do not create
        // folders, truncate existing files or put long clips on another disk.
        let probe = folder.appendingPathComponent(".BetterCut-\(token).probe")
        try Data().write(to:probe,options:.withoutOverwriting)
        try FileManager.default.removeItem(at:probe)
    }

    static func checkSpace(in folder: URL) throws {
        if let remaining = try? folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           remaining < 160 * 1024 * 1024 { throw RecordingError.disk }
    }

    mutating func newPart() -> URL {
        let url = folder.appendingPathComponent(".BetterCut-\(token)-\(parts.count+1).mp4")
        parts.append(url)
        return url
    }

    private func publish(_ file: URL, label: String = "") throws -> URL {
        // Stamp the finalized MP4 before it becomes visible. Applies equally
        // to a single clip, the joined movie, and recoverable original clips.
        ScreenCaptureTag.apply(to:file)
        for number in 1...999 {
            let suffix = number > 1 ? " (\(number))" : ""
            let destination = folder.appendingPathComponent(name + label + suffix + ".mp4")
            do {
                try FileManager.default.moveItem(at:file,to:destination)
                return destination
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    // Keep all nonempty originals until the combined file is validated and
    // renamed. An interrupted export must never cost the user their recording.
    func finalize() async -> RecordingResult {
        var valid: [Part] = []
        var broken: [URL] = []
        var warnings: [String] = []
        var files: [URL] = []
        var missing = false
        for url in parts {
            guard let bytes = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize else {
                missing = true
                continue
            }
            if bytes == 0 {
                try? FileManager.default.removeItem(at:url)
                missing = true
            } else {
                do { valid.append(try await Part(url)) }
                catch { broken.append(url) }
            }
        }
        let duration = valid.reduce(0.0) { $0 + $1.range.duration.seconds }
        if missing && !valid.isEmpty { warnings.append("部分片段没有生成画面。") }
        if valid.count > 1 {
            let joined = folder.appendingPathComponent(".BetterCut-\(token)-joined.mp4")
            do {
                try await Self.combine(valid,to:joined)
                let verify = try await Part(joined)
                guard abs(verify.range.duration.seconds - duration) < 0.3,
                      verify.audio.count == valid.map({ $0.audio.count }).max() else { throw RecordingError.noVideo }
                files = [try publish(joined)]
                for part in valid {
                    do { try FileManager.default.removeItem(at:part.url) }
                    catch { warnings.append("有临时片段未能清理。"); break }
                }
            } catch {
                try? FileManager.default.removeItem(at:joined)
                warnings.append("无法合并，已保留各段录屏。\n\(error.localizedDescription)")
            }
        }
        func preserve(_ file: URL, label: String) {
            do { files.append(try publish(file,label:label)) }
            catch {
                files.append(file)
                warnings.append("文件无法重命名，原片段位于 \(file.path)")
            }
        }
        if files.isEmpty {
            for (i,part) in valid.enumerated() {
                preserve(part.url,label:valid.count > 1 ? " 第 \(i+1) 段" : "")
            }
        }
        if !broken.isEmpty {
            warnings.append("部分片段未能验证，已保留原文件。")
            for file in broken { preserve(file,label:"（待恢复）") }
        }
        if files.isEmpty { warnings.append(RecordingError.noVideo.localizedDescription) }
        return RecordingResult(files:files,duration:duration,warning:warnings.isEmpty ? nil : warnings.joined(separator:"\n"))
    }

    private struct Part {
        let url: URL
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: [AVAssetTrack]
        let range: CMTimeRange
        init(_ url: URL) async throws {
            self.url = url
            asset = AVURLAsset(url:url)
            guard let track = try await asset.loadTracks(withMediaType:.video).first,
                  try await asset.load(.isPlayable) else { throw RecordingError.noVideo }
            video = track
            audio = try await asset.loadTracks(withMediaType:.audio)
            range = try await track.load(.timeRange)
            guard range.isValid, range.duration.isNumeric, range.duration.seconds > 0 else {
                throw RecordingError.noVideo
            }
        }
    }

    private static func combine(_ parts: [Part], to output: URL) async throws {
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid)
        else { throw RecordingError.noVideo }
        var sound: [AVMutableCompositionTrack] = []
        var position = CMTime.zero
        for part in parts {
            try picture.insertTimeRange(part.range,of:part.video,at:position)
            for (i,source) in part.audio.enumerated() {
                if sound.count == i {
                    guard let track = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
                    else { throw RecordingError.noVideo }
                    sound.append(track)
                }
                // Don't slide audio across the gap when AAC priming or a late
                // first packet makes it slightly shorter than the video.
                let audioRange = try await source.load(.timeRange)
                let range = CMTimeRangeGetIntersection(audioRange,otherRange:part.range)
                if range.isValid && !range.isEmpty {
                    try sound[i].insertTimeRange(range,of:source,at:position + (range.start - part.range.start))
                }
            }
            position = position + part.range.duration
        }
        guard let job = AVAssetExportSession(asset:composition,presetName:AVAssetExportPresetPassthrough)
        else { throw RecordingError.noVideo }
        if #available(macOS 15, *) {
            try await job.export(to:output,as:.mp4)
        } else {
            job.outputURL = output
            job.outputFileType = .mp4
            await job.export()
            guard job.status == .completed else { throw job.error ?? RecordingError.noVideo }
        }
    }
}

enum RecordingClock {
    static func label(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(35999999,max(0,seconds))) : 0
        return total < 3600 ? String(format:"%02d:%02d",total/60,total%60)
                            : String(format:"%d:%02d:%02d",total/3600,total/60%60,total%60)
    }
}
