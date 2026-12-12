import Foundation

final class RenderWorkCache: @unchecked Sendable {
    static let shared = RenderWorkCache()
    private final class Lines: NSObject {
        let value: [String]
        init(_ value: [String]) { self.value = value }
    }
    private final class Widths: NSObject {
        let value: [CGFloat]
        init(_ value: [CGFloat]) { self.value = value }
    }
    private let lines = NSCache<NSString, Lines>()
    private let widths = NSCache<NSString, Widths>()
    init() {
        lines.totalCostLimit = 8_000_000
        lines.countLimit = 64
        widths.totalCostLimit = 2_000_000
        widths.countLimit = 128
    }
    func clear() { lines.removeAllObjects(); widths.removeAllObjects() }
    func diffLines(_ source: String) -> [String] {
        let key = source as NSString
        if let cached = lines.object(forKey: key) { return cached.value }
        let value = source.components(separatedBy: "\n")
        lines.setObject(Lines(value), forKey: key, cost: source.utf8.count * 3 + value.count * 24)
        return value
    }
    func tableWidths(_ rows: [[String]], measure: () -> [CGFloat]) -> [CGFloat] {
        let key = (rows.map { row in row.map { "\($0.utf8.count):\($0)" }.joined() }.map { "\($0.utf8.count):\($0)" }.joined()) as NSString
        if let cached = widths.object(forKey: key) { return cached.value }
        let value = measure()
        widths.setObject(Widths(value), forKey: key, cost: key.length * 2 + value.count * 8)
        return value
    }
}
