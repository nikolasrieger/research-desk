import SwiftUI
import AppKit
import Charts

struct StatisticsProject: Codable, Sendable, Identifiable {
    var id: String
    var name: String
    var host: String
    var path: String
    init(_ project: Project) {
        id = Self.key(host: project.host, path: project.path)
        name = project.name; host = project.host; path = project.path
    }
    static func key(host: String, path: String) -> String { host + ":" + (path as NSString).standardizingPath }
}

struct StatisticsJob: Codable, Equatable, Sendable {
    var project: String
    var submitted: Double
    var started: Double?
    var end: Double?
    var seconds: Double?
    var usesGPU: Bool?
    var localTimeZone: String? = nil
}

struct StatisticsState: Codable, Sendable {
    var projects: [String: StatisticsProject] = [:]
    var selectedSeconds: [String: [String: Double]] = [:]
    var jobs: [String: StatisticsJob] = [:]
    var selectedHourSeconds: [String: [String: [Int: Double]]]? = nil
    var providerTokenDays: [String: [String: [String: Int64]]]? = nil
    var providerTokenSources: [String: [String: [String: Int64]]]? = nil
    var tokenDays: [String: [String: Int64]]? = nil
    var mergedProjects: [String: String]? = nil
    var mergedTokenDays: [String: [String: Int64]]? = nil
}

struct StatisticsDay: Identifiable, Sendable {
    var id: String
    var date: Date
    var jobs = 0
    var tokens: Int64 = 0
    var selectedSeconds = 0.0
    var gpuSeconds = 0.0
    var cpuSeconds = 0.0
    var unknownSeconds = 0.0
    var computeSeconds: Double { gpuSeconds + cpuSeconds + unknownSeconds }
}

