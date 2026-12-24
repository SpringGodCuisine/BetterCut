import SwiftUI

enum SaveLocation {
    static let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]

    static func checkDirectory(_ url:URL) throws {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath:url.path,isDirectory:&directory) else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard directory.boolValue else { throw CocoaError(.fileWriteFileExists) }
    }
}

@MainActor
final class Preferences: ObservableObject {
    private let defaults: UserDefaults
    @Published var autoCopy: Bool { didSet { defaults.set(autoCopy, forKey:"autoCopy") } }
    @Published var autoSave: Bool { didSet { defaults.set(autoSave, forKey:"autoSave") } }
    @Published var showPreview: Bool { didSet { defaults.set(showPreview, forKey:"showPreview") } }
    @Published var showShadows: Bool { didSet { defaults.set(showShadows, forKey:"showShadows") } }
    @Published var keepRecent: Bool { didSet { defaults.set(keepRecent, forKey:"keepRecent") } }
    @Published var folder: URL { didSet { defaults.set(folder.path, forKey:"folder") } }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults:["autoCopy":true, "showPreview":true, "keepRecent":true])
        autoCopy = defaults.bool(forKey:"autoCopy")
        autoSave = defaults.bool(forKey:"autoSave")
        showPreview = defaults.bool(forKey:"showPreview")
        showShadows = defaults.bool(forKey:"showShadows")
        keepRecent = defaults.bool(forKey:"keepRecent")
        folder = defaults.string(forKey:"folder").map { URL(fileURLWithPath:$0,isDirectory:true) } ?? SaveLocation.desktop
    }
    var defaultFolder: Bool { folder.standardizedFileURL.path == SaveLocation.desktop.standardizedFileURL.path }
    var folderLabel: String { defaultFolder ? "桌面" : (folder.path as NSString).abbreviatingWithTildeInPath }
    var folderName: String { FileManager.default.displayName(atPath: folder.path) }
    var summary: String {
        let flags = [(autoCopy,"复制"),(autoSave,"保存"),(showPreview,"预览")]
        return "截屏后" + flags.compactMap { $0.0 ? $0.1 : nil }.joined(separator:"、")
    }
    func chooseFolder() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.canCreateDirectories = true
        dialog.allowsMultipleSelection = false
        dialog.directoryURL = FileManager.default.fileExists(atPath:folder.path) ? folder : SaveLocation.desktop
        dialog.prompt = "选择文件夹"
        if dialog.runModal() == .OK, let url = dialog.url { folder = url }
    }
}

struct History {
    private(set) var shots: [Shot] = []
    private(set) var selected: UUID?
    var current: Shot? { shots.first(where: { $0.id == selected }) }
    mutating func append(_ shot: Shot) {
        shots.insert(shot,at:0)
        selected = shot.id
        while shots.count > 1 && (shots.count > 6 || shots.reduce(0, { $0 + $1.png.count }) > 80_000_000) {
            shots.removeLast()
        }
    }
    mutating func select(_ shot: Shot) { selected = shot.id }
    mutating func remove(_ shot: Shot) {
        shots.removeAll { $0.id == shot.id }
        if selected == shot.id { selected = shots.first?.id }
    }
}
