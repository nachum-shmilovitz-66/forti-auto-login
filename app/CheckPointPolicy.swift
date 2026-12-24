// When the saved Check Point password may be used. No UI and no Keychain here:
// tests/run-tests.sh compiles this file and runs the rules on their own.
//
// A wrong password sent again and again locks the account, and every try sends an
// approval request to the user's phone. So: one try per dialog, and when the dialog
// comes back soon after a try, stop until the user says so (Resume Check Point
// Login in the menu, or saving a password).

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

    // the user told whether this is the office
    mutating func placeAnswered() { offeredThis = false }

    // the user saved a password or picked Resume
    mutating func reset() { self = CheckPointPolicy() }
}