@MainActor final class StatisticsStore: ObservableObject {
    static let shared = StatisticsStore()
    @Published private(set) var revision = 0
    @Published var error = ""
    private(set) var state = StatisticsState()
    private let url: URL
    private let writer = DispatchQueue(label: "researchdesk.statistics.persistence", qos: .utility)
    private var timer: Timer?
    private var active: StatisticsProject?
    private var started: Date?
    private var selectionCalendar = Calendar.current
    private var dirty = false
    init(url: URL = WorkspaceStorage.fileURL.deletingLastPathComponent().appendingPathComponent("statistics.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let loaded = try? JSONDecoder().decode(StatisticsState.self, from: data) { state = loaded }
    }
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkpoint() }
        }
        timer?.tolerance = 10
    }
    private func resolvedProject(_ id: String) -> String {
        state.mergedProjects?[id] ?? id
    }
    func select(_ project: Project?, now: Date = Date()) {
        let next = project.map { project in
            let item = StatisticsProject(project)
            return state.projects[resolvedProject(item.id)] ?? item
        }
        if next?.id == active?.id { return }
        checkpoint(now: now)
        selectionCalendar = Calendar.current
        active = next; started = next == nil ? nil : now
        if let next { state.projects[next.id] = next; dirty = true }
    }
    func checkpoint(now: Date = Date()) {
        if let active, let started, now > started {
            Self.split(start: started, end: now, calendar: selectionCalendar) { day, seconds in
                state.selectedSeconds[active.id, default: [:]][day, default: 0] += seconds
            }
            if state.selectedHourSeconds == nil { state.selectedHourSeconds = [:] }
            Self.splitHours(start: started, end: now, calendar: selectionCalendar) { day, hour, seconds in
                state.selectedHourSeconds?[active.id, default: [:]][day, default: [:]][hour, default: 0] += seconds
            }
            self.started = now; selectionCalendar = Calendar.current; dirty = true
        }
        guard dirty else { return }
        revision += 1; dirty = false
        let snapshot = state, url = url
        writer.async { [weak self] in
            do {
                let data = try JSONEncoder().encode(snapshot)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in self?.error = "Could not save statistics: " + message }
            }
        }
    }
    func finish(now: Date = Date()) {
        select(nil, now: now); checkpoint(now: now)
        writer.sync {} // Drain the small final checkpoint before application termination.
        timer?.invalidate(); timer = nil
    }
    func moveWorkspace(from source: Project, to destination: Project) {
        checkpoint()
        let old = StatisticsProject(source), new = StatisticsProject(destination)
        let canonical = resolvedProject(old.id)
        guard canonical != new.id else { return }
        state.projects[old.id] = old
        state.projects[new.id] = new
        // Keep the original ledger key and record each machine/path as a data source.
        if state.mergedTokenDays == nil { state.mergedTokenDays = [:] }
        if state.mergedTokenDays?[canonical] == nil {
            let originalTokens = state.tokenDays?[canonical]
            state.mergedTokenDays?[canonical] = originalTokens
        }
        if let totals = state.tokenDays?.removeValue(forKey: new.id) {
            state.mergedTokenDays?[new.id] = totals
            if state.tokenDays?[canonical] == nil { state.tokenDays?[canonical] = [:] }
            for (day, count) in totals { state.tokenDays?[canonical]?[day, default: 0] += count }
        }
        for provider in Array((state.providerTokenDays ?? [:]).keys) {
            var values = state.providerTokenDays?[provider] ?? [:]
            var sources = state.providerTokenSources?[provider] ?? [:]
            if sources[canonical] == nil { sources[canonical] = values[canonical] }
            if let totals = values.removeValue(forKey: new.id) {
                sources[new.id] = totals
                for (day, count) in totals { values[canonical, default: [:]][day, default: 0] += count }
            }
            state.providerTokenDays?[provider] = values
            if state.providerTokenSources == nil { state.providerTokenSources = [:] }
            state.providerTokenSources?[provider] = sources
        }
        if let days = state.selectedSeconds.removeValue(forKey: new.id) {
            for (day, seconds) in days { state.selectedSeconds[canonical, default: [:]][day, default: 0] += seconds }
        }
        if let days = state.selectedHourSeconds?.removeValue(forKey: new.id) {
            for (day, hours) in days {
                for (hour, seconds) in hours { state.selectedHourSeconds?[canonical, default: [:]][day, default: [:]][hour, default: 0] += seconds }
            }
        }
        for id in Array(state.jobs.keys) where state.jobs[id]?.project == new.id { state.jobs[id]?.project = canonical }
        if state.mergedProjects == nil { state.mergedProjects = [:] }
        state.mergedProjects?[new.id] = canonical
        dirty = true
        checkpoint()
        writer.sync {}
    }

    func formerHosts(for projects: [Project]) -> Set<String> {
        let active = Set(projects.map { resolvedProject(StatisticsProject($0).id) })
        return Set(state.projects.values.filter { active.contains(resolvedProject($0.id)) }.map(\.host))
    }

    func register(_ projects: [Project]) {
        for project in projects {
            let item = StatisticsProject(project)
            state.projects[item.id] = item
        }
        dirty = true
    }
    func ingest(_ jobs: [DeskJob], host: String, now: Date = Date()) {
        for job in jobs {
            let original = StatisticsProject.key(host: host, path: job.project)
            let key = resolvedProject(original)
            if state.projects[key] == nil {
                state.projects[key] = StatisticsProject(Project(name: URL(fileURLWithPath: job.project).lastPathComponent, path: job.project, host: host))
            }
            let id = host + ":" + job.id
            let verified = job.status == "running" || job.ended != nil
            let seconds = job.runtime ?? (verified ? job.started.map { max(0, (job.ended ?? job.checked ?? now.timeIntervalSince1970) - $0) } : state.jobs[id]?.seconds)
            let observedEnd = verified || job.runtime != nil ? job.ended ?? job.checked ?? now.timeIntervalSince1970 : state.jobs[id]?.end ?? job.started
            let sample = StatisticsJob(project: key, submitted: min(job.submitted, state.jobs[id]?.submitted ?? job.submitted), started: job.started,
                end: job.started == nil ? nil : observedEnd, seconds: seconds,
                usesGPU: job.usesGPU ?? state.jobs[id]?.usesGPU,
                localTimeZone: state.jobs[id]?.localTimeZone ?? TimeZone.current.identifier)
            if state.jobs[id] != sample { state.jobs[id] = sample; dirty = true }
        }
    }
    func ingestTokens(_ totals: [String: [String: Int64]], host: String) {
        updateTokenDays(totals, host: host, provider: nil)
    }
    func ingestProviders(_ providers: [String: [String: [String: Int64]]], host: String) {
        var total: [String: [String: Int64]] = [:]
        for (provider, paths) in providers {
            updateTokenDays(paths, host: host, provider: provider)
            for (path, days) in paths {
                for (day, count) in days { total[path, default: [:]][day, default: 0] += count }
            }
        }
        ingestTokens(total, host: host)
    }
    private func updateTokenDays(_ totals: [String: [String: Int64]], host: String, provider: String?) {
        var values = provider.map { state.providerTokenDays?[$0] ?? [:] } ?? state.tokenDays ?? [:]
        var sources = provider.map { state.providerTokenSources?[$0] ?? [:] } ?? state.mergedTokenDays ?? [:]
        let aliases = state.mergedProjects ?? [:]
        let projects = state.projects.values.filter { $0.host == host }.sorted { $0.path.count > $1.path.count }
        let mergedTargets = Set(aliases.values)
        var observed: [String: [String: Int64]] = [:]
        for (path, days) in totals {
            let normalized = (path as NSString).standardizingPath
            guard let owner = projects.first(where: {
                let root = ($0.path as NSString).standardizingPath
                return normalized == root || normalized.hasPrefix(root == "/" ? root : root + "/")
            }) else { continue }
            for (day, count) in days { observed[owner.id, default: [:]][day, default: 0] += count }
        }
        for project in projects where aliases[project.id] != nil || mergedTargets.contains(project.id) {
            if let totals = observed[project.id] { sources[project.id] = totals }
        }
        for project in projects where aliases[project.id] == nil && !mergedTargets.contains(project.id) {
            values[project.id] = observed[project.id] ?? [:]
        }
        for target in mergedTargets {
            var combined: [String: Int64] = [:]
            for (source, days) in sources where resolvedProject(source) == target {
                for (day, count) in days { combined[day, default: 0] += count }
            }
            values[target] = combined
        }
        for source in aliases.keys { values.removeValue(forKey: source) }
        if let provider {
            var breakdown = state.providerTokenDays ?? [:]
            var retainedSources = state.providerTokenSources ?? [:]
            breakdown[provider] = values
            retainedSources[provider] = sources
            state.providerTokenDays = breakdown
            state.providerTokenSources = retainedSources
        } else {
            state.tokenDays = values
            state.mergedTokenDays = sources.isEmpty ? nil : sources
        }
        dirty = true
    }
    func tokens(year: Int, project: String?) -> Int64 {
        (state.tokenDays ?? [:]).filter { project == nil || $0.key == project }.values.reduce(0) { sum, days in
            sum + days.filter { $0.key.hasPrefix(String(year) + "-") }.values.reduce(0, +)
        }
    }
    var projects: [StatisticsProject] { state.projects.values.filter { state.mergedProjects?[$0.id] == nil }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
    nonisolated static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    nonisolated static func split(start: Date, end: Date, calendar: Calendar = .current, apply: (String, Double) -> Void) {
        guard end > start else { return }
        var cursor = start
        while cursor < end {
            guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)) else { break }
            let stop = min(next, end)
            apply(dayKey(cursor, calendar: calendar), stop.timeIntervalSince(cursor))
            cursor = stop
        }
    }
    nonisolated static func splitHours(start: Date, end: Date, calendar: Calendar, apply: (String, Int, Double) -> Void) {
        var cursor = start
        while cursor < end {
            guard let next = calendar.dateInterval(of: .hour, for: cursor)?.end, next > cursor else { break }
            let stop = min(next, end)
            apply(dayKey(cursor, calendar: calendar), calendar.component(.hour, from: cursor), stop.timeIntervalSince(cursor))
            cursor = stop
        }
    }

    func hourlyMean(year: Int, project: String?, compute: Bool) -> [Double] {
        var days: [String: [Int: Double]] = [:]
        let prefix = String(year) + "-"
        if compute {
            for job in state.jobs.values where project == nil || project == job.project {
                guard let start = job.started, let end = job.end, let duration = job.seconds, duration > 0, end > start else { continue }
                var calendar = Calendar.current
                if let zone = job.localTimeZone.flatMap(TimeZone.init(identifier:)) { calendar.timeZone = zone }
                guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                      let last = calendar.date(byAdding: .year, value: 1, to: first) else { continue }
                Self.splitHours(start: max(first, Date(timeIntervalSince1970: start)), end: min(last, Date(timeIntervalSince1970: end)), calendar: calendar) { day, hour, seconds in
                    days[day, default: [:]][hour, default: 0] += seconds * min(1, duration / (end - start))
                }
            }
        } else {
            for (id, totals) in state.selectedHourSeconds ?? [:] where project == nil || project == id {
                for (day, hours) in totals where day.hasPrefix(prefix) {
                    for (hour, seconds) in hours { days[day, default: [:]][hour, default: 0] += seconds }
                }
            }
        }
        guard !days.isEmpty else { return [] }
        return (0..<24).map { hour in days.values.reduce(0) { $0 + ($1[hour] ?? 0) } / Double(days.count) / 60 }
    }

    func providerTokens(year: Int, project: String?) -> [(String, Int64)] {
        (state.providerTokenDays ?? [:]).sorted { $0.key < $1.key }.map { provider, projects in
            (provider, projects.filter { project == nil || $0.key == project }.values.reduce(0) { total, days in
                total + days.filter { $0.key.hasPrefix(String(year) + "-") }.values.reduce(0, +)
            })
        }
    }

    func days(year: Int, project: String?, now: Date = Date(), calendar: Calendar = .current) -> [StatisticsDay] {
        guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let last = calendar.date(byAdding: .year, value: 1, to: first) else { return [] }
        var values: [String: StatisticsDay] = [:]
        var cursor = first
        while cursor < last {
            let key = Self.dayKey(cursor, calendar: calendar)
            values[key] = StatisticsDay(id: key, date: cursor)
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        for (key, totals) in state.selectedSeconds where project == nil || project == key {
            for (day, seconds) in totals where values[day] != nil { values[day]?.selectedSeconds += seconds }
        }
        for (key, totals) in state.tokenDays ?? [:] where project == nil || project == key {
            for (day, tokens) in totals where values[day] != nil { values[day]?.tokens += tokens }
        }
        if let active, let started, project == nil || project == active.id {
            Self.split(start: max(first, started), end: min(last, now), calendar: calendar) { key, seconds in values[key]?.selectedSeconds += seconds }
        }
        for job in state.jobs.values where project == nil || project == job.project {
            let submitted = Self.dayKey(Date(timeIntervalSince1970: job.submitted), calendar: calendar)
            values[submitted]?.jobs += 1
            guard let start = job.started, let end = job.end, let seconds = job.seconds, seconds > 0, end > start else { continue }
            let duration = end - start
            Self.split(start: max(first, Date(timeIntervalSince1970: start)), end: min(last, Date(timeIntervalSince1970: end)), calendar: calendar) { key, overlap in
                let allocation = overlap * min(1, seconds / duration)
                if job.usesGPU == true { values[key]?.gpuSeconds += allocation }
                else if job.usesGPU == false { values[key]?.cpuSeconds += allocation }
                else { values[key]?.unknownSeconds += allocation }
            }
        }
        return values.values.sorted { $0.date < $1.date }
    }
}

