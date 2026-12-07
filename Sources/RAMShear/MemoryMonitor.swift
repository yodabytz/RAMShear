import Foundation
import Combine
import MemoryCore

final class MemoryMonitor: ObservableObject {
    @Published private(set) var snapshot: MemorySnapshot?
    @Published private(set) var history: [MemorySnapshot] = []
    @Published private(set) var pressureKnown = false
    private var hasPressure = false
    @Published private(set) var error: String?
    private var timer: DispatchSourceTimer?
    private var source: DispatchSourceMemoryPressure?
    private let queue = DispatchQueue(label: "com.ramshear.monitor", qos: .utility)
    private var pressure = MemoryPressure.normal
    private var generation = UUID()
    var onSample: ((MemorySnapshot) -> Void)?

    static let refreshInterval: TimeInterval = 5
    private(set) var isMonitoring = false
    init(startSampling: Bool = true) {
        if startSampling { start() }
    }
    // Called on the main thread, like the ObservableObject's other entry points.
    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        generation = UUID()
        let token = generation
        queue.async { [weak self] in self?.hasPressure = false; self?.pressure = .normal }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        self.source = source
        source.setEventHandler { [weak self, weak source] in
            guard let self = self, let flags = source?.data else { return }
            self.hasPressure = true
            self.pressure = flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal
            self.sample(generation: token)
        }
        source.resume()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(5), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.sample(generation: token) }
        self.timer = timer
        timer.resume()
    }
    func refresh() {
        guard isMonitoring else { return }
        let token = generation
        queue.async { [weak self] in self?.sample(generation: token) }
    }
    func stop() {
        guard isMonitoring else { return }
        isMonitoring = false; generation = UUID()
        pressureKnown = false
        timer?.cancel(); source?.cancel(); timer = nil; source = nil
        queue.async { [weak self] in self?.hasPressure = false; self?.pressure = .normal }
    }
    func setCleaningActive(_ active: Bool) {
        // Keep the background cadence constant; phase transitions request readings.
        if active { refresh() }
    }
    func resetAfterWake() {
        DispatchQueue.main.async { self.history.removeAll() }
        let token = generation
        queue.async { [weak self] in
            self?.hasPressure = false; self?.pressure = .normal
            self?.sample(generation: token)
        }
    }
    private func sample(generation token: UUID) {
        do {
            // Read the kernel's current level as well as listening for transitions.
            // Dispatch does not guarantee an initial event when the app starts.
            var level: Int32 = 0
            var length = MemoryLayout<Int32>.size
            if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0 {
                hasPressure = true
                pressure = level >= 4 ? .critical : level >= 2 ? .warning : .normal
            }
            let next = try MemoryReader.read(pressure: pressure)
            let known = hasPressure
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isMonitoring, self.generation == token else { return }
                self.receive(next, pressureKnown: known)
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isMonitoring, self.generation == token else { return }
                self.error = error.localizedDescription
            }
        }
    }
    func receive(_ next: MemorySnapshot, pressureKnown: Bool) {
        snapshot = next; error = nil; self.pressureKnown = pressureKnown
        history.append(next)
        if history.count > 100 { history.removeFirst(history.count - 100) }
        onSample?(next)
    }
    deinit { timer?.cancel(); source?.cancel() }
}
