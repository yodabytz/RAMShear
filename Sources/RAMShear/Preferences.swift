import Foundation
import Combine
import MemoryCore

enum CleaningMode: String, CaseIterable {
    case standard, extreme
}

final class Preferences: ObservableObject {
    private let defaults: UserDefaults
    @Published var automatic: Bool { didSet { save() } }
    @Published var thresholdPercent: Double { didSet { save() } }
    @Published var criticalOnly: Bool { didSet { save() } }
    @Published var intervalMinutes: Double { didSet { save() } }
    @Published var cooldownMinutes: Double { didSet { save() } }
    @Published var notifications: Bool { didSet { save() } }
    @Published var showAvailable: Bool { didSet { save() } }
    @Published var launchAtLogin: Bool { didSet { save() } }
    @Published var appearance: String { didSet { save() } }
    @Published var cleaningMode: CleaningMode { didSet { save() } }
    @Published var cleaningTrigger: CleaningTrigger { didSet { save() } }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["threshold": 15.0, "interval": 1.0, "cooldown": 10.0, "appearance": "system", "showAvailable": true])
        // Enable the requested menu bar readout for existing installations too.
        // Subsequent choices to hide it still persist normally.
        if !defaults.bool(forKey: "availableDisplayDefaultApplied") {
            defaults.set(true, forKey: "showAvailable")
            defaults.set(true, forKey: "availableDisplayDefaultApplied")
        }
        automatic = defaults.bool(forKey: "automatic")
        thresholdPercent = min(50, max(2, defaults.double(forKey: "threshold")))
        criticalOnly = defaults.bool(forKey: "criticalOnly")
        intervalMinutes = min(60, max(0.5, defaults.double(forKey: "interval")))
        cooldownMinutes = min(120, max(2, defaults.double(forKey: "cooldown")))
        notifications = defaults.bool(forKey: "notifications")
        showAvailable = defaults.bool(forKey: "showAvailable")
        launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        appearance = defaults.string(forKey: "appearance") ?? "system"
        // The obsolete opt-in must not silently enable a newly implemented helper.
        // Privileged access is now managed explicitly through Service Management.
        defaults.removeObject(forKey: "includeSystemCachePurge")
        cleaningMode = defaults.string(forKey: "cleaningMode") == "systemCaches" ? .extreme : CleaningMode(rawValue: defaults.string(forKey: "cleaningMode") ?? "") ?? .standard
        // Automatic cleaning is threshold-driven by default. Pressure-gated
        // behavior remains available to the policy layer when explicitly used.
        cleaningTrigger = .availableOnly
        defaults.set(cleaningTrigger.rawValue, forKey: "cleaningTrigger")

    }
    var policy: CleaningPolicy {
        CleaningPolicy(minimumPressure: criticalOnly ? .critical : .warning,
                       availableThreshold: thresholdPercent / 100,
                       interval: intervalMinutes * 60, cooldown: cooldownMinutes * 60,
                       trigger: cleaningTrigger)
    }
    private func save() {
        defaults.set(automatic, forKey: "automatic")
        defaults.set(thresholdPercent, forKey: "threshold")
        defaults.set(criticalOnly, forKey: "criticalOnly")
        defaults.set(intervalMinutes, forKey: "interval")
        defaults.set(cooldownMinutes, forKey: "cooldown")
        defaults.set(notifications, forKey: "notifications")
        defaults.set(showAvailable, forKey: "showAvailable")
        defaults.set(launchAtLogin, forKey: "launchAtLogin")
        defaults.set(appearance, forKey: "appearance")
        defaults.set(cleaningMode.rawValue, forKey: "cleaningMode")
        defaults.set(cleaningTrigger.rawValue, forKey: "cleaningTrigger")
    }
}