struct StatisticsPane: View {
    let projects: [Project]
    @ObservedObject var store: StatisticsStore
    @State private var project: String? = nil
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var metric = 0
    @State private var days: [StatisticsDay] = []
    @State private var selected: String?
    @State private var loading = false
    @State private var refreshed: Date?
    @State private var failures: [String] = []
    private var totalJobs: Int { days.reduce(0) { $0 + $1.jobs } }
    private var hours: Double { days.reduce(0) { $0 + $1.computeSeconds } / 3600 }
    @State private var hourlySlide = false
    @State private var footerHeight: CGFloat = 0
    private var selectedHours: Double { days.reduce(0) { $0 + $1.selectedSeconds } / 3600 }
    private var shownDay: StatisticsDay? { days.first { $0.id == selected } }
    private var totalTokens: Int64 { days.reduce(0) { $0 + $1.tokens } }
    private var metricTitle: String { ["Jobs submitted", "Compute time", "Time spent", "Tokens"][metric] }
    private var activeDays: Int { days.filter { value($0) > 0 }.count }
    private func value(_ day: StatisticsDay) -> Double {
        switch metric {
        case 0: return Double(day.jobs)
        case 1: return day.computeSeconds / 3600
        case 2: return day.selectedSeconds / 3600
        default: return Double(day.tokens)
        }
    }
    private func dayLabel(_ day: StatisticsDay) -> String {
        if metric == 0 { return "\(day.jobs) jobs" }
        if metric == 3 { return day.tokens.formatted() + " tokens" }
        return String(format: "%.2f hours", value(day))
    }
    var body: some View {
        GeometryReader { viewport in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DeskPageHeader(title: "Statistics") {
                    Menu {
                        Button { project = nil } label: {
                            if project == nil { Label("All projects", systemImage: "checkmark") }
                            else { Text("All projects") }
                        }
                        Divider()
                        ForEach(store.projects) { item in
                            Button { project = item.id } label: {
                                let title = item.name
                                if project == item.id { Label(title, systemImage: "checkmark") }
                                else { Text(title) }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "square.stack").font(.system(size: 11)).foregroundStyle(DeskStyle.muted)
                            Text(store.projects.first { $0.id == project }?.name ?? "All projects")
                                .font(DeskTypography.controlLabel).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(DeskStyle.muted)
                        }
                        .foregroundStyle(DeskStyle.accent).padding(.horizontal, 12).frame(height: 32)
                        .frame(minWidth: 140, maxWidth: 220)
                        .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5) }
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                        .help("Filter statistics by project")
                    Button { Task { await refresh() } } label: {
                        if loading { ProgressView().controlSize(.mini).frame(width: 14, height: 14) }
                        else { Image(systemName: "arrow.clockwise").frame(width: 14, height: 14) }
                    }
                        .buttonStyle(DeskButtonStyle(compact: true)).disabled(loading).help("Refresh job and token statistics")
                }
                LazyVGrid(columns: columns(width: min(viewport.size.width - 48, 1200), items: 4, minimum: 180, spacing: 12), spacing: 12) {
                    card("Jobs submitted", value: totalJobs.formatted(), detail: "Registered jobs", index: 0)
                    card("Compute time", value: String(format: "%.1f h", hours), detail: "Elapsed job hours", index: 1)
                    card("Time spent", value: String(format: "%.1f h", selectedHours), detail: "Time spent working on your projects, including while the app is unfocused", index: 2)
                    card("Tokens", value: totalTokens.formatted(.number.notation(.compactName)), detail: "Reported Claude/Codex input, cached input and output from saved conversations: " + totalTokens.formatted() + " tokens", index: 3)
                }
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Activity").font(.system(size: 14, weight: .medium)).foregroundStyle(DeskStyle.accent)
                            Text(metricTitle).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 12) {
                            Button { year -= 1 } label: { Image(systemName: "chevron.left").frame(width: 16, height: 24).contentShape(Rectangle()) }
                                .help("Previous year").accessibilityLabel("Previous year")
                            Text(String(year)).font(.system(size: 11, weight: .medium, design: .monospaced)).monospacedDigit()
                            Button { year += 1 } label: { Image(systemName: "chevron.right").frame(width: 16, height: 24).contentShape(Rectangle()) }
                                .disabled(year >= Calendar.current.component(.year, from: Date()))
                                .help("Next year").accessibilityLabel("Next year")
                        }.buttonStyle(.plain).font(.system(size: 9, weight: .medium)).foregroundStyle(DeskStyle.muted)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Color.white.opacity(0.025), in: Capsule())
                    }
                    calendarGrid(width: min(viewport.size.width - 48, 1200) - 36)
                    HStack(spacing: 6) {
                        if let day = shownDay {
                            Text(day.date.formatted(.dateTime.month(.abbreviated).day())).foregroundStyle(DeskStyle.accent)
                            Text("· " + dayLabel(day)).foregroundStyle(DeskStyle.muted).lineLimit(1)
                        } else {
                            Text("\(activeDays) active days").foregroundStyle(DeskStyle.muted)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 4) {
                            Text("Less").padding(.trailing, 3)
                            ForEach(0..<5) { level in RoundedRectangle(cornerRadius: 2).fill(color(level)).frame(width: 8, height: 8) }
                            Text("More").padding(.leading, 3)
                        }.help("Activity intensity, from less to more").accessibilityLabel("Activity intensity, from less to more")
                            .foregroundStyle(DeskStyle.muted.opacity(0.8))
                    }.font(.system(size: 10)).frame(height: 16)
                }.statisticsPanel()
                metricDetails(viewportHeight: viewport.size.height, width: min(viewport.size.width - 48, 1200) - 36)
                VStack(alignment: .leading, spacing: 22) {
                    if let day = shownDay {
                        HStack(alignment: .top, spacing: 32) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(day.date.formatted(date: .complete, time: .omitted)).font(DeskTypography.sectionTitle)
                                Text("\(day.jobs) jobs · \(String(format: "%.2f", day.selectedSeconds / 3600)) h spent · \(day.tokens.formatted()) tokens")
                                    .font(.caption).foregroundStyle(DeskStyle.muted)
                            }
                            Spacer()
                        }.padding(.horizontal, 4)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            if let refreshed { Text("Updated " + refreshed.formatted(date: .omitted, time: .shortened)) }
                            Spacer()
                            if !failures.isEmpty {
                                Label("Some hosts unavailable", systemImage: "wifi.slash")
                                    .help(failures.joined(separator: ", ") + ". Cached statistics are retained.")
                            }
                        }
                        if !store.error.isEmpty { DeskErrorBanner(message: store.error, title: "Statistics", onDismiss: { store.error = "" }) }
                    }.font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
            }.frame(maxWidth: 1200, alignment: .leading).padding(24)
                .frame(maxWidth: .infinity, alignment: .top)
                .coordinateSpace(name: "statisticsContent")
        }.background(DeskStyle.background)
        }
        .task { store.register(projects); store.checkpoint(); rebuild(); await refresh() }
        .onChange(of: store.revision) { _, _ in rebuild() }
        .onChange(of: project) { _, _ in selected = nil; rebuild() }
        .onChange(of: year) { _, _ in selected = nil; rebuild() }
    }
    private func card(_ title: String, value: String, detail: String, index: Int) -> some View {
        let series = stride(from: 0, to: days.count, by: 7).map { start in
            days[start..<min(start + 7, days.count)].reduce(0.0) { total, day in
                switch index {
                case 0: return total + Double(day.jobs)
                case 1: return total + day.computeSeconds / 3600
                case 2: return total + day.selectedSeconds / 3600
                default: return total + Double(day.tokens)
                }
            }
        }
        return StatisticsMetricCard(title: title, value: value,
                                    symbol: ["square.stack.3d.up", "cpu", "clock", "sparkle"][index],
                                    selected: metric == index, series: series, action: { metric = index })
            .help(detail + " · Chart shows activity across the selected year.")
    }
    private func color(_ level: Int) -> Color {
        level == 0 ? Color.white.opacity(0.035) : DeskStyle.highlight.opacity([0, 0.22, 0.42, 0.68, 0.95][level])
    }
    private func columns(width: CGFloat, items: Int, minimum: CGFloat, spacing: CGFloat) -> [GridItem] {
        var count = min(items, max(1, Int((width + spacing) / (minimum + spacing))))
        if items == 4 && count == 3 { count = 2 }
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
    }
    @ViewBuilder private func metricDetails(viewportHeight: CGFloat, width: CGFloat) -> some View {
        switch metric {
        case 0:
            RunningJobsOverview(projects: projects, viewportHeight: viewportHeight, footerSpace: footerHeight + 22)
        case 1:
            if hourlySlide {
                hourlyCard("Mean compute usage by hour", compute: true)
            } else {
                detailCard("Compute time by resource", showComputeSwitch: true) {
                    LazyVGrid(columns: columns(width: width, items: 3, minimum: 130, spacing: 10), alignment: .leading, spacing: 10) {
                        detailValue("CPU", hoursText(days.reduce(0) { $0 + $1.cpuSeconds }))
                        detailValue("GPU", hoursText(days.reduce(0) { $0 + $1.gpuSeconds }))
                        detailValue("Unknown", hoursText(days.reduce(0) { $0 + $1.unknownSeconds }))
                    }
                }
            }
        case 2:
            hourlyCard("Mean time spent by hour", compute: false)
        case 3:
            let providers = store.providerTokens(year: year, project: project)
            let unattributed = totalTokens - providers.reduce(0) { $0 + $1.1 }
            let itemCount = providers.count + (providers.contains(where: { $0.0 == "Gemini" }) ? 0 : 1) + (unattributed > 0 ? 1 : 0)
            detailCard("Tokens by provider") {
                if providers.isEmpty {
                    Text("Refresh statistics to load the provider breakdown.").foregroundStyle(DeskStyle.muted)
                } else {
                    LazyVGrid(columns: columns(width: width, items: itemCount, minimum: 130, spacing: 10), alignment: .leading, spacing: 10) {
                        ForEach(providers, id: \.0) { provider, count in
                            detailValue(provider, count.formatted())
                        }
                        if !providers.contains(where: { $0.0 == "Gemini" }) {
                            detailValue("Gemini", "No usage data").help("No Gemini CLI transcript with token counts was found. Research Desk’s Antigravity sessions do not currently supply a verified token total.")
                        }
                        if unattributed > 0 { detailValue("Unattributed", unattributed.formatted()) }
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private func hoursText(_ seconds: Double) -> String {
        (seconds / 3600).formatted(.number.precision(.fractionLength(1))) + " h"
    }

    private func detailCard<Content: View>(_ title: String, showComputeSwitch: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(DeskStyle.accent).accessibilityAddTraits(.isHeader)
                Spacer()
                if showComputeSwitch { computeSwitch }
            }
            content()
        }
        .statisticsPanel()
    }

    private var computeSwitch: some View {
        DeskSegmented(selection: $hourlySlide, options: [
            .init(value: false, title: "Resources", symbol: "square.stack"),
            .init(value: true, title: "By hour", symbol: "clock")
        ], fill: false, iconsOnly: true)
    }

    private func detailValue(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(DeskStyle.muted)
            Text(value).font(.system(size: 21, weight: .regular)).tracking(-0.4).monospacedDigit().foregroundStyle(DeskStyle.accent)
                .lineLimit(1).minimumScaleFactor(0.65)
        }
        .padding(.vertical, 10).padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hourlyCard(_ title: String, compute: Bool) -> some View {
        let means = store.hourlyMean(year: year, project: project, compute: compute)
        return detailCard(title, showComputeSwitch: compute) {
            if means.isEmpty {
                Text("No hourly data for this selection.").foregroundStyle(DeskStyle.muted)
            } else {
                Chart(means.indices, id: \.self) { hour in
                    BarMark(x: .value("Local hour", hour), y: .value("Mean minutes", means[hour]))
                        .foregroundStyle(DeskStyle.highlight.opacity(0.8)).cornerRadius(3)
                        .accessibilityLabel("\(hour):00")
                        .accessibilityValue(means[hour].formatted(.number.precision(.fractionLength(1))) + " minutes")
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 4, 8, 12, 16, 20]) { value in
                        if let hour = value.as(Int.self) { AxisValueLabel { Text("\(hour):00") } }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4])).foregroundStyle(Color.white.opacity(0.07))
                        AxisValueLabel().font(.system(size: 9)).foregroundStyle(DeskStyle.muted)
                    }
                }
                .chartYAxisLabel("Mean minutes", position: .top, alignment: .leading)
                .frame(height: 175)

            }

        }
    }

    private func calendarGrid(width: CGFloat) -> some View {
        let calendar = Calendar.current
        let offset = days.first.map { (calendar.component(.weekday, from: $0.date) + 5) % 7 } ?? 0
        let count = (offset + days.count + 6) / 7
        let maximum = days.map(value).max() ?? 0
        let side = min(18, max(8, (width - CGFloat(count) * 4) / CGFloat(count + 1)))
        return ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 4) {
                VStack(spacing: 4) {
                    Text(" ").frame(height: 15)
                    ForEach(0..<7) { row in Text(["M", "", "W", "", "F", "", ""][row]).font(.system(size: 8)).foregroundStyle(DeskStyle.muted).frame(width: side, height: side) }
                }
                ForEach(0..<count, id: \.self) { column in
                    VStack(spacing: 4) {
                        let index = column * 7 - offset
                        let month = (0..<7).compactMap { row -> StatisticsDay? in
                            let i = index + row
                            return days.indices.contains(i) && calendar.component(.day, from: days[i].date) == 1 ? days[i] : nil
                        }.first
                        Text(month.map { $0.date.formatted(.dateTime.month(.abbreviated)) } ?? " ")
                            .font(.system(size: 9)).foregroundStyle(DeskStyle.muted).fixedSize().frame(width: side, height: 15, alignment: .leading)
                        ForEach(0..<7) { row in
                            let i = index + row
                            if days.indices.contains(i) {
                                let day = days[i], v = value(day)
                                let level = v <= 0 ? 0 : max(1, min(4, Int(ceil(v / max(maximum, 0.001) * 4))))
                                StatisticsCalendarCell(side: side, color: color(level), selected: selected == day.id,
                                                       label: day.id + " · " + dayLabel(day),
                                                       action: { selected = selected == day.id ? nil : day.id })
                            } else { Color.clear.frame(width: side, height: side) }
                        }
                    }
                }
            }.padding(.bottom, 4)
        }.scrollIndicators(.hidden).frame(height: 7 * side + 47)
    }
    private func rebuild() { days = store.days(year: year, project: project) }
    private func refresh() async {
        guard !loading else { return }
        loading = true; failures = []
        let hosts = Array(Set(projects.map(\.host)).union(store.formerHosts(for: projects)))
        for batch in stride(from: 0, to: hosts.count, by: 4) {
            if Task.isCancelled { loading = false; return }
            let results = await withTaskGroup(of: (String, [DeskJob]?).self) { group in
                for host in hosts[batch..<min(batch + 4, hosts.count)] {
                    group.addTask { await Task.detached { (host, try? JobsBackend.statistics(host: host)) }.value }
                }
                var results: [(String, [DeskJob]?)] = []
                for await result in group { results.append(result) }
                return results
            }
            guard !Task.isCancelled else { loading = false; return }
            for (host, jobs) in results {
                if let jobs { store.ingest(jobs, host: host) }
                else { failures.append(host.isEmpty ? "This Mac" : host) }
            }
        }
        for batch in stride(from: 0, to: hosts.count, by: 4) {
            let results = await withTaskGroup(of: (String, [String: [String: [String: Int64]]]?).self) { group in
                for host in hosts[batch..<min(batch + 4, hosts.count)] {
                    group.addTask { await Task.detached { (host, try? TokenStatistics.read(host: host)) }.value }
                }
                var results: [(String, [String: [String: [String: Int64]]]?)] = []
                for await result in group { results.append(result) }
                return results
            }
            guard !Task.isCancelled else { loading = false; return }
            for (host, totals) in results {
                if let totals { store.ingestProviders(totals, host: host) }
                else { failures.append((host.isEmpty ? "This Mac" : host) + " (tokens)") }
            }
        }
        store.checkpoint(); refreshed = Date(); rebuild(); loading = false
    }
}
