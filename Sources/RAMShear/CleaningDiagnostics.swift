import Foundation
import Combine
import MemoryCore
import HelperProtocol

struct AutomationDiagnostic: Codable {
    let date: Date
    let state, status: String
    let enabled: Bool
    let mode, trigger: String
    let thresholdPercent, intervalMinutes, cooldownMinutes: Double
    let available, total: UInt64?
    let pressure: String?
    let nextAction, lastAttempt: Date?
    var text: String {
        let dates = ISO8601DateFormatter()
        return """
        RAMShear automatic-cleaning status
        State changed: \(dates.string(from: date))
        State: \(state)
        \(status)
        Enabled: \(enabled); method: \(mode); trigger: \(trigger)
        Available-memory threshold: \(thresholdPercent)%
        Minimum interval: \(intervalMinutes)m; cooldown: \(cooldownMinutes)m
        Available / total bytes: \(available.map(String.init) ?? "unknown") / \(total.map(String.init) ?? "unknown")
        Pressure: \(pressure ?? "unknown")
        Next action: \(nextAction.map { dates.string(from: $0) } ?? "none")
        Last cleaning attempt: \(lastAttempt.map { dates.string(from: $0) } ?? "none")
        Saved on state/settings changes; this is not a continuous sample history.
        """
    }
}

struct CleaningDiagnostic: Codable {
    struct Sample: Codable {
        let date: Date
        let total, used, free, available, cached, discardable, compressed, swapouts: UInt64
        let swap: UInt64?
        let appMemory, wired, pageBytes: UInt64?
        let pressure: String?
        var active, inactive, speculative, anonymous, fileBacked, uncompressed: UInt64?
        var pageins, pageouts, swapins, compressions, decompressions: UInt64?
        init(_ snapshot: MemorySnapshot, pressureKnown: Bool) {
            active = snapshot.active; inactive = snapshot.inactive; speculative = snapshot.speculative
            anonymous = snapshot.anonymous; fileBacked = snapshot.fileBacked; uncompressed = snapshot.uncompressed
            pageins = snapshot.pageins; pageouts = snapshot.pageouts; swapins = snapshot.swapins
            compressions = snapshot.compressions; decompressions = snapshot.decompressions
            date = snapshot.date; total = snapshot.total; used = snapshot.used; free = snapshot.free
            available = snapshot.available; cached = snapshot.cached; discardable = snapshot.purgeable
            compressed = snapshot.compressed; swapouts = snapshot.swapouts; swap = snapshot.swap
            appMemory = snapshot.appMemory; wired = snapshot.wired; pageBytes = snapshot.pageBytes
            pressure = pressureKnown ? snapshot.pressure.title : nil
        }
    }
    struct Event: Codable { let date: Date; let stage: String }
    let schemaVersion: Int
    let id: UUID
    let started, updated: Date
    let version, osVersion, architecture, mode, phase: String
    let automatic, systemCachePurge, helperAvailable: Bool
    let trigger: String
    let thresholdPercent, intervalMinutes, cooldownMinutes: Double
    let stopReason: String?
    let completedPasses: Int?
    let peakTemporaryBytes: UInt64?
    let allocationSeconds: Double?
    let progressFraction: Double?
    let plannedPassBytes: UInt64?
    let completed: Bool
    let summary, details: String
    let events: [Event]
    let samples: [Sample]
    var purgeOutcome: PurgeOutcome? = nil
    var passesAttempted: Int? = nil
    var earlyReleases: Int? = nil
    var compressionLimitBytes: UInt64? = nil
    var swapLimitBytes: UInt64? = nil
    var heldTemporaryBytes: UInt64? = nil
    var currentPass: Int? = nil
    var plannedPasses: Int? = nil

