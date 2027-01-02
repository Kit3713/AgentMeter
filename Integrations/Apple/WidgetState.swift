#if os(macOS) && !SWIFT_PACKAGE
import Foundation
import Darwin
import Security
#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
import ActivityKit
#endif

/// Both executables compile this boundary. Neither an engine object nor a
/// machine identifier is a widget entry. Only the app reads the Glance report.
struct MeterWidgetReading: Codable, Equatable, Hashable, Sendable {
    static let version = 1
    static let maximumBytes = 3_584
    static let widgetKind = "io.github.kit3713.AgentMeter.Glance"
    static let controlKind = "io.github.kit3713.AgentMeter.HideWidget"

    enum Scope: String, Codable, Sendable { case local, machine, fleet }
    enum Preset: String, Codable, Sendable { case attention, quota, build, local, fleet }

    struct Metric: Codable, Hashable, Sendable {
        let id: String
        let text: String
        let deadline: Int?
        let estimated: Bool
        let verifiedOnly: Bool

        static let labels = [
            "agents.waiting":"Waiting", "agents.busy":"Busy",
            "timers.expired":"Expired", "timers.active":"Running timers", "timers.next":"Next timer",
            "quota.left":"Quota left", "quota.reset":"Quota reset",
            "ai.cpu":"AI CPU", "ai.memory":"AI memory", "ai.writes":"AI writes",
            "ai.transfers":"Windows process transfers", "children.writes":"Child writes",
            "children.transfers":"Windows child transfers", "system.power":"System power",
            "ai.power":"Est. AI power", "local.power":"Est. local power",
            "local.cpu":"Local AI CPU", "local.memory":"Local AI memory",
            "local.runtimes":"Runtimes", "local.tokens":"Local tokens",
            "fleet.reporting":"Reporting", "fleet.total":"Computers"
        ]
        var label: String {
            if id == "agents.waiting" && verifiedOnly { return "Verified waits" }
            if id == "system.power" && estimated { return "Est. system power" }
            return Self.labels[id] ?? "Reading"
        }
        var alert: Bool { (id == "agents.waiting" || id == "timers.expired") && (Int(text) ?? 0) > 0 }
    }

    struct Quota: Codable, Hashable, Sendable {
        let provider: Int?
        let label: String
        let leftPct: Double?
        let minutes: Int
        let reset: Int
        var forecast: String?
        var forecastUntil: Int?
        var window: String { minutes == 300 ? "5h" : "7d" }

        func forecastValid(through cutoff: Int) -> Bool {
            guard let forecast, let forecastUntil, provider != nil, leftPct != nil,
                  cutoff <= forecastUntil, forecastUntil <= reset,
                  (1...48).contains(forecast.utf8.count) else { return false }
            let duration = #"[0-9]{1,5}[dhms](?: [0-9]{1,2}[hm])?"#
            let fixed = ["Likely lasts to reset","Limit reached","No recent use","Early · Reset first"]
            return fixed.contains(forecast) || forecast.range(
                of:#"\A(?:(?:Early )?≈\#(duration) left|Resets in \#(duration)|Budget (?:<0\.01|[0-9][0-9., \x{202F}\x{A0}]{0,14}) pp/h)\z"#,
                options:.regularExpression) != nil
        }
    }

    private struct Incoming: Decodable {
        struct Field: Decodable {
            let id, text: String
            let label: String?
            let value: Double?
        }
        let schema: Int
        let scope: Scope
        let host, source, state: String
        let preset: Preset
        let observedAt, ageSeconds: Int
        let validUntil: Int?
        let waitingComplete: Bool?
        let metrics: [Field]
        let quotas: [Quota]
    }

    let schema: Int
    let scope: Scope
    let host: String
    let preset: Preset
    let partial: Bool
    let observedAt: Int
    let publishedAt: Int
    let validUntil: Int
    let metrics: [Metric]
    let quotas: [Quota]
    let quotaCount: Int
    let palette: Int
    let showPercent: Bool

    var displayHost: String {
        switch scope {
        case .local: return "This Mac"
        case .fleet: return "Fleet"
        case .machine: return host
        }
    }

