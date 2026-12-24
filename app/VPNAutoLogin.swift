// Menu bar wrapper for vpn-auto-login.sh.
// Shows a shield in the menu bar, runs the watcher as a child process, and
// offers: a short status (full last log line in its tooltip), FortiClient's VPN
// connections (Connect to <name> / Disconnect <name>), Restart Code Filling, Settings,
// Report a Problem (zip for support, built by lib/collect-report.sh), Check for
// Updates (GitHub releases, also once a day), About, Quit.
// After a Connect from this menu, the token dialog is moved off-screen while the
// watcher fills it in, and put back if the watcher cannot.
// The script is bundled in Contents/Resources (copied by make-app.sh), so the
// app is self-contained and can be shipped in the installer (make-pkg.sh).
import AppKit
import ApplicationServices
import CryptoKit
import Network
import Security
import ServiceManagement
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private var accessibilityItem: NSMenuItem!
    private var reportItem: NSMenuItem!
    private var updateItem: NSMenuItem!
    private var watcher: Process?
    private var watcherRestarts: [Date] = []   // automatic restarts after the watcher died
    private var timer: Timer?
    private var updateTimer: Timer?
    private lazy var checkPoint = CheckPointLogin(log: { [weak self] in self?.appLog($0) },
                                                  notify: { [weak self] in self?.notify($0) })
    private var checkPointItem: NSMenuItem!    // Connect to … / Disconnect …
    private var checkPointHeader: NSMenuItem!
    private var checkPointEnd: NSMenuItem!
    // the script and its lib/ are copied into Contents/Resources by make-app.sh;
    // FALScriptPath in Info.plist can override that for development
    private let scriptPath = (Bundle.main.object(forInfoDictionaryKey: "FALScriptPath") as? String)
        ?? Bundle.main.path(forResource: "vpn-auto-login", ofType: "sh") ?? ""
    private let logPath = NSString(string: "~/Library/Logs/vpn-auto-login.log").expandingTildeInPath
    private let confPath = NSString(string: "~/.vpn-auto-login.conf").expandingTildeInPath
    private var settings: SettingsWindow?
    private var scriptRestart = ScriptRestart()

    // Settings, state and log kept their old names until 1.0.6 (Forti Auto Login).
    // A new file is never overwritten.
    private func adoptOldFiles() {
        let fm = FileManager.default, home = NSHomeDirectory()
        for name in [".%@-auto-login.conf", ".%@-auto-login.last", ".%@-auto-login.tab",
                     "Library/Logs/%@-auto-login.log", "Library/Logs/%@-auto-login.log.1"] {
            let old = home + "/" + String(format: name, "forti"), new = home + "/" + String(format: name, "vpn")
            if fm.fileExists(atPath: old), !fm.fileExists(atPath: new) { try? fm.moveItem(atPath: old, toPath: new) }
        }
    }

    // Never shown (a menu bar app has no menu bar of its own), but it is what makes
    // Cmd+V, Cmd+C, Cmd+X and Cmd+A work in this app's text fields, and Cmd+W in Settings.
    private func addEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let holder = NSMenuItem()
        holder.submenu = edit
        let main = NSMenu()
        main.addItem(holder)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        adoptOldFiles()
        addEditMenu()
        buildMenu()
        UNUserNotificationCenter.current().delegate = self   // a click on our notification comes here
        // a hung FortiClient must not freeze this app's Accessibility calls
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)

        // UI scripting of the token dialog needs Accessibility for this app
        // (macOS attributes the child osascript calls to us). Prompt once.
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            statusLine.title = "Needs Accessibility permission (see menu)"
        }

        rescueStrandedDialog()
        startWatcher()
        registerLoginItemOnce()
        // first run: no email yet -> open Settings right away
        if usesFortiClient && !isValidEmail(readConf()["GMAIL_ACCOUNT"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showSettings() }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
            self?.checkAutoReconnect()
            self?.lookForTokenDialog()
            self?.restartScriptIfDue()
            if let self = self { self.checkPoint.tick(userPresent: self.userPresent, networkUp: self.networkUp) }
        }
        RunLoop.main.add(t, forMode: .common)   // keeps running while an alert is open
        timer = t
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.networkUp = path.status == .satisfied
                guard self.checkPoint.inUse, self.networkUp, OfficeNetwork.place == nil else { return }
                OfficeNetwork.check { self.appLog("checkpoint: new network, " + ["office": "this is the office", "outside": "not the office"][$0.rawValue, default: "not clear whether it is the office"]) }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
        // FortiClient disconnects when the Mac sleeps; that counts as a drop
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.autoReconnect else { return }
            self.connectedAtSleep = self.vpnState() == "Connected"
        }
        // the first update check waits a minute (the network may not be up at login);
        // then every 10 min whether a day has passed since the last one
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.maybeCheckForUpdate() }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            self?.maybeCheckForUpdate()
        }
        if checkPoint.inUse { checkPoint.refreshStatus() }
        refresh()
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(active: false)

        let menu = NSMenu()
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        // two VPN apps, two sections: FortiClient's is added above this one each time
        // the menu opens (menuNeedsUpdate), then come the items for the app itself
        checkPointHeader = sectionTitle("Check Point")
        menu.addItem(checkPointHeader)
        checkPointItem = menu.addItem(withTitle: "Connect", action: nil, keyEquivalent: "")
        checkPointEnd = NSMenuItem.separator()
        menu.addItem(checkPointEnd)
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Restart Code Filling", action: #selector(restartWatcher), keyEquivalent: "r")
        // only shown while the Accessibility grant is missing
        accessibilityItem = menu.addItem(withTitle: "Grant Accessibility Permission…",
                                         action: #selector(openAccessibility), keyEquivalent: "")
        menu.addItem(.separator())
        reportItem = menu.addItem(withTitle: "Report a Problem…", action: #selector(reportProblem), keyEquivalent: "")
        updateItem = menu.addItem(withTitle: "Check for Updates…", action: #selector(updatePicked), keyEquivalent: "")
        menu.addItem(withTitle: "About", action: #selector(showAbout), keyEquivalent: "")
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        menu.delegate = self   // menuNeedsUpdate adds the VPN connections below the status
        statusItem.menu = menu
    }

    func applicationWillTerminate(_ note: Notification) {
        settings?.finishEditing()
        // a dialog parked off-screen would stay there with nobody to fill it
        restoreDialog(because: "the app quit")
        stopWatcher()
    }

    // MARK: watcher process

    private func startWatcher() {
        stopWatcher()   // never two copies fighting over the same dialog
        scriptRestart.started()
        guard FileManager.default.isReadableFile(atPath: scriptPath) else {
            statusLine.title = "Script not found: \(scriptPath)"
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scriptPath, "--watch"]
        p.environment = childEnvironment(["FAL_APP_VERSION": appVersion, "FAL_DIALOGS": "stdin"])
        let input = Pipe()   // closes with this app, and that ends the script
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice   // the script keeps its own log file
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] dead in
            DispatchQueue.main.async { self?.watcherDied(dead) }
        }
        do { try p.run() } catch {
            statusLine.title = "Failed to start: \(error.localizedDescription)"
            return
        }
        watcher = p
        // a script that hangs or died must not block or end this app
        let fd = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        watcherInput = input.fileHandleForWriting
        dialogSeen = nil   // a dialog that is open now is new to this script
    }

    private var watcherInput: FileHandle?
    private let dialogQueue = DispatchQueue(label: "token dialog")   // a hung FortiClient must not freeze the menu
    private var lookingForDialog = false
    private var dialogSeen: AXUIElement?
    private var dialogNumber = 0

    // Every 2 s, from the main timer: is FortiClient's token dialog open? The script gets a
    // line for it, with a new number for each new dialog. The script used to look by itself
    // with a new osascript every 2 s, all day; each one left a port open in macOS's
    // WindowServer, which logs the user out when it holds too many.
    private func lookForTokenDialog() {
        guard fortiChosen, !lookingForDialog, watcher?.isRunning ?? false, AXIsProcessTrusted() else { return }
        // the same rule as lib/token-dialog.applescript
        let pids = NSWorkspace.shared.runningApplications.filter {
            ($0.bundleIdentifier ?? "").hasPrefix("com.fortinet.")
                && ($0.executableURL?.lastPathComponent.hasPrefix("Forti") ?? false)
        }.map { $0.processIdentifier }
        guard !pids.isEmpty else { dialogSeen = nil; return }
        lookingForDialog = true
        dialogQueue.async {
            var found: AXUIElement?
            for pid in pids where found == nil {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 2)
                found = (self.axAttr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).first {
                    self.axHasText($0, "Token Code") && self.axHasField($0)
                }
            }
            DispatchQueue.main.async {
                self.lookingForDialog = false
                guard let w = found else { self.dialogSeen = nil; return }
                if self.dialogSeen.map({ !CFEqual($0, w) }) ?? true { self.dialogNumber += 1 }
                self.dialogSeen = w
                guard let fd = self.watcherInput?.fileDescriptor else { return }
                let line = Array("dialog \(self.dialogNumber)\n".utf8)
                _ = write(fd, line, line.count)   // repeated while it is open, so a lost line does not matter
            }
        }
    }

    private func axHasField(_ el: AXUIElement, depth: Int = 0) -> Bool {
        if axAttr(el, kAXRoleAttribute) as? String == kAXTextFieldRole { return true }
        guard depth < 4, let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return kids.contains { axHasField($0, depth: depth + 1) }
    }

    // The watcher exited on its own (stopWatcher clears `watcher` first, so a stop
    // from this app never gets here). Restart it, but give up after 3 deaths in
    // 10 minutes: then something is broken and a restart loop would only hide it.
    private func watcherDied(_ dead: Process) {
        guard watcher === dead else { refresh(); return }
        watcher = nil
        watcherRestarts = watcherRestarts.filter { Date().timeIntervalSince($0) < 600 }
        if watcherRestarts.count >= 3 {
            appLog("menu: watcher stopped (exit \(dead.terminationStatus)) 3 times in 10 minutes; not restarting it. Use Restart Code Filling.")
            notify("Code filling keeps stopping. Use Restart Code Filling, or Report a Problem.")
            refresh()
            return
        }
        watcherRestarts.append(Date())
        appLog("menu: watcher stopped (exit \(dead.terminationStatus)); restarting it in 5 s")
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self, self.watcher == nil else { return }
            self.startWatcher()
            self.refresh()
        }
    }

    // Stops the watcher and everything it started. Signalling only bash would
    // leave a running `osascript ... fill` behind, which keeps typing into the
    // dialog while a new watcher starts on the same dialog.
    private func stopWatcher() {
        var roots = pids(run: "/usr/bin/pgrep", ["-f", "^/bin/bash .*(vpn|forti)-auto-login\\.sh --watch$"])
        if let w = watcher, w.isRunning { roots.append(w.processIdentifier) }
        watcher = nil
        watcherInput = nil
        var all: [Int32] = []
        for r in Set(roots) { all += [r] + descendants(of: r) }
        // children first is not needed: they are all collected before any dies,
        // so none gets re-parented out of reach
        for pid in Set(all) { kill(pid, SIGTERM) }
    }

    // The environment for the bash scripts: a fixed minimum, never this app's own.
    // The scripts run with this app's Accessibility and Automation grants, so an
    // inherited BASH_ENV, exported bash function (BASH_FUNC_*) or PATH set with
    // `launchctl setenv` by any program of this user would run its code with them.
    private func childEnvironment(_ extra: [String: String]) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "HOME": NSHomeDirectory(),
                   "LANG": "en_US.UTF-8"]
        for key in ["USER", "LOGNAME", "TMPDIR", "__CF_USER_TEXT_ENCODING"] {
            if let v = own[key] { env[key] = v }
        }
        return env.merging(extra) { $1 }
    }

    private func descendants(of pid: Int32, depth: Int = 0) -> [Int32] {
        guard depth < 8 else { return [] }
        let kids = pids(run: "/usr/bin/pgrep", ["-P", String(pid)])
        return kids + kids.flatMap { descendants(of: $0, depth: depth + 1) }
    }

    private func pids(run tool: String, _ args: [String]) -> [Int32] {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()   // pgrep prints little; no deadlock
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
    }

    // MARK: menu

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    @objc private func showAbout() {
        let a = NSAlert()
        a.messageText = "VPN Auto Login \(appVersion)"
        a.informativeText = "Logs in to your VPN apps for you.\n\n" +
            "FortiClient: connects from the menu, fills in the token code from Gmail and closes FortiClient's window.\n\n" +
            "Check Point: fills in the password from your Keychain and presses Connect; you approve on your phone.\n\n" +
            "Source and releases: github.com/nachum-shmilovitz-66/vpn-auto-login" +
            // NSHumanReadableCopyright is written into Info.plist by make-app.sh
            ((Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String).map { "\n\n" + $0 } ?? "")
        a.alertStyle = .informational
        if let icon = NSApp.applicationIconImage { a.icon = icon }
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Open GitHub")
        Popup.show(a) {
            if $0 == .alertSecondButtonReturn {
                NSWorkspace.shared.open(URL(string: "https://github.com/nachum-shmilovitz-66/vpn-auto-login/releases")!)
            }
            return true
        }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    private func openLog() { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }
    private func checkPointPassword() { checkPoint.askPassword(.menu) }
    private func setOffice(_ office: Bool) {
        if OfficeNetwork.mark(office) {
            appLog("checkpoint: the user says this network is \(office ? "" : "not ")the office")
        } else {
            alert("This network can't be recognized", "Connect to the network first, then try again.")
        }
    }

    private func sectionTitle(_ title: String) -> NSMenuItem {
        if #available(macOS 14, *) { return NSMenuItem.sectionHeader(title: title) }
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func restartWatcher() { startWatcher(); refresh() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: FortiClient connections
    // The profiles come from FortiClient's own config. Connect and Disconnect click
    // FortiClient's menu bar menu (lib/fortitray.applescript), since FortiClient has
    // no command line for SSL VPN. After a Connect from here, the token dialog
    // (a FortiTray window) is moved off-screen as soon as it appears, the watcher
    // fills it in as usual, and it is put back on screen if the watcher cannot.

    private let fortiVPNConf = "/Library/Application Support/Fortinet/FortiClient/conf/vpn.plist"
    private let fortiUserConf = NSString(string: "~/Library/Application Support/Fortinet/FortiClient/fct.plist").expandingTildeInPath
    private var vpnItems: [NSMenuItem] = []
    private var connectingTo: String?
    private var connectStarted = Date.distantPast
    private var connectDeadline = Date.distantPast
    private var hideUntil = Date.distantPast          // token dialogs appearing before then are hidden
    private var userApp: NSRunningApplication?        // frontmost app when Connect was picked
    private var hidden: (window: AXUIElement, origin: CGPoint, since: Date, logOffset: UInt64)?
    private var ownTimer: Timer?
    private var ownTicks = 0
    private var sawTrayWindow = false                 // FortiClient showed a dialog for this connect
    private var trayQuietSince: Date?                 // since when it shows none and is not connecting

    // someone with only Check Point is never asked for the email address
    private var usesFortiClient: Bool { fortiChosen && (!vpnProfiles.isEmpty || !checkPoint.installed) }

    // Settings: whether this app looks after FortiClient at all. Without Check Point there
    // is nothing to choose.
    private var fortiChosen: Bool {
        get { !UserDefaults.standard.bool(forKey: "useFortiClientOff") || !checkPoint.installed }
        set {
            UserDefaults.standard.set(!newValue, forKey: "useFortiClientOff")
            appLog("FortiClient: " + (newValue ? "used" : "not used") + ", as set in Settings")
            reconnect = nil
            wasConnected = newValue && vpnState() == "Connected"
            if !newValue, connectingTo != nil {
                if hidden != nil { restoreDialog(because: "FortiClient was turned off in Settings") }
                stopOwning(connected: false)
            }
        }
    }

    private var vpnProfiles: [String] {
        guard let profiles = NSDictionary(contentsOfFile: fortiVPNConf)?["Profiles"] as? [String: Any] else { return [] }
        return FortiProfiles.order(Array(profiles.keys), last: lastVPN)
    }

    // FortiClient records the profile of the current (or last) connection here
    private var lastVPN: String? {
        NSDictionary(contentsOfFile: fortiUserConf)?["VPNLastTimeConnection"] as? String
    }

    // FortiClient's VPN service as macOS sees it: Connected, Connecting, Disconnected,
    // Disconnecting; nil when FortiClient has none
    private func vpnState() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        p.arguments = ["--nc", "list"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        // * (Connected)   80CB…  VPN (com.fortinet.forticlient.macos.vpn) "VPN"  [VPN:…]
        guard let line = out.split(separator: "\n").first(where: { $0.contains("com.fortinet.forticlient") }),
              let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), open < close else { return nil }
        return String(line[line.index(after: open)..<close])
    }

    private func showCheckPoint() {
        let cp = checkPoint.inUse
        for i in [checkPointHeader, checkPointEnd] { i?.isHidden = !cp }
        checkPointItem.isHidden = !cp || checkPoint.site == nil
        guard cp else { return }
        checkPointHeader.title = "Check Point · " + checkPoint.summary
        guard let site = checkPoint.site else { return }
        // an item without an action is shown disabled
        if checkPoint.pending != nil {
            checkPointItem.title = site.name + ": " + checkPoint.summary
            checkPointItem.action = nil
        } else if site.connected || site.changing {
            checkPointItem.title = "Disconnect " + site.name
            checkPointItem.action = #selector(disconnectCheckPoint)
        } else {
            checkPointItem.title = "Connect to " + site.name
            checkPointItem.action = #selector(connectCheckPoint)
        }
    }

    @objc private func connectCheckPoint() {
        checkPoint.connect { [weak self] in self?.alert("Check Point could not connect", $0) }
    }

    @objc private func disconnectCheckPoint() {
        checkPoint.disconnect { [weak self] in self?.alert("Check Point could not disconnect", $0) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        showCheckPoint()   // the state from before; the current one follows while the menu is open
        if checkPoint.inUse { checkPoint.refreshStatus { [weak self] in self?.showCheckPoint() } }
        vpnItems.forEach { menu.removeItem($0) }
        vpnItems = []
        let profiles = vpnProfiles
        guard fortiChosen, !profiles.isEmpty else { return }
        let state = vpnState() ?? "Disconnected"
        let name = lastVPN ?? "VPN"
        func disabled(_ title: String) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.isEnabled = false
            return i
        }
        var items = [sectionTitle("FortiClient · " + (state == "Connected" ? "connected to \(name)" : state.lowercased()))]
        if let target = connectingTo, state != "Connected" {
            items.append(disabled("Connecting to \(target)…"))
            items.append(NSMenuItem(title: "Cancel Connecting", action: #selector(cancelConnecting), keyEquivalent: ""))
        } else if state == "Connected" {
            items.append(NSMenuItem(title: "Disconnect \(name)", action: #selector(disconnectVPN), keyEquivalent: ""))
        } else if state == "Connecting" {
            items.append(disabled("Connecting to \(name)…"))
            items.append(NSMenuItem(title: "Cancel Connecting", action: #selector(cancelConnecting), keyEquivalent: ""))
        } else if state == "Disconnecting" {
            items.append(disabled("Disconnecting \(name)…"))
        } else {
            if let r = reconnect {
                let wait = Int(r.due.timeIntervalSinceNow)
                items.append(disabled("Reconnecting to \(r.name)" + (wait > 0 ? " in \(wait) s" : "…")))
                items.append(NSMenuItem(title: "Don't Reconnect", action: #selector(cancelReconnect), keyEquivalent: ""))
            }
            // the same items FortiClient's own menu offers, the last one used in bold too
            for p in profiles {
                let i = NSMenuItem(title: "Connect to \(p)", action: #selector(connectVPN(_:)), keyEquivalent: "")
                i.representedObject = p
                if p == lastVPN, profiles.count > 1 {
                    i.attributedTitle = NSAttributedString(string: i.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize)])
                }
                items.append(i)
            }
        }
        items.append(.separator())
        for (n, item) in items.enumerated() { menu.insertItem(item, at: 2 + n) }
        vpnItems = items
    }

    @objc private func connectVPN(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        reconnect = nil   // picking a connection replaces a pending reconnect
        connect(to: name, auto: false)
    }

    // the token dialog is hidden only when the watcher is able to fill it in
    private var watcherReady: Bool {
        (watcher?.isRunning ?? false) && AXIsProcessTrusted() && isValidEmail(readConf()["GMAIL_ACCOUNT"] ?? "")
    }

    private func connect(to name: String, auto: Bool) {
        let canFill = watcherReady
        connectingTo = name
        autoAttempt = auto
        connectStarted = Date()
        connectDeadline = connectStarted.addingTimeInterval(180)
        hideUntil = canFill ? connectDeadline : .distantPast
        userApp = NSWorkspace.shared.frontmostApplication
        appLog((auto ? "auto-reconnect" : "menu") + ": connect to \(name)"
            + (canFill ? "" : " (the token dialog stays visible: the watcher is not ready)"))
        startOwning()
        refresh()
        runTray(["click", "Connect to \(name)"]) { ok, out in
            guard !ok else { return }
            self.appLog("menu: connect failed: \(out)")
            self.stopOwning(connected: false)
            // nobody may be at the Mac for an automatic attempt; the log has it
            if !auto { self.alert("FortiClient could not connect to \(name)", out) }
        }
    }

    @objc private func disconnectVPN() {
        userDisconnectAt = Date()
        reconnect = nil
        appLog("menu: disconnect \(lastVPN ?? "VPN")")
        runTray(["click-first", "Disconnect "]) { ok, out in
            guard !ok else { return }
            self.appLog("menu: disconnect failed: \(out)")
            self.alert("FortiClient could not disconnect", out)
        }
    }

    @objc private func cancelReconnect() {
        guard let r = reconnect else { return }
        appLog("menu: not reconnecting to \(r.name)")
        reconnect = nil
    }

    // While the token dialog waits, its own Cancel button ends the login; after that
    // FortiClient's menu has a Disconnect item.
    @objc private func cancelConnecting() {
        let name = connectingTo ?? lastVPN ?? "VPN"
        userDisconnectAt = Date()
        reconnect = nil
        appLog("menu: cancel connecting to \(name)")
        let done = {
            if self.connectingTo != nil { self.stopOwning(connected: false) }
        }
        if let w = tokenWindow(), let b = axButton(w, "Cancel"),
           AXUIElementPerformAction(b, kAXPressAction as CFString) == .success {
            hidden = nil
            done()
            return
        }
        runTray(["click-first", "Disconnect "]) { ok, out in
            if ok || self.vpnState() == "Disconnected" { done(); return }
            self.appLog("menu: cancel failed: \(out)")
            self.alert("FortiClient could not cancel", out)
        }
    }

    private func axButton(_ el: AXUIElement, _ title: String, depth: Int = 0) -> AXUIElement? {
        if axAttr(el, kAXRoleAttribute) as? String == kAXButtonRole, axAttr(el, kAXTitleAttribute) as? String == title { return el }
        guard depth < 6 else { return nil }
        for c in axAttr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let b = axButton(c, title, depth: depth + 1) { return b }
        }
        return nil
    }

    private func runTray(_ args: [String], done: @escaping (Bool, String) -> Void) {
        let script = (scriptPath as NSString).deletingLastPathComponent + "/lib/fortitray.applescript"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = [script] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        DispatchQueue.global(qos: .userInitiated).async {
            var out = "", ok = false
            do {
                try p.run()
                out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            } catch { out = error.localizedDescription }
            // "…/fortitray.applescript:12:34: execution error: <message> (-2700)" -> "<message>"
            var text = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = text.range(of: "execution error: ") { text = String(text[r.upperBound...]) }
            if let r = text.range(of: #" \(-?\d+\)$"#, options: .regularExpression) { text.removeSubrange(r) }
            DispatchQueue.main.async { done(ok, text) }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        Popup.show(a)
    }

    // O_APPEND: the watcher appends to the same file (tee -a); seek-then-write
    // could land on top of a line it wrote in between
    private func appLog(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let fd = open(logPath, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let data = Array("\(f.string(from: Date())) \(msg)\n".utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    // last line of the log about FortiClient or the app itself, and its age, reading only the end of the file
    // (refresh runs every 2 s on the main thread)
    private func lastLogLine() -> (line: String, age: TimeInterval)? {
        guard let h = FileHandle(forReadingAtPath: logPath) else { return nil }
        defer { h.closeFile() }
        let size = h.seekToEndOfFile()
        h.seek(toFileOffset: size > 4096 ? size - 4096 : 0)
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        // Check Point's lines say nothing about FortiClient's login
        guard let line = text.split(separator: "\n").last(where: { !$0.dropFirst(20).hasPrefix("checkpoint: ") }) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return (String(line), f.date(from: String(line.prefix(19))).map { Date().timeIntervalSince($0) } ?? 0)
    }

    // polls FortiTray every 0.1 s while a connect from this menu is under way
    private func startOwning() {
        ownTimer?.invalidate()
        ownTicks = 0
        sawTrayWindow = false
        trayQuietSince = nil
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.ownTick() }
        RunLoop.main.add(t, forMode: .common)
        ownTimer = t
    }

    private func stopOwning(connected: Bool) {
        ownTimer?.invalidate()
        ownTimer = nil
        connectingTo = nil
        hideUntil = .distantPast
        if autoAttempt {
            autoAttempt = false
            if connected { reconnect = nil } else { autoAttemptFailed() }
        }
        refresh()
    }

    private func ownTick() {
        ownTicks += 1
        if let h = hidden {
            if !axAlive(h.window) {
                hidden = nil   // OK was clicked (or FortiClient closed it)
            } else if ownTicks % 10 == 0, let why = giveBackReason(h) {
                restoreDialog(because: why)
            }
        } else if Date() < hideUntil, let w = tokenWindow() {
            hideDialog(w)
        }
        guard ownTicks % 10 == 0, hidden == nil else { return }
        let state = vpnState()
        let trayOpen = trayHasWindow()
        if trayOpen { sawTrayWindow = true }
        let name = connectingTo ?? lastVPN ?? "VPN"
        if state == "Connected" {
            appLog("menu: connected to \(name)")
            stopOwning(connected: true)
        } else if state == "Disconnected", let end = FortiLog.end(fortiTrayLogTail(), since: connectStarted) {
            // FortiClient knows at once; the rules below are for when its log does not tell
            switch end {
            case .cancelled:
                appLog("menu: connect to \(name) was cancelled")
                reconnect = nil   // the user's choice: no other try
            case .failed(let why):
                appLog("menu: connect to \(name) failed" + (why.isEmpty ? "" : ": " + why))
            }
            stopOwning(connected: false)
        } else if Date() > connectDeadline {
            appLog("menu: connect to \(name) did not finish within 3 minutes")
            stopOwning(connected: false)
        } else if sawTrayWindow && !trayOpen && state == "Disconnected" {
            // after OK it takes FortiClient ~10 s to start connecting; much
            // longer means the dialog was cancelled or the login failed
            let since = trayQuietSince ?? Date()
            trayQuietSince = since
            if Date().timeIntervalSince(since) > 30 {
                appLog("menu: connect to \(name) was cancelled or failed")
                stopOwning(connected: false)
            }
        } else {
            trayQuietSince = nil
        }
    }

    private func trayHasWindow() -> Bool {
        guard let pid = fortiTray()?.processIdentifier else { return false }
        return (axAttr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement])?.isEmpty == false
    }

    private func hideDialog(_ w: AXUIElement) {
        guard let origin = axPoint(w), let size = axSize(w) else { return }
        let logOffset = (try? FileManager.default.attributesOfItem(atPath: logPath)[.size] as? UInt64) ?? 0
        guard let visible = parkOffScreen(w, size: size) else {
            axSetPoint(w, origin)
            hideUntil = .distantPast
            appLog("menu: could not move the token dialog off-screen; it stays visible")
            return
        }
        hidden = (w, origin, Date(), logOffset)
        // FortiClient takes the focus when it shows the dialog; give it back
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == fortiTray()?.processIdentifier {
            userApp?.activate(options: [])
        }
        appLog("menu: token dialog moved off-screen (\(Int(visible)) px² left on a display) while the code is filled in")
    }

    // why the hidden dialog must be shown again so the user can type the code, or nil
    private func giveBackReason(_ h: (window: AXUIElement, origin: CGPoint, since: Date, logOffset: UInt64)) -> String? {
        if !(watcher?.isRunning ?? false) { return "the watcher stopped" }
        if let f = FileHandle(forReadingAtPath: logPath) {
            defer { f.closeFile() }
            f.seek(toFileOffset: h.logOffset)
            let text = String(data: f.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let markers = ["no AuthCode mail within", "failed to fill dialog", "code rejected",
                           "gave up", "no valid email", "cannot inspect windows"]
            if let line = text.split(separator: "\n").last(where: { l in markers.contains { l.contains($0) } }) {
                return String(line.dropFirst(20))
            }
        }
        if Date().timeIntervalSince(h.since) > 150 { return "no code after 150 s" }
        return nil
    }

    // After a crash or a forced quit while the dialog was parked off-screen, the
    // next launch finds it there: put it back in the middle of the main display.
    private func rescueStrandedDialog() {
        guard let w = tokenWindow(), let p = axPoint(w), let size = axSize(w),
              let main = NSScreen.screens.first?.frame else { return }
        let mainHeight = main.height
        let onAny = NSScreen.screens.contains { s in
            let r = CGRect(x: s.frame.minX, y: mainHeight - s.frame.maxY, width: s.frame.width, height: s.frame.height)
            let i = r.intersection(CGRect(origin: p, size: size))
            return !i.isNull && i.width * i.height > size.width * size.height * 0.5
        }
        guard !onAny else { return }
        axSetPoint(w, CGPoint(x: (main.width - size.width) / 2, y: (mainHeight - size.height) / 3))
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        appLog("menu: token dialog was off-screen at launch; moved it back")
    }

    private func restoreDialog(because why: String) {
        guard let h = hidden else { return }
        hidden = nil
        hideUntil = .distantPast   // it stays visible from now on
        axSetPoint(h.window, h.origin)
        AXUIElementPerformAction(h.window, kAXRaiseAction as CFString)
        fortiTray()?.activate(options: [])
        appLog("menu: token dialog shown again (\(why)); enter the code by hand")
    }

    // Puts the window in a display corner that no other display touches. macOS
    // does not let a window leave all displays, so a sliver (about a pixel) stays.
    // Returns the area still on a display, or nil when no corner hides it.
    private func parkOffScreen(_ w: AXUIElement, size: CGSize) -> CGFloat? {
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return nil }
        // Accessibility coordinates: origin top-left of the main display, y down
        let screens = NSScreen.screens.map {
            CGRect(x: $0.frame.minX, y: mainHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
        }
        func onScreen(_ r: CGRect) -> CGFloat {
            screens.reduce(0) { sum, s in
                let i = s.intersection(r)
                return sum + (i.isNull ? 0 : i.width * i.height)
            }
        }
        var corners: [CGPoint] = []
        for s in screens.sorted(by: { ($0.maxY, $0.maxX) > ($1.maxY, $1.maxX) }) {
            corners.append(CGPoint(x: s.maxX - 1, y: s.maxY - 1))                // bottom right
            corners.append(CGPoint(x: s.minX - size.width + 1, y: s.maxY - 1))   // bottom left
        }
        let limit = size.width * size.height * 0.02
        for c in corners {
            axSetPoint(w, c)
            guard let got = axPoint(w) else { continue }
            let area = onScreen(CGRect(origin: got, size: size))
            if area <= limit { return area }
        }
        return nil
    }

    // FortiClient's menu bar app: by name and by Fortinet's bundle id, so a
    // program that only calls itself FortiTray is never treated as FortiClient
    private func fortiTray() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.executableURL?.lastPathComponent == "FortiTray" && ($0.bundleIdentifier ?? "").hasPrefix("com.fortinet.")
        }
    }


    private func tokenWindow() -> AXUIElement? {
        guard let pid = fortiTray()?.processIdentifier else { return nil }
        let windows = axAttr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.first { axHasText($0, "Token Code") }
    }

    private func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private func axAlive(_ el: AXUIElement) -> Bool { axAttr(el, kAXRoleAttribute) != nil }

    private func axHasText(_ el: AXUIElement, _ needle: String, depth: Int = 0) -> Bool {
        if axAttr(el, kAXRoleAttribute) as? String == kAXStaticTextRole,
           let v = axAttr(el, kAXValueAttribute) as? String, v.contains(needle) { return true }
        guard depth < 4, let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return kids.contains { axHasText($0, needle, depth: depth + 1) }
    }

    private func axPoint(_ el: AXUIElement) -> CGPoint? {
        guard let v = axAttr(el, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    private func axSize(_ el: AXUIElement) -> CGSize? {
        guard let v = axAttr(el, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    private func axSetPoint(_ el: AXUIElement, _ point: CGPoint) {
        var p = point
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, v) }
    }

    // MARK: open at login (SMAppService, macOS 13 and later)
    // Without it nothing handles the token dialog after a restart until the app is
    // opened by hand. The first launch registers the app once; after that the menu
    // item (or System Settings > General > Login Items) decides, and a user who
    // turned it off is never registered again.

    private var loginItemSupported: Bool {
        if #available(macOS 13, *) { return true }
        return false
    }

    private var openAtLogin: Bool {
        if #available(macOS 13, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }

    private func registerLoginItemOnce() {
        guard #available(macOS 13, *) else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: "loginItemRegistered") else { return }
        d.set(true, forKey: "loginItemRegistered")
        if SMAppService.mainApp.status != .enabled { _ = setOpenAtLogin(true) }
    }

    private func changeOpenAtLogin(_ on: Bool) {
        guard #available(macOS 13, *) else { return }
        // usually blocked because it was turned off in System Settings; switch it there
        if !setOpenAtLogin(on) { SMAppService.openSystemSettingsLoginItems() }
    }

    private func setOpenAtLogin(_ on: Bool) -> Bool {
        guard #available(macOS 13, *) else { return false }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            appLog("open at login: " + (on ? "on" : "off"))
            return true
        } catch {
            appLog("open at login: could not turn it \(on ? "on" : "off"): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: auto-reconnect (AUTO_RECONNECT="1" in the config file)
    // A drop is FortiClient's VPN service going from Connected to Disconnected
    // without a disconnect by the user: not from this menu, and without FortiClient
    // logging "VPN stopped by user" (its own menu and console). A disconnect by
    // sleep counts as a drop. The last connection is connected again the usual
    // way (token dialog hidden, code from Gmail), only while the user is logged in
    // with the screen unlocked and the network is up; 3 tries, then it gives up.

    private let fortiTrayLog = NSString(string: "~/Library/Application Support/Fortinet/FortiClient/Logs/fortitray.log").expandingTildeInPath
    private let pathMonitor = NWPathMonitor()
    private var networkUp = true
    private var reconnect: (name: String, due: Date, tries: Int, since: Date)?
    private var reconnectWait: String?                // why a due reconnect waits (logged once)
    private var autoAttempt = false                   // the connect under way was started by auto-reconnect
    private var wasConnected = false
    private var connectedAtSleep = false
    private var userDisconnectAt = Date.distantPast

    private var autoReconnect: Bool { readConf()["AUTO_RECONNECT"] == "1" }

    private func autoReconnectChanged() {
        reconnect = nil
        wasConnected = vpnState() == "Connected"
        appLog("auto-reconnect: " + (autoReconnect ? "on" : "off"))
    }

    // logged in = this user's session is the one on screen and it is not locked
    private var userPresent: Bool {
        guard let s = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (s[kCGSessionOnConsoleKey as String] as? Bool ?? false)
            && !(s["CGSSessionScreenIsLocked"] as? Bool ?? false)
    }

    // FortiClient keeps the password only for connections where SavePassword is on;
    // the others would wait at a password prompt
    private func savesPassword(_ name: String) -> Bool {
        let profiles = NSDictionary(contentsOfFile: fortiVPNConf)?["Profiles"] as? [String: Any]
        return ((profiles?[name] as? [String: Any])?["SavePassword"] as? Int ?? 0) == 1
    }

    private func fortiTrayLogTail() -> String {
        guard let h = FileHandle(forReadingAtPath: fortiTrayLog) else { return "" }
        defer { h.closeFile() }
        let size = h.seekToEndOfFile()
        h.seek(toFileOffset: size > 65536 ? size - 65536 : 0)
        return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    }

    // time of FortiClient's last "VPN stopped by user" (its menu or console), from its log
    private func lastUserStopInFortiClient() -> Date? {
        guard let line = fortiTrayLogTail().split(separator: "\n").last(where: { $0.contains("VPN stopped by user") }) else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd HH:mm:ss"   // 20260928 11:47:42.123 TZ=+0300 …
        return f.date(from: String(line.prefix(17)))
    }

    // every 2 s, from the main timer
    private func checkAutoReconnect() {
        guard fortiChosen, autoReconnect, connectingTo == nil else { return }
        let state = vpnState()
        if state == "Connected" || state == "Connecting" {
            if state == "Connected" {
                if let r = reconnect { appLog("auto-reconnect: \(r.name) is connected again") }
                reconnect = nil
                wasConnected = true
                connectedAtSleep = false
            }
            return
        }
        if wasConnected && state == "Disconnected" {
            wasConnected = false
            if Date().timeIntervalSince(userDisconnectAt) < 60 { return }   // Disconnect in this menu
            guard let name = lastVPN else { return }
            reconnect = (name, Date().addingTimeInterval(10), 0, Date())
            reconnectWait = nil
            appLog("auto-reconnect: \(name) went down" + (connectedAtSleep ? " (the Mac slept)" : "") + "; reconnecting in 10 s unless it was a disconnect by the user")
        }
        guard let r = reconnect, state == "Disconnected", Date() >= r.due else { return }
        // FortiClient writes "VPN stopped by user" a moment after the tunnel is down, so
        // this is checked when the reconnect is due; after a sleep that line means nothing
        if !connectedAtSleep, let stop = lastUserStopInFortiClient(), stop >= r.since.addingTimeInterval(-30) {
            appLog("auto-reconnect: \(r.name) was disconnected in FortiClient; not reconnecting")
            reconnect = nil
            return
        }
        if !savesPassword(r.name) {
            appLog("auto-reconnect: skipped, FortiClient does not save the password of \(r.name)")
            reconnect = nil
            return
        }
        let wait = !userPresent ? "the Mac is locked or another user is logged in"
            : !networkUp ? "no network" : !watcherReady ? "the watcher is not ready" : nil
        if let wait = wait {
            if reconnectWait != wait { appLog("auto-reconnect: waiting, \(wait)") }
            reconnectWait = wait
            return
        }
        reconnectWait = nil
        reconnect?.tries += 1
        appLog("auto-reconnect: try \(r.tries + 1) of 3")
        connect(to: r.name, auto: true)
    }

    private func autoAttemptFailed() {
        guard var r = reconnect else { return }
        if r.tries >= 3 {
            appLog("auto-reconnect: gave up on \(r.name) after 3 tries; connect from the menu")
            notify("FortiClient: auto-reconnect gave up on \(r.name)")
            reconnect = nil
            return
        }
        let wait: TimeInterval = r.tries == 1 ? 30 : 120
        r.due = Date().addingTimeInterval(wait)
        reconnect = r
        appLog("auto-reconnect: try \(r.tries) failed; next try in \(Int(wait)) s")
    }

    // Notifications are posted as this app's own (UserNotifications), so a click
    // comes back here: on an update notification it opens the update offer. A
    // notification posted through osascript belongs to Script Editor, and
    // clicking it opened Script Editor. macOS asks once whether the app may send
    // notifications; when that is refused, osascript is still used.
    private static let updateKind = "update"

    private func notify(_ text: String, kind: String? = nil) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                guard granted else { self.notifyViaOsascript(text); return }
                let c = UNMutableNotificationContent()
                c.title = "VPN Auto Login"
                c.body = text
                if let kind = kind { c.userInfo = ["kind": kind] }
                center.add(UNNotificationRequest(identifier: kind ?? UUID().uuidString, content: c, trigger: nil)) { err in
                    if err != nil { DispatchQueue.main.async { self.notifyViaOsascript(text) } }
                }
            }
        }
    }

    private func notifyViaOsascript(_ text: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv", "-e", "display notification (item 1 of argv) with title \"VPN Auto Login\"",
                       "-e", "end run", text]
        try? p.run()
    }

    // shown even though a menu bar app never counts as "in front"
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let kind = response.notification.request.content.userInfo["kind"] as? String
        done()   // now, not after the dialog: macOS waits for this answer
        DispatchQueue.main.async {
            if kind == AppDelegate.updateKind {
                if let r = self.update, self.isNewer(r.version, than: self.currentVersion) {
                    self.offerUpdate(r)
                } else {
                    NSWorkspace.shared.open(self.releasesPage)
                }
            }
        }
    }

    // MARK: updates (GitHub releases of this repo; UPDATE_CHECK="0" in the config
    // file turns the daily check off, Check for Updates… still works)
    //
    // Install downloads the release's .pkg, checks GitHub's SHA-256 of it and that
    // it is signed by a Developer ID Installer certificate of this app's own team,
    // and opens it in Installer. The package's scripts quit this app and start the
    // new version. The last check's result is kept in the app's defaults
    // (latestVersion, latestVersionChecked), where the problem report reads it.

    private let releasesAPI = URL(string: "https://api.github.com/repositories/1356037978/releases/latest")!   // by id: survives a rename
    private let releasesPage = URL(string: "https://github.com/nachum-shmilovitz-66/vpn-auto-login/releases")!
    // the repository's name until 1.0.6; GitHub's answer names it until the rename
    private let oldReleasesPage = URL(string: "https://github.com/nachum-shmilovitz-66/forti-auto-login/releases")!

    // page: the release's own page on GitHub (html_url), for "View on GitHub"
    private struct Release { let version: String, notes: String, pkgURL: URL, sha256: String?, page: URL }
    private struct UpdateError: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    private var update: Release?          // newer than this app, found by the last check
    private var updateBusy: String?       // menu title while a check or download is under way

    private var updateCheckOn: Bool { readConf()["UPDATE_CHECK"] != "0" }
    // for testing the updater: `defaults write com.nshmilovitz.fortiautologin FALUpdateTestAs 1.0.0`
    // makes it act as that version and stop before opening Installer
    private var testAs: String? { UserDefaults.standard.string(forKey: "FALUpdateTestAs") }
    private var currentVersion: String { testAs ?? appVersion }

    // "1.0.10" is newer than "1.0.9"; anything that is not dotted numbers is never newer
    private func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard let x = parts(a), let y = parts(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private func refreshUpdateItem() {
        if let busy = updateBusy {
            updateItem.title = busy
            updateItem.action = nil   // disabled by the menu
        } else {
            updateItem.title = update.map { "Install Update \($0.version)…" } ?? "Check for Updates…"
            updateItem.action = #selector(updatePicked)
        }
    }

    @objc private func updatePicked() {
        if let r = update, isNewer(r.version, than: currentVersion) { offerUpdate(r) } else { checkForUpdate(manual: true) }
    }

    private func maybeCheckForUpdate() {
        let next = UserDefaults.standard.double(forKey: "nextUpdateCheck")
        guard updateCheckOn, networkUp, updateBusy == nil, Date().timeIntervalSince1970 >= next else { return }
        checkForUpdate(manual: false)
    }

    private func checkForUpdate(manual: Bool) {
        updateBusy = "Checking for Updates…"
        refreshUpdateItem()
        var req = URLRequest(url: releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("VPN-Auto-Login/\(appVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let result = Result { try self.parseRelease(data, resp, err) }
            DispatchQueue.main.async { self.checkFinished(result, manual: manual) }
        }.resume()
    }

    private func parseRelease(_ data: Data?, _ resp: URLResponse?, _ err: Error?) throws -> Release {
        if let err = err { throw UpdateError(err.localizedDescription) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let data = data,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UpdateError("GitHub answered with HTTP status \(status).")
        }
        let tag = json["tag_name"] as? String ?? ""
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard version.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) != nil else {
            throw UpdateError("The latest release has no version tag (\"\(tag)\").")
        }
        // only this repository's own release downloads
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let pkg = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".pkg") == true }),
              let link = (pkg["browser_download_url"] as? String).flatMap({ URL(string: $0) }),
              link.scheme == "https", link.host == "github.com",
              [releasesPage, oldReleasesPage].contains(where: { link.path.hasPrefix($0.path + "/download/") }) else {
            throw UpdateError("Release \(tag) has no installer (.pkg) on GitHub.")
        }
        var sha: String?
        if let d = pkg["digest"] as? String, d.hasPrefix("sha256:") { sha = String(d.dropFirst(7)).lowercased() }
        return Release(version: version, notes: json["body"] as? String ?? "", pkgURL: link, sha256: sha,
                       page: AppDelegate.releasePage(json["html_url"] as? String, list: releasesPage, old: oldReleasesPage))
    }

    // the release page only when it is this repository's own; else the releases list
    // (tests/run-tests.sh extracts and runs this function)
    private static func releasePage(_ link: String?, list: URL, old: URL) -> URL {
        guard let p = link.flatMap({ URL(string: $0) }),
              p.scheme == "https", p.host == "github.com", p.user == nil, p.port == nil,
              [list, old].contains(where: { p.path.hasPrefix($0.path + "/tag/") }), !p.pathComponents.contains("..") else { return list }
        return p
    }

    private func checkFinished(_ result: Result<Release, Error>, manual: Bool) {
        updateBusy = nil
        let d = UserDefaults.standard
        switch result {
        case .failure(let e):
            d.set(Date().addingTimeInterval(3600).timeIntervalSince1970, forKey: "nextUpdateCheck")
            appLog("update: check failed: \(e.localizedDescription)")
            if manual { alert("Could not check for updates", e.localizedDescription) }
        case .success(let r):
            d.set(Date().addingTimeInterval(86400).timeIntervalSince1970, forKey: "nextUpdateCheck")
            d.set(r.version, forKey: "latestVersion")
            d.set(Date(), forKey: "latestVersionChecked")
            guard isNewer(r.version, than: currentVersion) else {
                update = nil
                appLog("update: \(currentVersion) is the latest version")
                if manual {
                    info("VPN Auto Login is up to date", "You have \(currentVersion)" + (r.version == currentVersion
                        ? ", the latest version." : "; the latest release on GitHub is \(r.version)."))
                }
                break
            }
            if !manual && d.string(forKey: "skippedVersion") == r.version {
                update = nil
                appLog("update: \(r.version) is available but was skipped")
                break
            }
            update = r
            if manual {
                refreshUpdateItem()
                offerUpdate(r)
            } else if d.string(forKey: "notifiedVersion") != r.version {
                // one notification per new version; the menu item stays until it is installed
                d.set(r.version, forKey: "notifiedVersion")
                appLog("update: \(r.version) is available (this is \(currentVersion))")
                notify("Version \(r.version) is available. Click here, or pick Install Update in the menu.",
                       kind: AppDelegate.updateKind)
            }
        }
        refreshUpdateItem()
    }

    // the release notes up to the install instructions, without Markdown markers
    private func releaseNotes(_ body: String) -> String {
        var lines: [String] = []
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("**Install") || line.hasPrefix("🤖") { break }
            lines.append(line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: #"^[-*] "#, with: "• ", options: .regularExpression)
                .replacingOccurrences(of: #"^#+ *"#, with: "", options: .regularExpression))
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 900 { text = String(text.prefix(900)) + "…" }
        return text
    }


    private func offerUpdate(_ r: Release) {
        // one offer at a time: the notification and the menu item both lead here,
        // and Popup shows an open one again
        let a = NSAlert()
        a.messageText = "VPN Auto Login \(r.version) is available"
        let notes = releaseNotes(r.notes)
        a.informativeText = "You have \(currentVersion).\n\n" + (notes.isEmpty ? "" : notes + "\n\n") +
            "Install downloads it from GitHub, checks that it is signed by the same developer as " +
            "this app, and opens the installer. Settings and permissions are kept."
        if let icon = NSApp.applicationIconImage { a.icon = icon }
        a.addButton(withTitle: "Install")
        a.addButton(withTitle: "Later")
        a.addButton(withTitle: "Skip This Version")
        a.addButton(withTitle: "View on GitHub")   // the release page: notes, files, earlier versions
        Popup.show(a) { [weak self] answer in
            guard let self = self else { return true }
            switch answer {
            case .alertFirstButtonReturn:
                self.downloadUpdate(r)
            case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
                self.appLog("update: opening the release page of \(r.version)")
                NSWorkspace.shared.open(r.page)
            case .alertThirdButtonReturn:
                UserDefaults.standard.set(r.version, forKey: "skippedVersion")
                self.update = nil
                self.appLog("update: skipping \(r.version)")
                self.refreshUpdateItem()
            default:
                break
            }
            return true
        }
    }

    private func downloadUpdate(_ r: Release) {
        guard let team = ownTeamID() else {
            // nothing to compare the installer's signature with
            appLog("update: this copy is not signed with a Developer ID; opening the releases page")
            NSWorkspace.shared.open(releasesPage)
            return
        }
        updateBusy = "Downloading \(r.version)…"
        refreshUpdateItem()
        appLog("update: downloading \(r.pkgURL.absoluteString)")
        URLSession.shared.downloadTask(with: URLRequest(url: r.pkgURL, timeoutInterval: 120)) { tmp, resp, err in
            let result = Result<URL, Error> {
                if let err = err { throw UpdateError(err.localizedDescription) }
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let tmp = tmp else { throw UpdateError("The download failed (HTTP status \(status)).") }
                // the temporary file is deleted when this handler returns, so move it now
                let fm = FileManager.default
                let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VPN Auto Login")
                try? fm.removeItem(at: dir)   // earlier downloads
                // private to this user (0700): nothing else may swap the package
                try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                let pkg = dir.appendingPathComponent("VPN Auto Login \(r.version).pkg")
                try fm.moveItem(at: tmp, to: pkg)
                do { try self.verifyPackage(pkg, r, team: team) } catch { try? fm.removeItem(at: pkg); throw error }
                return pkg
            }
            DispatchQueue.main.async { self.downloadFinished(result, r) }
        }.resume()
    }

    private func verifyPackage(_ pkg: URL, _ r: Release, team: String) throws {
        if let want = r.sha256 {
            let got = SHA256.hash(data: try Data(contentsOf: pkg)).map { String(format: "%02x", $0) }.joined()
            guard got == want else {
                throw UpdateError("The download does not match GitHub's checksum (SHA-256 \(got.prefix(12))…, expected \(want.prefix(12))…).")
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        p.arguments = ["--check-signature", pkg.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        // Status: signed by a developer certificate issued by Apple for distribution
        // ...
        //    1. Developer ID Installer: <name> (<team id>)
        let lines = out.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.terminationStatus == 0,
              lines.contains(where: { $0.hasPrefix("Status: signed by a developer certificate issued by Apple") }),
              let leaf = lines.first(where: { $0.hasPrefix("1. ") }),
              leaf.hasPrefix("1. Developer ID Installer: "), leaf.hasSuffix("(\(team))") else {
            throw UpdateError("The installer is not signed by this app's developer (team \(team)).\n\n" +
                              out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func downloadFinished(_ result: Result<URL, Error>, _ r: Release) {
        updateBusy = nil
        refreshUpdateItem()
        switch result {
        case .failure(let e):
            appLog("update: not installing \(r.version): \(e.localizedDescription.replacingOccurrences(of: "\n", with: " "))")
            let a = NSAlert()
            a.messageText = "Could not update to \(r.version)"
            a.informativeText = e.localizedDescription
            a.alertStyle = .warning
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Open Releases Page")
            let page = releasesPage
            Popup.show(a) {
                if $0 == .alertSecondButtonReturn { NSWorkspace.shared.open(page) }
                return true
            }
        case .success(let pkg):
            appLog("update: \(pkg.lastPathComponent) passed the checks (" +
                   (r.sha256 == nil ? "" : "SHA-256, ") + "Developer ID signature)")
            if testAs != nil {
                appLog("update: test mode (FALUpdateTestAs); not opening the installer")
                return
            }
            // check the very file again right before it is opened: another program
            // could have replaced it since the download was verified
            if let team = ownTeamID() {
                do { try verifyPackage(pkg, r, team: team) } catch {
                    try? FileManager.default.removeItem(at: pkg)
                    appLog("update: \(pkg.lastPathComponent) changed after it was checked; not opening it")
                    return
                }
            }
            appLog("update: opening the installer; it quits this app and starts \(r.version)")
            NSWorkspace.shared.open(pkg)
        }
    }

    // the Team ID this app is signed with; nil when ad-hoc signed
    private func ownTeamID() -> String? {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code = code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let s = staticCode,
              SecCodeCopySigningInformation(s, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private func info(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let icon = NSApp.applicationIconImage { a.icon = icon }
        Popup.show(a)
    }

    // MARK: problem report (zip built by lib/collect-report.sh, run as our child
    // so its permission probes see this app's grants, not Terminal's)

    @objc private func reportProblem() {
        let a = NSAlert()
        a.messageText = "Report a Problem"
        a.informativeText = "Creates a zip file with the log, the settings and checks of the " +
            "permissions, Chrome, FortiClient and Check Point that show why the auto-login failed. " +
            "Send it to whoever supports you.\n\n" +
            "It contains no codes, passwords or mail; email addresses are partly masked."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        field.placeholderString = "Optional: what happened, and roughly when"
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        a.accessoryView = field
        a.addButton(withTitle: "Create Report")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        Popup.show(a) { [weak self] in
            if $0 == .alertFirstButtonReturn { self?.collectReport(description: field.stringValue) }
            return true
        }
    }

    private func collectReport(description: String) {
        let collector = (scriptPath as NSString).deletingLastPathComponent + "/lib/collect-report.sh"
        guard FileManager.default.isReadableFile(atPath: collector) else {
            reportFinished(zip: nil, output: "Report script not found: \(collector)")
            return
        }
        // action nil = disabled by the menu, so a second report cannot start meanwhile
        reportItem.title = "Creating Report… (up to a minute)"
        reportItem.action = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [collector]
        p.environment = childEnvironment([
            "FAL_APP_VERSION": appVersion,
            "FAL_APP_PATH": Bundle.main.bundlePath,
            "FAL_AX_TRUSTED": AXIsProcessTrusted() ? "1" : "0",
            "FAL_WATCHER_RUNNING": (watcher?.isRunning ?? false) ? "1" : "0",
            "FAL_OPEN_AT_LOGIN": loginItemSupported ? (openAtLogin ? "1" : "0") : "",
            "FAL_DESCRIPTION": description,
        ])
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        DispatchQueue.global(qos: .userInitiated).async {
            var output = "", ok = false
            do {
                try p.run()
                // read until EOF before waiting, so a chatty script cannot fill the pipe and stall
                output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            } catch { output = "Failed to start the report script: \(error.localizedDescription)" }
            // the script prints the zip's path as its last line
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            let zip = ok && last.hasSuffix(".zip") && FileManager.default.fileExists(atPath: last) ? last : nil
            DispatchQueue.main.async { self.reportFinished(zip: zip, output: output) }
        }
    }

    private func reportFinished(zip: String?, output: String) {
        reportItem.title = "Report a Problem…"
        reportItem.action = #selector(reportProblem)
        let a = NSAlert()
        guard let zip = zip else {
            a.messageText = "Could not create the report"
            a.informativeText = output.split(separator: "\n").suffix(12).joined(separator: "\n")
            a.alertStyle = .warning
            Popup.show(a)
            return
        }
        a.messageText = "Report created"
        // collect-report.sh saves to Downloads, or next to the log if macOS refused access
        let folder = (zip as NSString).deletingLastPathComponent
        let downloads = NSString(string: "~/Downloads").expandingTildeInPath
        a.informativeText = (zip as NSString).lastPathComponent +
            (folder == downloads ? " is in your Downloads folder." : " is in \(folder).") +
            "\n\nAttach this file to an email or chat message to whoever supports you."
        a.addButton(withTitle: "Show in Finder")
        a.addButton(withTitle: "Done")
        Popup.show(a) {
            if $0 == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: zip)]) }
            return true
        }
    }

    // MARK: settings (~/.vpn-auto-login.conf, parsed by the script; never sourced)

    private func readConf() -> [String: String] {
        var out: [String: String] = [:]
        guard let text = try? String(contentsOfFile: confPath, encoding: .utf8) else { return out }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            out[parts[0].trimmingCharacters(in: .whitespaces)] =
                parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        return out
    }

    private func writeConf(_ values: [String: String]) {
        var lines = ["# written by VPN Auto Login Settings; read (not sourced) by vpn-auto-login.sh"]
        for key in ["GMAIL_ACCOUNT", "VPN_IP_PREFIX", "AUTO_RECONNECT", "UPDATE_CHECK"] {
            let v = (values[key] ?? "").trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "$", with: "")
            if !v.isEmpty { lines.append("\(key)=\"\(v)\"") }
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: confPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: confPath)
    }

    private func isValidEmail(_ s: String) -> Bool { SettingsRules.isEmail(s) }

    @objc private func showSettings() {
        // built again when Check Point was installed or removed meanwhile
        if settings?.hasCheckPoint != checkPoint.installed {
            settings?.window.close()
            settings = SettingsWindow(settingsHost())
        }
        let needsEmail = usesFortiClient && !isValidEmail(readConf()["GMAIL_ACCOUNT"] ?? "")
        settings?.show(firstTab: SettingsRules.firstTab(settings?.tabs.names ?? [],
            last: UserDefaults.standard.string(forKey: "settingsTab"), needsEmail: needsEmail))
    }

    private func settingsHost() -> SettingsHost {
        SettingsHost(
            values: { [weak self] in self?.settingsValues() ?? SettingsValues() },
            emailMayBeEmpty: { [weak self] in !(self?.usesFortiClient ?? true) },
            change: { [weak self] in self?.applySetting($0) },
            password: { [weak self] in self?.checkPointPassword() },
            openLog: { [weak self] in self?.openLog() },
            hasCheckPoint: checkPoint.installed, hasLoginItem: loginItemSupported)
    }

    private func settingsValues() -> SettingsValues {
        let conf = readConf()
        return SettingsValues(
            email: conf["GMAIL_ACCOUNT"] ?? "", prefix: conf["VPN_IP_PREFIX"] ?? "",
            forti: fortiChosen, checkPoint: checkPoint.chosen,
            fortiReconnect: autoReconnect, checkPointLogin: checkPoint.automatic,
            checkPointReconnect: checkPoint.reconnects, office: OfficeNetwork.place == .office,
            openAtLogin: openAtLogin, updates: updateCheckOn)
    }

    private func applySetting(_ c: SettingsChange) {
        func save(_ key: String, _ value: String) {
            var conf = readConf()
            conf[key] = value
            writeConf(conf)
        }
        switch c {
        case .email(let t): save("GMAIL_ACCOUNT", t); scriptRestart.settingChanged()
        case .prefix(let t): save("VPN_IP_PREFIX", t); scriptRestart.settingChanged()
        case .forti(let on):
            let filling = fillingCode
            fortiChosen = on
            if !on, filling { startWatcher() }   // stop typing into FortiClient now
        case .checkPoint(let on): checkPoint.chosen = on
        case .fortiReconnect(let on): save("AUTO_RECONNECT", on ? "1" : ""); autoReconnectChanged()
        case .checkPointLogin(let on): checkPoint.automatic = on
        case .checkPointReconnect(let on): checkPoint.reconnects = on
        case .office(let on): setOffice(on)
        case .openAtLogin(let on): changeOpenAtLogin(on)
        case .updates(let on): save("UPDATE_CHECK", on ? "" : "0")   // on unless turned off
        }
        restartScriptIfDue()
        refresh()
    }

    // the script is working on a FortiClient login right now
    private var fillingCode: Bool {
        guard watcher?.isRunning ?? false, let (line, age) = lastLogLine() else { return false }
        return age < 180 && (line.contains("token dialog detected") || line.contains("got code"))
    }

    private func restartScriptIfDue() {
        guard scriptRestart.due else { return }
        if scriptRestart.now(loginRunning: connectingTo != nil || dialogSeen != nil || fillingCode) { startWatcher() }
    }

    private func refresh() {
        var last = ""
        if let (line, _) = lastLogLine() {
            last = line
            if last.count > 20 { last = String(last.dropFirst(11)) }   // drop the date, keep HH:MM:SS
            if last.count > 90 { last = String(last.prefix(90)) + "…" }
        }
        let running = watcher?.isRunning ?? false
        let trusted = AXIsProcessTrusted()
        accessibilityItem.isHidden = trusted
        let hasEmail = isValidEmail(readConf()["GMAIL_ACCOUNT"] ?? "")
        // a watcher that hangs writes nothing more; don't show "Filling in" forever
        let busy = fortiChosen && fillingCode
        // a failed attempt stays the last log line until the next dialog appears
        let failed = fortiChosen && ["no AuthCode mail within", "failed to fill dialog", "code rejected",
                      "tunnel not up", "gave up: dialog closed", "cannot inspect windows"].contains { last.contains($0) }
        // short on purpose: the status sets the menu's width; the full line is in the tooltips
        statusLine.title = !trusted ? "Needs Accessibility permission"
            : usesFortiClient && !hasEmail ? "FortiClient: set your email in Settings"
            : !running ? "Stopped"
            : busy ? "FortiClient: filling in the code…"
            : failed ? "FortiClient: last login failed"
            : "Watching for VPN logins"
        statusLine.toolTip = last.isEmpty ? nil : last
        setIcon(active: busy || connectingTo != nil)
        statusItem.button?.toolTip = "VPN Auto Login" + (last.isEmpty ? "" : ": " + last)
    }

    private func setIcon(active: Bool) {
        let name = active ? "lock.shield.fill" : "lock.shield"
        if let img = NSImage(systemSymbolName: name, accessibilityDescription: "VPN Auto Login") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "VPN"
        }
    }
}

#if SNAPSHOT
// tests/snapshots.sh: draws the windows to PNG files and prints the menu, without
// starting the watcher or touching any setting
extension AppDelegate {
    func snapshot(to dir: String) {
        func save(_ v: NSView, _ name: String) {
            v.layoutSubtreeIfNeeded()
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        buildMenu()
        menuNeedsUpdate(statusItem.menu!)
        var known = false
        checkPoint.refreshStatus { self.showCheckPoint(); known = true }
        while !known { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        for i in statusItem.menu!.items where !i.isHidden {
            print(i.isSeparatorItem ? "----" : (i.state == .on ? "✓ " : "  ") + i.title)
        }
        var sample = SettingsValues(email: "first.last@example.com", fortiReconnect: true)
        func draw(_ dark: Bool, _ suffix: String) {
            let s = SettingsWindow(SettingsHost(values: { sample }, emailMayBeEmpty: { false }, change: { _ in }, password: {}, openLog: {}))
            s.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            s.read(fields: true)
            for t in s.tabs.names {
                s.tabs.select(t)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                if let v = s.window.contentView?.superview { save(v, "settings-" + t.replacingOccurrences(of: " ", with: "-").lowercased() + suffix) }
            }
        }
        draw(true, "-dark"); draw(false, "-light")
        sample.forti = false
        draw(true, "-no-forticlient")
        for (name, why) in [("offer", CheckPointLogin.Reason.offer), ("refused", .refused), ("paused", .paused), ("place", .menu)] {
            let a = why == .menu ? checkPoint.placeAlert() : checkPoint.passwordAlert(why).alert
            a.layout()
            if let v = a.window.contentView { v.wantsLayer = true; v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor; save(v, "alert-" + name) }
        }
    }
}
#endif

@main
enum Main {
    static func main() {
        #if SNAPSHOT
        _ = NSApplication.shared
        AppDelegate().snapshot(to: CommandLine.arguments[1])
        exit(0)
        #else
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
        #endif
    }
}
