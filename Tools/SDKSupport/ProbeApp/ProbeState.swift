import Foundation

/// Local receipt time, captured while publishing an event to the inbox.
/// This is not a Bluetooth packet timestamp.
struct SDKProbeStamp: Equatable {
    let wall: Double
    let uptime: Double
    static func now() -> Self { .init(wall: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime) }
}

/// SDK callbacks and deadline ticks share one ordering point before reaching the UI queue.
/// The value is copied under the same lock as its receipt timestamp. No vendor calls run here.
final class SDKProbeInbox<Value> {
    struct Item { let value: Value; let stamp: SDKProbeStamp }
    private let lock = NSLock()
    private let clock: () -> SDKProbeStamp
    private let capacity: Int
    private var items: [Item] = []
    private var overflow = false
    private var closed = false
    init(capacity: Int = 64, clock: @escaping () -> SDKProbeStamp = SDKProbeStamp.now) {
        precondition(capacity > 0)
        self.capacity = capacity; self.clock = clock
    }
    /// Returns whether a main-queue drain is needed. Overflow ends the recording explicitly.
    func enqueue(_ value: () -> Value) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        guard items.count < capacity else { overflow = true; return true }
        let stamp = clock()
        items.append(Item(value: value(), stamp: stamp))
        return true
    }
    func take() -> (items: [Item], overflow: Bool) {
        lock.lock(); defer { lock.unlock() }
        let batch = (items, overflow)
        items.removeAll(keepingCapacity: true); overflow = false
        return batch
    }
    func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true; items.removeAll(); overflow = false
    }
}

// Single-use, foreground-only, explicitly authorized read-only SDK compatibility test.
// Timeouts use uptime; wall clock is retained only for file correlation.
struct SDKProbeState {
    enum Phase: String, Codable { case idle, registering, connecting, querying, success, registrationFailed, connectionFailed, queryFailed, timedOut, cancelled, invalidClock }
    enum Event { case begin, registered(Bool), connectionReady, connectionError, disconnected, queryResult(Bool), tick, cancel, clockFailure }
    enum Action: Equatable { case register, connect, query, finish, ignore }
    private(set) var phase: Phase = .idle
    private(set) var beganAt: Double?
    private(set) var beganUptime: Double?
    private(set) var queryStartedAt: Double?
    private(set) var lastUptime: Double?
    private(set) var lastWall: Double?
    private(set) var deadline: Double?
    private(set) var stageBeganUptime: Double?
    private(set) var stageBeganWall: Double?
    private(set) var stoppedDuring: Phase?
    var active: Bool { [.registering,.connecting,.querying].contains(phase) }
    var terminal: Bool { phase != .idle && !active }
    /// Called immediately before invoking the SDK, after the durable intent has been saved.
    /// Storage latency must not consume the SDK's local response deadline.
    mutating func markRequestDispatched(_ stamp:SDKProbeStamp)->Bool {
        guard active,let b=beganAt,let u=beganUptime,let l=lastUptime,let lw=lastWall,
              stamp.wall.isFinite,stamp.wall>=lw,stamp.wall<=4_102_444_800,
              stamp.uptime.isFinite,stamp.uptime>=l,stamp.uptime<=1e12,
              abs((stamp.wall-b)-(stamp.uptime-u))<=3 else{return false}
        lastWall=stamp.wall;lastUptime=stamp.uptime;stageBeganUptime=stamp.uptime;stageBeganWall=stamp.wall;deadline=stamp.uptime+30
        if phase == .querying {queryStartedAt=stamp.wall}
        return true
    }
    mutating func step(_ e:Event, wall:Double, uptime:Double, observed:SDKProbeStamp?=nil)->Action {
        if terminal { return .ignore }
        if phase == .idle {
            guard case .begin=e, wall.isFinite, wall>0, wall<=4_102_444_800, uptime.isFinite, (0...1e12).contains(uptime) else{return .ignore}
            beganAt=wall;beganUptime=uptime;lastUptime=uptime;lastWall=wall;phase = .registering;stageBeganUptime=uptime;stageBeganWall=wall;deadline=uptime+30
            return .register
        }
        guard let b=beganAt,let u=beganUptime,let l=lastUptime,let lw=lastWall,wall.isFinite,wall>=lw,wall<=4_102_444_800,uptime.isFinite,uptime>=l,uptime<=1e12,abs((wall-b)-(uptime-u))<=3 else{return finish(.invalidClock)}
        lastUptime=uptime;lastWall=wall
        if case .clockFailure=e { return finish(.invalidClock) }
        if case .cancel=e { return finish(.cancelled) }
        let relevant: Bool
        switch (phase,e) {
        case (_, .tick),(.registering,.registered),(.connecting,.connectionReady),(.connecting,.connectionError),(.querying,.connectionError),(.querying,.disconnected),(.querying,.queryResult): relevant=true
        default: relevant=false
        }
        guard relevant else { return .ignore }
        let observedUptime: Double
        if let observed {
            guard observed.wall.isFinite,observed.uptime.isFinite,observed.wall>=b,observed.wall<=wall,
                  observed.uptime>=u,observed.uptime<=uptime,abs((observed.wall-b)-(observed.uptime-u))<=3 else{return finish(.invalidClock)}
            observedUptime=observed.uptime
        } else { observedUptime=uptime }
        // A queued callback/tick from before this request cannot complete the new stage.
        guard observedUptime >= (stageBeganUptime ?? u) else { return .ignore }
        if let observed, observed.wall < (stageBeganWall ?? b) { return finish(.invalidClock) }
        // Evaluate the receipt time, not the time a busy main thread finally handles it.
        if let deadline,observedUptime>=deadline { return finish(.timedOut) }
        switch (phase,e) {
        case (.registering,.registered(true)):phase = .connecting;stageBeganUptime=uptime;stageBeganWall=wall;deadline=uptime+30;return .connect
        case (.registering,.registered(false)):return finish(.registrationFailed)
        case (.connecting,.connectionReady):phase = .querying;stageBeganUptime=uptime;stageBeganWall=wall;queryStartedAt=wall;deadline=uptime+30;return .query
        case (.connecting,.connectionError),(.querying,.connectionError),(.querying,.disconnected):return finish(.connectionFailed)
        // Some SDKs emit an initial disconnected status while beginning a connection.
        // Do not convert that to a vehicle failure before an explicit error or timeout.
        case (.querying,.queryResult(true)):return finish(.success)
        case (.querying,.queryResult(false)):return finish(.queryFailed)
        default:return .ignore
        }
    }
    private mutating func finish(_ p:Phase)->Action {stoppedDuring=phase;phase=p;deadline=nil;return .finish}
}
