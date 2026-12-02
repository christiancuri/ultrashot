import AppKit
import Carbon
import KeyboardShortcuts

/// Detects whether macOS's own screenshot shortcuts are enabled. No public API turns them
/// off, so the user disables them once in System Settings › Keyboard › Keyboard Shortcuts ›
/// Screenshots; Settings › Shortcuts shows a notice while any of them is still on.
enum SystemScreenshotShortcuts {
    /// A system screenshot shortcut (symbolic hot key ids 28, 29, 30, 31 and 184).
    struct Shortcut: Hashable, Sendable {
        let symbolicID: Int
        let keyCode: Int
        /// Carbon modifier mask (`cmdKey`, `shiftKey`, `controlKey`).
        let carbonModifiers: Int
        let title: String
    }

    static let screenshotShortcuts: [Shortcut] = [
        Shortcut(symbolicID: 28, keyCode: kVK_ANSI_3, carbonModifiers: cmdKey | shiftKey, title: "Save picture of screen as a file (⇧⌘3)"),
        Shortcut(
            symbolicID: 29, keyCode: kVK_ANSI_3, carbonModifiers: cmdKey | shiftKey | controlKey,
            title: "Copy picture of screen to the clipboard (⌃⇧⌘3)"
        ),
        Shortcut(symbolicID: 30, keyCode: kVK_ANSI_4, carbonModifiers: cmdKey | shiftKey, title: "Save picture of selected area as a file (⇧⌘4)"),
        Shortcut(
            symbolicID: 31, keyCode: kVK_ANSI_4, carbonModifiers: cmdKey | shiftKey | controlKey,
            title: "Copy picture of selected area to the clipboard (⌃⇧⌘4)"
        ),
        Shortcut(symbolicID: 184, keyCode: kVK_ANSI_5, carbonModifiers: cmdKey | shiftKey, title: "Screenshot and recording options (⇧⌘5)"),
    ]

    /// System Settings › Keyboard › Keyboard Shortcuts.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")

    /// The system screenshot shortcuts that are currently enabled (empty = no conflict).
    ///
    /// `CopySymbolicHotKeys` lists every system hot key with its key code, modifiers and
    /// enabled flag, but not its symbolic id, so entries are matched by key combination.
    static func enabled() -> [Shortcut] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else {
            return []
        }
        let modifierMask = cmdKey | shiftKey | controlKey | optionKey
        var enabledCombos: Set<[Int]> = []
        for entry in entries {
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int
            else { continue }
            enabledCombos.insert([code, modifiers & modifierMask])
        }
        return screenshotShortcuts.filter { enabledCombos.contains([$0.keyCode, $0.carbonModifiers]) }
    }

    /// A system screenshot shortcut that is on and bound to the same keys as one of
    /// UltraShot's shortcuts: macOS handles those keys first, so UltraShot never sees them.
    struct Conflict: Hashable, Sendable {
        let system: Shortcut
        /// The UltraShot action that loses the keys, e.g. "Capture Area".
        let action: String
        /// The keys, e.g. "⇧⌘4".
        let keys: String
    }

    /// UltraShot shortcuts currently taken over by an enabled system screenshot shortcut.
    @MainActor
    static func conflicts() -> [Conflict] {
        #if DEBUG
        if DebugAutomation.fakeShortcutConflicts { return debugConflicts }
        #endif
        let enabled = enabled()
        guard !enabled.isEmpty else { return [] }
        let modifierMask = cmdKey | shiftKey | controlKey | optionKey
        return Shortcuts.all.compactMap { item in
            guard let shortcut = KeyboardShortcuts.getShortcut(for: item.name),
                  let system = enabled.first(where: {
                      $0.keyCode == shortcut.carbonKeyCode && $0.carbonModifiers == shortcut.carbonModifiers & modifierMask
                  })
            else { return nil }
            return Conflict(system: system, action: item.title, keys: shortcut.description)
        }
    }

    #if DEBUG
    private static let debugConflicts = [
        Conflict(system: screenshotShortcuts[2], action: "Capture Area", keys: "⇧⌘4"),
        Conflict(system: screenshotShortcuts[0], action: "Capture Fullscreen", keys: "⇧⌘3"),
    ]
    #endif

    @MainActor
    static func openSystemSettings() {
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }
}