    /// Drop free-form headings, detail strings, account IDs and all extension
    /// fields. Text values come from the same formatter as the desktop and CLI.
    static func project(_ object: [String:Any], palette: Int, showPercent: Bool, now: Int) -> Self? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject:object), data.count <= 16_384,
              let input = try? JSONDecoder().decode(Incoming.self,from:data),
              input.schema == version, input.source == "cached",
              ["fresh","partial"].contains(input.state),
              (1...4_102_444_800).contains(now), (1...now+10).contains(input.observedAt),
              (0...now).contains(input.ageSeconds), input.metrics.count <= 8, input.quotas.count <= 32
        else { return nil }
        let observation = min(input.observedAt,now-input.ageSeconds)
        let metrics = input.metrics.map { field -> Metric in
            let timed = field.id == "quota.reset" || field.id == "timers.next"
            let date = timed ? field.value.flatMap { Int(exactly:$0) } : nil
            return Metric(id:field.id,text:field.text,deadline:date,
                          estimated:field.id == "system.power" && field.label != "System power",
                          verifiedOnly:field.id == "agents.waiting" && input.waitingComplete != true)
        }
        // Legacy readers without a cutoff are eligible for one short tick.
        var expiry = min(input.validUntil ?? min(now+15,observation+60),input.quotas.map(\.reset).min() ?? Int.max,
                         metrics.compactMap(\.deadline).min() ?? Int.max,now+300)
        let quotas = input.quotas.prefix(4).map { quota in
            if quota.provider == nil {
                return Quota(provider:nil,label:"Quota",leftPct:quota.leftPct,minutes:quota.minutes,reset:quota.reset)
            }
            var value = quota
            if let end = quota.forecastUntil, quota.forecastValid(through:now+1) {
                expiry = min(expiry,end)
            } else {
                value.forecast = nil
                value.forecastUntil = nil
            }
            return value
        }
        let result = Self(schema:version,scope:input.scope,host:input.host,preset:input.preset,
                          partial:input.state == "partial",observedAt:observation,publishedAt:now,validUntil:expiry,
                          metrics:metrics,quotas:quotas,quotaCount:input.quotas.count,
                          palette:palette,showPercent:showPercent)
        guard result.usable(at:now), result.encoded() != nil else { return nil }
        return result
    }

    private static func safeQuota(_ quota: Quota, fleet: Bool) -> Bool {
        guard (1...80).contains(quota.label.utf8.count) else { return false }
        guard let kind = quota.provider else { return quota.label == "Quota" }
        let parts = quota.label.components(separatedBy:" · ")
        if fleet {
            guard parts.count == 2, nickname(parts[0]) else { return false }
        } else if parts.count != 1 { return false }
        guard let name = parts.last else { return false }
        let families = ["Codex","Claude","AG Gemini","AG Claude/GPT","Grok"]
        guard families.indices.contains(kind) else { return false }
        let family = families[kind]
        if name == family { return true }
        guard name.hasPrefix(family+" ") else { return false }
        let number = name.dropFirst(family.count+1)
        return (1...5).contains(number.count) && number.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func nickname(_ name:String) -> Bool {
        (1...32).contains(name.utf8.count) &&
            name.range(of:#"\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z"#,options:.regularExpression) != nil &&
            !(name.count == 32 && name.allSatisfy(\.isHexDigit))
    }

    private static func numericText(_ text: String) -> Bool {
        (1...80).contains(text.utf8.count) &&
        text.range(of:#"\A(?:<?[0-9]+(?:[.,][0-9]+)?(?:%|[KMB]| W| (?:[kMGT]?B)(?:/s)?)?|in [0-9]+[dhms](?: [0-9]+[hm])?)\z"#,
                   options:.regularExpression) != nil
    }

    func usable(at now: Int) -> Bool {
        guard schema == Self.version, (1...4_102_444_800).contains(now),
              (1...now).contains(publishedAt), (1...publishedAt).contains(observedAt),
              now < validUntil, validUntil <= publishedAt+300,
              (0...5).contains(palette), metrics.count <= 8,
              (0...32).contains(quotaCount), quotas.count == min(quotaCount,4),
              !metrics.isEmpty || !quotas.isEmpty else { return false }
        switch scope {
        case .local: guard host == "@local" else { return false }
        case .fleet: guard host == "@fleet" else { return false }
        case .machine: guard Self.nickname(host) else { return false }
        }
        return Set(metrics.map(\.id)).count == metrics.count && metrics.allSatisfy { metric in
            Metric.labels[metric.id] != nil && Self.numericText(metric.text) &&
            (metric.deadline.map { $0 >= validUntil && $0 <= 4_102_444_800 } ?? true)
        }
            && quotas.allSatisfy { quota in
                (quota.provider.map { (0...4).contains($0) } ?? true) &&
                ((quota.forecast == nil && quota.forecastUntil == nil) || quota.forecastValid(through:validUntil)) &&
                (quota.leftPct.map { $0.isFinite && (0...100).contains($0) } ?? true) &&
                [300,10080].contains(quota.minutes) && Self.safeQuota(quota,fleet:scope == .fleet) &&
                quota.reset >= validUntil && quota.reset <= 4_102_444_800
            }
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), data.count <= Self.maximumBytes else { return nil }
        return data
    }

    static func decode(_ data: Data, now: Int) -> Self? {
        guard data.count <= maximumBytes, let reading = try? JSONDecoder().decode(Self.self,from:data),
              reading.usable(at:now), reading.encoded() == data else { return nil }
        return reading
    }

    func sameSelection(as other: Self) -> Bool {
        scope == other.scope && host == other.host && preset == other.preset
    }

    func sameValues(as other: Self) -> Bool {
        sameSelection(as:other) && partial == other.partial && palette == other.palette &&
        showPercent == other.showPercent && metrics == other.metrics &&
        quotas == other.quotas && quotaCount == other.quotaCount
    }
}

