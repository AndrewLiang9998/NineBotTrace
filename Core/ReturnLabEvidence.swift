import Foundation

// Public-API observations are candidates, never proof of a physical vehicle key.
// Kept independent of UIKit so timing, bounds and interruption rules can be tested.
enum ReturnLabKey: String, Codable, CaseIterable, Sendable { case up, down, left, right, enter, escape }
enum ReturnLabSurface: String, Codable, CaseIterable, Sendable { case uikit, webkit }
enum ReturnLabScope: String, Codable, CaseIterable, Sendable { case foregroundWindow, externalTimeline }
enum ReturnLabPattern: String, Codable, CaseIterable, Sendable { case short, hold, double }
enum ReturnLabSource: String, Codable, Sendable { case observedInput, context, manual, softwareSelfTest, synthetic }

struct ReturnLabClock: Codable, Equatable, Sendable {
    var epochSeconds: Double
    var uptime: Double
    func epoch(at time: Double) -> Double { epochSeconds + time - uptime }
    func consistent(epoch: Double, uptime: Double) -> Bool {
        epoch.isFinite && uptime.isFinite && abs(self.epoch(at: uptime) - epoch) <= 2
    }
}
struct ReturnLabEvent: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var epochSeconds: Double
    var uptime: Double
    var channel: String
    var phase: String
    var code: String
    var source: ReturnLabSource
    var groupID: String?
    var attempt: Int?
    var nativeTimestamp: Double?
    var dispatchID: String?
    var details: [String: String]
}
struct ReturnLabWindow: Codable, Equatable, Sendable {
    var attempt: Int
    var startEpoch: Double
    var endEpoch: Double
    var startUptime: Double
    var endUptime: Double
    var captureState: String
    var valid: Bool
}
struct ReturnLabGroup: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var key: ReturnLabKey
    var status = "running"
    var valid = false
    var mode: String
    var surface: ReturnLabSurface
    var priorityCommands: Bool
    var scope: ReturnLabScope
    var pressPattern: ReturnLabPattern
    var projection: String
    var mediaRequested: Bool
    var windows: [ReturnLabWindow]
    var reason: String?
    var unfinished: Bool { status == "running" || status == "awaitingConfirmation" }
    var canConfirm: Bool {
        status == "awaitingConfirmation" && windows.count == 3 &&
        windows.map(\.attempt) == [1, 2, 3] && windows.allSatisfy { $0.valid && $0.endUptime > $0.startUptime }
    }
}
struct ReturnLabCoverage: Codable, Equatable, Sendable {
    var startEpoch: Double
    var endEpoch: Double
    var startUptime: Double
    var endUptime: Double
    var active: Bool
    var reason: String
}
struct ReturnLabProjectionMarker: Codable, Equatable, Sendable {
    var epochSeconds: Double
    var uptime: Double
    var state: String
    var source: String
    var details: [String: String]
}
struct ReturnLabReport: Codable, Equatable, Sendable {
    static let eventLimit = 4096
    static let groupLimit = 48
    static let coverageLimit = 256
    static let markerLimit = 128
    var schema = "ReturnKeyLab-v2"
    var id = UUID().uuidString
    var build: String
    var createdEpoch: Double
    var clockAnchor: ReturnLabClock
    var status = "recording"
    var events: [ReturnLabEvent] = []
    var groups: [ReturnLabGroup] = []
    var coverage: [ReturnLabCoverage] = []
    var projectionMarkers: [ReturnLabProjectionMarker] = []
    var totalEvents = 0
    var droppedEvents = 0
    var droppedCoverage = 0
    var droppedMarkers = 0
    var clockDiscontinuities = 0
    var activeGroupIndex: Int? { groups.lastIndex(where: \.unfinished) }
    static func boundedDetails(_ details: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for pair in details.sorted(by: { $0.key < $1.key }).prefix(20) {
            let key = String(pair.key.prefix(48))
            if result[key] == nil { result[key] = String(pair.value.prefix(160)) }
        }
        return result
    }

