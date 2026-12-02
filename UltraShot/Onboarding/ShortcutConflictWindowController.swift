import AppKit
import Observation
import SwiftUI

/// Tells the user that macOS's own screenshot shortcuts still own UltraShot's keys (so ⇧⌘4
/// opens the macOS screenshot tool instead of UltraShot) and how to turn them off. There is
/// no public API to turn them off for the user.
///
/// Shown at launch while a conflict exists, unless the user chose "Don't remind me at
/// launch". The window re-checks every second and confirms once the conflict is gone.
@MainActor
final class ShortcutConflictWindowController: NSObject, NSWindowDelegate {
    static let windowIdentifier = "ultrashot.shortcut-conflicts"
    /// `UserDefaults` key: the user asked not to be reminded at launch.
    static let dismissedKey = "ShortcutConflictNoticeDismissed"

    /// Whether the launch reminder is due: a conflict exists and the user did not opt out.
    static var shouldRemindAtLaunch: Bool {
        if DebugAutomation.fakeShortcutConflicts { return true }
        guard !DebugAutomation.isActive, !UserDefaults.standard.bool(forKey: dismissedKey) else { return false }
        return !SystemScreenshotShortcuts.conflicts().isEmpty
    }

    private let monitor = ShortcutConflictMonitor()
    private var window: NSWindow?

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        monitor.start()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        Log.app.info("shortcut conflict window shown (\(self.monitor.conflicts.count) conflict(s))")
    }

    private func makeWindow() -> NSWindow {
        let view = ShortcutConflictView(monitor: monitor) { [weak self] in
            self?.window?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.identifier = NSUserInterfaceItemIdentifier(Self.windowIdentifier)
        window.title = "Shortcut Conflict"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        monitor.stop()
    }
}

/// Re-reads the conflicts every second while the window is open (the user fixes them in
/// System Settings, which posts no notification).
@MainActor
@Observable
final class ShortcutConflictMonitor {
    private(set) var conflicts = SystemScreenshotShortcuts.conflicts()
    /// There was a conflict when the window opened (so none now means "fixed").
    private(set) var hadConflicts = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    func start() {
        conflicts = SystemScreenshotShortcuts.conflicts()
        hadConflicts = hadConflicts || !conflicts.isEmpty
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let current = SystemScreenshotShortcuts.conflicts()
                if current != conflicts {
                    conflicts = current
                    Log.app.info("shortcut conflicts now \(current.count)")
                }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }
}

struct ShortcutConflictView: View {
    let monitor: ShortcutConflictMonitor
    let close: () -> Void

    @AppStorage(ShortcutConflictWindowController.dismissedKey) private var dontRemind = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: isFixed ? "checkmark.circle" : "keyboard")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(isFixed ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            if isFixed { fixedContent } else { conflictContent }
        }
        .padding(.horizontal, 36)
        .padding(.top, 36)
        .padding(.bottom, 28)
        .frame(width: 460)
    }

    private var isFixed: Bool { monitor.conflicts.isEmpty }

    @ViewBuilder private var conflictContent: some View {
        VStack(spacing: 6) {
            Text("macOS is using your shortcuts")
                .font(.title2.bold())
            Text("The built-in macOS screenshot shortcuts are on, and macOS handles them before UltraShot. These keys open the macOS screenshot tool instead:")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(monitor.conflicts, id: \.self) { conflict in
                HStack(spacing: 10) {
                    Text(conflict.keys)
                        .font(.body.monospaced().weight(.semibold))
                        .frame(minWidth: 58, alignment: .leading)
                    Text(conflict.action)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        Text("Turn them off in System Settings › Keyboard › Keyboard Shortcuts › Screenshots. This window updates on its own.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        Toggle("Don't remind me at launch", isOn: $dontRemind)
            .toggleStyle(.checkbox)
            .font(.callout)
        HStack(spacing: 10) {
            Button("Later", action: close)
                .keyboardShortcut(.cancelAction)
            Button("Open Keyboard Shortcuts…") { SystemScreenshotShortcuts.openSystemSettings() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var fixedContent: some View {
        VStack(spacing: 6) {
            Text(monitor.hadConflicts ? "All set" : "No conflicts")
                .font(.title2.bold())
            Text("UltraShot now gets its shortcuts. You can change them any time in Settings › Shortcuts.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button("Done", action: close)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.glassProminent)
            .padding(.top, 4)
    }
}
