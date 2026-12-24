import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers
import Vision

enum CutError: Error, LocalizedError {
    case invalidImage, tooLarge, noImage, capture, write, noText, clipboard
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "无法打开图片。请换一张 PNG、JPEG 或 HEIC 图片。"
        case .tooLarge: return "这张图片太大，请先缩小到 6000 万像素、100 MB 以内。"
        case .noImage: return "剪贴板里还没有图片。可以先复制图片，再点「粘贴图片」。"
        case .capture: return "截屏失败。请检查录屏权限，重新打开 Better Cut 后再试。"
        case .write: return "无法生成 PNG 图片。"
        case .noText: return "没有识别到文字。试试截取更清晰的文字区域。"
        case .clipboard: return "写入剪贴板失败，请重新复制。"
        }
    }
}

enum ScreenCaptureTag {
    // Finder's Screenshots stack uses this Boolean on the file, not a subfolder.
    // PNG data copied from screencapture's temporary file does not carry xattrs.
    private static let captureKey = "com.apple.metadata:kMDItemIsScreenCapture"

    static func contains(_ url: URL) -> Bool {
        var buffer = [UInt8](repeating:0,count:256)
        let count = buffer.withUnsafeMutableBytes {
            getxattr(url.path, captureKey, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard count > 0, let flag = try? PropertyListSerialization.propertyList(
            from:Data(buffer.prefix(count)),format:nil) as? Bool else { return false }
        return flag
    }

    // The file itself remains usable on volumes without extended attributes.
    @discardableResult static func apply(to file: URL) -> Bool {
        guard let flag = try? PropertyListSerialization.data(fromPropertyList:true,format:.binary,options:0)
        else { return false }
        return flag.withUnsafeBytes {
            setxattr(file.path, captureKey, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) == 0
        }
    }
}

/// Only compact PNG data and a small preview survive between commands.
struct Shot: Identifiable, @unchecked Sendable {
    let id = UUID()
    let png: Data
    let isScreenCapture: Bool
    let preview: CGImage
    let width: Int
    let height: Int
    var dimensions: String { "\(width) × \(height)" }

    init(png: Data, isScreenCapture:Bool = false) throws {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = meta[kCGImagePropertyPixelWidth as String] as? Int,
              let h = meta[kCGImagePropertyPixelHeight as String] as? Int,
              let thumb = Self.thumbnail(src, size: min(800,max(w,h))) else { throw CutError.invalidImage }
        self.png = png
        self.isScreenCapture = isScreenCapture
        width = w
        height = h
        preview = thumb
    }

    init(image: CGImage, isScreenCapture:Bool = false) throws {
        let buffer = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            throw CutError.write
        }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw CutError.write }
        try self.init(png: buffer as Data, isScreenCapture:isScreenCapture)
    }

    static func open(_ data: Data, isScreenCapture:Bool = false) throws -> Shot {
        guard data.count <= 100_000_000 else { throw CutError.tooLarge }
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let meta = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
              let w = meta[kCGImagePropertyPixelWidth as String] as? Int,
              let h = meta[kCGImagePropertyPixelHeight as String] as? Int,
              w > 0, h > 0 else { throw CutError.invalidImage }
        guard w <= 60_000_000 / h else { throw CutError.tooLarge }
        guard let image = thumbnail(src, size: max(w,h)) else { throw CutError.invalidImage }
        return try Shot(image: image, isScreenCapture:isScreenCapture)
    }

    private static func thumbnail(_ src: CGImageSource, size: Int) -> CGImage? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceThumbnailMaxPixelSize: size]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    func original() throws -> CGImage {
        guard let src = CGImageSourceCreateWithData(png as CFData,nil),
              let image = CGImageSourceCreateImageAtIndex(src,0,nil) else { throw CutError.invalidImage }
        return image
    }

    static func hasCaptureTag(_ url: URL) -> Bool { ScreenCaptureTag.contains(url) }

    func write(to file: URL, options: Data.WritingOptions) throws {
        try png.write(to:file,options:options)
        if isScreenCapture { ScreenCaptureTag.apply(to:file) }
    }

    func save(in dir: URL, at date: Date = Date()) throws -> URL {
        try SaveLocation.checkDirectory(dir)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Better Cut " + format.string(from: date)
        for number in 1...999 {
            let suffix = number == 1 ? "" : " (\(number))"
            let file = dir.appendingPathComponent(name + suffix + ".png")
            do {
                try write(to: file, options: .withoutOverwriting)
                return file
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    @MainActor func copy(to board: NSPasteboard = .general) throws {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setDataProvider(TIFFProvider(shot: self), forTypes: [.tiff])
        board.clearContents()
        guard board.writeObjects([item]) else { throw CutError.clipboard }
    }

    func text() throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: original(),options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator:"\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CutError.noText }
        return text
    }
}

private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    let shot: Shot
    init(shot: Shot) { self.shot = shot }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let bitmap = try? shot.original(),
              let data = NSBitmapImageRep(cgImage: bitmap).tiffRepresentation else { return }
        item.setData(data, forType: type)
    }
}

// Pass a completed region or let macOS pick a window. Use a private,
// short-lived folder so cancelling never changes the user's existing pasteboard.
final class CaptureProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false
    static func arguments(for mode: CutCommand, shadows: Bool, output: URL, region: CGRect? = nil) -> [String] {
        var args = ["-x","-t","png"]
        switch mode {
        case .region:
            if let region {
                let values = [region.minX,region.minY,region.width,region.height].map { String(Int($0)) }
                args.append("-R" + values.joined(separator:","))
            } else { args.append("-i") }
        case .window: args += ["-i","-W"]
        case .screen: args.append("-m")
        case .record: return []
        }
        if !shadows && mode != .screen && region == nil { args.append("-o") }
        return args + [output.path]
    }

    func capture(_ mode: CutCommand, shadows: Bool, region: CGRect? = nil) throws -> Shot? {
        guard mode != .record else { throw CutError.capture }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("BetterCut-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at: dir,withIntermediateDirectories:false,attributes:[.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Capture.png")
        process.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
        process.arguments = Self.arguments(for: mode,shadows: shadows,output: file,region:region)
        let diagnostics = Pipe()
        process.standardError = diagnostics
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try process.run()
        }
        let stderr = diagnostics.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        guard process.terminationStatus == 0, fm.fileExists(atPath: file.path) else {
            // Escape normally produces no file or diagnostic. Surface actual
            // utility errors even if the permission preflight succeeded.
            if mode != .screen && region == nil && stderr.isEmpty { return nil }
            throw CutError.capture
        }
        return try Shot(png: Data(contentsOf: file), isScreenCapture:true)
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }
}
