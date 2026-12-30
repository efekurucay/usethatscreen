import AppKit
import ApplicationServices
#if NATIVE_TOUCH
import NativeTouchSupport
#endif
import UseThatScreenHost
import UseThatScreenProtocol
import Foundation
import Network
import ScreenCaptureKit

/// Menu bar app: lists Wi-Fi and USB clients, connects, shows the pairing code, and manages
/// permissions and pairings.
final class AppController: NSObject, NSMenuDelegate {
    private struct Active {
        let session: HostSession
        var title: String
        let path: String
        var state: SessionState
        var cleanup: (() -> Void)?
        /// The client's device_id, known before the handshake for devices seen earlier.
        var deviceID: String?
        var hardwareSerial: String?
        /// Has shown the desktop, not just a shared window.
        var wasStreaming = false
        /// Connects the same device another way once this session has ended.
        var next: (() -> Void)?
        /// Ended by the app itself, so not a wish to stay disconnected.
        var stoppedByApp = false
    }

    private let store = PairingStore()
    private let browser = BonjourBrowser()
    private let adb = Adb()
    private var usbMonitor: UsbMonitor?
    private var statusItem: NSStatusItem!
    private lazy var appIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    private var networkDevices: [NetworkDevice] = []
    private var usbDevices: [UsbDevice] = []
    /// Keyed by "usb:<serial>", "net:<service name>" or "ip:<host:port>".
    private var sessions: [String: Active] = [:]
    private var usbRetryAfter: [String: Date] = [:]
    private var pendingUSB: [String: UUID] = [:]
    private var connectionSuspensions = Set<String>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pairingAlert: (key: String, alert: NSAlert)?
    private var signalSources: [DispatchSourceSignal] = []
    private var sharedWindow: SCWindow?
    private var choosingWindow = false

    private var autoConnectUSB: Bool {
        get { UserDefaults.standard.object(forKey: "autoConnectUSB") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoConnectUSB") }
    }

    private var autoConnectWiFi: Bool {
        get { UserDefaults.standard.bool(forKey: "autoConnectWiFi") }
        set { UserDefaults.standard.set(newValue, forKey: "autoConnectWiFi") }
    }

    private var followCable: Bool {
        get { UserDefaults.standard.object(forKey: "followCable") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "followCable") }
    }

