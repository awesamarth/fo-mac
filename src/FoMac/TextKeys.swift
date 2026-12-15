import AppKit

/// Typing fixes for every text box in the app, matching Fo web:
/// - ⌘A selects all of the text box you're typing in.
/// - ' and - stay as typed (no smart quotes or dashes), so code, links and commands reach Fo unchanged.
/// - / anywhere outside a text box puts the cursor in the message box.
@MainActor
enum TextKeys {
    private static var monitor: Any?
    /// Focuses the message box; returns false when there's none on screen.
    static var focusComposer: (() -> Bool)?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    /// Returns true when the key was handled here.
    private static func handle(_ event: NSEvent) -> Bool {
        let window = event.window ?? NSApp.keyWindow
        let editing = (window?.firstResponder as? NSTextView)?.isEditable == true
        if !editing, event.charactersIgnoringModifiers == "/",
           event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           let window, !(window is NSPanel), window.attachedSheet == nil {
            return focusComposer?() ?? false
        }
        guard let text = window?.firstResponder as? NSTextView else { return false }
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            text.selectAll(nil)
            return true
        }
        return false
    }
}
