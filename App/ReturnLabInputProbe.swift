import Foundation
import GameController
import UIKit

// This is an exclusive foreground Return Lab probe, not a global key monitor.
// The parent closes the wizard's operation stage before entering this page.
// Only unoccupied public handlers are installed; stop releases those handlers
// synchronously before another in-app feature may own input.
@MainActor
final class ReturnLabInputProbe {
    private struct ControllerBinding {
        let source: Int
        let profile: GCPhysicalInputProfile
        let elementIDs: [ObjectIdentifier]
        let owned: [GCControllerButtonInput]
        let occupied: [GCControllerButtonInput]
    }
    private struct MouseBinding {
        let source: Int
        let input: GCMouseInput
        let elementIDs: [ObjectIdentifier]
        let owned: [GCControllerButtonInput]
        let occupied: [GCControllerButtonInput]
        let ownsMovement: Bool
        let scroll: GCControllerDirectionPad?
    }
    private struct KeyboardBinding {
        let source: Int
        let input: GCKeyboardInput
        let owned: Bool
    }

    private static weak var owner: ReturnLabInputProbe?
    private let inbox = ReturnLabInputInbox()
    private var running = false
    private var sourceOrdinal = 0
    private var contextSource: Int?
    private var controllers: [ObjectIdentifier: ControllerBinding] = [:]
    private var mice: [ObjectIdentifier: MouseBinding] = [:]
    private var keyboard: KeyboardBinding?
    private var notifications: [NSObjectProtocol] = []
    private var lastRefresh: Double = 0
    private var lastAvailability: String?

    var isRunning: Bool { running }
    // Read current binding ownership, not stale historic availability records.
    // Neither a detected public device nor a binding proves the vehicle link.
    var liveAvailability: [String: String] {
        guard running else { return [:] }
        var owned = 0
        var blocked = 0
        for binding in controllers.values {
            owned += binding.owned.count; blocked += binding.occupied.count
        }
        for binding in mice.values {
            owned += binding.owned.count; blocked += binding.occupied.count
        }
        if let keyboard {
            if keyboard.owned { owned += 1 } else { blocked += 1 }
        }
        return ["controllers": String(controllers.count), "keyboards": keyboard == nil ? "0" : "1",
                "mice": String(mice.count), "boundButtons": String(owned), "blockedButtons": String(blocked)]
    }

    private func makeSource() -> Int? {
        guard sourceOrdinal < 1_000_000 else { return nil }
        sourceOrdinal += 1
        return inbox.enable(sourceOrdinal) ? sourceOrdinal : nil
    }

    private func context(_ code: String, phase: String = "coverage", details: [String: String] = [:]) {
        guard let source = contextSource else { return }
        inbox.offer(.init(uptime: ProcessInfo.processInfo.systemUptime, channel: "context", phase: phase,
                          code: code, details: details), source: source)
    }

