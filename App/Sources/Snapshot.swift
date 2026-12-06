import AppKit
import SwiftUI
import WebKit

/// Debug aid: `-snapshot <path>` saves the main window as PNG (mail first, then the calendar to `<path>-cal.png`),
/// so a build can be checked without bringing the window to the front.
@MainActor
enum Snapshot {
    static func scheduleIfAsked(_ model: AppModel) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-snapshot"), i + 1 < args.count else { return }
        let path = args[i + 1]
        if args.contains("-onboarding") {
            // Each onboarding step, drawn in its own window: a sheet is not drawn while the app runs in the background.
            Task {
                try? await Task.sleep(for: .seconds(1))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = NSHostingView(rootView: OnboardingView().environment(model))
                model.addingAccount = args.contains("-adding")
                for step in OnboardingStep.allCases {
                    model.onboardingStep = step
                    try? await Task.sleep(for: .seconds(1.2))
                    guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(path)-\(step).png"))
                }
            }
            return
        }
        if args.contains("-series") {
            // Mail view at several moments, to watch something change (the incoming queue).
            Task {
                for (n, wait) in [0.8, 2.2, 4.5, 8.5].enumerated() {
                    try? await Task.sleep(for: .seconds(n == 0 ? wait : wait - [0.8, 2.2, 4.5, 8.5][n - 1]))
                    await save(to: "\(path)-\(n + 1).png")
                }
            }
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            // `-picked`: three conversations picked, to see the list and the pane for several.
            if args.contains("-picked") { model.picked = Set(model.rows.prefix(3).map(\.id)); try? await Task.sleep(for: .seconds(0.5)) }
            // `-brief` lets the Dnes page ask Claude, which costs a few cents; without it the page draws what is stored.
            if model.view == .today {
                for _ in 0..<60 where model.isBriefing { try? await Task.sleep(for: .seconds(1)) }
                try? await Task.sleep(for: .seconds(0.5))
                await save(to: path + "-today.png")
                model.view = .mail
                try? await Task.sleep(for: .seconds(1.5))
            }
            await save(to: path + ".png")
            // The same list as a table, with the conversation closed; the setting is put back afterwards.
            let closed = model.detailClosed
            model.detailClosed = true
            try? await Task.sleep(for: .seconds(1))
            await save(to: path + "-table.png")
            model.detailClosed = closed
            model.view = .calendar
            try? await Task.sleep(for: .seconds(1.5))
            await save(to: path + "-cal.png")
            model.view = .mail
        }
    }

    /// `-snapshotSettings <path>` opens Settings and saves every tab, title bar and toolbar included.
    static func scheduleSettingsIfAsked(_ open: OpenSettingsAction) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-snapshotSettings"), i + 1 < args.count else { return }
        let path = args[i + 1]
        Task {
            try? await Task.sleep(for: .seconds(1))
            open()
            for tab in ["general", "accounts", "signatures", "claude", "usage", "shortcuts", "rules", "advanced"] {
                UserDefaults.standard.set(tab, forKey: "settingsTab")
                try? await Task.sleep(for: .seconds(0.9))
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }),
                      let frame = window.contentView?.superview,
                      let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(path)-\(tab).png"))
            }
            UserDefaults.standard.set("general", forKey: "settingsTab")
        }
    }

    private static func save(to path: String) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }), let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        // WebKit draws in another process, so `cacheDisplay` leaves HTML messages blank; their own pictures go over the gaps.
        for web in MailWebView.live.allObjects where web.window === window {
            // `visibleRect` reaches past the view's own bounds here, so the part on screen is where the two meet.
            let shown = web.visibleRect.intersection(web.bounds)
            guard !shown.isEmpty else { continue }
            let part = WKSnapshotConfiguration()
            part.rect = shown
            guard let image = try? await web.takeSnapshot(configuration: part), let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            let frame = web.convert(shown, to: view)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(x: frame.minX, y: view.isFlipped ? view.bounds.height - frame.maxY : frame.minY, width: frame.width, height: frame.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
