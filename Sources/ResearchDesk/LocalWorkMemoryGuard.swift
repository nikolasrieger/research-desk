import SwiftUI
import Darwin

struct LocalProcessIdentity: Hashable, Codable, Sendable {
    let pid: Int32
    let seconds: UInt64
    let microseconds: UInt64
}

struct LocalProcessMemory: Sendable {
    let identity: LocalProcessIdentity
    let parent: Int32
    let name: String
    let bytes: UInt64
    let stopped: Bool

    static func read(_ pid: Int32) -> Self? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) == MemoryLayout.size(ofValue: info), info.pbi_uid == getuid() else { return nil }
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard status == 0 else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        proc_name(pid, &name, UInt32(name.count))
        return Self(identity: .init(pid: pid, seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec), parent: Int32(info.pbi_ppid), name: String(decoding: name.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self), bytes: usage.ri_phys_footprint, stopped: info.pbi_status == SSTOP)
    }

    static func descendants(root: Int32, known: Set<LocalProcessIdentity>) -> [Self] {
        let capacity = max(1024, Int(proc_listallpids(nil, 0)) + 256)
        var pids = [Int32](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.size))
        guard count > 0 else { return [] }
        let snapshots = pids.prefix(Int(count)).filter { $0 > 0 }.compactMap(read)
        var owned = Set(snapshots.filter { known.contains($0.identity) }.map { $0.identity.pid })
        owned.insert(root)
        var changed = true
        while changed {
            changed = false
            for process in snapshots where owned.contains(process.parent) {
                if owned.insert(process.identity.pid).inserted { changed = true }
            }
        }
        return snapshots.filter { $0.identity.pid != root && owned.contains($0.identity.pid) }
    }

    @discardableResult
    func signal(_ signal: Int32) -> Bool {
        guard Self.read(identity.pid)?.identity == identity else { return false }
        return Darwin.kill(identity.pid, signal) == 0
    }
}

struct LocalMemoryPolicy {
    let physicalMemory: UInt64
    var processLimit: UInt64 { min(8 * 1_073_741_824, physicalMemory / 3) }
    var aggregateLimit: UInt64 { physicalMemory / 2 }

    func candidate(in processes: [LocalProcessMemory], previous: [LocalProcessIdentity: UInt64], allowances: [LocalProcessIdentity: UInt64]) -> LocalProcessMemory? {
        let active = processes.filter { !$0.stopped }
        if let process = active.filter({ $0.bytes > max(processLimit, allowances[$0.identity] ?? 0) }).max(by: { $0.bytes < $1.bytes }) { return process }
        let total = processes.reduce(UInt64.zero) { $0 + $1.bytes }
        guard total > aggregateLimit else { return nil }
        return active.filter { process in
            if let allowance = allowances[process.identity], process.bytes <= allowance { return false }
            guard let last = previous[process.identity] else { return process.bytes > 256 * 1_048_576 }
            return process.bytes > last && process.bytes - last > 16 * 1_048_576
        }.max(by: { $0.bytes < $1.bytes })
    }
}

struct PausedLocalWork: Identifiable, Codable {
    let identity: LocalProcessIdentity
    let name: String
    let bytes: UInt64
    var id: LocalProcessIdentity { identity }
}

@MainActor final class LocalWorkMemoryGuard: ObservableObject {
    static let shared = LocalWorkMemoryGuard()
    @Published private(set) var paused: [PausedLocalWork] = []
    private let policy = LocalMemoryPolicy(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    private let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
    private var timer: DispatchSourceTimer?
    private var sampling = false
    private var known: Set<LocalProcessIdentity> = []
    private var previous: [LocalProcessIdentity: UInt64] = [:]
    private var allowances: [LocalProcessIdentity: UInt64] = [:]

    private init() {
        if let data = defaults.data(forKey: "pausedLocalWork"), let saved = try? JSONDecoder().decode([PausedLocalWork].self, from: data) {
            paused = saved.filter { LocalProcessMemory.read($0.identity.pid)?.identity == $0.identity }
            known = Set(paused.map(\.identity))
        }
    }
    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
        source.setEventHandler { MainActor.assumeIsolated { self.sample() } }
        timer = source
        source.resume()
    }
    private func sample() {
        guard !sampling else { return }
        sampling = true
        let root = getpid(), known = known
        Task {
            let processes = await Task.detached(priority: .utility) { LocalProcessMemory.descendants(root: root, known: known) }.value
            sampling = false
            self.known = Set(processes.map(\.identity))
            let identities = self.known
            let surviving = paused.filter { identities.contains($0.identity) }
            if surviving.count != paused.count { paused = surviving; save() }
            allowances = allowances.filter { identities.contains($0.key) }
            if let process = policy.candidate(in: processes, previous: previous, allowances: allowances), !paused.contains(where: { $0.identity == process.identity }), process.signal(SIGSTOP) {
                paused.append(PausedLocalWork(identity: process.identity, name: process.name, bytes: process.bytes))
                save()
            }
            previous = Dictionary(uniqueKeysWithValues: processes.map { ($0.identity, $0.bytes) })
        }
    }
    func resume(_ work: PausedLocalWork) {
        guard let process = LocalProcessMemory.read(work.identity.pid), process.identity == work.identity else { remove(work); return }
        allowances[work.identity] = process.bytes + 512 * 1_048_576
        if process.signal(SIGCONT) { remove(work) }
    }
    func stop(_ work: PausedLocalWork) {
        guard let process = LocalProcessMemory.read(work.identity.pid), process.identity == work.identity else { remove(work); return }
        if process.signal(SIGKILL) { remove(work) }
    }
    private func remove(_ work: PausedLocalWork) { paused.removeAll { $0.id == work.id }; save() }
    private func save() { defaults.set(try? JSONEncoder().encode(paused), forKey: "pausedLocalWork") }
}

struct LocalWorkMemoryNotice: View {
    @ObservedObject private var guardModel = LocalWorkMemoryGuard.shared
    var body: some View {
        if let work = guardModel.paused.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                    Text("Paused \(work.name)").font(DeskTypography.controlLabel).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(work.bytes), countStyle: .memory))
                        .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                }
                HStack {
                    Text(guardModel.paused.count > 1 ? "\(guardModel.paused.count) tasks paused · memory limit" : "Local memory limit reached")
                        .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    Spacer()
                    Button("Stop", role: .destructive) { guardModel.stop(work) }
                    Button("Resume") { guardModel.resume(work) }
                }.buttonStyle(DeskButtonStyle(compact: true))
            }
            .padding(14).frame(width: 370)
            .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
            .overlay(RoundedRectangle(cornerRadius: DeskRadius.card).strokeBorder(DeskStyle.edge))
            .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        }
    }
}
