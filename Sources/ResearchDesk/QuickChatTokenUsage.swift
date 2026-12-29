import Foundation
import CoreFoundation

/// Input categories are disjoint provider-reported counts, not estimates.
struct QuickChatTokenUsage: Equatable, Sendable {
    let freshInput: Int?
    let cachedInput: Int?
    let cacheWrite: Int?
    let output: Int?

    static func reported(by event: [String: Any]) -> Self? {
        guard event["parent_tool_use_id"] as? String == nil, event["isSidechain"] as? Bool != true else { return nil }
        if event["type"] as? String == "result" {
            // Final usage is cumulative. Replace earlier assistant usage rather
            // than adding it, or a single request gets counted twice.
            if let usage = event["usage"] as? [String: Any], let result = parse(usage, camelCase: false) { return result }
            if let models = event["modelUsage"] as? [String: [String: Any]] {
                let values = models.values.compactMap { parse($0, camelCase: true) }
                guard !values.isEmpty else { return nil }
                func total(_ key: KeyPath<Self, Int?>) -> Int? {
                    let counts = values.compactMap { $0[keyPath: key] }
                    return counts.count == values.count ? counts.reduce(0, +) : nil
                }
                return Self(freshInput: total(\.freshInput), cachedInput: total(\.cachedInput),
                            cacheWrite: total(\.cacheWrite), output: total(\.output))
            }
        }
        if event["type"] as? String == "assistant", let message = event["message"] as? [String: Any],
           let usage = message["usage"] as? [String: Any] {
            return parse(usage, camelCase: false)
        }
        return nil
    }

    private static func parse(_ usage: [String: Any], camelCase: Bool) -> Self? {
        func count(_ snake: String, _ camel: String) -> Int? {
            guard let value = usage[camelCase ? camel : snake] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue >= 0,
                  value.doubleValue.isFinite, value.doubleValue < Double(Int.max) else { return nil }
            return value.intValue
        }
        let value = Self(freshInput: count("input_tokens", "inputTokens"),
                         cachedInput: count("cache_read_input_tokens", "cacheReadInputTokens"),
                         cacheWrite: count("cache_creation_input_tokens", "cacheCreationInputTokens"),
                         output: count("output_tokens", "outputTokens"))
        return [value.freshInput, value.cachedInput, value.cacheWrite, value.output].allSatisfy { $0 == nil } ? nil : value
    }
}
