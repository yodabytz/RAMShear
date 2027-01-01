import Foundation

public enum CleaningTrigger: String, CaseIterable {
    case availableOnly, pressureAndAvailable
}

public enum AutomaticCleaningDecision: Equatable {
    case disabled, unavailable, busy, aboveThreshold, waitingForPressure, pressureUnknown, ready
    case startup(until: Date), verifying(until: Date), cooldown(until: Date)
    public var code: String {
        switch self {
        case .disabled: return "disabled"
        case .unavailable: return "unavailable"
        case .busy: return "cleaning"
        case .aboveThreshold: return "aboveThreshold"
        case .waitingForPressure: return "waitingForPressure"
        case .pressureUnknown: return "pressureUnknown"
        case .ready: return "ready"
        case .startup: return "startup"
        case .verifying: return "verifying"
        case .cooldown: return "cooldown"
        }
    }
    public var nextAction: Date? {
        switch self {
        case .startup(let date), .verifying(let date), .cooldown(let date): return date
        default: return nil
        }
    }
}

public struct CleaningPolicy {
    public static let stabilityPeriod: TimeInterval = 30
    public var minimumPressure: MemoryPressure
    public var availableThreshold: Double
    public var interval: TimeInterval
    public var cooldown: TimeInterval
    public private(set) var trigger: CleaningTrigger
    public init(minimumPressure: MemoryPressure = .warning, availableThreshold: Double = 0.15,
                interval: TimeInterval = 60, cooldown: TimeInterval = 600,
                trigger: CleaningTrigger = .availableOnly) {
        self.minimumPressure = max(.warning, minimumPressure)
        self.availableThreshold = min(0.5, max(0.02, availableThreshold))
        self.interval = max(30, interval)
        self.cooldown = max(120, cooldown)
        self.trigger = trigger
    }
    public func qualifies(_ snapshot: MemorySnapshot, pressureKnown: Bool = true) -> Bool {
        guard snapshot.total > 0, snapshot.availableFraction <= availableThreshold else { return false }
        guard trigger == .pressureAndAvailable else { return true }
        return pressureKnown && snapshot.pressure >= minimumPressure
    }
    public func decision(snapshot: MemorySnapshot, now: Date, conditionSince: Date?, lastAttempt: Date?,
                         busy: Bool, enabled: Bool = true, sessionStart: Date? = nil,
                         pressureKnown: Bool = true) -> AutomaticCleaningDecision {
        guard enabled else { return .disabled }
        guard !busy else { return .busy }
        guard snapshot.total > 0 else { return .unavailable }
        guard snapshot.availableFraction <= availableThreshold else { return .aboveThreshold }
        if trigger == .pressureAndAvailable {
            guard pressureKnown else { return .pressureUnknown }
            guard snapshot.pressure >= minimumPressure else { return .waitingForPressure }
        }
        if let start = sessionStart, now < start.addingTimeInterval(Self.stabilityPeriod) {
            return .startup(until: start.addingTimeInterval(Self.stabilityPeriod))
        }
        if let attempt = lastAttempt {
            let next = attempt.addingTimeInterval(max(interval, cooldown))
            if now < next { return .cooldown(until: next) }
        }
        let stable = (conditionSince ?? now).addingTimeInterval(Self.stabilityPeriod)
        if now < stable { return .verifying(until: stable) }
        return .ready
    }
    public func shouldClean(snapshot: MemorySnapshot, now: Date, conditionSince: Date?,
                            lastAttempt: Date?, busy: Bool) -> Bool {
        decision(snapshot: snapshot, now: now, conditionSince: conditionSince,
            lastAttempt: lastAttempt, busy: busy) == .ready
    }
}
