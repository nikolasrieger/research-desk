import Foundation

final class BoundedEventStream<Element: Sendable>: AsyncSequence, @unchecked Sendable {
    private struct Packet: Sendable {
        let value: Element
        let bytes: Int
    }
    private final class Budget: @unchecked Sendable {
        let condition = NSCondition()
        let maximumBytes: Int
        let maximumCount: Int
        private var bytes = 0
        private var count = 0
        private var cancelled = false
        init(bytes: Int, count: Int) { maximumBytes = bytes; maximumCount = count }
        func reserve(_ size: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            while !cancelled && (count >= maximumCount || (count > 0 && bytes + size > maximumBytes)) {
                condition.wait()
            }
            guard !cancelled else { return false }
            bytes += size; count += 1
            return true
        }
        func release(_ size: Int) {
            condition.lock(); defer { condition.unlock() }
            bytes -= size; count -= 1
            condition.broadcast()
        }
        func cancel() {
            condition.lock(); cancelled = true; condition.broadcast(); condition.unlock()
        }
    }
    struct AsyncIterator: AsyncIteratorProtocol {
        private var iterator: AsyncStream<Packet>.Iterator
        private let budget: Budget
        fileprivate init(_ stream: BoundedEventStream) {
            iterator = stream.stream.makeAsyncIterator(); budget = stream.budget
        }
        mutating func next() async -> Element? {
            guard let packet = await iterator.next() else { return nil }
            if packet.bytes >= 0 { budget.release(packet.bytes) }
            return packet.value
        }
    }
    private let stream: AsyncStream<Packet>
    private let continuation: AsyncStream<Packet>.Continuation
    private let budget: Budget
    init(maximumBytes: Int = 16_000_000, maximumCount: Int = 32) {
        budget = Budget(bytes: Swift.max(1, maximumBytes), count: Swift.max(1, maximumCount))
        (stream, continuation) = AsyncStream<Packet>.makeStream()
        continuation.onTermination = { [budget] _ in budget.cancel() }
    }
    func yield(_ value: Element, bytes: Int) {
        let cost = Swift.max(0, bytes)
        guard budget.reserve(cost) else { return }
        if case .terminated = continuation.yield(Packet(value: value, bytes: cost)) { budget.release(cost) }
    }
    func cancelPendingProducers() { budget.cancel() }
    func finish(with value: Element) {
        continuation.yield(Packet(value: value, bytes: -1))
        continuation.finish()
        budget.cancel()
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(self) }
}
