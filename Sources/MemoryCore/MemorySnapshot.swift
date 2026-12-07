import Foundation
import Darwin

public enum MemoryPressure: Int, CaseIterable, Comparable {
    case normal = 0, warning, critical
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var title: String {
        switch self { case .normal: return "Normal"; case .warning: return "Elevated"; case .critical: return "Critical" }
    }
}

public struct MemorySnapshot {
    public let date: Date
    public let total: UInt64
    public let used: UInt64
    public let available: UInt64
    public let free: UInt64
    public let cached: UInt64
    public let purgeable: UInt64
    public let compressed: UInt64
    public let swap: UInt64?
    public let pressure: MemoryPressure
    public let swapouts: UInt64
    public let pageBytes: UInt64
    public let appMemory: UInt64?
    public let wired: UInt64?
    public let active, inactive, speculative, anonymous, fileBacked: UInt64
    public let uncompressed, pageins, pageouts, swapins, compressions, decompressions: UInt64
    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
    public var availableFraction: Double { total == 0 ? 1 : Double(available) / Double(total) }
    public var freeFraction: Double { total == 0 ? 0 : Double(free) / Double(total) }

    // File-backed resident pages are reclaimable, not additional allocated RAM.
    // Speculative pages are included in free_count, so never add them twice.
    public init(date: Date = Date(), total: UInt64, free: UInt64, speculative: UInt64,
                fileBacked: UInt64, purgeable: UInt64, compressed: UInt64,
                swap: UInt64?, pressure: MemoryPressure, swapouts: UInt64 = 0, pageBytes: UInt64 = 4096, anonymous: UInt64? = nil, wired: UInt64? = nil,
                active: UInt64 = 0, inactive: UInt64 = 0, uncompressed: UInt64 = 0,
                pageins: UInt64 = 0, pageouts: UInt64 = 0, swapins: UInt64 = 0,
                compressions: UInt64 = 0, decompressions: UInt64 = 0) {
        self.date = date; self.total = total
        self.active = min(active, total); self.inactive = min(inactive, total)
        self.speculative = min(speculative, total); self.anonymous = min(anonymous ?? 0, total)
        self.fileBacked = min(fileBacked, total); self.uncompressed = uncompressed
        self.pageins = pageins; self.pageouts = pageouts; self.swapins = swapins
        self.compressions = compressions; self.decompressions = decompressions
        let immediatelyFree = min(free, total)
        self.free = immediatelyFree
        // XNU also includes speculative pages in external_page_count. Remove
        // that overlap before adding the resident file cache to free pages.
        let speculativeCache = min(speculative, min(immediatelyFree, fileBacked))
        let nonSpeculativeCache = fileBacked - speculativeCache
        // Purgeable pages can overlap file-backed pages. Use the larger estimate,
        // rather than summing both and reporting the same physical pages twice.
        let reclaimable = min(max(nonSpeculativeCache, purgeable), total - immediatelyFree)
        let app = anonymous.map { min($0, total) > purgeable ? min($0, total) - purgeable : 0 }
        let boundedWired = wired.map { min($0, total) }
        if let app = app, let wired = boundedWired {
            // Public Mach components also used by the reference's displayed
            // headroom: app (anonymous minus purgeable), wired, and compressor.
            // Subtract sequentially to avoid overflowing inconsistent counters.
            let afterApp = total - app
            let afterWired = afterApp - min(wired, afterApp)
            let headroom = afterWired - min(compressed, afterWired)
            self.available = max(immediatelyFree, headroom)
        } else {
            self.available = immediatelyFree + reclaimable
        }
        self.used = total - available
        self.cached = min(fileBacked, total)
        self.purgeable = min(purgeable, total)
        self.compressed = min(compressed, total)
        self.swap = swap; self.pressure = pressure
        self.swapouts = swapouts; self.pageBytes = max(1, pageBytes)
        self.appMemory = app
        self.wired = boundedWired
    }
}

public enum MemoryReadError: LocalizedError {
    case kernel(kern_return_t)
    public var errorDescription: String? {
        switch self {
        case .kernel(let status): return "Memory statistics are unavailable (Mach error \(status))."
        }
    }
}

public enum MemoryReader {
    public static func read(pressure: MemoryPressure) throws -> MemorySnapshot {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw MemoryReadError.kernel(result) }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.stride
        let swapUsed: UInt64? = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? swap.xsu_used : nil
        let page = UInt64(vm_kernel_page_size)
        return MemorySnapshot(total: ProcessInfo.processInfo.physicalMemory,
                              free: UInt64(stats.free_count) * page,
                              speculative: UInt64(stats.speculative_count) * page,
                              fileBacked: UInt64(stats.external_page_count) * page,
                              purgeable: UInt64(stats.purgeable_count) * page,
                              compressed: UInt64(stats.compressor_page_count) * page,
                              swap: swapUsed, pressure: pressure, swapouts: stats.swapouts, pageBytes: page,
                              anonymous: UInt64(stats.internal_page_count) * page, wired: UInt64(stats.wire_count) * page,
                              active: UInt64(stats.active_count) * page, inactive: UInt64(stats.inactive_count) * page,
                              uncompressed: stats.total_uncompressed_pages_in_compressor * page,
                              pageins: stats.pageins, pageouts: stats.pageouts, swapins: stats.swapins,
                              compressions: stats.compressions, decompressions: stats.decompressions)
    }
}

public enum MemoryFormat {
    public static func bytes(_ value: UInt64) -> String {
        let gib = Double(value) / 1_073_741_824
        if gib >= 1 { return String(format: "%.1f GB", gib) }
        return String(format: "%.0f MB", Double(value) / 1_048_576)
    }
}
