import Foundation

// Single-use, foreground-only, explicitly authorized read-only SDK compatibility test.
// Timeouts use uptime; wall clock is retained only for file correlation.
struct SDKProbeState {
    enum Phase: String, Codable { case idle, registering, connecting, querying, success, registrationFailed, connectionFailed, queryFailed, timedOut, cancelled, invalidClock }
    enum Event { case begin, registered(Bool), connectionReady, connectionError, disconnected, queryResult(Bool), tick, cancel }
    enum Action: Equatable { case register, connect, query, finish, ignore }
    private(set) var phase: Phase = .idle
    private(set) var beganAt: Double?
    private(set) var beganUptime: Double?
    private(set) var queryStartedAt: Double?
    private(set) var lastUptime: Double?
    private(set) var lastWall: Double?
    private(set) var deadline: Double?
    private(set) var stoppedDuring: Phase?
    var active: Bool { [.registering,.connecting,.querying].contains(phase) }
    var terminal: Bool { phase != .idle && !active }
    mutating func step(_ e:Event, wall:Double, uptime:Double)->Action {
        if terminal { return .ignore }
        if phase == .idle {
            guard case .begin=e, wall.isFinite, wall>0, wall<=4_102_444_800, uptime.isFinite, (0...1e12).contains(uptime) else{return .ignore}
            beganAt=wall;beganUptime=uptime;lastUptime=uptime;lastWall=wall;phase = .registering;deadline=uptime+30
            return .register
        }
        guard let b=beganAt,let u=beganUptime,let l=lastUptime,let lw=lastWall,wall.isFinite,wall>=lw,wall<=4_102_444_800,uptime.isFinite,uptime>=l,uptime<=1e12,abs((wall-b)-(uptime-u))<=3 else{return finish(.invalidClock)}
        lastUptime=uptime;lastWall=wall
        if case .cancel=e { return finish(.cancelled) }
        if let deadline,uptime>=deadline { return finish(.timedOut) }
        switch (phase,e) {
        case (.registering,.registered(true)):phase = .connecting;deadline=uptime+30;return .connect
        case (.registering,.registered(false)):return finish(.registrationFailed)
        case (.connecting,.connectionReady):phase = .querying;queryStartedAt=wall;deadline=uptime+30;return .query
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