    mutating func append(channel: String, phase: String, code: String, source: ReturnLabSource,
                         epoch: Double, uptime: Double, nativeTimestamp: Double? = nil,
                         dispatchID: String? = nil, details: [String: String] = [:]) {
        guard status == "recording", epoch.isFinite, uptime.isFinite,
              nativeTimestamp == nil || nativeTimestamp?.isFinite == true else { return }
        totalEvents += 1
        // Queued callbacks may arrive after confirmation or during the next
        // group. Associate by their original time before using active context.
        let matching = groups.last { group in group.windows.contains { $0.startUptime <= uptime && uptime < $0.endUptime } }
        let group = matching ?? activeGroupIndex.map { groups[$0] }
        let attempt = group?.windows.first { $0.startUptime <= uptime && uptime < $0.endUptime }?.attempt
        let bounded = Self.boundedDetails(details)
        events.append(ReturnLabEvent(id: totalEvents, epochSeconds: epoch, uptime: uptime,
                                     channel: String(channel.prefix(40)), phase: String(phase.prefix(40)),
                                     code: String(code.prefix(80)), source: source, groupID: group?.id,
                                     attempt: attempt, nativeTimestamp: nativeTimestamp,
                                     dispatchID: dispatchID.map { String($0.prefix(120)) }, details: bounded))
        if events.count > Self.eventLimit { events.removeFirst(); droppedEvents += 1 }
    }

    @discardableResult
    mutating func begin(key: ReturnLabKey, mode: String, surface: ReturnLabSurface, priority: Bool,
                        scope: ReturnLabScope, pattern: ReturnLabPattern, projection: String,
                        media: Bool, epoch: Double, uptime: Double, guided: Bool = false) -> Bool {
        guard status == "recording", activeGroupIndex == nil, groups.count < Self.groupLimit,
              epoch.isFinite, uptime.isFinite else { return false }
        let duration: Double = scope == .externalTimeline ? 5 : (guided ? (pattern == .hold ? 5 : 4) : (pattern == .hold ? 4 : 3))
        let preparation: Double = scope == .externalTimeline ? 20 : (guided ? 3 : 2)
        let gap: Double = scope == .externalTimeline ? 5 : (guided ? 4 : 1.5)
        let windows = (1...3).map { attempt -> ReturnLabWindow in
            let delta = preparation + Double(attempt - 1) * (duration + gap)
            return ReturnLabWindow(attempt: attempt, startEpoch: epoch + delta, endEpoch: epoch + delta + duration,
                                   startUptime: uptime + delta, endUptime: uptime + delta + duration,
                                   captureState: scope == .externalTimeline ? "externalPlanned" : "foregroundObserved", valid: false)
        }
        groups.append(ReturnLabGroup(key: key, mode: String(mode.prefix(40)), surface: surface,
                                     priorityCommands: priority, scope: scope, pressPattern: pattern,
                                     projection: String(projection.prefix(40)), mediaRequested: media, windows: windows))
        return true
    }

