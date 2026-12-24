// How FortiClient's last login ended, from FortiClient's own log. macOS only tells
// "disconnected", which is also the state while the token dialog waits.
// tests/run-tests.sh compiles this file on its own.

import Foundation

enum FortiLog {
    enum End: Equatable { case cancelled, failed(String) }

    // nil = no login has started since `since`, or it is still under way (or connected)
    static func end(_ text: String, since: Date) -> End? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd HH:mm:ss"   // 20261224 18:18:06.053 TZ=+0200 …
        let from = since.timeIntervalSince1970.rounded(.down)
        var started = false, end: End?, why = End.failed("")
        for line in text.split(separator: "\n") {
            guard let t = f.date(from: String(line.prefix(17))), t.timeIntervalSince1970 >= from else { continue }
            if line.hasSuffix(" VPN connecting") {
                started = true
                end = nil
                why = .failed("")
            } else if line.contains("Notification: Login canceled") || line.contains("VPN stopped by user") {
                why = .cancelled
            } else if let r = line.range(of: "VPN disconnected because of error: ") {
                why = .failed(String(line[r.upperBound...]))
            } else if started, line.hasSuffix(" On VPN disconnected") {
                end = why
            }
        }
        return end
    }
}

// The menu's order of FortiClient's connections: the last one used first, as in
// FortiClient's own menu, then by name
enum FortiProfiles {
    static func order(_ names: [String], last: String?) -> [String] {
        let sorted = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return sorted.filter { $0 == last } + sorted.filter { $0 != last }
    }
}
