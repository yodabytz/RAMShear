import Foundation
import Darwin
import MemoryCore

// Local comparison harness. Native performs one real clean; observe is a no-op
// control. External records the same window while the user runs another app.
struct Sample: Codable {
    let seconds: Double
    let phase: String
    let free, available, cached, discardable, compressed: UInt64
    let swap: UInt64?
    let appMemory, wired: UInt64?
    let pressure: String?
}
struct Report: Codable {
    let mode, osVersion, architecture: String
    let userID: UInt32
    let operationSeconds: Double?
    let operationError: String?
    let allocationStop: String?
    let temporaryBytes: UInt64?
    let netAvailableChange, netFreeChange, peakFreeChange, discardableChange, compressedChange: Int64
    let swapChange: Int64?
    let samples: [Sample]
    let note: String
}

let arguments = CommandLine.arguments
func argument(_ key: String, fallback: String) -> String {
    guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else { return fallback }
    return arguments[index + 1]
}
let mode = argument("--mode", fallback: "observe")
guard ["native", "normal", "extreme", "observe", "external"].contains(mode) else {
    fputs("Use --mode native, normal, extreme, observe, or external.\n", stderr); exit(2)
}
let seconds = min(60, max(5, Int(argument("--seconds", fallback: "15")) ?? 15))
let output = URL(fileURLWithPath: argument("--output", fallback: "build/benchmark-\(mode).json"))
let started = ProcessInfo.processInfo.systemUptime
var records: [Sample] = []
var snapshots: [MemorySnapshot] = []
func takeSample(_ phase: String) throws -> MemorySnapshot {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    let known = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
    let pressure: MemoryPressure = level >= 4 ? .critical : level >= 2 ? .warning : .normal
    let snapshot = try MemoryReader.read(pressure: pressure)
    records.append(Sample(seconds: ProcessInfo.processInfo.systemUptime - started, phase: phase,
                          free: snapshot.free, available: snapshot.available, cached: snapshot.cached,
                          discardable: snapshot.purgeable, compressed: snapshot.compressed,
                          swap: snapshot.swap, appMemory: snapshot.appMemory, wired: snapshot.wired, pressure: known ? pressure.title : nil))
    snapshots.append(snapshot)
    return snapshot
}
do {
    print("Recording three seconds of baseline; mode: \(mode).")
    for _ in 0..<3 { _ = try takeSample("baseline"); Thread.sleep(forTimeInterval: 1) }
    let before = try takeSample("before")
    var duration: Double?
    var errorText: String?
    var allocation: ReclaimReport?
    if ["native", "normal", "extreme"].contains(mode) {
        let operationStart = ProcessInfo.processInfo.systemUptime
        do {
            try NativeMemoryCleaner.reclaim()
            if mode != "native" {
                let sensor = ReclaimPressureSensor()
                allocation = try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: mode == "extreme"),
                    cancellation: ReclaimCancellation(), read: sensor.read, afterRelease: NativeMemoryCleaner.reclaim,
                    progress: { progress in print("Pass \(progress.pass)/\(progress.passes): \(Int(progress.fraction * 100))%") })
                print(allocation!.stop.explanation)
            }
        } catch { errorText = error.localizedDescription }
        duration = ProcessInfo.processInfo.systemUptime - operationStart
    } else if mode == "external" {
        print("Run the reference cleaner now. Recording its effects for \(seconds) seconds.")
        fflush(stdout)
    }
    let firstPostIndex = snapshots.count
    _ = try takeSample("immediate")
    for _ in 0..<seconds { Thread.sleep(forTimeInterval: 1); _ = try takeSample("followup") }
    let after = snapshots.last!
    let peak = snapshots[firstPostIndex...].map(\.free).max() ?? after.free
    #if arch(arm64)
    let architecture = "arm64"
    #else
    let architecture = "x86_64"
    #endif
    let swapChange: Int64? = before.swap.flatMap { old in after.swap.map { Int64($0) - Int64(old) } }
    let report = Report(mode: mode, osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
        architecture: architecture, userID: getuid(), operationSeconds: duration, operationError: errorText,
        allocationStop: allocation?.stop.rawValue, temporaryBytes: allocation?.peakTemporaryBytes,
        netAvailableChange: Int64(after.available) - Int64(before.available),
        netFreeChange: Int64(after.free) - Int64(before.free), peakFreeChange: Int64(peak) - Int64(before.free),
        discardableChange: Int64(after.purgeable) - Int64(before.purgeable),
        compressedChange: Int64(after.compressed) - Int64(before.compressed), swapChange: swapChange,
        samples: records,
        note: "Uncontrolled live workload. These are observed changes, not causal attribution or proof of performance improvement. Missing pressure/swap values mean this environment denied that statistic. Compare repeated runs under equivalent workloads.")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(report).write(to: output, options: .atomic)
    print("Saved \(output.path)")
    print("Net free change: \(report.netFreeChange) bytes; peak: \(report.peakFreeChange) bytes; operation: \(duration.map { String(format: "%.4f s", $0) } ?? "not timed")")
    if let error = errorText { fputs(error + "\n", stderr); exit(1) }
} catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
