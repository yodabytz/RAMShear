import Foundation
import Darwin

/// Combines current kernel pressure with asynchronous transitions. Unknown is
/// explicit: allocation cleaning must not assume an unreadable level is normal.
public final class ReclaimPressureSensor {
    private let lock = NSLock()
    private var level: MemoryPressure?
    private let source: DispatchSourceMemoryPressure
    public init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical],
            queue: DispatchQueue(label: "com.ramshear.reclaim-pressure", qos: .userInitiated))
        source.setEventHandler { [weak self] in
            guard let self = self else { return }
            let flags = self.source.data
            self.lock.lock()
            self.level = flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal
            self.lock.unlock()
        }
        source.resume()
    }
    public func read() throws -> ReclaimReading {
        lock.lock()
        var raw: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &raw, &size, nil, 0) == 0 {
            level = raw >= 4 ? .critical : raw >= 2 ? .warning : .normal
        }
        let current = level
        lock.unlock()
        return ReclaimReading(memory: try MemoryReader.read(pressure: current ?? .normal), pressureKnown: current != nil)
    }
    deinit { source.cancel() }
}
