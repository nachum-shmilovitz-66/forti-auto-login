// Shows an alert without stopping the rest of the app. NSAlert.runModal() waits for the
// answer, and until then the menu does not answer and the other VPN's work stands still.
// So no code in this app calls it (tests/run-tests.sh checks that).

import AppKit

final class Popup: NSObject {
    private static var open: [Popup] = []

    private let alert: NSAlert
    private let answered: (NSApplication.ModalResponse) -> Bool

    private init(_ alert: NSAlert, _ answered: @escaping (NSApplication.ModalResponse) -> Bool) {
        self.alert = alert
        self.answered = answered
    }

    // `answered` gets the button and returns false to keep the alert open.
    // `place` moves the window after it was centered.
    static func show(_ a: NSAlert, answered: @escaping (NSApplication.ModalResponse) -> Bool = { _ in true }) {
        show(a, floating: false, place: { _ in }, answered: answered)
    }

    static func show(_ a: NSAlert, floating: Bool, place: (NSWindow) -> Void,
                     answered: @escaping (NSApplication.ModalResponse) -> Bool) {
        // the same question twice is one question
        if let same = open.first(where: { $0.alert.messageText == a.messageText }) {
            NSApp.activate(ignoringOtherApps: true)
            same.alert.window.makeKeyAndOrderFront(nil)
            return
        }
        if a.buttons.isEmpty { a.addButton(withTitle: "OK") }
        a.layout()
        let p = Popup(a, answered)
        for (n, b) in a.buttons.enumerated() {
            b.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + n
            b.target = p
            b.action = #selector(picked(_:))
        }
        open.append(p)
        let w = a.window
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.level = floating ? .floating : .normal
        w.center()
        place(w)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        if let first = w.initialFirstResponder { w.makeFirstResponder(first) }
    }

    // brings every open alert to the front again
    static func showOpen() {
        NSApp.activate(ignoringOtherApps: true)
        open.forEach { $0.alert.window.makeKeyAndOrderFront(nil) }
    }

    @objc private func picked(_ b: NSButton) {
        guard Popup.open.contains(where: { $0 === self }) else { return }   // one answer per alert
        guard answered(NSApplication.ModalResponse(rawValue: b.tag)) else { return }
        alert.window.orderOut(nil)
        Popup.open.removeAll { $0 === self }
    }
}