    private var links = LinkPolicy()
    private var retries = RetryDelay()
    /// Cables already asked for their addresses since they were plugged in.
    private var identified = Set<String>()
    /// Which client (device_id) runs on which device (hardware serial), learned from USB sessions.
    private var deviceIDs: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "deviceIDs") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "deviceIDs") }
    }

    private func deviceID(of d: UsbDevice) -> String? { d.hardwareSerial.flatMap { deviceIDs[$0] } }

    private var tabletGestures: Bool {
        get { UserDefaults.standard.bool(forKey: "tabletGestures") }
        set { UserDefaults.standard.set(newValue, forKey: "tabletGestures") }
    }

    private func profile(_ prefix: String) -> StreamProfile {
        StreamProfile(defaults: .standard, prefix: prefix, fallback: prefix == "wifi" ? .wifiDefault : .usbDefault)
    }

    private func applyProfiles() {
        let usb = profile("usb"), wifi = profile("wifi")
        for a in sessions.values { a.session.setProfiles(usb: usb, network: wifi) }
    }

    /// Encoding mode and refresh rate for one kind of connection. A running stream follows at once.
    private func profileMenu(_ title: String, prefix: String) -> NSMenuItem {
        let current = profile(prefix)
        let sub = NSMenu()
        func choice(_ name: String, _ on: Bool, _ key: String, _ value: Any) {
            let item = action(name) { [weak self] in
                UserDefaults.standard.set(value, forKey: "\(prefix).\(key)")
                self?.applyProfiles()
            }
            item.state = on ? .on : .off
            sub.addItem(item)
        }
        sub.addItem(header("Low-Latency Encoding"))
        let modes: [(String, StreamProfile.RateControl)] = [
            ("Automatic", .automatic), ("On", .lowLatency), ("Off", .standard), ("Off, Limit Bursts", .standardCapped)]
        for (name, mode) in modes { choice(name, current.rateControl == mode, "rateControl", mode.rawValue) }
        sub.addItem(header("Refresh Rate"))
        for fps in [0, 120, 90, 60] {
            choice(fps == 0 ? "As the Tablet Asks" : "Up to \(fps) Hz", current.maxFps == fps, "maxFps", fps)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    #if NATIVE_TOUCH
    private let nativeTouch = NativeTouchMenu()
    #endif

    func start() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        let notifications = NSWorkspace.shared.notificationCenter
        for (pause, resume, reason) in [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "system sleep"),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, "display sleep"),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, "inactive session"),
        ] {
            workspaceObservers.append(notifications.addObserver(forName: pause, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.connectionSuspensions.insert(reason)
                self.pendingUSB.removeAll()
                Log.info("pausing USB connections: \(reason)")
                for (key, active) in self.sessions where key.hasPrefix("usb:") {
                    self.sessions[key]?.stoppedByApp = true
                    active.session.stop()
                }
            })
            workspaceObservers.append(notifications.addObserver(forName: resume, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.connectionSuspensions.remove(reason)
                self.usbRetryAfter.removeAll()
                Log.info("resuming USB connections after \(reason)")
                self.autoConnect()
            })
        }

        browser.onChange = { [weak self] devices in
            guard let self else { return }
            // A client just opened, and may be one adb reaches over Wi-Fi: try those again now.
            if !Set(devices.map(\.name)).subtracting(self.networkDevices.map(\.name)).isEmpty {
                for d in self.usbDevices where d.isWireless {
                    self.retries.reset(d.serial)
                    self.usbRetryAfter[d.serial] = nil
                }
            }
            self.networkDevices = devices
            self.autoConnect()
        }
        browser.start()
        if let adb {
            let monitor = UsbMonitor(adb: adb)
            monitor.onChange = { [weak self] devices in
                guard let self else { return }
                let plugged = devices.filter { d in !d.isWireless && !self.usbDevices.contains { !$0.isWireless && $0.serial == d.serial } }
                self.usbDevices = devices
                for d in plugged {
                    self.identified.remove(d.serial)
                    if let id = self.deviceID(of: d) { self.links.resume(id) }
                }
                // A device plugged in while it streams through wireless debugging moves to the cable.
                for (key, a) in self.sessions where a.path == Self.wirelessPath && !devices.contains(where: { "usb:\($0.serial)" == key }) {
                    Log.info("leaving wireless debugging: the device is attached by cable or gone")
                    self.sessions[key]?.stoppedByApp = true
                    if let id = a.deviceID { self.links.dropped(id, wasStreaming: a.wasStreaming, now: CACurrentMediaTime()) }
                    a.session.stop()
                }
                self.autoConnect()
            }
            monitor.start()
            usbMonitor = monitor
        }
        // Retry devices whose client was not listening yet.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.autoConnect() }
        // Quit cleanly (BYE to every client) on SIGINT / SIGTERM, e.g. logout or `killall`.
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.quit() }
            src.resume()
            signalSources.append(src)
        }
        Log.info("Use That Screen host running; adb: \(adb?.path ?? "not found")")
    }

    // MARK: - Connecting

    private func autoConnect() {
        guard connectionSuspensions.isEmpty, sharedWindow == nil, !choosingWindow else { return }
        if autoConnectUSB {
            if followCable { usbDevices.filter { !$0.isWireless }.forEach(moveToCable) }
            for d in usbDevices where sessions["usb:\(d.serial)"] == nil {
                if let t = usbRetryAfter[d.serial], t > Date() { continue }
                // One client takes one session: leave alone a device already connected another way.
                if let id = deviceID(of: d), links.isPaused(id) || sessions.values.contains(where: { $0.deviceID == id }) { continue }
                connectUSB(d, automatic: true)
            }
        }
        connectWiFi()
    }

    private func connectWiFi() {
        guard followCable || autoConnectWiFi else { return }
        let paired = networkDevices.filter { $0.deviceID.flatMap { Data(hex: $0) }.flatMap { store.secret(for: $0) } != nil }
        // Without automatic USB nothing else would connect an attached device.
        let attached = autoConnectUSB ? Set(usbDevices.compactMap(deviceID(of:))) : []
        let ids = links.wifiTargets(visible: paired.compactMap(\.deviceID), active: Set(sessions.values.compactMap(\.deviceID)),
                                    attached: attached, followCable: followCable, always: autoConnectWiFi, now: CACurrentMediaTime())
        var remaining = Set(ids)
        for d in paired {
            guard let id = d.deviceID, remaining.remove(id) != nil else { continue }
            Log.info("picking up a paired device over Wi-Fi")
            begin(key: "net:\(d.name)", title: d.name, endpoint: d.endpoint, deviceID: d.deviceID)
        }
    }

    /// The cable comes first: a device attached by one leaves its Wi-Fi stream.
    private func moveToCable(_ d: UsbDevice) {
        guard let id = deviceID(of: d) else { return identify(d) }
        for (key, a) in sessions where !key.hasPrefix("usb:") && a.deviceID == id && a.wasStreaming && a.next == nil {
            Log.info("moving from Wi-Fi to the cable")
            sessions[key]?.next = { [weak self] in
                guard let self, self.followCable, !self.links.isPaused(id) else { return }
                self.connectUSB(d, automatic: true)
            }
            a.session.stop()
        }
    }

    /// Finds out whether a device never connected by cable is one streaming over Wi-Fi, by its address.
    private func identify(_ d: UsbDevice) {
        guard let adb, let serial = d.hardwareSerial,
              sessions.contains(where: { !$0.key.hasPrefix("usb:") && $0.value.wasStreaming }),
              identified.insert(d.serial).inserted else { return }
        DispatchQueue.global().async {
            let addresses = adb.addresses(serial: d.serial)
            DispatchQueue.main.async {
                let match = self.sessions.first { !$0.key.hasPrefix("usb:") && $0.value.session.remoteAddress.map(addresses.contains) == true }
                guard let id = match?.value.deviceID else { return }
                self.deviceIDs[serial] = id
                self.autoConnect()
            }
        }
    }

    /// Connects a device picked in the menu, first ending the session it already has: a client takes one at a time.
    private func choose(_ id: String?, _ connect: @escaping () -> Void) {
        guard let id else { return connect() }
        links.resume(id)
        guard let key = sessions.first(where: { $0.value.deviceID == id })?.key else { return connect() }
        sessions[key]?.next = connect
        sessions[key]?.session.stop()
    }

    private func disconnect(_ key: String) {
        guard let a = sessions[key] else { return }
        sessions[key]?.next = nil
        if let id = a.deviceID { links.endedOnPurpose(id) }
        a.session.stop()
    }

    private func connectUSB(_ device: UsbDevice, automatic: Bool = false) {
        guard let adb else { return }
        let key = "usb:\(device.serial)"
        guard connectionSuspensions.isEmpty, sessions[key] == nil, pendingUSB[key] == nil else { return }
        let attempt = UUID()
        pendingUSB[key] = attempt
        DispatchQueue.global().async {
            guard adb.isResponsive(serial: device.serial),
                  let port = adb.forward(serial: device.serial) else {
                DispatchQueue.main.async {
                    guard self.pendingUSB[key] == attempt else { return }
                    self.pendingUSB[key] = nil
                    let delay = device.isWireless ? self.retries.delay(afterFailing: device.serial) : 5
                    self.usbRetryAfter[device.serial] = Date().addingTimeInterval(delay)
                }
                return
            }
            DispatchQueue.main.async {
                let removeForward = {
                    DispatchQueue.global().async { adb.removeForward(serial: device.serial, localPort: port) }
                }
                let current = self.pendingUSB[key] == attempt
                if current { self.pendingUSB[key] = nil }
                guard current, self.connectionSuspensions.isEmpty, self.sessions[key] == nil,
                      !automatic || (self.autoConnectUSB && self.sharedWindow == nil && !self.choosingWindow) else {
                    removeForward()
                    return
                }
                let ep = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
                self.begin(key: key, title: device.model ?? device.serial, endpoint: ep,
                           path: device.isWireless ? Self.wirelessPath : "cable", deviceID: self.deviceID(of: device),
                           hardwareSerial: device.hardwareSerial, cleanup: removeForward)
            }
        }
    }

    private static let wirelessPath = "Wi-Fi debugging"

    private func begin(key: String, title: String, endpoint: NWEndpoint, path: String = "Wi-Fi", deviceID: String? = nil,
                       hardwareSerial: String? = nil, cleanup: (() -> Void)? = nil) {
        guard sessions[key] == nil else { return }
        var options = SessionOptions(window: sharedWindow)
        options.tabletGestures = tabletGestures
        #if NATIVE_TOUCH
        options.touchScreen = nativeTouch.touch
        #endif
        options.usbProfile = profile("usb")
        options.networkProfile = profile("wifi")
        options.wirelessADB = path == Self.wirelessPath
        Log.info("connecting by \(path)")
        let s = HostSession(endpoint: endpoint, store: store, options: options)
        sessions[key] = Active(session: s, title: title, path: path, state: .connecting, cleanup: cleanup,
                               deviceID: deviceID, hardwareSerial: hardwareSerial)
        // `sessions` keeps the session; its own callback must not, or it is never freed.
        s.onStateChange = { [weak self, weak s] state in
            guard let s else { return }
            self?.update(key: key, session: s, state: state)
        }
        s.onConfirmCode = { [weak self] code, reply in self?.confirm(key: key, code: code, reply: reply) }
        s.start()
    }

    private func update(key: String, session: HostSession, state: SessionState) {
        guard var a = sessions[key], a.session === session else { return }
        if let name = session.deviceName { a.title = name }
        if let id = session.deviceID { a.deviceID = id }
        a.state = state
        if case .streaming = state, a.path == Self.wirelessPath {
            retries.reset(String(key.dropFirst(4)))
        }
        if case .streaming(let info) = state, !info.viewOnly {
            a.wasStreaming = true
            if let id = a.deviceID {
                links.streaming(id)
                if let serial = a.hardwareSerial, deviceIDs[serial] != id { deviceIDs[serial] = id }
            }
        }
        sessions[key] = a
        if case .closed(let error) = state {
            if let p = pairingAlert, p.key == key {
                NSApp.abortModal()
                pairingAlert = nil
            }
            a.cleanup?()
            sessions[key] = nil
            if key.hasPrefix("usb:") {
                // Wait before reconnecting an attached device that refused or dropped the session.
                let serial = String(key.dropFirst(4))
                let delay = error == nil ? 15 : a.path == Self.wirelessPath ? retries.delay(afterFailing: serial) : 5
                usbRetryAfter[serial] = Date().addingTimeInterval(delay)
            }
            if let next = a.next {
                // The client needs a moment to be free again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next() }
            } else if let id = a.deviceID, !a.stoppedByApp {
                if error != nil {
                    links.dropped(id, wasStreaming: a.wasStreaming, now: CACurrentMediaTime())
                } else if a.wasStreaming {
                    links.endedOnPurpose(id)  // ended on the tablet
                }
            }
        }
        refreshIcon()
        #if NATIVE_TOUCH
        nativeTouch.update(isStreaming: sessions.values.contains {
            if case .streaming(let i) = $0.state { return !i.viewOnly } else { return false }
        })
        #endif
    }

    private func confirm(key: String, code: String, reply: @escaping (Bool) -> Void) {
        let name = sessions[key]?.session.deviceName ?? sessions[key]?.title ?? "the device"
        let grouped = "\(code.prefix(3)) \(code.suffix(3))"
        let alert = NSAlert()
        alert.messageText = "Pair with \(name)?"
        alert.informativeText = "Check that \(name) shows this code:\n\n\(grouped)"
        alert.addButton(withTitle: "Codes Match")
        alert.addButton(withTitle: "Cancel")
        pairingAlert = (key, alert)
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        pairingAlert = nil
        reply(response == .alertFirstButtonReturn)
    }

    private func refreshIcon() {
        let streaming = sessions.values.contains { if case .streaming = $0.state { return true } else { return false } }
        guard let appIcon else {
            statusItem.button?.image = NSImage(
                systemSymbolName: streaming ? "rectangle.on.rectangle.circle.fill" : "rectangle.on.rectangle",
                accessibilityDescription: "Use That Screen")
            return
        }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            appIcon.draw(in: bounds)
            if streaming {
                NSColor.windowBackgroundColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 11, y: 0, width: 7, height: 7)).fill()
                NSColor.systemGreen.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5)).fill()
            }
            return true
        }
        image.accessibilityDescription = "Use That Screen"
        statusItem.button?.image = image
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !sessions.isEmpty {
            menu.addItem(header("Connected"))
            for (key, a) in sessions.sorted(by: { $0.key < $1.key }) {
                let item = NSMenuItem(title: "\(a.title) — \(describe(a.state)), \(a.path)", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.addItem(action("Disconnect") { [weak self] in self?.disconnect(key) })
                item.submenu = sub
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        menu.addItem(header("Wi-Fi"))
        if networkDevices.isEmpty { menu.addItem(disabled("No devices found")) }
        for d in networkDevices {
            let key = "net:\(d.name)"
            let paired = d.deviceID.flatMap { Data(hex: $0) }.flatMap { store.secret(for: $0) } != nil
            // The cable would take it back at once.
            let onCable = autoConnectUSB && followCable && usbDevices.contains { !$0.isWireless && deviceID(of: $0) == d.deviceID }
            let item = action(d.name + (onCable ? " (uses the cable)" : paired ? "" : " (not paired)")) { [weak self] in
                self?.choose(d.deviceID) {
                    self?.begin(key: key, title: d.name, endpoint: d.endpoint, deviceID: d.deviceID)
                }
            }
            item.state = sessions[key] != nil ? .on : .off
            item.isEnabled = sessions[key] == nil && !onCable
            menu.addItem(item)
        }

        menu.addItem(header("USB"))
        if adb == nil {
            menu.addItem(disabled("USB needs Android Platform-Tools (adb)"))
        } else if usbDevices.isEmpty {
            menu.addItem(disabled("Unlock device and allow USB debugging"))
        }
        for d in usbDevices {
            let key = "usb:\(d.serial)"
            let item = action((d.model ?? d.serial) + (d.isWireless ? " (Wi-Fi debugging)" : "")) { [weak self] in
                self?.usbRetryAfter[d.serial] = nil
                self?.choose(self?.deviceID(of: d)) { self?.connectUSB(d) }
            }
            item.state = sessions[key] != nil ? .on : .off
            item.isEnabled = sessions[key] == nil
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(action("Connect to Address…") { [weak self] in self?.askAddress() })
        menu.addItem(action("Share a Window…") { [weak self] in self?.chooseWindow() })
        if let sharedWindow {
            menu.addItem(disabled("Next connection: \(windowName(sharedWindow)) (view only)"))
            menu.addItem(action("Use Desktop Mode for New Connections") { [weak self] in self?.sharedWindow = nil })
        }
        let auto = action("Connect USB Devices Automatically") { [weak self] in
            guard let self, self.sharedWindow == nil else { return }
            self.autoConnectUSB.toggle()
            self.autoConnect()
        }
        auto.state = autoConnectUSB ? .on : .off
        auto.isEnabled = sharedWindow == nil
        menu.addItem(auto)
        let wifi = action("Connect Paired Wi-Fi Devices Automatically") { [weak self] in
            self?.autoConnectWiFi.toggle()
            self?.autoConnect()
        }
        wifi.state = autoConnectWiFi ? .on : .off
        wifi.isEnabled = sharedWindow == nil
        menu.addItem(wifi)
        let follow = action("Switch Between Cable and Wi-Fi Automatically") { [weak self] in
            self?.followCable.toggle()
            self?.autoConnect()
        }
        follow.state = followCable ? .on : .off
        follow.isEnabled = sharedWindow == nil
        menu.addItem(follow)
        let gestures = action("Tablet Gestures for New Connections") { [weak self] in self?.tabletGestures.toggle() }
        gestures.state = tabletGestures ? .on : .off
        menu.addItem(gestures)
        menu.addItem(.separator())
        menu.addItem(profileMenu("USB Profile", prefix: "usb"))
        menu.addItem(profileMenu("Wi-Fi Profile", prefix: "wifi"))
        #if NATIVE_TOUCH
        menu.addItem(.separator())
        let native = action("Native Touch (Experimental)") { [weak self] in self?.nativeTouch.toggle() }
        native.isEnabled = NativeTouch.isSupported
        native.state = nativeTouch.enabled ? .on : .off
        menu.addItem(native)
        if nativeTouch.enabled || !NativeTouch.isSupported { menu.addItem(disabled(nativeTouch.status)) }
        if nativeTouch.canAskAgain {
            menu.addItem(action("Ask Again for Native Touch") { [weak self] in self?.nativeTouch.touch.connect() })
        }
        #endif

        if !CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted() {
            menu.addItem(.separator())
            if !CGPreflightScreenCaptureAccess() {
                menu.addItem(action("Allow Screen Recording…") { _ = CGRequestScreenCaptureAccess() })
            }
            if !AXIsProcessTrusted() {
                menu.addItem(action("Allow Accessibility (touch, pen, keys)…") {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(opts)
                })
            }
        }

        let paired = store.devices
        if !paired.isEmpty {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Paired Devices", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (id, d) in paired.sorted(by: { $0.value.name < $1.value.name }) {
                sub.addItem(action("Forget \(d.name)") { [weak self] in
                    if let data = Data(hex: id) { self?.store.forget(deviceID: data) }
                })
            }
            sub.addItem(.separator())
            sub.addItem(action("Forget All") { [weak self] in self?.store.forgetAll() })
            item.submenu = sub
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(action("Setup & Troubleshooting…") {
            NSWorkspace.shared.open(URL(string: "https://usethatscreen.com/#setup")!)
        })
        menu.addItem(action("Quit Use That Screen") { [weak self] in self?.quit() })
    }

    private func describe(_ s: SessionState) -> String {
        switch s {
        case .connecting: return "connecting"
        case .handshaking: return "authenticating"
        case .confirmingCode(let c): return "pairing code \(c)"
        case .streaming(let i):
            let mode = i.viewOnly ? ", window (view only)" : i.mirroring ? ", mirroring" : ""
            return "\(i.width)×\(i.height) \(i.refreshHz) Hz \(i.codec == .hevc ? "HEVC" : "H.264")\(mode)"
        case .closed: return "closed"
        }
    }

    private func windowName(_ window: SCWindow) -> String {
        let app = window.owningApplication?.applicationName ?? "Window"
        guard let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return app
        }
        return "\(app) — \(title)"
    }

    private func chooseWindow() {
        guard !choosingWindow else { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            return
        }
        choosingWindow = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.choosingWindow = false }
                let windows = (content?.windows ?? []).filter {
                    $0.windowLayer == 0 && $0.owningApplication != nil &&
                        $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier &&
                        $0.frame.width >= 2 && $0.frame.height >= 2
                }
                let alert = NSAlert()
                NSApp.activate(ignoringOtherApps: true)
                guard !windows.isEmpty else {
                    alert.messageText = "No Shareable Windows"
                    alert.informativeText = error?.localizedDescription ?? "Open a window and try again."
                    alert.runModal()
                    return
                }
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28), pullsDown: false)
                picker.addItems(withTitles: windows.map(self.windowName))
                alert.messageText = "Share a Window"
                alert.informativeText = "New manual connections will show this window without controls, audio or clipboard. Existing connections keep their source."
                alert.accessoryView = picker
                alert.addButton(withTitle: "Select Window")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn, windows.indices.contains(picker.indexOfSelectedItem) {
                    self.sharedWindow = windows[picker.indexOfSelectedItem]
                }
            }
        }
    }

    private func askAddress() {
        let alert = NSAlert()
        alert.messageText = "Connect to Address"
        alert.informativeText = "IP address or host name of the device running Use That Screen (port 47820 unless given)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "192.168.1.20"
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        begin(key: "ip:\(text)", title: text, endpoint: endpoint(text))
    }

    private func quit() {
        let active = sessions.values.map(\.session)
        active.forEach { $0.stop(reason: .shutdown) }
        #if NATIVE_TOUCH
        nativeTouch.touch.disconnect()
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + (active.isEmpty ? 0 : 0.5)) { NSApp.terminate(nil) }
    }

    // MARK: - Menu helpers

    private var actions: [ClosureAction] = []

    private func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let target = ClosureAction(run)
        actions.append(target)
        if actions.count > 200 { actions.removeFirst(actions.count - 200) }
        let item = NSMenuItem(title: title, action: #selector(ClosureAction.invoke), keyEquivalent: "")
        item.target = target
        return item
    }

    private func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        return disabled(title)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

private final class ClosureAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func invoke() { run() }
}