    @discardableResult
    func start() -> Bool {
        if running { return true }
        guard UIApplication.shared.applicationState == .active,
              Self.owner == nil || Self.owner === self else { return false }
        guard let source = makeSource() else { return false }
        contextSource = source
        Self.owner = self
        running = true
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.GCControllerDidConnect, .GCControllerDidDisconnect,
            .GCKeyboardDidConnect, .GCKeyboardDidDisconnect, .GCMouseDidConnect,
            .GCMouseDidDisconnect, .GCMouseDidBecomeCurrent]
        for name in names {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // This observer is registered on OperationQueue.main.
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        notifications.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        })
        context("inputProbe.started", phase: "connected", details: ["scope": "foregroundApp",
            "movementSampling": "20Hz", "scrollSampling": "20Hz", "queueCapacity": "512",
            "maxDevicesPerKind": "8", "maxControllerButtons": "64"])
        refresh()
        return true
    }

    func stop() {
        guard running else { return }
        running = false
        // Disable before detaching so callbacks racing with teardown are ignored.
        for binding in controllers.values { release(binding) }
        controllers.removeAll()
        for binding in mice.values { release(binding) }
        mice.removeAll()
        releaseKeyboard()
        context("inputProbe.stopped", phase: "stopped")
        inbox.disableAll()
        contextSource = nil
        for item in notifications { NotificationCenter.default.removeObserver(item) }
        notifications.removeAll()
        lastAvailability = nil
        if Self.owner === self { Self.owner = nil }
    }

    func drain() -> (samples: [ReturnLabInputSample], dropped: Int) {
        if running {
            if UIApplication.shared.applicationState != .active { stop() }
            else if ProcessInfo.processInfo.systemUptime - lastRefresh >= 2 { refresh() }
        }
        return inbox.drain()
    }

    private func refresh() {
        guard running else { return }
        guard UIApplication.shared.applicationState == .active else { stop(); return }
        lastRefresh = ProcessInfo.processInfo.systemUptime
        refreshControllers()
        refreshKeyboard()
        refreshMice()
        let details = liveAvailability
        let availability = details.keys.sorted().map { "\($0)=\(details[$0] ?? "")" }.joined(separator: ":")
        if availability != lastAvailability {
            lastAvailability = availability
            context("inputProbe.availability", details: details)
        }
    }

    // HID keyboard page codes only. Consumer AC Back (0x0C/0x224) is not a
    // keyboard code. No letters, numbers, punctuation, or typed text are read.
    private static let keyboardNames = ReturnLabNavigationKey.names

    private func releaseKeyboard() {
        guard let binding = keyboard else { return }
        inbox.disable(binding.source)
        if binding.owned { binding.input.keyChangedHandler = nil }
        keyboard = nil
    }

    private func refreshKeyboard() {
        guard let input = GCKeyboard.coalesced?.keyboardInput else {
            if let previous = keyboard {
                context("keyboard.disconnected", phase: "disconnected", details: ["source": String(previous.source)])
            }
            releaseKeyboard()
            return
        }
        if let old = keyboard, old.input === input, input.keyChangedHandler != nil { return }
        releaseKeyboard()
        guard let source = makeSource() else { return }
        let available = input.keyChangedHandler == nil
        keyboard = KeyboardBinding(source: source, input: input, owned: available)
        context("keyboard.coverage", phase: available ? "connected" : "blocked",
                details: ["source": String(source), "kind": "keyboard", "handler": available ? "owned" : "occupied",
                          "allowlistCount": String(Self.keyboardNames.count)])
        guard available else { return }
        let queue = inbox, names = Self.keyboardNames
        input.keyChangedHandler = { _, _, key, pressed in
            guard let code = names[Int(key.rawValue)] else { return }
            queue.offer(.init(uptime: ProcessInfo.processInfo.systemUptime, channel: "gcKeyboard",
                phase: pressed ? "down" : "up", code: code,
                details: ["source": String(source), "usagePage": "7", "usage": String(key.rawValue)]), source: source)
        }
    }

    private static let controllerNames: [String: String] = [
        GCInputButtonA: "controller.a", GCInputButtonB: "controller.b",
        GCInputButtonX: "controller.x", GCInputButtonY: "controller.y",
        GCInputButtonMenu: "controller.menu", GCInputButtonOptions: "controller.options",
        GCInputButtonHome: "controller.home", GCInputLeftShoulder: "controller.leftShoulder",
        GCInputRightShoulder: "controller.rightShoulder", GCInputLeftTrigger: "controller.leftTrigger",
        GCInputRightTrigger: "controller.rightTrigger", GCInputLeftThumbstickButton: "controller.leftStick",
        GCInputRightThumbstickButton: "controller.rightStick"
    ]

    private static func controllerButtons(_ profile: GCPhysicalInputProfile) -> [(GCControllerButtonInput, String)] {
        var result: [(GCControllerButtonInput, String)] = []
        var seen: Set<ObjectIdentifier> = []
        func add(_ button: GCControllerButtonInput, _ name: String) {
            if result.count < 64, seen.insert(ObjectIdentifier(button)).inserted { result.append((button, name)) }
        }
        if let pad = profile.dpads[GCInputDirectionPad] {
            add(pad.up, "controller.up"); add(pad.down, "controller.down")
            add(pad.left, "controller.left"); add(pad.right, "controller.right")
        }
        for name in controllerNames.keys.sorted() {
            if let input = profile.buttons[name], let code = controllerNames[name] { add(input, code) }
        }
        var ordinal = 0
        for input in profile.allButtons.sorted(by: { ObjectIdentifier($0).hashValue < ObjectIdentifier($1).hashValue }) {
            guard !seen.contains(ObjectIdentifier(input)) else { continue }
            add(input, "controller.other.\(ordinal)"); ordinal += 1
        }
        return result
    }

    private func release(_ binding: ControllerBinding) {
        inbox.disable(binding.source)
        for input in binding.owned { input.pressedChangedHandler = nil }
    }

    private func refreshControllers() {
        let devices = Array(GCController.controllers().prefix(8))
        let active = Set(devices.map(ObjectIdentifier.init))
        for id in Array(controllers.keys) where !active.contains(id) {
            if let old = controllers.removeValue(forKey: id) {
                release(old)
                context("controller.disconnected", phase: "disconnected", details: ["source": String(old.source)])
            }
        }
        for device in devices {
            let id = ObjectIdentifier(device), profile = device.physicalInputProfile
            let buttons = Self.controllerButtons(profile), ids = buttons.map { ObjectIdentifier($0.0) }
            if let old = controllers[id], old.profile === profile, old.elementIDs == ids,
               old.owned.allSatisfy({ $0.pressedChangedHandler != nil }),
               old.occupied.allSatisfy({ $0.pressedChangedHandler != nil }) { continue }
            if let old = controllers.removeValue(forKey: id) { release(old) }
            guard let source = makeSource() else { continue }
            let available = buttons.filter { $0.0.pressedChangedHandler == nil }
            let occupied = buttons.filter { $0.0.pressedChangedHandler != nil }.map(\.0)
            controllers[id] = ControllerBinding(source: source, profile: profile, elementIDs: ids,
                owned: available.map(\.0), occupied: occupied)
            context("controller.coverage", phase: available.isEmpty ? "blocked" : "connected",
                details: ["source": String(source), "kind": "controller", "observedButtons": String(available.count),
                          "occupiedButtons": String(occupied.count), "remapped": String(profile.hasRemappedElements)])
            for (button, code) in available { bind(button, code: code, channel: "gameController", source: source) }
        }
    }

    private func bind(_ button: GCControllerButtonInput, code: String, channel: String, source: Int) {
        let queue = inbox
        button.pressedChangedHandler = { _, value, pressed in
            guard value.isFinite else { return }
            queue.offer(.init(uptime: ProcessInfo.processInfo.systemUptime, channel: channel,
                phase: pressed ? "down" : "up", code: code,
                details: ["source": String(source), "value": String(value)]), source: source)
        }
    }

    private static func mouseButtons(_ input: GCMouseInput) -> [(GCControllerButtonInput, String)] {
        var buttons: [(GCControllerButtonInput, String)] = [(input.leftButton, "mouse.left")]
        if let right = input.rightButton { buttons.append((right, "mouse.right")) }
        if let middle = input.middleButton { buttons.append((middle, "mouse.middle")) }
        for (index, button) in (input.auxiliaryButtons ?? []).prefix(8).enumerated() {
            buttons.append((button, "mouse.auxiliary.\(index)"))
        }
        var seen: Set<ObjectIdentifier> = []
        return buttons.filter { seen.insert(ObjectIdentifier($0.0)).inserted }
    }

    private func release(_ binding: MouseBinding) {
        inbox.disable(binding.source)
        for button in binding.owned { button.pressedChangedHandler = nil }
        if binding.ownsMovement { binding.input.mouseMovedHandler = nil }
        binding.scroll?.valueChangedHandler = nil
    }

    private func refreshMice() {
        let devices = Array(GCMouse.mice().prefix(8))
        let active = Set(devices.map(ObjectIdentifier.init))
        for id in Array(mice.keys) where !active.contains(id) {
            if let old = mice.removeValue(forKey: id) {
                release(old)
                context("mouse.disconnected", phase: "disconnected", details: ["source": String(old.source)])
            }
        }
        for device in devices {
            guard let input = device.mouseInput else { continue }
            let id = ObjectIdentifier(device), buttons = Self.mouseButtons(input)
            let ids = buttons.map { ObjectIdentifier($0.0) }
            if let old = mice[id], old.input === input, old.elementIDs == ids,
               old.owned.allSatisfy({ $0.pressedChangedHandler != nil }),
               old.occupied.allSatisfy({ $0.pressedChangedHandler != nil }),
               input.mouseMovedHandler != nil, input.scroll.valueChangedHandler != nil { continue }
            if let old = mice.removeValue(forKey: id) { release(old) }
            guard let source = makeSource() else { continue }
            let available = buttons.filter { $0.0.pressedChangedHandler == nil }
            let occupied = buttons.filter { $0.0.pressedChangedHandler != nil }.map(\.0)
            let ownsMovement = input.mouseMovedHandler == nil
            let scroll = input.scroll.valueChangedHandler == nil ? input.scroll : nil
            mice[id] = MouseBinding(source: source, input: input, elementIDs: ids,
                owned: available.map(\.0), occupied: occupied, ownsMovement: ownsMovement, scroll: scroll)
            context("mouse.coverage", phase: !available.isEmpty || ownsMovement || scroll != nil ? "connected" : "blocked",
                details: ["source": String(source), "kind": "mouse", "observedButtons": String(available.count),
                          "occupiedButtons": String(occupied.count), "movement": ownsMovement ? "20Hz" : "occupied",
                          "scroll": scroll != nil ? "20Hz" : "occupied"])
            for (button, code) in available { bind(button, code: code, channel: "gcMouse", source: source) }
            let queue = inbox
            if ownsMovement {
                input.mouseMovedHandler = { _, x, y in
                    guard x.isFinite, y.isFinite, x != 0 || y != 0 else { return }
                    queue.offer(.init(uptime: ProcessInfo.processInfo.systemUptime, channel: "gcMouse",
                        phase: "move", code: "mouse.move", details: ["source": String(source),
                            "dx": String(x), "dy": String(y), "sampling": "20Hz"]), source: source, rateKey: "movement")
                }
            }
            scroll?.valueChangedHandler = { _, x, y in
                guard x.isFinite, y.isFinite, x != 0 || y != 0 else { return }
                queue.offer(.init(uptime: ProcessInfo.processInfo.systemUptime, channel: "gcMouse",
                    phase: "scroll", code: "mouse.scroll", details: ["source": String(source),
                        "rawX": String(x), "rawY": String(y), "sampling": "20Hz"]), source: source, rateKey: "scroll")
            }
        }
    }

    deinit {
        // Normal UI lifecycle calls stop() on the main actor. A stale callback
        // is rejected even if an unexpected deinit interrupts that lifecycle.
        // Do not asynchronously clear handlers that a later feature might own.
        inbox.disableAll()
        for item in notifications { NotificationCenter.default.removeObserver(item) }
    }
}
