// CoffeeCup: menu bar keep-awake that also works with the lid closed on battery.
//
// Lid-closed mode flips `pmset -a disablesleep 1`, which needs root. If a sudoers
// rule for exactly that command exists, it runs silently via `sudo -n`; otherwise
// macOS shows its standard admin password dialog.

import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement

let pmset = "/usr/bin/pmset"

// MARK: - Icon

func cupImage(full: Bool) -> NSImage {
    let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
        NSColor.black.set()

        // Saucer
        NSBezierPath(roundedRect: NSRect(x: 1.5, y: 0.5, width: 15, height: 1.6), xRadius: 0.8, yRadius: 0.8).fill()

        // Cup body: slightly tapered, rounded bottom
        let body = NSBezierPath()
        body.move(to: NSPoint(x: 3, y: 10))
        body.line(to: NSPoint(x: 15, y: 10))
        body.line(to: NSPoint(x: 14, y: 4.5))
        body.curve(to: NSPoint(x: 11.5, y: 2.6), controlPoint1: NSPoint(x: 13.7, y: 3.2), controlPoint2: NSPoint(x: 12.8, y: 2.6))
        body.line(to: NSPoint(x: 6.5, y: 2.6))
        body.curve(to: NSPoint(x: 4, y: 4.5), controlPoint1: NSPoint(x: 5.2, y: 2.6), controlPoint2: NSPoint(x: 4.3, y: 3.2))
        body.close()
        body.lineWidth = 1.3
        if full { body.fill() } else { body.stroke() }

        // Handle
        let handle = NSBezierPath()
        handle.appendArc(withCenter: NSPoint(x: 15, y: 7), radius: 2.3, startAngle: -80, endAngle: 80)
        handle.lineWidth = 1.3
        handle.stroke()

        // Steam: three wavy wisps when full
        if full {
            for x in [6.0, 9.0, 12.0] {
                let s = NSBezierPath()
                s.move(to: NSPoint(x: x, y: 11.5))
                s.curve(to: NSPoint(x: x, y: 14.5), controlPoint1: NSPoint(x: x - 1.6, y: 12.5), controlPoint2: NSPoint(x: x + 1.6, y: 13.5))
                s.curve(to: NSPoint(x: x, y: 17.5), controlPoint1: NSPoint(x: x - 1.6, y: 15.5), controlPoint2: NSPoint(x: x + 1.6, y: 16.5))
                s.lineWidth = 1.1
                s.lineCapStyle = .round
                s.stroke()
            }
        }
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - Lid sleep

@discardableResult
func run(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

func lidSleepDisabled() -> Bool {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: pmset)
    p.arguments = ["-g"]
    p.standardOutput = out
    try? p.run(); p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return text.contains("SleepDisabled\t\t1") || text.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
}

func setLidSleepDisabled(_ disabled: Bool, allowPrompt: Bool) -> Bool {
    let v = disabled ? "1" : "0"
    if run("/usr/bin/sudo", ["-n", pmset, "-a", "disablesleep", v]) == 0 { return true }
    guard allowPrompt else { return false }
    let prompt = disabled ? "CoffeeCup needs your password to keep the Mac awake with the lid closed."
                          : "CoffeeCup needs your password to let the Mac sleep on lid close again."
    var err: NSDictionary?
    NSAppleScript(source: "do shell script \"\(pmset) -a disablesleep \(v)\" with administrator privileges with prompt \"\(prompt)\"")?
        .executeAndReturnError(&err)
    return err == nil
}

// MARK: - Battery

func batteryStatus() -> (onBattery: Bool, percent: Int)? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as Array
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              let cur = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return ((d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue, cur * 100 / max)
    }
    return nil
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let defaults = UserDefaults.standard
    var assertions: [IOPMAssertionID] = []
    var signalSources: [DispatchSourceSignal] = []
    var endTimer: Timer?
    var batteryTimer: Timer?
    var endsAt: Date?
    var lidActive = false

    var active: Bool { !assertions.isEmpty }
    var lidMode: Bool {
        get { defaults.object(forKey: "lidMode") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "lidMode") }
    }
    var batteryFloor: Int {
        get { defaults.object(forKey: "batteryFloor") as? Int ?? 10 }
        set { defaults.set(newValue, forKey: "batteryFloor") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Recover from a crash that left lid sleep disabled.
        if lidSleepDisabled() { _ = setLidSleepDisabled(false, allowPrompt: true) }

        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
        refresh()
    }

    func applicationWillTerminate(_ n: Notification) { stop() }

    @objc func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true || e?.modifierFlags.contains(.option) == true {
            showMenu()
        } else {
            active ? stop() : start(minutes: 120)
        }
    }

    func start(minutes: Int?) {
        stop()
        for type in [kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertPreventUserIdleDisplaySleep] {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "CoffeeCup" as CFString, &id) == kIOReturnSuccess {
                assertions.append(id)
            }
        }
        if lidMode { lidActive = setLidSleepDisabled(true, allowPrompt: true) }
        if let m = minutes {
            endsAt = Date().addingTimeInterval(TimeInterval(m * 60))
            endTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(m * 60), repeats: false) { [weak self] _ in self?.stop() }
        }
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.checkBattery() }
        checkBattery()
        refresh()
    }

    func stop() {
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions.removeAll()
        if lidActive { _ = setLidSleepDisabled(false, allowPrompt: true); lidActive = false }
        endTimer?.invalidate(); endTimer = nil
        batteryTimer?.invalidate(); batteryTimer = nil
        endsAt = nil
        refresh()
    }

    func checkBattery() {
        guard active, batteryFloor > 0, let b = batteryStatus(), b.onBattery, b.percent <= batteryFloor else { return }
        NSLog("CoffeeCup: battery at \(b.percent)%, letting the Mac sleep")
        stop()
    }

    func refresh() {
        item.button?.image = cupImage(full: active)
        var tip = active ? "Coffee's on: Mac stays awake" : "Cup is empty: Mac sleeps normally"
        if active && lidActive { tip += ", even with the lid closed" }
        if let e = endsAt { tip += " until \(timeString(e))" }
        item.button?.toolTip = tip
    }

    func timeString(_ d: Date) -> String {
        let f = DateFormatter(); f.timeStyle = .short; return f.string(from: d)
    }

    func showMenu() {
        let menu = NSMenu()
        var statusText = "Sleeping normally"
        if active {
            statusText = endsAt.map { "Awake until \(timeString($0))" } ?? "Awake indefinitely"
            statusText += lidActive ? ", lid closed OK" : ", lid open only"
        }
        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        if active { menu.addItem(withTitle: "Turn off", action: #selector(turnOff), keyEquivalent: "").target = self }
        for (title, mins) in [("Keep awake indefinitely", 0), ("For 1 hour", 60), ("For 2 hours", 120), ("For 4 hours", 240), ("For 8 hours", 480)] {
            let i = NSMenuItem(title: title, action: #selector(startFor(_:)), keyEquivalent: "")
            i.tag = mins; i.target = self
            menu.addItem(i)
        }
        menu.addItem(.separator())

        let lid = NSMenuItem(title: "Stay awake with lid closed", action: #selector(toggleLid), keyEquivalent: "")
        lid.state = lidMode ? .on : .off; lid.target = self
        menu.addItem(lid)

        let floorMenu = NSMenu()
        for p in [5, 10, 20, 0] {
            let i = NSMenuItem(title: p == 0 ? "Never" : "At \(p)%", action: #selector(setFloor(_:)), keyEquivalent: "")
            i.tag = p; i.target = self; i.state = batteryFloor == p ? .on : .off
            floorMenu.addItem(i)
        }
        let floor = NSMenuItem(title: "Let it sleep on low battery", action: nil, keyEquivalent: "")
        floor.submenu = floorMenu
        menu.addItem(floor)

        let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off; login.target = self
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit CoffeeCup", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc func turnOff() { stop() }
    @objc func startFor(_ s: NSMenuItem) { start(minutes: s.tag == 0 ? nil : s.tag) }
    @objc func setFloor(_ s: NSMenuItem) { batteryFloor = s.tag }

    @objc func toggleLid() {
        lidMode.toggle()
        if active { start(minutes: endsAt.map { max(1, Int($0.timeIntervalSinceNow / 60)) }) }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert(); a.messageText = "Couldn't change login item"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
