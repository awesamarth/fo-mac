import AppKit

/// Typing fixes for every text box in the app, matching Fo web:
/// - ⌘A selects all of the text box you're typing in.
/// - ' and - stay as typed (no smart quotes or dashes), so code, links and commands reach Fo unchanged.
@MainActor
enum TextKeys {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    /// Returns true when the key was handled here.
    private static func handle(_ event: NSEvent) -> Bool {
        guard let text = (event.window ?? NSApp.keyWindow)?.firstResponder as? NSTextView else { return false }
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
