import AppKit

/// Both dimensions matter. The same point size may be offered in 1× and 2×.
struct ScreenSize: Hashable {
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int

    var isHiDPI: Bool { pixelWidth > width && pixelHeight > height }
    var label: String { "\(width) × \(height)" }
    var backing: String { "\(pixelWidth) × \(pixelHeight)" }
    var aspect: Double { Double(width) / Double(max(1,height)) }
    func similar(to other: ScreenSize) -> Bool { abs(aspect/other.aspect - 1) < 0.015 }
    static func smaller(_ a: Self, _ b: Self) -> Bool {
        (a.width, a.height, a.pixelWidth, a.pixelHeight) < (b.width, b.height, b.pixelWidth, b.pixelHeight)
    }
}

struct ScreenMode: Hashable {
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let milliHz: Int
    var size: ScreenSize {
        ScreenSize(width:width,height:height,pixelWidth:pixelWidth,pixelHeight:pixelHeight)
    }
    var isHiDPI: Bool { size.isHiDPI }
    var rateLabel: String {
        guard milliHz > 0 else { return "系统自动" }
        let digits = milliHz % 1000 == 0 ? 0 : (milliHz % 100 == 0 ? 1 : (milliHz % 10 == 0 ? 2 : 3))
        return String(format:"%.*f Hz",digits,Double(milliHz)/1000)
    }
    var summary: String { "\(size.label)  ·  \(rateLabel)  ·  \(isHiDPI ? "HiDPI" : "标准")" }
}

struct MonitorInfo: Identifiable {
    let id: CGDirectDisplayID
    let uid: String
    let name: String
    let isMain: Bool
    let builtIn: Bool
    let mirrored: Bool
    let current: ScreenMode
    let modes: [ScreenMode]

    var choices: [ScreenMode] { modes.contains(current) ? modes : [current] + modes }
    func sizes(hiDPI: Bool) -> [ScreenSize] {
        Set(choices.filter { $0.isHiDPI == hiDPI }.map(\.size)).sorted(by:ScreenSize.smaller)
    }
    func variants(_ size: ScreenSize) -> [ScreenMode] {
        Set(choices.filter { $0.size == size }).sorted { $0.milliHz > $1.milliHz }
    }
    func nearest(_ size: ScreenSize, to rate: Int) -> ScreenMode? {
        let items = variants(size)
        return items.first { $0.milliHz == rate } ?? items.min {
            abs($0.milliHz-rate) < abs($1.milliHz-rate)
        }
    }
    /// When moving between densities, prefer the same UI size, then a similar
    /// aspect ratio and finally the closest width. Never synthesize display modes.
    func changingDensity(of mode: ScreenMode, to hiDPI: Bool) -> ScreenMode? {
        let options = sizes(hiDPI:hiDPI)
        func cost(_ size: ScreenSize) -> Double {
            let delta = abs(log(Double(size.width)/Double(mode.width)))
            let ratio = abs(log(size.aspect/mode.size.aspect))
            return delta + ratio * 3 + (size.similar(to:mode.size) ? 0 : 1)
        }
        guard let best = options.min(by:{ cost($0) < cost($1) }) else { return nil }
        return nearest(best,to:mode.milliHz)
    }

    /// Up to five real, aspect-matched modes for the visual scale picker.
    func presets(for mode: ScreenMode) -> [ScreenSize] {
        let same = sizes(hiDPI:mode.isHiDPI).filter { $0.similar(to:current.size) }
        guard same.count > 5 else { return same }
        var indexes: Set<Int> = [0,same.count-1]
        for size in [mode.size, current.size] {
            if let i = same.firstIndex(of:size) { indexes.insert(i) }
        }
        while indexes.count < 5 {
            let remaining = same.indices.filter { !indexes.contains($0) }
            func gap(_ i: Int) -> Int { indexes.map { abs($0-i) }.min() ?? 0 }
            guard let index = remaining.max(by:{ gap($0) < gap($1) }) else { break }
            indexes.insert(index)
        }
        return indexes.sorted().map { same[$0] }
    }
}

extension MonitorInfo {
    /// Offer other refresh rates with their required size explicitly shown.
    /// Never offer a combination the driver didn't advertise.
    func otherRates(for mode:ScreenMode) -> [ScreenMode] {
        let existing = Set(variants(mode.size).map(\.milliHz))
        let candidates = choices.filter {
            $0.isHiDPI == mode.isHiDPI && !existing.contains($0.milliHz)
        }
        let groups = Dictionary(grouping:candidates,by:\.milliHz)
        return groups.keys.sorted(by:>).compactMap { rate in
            groups[rate]?.min {
                func distance(_ candidate:ScreenMode) -> Double {
                    let width = abs(log(Double(candidate.width)/Double(mode.width)))
                    return width + 4 * abs(log(candidate.size.aspect/mode.size.aspect))
                }
                return distance($0) < distance($1)
            }
        }
    }
}
