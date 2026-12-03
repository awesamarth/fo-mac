import AppKit
import SwiftUI

/// Fo web's "Hold to talk" key: hold it in any chat to dictate, let go to stop. Default on a Mac is Right Option.
/// Web keeps this binding in its own storage (the native API only has the language), so the Mac keeps it locally.
struct HoldKey: Codable, Equatable {
    var keyCode: UInt16
    /// Modifiers for a key combination (⌘⌥⌃⇧ raw flags); 0 for a lone modifier key.
    var modifiers: UInt
    var label: String

    static let rightOption = HoldKey(keyCode: 61, modifiers: 0, label: "Right ⌥ Option")
    private static let storageKey = "dictation.holdKey"
    private static let offKey = "dictation.holdKeyOff"

    /// The active binding, or nil when turned off.
    static var current: HoldKey? {
        get {
            if UserDefaults.standard.bool(forKey: offKey) { return nil }
            return UserDefaults.standard.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(HoldKey.self, from: $0) }
                ?? .rightOption
        }
        set {
            UserDefaults.standard.set(newValue == nil, forKey: offKey)
            if let newValue { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: storageKey) }
        }
    }

    /// Lone modifier keys and the device-specific flag bit that says which side is down.
    static let modifierKeys: [UInt16: (name: String, flag: NSEvent.ModifierFlags, device: UInt)] = [
        54: ("Right ⌘ Command", .command, 0x10), 55: ("Left ⌘ Command", .command, 0x08),
        56: ("Left ⇧ Shift", .shift, 0x02), 60: ("Right ⇧ Shift", .shift, 0x04),
        58: ("Left ⌥ Option", .option, 0x20), 61: ("Right ⌥ Option", .option, 0x40),
        59: ("Left ⌃ Control", .control, 0x01), 62: ("Right ⌃ Control", .control, 0x2000),
        63: ("fn", .function, 0),
    ]

    static func isDown(_ keyCode: UInt16, in event: NSEvent) -> Bool {
        guard let key = modifierKeys[keyCode] else { return false }
        return key.device == 0 ? event.modifierFlags.contains(key.flag) : event.modifierFlags.rawValue & key.device != 0
    }

    static let comboMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
    }

    static func keyName(_ event: NSEvent) -> String {
        let named: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 122: "F1", 120: "F2", 99: "F3",
                                       118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
                                       103: "F11", 111: "F12", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        return named[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

/// Watches key events inside the app (never system-wide) and runs dictation while the hold key is down.
@MainActor
final class HoldToTalk {
    static let shared = HoldToTalk()

    /// Set while Settings is recording a new key.
    var suspended = false
    /// Starts dictation; returns false when it can't start here (no composer, a call is on, …).
    var begin: (() -> Bool)?
    var end: (() -> Void)?

    private var monitor: Any?
    private var arming: Task<Void, Never>?
    private var holding = false

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { HoldToTalk.shared.handle(event) } ? event : nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        // Only the main window; Quick Compose and sheets have their own text handling.
        guard !suspended, let key = HoldKey.current, let window = event.window,
              !(window is NSPanel), window.sheetParent == nil else { return true }

        if HoldKey.modifierKeys[key.keyCode] != nil {
            switch event.type {
            case .flagsChanged where event.keyCode == key.keyCode:
                if HoldKey.isDown(key.keyCode, in: event) {
                    let own = HoldKey.modifierKeys[key.keyCode]!.flag
                    let others = event.modifierFlags.intersection(HoldKey.comboMask.union(.function)).subtracting(own)
                    guard others.isEmpty else { return true }
                    // A short delay so ⌥-typing (e.g. ⌥E for accents) doesn't start dictation.
                    arming = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled else { return }
                        self.holding = self.begin?() ?? false
                    }
                } else {
                    release()
                }
            case .keyDown:
                arming?.cancel()
                arming = nil
            default: break
            }
            return true
        }

        let modifiers = event.modifierFlags.intersection(HoldKey.comboMask).rawValue
        if event.type == .keyDown, event.keyCode == key.keyCode, modifiers == key.modifiers {
            if !event.isARepeat, !holding { holding = begin?() ?? false }
            return !holding
        }
        if event.type == .keyUp, event.keyCode == key.keyCode, holding {
            release()
            return false
        }
        return true
    }

    private func release() {
        arming?.cancel()
        arming = nil
        if holding {
            holding = false
            end?()
        }
    }
}

/// Fo web's "Change" dialog for the hold-to-talk key: press the key (or combination), let go, then Save.
struct HoldKeyRecorder: View {
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var captured: HoldKey?
    @State private var pressing = ""
    @State private var monitor: Any?
    @State private var pendingModifier: UInt16?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hold to talk").font(.inter(17, .semibold))
            Text("Press the key you want to hold for dictation, then let go.")
                .font(.inter(13)).foregroundStyle(FoColors.muted)
            Text(!pressing.isEmpty ? pressing : captured?.label ?? "Press keys…")
                .font(.inter(15, .medium))
                .foregroundStyle(captured == nil && pressing.isEmpty ? FoColors.muted : FoColors.text)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(FoColors.field.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(FoColors.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            Text(!pressing.isEmpty ? "Let go to set it." : captured != nil ? "Save to use it." : " ")
                .font(.inter(13)).foregroundStyle(FoColors.muted)
            HStack {
                Button("Turn Off") { HoldKey.current = nil; close() }
                Button("Reset") { captured = .rightOption }
                Spacer()
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Save") { HoldKey.current = captured; close() }
                    .keyboardShortcut(.defaultAction).disabled(captured == nil)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear(perform: startCapture)
        .onDisappear(perform: stopCapture)
    }

    private func close() { stopCapture(); onDone(); dismiss() }

    private func startCapture() {
        HoldToTalk.shared.suspended = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { capture(event) } ? event : nil
        }
    }

    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        HoldToTalk.shared.suspended = false
    }

    private func capture(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            guard let key = HoldKey.modifierKeys[event.keyCode] else { return true }
            if HoldKey.isDown(event.keyCode, in: event) {
                pendingModifier = event.keyCode
                pressing = HoldKey.symbols(event.modifierFlags.intersection(HoldKey.comboMask)) + " …"
            } else if pendingModifier == event.keyCode {
                // Released on its own: a lone modifier key.
                captured = HoldKey(keyCode: event.keyCode, modifiers: 0, label: key.name)
                pendingModifier = nil
                pressing = ""
            }
            return false
        case .keyDown:
            // Return and Escape keep working as the dialog's Save and Cancel.
            if event.keyCode == 53 || (event.keyCode == 36 && captured != nil && pendingModifier == nil) { return true }
            let flags = event.modifierFlags.intersection(HoldKey.comboMask)
            pendingModifier = nil
            let label = HoldKey.symbols(flags) + HoldKey.keyName(event)
            captured = HoldKey(keyCode: event.keyCode, modifiers: flags.rawValue, label: label)
            pressing = label
            return false
        case .keyUp:
            pressing = ""
            return false
        default:
            return true
        }
    }
}
