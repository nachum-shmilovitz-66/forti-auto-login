// The Settings window: tabs in the toolbar, as in other Mac apps, and every change takes
// effect at once. It only shows values and reports changes; AppDelegate applies them.
import AppKit

struct SettingsHost {
    var values: () -> SettingsValues
    var emailMayBeEmpty: () -> Bool
    var change: (SettingsChange) -> Void
    var password: () -> Void
    var openLog: () -> Void
    var hasCheckPoint = true     // Check Point is installed on this Mac
    var hasLoginItem = true      // macOS 13 and later
}

final class SettingsWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    let hasCheckPoint: Bool
    let tabs: SettingsTabs
    private let host: SettingsHost
    private var shown = SettingsValues()

    let email = NSTextField(), prefix = NSTextField()
    let emailError = SettingsWindow.note("", .systemRed), prefixError = SettingsWindow.note("", .systemRed)
    let choiceError = SettingsWindow.note("", .systemRed)
    let forti = NSButton(checkboxWithTitle: "FortiClient", target: nil, action: nil)
    let checkPoint = NSButton(checkboxWithTitle: "Check Point", target: nil, action: nil)
    let fortiReconnect = NSButton(checkboxWithTitle: "Reconnect when the VPN drops", target: nil, action: nil)
    let checkPointLogin = NSButton(checkboxWithTitle: "Log in automatically", target: nil, action: nil)
    let checkPointReconnect = NSButton(checkboxWithTitle: "Reconnect when the VPN drops", target: nil, action: nil)
    let office = NSButton(checkboxWithTitle: "This network is the office", target: nil, action: nil)
    let openAtLogin = NSButton(checkboxWithTitle: "Open at login", target: nil, action: nil)
    let updates = NSButton(checkboxWithTitle: "Check for updates once a day", target: nil, action: nil)
    let password = NSButton(title: "Password…", target: nil, action: nil)
    let log = NSButton(title: "Open Log", target: nil, action: nil)
    private let fortiOff = SettingsWindow.note("FortiClient is turned off in General.", .secondaryLabelColor)
    private let checkPointOff = SettingsWindow.note("Check Point is turned off in General.", .secondaryLabelColor)

    private static let labelWidth: CGFloat = 130, fieldWidth: CGFloat = 320

    init(_ host: SettingsHost) {
        self.host = host
        hasCheckPoint = host.hasCheckPoint
        tabs = SettingsTabs()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 200),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        for (b, action) in [(forti, #selector(vpnChosen(_:))), (checkPoint, #selector(vpnChosen(_:))),
                            (fortiReconnect, #selector(boxChanged(_:))), (checkPointLogin, #selector(boxChanged(_:))),
                            (checkPointReconnect, #selector(boxChanged(_:))), (office, #selector(boxChanged(_:))),
                            (openAtLogin, #selector(boxChanged(_:))), (updates, #selector(boxChanged(_:))),
                            (password, #selector(passwordPressed)), (log, #selector(logPressed))] {
            b.target = self
            b.action = action
        }
        for f in [email, prefix] {
            f.delegate = self
            f.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        }
        email.placeholderString = "first.last@example.com"
        prefix.placeholderString = "optional, e.g. 10.0."
        for b in [forti, checkPoint] {
            b.toolTip = "Off: this app leaves it alone and takes it out of the menu. The VPN app itself is not changed."
        }
        fortiReconnect.toolTip = "Not after you disconnect, and only while you are logged in with the screen unlocked."
        checkPointReconnect.toolTip = "Once per drop, because you approve each login on your phone. Not after you disconnect, and not at the office."
        office.toolTip = "Ticked by itself at the office. Your own choice for a network is remembered."
        openAtLogin.toolTip = "Starts VPN Auto Login when you log in, so it works after a restart."

        var general: [[NSView]] = []
        if hasCheckPoint {
            general += [[label("VPN apps:"), forti], [none, checkPoint], [none, choiceError]]
        }
        if host.hasLoginItem { general.append([label("VPN Auto Login:"), openAtLogin]) }
        general += [[host.hasLoginItem ? none : label("VPN Auto Login:"), updates], [label("Log:"), log]]
        tabs.add("General", "gearshape", general)
        tabs.add("FortiClient", "envelope.badge.shield.half.filled", [
            [none, fortiOff],
            [label("Email address:"), email], [none, emailError],
            [none, Self.note("The Google account that receives the FortiClient AuthCode mail. Chrome must be signed in to it.", .secondaryLabelColor)],
            [label("VPN IP prefix:"), prefix], [none, prefixError],
            [none, Self.note("Leave it empty to accept any FortiClient connection.", .secondaryLabelColor)],
            [label("Connection:"), fortiReconnect]])
        if hasCheckPoint {
            tabs.add("Check Point", "lock.shield", [
                [none, checkPointOff],
                [label("Login:"), checkPointLogin], [none, password],
                [none, Self.note("Fills in the saved password when Check Point's login dialog opens; you approve on your phone.", .secondaryLabelColor)],
                [label("Connection:"), checkPointReconnect],
                [label("Network:"), office],
                [none, Self.note("Nothing is filled in at the office, which a company Mac recognizes by itself.", .secondaryLabelColor)]])
        }
        window.isReleasedWhenClosed = false
        window.contentViewController = tabs
        window.toolbarStyle = .preference
        window.autorecalculatesKeyViewLoop = true
        window.delegate = self
        tabs.fit()
    }

    // MARK: showing

    func show(firstTab: String) {
        if !window.isVisible {
            read(fields: true)
            tabs.select(firstTab)
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if firstTab == "FortiClient", email.isEnabled { window.makeFirstResponder(email) }
    }

    // `fields`: also put the saved texts back, dropping what was typed and not accepted
    func read(fields: Bool) {
        shown = host.values()
        if fields {
            email.stringValue = shown.email
            prefix.stringValue = shown.prefix
            for e in [emailError, prefixError] { say("", in: e) }
        }
        say("", in: choiceError)
        for (b, on) in [(forti, shown.forti), (checkPoint, shown.checkPoint), (fortiReconnect, shown.fortiReconnect),
                        (checkPointLogin, shown.checkPointLogin), (checkPointReconnect, shown.checkPointReconnect),
                        (office, shown.office), (openAtLogin, shown.openAtLogin), (updates, shown.updates)] {
            b.state = on ? .on : .off
        }
        for c in [email, prefix, fortiReconnect] as [NSControl] { c.isEnabled = shown.forti }
        for c in [checkPointLogin, checkPointReconnect, office, password] { c.isEnabled = shown.checkPoint }
        tabs.hide(fortiOff, shown.forti)
        tabs.hide(checkPointOff, shown.checkPoint)
        tabs.fit()
    }

    private func say(_ text: String, in note: NSTextField) {
        note.stringValue = text
        tabs.hide(note, text.isEmpty)
    }

    // MARK: changes

    private func apply(_ c: SettingsChange) {
        host.change(c)
        read(fields: false)   // what is true now, which may differ: macOS can refuse Open at login
    }

    @objc private func vpnChosen(_ b: NSButton) {
        guard forti.state == .on || checkPoint.state == .on else {
            b.state = .on
            say("Choose at least one VPN app.", in: choiceError)
            tabs.fit()
            NSSound.beep()
            return
        }
        apply(b === forti ? .forti(b.state == .on) : .checkPoint(b.state == .on))
    }

    @objc private func boxChanged(_ b: NSButton) {
        let on = b.state == .on
        switch b {
        case fortiReconnect: apply(.fortiReconnect(on))
        case checkPointLogin: apply(.checkPointLogin(on))
        case checkPointReconnect: apply(.checkPointReconnect(on))
        case office: apply(.office(on))
        case openAtLogin: apply(.openAtLogin(on))
        default: apply(.updates(on))
        }
    }

    @objc private func passwordPressed() { host.password() }
    @objc private func logPressed() { host.openLog() }

    // Return, Tab, or a click into another field
    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        accept(f, complain: true)
    }

    private func accept(_ f: NSTextField, complain: Bool) {
        guard f.isEnabled else { return }
        let isEmail = f === email
        let entry = isEmail ? SettingsRules.email(f.stringValue, saved: shown.email, mayBeEmpty: host.emailMayBeEmpty())
                            : SettingsRules.prefix(f.stringValue, saved: shown.prefix)
        let error = isEmail ? emailError : prefixError
        switch entry {
        case .unchanged: say("", in: error)
        case .save(let t):
            say("", in: error)
            apply(isEmail ? .email(t) : .prefix(t))
        case .wrong(let why):
            guard complain else { return }
            say(why, in: error)
            NSSound.beep()
        }
        tabs.fit()
    }

    // A text that is being typed counts too when it is valid: another app is in front now,
    // perhaps to connect. One that is not valid yet can wait.
    func windowDidResignKey(_ n: Notification) {
        for f in [email, prefix] where f.currentEditor() != nil { accept(f, complain: false) }
    }

    func windowDidBecomeKey(_ n: Notification) { read(fields: false) }   // may have changed in System Settings

    func finishEditing() { if window.isVisible { window.makeFirstResponder(nil) } }

    func windowShouldClose(_ w: NSWindow) -> Bool { finishEditing(); return true }

    // MARK: building

    private var none: NSView { NSGridCell.emptyContentView }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
        return l
    }

    private static func note(_ text: String, _ color: NSColor) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: text)
        t.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        t.textColor = color
        t.isSelectable = false   // not a stop for the Tab key
        t.preferredMaxLayoutWidth = fieldWidth
        t.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        return t
    }
}

