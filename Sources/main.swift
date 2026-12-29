import AppKit
import ApplicationServices
import Foundation
import IOKit
import IOKit.hid

private let onThreshold: Float = 0.0
private let brightnessKey = "brightnessPercent"
private let showMenuBarKey = "showMenuBarIcon"
private let defaultBrightnessPercent = 50
private let showSettingsNote = "com.mahesh.macbacklit.showSettings"

private var sharedDelegate: AppDelegate?

private func logStatus(_ message: String) {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacBacklit", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("status.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url)
        }
    }
}

final class KeyboardBacklight {
    private let client: NSObject
    private let keyboardID: UInt64
    private let getBrightness: @convention(c) (NSObject, Selector, UInt64) -> Float
    private let setBrightnessFn: @convention(c) (NSObject, Selector, Float, UInt64) -> Bool
    private let setAutoFn: (@convention(c) (NSObject, Selector, Bool, UInt64) -> Bool)?
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
    private let autoSel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")

    init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type
        else { return nil }

        let client = cls.init()
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel),
              client.responds(to: getSel),
              client.responds(to: setSel),
              let ids = client.perform(idsSel)?.takeRetainedValue() as? [NSNumber],
              !ids.isEmpty
        else { return nil }

        let builtInSel = NSSelectorFromString("isKeyboardBuiltIn:")
        let chosen = ids.first { number in
            guard client.responds(to: builtInSel) else { return false }
            typealias IsBuiltIn = @convention(c) (NSObject, Selector, UInt64) -> Bool
            return unsafeBitCast(client.method(for: builtInSel), to: IsBuiltIn.self)(
                client, builtInSel, number.uint64Value
            )
        } ?? ids[0]

        self.client = client
        self.keyboardID = chosen.uint64Value
        self.getBrightness = unsafeBitCast(client.method(for: getSel), to: (@convention(c) (NSObject, Selector, UInt64) -> Float).self)
        self.setBrightnessFn = unsafeBitCast(client.method(for: setSel), to: (@convention(c) (NSObject, Selector, Float, UInt64) -> Bool).self)
        if client.responds(to: autoSel) {
            self.setAutoFn = unsafeBitCast(
                client.method(for: autoSel),
                to: (@convention(c) (NSObject, Selector, Bool, UInt64) -> Bool).self
            )
        } else {
            self.setAutoFn = nil
        }
    }

    var brightness: Float { getBrightness(client, getSel, keyboardID) }

    @discardableResult
    func setBrightness(_ value: Float) -> Bool {
        setBrightnessFn(client, setSel, max(0, min(1, value)), keyboardID)
    }

    func disableAutoBrightness() {
        _ = setAutoFn?(client, autoSel, false, keyboardID)
    }
}

enum CapsLock {
    static func isOn() -> Bool {
        withHIDSystem { connection in
            var state = false
            IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &state)
            return state
        } ?? NSEvent.modifierFlags.contains(.capsLock)
    }

    static func setOn(_ on: Bool) {
        _ = withHIDSystem { connection in
            IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), on)
        }
    }

    private static func withHIDSystem<T>(_ body: (io_connect_t) -> T) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var connection: io_connect_t = 0
        let opened = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        guard opened == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }
        return body(connection)
    }
}

final class CapsLockMonitor {
    private(set) var isHeld = false
    private var manager: IOHIDManager?
    var onHoldChange: ((Bool) -> Void)?

