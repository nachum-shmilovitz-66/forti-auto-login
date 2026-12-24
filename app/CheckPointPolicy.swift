// When the saved Check Point password may be used. No UI and no Keychain here:
// tests/run-tests.sh compiles this file and runs the rules on their own.
//
// A wrong password sent again and again locks the account, and every try sends an
// approval request to the user's phone. So: one try per dialog, and when the dialog
// comes back soon after a try, stop until the user says so (Resume
// Automatic Login in the menu, or saving a password).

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
    mutating func wentThrough() { lastTry = nil }

    // the user disconnected from the menu: a dialog that follows is not answered
    mutating func leaveAlone() { handsOff = true }

    // the user told whether this is the office
    mutating func placeAnswered() { offeredThis = false }

    // the user saved a password or picked Resume
    mutating func reset() { self = CheckPointPolicy() }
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
