// Check Point Endpoint Security: fills the saved password into its login dialog and
// presses Connect. The approval on the user's phone stays with the user.
//
// The password is in the login keychain, in an item this app created, so macOS lets
// only this app (by its signature) read it without asking. It is never put in a
// file, the log, a notification or a command line, and it goes only to a process
// that carries Check Point's own code signature.

import AppKit
import Security

enum CheckPointKeychain {
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "VPN Auto Login - Check Point",
        kSecAttrAccount as String: "check-point-password"]

    // asks for the attributes only, so macOS never shows a prompt for this
    static var exists: Bool {
        SecItemCopyMatching(item.merging([kSecReturnAttributes as String: true]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func save(_ password: String) -> OSStatus {
        let data = [kSecValueData as String: Data(password.utf8)]
        let status = SecItemUpdate(item as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(item.merging(data) { $1 } as CFDictionary, nil)
    }

    static func read() -> (password: String?, status: OSStatus) {
        var out: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out)
        return ((out as? Data).flatMap { String(data: $0, encoding: .utf8) }, status)
    }

    static func remove() -> OSStatus { SecItemDelete(item as CFDictionary) }
}

// A password field with a Show password box: with dots only, a typo is saved unseen
// and then looks like a refused login.
final class PasswordEntry: NSView {
    private let dots = NSSecureTextField(frame: NSRect(x: 0, y: 26, width: 280, height: 24))
    private let plain = NSTextField(frame: NSRect(x: 0, y: 26, width: 280, height: 24))
    private let show = NSButton(checkboxWithTitle: "Show password", target: nil, action: nil)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 50))
        for f in [dots, plain] {
            f.placeholderString = "Check Point password"
            addSubview(f)
        }
        plain.isHidden = true
        plain.isAutomaticTextCompletionEnabled = false
        plain.allowsCharacterPickerTouchBarItem = false
        show.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
        show.target = self
        show.action = #selector(toggle)
        addSubview(show)
    }
    required init?(coder: NSCoder) { nil }

    var active: NSTextField { show.state == .on ? plain : dots }
    // a pasted password often brings a line break along
    var value: String { active.stringValue.trimmingCharacters(in: .newlines) }
    func clear() { dots.stringValue = ""; plain.stringValue = "" }

    @objc private func toggle() {
        let from: NSTextField = show.state == .on ? dots : plain
        active.stringValue = from.stringValue
        from.stringValue = ""
        from.isHidden = true
        active.isHidden = false
        window?.makeFirstResponder(active)
    }
}

final class CheckPointLogin {
    static let bundleID = "com.checkpoint.eps_vpn.ui"
    // Check Point's Developer ID team: a look-alike program must never get the password
    private static let requirement = "anchor apple generic and identifier \"com.checkpoint.eps_vpn.ui\" " +
        "and certificate leaf[subject.OU] = \"TZ3UEPFYKD\""

    private struct Dialog { let pid: pid_t, field: AXUIElement, connect: AXUIElement, refused: Bool, frame: CGRect? }

    private let log: (String) -> Void
    private let notify: (String) -> Void
    private let queue = DispatchQueue(label: "checkpoint")   // a hung Check Point must not freeze the menu
    private var policy: CheckPointPolicy
    private var working = false
    private var asking = false
    private var dialogFrame: CGRect?   // where the dialog is, to ask on the same screen
    private var hasPassword = CheckPointKeychain.exists
    private let store = UserDefaults.standard
    private(set) var site: CheckPointSite?   // as of the last refreshStatus
    private(set) var pending: String?        // a connect or disconnect from the menu is under way
    private var askedUntil = Date.distantPast      // Connect was picked in the menu: fill in, wherever this is
    private var leftAlone = Date.distantPast       // Disconnect was picked: do not log in again by ourselves
    private var pressed = false
    private var sawDialog = false

