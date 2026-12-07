import AppKit
import Combine
import MemoryCore

struct MemoryGrazerRow: Identifiable {
    let grazer: MemoryGrazer
    let icon: NSImage?
    var id: String { grazer.id }
}

final class MemoryGrazersMonitor: ObservableObject {
    @Published private(set) var rows: [MemoryGrazerRow] = []
    @Published private(set) var refreshing = false
    @Published private(set) var hasSample = false
    private var visible = false
    private var generation = UUID()
    private var timer: DispatchSourceTimer?
    private var scanning = false
    private var pendingRefresh = false
    private var icons: [String: NSImage] = [:]
    private let queue = DispatchQueue(label: "com.ramshear.memory-grazers", qos: .utility)

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible; generation = UUID()
        timer?.cancel(); timer = nil
        guard visible else { refreshing = false; pendingRefresh = false; return }
        refresh()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5, repeating: .seconds(5), leeway: .milliseconds(750))
        timer.setEventHandler { [weak self] in self?.refresh() }
        self.timer = timer; timer.resume()
    }
    func refresh() {
        guard visible else { return }
        guard !scanning else { pendingRefresh = true; return }
        scanning = true; refreshing = true
        let generation = self.generation
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> GrazerApplication? in
            guard !app.isTerminated, (app.activationPolicy == .regular || app.processIdentifier == getpid()), let bundle = app.bundleURL else { return nil }
            return GrazerApplication(pid: app.processIdentifier, name: app.localizedName ?? bundle.deletingPathExtension().lastPathComponent,
                bundlePath: bundle.standardizedFileURL.path)
        }
        queue.async { [weak self] in
            let processes = ProcessMemoryReader.scan(fallbackPIDs: apps.map(\.pid))
            let ranked = MemoryGrazers.rank(processes: processes, applications: apps)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.scanning = false
                guard self.visible, self.generation == generation else {
                    self.pendingRefresh = false
                    if self.visible { self.refresh() }
                    return
                }
                var icons: [String: NSImage] = [:]
                self.rows = ranked.map { grazer in
                    let icon = self.icons[grazer.id] ?? self.icon(for: grazer)
                    icons[grazer.id] = icon
                    return MemoryGrazerRow(grazer: grazer, icon: icon)
                }
                self.icons = icons // Keep only the three displayed, small icons.
                self.hasSample = true; self.refreshing = false
                if self.pendingRefresh { self.pendingRefresh = false; self.refresh() }
            }
        }
    }
    private func icon(for grazer: MemoryGrazer) -> NSImage? {
        guard let pid = grazer.applicationPID, let source = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        let icon = NSImage(size: NSSize(width: 20, height: 20))
        icon.lockFocus()
        source.draw(in: NSRect(x: 0, y: 0, width: 20, height: 20), from: .zero, operation: .sourceOver, fraction: 1)
        icon.unlockFocus()
        return icon
    }
    deinit { timer?.cancel() }
}
