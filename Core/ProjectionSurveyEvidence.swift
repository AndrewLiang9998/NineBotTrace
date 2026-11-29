import Foundation

/// System context and operator observations remain separate from received input.
struct ProjectionSurveyEvent: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var epochSeconds: Double
    var uptime: Double
    var kind: String
    var source: String
    var details: [String: String]
}

struct ProjectionSurveyCoverage: Codable, Equatable, Sendable {
    var startEpoch: Double
    var endEpoch: Double
    var active: Bool
    var reason: String
}

struct ProjectionSurveyReport: Codable, Equatable, Sendable {
    static let eventLimit = 2048
    static let coverageLimit = 256
    static let durationLimit: Double = 30 * 60
    var schema = "ProjectionSurvey-v1"
    var id = UUID().uuidString
    var build: String
    var createdEpoch: Double
    var clockAnchor: ReturnLabClock
    var status = "recording"
    var events: [ProjectionSurveyEvent] = []
    var coverage: [ProjectionSurveyCoverage] = []
    var totalEvents = 0
    var droppedEvents = 0
    var droppedCoverage = 0
    var clockDiscontinuities = 0
    var endedEpoch: Double?
    var endReason: String?

    init(build: String, epoch: Double, uptime: Double) {
        self.build = String(build.prefix(64))
        createdEpoch = epoch
        clockAnchor = .init(epochSeconds: epoch, uptime: uptime)
    }

    var validClockAnchor: Bool {
        createdEpoch.isFinite && createdEpoch > 0 && clockAnchor.uptime.isFinite && clockAnchor.uptime >= 0
    }

    @discardableResult
    mutating func append(kind: String, source: String, details: [String: String], uptime: Double) -> Bool {
        guard status == "recording", validClockAnchor, uptime.isFinite,
              uptime >= clockAnchor.uptime,
              ["network", "screen", "audio", "lifecycle", "manual"].contains(kind),
              ["system", "manual"].contains(source),
              (kind == "manual") == (source == "manual") else { return false }
        totalEvents += 1
        events.append(.init(id: totalEvents, epochSeconds: clockAnchor.epoch(at: uptime), uptime: uptime,
                            kind: kind, source: source, details: ReturnLabReport.boundedDetails(details)))
        if events.count > Self.eventLimit {
            let count = events.count - Self.eventLimit
            events.removeFirst(count); droppedEvents += count
        }
        return true
    }

    mutating func setCoverage(active: Bool, reason: String, uptime: Double) {
        guard status == "recording", validClockAnchor, uptime.isFinite, uptime >= clockAnchor.uptime else { return }
        let epoch = clockAnchor.epoch(at: uptime)
        if let last = coverage.indices.last {
            guard epoch >= coverage[last].endEpoch else { return }
            coverage[last].endEpoch = epoch
            if coverage[last].active == active && coverage[last].reason == reason { return }
        }
        coverage.append(.init(startEpoch: epoch, endEpoch: epoch, active: active, reason: String(reason.prefix(64))))
        if coverage.count > Self.coverageLimit { coverage.removeFirst(); droppedCoverage += 1 }
    }

    mutating func finish(reason: String, uptime: Double, interrupted: Bool = false) {
        guard status == "recording", uptime.isFinite, uptime >= clockAnchor.uptime else { return }
        if let last = coverage.indices.last {
            coverage[last].endEpoch = max(coverage[last].endEpoch, clockAnchor.epoch(at: uptime))
        }
        status = interrupted ? "interrupted" : "finished"
        endReason = String(reason.prefix(64)); endedEpoch = clockAnchor.epoch(at: uptime)
    }

    /// Call on resume/tick. Clock changes and expiry close the real record.
    @discardableResult
    mutating func validateClock(epoch: Double, uptime: Double) -> Bool {
        guard status == "recording", validClockAnchor, epoch.isFinite, uptime.isFinite,
              uptime >= clockAnchor.uptime else { return false }
        if !clockAnchor.consistent(epoch: epoch, uptime: uptime) {
            clockDiscontinuities += 1
            finish(reason: "clockDiscontinuity", uptime: uptime, interrupted: true)
            return false
        }
        if uptime - clockAnchor.uptime >= Self.durationLimit {
            finish(reason: "durationLimit", uptime: uptime)
            return false
        }
        return true
    }
}
