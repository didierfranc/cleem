import SwiftUI

@main
struct CleemApp: App {
    @StateObject private var ble = BLEManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
        WindowGroup("Cleem", id: "home") {
            HomeView()
                .environmentObject(ble)
                .frame(minWidth: 360, minHeight: 420)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 816, height: 462)
        // Default size on every launch: macOS does not restore a previous size.
        .restorationBehavior(.disabled)
        .onChange(of: scenePhase, initial: true) { _, phase in phaseChanged(phase) }
        .commands {
            CommandGroup(after: .windowArrangement) {
                OpenExpertButton().environmentObject(ble)
            }
        }

        Window("Expert Mode", id: "expert") {
            ExpertView()
                .environmentObject(ble)
                .frame(minWidth: 900, minHeight: 600)
        }
        #else
        WindowGroup {
            HomeView()
                .environmentObject(ble)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in phaseChanged(phase) }
        #endif
    }

    /// Foreground: activity (reconnect if needed); background: the inactivity timer runs.
    private func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            ActivityMonitor.install(ble)
            ble.noteActivity()
        case .background:
            ble.noteBackground()
        default:
            break
        }
    }
}

#if os(macOS)
struct OpenExpertButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Expert Mode") { openWindow(id: "expert") }
            .keyboardShortcut("e", modifiers: [.command, .shift])
    }
}
#endif

/// Shared macOS / iOS clipboard.
enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
