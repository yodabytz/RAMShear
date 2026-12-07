import SwiftUI
import MemoryCore

struct MemoryGrazersView: View {
    @ObservedObject var monitor: MemoryGrazersMonitor
    var cleaning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Memory Grazers").font(.system(size: 12, weight: .semibold))
                Spacer()
                if monitor.refreshing { ProgressView().controlSize(.mini) }
            }
            if monitor.rows.isEmpty {
                Text(monitor.hasSample ? "App memory readings aren’t available right now." : "Checking app memory…")
                    .font(.system(size: 11)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(monitor.rows) { row in
                    HStack(spacing: 8) {
                        if let icon = row.icon {
                            Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                        } else {
                            Image(systemName: "app").font(.system(size: 18)).foregroundColor(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        Text(row.grazer.name + (cleaning && row.grazer.applicationPID == getpid() ? " · cleaning" : "")).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(MemoryFormat.bytes(row.grazer.footprint)).monospacedDigit()
                    }.font(.system(size: 12))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(row.grazer.name), approximately \(MemoryFormat.bytes(row.grazer.footprint)), \(row.grazer.processCount) processes")
                        .help("\(row.grazer.name) · \(row.grazer.processCount) readable processes. Grouped memory footprint is an estimate; shared services may appear separately.")
                }
                Text("Top 3 · apps and readable helpers").font(.system(size: 9)).foregroundColor(.secondary)
            }
        }.padding(12).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct PopoverContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Keep the cleaning controls visible on smaller screens as details expand.
struct PopoverDetails<Content: View>: View {
    let content: Content
    @State private var measuredHeight: CGFloat = 0
    private var maximumHeight: CGFloat { max(200, min(430, (NSScreen.main?.visibleFrame.height ?? 900) - 300)) }
    var body: some View {
        ScrollView(.vertical) {
            content.frame(maxWidth: .infinity)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: PopoverContentHeight.self, value: proxy.size.height)
                })
        }.frame(height: min(measuredHeight > 0 ? measuredHeight : maximumHeight, maximumHeight))
            .onPreferenceChange(PopoverContentHeight.self) { value in
                if abs(measuredHeight - value) > 0.5 { measuredHeight = value }
            }
    }
}
