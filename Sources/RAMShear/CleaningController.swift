import Foundation
import Combine
import UserNotifications
import MemoryCore
import HelperProtocol

final class CleaningController: ObservableObject {
    enum Phase: String {
        case idle, purging, cleaning, reclaiming, measuring, finished, failed, cancelled
        var title: String {
            switch self {
            case .idle: return "Clean Memory Now"
            case .purging: return "Cleaning system caches…"
            case .cleaning: return "Reclaiming discardable RAM…"
            case .reclaiming: return "Reclaiming cached RAM…"
            case .measuring: return "Measuring free RAM…"
            case .finished: return "Cleaning complete"
            case .failed: return "Couldn’t clean memory"
            case .cancelled: return "Cleaning cancelled"
            }
        }
    }
    @Published private(set) var automaticDecision = AutomaticCleaningDecision.disabled
    @Published private(set) var busy = false
    @Published private(set) var phase = Phase.idle { didSet { recordDiagnosticStage() } }
    @Published private(set) var cleaningSamples: [MemorySnapshot] = []
    @Published private(set) var showCleaningGraph = false
    @Published private(set) var result: String?
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var cooldownUntil: Date?
    @Published private(set) var measurement: CleaningMeasurement?
    @Published private(set) var activeMode = CleaningMode.standard
    @Published private(set) var reclaimProgress: ReclaimProgress?
    @Published private(set) var reclaimReport: ReclaimReport?
    private var cancellation: ReclaimCancellation?
    typealias AdaptiveOperation = (CleaningMode, ReclaimCancellation, @escaping (ReclaimProgress) -> Void, @escaping (Result<ReclaimReport, Error>) -> Void) -> Void
    private let adaptiveOperation: AdaptiveOperation
    let diagnostics: CleaningDiagnostics?
    let helper: PrivilegedCleaner?
    private var purgeOutcome: PurgeOutcome?
    private var helperAttempted = false
    private var diagnosticID: UUID?
    private var diagnosticStarted = Date()
    private var diagnosticAutomatic = false
    private var diagnosticEvents: [CleaningDiagnostic.Event] = []
    private var diagnosticSamples: [CleaningDiagnostic.Sample] = []
    private let preferences: Preferences
    private let monitor: MemoryMonitor
    private var sessionStart = Date()
    private let currentTime: () -> Date
    private var preferenceSubscription: AnyCancellable?
    private var automaticPauseReason: String?
    private var lastAutomationLogKey: String?
    private var beforePressureKnown = false
    private var afterPressureKnown = false
    private var conditionSince: Date?
    private var previousSample: Date?
    private var conditionKey: String?
    private let manualOperation: (@escaping (Result<Void, Error>) -> Void) -> Void
    var onManualFailure: ((String) -> Void)?
    init(preferences: Preferences, monitor: MemoryMonitor,
         manualOperation: @escaping (@escaping (Result<Void, Error>) -> Void) -> Void = NativeMemoryCleaner.clean,
         adaptiveOperation: @escaping AdaptiveOperation = CleaningController.runAdaptive,
         diagnostics: CleaningDiagnostics? = nil, helper: PrivilegedCleaner? = nil,
         clock: @escaping () -> Date = Date.init) {
        self.preferences = preferences; self.monitor = monitor
        self.manualOperation = manualOperation
        self.adaptiveOperation = adaptiveOperation
        self.diagnostics = diagnostics; self.helper = helper
        self.currentTime = clock; self.sessionStart = clock()
        monitor.onSample = { [weak self] sample in
            guard let self = self else { return }
            if self.busy { self.recordCleaningSample(sample) }
            self.considerAutomatic(sample)
        }
        preferenceSubscription = preferences.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.preferences.automatic { self.automaticPauseReason = nil }
                if let sample = self.monitor.snapshot { self.considerAutomatic(sample) }
                else { self.updateAutomatic(self.preferences.automatic ? .unavailable : .disabled, sample: nil) }
            }
        }
        if let sample = monitor.snapshot { considerAutomatic(sample) }
        else { updateAutomatic(preferences.automatic ? .unavailable : .disabled, sample: nil) }
    }
    static func runAdaptive(mode: CleaningMode, cancellation: ReclaimCancellation,
                            progress: @escaping (ReclaimProgress) -> Void,
                            completion: @escaping (Result<ReclaimReport, Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let sensor = ReclaimPressureSensor()
            let outcome = Result { try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: mode == .extreme),
                cancellation: cancellation, read: sensor.read, afterRelease: NativeMemoryCleaner.reclaim,
                progress: { value in DispatchQueue.main.async { progress(value) } }) }
            DispatchQueue.main.async { completion(outcome) }
        }
    }
    func cancel() {
        cancellation?.cancel()
        if canCancel {
            diagnosticEvents.append(.init(date: Date(), stage: "Cancel requested"))
            persistDiagnostics()
        }
    }
    private func recordDiagnosticStage() {
        guard diagnosticID != nil else { return }
        diagnosticEvents.append(.init(date: Date(), stage: phase.rawValue))
        persistDiagnostics()
    }
    private func persistDiagnostics() {
        guard let id = diagnosticID, let diagnostics = diagnostics else { return }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let terminal = phase == .finished || phase == .failed || phase == .cancelled
        var report = CleaningDiagnostic(schemaVersion: 4, id: id, started: diagnosticStarted, updated: Date(),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: architecture,
            mode: activeMode == .standard ? "Normal" : "Extreme", phase: phase.rawValue,
            automatic: diagnosticAutomatic, systemCachePurge: helperAttempted,
            helperAvailable: helper?.available == true, trigger: preferences.cleaningTrigger.rawValue,
            thresholdPercent: preferences.thresholdPercent, intervalMinutes: preferences.intervalMinutes,
            cooldownMinutes: preferences.cooldownMinutes, stopReason: reclaimReport?.stop.rawValue,
            completedPasses: reclaimReport?.passesCompleted, peakTemporaryBytes: reclaimReport?.peakTemporaryBytes,
            allocationSeconds: reclaimReport?.elapsed, progressFraction: reclaimProgress?.fraction,
            plannedPassBytes: reclaimProgress?.plannedBytes, completed: terminal,
            summary: result ?? phase.title, details: resultDetails ?? "Final measurement is not available.",
            events: diagnosticEvents, samples: diagnosticSamples)
        report.passesAttempted = reclaimReport?.passesAttempted
        report.earlyReleases = reclaimReport?.earlyReleases
        report.compressionLimitBytes = reclaimReport?.compressionLimitBytes
        report.swapLimitBytes = reclaimReport?.swapLimitBytes
        // The engine releases all mappings before returning, including hard-stop
        // and error paths. Do not retain the last allocation reading as live RAM.
        report.heldTemporaryBytes = phase == .reclaiming && reclaimReport == nil ? reclaimProgress?.heldBytes : 0
        report.currentPass = reclaimProgress?.pass
        report.plannedPasses = reclaimProgress?.passes
        report.purgeOutcome = purgeOutcome
        diagnostics.save(report)
    }
    var canCancel: Bool { busy && phase == .reclaiming }
    var reclaimNote: String? { reclaimReport?.stop.explanation }
    var liveChange: String {
        guard let first = cleaningSamples.first, let latest = cleaningSamples.last else { return "Reading memory…" }
        if latest.free >= first.free {
            return "+\(MemoryFormat.bytes(latest.free - first.free)) free RAM"
        }
        return "−\(MemoryFormat.bytes(first.free - latest.free)) free RAM"
    }
    var resultDetails: String? {
        guard let measured = measurement else { return nil }
        let mode = activeMode == .standard ? "Normal" : "Extreme"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let before = measured.before, after = measured.after
        let swap = before.swap.flatMap { old in after.swap.map { "\(old) → \($0) bytes" } } ?? "unavailable"
        return """
        RAMShear \(version) · \(mode) Clean
        System purge: \(purgeOutcome?.message ?? "not used; native cleaning")
        \(result ?? measured.summary)
        Allocation pass: \(reclaimReport?.stop.explanation ?? "not run")
        Peak temporary allocation: \(reclaimReport?.peakTemporaryBytes ?? 0) bytes
        Completed adaptive passes: \(reclaimReport?.passesCompleted ?? 0)
        Attempted passes: \(reclaimReport?.passesAttempted ?? 0)
        Early buffer releases: \(reclaimReport?.earlyReleases ?? 0)
        Overall compression limit: \(reclaimReport?.compressionLimitBytes ?? 0) bytes
        Swapouts: \(before.swapouts) → \(after.swapouts) pages
        Available RAM: \(before.available) → \(after.available) bytes
        App memory: \(before.appMemory.map(String.init) ?? "unavailable") → \(after.appMemory.map(String.init) ?? "unavailable") bytes
        Wired memory: \(before.wired.map(String.init) ?? "unavailable") → \(after.wired.map(String.init) ?? "unavailable") bytes
        Paging growth limit: \(reclaimReport?.swapLimitBytes ?? 0) bytes
        Free RAM: \(before.free) → \(after.free) bytes
        Peak free RAM observed: \(measured.peakFree) bytes
        Discardable: \(before.purgeable) → \(after.purgeable) bytes
        File cache: \(before.cached) → \(after.cached) bytes
        Compressed: \(before.compressed) → \(after.compressed) bytes
        Swap: \(swap)
        Pressure: \(beforePressureKnown ? before.pressure.title : "unknown") → \(afterPressureKnown ? after.pressure.title : "unknown")
        Observation window: \(String(format: "%.2f", after.date.timeIntervalSince(before.date))) seconds
        Observed system-wide changes include other apps' activity. They are not proof of performance improvement.
        """
    }
    private func recordCleaningSample(_ sample: MemorySnapshot) {
        guard let first = cleaningSamples.first, let latest = cleaningSamples.last,
              sample.date >= first.date, sample.date > latest.date else { return }
        cleaningSamples.append(sample)
        if cleaningSamples.count > 128 { cleaningSamples.remove(at: 1) }
        diagnosticSamples.append(.init(sample, pressureKnown: monitor.pressureKnown))
        if diagnosticSamples.count > 128 { diagnosticSamples.remove(at: 1) }
        persistDiagnostics()
    }
    private func finish(phase: Phase) {
        self.phase = phase; busy = false
        monitor.setCleaningActive(false)
        if phase == .finished { cooldownUntil = currentTime().addingTimeInterval(Self.minimumManualInterval) }
        if let sample = cleaningSamples.last { considerAutomatic(sample) }
        // Keep errors visible until another attempt; do not hide the reason.
        if phase == .failed || phase == .cancelled { return }
        let attempt = lastAttempt
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self = self, !self.busy, self.lastAttempt == attempt else { return }
            self.showCleaningGraph = false
        }
    }
    func resetAfterWake() {
        sessionStart = currentTime(); conditionSince = nil; previousSample = nil
        updateAutomatic(preferences.automatic ? .unavailable : .disabled, sample: nil)
    }
    static let minimumManualInterval: TimeInterval = 30
    var canAutomaticallyClean: Bool { true }
    func automaticStatus(at date: Date = Date()) -> String {
        let percent = Int(preferences.thresholdPercent)
        func remaining(_ deadline: Date) -> String {
            let seconds = max(0, Int(ceil(deadline.timeIntervalSince(date))))
            return seconds >= 60 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : "\(seconds)s"
        }
        switch automaticDecision {
        case .disabled: return automaticPauseReason.map { "Auto Clean paused: \($0)" } ?? "Automatic cleaning is off"
        case .unavailable: return "Auto Clean: waiting for a fresh memory reading"
        case .busy: return "Auto Clean: cleaning in progress"
        case .aboveThreshold: return "Auto Clean armed · triggers below \(percent)% available"
        case .waitingForPressure: return "Auto Clean: waiting for \(preferences.criticalOnly ? "critical" : "elevated") pressure"
        case .pressureUnknown: return "Auto Clean: selected pressure condition is unavailable"
        case .startup(let until): return "Auto Clean: startup check · \(remaining(until))"
        case .verifying(let until): return "Low available RAM · Auto Clean in \(remaining(until))"
        case .cooldown(let until): return "Auto Clean cooldown · \(remaining(until)) remaining"
        case .ready: return "Auto Clean: starting \(preferences.cleaningMode == .standard ? "Normal" : "Extreme") clean"
        }
    }
    private func updateAutomatic(_ decision: AutomaticCleaningDecision, sample: MemorySnapshot?) {
        // The existing five-second memory samples also refresh active countdowns.
        // No extra idle timer or repeated disk writes are needed.
        if automaticDecision != decision || decision.nextAction != nil { automaticDecision = decision }
        let key = "\(decision.code)|\(decision.nextAction?.timeIntervalSince1970 ?? 0)|\(preferences.automatic)|\(preferences.cleaningMode.rawValue)|\(preferences.cleaningTrigger.rawValue)|\(preferences.thresholdPercent)|\(preferences.intervalMinutes)|\(preferences.cooldownMinutes)|\(preferences.criticalOnly)|\(automaticPauseReason ?? "")"
        guard key != lastAutomationLogKey else { return }
        lastAutomationLogKey = key
        diagnostics?.saveAutomation(AutomationDiagnostic(date: currentTime(), state: decision.code,
            status: automaticStatus(at: currentTime()), enabled: preferences.automatic,
            mode: preferences.cleaningMode.rawValue, trigger: preferences.cleaningTrigger.rawValue,
            thresholdPercent: preferences.thresholdPercent, intervalMinutes: preferences.intervalMinutes,
            cooldownMinutes: preferences.cooldownMinutes, available: sample?.available, total: sample?.total,
            pressure: monitor.pressureKnown ? sample?.pressure.title : nil,
            nextAction: decision.nextAction, lastAttempt: lastAttempt))
    }
    func considerAutomatic(_ sample: MemorySnapshot) {
        let now = currentTime(), policy = preferences.policy
        let key = "\(preferences.automatic)|\(preferences.cleaningMode.rawValue)|\(policy.trigger.rawValue)|\(policy.availableThreshold)|\(policy.minimumPressure.rawValue)"
        if conditionKey != key { conditionSince = nil; conditionKey = key }
        guard preferences.automatic else {
            conditionSince = nil; updateAutomatic(.disabled, sample: sample); return
        }
        if busy {
            conditionSince = nil; updateAutomatic(.busy, sample: sample); return
        }
        guard monitor.error == nil, abs(now.timeIntervalSince(sample.date)) <= 10 else {
            conditionSince = nil; updateAutomatic(.unavailable, sample: sample); return
        }
        if let previous = previousSample, sample.date.timeIntervalSince(previous) > 10 { conditionSince = nil }
        previousSample = sample.date
        if policy.qualifies(sample, pressureKnown: monitor.pressureKnown) {
            if conditionSince == nil { conditionSince = now }
        } else { conditionSince = nil }
        let decision = policy.decision(snapshot: sample, now: now, conditionSince: conditionSince,
            lastAttempt: lastAttempt, busy: busy, sessionStart: sessionStart, pressureKnown: monitor.pressureKnown)
        updateAutomatic(decision, sample: sample)
        if decision == .ready { clean(automatic: true) }
    }
    var manualReady: Bool {
        isManualReady(at: currentTime())
    }
    func cooldownSeconds(at date: Date = Date()) -> Int {
        guard let end = cooldownUntil else { return 0 }
        return max(0, Int(ceil(end.timeIntervalSince(date))))
    }
    func isManualReady(at date: Date) -> Bool {
        !busy && cooldownSeconds(at: date) == 0
    }
    func clean(automatic: Bool = false, mode requestedMode: CleaningMode? = nil) {
        guard manualReady else { return }
        // Defense in depth: an automatic caller cannot bypass pressure gating
        // by invoking this entry point directly instead of considerAutomatic.
        if automatic {
            guard let snapshot = monitor.snapshot, monitor.error == nil,
                  abs(currentTime().timeIntervalSince(snapshot.date)) <= 10,
                  preferences.policy.qualifies(snapshot, pressureKnown: monitor.pressureKnown) else { return }
        }
        diagnosticID = UUID(); diagnosticStarted = currentTime(); diagnosticAutomatic = automatic
        diagnosticEvents = []; diagnosticSamples = []; purgeOutcome = nil; helperAttempted = false
        activeMode = requestedMode ?? preferences.cleaningMode
        measurement = nil; reclaimProgress = nil; reclaimReport = nil; cleaningSamples = []
        guard let before = try? MemoryReader.read(pressure: monitor.snapshot?.pressure ?? .normal) else {
            result = "Could not read memory usage. Try again shortly."
            phase = .failed; showCleaningGraph = true
            if automatic {
                conditionSince = nil
                automaticPauseReason = result
                preferences.automatic = false
                updateAutomatic(.disabled, sample: monitor.snapshot)
            }
            return
        }
        let previousAttempt = lastAttempt
        let mode = requestedMode ?? preferences.cleaningMode
        activeMode = mode
        beforePressureKnown = monitor.pressureKnown; afterPressureKnown = false
        let previousCooldown = cooldownUntil
        lastAttempt = currentTime(); result = nil
        measurement = nil; reclaimProgress = nil; reclaimReport = nil
        cancellation = ReclaimCancellation()
        cooldownUntil = currentTime().addingTimeInterval(Self.minimumManualInterval)
        cleaningSamples = [before]
        diagnosticSamples = [.init(before, pressureKnown: beforePressureKnown)]
        // Prepare the new phase before busy observers re-layout the popover.
        phase = .cleaning
        busy = true; showCleaningGraph = true
        conditionSince = nil
        updateAutomatic(preferences.automatic ? .busy : .disabled, sample: before)
        monitor.setCleaningActive(true)
        let complete: (Result<Void, Error>) -> Void = { [weak self] outcome in
            guard let self = self else { return }
            switch outcome {
            case .failure(let error):
                self.result = error.localizedDescription
                let cancelled = (error as? UtilityError)?.cancelled == true
                self.finish(phase: cancelled ? .cancelled : .failed)
                if cancelled { self.lastAttempt = previousAttempt; self.cooldownUntil = previousCooldown }
                if automatic {
                    self.automaticPauseReason = error.localizedDescription
                    self.preferences.automatic = false
                    self.updateAutomatic(.disabled, sample: self.cleaningSamples.last)
                }
                else if !cancelled { self.onManualFailure?(error.localizedDescription) }
            case .success:
                // Sample immediately, before other apps reuse newly freed pages.
                if let immediate = try? MemoryReader.read(pressure: self.monitor.snapshot?.pressure ?? .normal) {
                    self.recordCleaningSample(immediate)
                }
                self.phase = .measuring
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.monitor.refresh()
                    guard let after = try? MemoryReader.read(pressure: self.monitor.snapshot?.pressure ?? .normal) else {
                        self.result = "Cleaning finished; the memory measurement is unavailable."
                        self.finish(phase: .finished); return
                    }
                    self.recordCleaningSample(after)
                    let measured = CleaningMeasurement(before: before, after: after, samples: self.cleaningSamples)
                    self.measurement = measured
                    self.afterPressureKnown = self.monitor.pressureKnown
                    self.result = measured.summary
                    self.finish(phase: .finished)
                    if self.preferences.notifications { self.notify(self.result!) }
                }
            }
        }
        let nativeAndAdaptive: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.phase = .cleaning
            self.manualOperation { [weak self] nativeResult in
                guard let self = self else { return }
                guard case .success = nativeResult else { complete(nativeResult); return }
                self.phase = .reclaiming
                let token = self.cancellation ?? ReclaimCancellation()
                self.adaptiveOperation(mode, token, { [weak self] progress in
                    guard let self = self else { return }
                    let passChanged = self.reclaimProgress?.pass != progress.pass
                    self.reclaimProgress = progress
                    if passChanged || progress.releasing {
                        self.diagnosticEvents.append(.init(date: Date(), stage: "Pass \(progress.pass)/\(progress.passes): \(progress.releasing ? "release and reassess" : "allocate")"))
                        self.persistDiagnostics()
                    }
                }, { [weak self] outcome in
                    guard let self = self else { return }
                    self.cancellation = nil
                    switch outcome {
                    case .success(let report): self.reclaimReport = report; complete(.success(()))
                    case .failure(let error): complete(.failure(error))
                    }
                })
            }
        }
        if let helper = helper, helper.available {
            helperAttempted = true; phase = .purging
            helper.clean { [weak self] outcome in
                guard let self = self else { return }
                switch outcome {
                case .success(let report):
                    self.purgeOutcome = report
                    self.diagnosticEvents.append(.init(date: Date(), stage: report.message))
                    self.persistDiagnostics()
                    if report.succeeded { nativeAndAdaptive() }
                    else { complete(.failure(UtilityError(message: report.message))) }
                case .failure(let error): complete(.failure(error))
                }
            }
        } else { nativeAndAdaptive() }
    }

    private func notify(_ body: String) {
        let content = UNMutableNotificationContent()
        content.title = "RAMShear"; content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
