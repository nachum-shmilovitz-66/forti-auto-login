// Works the real Settings window without showing it: every change is reported at once,
// and nothing that is not valid ever is. Run by tests/run-tests.sh.
import AppKit

@main
enum SettingsTest {
    static var values = SettingsValues(), changes: [SettingsChange] = [], mayBeEmpty = false, logs = 0

    static func check(_ name: String, _ good: Bool) { print((good ? "ok|" : "bad|") + name) }

    static func window(checkPoint: Bool = true) -> SettingsWindow {
        changes = []
        let s = SettingsWindow(SettingsHost(values: { values }, emailMayBeEmpty: { mayBeEmpty }, change: { c in
            changes.append(c)
            switch c {
            case .email(let t): values.email = t
            case .prefix(let t): values.prefix = t
            case .forti(let on): values.forti = on
            case .checkPoint(let on): values.checkPoint = on
            case .updates(let on): values.updates = on
            case .openAtLogin: break   // as when macOS refuses it
            default: break
            }
        }, password: {}, openLog: { logs += 1 }, hasCheckPoint: checkPoint))
        s.read(fields: true)
        return s
    }

    static func leave(_ s: SettingsWindow, _ f: NSTextField, _ text: String) {
        f.stringValue = text
        s.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: f))
    }

    static func main() {
        _ = NSApplication.shared
        var s = window()
        check("three tabs", s.tabs.names == ["General", "FortiClient", "Check Point"])
        check("no Check Point tab without Check Point", window(checkPoint: false).tabs.names == ["General", "FortiClient"])

        s = window()
        leave(s, s.email, "")
        check("an untouched empty address says nothing", changes.isEmpty && s.emailError.stringValue.isEmpty)
        leave(s, s.email, "first.last@")
        check("an address that is not valid is not saved", changes.isEmpty && !s.emailError.stringValue.isEmpty)
        leave(s, s.email, " first.last@example.com ")
        check("a valid address is saved when the field is left", changes == [.email("first.last@example.com")] && s.emailError.stringValue.isEmpty)
        leave(s, s.email, "first.last@example.com")
        check("the same address is not saved again", changes.count == 1)
        leave(s, s.email, "")
        check("a needed address can't be emptied", changes.count == 1 && values.email == "first.last@example.com")
        leave(s, s.prefix, "10.0;rm")
        check("a prefix that is not valid is not saved", changes.count == 1 && !s.prefixError.stringValue.isEmpty)
        s.read(fields: true)
        check("opening Settings again shows the saved values", s.prefix.stringValue.isEmpty && s.email.stringValue == values.email && s.prefixError.stringValue.isEmpty)
        leave(s, s.prefix, "10.0.")
        check("a valid prefix is saved", changes.last == .prefix("10.0."))

        s = window()
        s.updates.performClick(nil)
        check("a checkbox takes effect at once", changes == [.updates(false)])
        s.openAtLogin.performClick(nil)
        check("a change macOS refused is shown as it is", s.openAtLogin.state == .on)
        s.log.performClick(nil)
        check("Open Log changes no setting", logs == 1 && changes.count == 2)

        s = window()
        s.forti.performClick(nil)
        check("FortiClient off: its settings are off too", changes == [.forti(false)] && !s.email.isEnabled && s.checkPointLogin.isEnabled)
        s.checkPoint.performClick(nil)
        check("the last VPN app can't be turned off", changes.count == 1 && s.checkPoint.state == .on && !s.choiceError.stringValue.isEmpty)
        s.log.performClick(nil)
        s.forti.performClick(nil)
        check("FortiClient on again", changes.last == .forti(true) && s.email.isEnabled && s.choiceError.stringValue.isEmpty)

        var tops: Set<CGFloat> = [], heights: Set<CGFloat> = []
        for t in s.tabs.names { s.tabs.select(t); tops.insert(s.window.frame.maxY); heights.insert(s.window.frame.height) }
        check("the window takes each tab's height, its top stays", tops.count == 1 && heights.count > 1)
    }
}