    var text: String {
        let formatter = ISO8601DateFormatter()
        let trace = events.map { "\(formatter.string(from: $0.date))  \($0.stage)" }.joined(separator: "\n")
        let readings = samples.map {
            "\(formatter.string(from: $0.date))  free=\($0.free) available=\($0.available) app=\($0.appMemory.map(String.init) ?? "unknown") wired=\($0.wired.map(String.init) ?? "unknown") cache=\($0.cached) discardable=\($0.discardable) compressed=\($0.compressed) swap=\($0.swap.map(String.init) ?? "unknown") swapouts=\($0.swapouts) pressure=\($0.pressure ?? "unknown")"
        }.joined(separator: "\n")
        return """
        RAMShear \(version) — local cleaning diagnostics
        Started: \(formatter.string(from: started))
        Updated: \(formatter.string(from: updated))
        OS: \(osVersion) (\(architecture))
        Mode: \(mode) · \(automatic ? "automatic" : "manual")
        State: \(phase) · \(completed ? "attempt ended" : "in progress; no final result yet")
        Privileged cleaning: \(systemCachePurge ? purgeOutcome?.message ?? "requested; no process status received" : "not used")
        Trigger: \(trigger); threshold: \(thresholdPercent)%; interval: \(intervalMinutes)m; cooldown: \(cooldownMinutes)m
        Allocation stop: \(stopReason ?? "not reported yet")
        Allocation progress: \(progressFraction.map { String(format: "%.1f%%", $0 * 100) } ?? "not reported yet")
        Planned bytes per pass: \(plannedPassBytes.map(String.init) ?? "not reported yet")
        Peak temporary bytes: \(peakTemporaryBytes.map(String.init) ?? "not reported yet")
        Completed adaptive passes: \(completedPasses.map(String.init) ?? "not reported yet")
        Attempted passes: \(passesAttempted.map(String.init) ?? "not reported yet")
        Early buffer releases: \(earlyReleases.map(String.init) ?? "not reported yet")
        Overall compression limit bytes: \(compressionLimitBytes.map(String.init) ?? "not reported yet")
        Overall paging limit bytes: \(swapLimitBytes.map(String.init) ?? "not reported yet")
        Current temporary bytes: \(heldTemporaryBytes.map(String.init) ?? "not reported yet")
        Allocation seconds: \(allocationSeconds.map { String(format: "%.3f", $0) } ?? "not reported yet")
        \(summary)

        \(details)

        Stages:
        \(trace)

        Samples (bytes; swapouts are pages):
        \(readings)

        Local only. Reports exclude passwords, application contents, and process lists.
        """
    }
}

/// Serial, bounded, local-only storage. Cleaning writes occur during attempts;
/// automation status writes only when its state/settings change, not per sample.
/// A partial latest cleaning report survives an interrupted app.
final class CleaningDiagnostics: ObservableObject {
    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/RAMShear", isDirectory: true)
    }
    let directory: URL
    var latestTextURL: URL { directory.appendingPathComponent("latest-clean.txt") }
    @Published private(set) var latestText: String?
    @Published private(set) var writeError: String?
    @Published private(set) var automationWriteError: String?
    private let queue = DispatchQueue(label: "com.ramshear.diagnostics", qos: .utility)
    private let retention: Int

    init(directory: URL = CleaningDiagnostics.defaultDirectory, retention: Int = 20) {
        self.directory = directory; self.retention = max(1, retention)
        latestText = try? String(contentsOf: directory.appendingPathComponent("latest-clean.txt"), encoding: .utf8)
    }
    func save(_ report: CleaningDiagnostic, completion: ((Error?) -> Void)? = nil) {
        queue.async {
            let error: Error?
            do {
                let manager = FileManager.default
                try manager.createDirectory(at: self.directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.directory.path)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(report)
                try self.write(data, to: self.directory.appendingPathComponent("latest-clean.json"))
                try self.write(Data(report.text.utf8), to: self.latestTextURL)
                if report.completed {
                    try self.write(data, to: self.directory.appendingPathComponent("clean-\(report.id.uuidString).json"))
                    let archives = try manager.contentsOfDirectory(at: self.directory,
                        includingPropertiesForKeys: [.contentModificationDateKey])
                        .filter { $0.lastPathComponent.hasPrefix("clean-") && $0.pathExtension == "json" }
                        .sorted {
                            if $0.lastPathComponent == $1.lastPathComponent { return false }
                            let current = "clean-\(report.id.uuidString).json"
                            if $0.lastPathComponent == current { return true }
                            if $1.lastPathComponent == current { return false }
                            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            return lhs == rhs ? $0.lastPathComponent > $1.lastPathComponent : lhs > rhs
                        }
                    for old in archives.dropFirst(self.retention) { try manager.removeItem(at: old) }
                }
                error = nil
            } catch let failure { error = failure }
            DispatchQueue.main.async {
                self.writeError = error?.localizedDescription
                if error == nil { self.latestText = report.text }
                completion?(error)
            }
        }
    }
    func saveAutomation(_ report: AutomationDiagnostic, completion: ((Error?) -> Void)? = nil) {
        queue.async {
            let error: Error?
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.directory.path)
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try self.write(try encoder.encode(report), to: self.directory.appendingPathComponent("latest-automation.json"))
                try self.write(Data(report.text.utf8), to: self.directory.appendingPathComponent("latest-automation.txt"))
                error = nil
            } catch let failure { error = failure }
            DispatchQueue.main.async { self.automationWriteError = error?.localizedDescription; completion?(error) }
        }
    }
    private func write(_ data: Data, to url: URL) throws {
        // Restrict temporary and final files, including the first write.
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
