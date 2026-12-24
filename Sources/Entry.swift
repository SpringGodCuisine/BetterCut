import AppKit

@main
enum Entry {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        let studio = try Studio()
        app.delegate = studio
        withExtendedLifetime(studio) { app.run() }
    }
}