/// Throttle ordinary changes. A shorter validity window, switch, alert
/// or lost coverage must never wait for a routine publishing interval.
struct MeterWidgetCadence {
    enum Action { case skip, save, reload }
    private var written: MeterWidgetReading?
    private var requested: MeterWidgetReading?

    mutating func action(for value: MeterWidgetReading) -> Action {
        guard let old = written, let shown = requested else {
            written = value
            requested = value
            return .reload
        }
        let now = value.publishedAt
        let alert = value.metrics.filter { ["agents.waiting","timers.expired"].contains($0.id) } !=
            old.metrics.filter { ["agents.waiting","timers.expired"].contains($0.id) }
        let missing = !Set(old.metrics.map(\.id)).isSubset(of:Set(value.metrics.map(\.id))) ||
            value.quotaCount < old.quotaCount ||
            old.quotas.contains { prior in
                !value.quotas.contains { row in
                    row.label == prior.label && row.provider == prior.provider && row.minutes == prior.minutes &&
                    row.reset == prior.reset && (prior.forecast == nil || row.forecast != nil)
                }
            }
        let urgent = !old.sameSelection(as:value) || value.validUntil < old.validUntil ||
            value.partial != old.partial || value.palette != old.palette || value.showPercent != old.showPercent ||
            !old.usable(at:now) || missing || (alert && now-old.publishedAt >= 15)
        let changed = !old.sameValues(as:value)
        let lead = min(15,max(1,(old.validUntil-old.publishedAt)/4))
        let staleSoon = now+lead >= old.validUntil && value.validUntil > old.validUntil
        guard urgent || staleSoon || (changed && now-old.publishedAt >= 30) ||
                (now-old.publishedAt >= 120 && value.validUntil > old.validUntil) else { return .skip }
        written = value
        if urgent || now+15 >= shown.validUntil || now-shown.publishedAt >= 300 {
            requested = value
            return .reload
        }
        return .save
    }
}

/// Mac-only App Group identifiers use the signing team's own prefix. The
/// group is never derived from a target, a preference or an environment key.
struct MeterWidgetStore: Sendable {
    static let appID = "io.github.kit3713.AgentMeter"
    static let extensionID = appID + ".Widgets"
    static let suffix = "." + appID + ".widgets"
    private let root: URL
    private static let folder = "WidgetSnapshot"
    private static let value = "glance"
    private static let pause = "paused"

