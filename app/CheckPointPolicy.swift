// When the saved Check Point password may be used. No UI and no Keychain here:
// tests/run-tests.sh compiles this file and runs the rules on their own.
//
// A wrong password sent again and again locks the account, and every try sends an
// approval request to the user's phone. So: one try per dialog, and when the dialog
// comes back soon after a try, stop until the user says so (Connect
// in the menu, Try Saved Password, or saving a password).

import Foundation

struct CheckPointPolicy {
    enum Seen: Equatable {
        case unknown      // Check Point did not answer; decide nothing
        case none         // no login dialog
        case busy         // the dialog, not ready: no user name, or connecting
        case typing       // the dialog with something in the password field
        case ready        // the dialog, waiting for a password
    }
    enum Action: Equatable { case nothing, offerSave, fill, pause, askPaused, sayOff, askPlace }

    static let comesBack: TimeInterval = 300   // a new dialog this soon after a try = the try failed
    static let staysOpen: TimeInterval = 90    // the same dialog still waiting = the try failed

    var paused = false
    var lastTry: Date?
    private var triedThis = false
    private var offeredThis = false
    private var saidOff = false
    private var cancels: [Date] = []
    private var handsOff = false   // the user typed a password in this dialog: it is theirs

    init(paused: Bool = false, lastTry: Date? = nil) {
        self.paused = paused
        self.lastTry = lastTry
    }

    mutating func step(_ seen: Seen, now: Date, hasPassword: Bool, mayOffer: Bool, userPresent: Bool,
                       place: Place = .outside) -> Action {
        switch seen {
        case .unknown, .busy: return .nothing
        case .none:
            triedThis = false
            offeredThis = false
            handsOff = false
            saidOff = false
            return .nothing
        case .typing:
            if !triedThis { handsOff = true }   // after a try it is our own text
            return .nothing
        case .ready: break
        }
        guard !handsOff, userPresent else { return .nothing }
        if place == .office {
            guard !saidOff, !triedThis else { return .nothing }
            saidOff = true
            return .sayOff
        }
        if place == .unsure, hasPassword, !paused, !triedThis {   // once per dialog; the answer is kept per network
            guard !offeredThis else { return .nothing }
            offeredThis = true
            return .askPlace
        }
        if paused {   // never silent about it: ask, once per dialog
            guard mayOffer, !offeredThis else { return .nothing }
            offeredThis = true
            return hasPassword ? .askPaused : .offerSave
        }
        // a clock set back must not look like "long ago"
        let since = lastTry.map { abs(now.timeIntervalSince($0)) }
        if triedThis {
            guard let s = since, s > CheckPointPolicy.staysOpen else { return .nothing }
            paused = true
            offeredThis = true   // the pause itself asks
            return .pause
        }
        guard hasPassword else {
            guard mayOffer, !offeredThis else { return .nothing }
            offeredThis = true
            return .offerSave
        }
        if let s = since, s < CheckPointPolicy.comesBack {
            paused = true
            offeredThis = true
            return .pause
        }
        triedThis = true
        lastTry = now
        return .fill
    }

    // nothing was sent to the server, so this does not count as a try;
    // the same dialog is still not tried twice
    mutating func notSent() { lastTry = nil }

    // the login went through, so a dialog soon after it is a new login
    mutating func wentThrough() { lastTry = nil; cancels = [] }

    // the user cancelled the login before it was approved: a new dialog is a new login.
    // false after two in a row; then the usual rule applies again and the app asks
    mutating func cancelled(now: Date) -> Bool {
        cancels = cancels.filter { abs(now.timeIntervalSince($0)) < CheckPointPolicy.comesBack }
        guard cancels.count < 2 else { return false }
        cancels.append(now)
        lastTry = nil
        return true
    }

    // the user disconnected from the menu: a dialog that follows is not answered
    mutating func leaveAlone() { handsOff = true }

    // the user told whether this is the office
    mutating func placeAnswered() { offeredThis = false }

    // the user saved a password or picked Connect
    mutating func reset() { self = CheckPointPolicy() }
}

// Keeps the VPN as the user last chose: connected, or not. One try per drop, because
// every try sends an approval request to the user's phone.
struct CheckPointKeep {
    static let wait: TimeInterval = 10   // Check Point may reconnect by itself

    private(set) var wanted: Bool
    private var due: Date?
    private var tried = false

    init(wanted: Bool = false) { self.wanted = wanted }

    mutating func connected() { wanted = true; tried = false; due = nil }
    mutating func changing() { due = nil }
    mutating func userConnects() { wanted = true; tried = true; due = nil }
    mutating func userDisconnects() { wanted = false; due = nil }
    mutating func down(now: Date) { if wanted, !tried, due == nil { due = now.addingTimeInterval(CheckPointKeep.wait) } }

    func isDue(now: Date) -> Bool { due.map { now >= $0 } ?? false }
    mutating func trying() { tried = true; due = nil }
}

// Check Point's own log tells a cancelled login from a refused one
enum CheckPointHistory {
    // cancelled before it was approved, and not refused
    static func cancelled(_ text: String, since: Date) -> Bool {
        let new = lines(text, since: since)
        return new.contains { $0.contains("User cancelled the connection") } && !new.contains { $0.contains("Access denied") }
    }

    // ended by the user, in Check Point's own window or menu
    static func userEnded(_ text: String, since: Date) -> Bool {
        lines(text, since: since).contains { $0.contains("Disconnect initiated by user") || $0.contains("User cancelled the connection") }
    }

    // `trac info` itself adds "Client state is …" lines, which are no news
    static func lastEvent(_ text: String) -> String? {
        text.split(separator: "\n").last { $0.hasPrefix("[") && !$0.contains("Client state is") }.map(String.init)
    }

    // [24 Dec 18:16:24] User cancelled the connection
    private static func lines(_ text: String, since: Date) -> [Substring] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy dd MMM HH:mm:ss"
        let from = since.timeIntervalSince1970.rounded(.down)
        let year = Calendar(identifier: .gregorian).component(.year, from: since)
        return text.split(separator: "\n").filter { line in
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return false }
            let day = line[line.index(after: line.startIndex)..<close]
            // the log has no year, and a connection may last over New Year; lines from
            // earlier this year come out as "too far ahead" when read as next year's
            return [year, year + 1].contains { y in
                guard let t = f.date(from: "\(y) \(day)")?.timeIntervalSince1970 else { return false }
                return t >= from && t < from + 30 * 86400
            }
        }
    }
}

// What `trac info`, Check Point's own command line tool, says about its connections
struct CheckPointSite: Equatable {
    var name: String, status = "", active = false
    var connected: Bool { status == "Connected" }
    var changing: Bool { status.lowercased().contains("connecting") }   // Connecting, Reconnecting, Disconnecting

    static func parse(_ text: String) -> [CheckPointSite] {
        var sites: [CheckPointSite] = []
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("Conn "), l.hasSuffix(":") {
                sites.append(CheckPointSite(name: String(l.dropFirst(5).dropLast())))
            } else if !sites.isEmpty, l.hasPrefix("status: ") {
                sites[sites.count - 1].status = String(l.dropFirst(8))
            } else if !sites.isEmpty, l == "active site: true" {
                sites[sites.count - 1].active = true
            }
        }
        return sites
    }

    // the one the menu is about
    static func main(_ sites: [CheckPointSite]) -> CheckPointSite? {
        sites.first { $0.connected } ?? sites.first { $0.changing } ?? sites.first { $0.active } ?? sites.first
    }
}
