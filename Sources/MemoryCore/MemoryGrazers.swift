import Foundation
import Darwin
import ProcessStats

public struct ProcessMemorySample {
    public let pid, parentPID: Int32
    public let name, executablePath: String
    public let footprint: UInt64
    public init(pid: Int32, parentPID: Int32, name: String, executablePath: String, footprint: UInt64) {
        self.pid = pid; self.parentPID = parentPID; self.name = name
        self.executablePath = executablePath; self.footprint = footprint
    }
}

public struct GrazerApplication {
    public let pid: Int32
    public let name, bundlePath: String
    public init(pid: Int32, name: String, bundlePath: String) {
        self.pid = pid; self.name = name; self.bundlePath = bundlePath
    }
}

public struct MemoryGrazer: Identifiable {
    public let id, name: String
    public let applicationPID: Int32?
    public let footprint: UInt64
    public let processCount: Int
}

public enum ProcessMemoryReader {
    public static func read(pid: Int32, userID: UInt32 = getuid()) -> ProcessMemorySample? {
        var info = ramshear_process_memory()
        guard ramshear_read_process(pid, userID, &info) == 1 else { return nil }
        let name = withUnsafePointer(to: &info.name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
        }
        let path = withUnsafePointer(to: &info.path) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4096) { String(cString: $0) }
        }
        return ProcessMemorySample(pid: info.pid, parentPID: info.parent_pid,
            name: name, executablePath: path, footprint: info.footprint)
    }
    public static func scan(fallbackPIDs: [Int32] = []) -> [ProcessMemorySample] {
        let estimated = Int(ramshear_list_pids(nil, 0))
        var pids = [Int32](repeating: 0, count: min(16_384, max(128, estimated + 128)))
        let count = pids.withUnsafeMutableBufferPointer {
            ramshear_list_pids($0.baseAddress, Int32($0.count))
        }
        let candidates = count > 0 ? Array(pids.prefix(min(Int(count), pids.count))) : fallbackPIDs
        let uid = getuid()
        return Set(candidates).filter { $0 > 0 }.compactMap { read(pid: $0, userID: uid) }
    }
}

public enum MemoryGrazers {
    public static func rank(processes: [ProcessMemorySample], applications: [GrazerApplication], limit: Int = 3) -> [MemoryGrazer] {
        guard limit > 0 else { return [] }
        // Explicit app ancestry takes priority over installation paths; an app
        // launched from Terminal must remain its own group, for example.
        var byPID: [Int32: ProcessMemorySample] = [:]
        for process in processes where process.pid > 0 { byPID[process.pid] = process }
        var appsByPID: [Int32: GrazerApplication] = [:]
        for app in applications where app.pid > 0 {
            guard let process = byPID[app.pid], process.executablePath.isEmpty ||
                process.executablePath.hasPrefix(app.bundlePath + "/") else { continue }
            appsByPID[app.pid] = app
        }
        let paths = appsByPID.values.sorted { $0.bundlePath.count > $1.bundlePath.count }
        func app(for process: ProcessMemorySample) -> GrazerApplication? {
            var pid = process.pid
            var visited = Set<Int32>()
            while pid > 1, visited.insert(pid).inserted, visited.count <= 64 {
                if let app = appsByPID[pid] { return app }
                guard let parent = byPID[pid]?.parentPID else { break }
                pid = parent
            }
            return paths.first { !process.executablePath.isEmpty && process.executablePath.hasPrefix($0.bundlePath + "/") }
        }
        struct Group { var name: String; var appPID: Int32?; var bytes: UInt64; var count: Int }
        var groups: [String: Group] = [:]
        for process in byPID.values where process.footprint > 0 {
            let owner = app(for: process)
            let key = owner.map { "app:" + $0.bundlePath } ?? (process.executablePath.isEmpty ? "pid:\(process.pid)" : "process:" + process.executablePath)
            let rawName = process.executablePath.isEmpty ? process.name : URL(fileURLWithPath: process.executablePath).lastPathComponent
            let serviceNames = ["com.apple.WebKit.WebContent": "Web Content", "com.apple.WebKit.GPU": "Web Graphics", "com.apple.WebKit.Networking": "Web Networking"]
            let name = owner?.name ?? serviceNames[rawName] ?? (rawName.isEmpty ? "Background process" : rawName)
            var group = groups[key] ?? Group(name: name, appPID: owner?.pid, bytes: 0, count: 0)
            let added = group.bytes.addingReportingOverflow(process.footprint)
            group.bytes = added.overflow ? UInt64.max : added.partialValue
            group.count += 1; groups[key] = group
        }
        return groups.map { MemoryGrazer(id: $0.key, name: $0.value.name, applicationPID: $0.value.appPID,
            footprint: $0.value.bytes, processCount: $0.value.count) }.sorted {
                if $0.footprint != $1.footprint { return $0.footprint > $1.footprint }
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.id < $1.id
            }.prefix(limit).map { $0 }
    }
}