    static func group(_ groups: [String]) -> String? {
        let candidates = groups.filter { value in
            value.utf8.count == 10+suffix.utf8.count && value.hasSuffix(suffix) &&
            value.utf8.prefix(10).allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    static func shared() -> Self? {
        guard let id = Bundle.main.bundleIdentifier,[appID,extensionID].contains(id),
              let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task,"com.apple.security.application-groups" as CFString,nil) as? [String],
              let group = group(groups),
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:group)
        else { return nil }
        return Self(root:url)
    }

    private init(root: URL) { self.root = root }
    #if AM_WIDGET_TESTS
    init(syntheticRoot: URL) { root = syntheticRoot }
    #endif

    private func directory(create: Bool) -> Int32 {
        let flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let group = open(root.path,flags)
        guard group >= 0 else { return -1 }
        defer { close(group) }
        if create && mkdirat(group,Self.folder,0o700) == 0 {
            var url = root.appendingPathComponent(Self.folder,isDirectory:true)
            var attrs = URLResourceValues()
            attrs.isExcludedFromBackup = true
            try? url.setResourceValues(attrs)
        }
        let folder = openat(group,Self.folder,flags)
        guard folder >= 0 else { return -1 }
        var info = stat()
        guard fstat(folder,&info) == 0,info.st_uid == geteuid(),info.st_mode & 0o077 == 0 else {
            close(folder)
            return -1
        }
        return folder
    }

    private func paused(_ dir: Int32) -> Bool {
        var marker = stat()
        return fstatat(dir,Self.pause,&marker,AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
    }

    func isPaused() -> Bool {
        let dir = directory(create:false)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        return paused(dir)
    }

    func hasEntry() -> Bool {
        let dir = directory(create:false)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        var item = stat()
        return fstatat(dir,Self.value,&item,AT_SYMLINK_NOFOLLOW) == 0 && item.st_mode & S_IFMT == S_IFREG
    }

    func read(at now: Int) -> MeterWidgetReading? {
        let dir = directory(create:false)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        guard !paused(dir) else { return nil }
        let handle = openat(dir,Self.value,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle,&info) == 0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(),info.st_nlink == 1,info.st_mode & 0o077 == 0,
              info.st_size > 0,info.st_size <= MeterWidgetReading.maximumBytes else { return nil }
        var bytes = Data(count:Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { Darwin.read(handle,$0.baseAddress,$0.count) }
        guard count == bytes.count, !paused(dir) else { return nil }
        return MeterWidgetReading.decode(bytes,now:now)
    }

    private func write(_ data: Data, to name: String, in dir: Int32) -> Bool {
        let staging = UUID().uuidString
        let handle = openat(dir,staging,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard handle >= 0 else { return false }
        defer { close(handle); unlinkat(dir,staging,0) }
        let n = data.withUnsafeBytes { Darwin.write(handle,$0.baseAddress,$0.count) }
        return n == data.count && renameat(dir,staging,dir,name) == 0
    }

    func save(_ reading: MeterWidgetReading, at now: Int) -> Bool {
        let dir = directory(create:true)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        guard reading.usable(at:now), let bytes = reading.encoded(), !paused(dir),
              write(bytes,to:Self.value,in:dir), !paused(dir) else {
            unlinkat(dir,Self.value,0)
            return false
        }
        return true
    }

    @discardableResult
    func clear() -> Bool {
        let dir = directory(create:false)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        return unlinkat(dir,Self.value,0) == 0
    }

    /// Visibility is independent of the host's opt-in. Resuming discards
    /// any earlier entry and waits for the next authorized publication.
    func setPaused(_ value: Bool) -> Bool {
        let dir = directory(create:true)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        if !value && !paused(dir) { return true }
        if value && !write(Data([1]),to:Self.pause,in:dir) { return false }
        guard unlinkat(dir,Self.value,0) == 0 || errno == ENOENT else { return false }
        return value || unlinkat(dir,Self.pause,0) == 0 || errno == ENOENT
    }
}

#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
@available(macOS 27.3, *)
struct MeterActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        let reading: MeterWidgetReading?
    }
    let endsAt: Int
}
#endif
#endif