    func start() {
        if #available(macOS 10.15, *) {
            if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
        }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let keyboard: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard
        ]
        let keypad: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keypad
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, [keyboard, keypad] as CFArray)
        IOHIDManagerRegisterInputValueCallback(
            manager,
            { context, _, _, value in
                guard let context else { return }
                let monitor = Unmanaged<CapsLockMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.handle(value)
            },
            Unmanaged.passUnretained(self).toOpaque()
        )
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
    }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad,
              IOHIDElementGetUsage(element) == kHIDUsage_KeyboardCapsLock
        else { return }

        let held = IOHIDValueGetIntegerValue(value) != 0
        guard held != isHeld else { return }
        isHeld = held
        onHoldChange?(held)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let brightnessSlider = NSSlider(value: 50, minValue: 1, maxValue: 100, target: nil, action: nil)
    private let brightnessLabel = NSTextField(labelWithString: "50%")
    private let menuBarCheckbox = NSButton(checkboxWithTitle: "Show icon in menu bar", target: nil, action: nil)
    private var isReloading = false
    var onBrightnessChange: ((Int) -> Void)?
    var onMenuBarChange: ((Bool) -> Void)?

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 250),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacBacklit Settings"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        buildUI()
        brightnessSlider.target = self
        brightnessSlider.action = #selector(brightnessChanged)
        menuBarCheckbox.target = self
        menuBarCheckbox.action = #selector(menuBarChanged)
        reload()
    }

    func reload() {
        isReloading = true
        let percent = Settings.brightnessPercent
        brightnessSlider.doubleValue = Double(percent)
        brightnessLabel.stringValue = "\(percent)%"
        menuBarCheckbox.state = Settings.showMenuBarIcon ? .on : .off
        isReloading = false
    }

    func show() {
        reload()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let shortcut = NSTextField(labelWithString: "Hold Caps Lock, then press Space to toggle")
        shortcut.font = .systemFont(ofSize: 12)
        shortcut.textColor = .secondaryLabelColor

        let brightnessTitle = NSTextField(labelWithString: "Keyboard light brightness")
        brightnessSlider.isContinuous = true
        brightnessLabel.alignment = .right
        brightnessLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)

        let hint = NSTextField(wrappingLabelWithString: "Caps Lock can already be held down. Press Space to turn the light on or off. To open Settings later, open MacBacklit again.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let quit = NSButton(title: "Quit MacBacklit", target: self, action: #selector(quitApp))

        let sliderRow = NSStackView(views: [brightnessSlider, brightnessLabel])
        sliderRow.orientation = .horizontal
        sliderRow.spacing = 8
        brightnessLabel.setContentHuggingPriority(.required, for: .horizontal)
        brightnessLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let stack = NSStackView(views: [shortcut, brightnessTitle, sliderRow, menuBarCheckbox, hint, quit])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            sliderRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    @objc private func brightnessChanged() {
        guard !isReloading else { return }
        let percent = min(100, max(1, Int(brightnessSlider.doubleValue.rounded())))
        brightnessLabel.stringValue = "\(percent)%"
        onBrightnessChange?(percent)
    }

    @objc private func menuBarChanged() {
        guard !isReloading else { return }
        onMenuBarChange?(menuBarCheckbox.state == .on)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

enum Settings {
    private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacBacklit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("settings.plist")
    }()

    private static var cache: [String: Any] = load()

    static var brightnessPercent: Int {
        get {
            let stored = intValue(cache[brightnessKey])
                ?? intValue(UserDefaults.standard.object(forKey: brightnessKey))
                ?? defaultBrightnessPercent
            return min(100, max(1, stored))
        }
        set {
            cache[brightnessKey] = min(100, max(1, newValue))
            save()
        }
    }

    static var brightnessLevel: Float { Float(brightnessPercent) / 100 }

    static var showMenuBarIcon: Bool {
        get {
            if let stored = boolValue(cache[showMenuBarKey]) { return stored }
            if let stored = boolValue(UserDefaults.standard.object(forKey: showMenuBarKey)) { return stored }
            return true
        }
        set {
            cache[showMenuBarKey] = newValue
            save()
        }
    }

    static func saveCurrent() {
        cache[brightnessKey] = brightnessPercent
        cache[showMenuBarKey] = showMenuBarIcon
        save()
    }

    private static func load() -> [String: Any] {
        (NSDictionary(contentsOf: fileURL) as? [String: Any]) ?? [:]
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private static func save() {
        UserDefaults.standard.set(brightnessPercent, forKey: brightnessKey)
        UserDefaults.standard.set(showMenuBarIcon, forKey: showMenuBarKey)
        (cache as NSDictionary).write(to: fileURL, atomically: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let backlight = KeyboardBacklight()
    private let capsLockMonitor = CapsLockMonitor()
    private var settingsController: SettingsWindowController?
    private var capsLockWasOn = false
    private var usedShortcut = false
    private var swallowedSpace = false
    private var lastCapsLockState = CapsLock.isOn()
    private var capsLockHeld = false
    private var lastCapsLockPress = Date.distantPast
    private var lastToggleAt = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        sharedDelegate = self

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(showSettings),
            name: NSNotification.Name(showSettingsNote),
            object: nil
        )

        guard backlight != nil else {
            notify("MacBacklit could not find a keyboard backlight on this Mac.")
            return
        }

        Settings.saveCurrent()
        applyMenuBarVisibility()
        requestPermissions()
        startCapsLockMonitor()
        startEventTap()
        refreshMenu()
        logStatus("launch trusted=\(AXIsProcessTrusted()) tap=\(eventTap != nil) brightness=\(Settings.brightnessPercent)")
        if eventTap == nil {
            Settings.showMenuBarIcon = true
            applyMenuBarVisibility()
        }
        if !Self.launchedByLoginAgent {
            showSettings()
        }
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.eventTap == nil {
                self.requestPermissions()
                if AXIsProcessTrusted() {
                    self.startEventTap()
                    logStatus("retry tap=\(self.eventTap != nil) trusted=true")
                }
            }
            if self.eventTap != nil {
                timer.invalidate()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private static var launchedByLoginAgent: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.mahesh.macbacklit"
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
    }

    @objc func showSettings() {
        if settingsController == nil {
            let controller = SettingsWindowController()
            controller.onBrightnessChange = { [weak self] percent in
                Settings.brightnessPercent = percent
                self?.applyBrightnessIfOn()
            }
            controller.onMenuBarChange = { [weak self] show in
                Settings.showMenuBarIcon = show
                self?.applyMenuBarVisibility()
            }
            settingsController = controller
        }
        settingsController?.show()
    }

    func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isSpace = keyCode == 49
        let isCapsLock = keyCode == 57 || keyCode == 255
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if type == .flagsChanged, isCapsLock {
            noteCapsLockEvent()
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, keyCode == 57, !isRepeat {
            beginCapsLockHold()
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp, keyCode == 57 {
            endCapsLockHold()
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, isSpace, isCapsLockHeldNow, !isRepeat {
            swallowedSpace = true
            usedShortcut = true
            if Date().timeIntervalSince(lastToggleAt) > 0.25 {
                lastToggleAt = Date()
                toggle()
            }
            return nil
        }

        if type == .keyUp, isSpace, swallowedSpace {
            swallowedSpace = false
            return nil
        }

        lastCapsLockState = CapsLock.isOn()
        return Unmanaged.passUnretained(event)
    }

    private var isCapsLockHeldNow: Bool {
        capsLockMonitor.isHeld
            || capsLockHeld
            || Date().timeIntervalSince(lastCapsLockPress) < 1.2
    }

    private func noteCapsLockEvent() {
        lastCapsLockPress = Date()
        beginCapsLockHold()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, !self.capsLockMonitor.isHeld else { return }
            self.endCapsLockHold()
        }
    }

    private func beginCapsLockHold() {
        if !capsLockHeld {
            capsLockWasOn = lastCapsLockState
            usedShortcut = false
        }
        capsLockHeld = true
        lastCapsLockPress = Date()
    }

    private func endCapsLockHold() {
        capsLockHeld = false
        lastCapsLockState = CapsLock.isOn()
        if usedShortcut {
            let restore = capsLockWasOn
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                CapsLock.setOn(restore)
                self?.lastCapsLockState = restore
            }
            usedShortcut = false
        }
    }

    private func startCapsLockMonitor() {
        capsLockMonitor.onHoldChange = { [weak self] held in
            guard let self else { return }
            if held {
                self.beginCapsLockHold()
            } else {
                self.endCapsLockHold()
            }
        }
        capsLockMonitor.start()
    }

    private func startEventTap() {
        guard eventTap == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, _ in
            sharedDelegate?.handleTap(type: type, event: event) ?? Unmanaged.passUnretained(event)
        }
        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: nil
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: nil
        )
        guard let tap else {
            logStatus("tap failed trusted=\(AXIsProcessTrusted())")
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        logStatus("tap ready")
    }

    private func requestPermissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func applyMenuBarVisibility() {
        if Settings.showMenuBarIcon {
            if statusItem == nil {
                setupMenu()
            }
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func setupMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "MacBacklit")
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Keyboard Light", action: #selector(toggleFromMenu), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Hide Menu Bar Icon", action: #selector(hideMenuBarIcon), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MacBacklit", action: #selector(quit), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
        refreshMenu()
    }

    @objc private func toggleFromMenu() {
        toggle()
    }

    @objc private func hideMenuBarIcon() {
        Settings.showMenuBarIcon = false
        applyMenuBarVisibility()
        settingsController?.reload()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func toggle() {
        guard let backlight else { return }
        if backlight.brightness > onThreshold {
            turnOff()
        } else {
            turnOn()
        }
    }

    private func turnOn() {
        guard let backlight else { return }
        backlight.disableAutoBrightness()
        backlight.setBrightness(max(Settings.brightnessLevel, 0.01))
        logStatus("light on \(Settings.brightnessPercent)%")
        refreshMenu()
    }

    private func turnOff() {
        guard let backlight else { return }
        backlight.disableAutoBrightness()
        backlight.setBrightness(0)
        logStatus("light off")
        refreshMenu()
    }

    private func applyBrightnessIfOn() {
        guard let backlight, backlight.brightness > onThreshold else { return }
        backlight.setBrightness(Settings.brightnessLevel)
        refreshMenu()
    }

    private func refreshMenu() {
        let isOn = (backlight?.brightness ?? 0) > onThreshold
        statusItem?.button?.image = NSImage(
            systemSymbolName: isOn ? "keyboard.fill" : "keyboard",
            accessibilityDescription: "MacBacklit"
        )
        statusItem?.button?.image?.isTemplate = true
        statusItem?.menu?.item(at: 0)?.title = isOn ? "Turn Keyboard Light Off" : "Turn Keyboard Light On"
    }

    private func notify(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "MacBacklit"
        alert.informativeText = message
        alert.runModal()
    }
}

if CommandLine.arguments.contains("--toggle") {
    guard let backlight = KeyboardBacklight() else {
        fputs("no keyboard backlight\n", stderr)
        exit(1)
    }
    backlight.disableAutoBrightness()
    if backlight.brightness > onThreshold {
        backlight.setBrightness(0)
        print("off")
    } else {
        backlight.setBrightness(max(Settings.brightnessLevel, 0.01))
        print("on \(backlight.brightness)")
    }
    exit(0)
}

let wantsSettings = CommandLine.arguments.contains("--settings")
if wantsSettings {
    DistributedNotificationCenter.default().postNotificationName(
        NSNotification.Name(showSettingsNote),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
}

let bundleID = Bundle.main.bundleIdentifier ?? "com.mahesh.macbacklit"
let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .filter { $0.processIdentifier != getpid() }
if !others.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        NSNotification.Name(showSettingsNote),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    exit(0)
}

if wantsSettings {
    DispatchQueue.main.async {
        sharedDelegate?.showSettings()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
