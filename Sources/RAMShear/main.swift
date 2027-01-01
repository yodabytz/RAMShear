import AppKit
import SwiftUI
import Combine
import MemoryCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let preferences = Preferences()
    private let monitor = MemoryMonitor()
    private let privilegedCleaner = PrivilegedCleaner()
    private let grazers = MemoryGrazersMonitor()
    private var cleaner: CleaningController!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var subscriptions = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Only one status item even when a login helper and user launch race.
        let thisLaunch = NSRunningApplication.current.launchDate ?? Date()
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.ramshear.app").contains(where: {
            $0.processIdentifier != getpid() && ($0.launchDate ?? .distantPast) <= thisLaunch
        }) {
            NSApp.terminate(nil); return
        }
        cleaner = CleaningController(preferences: preferences, monitor: monitor, diagnostics: CleaningDiagnostics(), helper: privilegedCleaner)
        privilegedCleaner.check()
        cleaner.onManualFailure = { [weak self] detail in
            DispatchQueue.main.async {
                self?.popover.performClose(nil)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "RAMShear couldn’t clean memory"
                alert.informativeText = detail
                alert.alertStyle = .warning
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Copy Details")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(detail, forType: .string)
                }
            }
        }
        preferences.launchAtLogin = LoginManager.currentEnabled(fallback: preferences.launchAtLogin)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = Branding.menuBarIcon(); button.imagePosition = .imageLeading
            button.target = self; button.action = #selector(togglePopover)
            button.setAccessibilityLabel("RAMShear memory monitor")
        }
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: AppearanceContainer(preferences: preferences, content:
            PopoverView(grazers: grazers, monitor: monitor, preferences: preferences, cleaner: cleaner,
                        showSettings: { [weak self] in self?.showSettings() },
                        closePopover: { [weak self] in self?.popover.performClose(nil) })))
        cleaner.$busy.removeDuplicates().sink { [weak self] busy in
            // Keep progress visible until dismissed using the ram icon, close
            // button, or Escape.
            self?.popover.behavior = busy ? .applicationDefined : .transient
            self?.grazers.refresh()
            self?.updateStatus(self?.monitor.snapshot)
        }.store(in: &subscriptions)
        monitor.$snapshot.sink { [weak self] snapshot in self?.updateStatus(snapshot) }.store(in: &subscriptions)
        preferences.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.applyAppearance(); self?.updateStatus(self?.monitor.snapshot) }
        }.store(in: &subscriptions)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.monitor.resetAfterWake(); self?.cleaner.resetAfterWake(); self?.grazers.refresh()
        }
        applyAppearance()
    }
    private func updateStatus(_ snapshot: MemorySnapshot?) {
        let cleaning = cleaner?.busy == true
        if cleaning {
            let working = NSImage(systemSymbolName: "arrow.2.circlepath", accessibilityDescription: "Cleaning memory")
            working?.isTemplate = true
            statusItem?.button?.image = working
        } else {
            statusItem?.button?.image = Branding.menuBarIcon()
        }
        statusItem?.button?.title = preferences.showAvailable ? " \(snapshot.map { MemoryFormat.bytes($0.available) } ?? "—")" : ""
        statusItem?.button?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let memory = snapshot.map { "\(MemoryFormat.bytes($0.available)) available · \(monitor.pressureKnown ? $0.pressure.title : "Unknown") pressure" } ?? "memory status unavailable"
        statusItem?.button?.toolTip = cleaning ? "RAMShear · Cleaning memory… · \(memory)" : "RAMShear · \(memory)"
        statusItem?.button?.setAccessibilityLabel(cleaning ? "RAMShear is cleaning memory" : snapshot.map { "RAMShear, \(MemoryFormat.bytes($0.available)) available memory" } ?? "RAMShear memory monitor")
    }
    private func applyAppearance() {
        let appearance: NSAppearance?
        switch preferences.appearance {
        case "light": appearance = NSAppearance(named: .aqua)
        case "dark": appearance = NSAppearance(named: .darkAqua)
        default: appearance = nil
        }
        NSApp.appearance = appearance
        popover.appearance = appearance
        popover.contentViewController?.view.appearance = appearance
        popover.contentViewController?.view.window?.appearance = appearance
        settingsWindow?.appearance = appearance
        settingsWindow?.contentView?.appearance = appearance
    }
    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            monitor.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    private func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 526, height: 576),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "RAMShear Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: AppearanceContainer(preferences: preferences,
                content: SettingsView(preferences: preferences, cleaner: cleaner)))
            window.center(); settingsWindow = window
        }
        applyAppearance()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
    func popoverDidShow(_ notification: Notification) { grazers.setVisible(true) }
    func popoverDidClose(_ notification: Notification) { grazers.setVisible(false) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        grazers.setVisible(false)
        monitor.stop()
        if let observer = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