    // Foreground groups require an uninterrupted observed interval. External
    // schedules remain planned metadata even after the user confirms completion.
    mutating func advance(uptime: Double, foregroundReady: Bool, schedulerContinuous: Bool) {
        guard let index = activeGroupIndex, groups[index].status == "running", uptime.isFinite else { return }
        if groups[index].scope == .foregroundWindow && (!foregroundReady || !schedulerContinuous) {
            interrupt(foregroundReady ? "schedulerGap" : "foregroundUnavailable"); return
        }
        for i in groups[index].windows.indices where uptime >= groups[index].windows[i].endUptime {
            groups[index].windows[i].valid = true
        }
        if groups[index].windows.allSatisfy(\.valid) { groups[index].status = "awaitingConfirmation" }
    }
    // A transient input/foreground failure only invalidates a group that is
    // still collecting. Completed windows awaiting a human confirmation retain
    // their actual evidence. Closing, clock faults and process recovery still
    // use interrupt() to invalidate any unconfirmed group.
    mutating func interruptRunningForeground(_ reason: String) {
        guard let i = activeGroupIndex, groups[i].status == "running",
              groups[i].scope == .foregroundWindow else { return }
        interrupt(reason)
    }
    mutating func interrupt(_ reason: String) {
        guard let index = activeGroupIndex else { return }
        groups[index].status = "interrupted"; groups[index].valid = false
        groups[index].reason = String(reason.prefix(80))
        for i in groups[index].windows.indices {
            groups[index].windows[i].valid = false
            if groups[index].scope == .foregroundWindow { groups[index].windows[i].captureState = "interrupted" }
        }
    }
    @discardableResult
    mutating func confirm(_ performed: Bool) -> Bool {
        guard let index = activeGroupIndex else { return false }
        if !performed {
            groups[index].status = "cancelled"; groups[index].valid = false; groups[index].reason = "userCancelled"
            return true
        }
        guard groups[index].canConfirm else { return false }
        groups[index].status = "confirmed"; groups[index].valid = true
        return true
    }
    mutating func cover(from start: ReturnLabClock, to end: ReturnLabClock, active: Bool, reason: String) {
        guard end.uptime >= start.uptime, end.epochSeconds >= start.epochSeconds else { return }
        coverage.append(ReturnLabCoverage(startEpoch: start.epochSeconds, endEpoch: end.epochSeconds,
                                          startUptime: start.uptime, endUptime: end.uptime, active: active,
                                          reason: String(reason.prefix(80))))
        if coverage.count > Self.coverageLimit { coverage.removeFirst(); droppedCoverage += 1 }
    }
    mutating func projection(state: String, source: String, at clock: ReturnLabClock, details: [String: String] = [:]) {
        guard status == "recording", clock.epochSeconds.isFinite, clock.uptime.isFinite else { return }
        projectionMarkers.append(ReturnLabProjectionMarker(epochSeconds: clock.epochSeconds, uptime: clock.uptime,
                                                           state: String(state.prefix(40)), source: source,
                                                           details: Self.boundedDetails(details)))
        if projectionMarkers.count > Self.markerLimit { projectionMarkers.removeFirst(); droppedMarkers += 1 }
    }
    mutating func close() { interrupt("sessionClosed"); status = "closed" }
    mutating func recover() { interrupt("processRestart"); if status == "recording" { status = "recoveredInterrupted" } }
}

// B69: an operator follows one instruction at a time. The plan does not
// manufacture events, confirm attempts, or change a completed group's scope.
struct ReturnLabGuideStep: Equatable, Sendable {
    let key: ReturnLabKey
    let surface: ReturnLabSurface
    let pattern: ReturnLabPattern
    var title: String {
        if key == .enter { return "确认键对照" }
        switch pattern {
        case .short: return "返回键短按"
        case .hold: return "返回键长按"
        case .double: return "返回键双击"
        }
    }
}
struct ReturnLabGuidePlan: Equatable, Sendable {
    let scope: ReturnLabScope
    let steps: [ReturnLabGuideStep]
    private(set) var index = 0
    private(set) var skipped = 0
    private(set) var completed = 0
    private(set) var pendingGroup: String?
    init(scope: ReturnLabScope) {
        self.scope = scope
        let first = ReturnLabGuideStep(key: .enter, surface: .uikit, pattern: .short)
        let returns = ReturnLabPattern.allCases.map { ReturnLabGuideStep(key: .escape, surface: .uikit, pattern: $0) }
        if scope == .externalTimeline {
            steps = [first] + returns + [first]
        } else {
            let webControl = ReturnLabGuideStep(key: .enter, surface: .webkit, pattern: .short)
            steps = [first] + returns + [first, webControl,
                ReturnLabGuideStep(key: .escape, surface: .webkit, pattern: .short), webControl]
        }
    }
    var current: ReturnLabGuideStep? { index < steps.count ? steps[index] : nil }
    var done: Bool { current == nil }
    mutating func bind(_ group: ReturnLabGroup) -> Bool {
        guard let step = current, pendingGroup == nil, group.status == "running",
              group.scope == scope, group.key == step.key, group.surface == step.surface,
              group.pressPattern == step.pattern, group.windows.map(\.attempt) == [1, 2, 3],
              group.windows.allSatisfy({ $0.startUptime.isFinite && $0.endUptime.isFinite && $0.endUptime > $0.startUptime }),
              zip(group.windows, group.windows.dropFirst()).allSatisfy({ $0.0.endUptime <= $0.1.startUptime }) else { return false }
        pendingGroup = group.id; return true
    }
    mutating func accept(_ group: ReturnLabGroup) -> Bool {
        guard let step = current, group.id == pendingGroup, group.status == "confirmed", group.valid,
              group.scope == scope, group.key == step.key, group.surface == step.surface, group.pressPattern == step.pattern,
              group.windows.map(\.attempt) == [1, 2, 3], group.windows.allSatisfy({ $0.valid && $0.endUptime > $0.startUptime }),
              zip(group.windows, group.windows.dropFirst()).allSatisfy({ $0.0.endUptime <= $0.1.startUptime }) else { return false }
        pendingGroup = nil; index += 1; completed += 1; return true
    }
    mutating func abandon(_ group: ReturnLabGroup) {
        if group.id == pendingGroup, ["cancelled", "interrupted"].contains(group.status) { pendingGroup = nil }
    }
    mutating func skip() -> Bool {
        guard current != nil, pendingGroup == nil else { return false }
        index += 1; skipped += 1; return true
    }
}

