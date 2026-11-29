import Foundation

enum ReturnLabNavigationKey {
    // USB HID keyboard page (7), never Consumer page (12) or text content.
    static let names: [Int: String] = [
        0x28: "keyboard.enter", 0x29: "keyboard.escape", 0x2A: "keyboard.backspace",
        0x2B: "keyboard.tab", 0x49: "keyboard.insert", 0x4A: "keyboard.home",
        0x4B: "keyboard.pageUp", 0x4C: "keyboard.delete", 0x4D: "keyboard.end",
        0x4E: "keyboard.pageDown", 0x4F: "keyboard.right", 0x50: "keyboard.left",
        0x51: "keyboard.down", 0x52: "keyboard.up", 0x58: "keyboard.keypadEnter",
        0x65: "keyboard.application", 0x74: "keyboard.execute", 0x75: "keyboard.help",
        0x76: "keyboard.menu", 0x77: "keyboard.select", 0x78: "keyboard.stop",
        0x7A: "keyboard.undo", 0x7E: "keyboard.find", 0x9B: "keyboard.cancel",
        0x9A: "keyboard.sysReq", 0x9C: "keyboard.clear", 0x9D: "keyboard.prior",
        0x9E: "keyboard.return", 0xA0: "keyboard.out", 0xA1: "keyboard.oper",
        0xA2: "keyboard.clearAgain", 0xA3: "keyboard.crSel", 0xA4: "keyboard.exSel"
    ]
}

// Copied scalar data only. No GCDevice/UIEvent object, name, text, or address is retained.
struct ReturnLabInputSample: Codable, Equatable, Sendable {
    let uptime: Double
    let channel: String
    let phase: String
    let code: String
    var details: [String: String] = [:]

    var consistent: Bool {
        guard uptime.isFinite && uptime >= 0 &&
        ["gcKeyboard", "gameController", "gcMouse", "context"].contains(channel) &&
        ["down", "up", "move", "scroll", "connected", "disconnected", "coverage", "stopped", "blocked"].contains(phase) &&
        !code.isEmpty && code.utf8.count <= 80 && code.allSatisfy({ $0.isASCII }) &&
        details.count <= 8 && details.allSatisfy({ !$0.key.isEmpty && $0.key.utf8.count <= 40 && $0.value.utf8.count <= 128 }) else { return false }
        switch channel {
        case "gcKeyboard": return ["down", "up"].contains(phase) && ReturnLabNavigationKey.names.values.contains(code)
        case "gameController": return ["down", "up"].contains(phase)
        case "gcMouse": return ["down", "up", "move", "scroll"].contains(phase)
        default: return !["down", "up", "move", "scroll"].contains(phase)
        }
    }
}

// GC callbacks may run off-main. A callback never schedules UI work or writes
// a file: the foreground model drains this bounded queue on its existing tick.
final class ReturnLabInputInbox: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var activeSources: Set<Int> = []
    private var samples: [ReturnLabInputSample] = []
    private var dropped = 0
    private var lastSample: [Int: [String: Double]] = [:]

    init(capacity: Int = 512) {
        self.capacity = max(1, min(512, capacity))
        samples.reserveCapacity(self.capacity)
    }

    @discardableResult
    func enable(_ source: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard source > 0, activeSources.count < 64 || activeSources.contains(source) else { return false }
        activeSources.insert(source)
        return true
    }

    func disable(_ source: Int) {
        lock.lock(); defer { lock.unlock() }
        activeSources.remove(source)
        lastSample.removeValue(forKey: source)
    }

    func disableAll() {
        lock.lock(); defer { lock.unlock() }
        activeSources.removeAll()
        lastSample.removeAll()
    }

    @discardableResult
    func offer(_ sample: ReturnLabInputSample, source: Int, rateKey: String? = nil) -> Bool {
        guard sample.consistent, sample.channel == "context" || sample.details["source"] == String(source) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard activeSources.contains(source) else { return false }
        if let rateKey {
            // Only these two known high-rate streams may consume throttle state.
            guard rateKey == "movement" || rateKey == "scroll" else { return false }
            if let last = lastSample[source]?[rateKey], sample.uptime < last + 0.05 - 0.000000001 { return false }
            lastSample[source, default: [:]][rateKey] = sample.uptime
        }
        guard samples.count < capacity else {
            dropped = min(1_000_000, dropped + 1)
            return false
        }
        samples.append(sample)
        return true
    }

    func drain() -> (samples: [ReturnLabInputSample], dropped: Int) {
        lock.lock(); defer { lock.unlock() }
        let result = (samples: samples, dropped: dropped)
        samples.removeAll(keepingCapacity: true)
        dropped = 0
        return result
    }
}