    init(log: @escaping (String) -> Void, notify: @escaping (String) -> Void) {
        self.log = log
        self.notify = notify
        // kept across restarts: a restart must not turn into one more try
        let last = store.double(forKey: "checkPointLastTry")
        policy = CheckPointPolicy(paused: store.bool(forKey: "checkPointPaused"),
                                  lastTry: last > 0 ? Date(timeIntervalSince1970: last) : nil)
    }

    var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: CheckPointLogin.bundleID) != nil }
    var paused: Bool { policy.paused && hasPassword }

    var automatic: Bool {
        get { !store.bool(forKey: "checkPointAutoOff") }
        set { store.set(!newValue, forKey: "checkPointAutoOff"); log("checkpoint: automatic login " + (newValue ? "on" : "off")) }
    }

    // for the menu's section title
    var summary: String {
        if let p = pending { return p }
        if let s = site, s.connected { return "connected to " + s.name }
        if let s = site, s.changing { return s.status.lowercased() + "…" }
        guard automatic else { return "automatic login off" }
        return OfficeNetwork.place == .office ? "off at the office" : !hasPassword ? "no password saved" : policy.paused ? "paused" : "automatic login on"
    }

    // MARK: connect and disconnect from the menu

    func refreshStatus(_ done: (() -> Void)? = nil) {
        CheckPointTool.run(["info"]) { ok, out in
            self.site = ok ? CheckPointSite.main(CheckPointSite.parse(out)) : nil
            if self.site?.connected ?? false, self.policy.lastTry != nil { self.policy.wentThrough(); self.persist() }
            done?()
        }
    }

    // the dialog closes before the approval on the phone, so look until it is connected
    private func awaitLogin(until end: Date) {
        refreshStatus {
            if self.site?.connected ?? false { self.log("checkpoint: connected"); return }
            guard Date() < end else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.awaitLogin(until: end) }
        }
    }

    func connect(_ failed: @escaping (String) -> Void) {
        guard pending == nil, let s = site else { return }
        log("checkpoint: menu: connect to \(s.name)")
        pending = "connecting…"
        leftAlone = .distantPast
        askedUntil = Date().addingTimeInterval(60)
        sawDialog = false
        let go = {
            // it may wait until the login is approved on the phone
            CheckPointTool.run(["connectgui", "-s", s.name], limit: 120) { ok, out in
                self.pending = nil
                self.refreshStatus()
                // once its dialog was open, Check Point itself tells the user what happened
                if !ok, !out.isEmpty, !self.sawDialog {
                    self.log("checkpoint: menu: connect failed: \(out)")
                    failed(out)
                }
            }
        }
        // connectgui needs Check Point's own app to be running
        if NSRunningApplication.runningApplications(withBundleIdentifier: CheckPointLogin.bundleID).isEmpty,
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: CheckPointLogin.bundleID) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: go)
            }
        } else { go() }
    }

    func disconnect(_ failed: @escaping (String) -> Void) {
        guard pending == nil, let s = site else { return }
        log("checkpoint: menu: disconnect \(s.name)")
        pending = "disconnecting…"
        askedUntil = .distantPast
        leftAlone = Date().addingTimeInterval(60)
        CheckPointTool.run(["disconnect"]) { _, out in
            self.refreshStatus {   // its state says more than the tool's exit code
                self.pending = nil
                guard self.site?.connected ?? false else { return }
                self.log("checkpoint: menu: disconnect failed: \(out)")
                failed(out)
            }
        }
    }

    private func persist() {
        store.set(policy.paused, forKey: "checkPointPaused")
        store.set(policy.lastTry?.timeIntervalSince1970 ?? 0, forKey: "checkPointLastTry")
    }

    // every 2 s, from the main timer
    func tick(userPresent: Bool) {
        guard !working, !asking, AXIsProcessTrusted() else { return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: CheckPointLogin.bundleID).first else {
            handle(.none, nil, userPresent)
            return
        }
        working = true
        let pid = app.processIdentifier
        queue.async {
            let (seen, dialog) = CheckPointLogin.look(pid)
            DispatchQueue.main.async {
                self.working = false
                self.handle(seen, dialog, userPresent)
            }
        }
    }

    private func handle(_ seen: CheckPointPolicy.Seen, _ dialog: Dialog?, _ userPresent: Bool) {
        guard !asking else { return }
        dialogFrame = dialog?.frame
        if seen != .none, seen != .unknown { sawDialog = true }
        var place = Place.outside
        if seen == .ready, Date() < leftAlone { policy.leaveAlone() }
        if seen == .none, pressed {   // the dialog is gone after our login: did it go through?
            pressed = false
            awaitLogin(until: Date().addingTimeInterval(150))
        }
        if seen == .ready, Date() >= askedUntil {
            guard automatic else { return }
            guard let p = OfficeNetwork.freshPlace else { return }   // a later tick has the answer
            place = p
        }
        let action = policy.step(seen, now: Date(), hasPassword: hasPassword,
                                 mayOffer: !store.bool(forKey: "checkPointDontOffer"), userPresent: userPresent,
                                 place: place)
        switch action {
        case .nothing: break
        case .offerSave:
            log("checkpoint: login dialog detected, no password saved; offering to save it")
            askPassword(.offer)
        case .pause:
            persist()
            if dialog?.refused ?? false {
                log("checkpoint: Check Point refused the user name or password; not trying again until the password is saved again")
                // a notification alone is easy to miss, and then the app just seems to do nothing
                askPassword(.refused)
            } else {
                log("checkpoint: the login did not go through; not trying again until you say so")
                askPassword(.paused)
            }
        case .sayOff:
            log("checkpoint: login dialog detected; this Mac is at the office, so nothing is filled in")
            // said once; after that the menu shows it
            if !store.bool(forKey: "checkPointSaidOffice") {
                store.set(true, forKey: "checkPointSaidOffice")
                notify("You are at the office, so the Check Point password is not filled in.")
            }
        case .askPlace:
            log("checkpoint: login dialog detected, but this network does not tell whether it is the office; asking")
            askPlace()
        case .askPaused:
            log("checkpoint: login dialog detected, but automatic login is paused; asking")
            askPassword(.paused)
        case .fill:
            guard let d = dialog else { return }
            persist()   // before the try, so a crash in between still counts
            log("checkpoint: login dialog detected, filling in the password")
            notify("Check Point login detected. Filling in the password; approve on your phone.")
            working = true
            queue.async {
                let problem = CheckPointLogin.fill(d)
                DispatchQueue.main.async {
                    self.working = false
                    if let p = problem {
                        self.policy.notSent()
                        self.persist()
                        self.log("checkpoint: not filled in: \(p)")
                        self.notify("Could not fill in the Check Point password: \(p)")
                    } else {
                        self.pressed = true
                        self.log("checkpoint: pressed Connect; waiting for the approval on the phone")
                    }
                }
            }
        }
    }

    func resume() {
        policy.reset()
        persist()
        store.removeObject(forKey: "checkPointDontOffer")
        store.removeObject(forKey: "checkPointNotNow")
        log("checkpoint: automatic login resumed")
    }

    // menu: the menu item; offer: the dialog opened and nothing is saved;
    // refused: Check Point did not accept the saved one
    // paused: an earlier login did not go through, for whatever reason
    enum Reason { case menu, offer, refused, paused }

    func passwordAlert(_ why: Reason) -> (alert: NSAlert, field: PasswordEntry) {
        let saved = hasPassword, offer = why == .offer
        let field = PasswordEntry()
        let a = NSAlert()
        a.messageText = why == .paused ? "The last Check Point login did not go through" : why == .refused ? "Check Point refused the password" : offer ? "Save your Check Point password?" : saved ? "Change the Check Point password" : "Save the Check Point password"
        switch why {
        case .refused:
            a.informativeText = "Enter it again; Show password helps against typos.\n\nUntil then nothing is filled in, " +
                "because more wrong tries could lock your account."
        case .paused:
            a.informativeText = "Automatic login is paused. Enter the password again, or choose Try Saved Password " +
                "if you only missed the approval on your phone."
        case .menu, .offer:
            a.informativeText = "VPN Auto Login fills it in and presses Connect when the Check Point dialog opens. " +
                "You still approve the login on your phone.\n\nIt is stored in your macOS Keychain."
        }
        if let icon = NSApp.applicationIconImage { a.icon = icon }
        a.accessoryView = field
        a.addButton(withTitle: why == .menu ? "Save" : "Save & Connect")
        a.addButton(withTitle: why == .menu ? "Cancel" : "Not Now")
        if offer { a.addButton(withTitle: "Don't Ask Again") } else if why == .paused { a.addButton(withTitle: "Try Saved Password") } else if saved { a.addButton(withTitle: "Remove Password") }
        a.window.initialFirstResponder = field.active
        return (a, field)
    }

    func placeAlert() -> NSAlert {
        let a = NSAlert()
        a.messageText = "Are you at the office?"
        a.informativeText = "This network does not tell. At the office the Check Point password is not filled in. " +
            "The answer is remembered for this network."
        a.addButton(withTitle: "Not at the Office")
        a.addButton(withTitle: "At the Office")
        return a
    }

    private func askPlace() {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        let a = placeAlert()
        a.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.perform(inModes: [.modalPanel]) { [weak self] in self?.overDialog(a.window) }
        let office = a.runModal() == .alertSecondButtonReturn
        if OfficeNetwork.mark(office) { log("checkpoint: the user says this network is \(office ? "" : "not ")the office") }
        policy.placeAnswered()   // the open dialog is handled at the next tick
    }

    private func overDialog(_ w: NSWindow) {
        guard let d = dialogFrame, let primary = NSScreen.screens.first else { return }
        w.setFrameOrigin(NSPoint(x: d.midX - w.frame.width / 2, y: primary.frame.maxY - d.midY - w.frame.height / 2))
    }

    func askPassword(_ why: Reason) {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        let offer = why == .offer
        let (a, field) = passwordAlert(why)
        defer { field.clear() }
        // over the Check Point dialog: with several screens the alert would otherwise
        // open on another one and go unnoticed
        a.window.level = .floating
        let place = { [weak self] in
            if why != .menu { self?.overDialog(a.window) }
        }
        NSApp.activate(ignoringOtherApps: true)
        while true {
            RunLoop.main.perform(inModes: [.modalPanel], block: place)   // after runModal has centered it
            let answer = a.runModal()
            if answer == .alertThirdButtonReturn {
                if why == .paused { resume(); return }
                if offer {
                    store.set(true, forKey: "checkPointDontOffer")
                    log("checkpoint: will not offer to save the password again (Password… in Settings still can)")
                } else {
                    let status = CheckPointKeychain.remove()
                    log("checkpoint: password removed from the Keychain (status \(status))")
                    hasPassword = CheckPointKeychain.exists
                }
                return
            }
            guard answer == .alertFirstButtonReturn else {
                // Not Now twice is an answer too
                let no = store.integer(forKey: "checkPointNotNow") + 1
                if why != .menu && no >= 2 {
                    store.set(true, forKey: "checkPointDontOffer")
                    log("checkpoint: Not Now picked twice; will not ask again (Password… in Settings still can)")
                } else if why != .menu { store.set(no, forKey: "checkPointNotNow") }
                return
            }
            if field.value.isEmpty { NSSound.beep(); continue }
            break
        }
        let status = CheckPointKeychain.save(field.value)
        field.clear()
        hasPassword = CheckPointKeychain.exists
        guard status == errSecSuccess else {
            let why = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            log("checkpoint: the Keychain refused the password: \(why)")
            notify("The password was not saved: \(why)")
            return
        }
        store.removeObject(forKey: "checkPointDontOffer")
        store.removeObject(forKey: "checkPointNotNow")
        policy.reset()   // the open dialog is filled in at the next tick
        persist()
        log("checkpoint: password saved in the Keychain")
    }

    // MARK: the dialog (Accessibility; runs on `queue`)

    private static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func text(_ e: AXUIElement, _ name: String) -> String { attr(e, name) as? String ?? "" }
    private static func midY(_ e: AXUIElement) -> CGFloat? { frame(e)?.midY }
    // in Accessibility coordinates: from the top left of the primary screen
    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, "AXPosition"), let s = attr(e, "AXSize"),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
    private static func tree(_ e: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
        guard depth < 6 else { return [] }
        return [e] + (attr(e, "AXChildren") as? [AXUIElement] ?? []).flatMap { tree($0, depth + 1) }
    }

    // The fields have no names: the password field is the one beside the "Password:"
    // label, the user name field the one beside "Username:".
    private static func look(_ pid: pid_t) -> (CheckPointPolicy.Seen, Dialog?) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        var v: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &v)
        guard err == .success, let windows = v as? [AXUIElement] else { return (err == .noValue ? .none : .unknown, nil) }
        for w in windows {
            let all = tree(w).map { (el: $0, role: text($0, "AXRole")) }
            let fields = all.filter { $0.role == "AXTextField" }.map { $0.el }
            func field(beside label: String) -> AXUIElement? {
                guard let l = all.first(where: { $0.role == "AXStaticText" && text($0.el, "AXValue") == label }),
                      let y = midY(l.el) else { return nil }
                let near = fields.filter { f in midY(f).map { abs($0 - y) < 12 } ?? false }
                return near.count == 1 ? near[0] : nil
            }
            guard let password = field(beside: "Password:"), let user = field(beside: "Username:"),
                  !CFEqual(password, user),
                  let connect = all.first(where: { $0.role == "AXButton" && text($0.el, "AXTitle") == "Connect" }) else { continue }
            // "Access denied - wrong user name or password", in the dialog that comes back
            let refused = all.contains { $0.role == "AXStaticText" && text($0.el, "AXValue").hasPrefix("Access denied") }
            let dialog = Dialog(pid: pid, field: password, connect: connect.el, refused: refused, frame: frame(w))
            if !text(password, "AXValue").isEmpty { return (.typing, dialog) }
            // Connect is off while the password is empty; otherwise a login is under way
            let ready = !text(user, "AXValue").isEmpty
                && (attr(password, "AXEnabled") as? Bool ?? false) && !(attr(connect.el, "AXEnabled") as? Bool ?? true)
            return (ready ? .ready : .busy, dialog)
        }
        return (.none, nil)
    }

    private static func isCheckPoint(_ pid: pid_t) -> Bool {
        var code: SecCode?, req: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid as String: pid] as CFDictionary, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess,
              let c = code, let r = req else { return false }
        return SecCodeCheckValidity(c, [], r) == errSecSuccess
    }

    // nil = Connect was pressed; otherwise why not, with the field left empty
    private static func fill(_ d: Dialog) -> String? {
        guard isCheckPoint(d.pid) else { return "the window does not belong to Check Point's own app" }
        let (password, status) = CheckPointKeychain.read()
        guard let p = password, !p.isEmpty else {
            return "the Keychain did not give the password (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))"
        }
        // a Keychain prompt may have waited for the user: is the field still empty?
        guard text(d.field, "AXValue").isEmpty else { return "the password field is in use" }
        guard AXUIElementSetAttributeValue(d.field, "AXValue" as CFString, p as CFString) == .success else {
            return "the password field did not accept it"
        }
        func clear() { AXUIElementSetAttributeValue(d.field, "AXValue" as CFString, "" as CFString) }
        for _ in 0..<20 {   // Connect turns on a moment after the text is in
            if attr(d.connect, "AXEnabled") as? Bool ?? false {
                let r = AXUIElementPerformAction(d.connect, "AXPress" as CFString)
                // cannotComplete = pressed, but Check Point was too busy to answer in time
                if r == .success || r == .cannotComplete { return nil }
                clear()
                return "Connect could not be pressed"
            }
            usleep(100_000)
        }
        clear()
        return "Connect stayed off"
    }
}