// The user-facing summary counts distinct eligible windows, not callbacks or
// confirmed physical keys. The offline analyzer remains authoritative for detail.
extension ReturnLabReport {
    func hasCompleteForegroundCoverage(_ window: ReturnLabWindow) -> Bool {
        let lo = window.startUptime, hi = window.endUptime
        guard lo.isFinite, hi.isFinite, hi > lo else { return false }
        let relevant = coverage.filter { $0.startUptime < hi && $0.endUptime > lo && $0.endUptime > $0.startUptime }
        guard !relevant.contains(where: { !$0.active }) else { return false }
        var cursor = lo
        for interval in relevant.sorted(by: { $0.startUptime < $1.startUptime }) {
            if interval.startUptime > cursor { return false }
            cursor = max(cursor, interval.endUptime)
            if cursor >= hi { return true }
        }
        return false
    }
    var backCandidateWindowCount: Int {
        guard clockDiscontinuities == 0 else { return 0 }
        let candidates = Set(["escape", "keyboard.escape", "esc", "browserback", "goback", "browser.back", "menu", "application", "contextmenu", "cancel", "keyboard.menu", "keyboard.application", "keyboard.cancel", "controller.menu", "press.menu", "commandbracketleft", "command+left", "alt+left", "command+[", "cmd+[", "keycommand.escape"])
        let channels = Set(["windowDispatch", "responder", "keyCommand", "gcKeyboard", "gameController", "webkit"])
        let phases = Set(["began", "down", "command", "keydown", "mousedown", "pointerdown", "auxclick"])
        var hits = Set<String>()
        for event in events where event.source == .observedInput && channels.contains(event.channel) && phases.contains(event.phase) {
            guard event.details["isTrusted"] != "false", event.details["timeBasis"] != "callbackArrival",
                  coverage.contains(where: { $0.active && $0.startUptime <= event.uptime && event.uptime < $0.endUptime }),
                  !coverage.contains(where: { !$0.active && $0.startUptime <= event.uptime && event.uptime < $0.endUptime }),
                  clockAnchor.consistent(epoch: event.epochSeconds, uptime: event.uptime),
                  let group = groups.first(where: { $0.id == event.groupID && $0.status == "confirmed" && $0.valid && $0.key == .escape && $0.scope == .foregroundWindow }),
                  let attempt = event.attempt, let window = group.windows.first(where: { $0.attempt == attempt && $0.valid && $0.startUptime <= event.uptime && event.uptime < $0.endUptime }),
                  hasCompleteForegroundCoverage(window) else { continue }
            let web = event.channel == "webkit"
            if web && event.details["isTrusted"] != "true" { continue }
            let code = event.code.lowercased()
            let key = event.details["key"]?.lowercased() ?? ""
            let backButton = web && ["mousedown", "pointerdown", "auxclick"].contains(event.phase) && event.details["button"] == "3" && !["touch", "pen"].contains(event.details["pointerType"] ?? "")
            let backShortcut = web && ["arrowleft"].contains(key) && (["true", "1"].contains(event.details["meta"] ?? "") || ["true", "1"].contains(event.details["alt"] ?? ""))
            if candidates.contains(code) || candidates.contains(key) || backButton || backShortcut { hits.insert(group.id + ":" + String(attempt)) }
        }
        return hits.count
    }
}


