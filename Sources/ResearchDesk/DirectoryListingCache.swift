import Foundation

struct DirectoryListingCache {
    private struct Entry {
        let listing: RemoteListing
        let checked: Date
    }
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    let capacity: Int
    let lifetime: TimeInterval
    init(capacity: Int = 16, lifetime: TimeInterval = 15) {
        self.capacity = max(1, capacity)
        self.lifetime = lifetime
    }
    /// Keep a previous listing visible while a stale folder refreshes in the background.
    func previousValue(for path: String) -> RemoteListing? { entries[path]?.listing }

    mutating func value(for path: String, now: Date = Date()) -> RemoteListing? {
        guard let entry = entries[path] else { return nil }
        guard now.timeIntervalSince(entry.checked) < lifetime else {
            entries.removeValue(forKey: path)
            recency.removeAll { $0 == path }
            return nil
        }
        recency.removeAll { $0 == path }
        recency.append(path)
        return entry.listing
    }
    mutating func insert(_ listing: RemoteListing, for path: String, now: Date = Date()) {
        entries[path] = Entry(listing: listing, checked: now)
        recency.removeAll { $0 == path }
        recency.append(path)
        while recency.count > capacity { entries.removeValue(forKey: recency.removeFirst()) }
    }
    mutating func removeAll() { entries.removeAll(); recency.removeAll() }
}
