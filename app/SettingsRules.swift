// What Settings accepts and when a change takes effect. No windows here, so that
// tests/run-tests.sh can check it.
import Foundation

struct SettingsValues: Equatable {
    var email = "", prefix = ""
    var forti = true, checkPoint = true
    var fortiReconnect = false, checkPointLogin = true, checkPointReconnect = true, office = false
    var openAtLogin = true, updates = true
}

enum SettingsChange: Equatable {
    case email(String), prefix(String)
    case forti(Bool), checkPoint(Bool)
    case fortiReconnect(Bool), checkPointLogin(Bool), checkPointReconnect(Bool), office(Bool)
    case openAtLogin(Bool), updates(Bool)
}

enum SettingsRules {
    // what leaving a text field does
    enum Entry: Equatable { case unchanged, save(String), wrong(String) }

    static func isEmail(_ s: String) -> Bool {
        let re = "^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$"
        return s.range(of: re, options: .regularExpression) != nil
    }

    static func email(_ text: String, saved: String, mayBeEmpty: Bool) -> Entry {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == saved { return .unchanged }
        return isEmail(t) || (t.isEmpty && mayBeEmpty) ? .save(t)
            : .wrong("Enter a valid email address, e.g. first.last@example.com")
    }

    static func prefix(_ text: String, saved: String) -> Entry {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == saved { return .unchanged }
        return t.range(of: "^[0-9.]*$", options: .regularExpression) != nil ? .save(t)
            : .wrong("Only digits and dots, e.g. 10.0.")
    }

    // the tab Settings opens on: FortiClient while its email address is missing,
    // otherwise the one used last
    static func firstTab(_ tabs: [String], last: String?, needsEmail: Bool) -> String {
        if needsEmail, tabs.contains("FortiClient") { return "FortiClient" }
        return last.flatMap { tabs.contains($0) ? $0 : nil } ?? "General"
    }
}

// The script reads its settings when it starts. A changed one restarts it, but never
// in the middle of a login: then it waits until that login is over.
struct ScriptRestart {
    private(set) var due = false
    mutating func settingChanged() { due = true }
    mutating func started() { due = false }
    func now(loginRunning: Bool) -> Bool { due && !loginRunning }
}