// Live evidence classification is deliberately independent of UIKit. A
// callback is an observation, never a verified physical vehicle key.
// Stable identifiers shared by UIKit and SwiftUI. Persist the raw value so
// existing MultiEndpoint-r1 files remain decodable.
enum ReturnLabDashboardMode: String, CaseIterable, Identifiable, Sendable {
    case unknown, home, settings, music, officialProjection, ninebotPlay, carplay, projectionEnded
    var id: String { rawValue }
    var title: String {
        switch self {
        case .unknown: return "不确定"
        case .home: return "原车主页"
        case .settings: return "原车设置"
        case .music: return "音乐页"
        case .officialProjection: return "官方导航"
        case .ninebotPlay: return "NineBotPlay"
        case .carplay: return "CarPlay"
        case .projectionEnded: return "投屏退出后"
        }
    }
}
enum ReturnLabDashboardReaction: String, CaseIterable, Identifiable, Sendable {
    case returned, home, projectionEnded, changed, noChange, unknown
    var id: String { rawValue }
    var title: String {
        switch self {
        case .returned: return "返回上一页"
        case .home: return "回到原车主页"
        case .projectionEnded: return "退出投屏"
        case .changed: return "其他变化"
        case .noChange: return "未看到变化"
        case .unknown: return "不确定"
        }
    }
}

enum ReturnLabLiveKind: String, Sendable { case input, indirect, navigation, other }
extension ReturnLabEvent {
    var liveKind: ReturnLabLiveKind {
        if source == .observedInput {
            if details["isTrusted"] == "false" || details["timeBasis"] == "callbackArrival" { return .other }
            if channel == "media" && code == "volume" { return .indirect }
            if ["move", "scroll", "stationary", "changed", "cancelled", "pointermove", "pointercancel"].contains(phase) { return .indirect }
            return .input
        }
        if source == .context {
            if channel == "gcMouse" && ["move", "scroll"].contains(phase) { return .indirect }
            if channel == "webkit" && ["popstate", "hashchange"].contains(code) && details["isTrusted"] == "true" { return .navigation }
            if code == "accessibilityPerformEscape" { return .navigation }
        }
        return .other
    }
    var liveFeedbackEligible: Bool {
        guard liveKind == .input else { return false }
        return ["began", "down", "command", "keydown", "mousedown", "pointerdown", "auxclick", "buttons", "callback"].contains(phase)
    }
}
extension ReturnLabReport {
    var liveEvents: [ReturnLabEvent] {
        var seen = Set<String>()
        return events.filter { event in
            guard event.liveKind != .other else { return false }
            return event.dispatchID.map { seen.insert($0).inserted } ?? true
        }
    }
    var lastLiveMarker: ReturnLabEvent? {
        events.filter { $0.source == .manual && $0.phase == "marker" && $0.details["scope"] == "freeCapture" }.max { $0.uptime < $1.uptime }
    }
    func liveEventsSinceMarker(_ marker: ReturnLabEvent) -> [ReturnLabEvent] {
        liveEvents.filter { $0.uptime >= marker.uptime }
    }
}
