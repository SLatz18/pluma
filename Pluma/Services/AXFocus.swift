import AppKit
import ApplicationServices

// The one way to ask "what field is the user typing in right now", shared by
// the selection-rewrite and dictation controllers (previously two identical
// private copies).
enum AXFocus {
    static func focusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                systemWide, kAXFocusedUIElementAttribute as CFString, &focusedValue
            ) == .success,
            let focusedValue,
            CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
        else { return nil }
        return (focusedValue as! AXUIElement)
    }

    // Retry missing focus and transient web containers only while the
    // initiating app stays in front. Never return a previous field.
    @MainActor
    static func settledElement(
        frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        read: () -> AXUIElement? = focusedElement,
        pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(50)) }
    ) async -> AXUIElement? {
        guard let pid = frontmost() else { return nil }
        for attempt in 0...4 {
            guard !Task.isCancelled, frontmost() == pid else { return nil }
            if let element = read() {
                guard !isSecureTextField(element) else { return nil }
                var role: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                if !["AXGroup", "AXWebArea"].contains(role as? String ?? "") { return element }
            }
            if attempt < 4 { await pause() }
        }
        return nil
    }

    static func stillFocused(_ element: AXUIElement) -> Bool {
        guard let focused = focusedElement(), CFEqual(element, focused) else { return false }
        return !isSecureTextField(focused)
    }

    static func selectedText(of element: AXUIElement) -> String? {
        var selectedValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextAttribute as CFString, &selectedValue
            ) == .success
        else { return nil }
        return selectedValue as? String
    }

    static func isSecureTextField(_ element: AXUIElement) -> Bool {
        var subroleValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSubroleAttribute as CFString, &subroleValue
            ) == .success,
            let subrole = subroleValue as? String
        else { return false }
        return subrole == "AXSecureTextField"
    }
}