// The tabs; the window takes the height of the one that is open
final class SettingsTabs: NSTabViewController {
    private static let width: CGFloat = 508   // the same for every tab: label, gap, field, margins
    private var grids: [NSGridView] = []
    var names: [String] { tabViewItems.map { $0.label } }

    init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = true
    }
    required init?(coder: NSCoder) { nil }

    func add(_ name: String, _ symbol: String, _ rows: [[NSView]]) {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        // more room above each row that starts with a label
        for (i, r) in rows.enumerated() where i > 0 && r[0] is NSTextField { grid.row(at: i).topPadding = 8 }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let page = NSView()
        page.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: page.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -20)])
        let c = NSViewController()
        c.view = page
        c.title = name
        let item = NSTabViewItem(viewController: c)
        item.label = name
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            ?? NSImage(systemSymbolName: "shield", accessibilityDescription: name)
        grids.append(grid)
        addTabViewItem(item)
    }

    func select(_ name: String) {
        if let i = names.firstIndex(of: name) { selectedTabViewItemIndex = i }
    }

    func hide(_ v: NSView, _ hidden: Bool) {
        for g in grids { if let r = g.cell(for: v)?.row, r.isHidden != hidden { r.isHidden = hidden } }
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        fit()
        if let w = view.window, w.isVisible, let name = item?.label { UserDefaults.standard.set(name, forKey: "settingsTab") }
    }

    // the top edge stays where it is
    func fit() {
        guard let w = view.window, grids.indices.contains(selectedTabViewItemIndex) else { return }
        let grid = grids[selectedTabViewItemIndex]
        w.title = names[selectedTabViewItemIndex]
        grid.layoutSubtreeIfNeeded()
        let size = grid.fittingSize
        var f = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: size.height + 42))
        f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)
        if f != w.frame { w.setFrame(f, display: true, animate: false) }
    }
}
