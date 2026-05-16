#if canImport(AppKit)
import AppKit
import Foundation

public enum AutoPasteResult: Sendable {
    case posted
    case notPermitted
    case eventCreationFailed
}

public enum AutoPaster {
    /// Synthesizes a ⌘V keystroke into the active app. Requires Accessibility permission.
    /// Steps mirror §4.5 of the design: clipboard write happens elsewhere; this only sends the keystroke.
    @MainActor
    public static func sendCommandV() -> AutoPasteResult {
        guard AccessibilityPermission.isGranted else { return .notPermitted }
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 0x09
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        else { return .eventCreationFailed }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return .posted
    }
}
#endif
