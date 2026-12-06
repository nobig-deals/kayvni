import SwiftUI

@main
struct KayvniApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var updater = Updater()
    @AppStorage("menuMail") private var menuMail = true
    @AppStorage("menuCalendar") private var menuCalendar = true

    init() {
        // The design is light only for now; this keeps popovers, the menu bar windows and Settings light as well.
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
    }

    var body: some Scene {
        Window("Kayvni", id: "main") {
            RootView().environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1420, height: 780)
        // A mail app opens its window at launch even when it was closed last time.
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(after: .appInfo) {
                if updater.isAvailable {
                    Button("Zkontrolovat aktualizace…") { updater.check() }.disabled(!updater.canCheck)
                }
            }
            CommandMenu("Ukázka") {
                Button("Poslat si ukázkovou poštu") { model.simulateIncoming() }
                    .keyboardShortcut("i", modifiers: [.command, .shift]).disabled(!model.isDemo)
                Button("Obnovit ukázková data") { model.loadDemo() }
            }
        }

        MenuBarExtra(isInserted: $menuMail) {
            MenuBarView().environment(model)
        } label: {
            Label(model.waiting > 0 ? "\(model.waiting)" : "", systemImage: "tray.full")
        }
        .menuBarExtraStyle(.window)

        MenuBarExtra(isInserted: $menuCalendar) {
            MenuBarCalendarView().environment(model)
        } label: {
            Label(model.calendar.restOfToday.first.map { CalendarModel.clock(model.calendar.minutes($0.start)) } ?? "", systemImage: "calendar")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model).environment(updater)
        }
    }
}

/// Quitting waits for the message that is still counting down to its sending, so it leaves now and not never.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Starts whatever must finish before the app quits and returns it, or nil when nothing is waiting.
    @MainActor static var beforeQuit: (() -> Task<Void, Never>?)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let work = Self.beforeQuit?() else { return .terminateNow }
        Task {
            await work.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
