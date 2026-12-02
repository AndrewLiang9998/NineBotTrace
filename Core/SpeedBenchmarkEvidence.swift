import Foundation

// A single run contains all sources we can actually observe on this phone.
// Uptime is a receipt clock, not the vehicle's internal sample clock.
struct SpeedReadObservation: Codable, Sendable, Equatable {
    let id: Int
    let stage: String
    let targetHz: Int
    let register: UInt8
    let queuedUptime: Double
    var firstSubmittedUptime: Double?
    var submittedUptime: Double?
    var chunks = 0
    var receivedUptime: Double?
    var source: UInt8?
    var destination: UInt8?
    var command: UInt8?
    var raw: [UInt8]?
    var value: Double?
    var result: String = "queued"
    var wireGeneration: Int? = nil
    var wireCounter: UInt16? = nil // low on-wire serial, not a vehicle sampling clock
    var firstNotificationUptime: Double? = nil
    var writeAcknowledgedUptime: Double? = nil
    var linkID: UUID? = nil // local connection generation, not a vehicle identifier
    var handledUptime: Double? = nil // after decode/optional deferred write ACK
    var stageRunID: UUID? = nil
    var profileID: String? = nil
    var unit: String? = nil
    var associationConfidence: String? = nil // vehicle does not echo local request ID
    var latencyMS: Double? {
        guard let submittedUptime, let receivedUptime, submittedUptime.isFinite, receivedUptime.isFinite, submittedUptime >= 0, receivedUptime <= 1e10, receivedUptime >= submittedUptime else { return nil }
        let result = (receivedUptime - submittedUptime) * 1000
        return result.isFinite ? result : nil
    }
}

struct SpeedRateSummary: Codable, Sendable, Equatable {
    let targetHz: Int
    let elapsed: Double
    let sent: Int
    let received: Int
    let changed: Int
    let actualHz: Double
    let p50MS: Double?
    let p95MS: Double?
    let p99MS: Double?
    let stable: Bool
    static func calculate(rate: Int, elapsed: Double, reads: [SpeedReadObservation], speedRegister:UInt8 = 0x26) -> Self {
        let speed = reads.filter { $0.register == speedRegister }
        let unique = Dictionary(grouping: speed, by: \.id)
        let single = unique.values.filter { $0.count == 1 }.compactMap(\.first)
        // Count actual distinct host receipts, not repeated IDs or callback batches.
        let replies = single.filter { r in
            guard r.result == "accepted", let v = r.value, v.isFinite, (0...300).contains(v),
                  let sent = r.submittedUptime, let received = r.receivedUptime,
                  r.queuedUptime.isFinite, r.queuedUptime >= 0, sent >= r.queuedUptime,
                  received >= sent, r.latencyMS != nil else { return false }
            return true
        }.sorted { ($0.receivedUptime ?? 0) < ($1.receivedUptime ?? 0) }
        let latency = replies.compactMap(\.latencyMS).sorted()
        func quantile(_ p: Double) -> Double? {
            guard !latency.isEmpty else { return nil }
            return latency[max(0, min(latency.count - 1, Int(ceil(Double(latency.count) * p)) - 1))]
        }
        let values = replies.compactMap(\.value)
        let times = replies.compactMap(\.receivedUptime)
        let distinct = Set(times).count
        let changed = distinct == times.count ? zip(values, values.dropFirst()).filter { $0.0 != $0.1 }.count : 0
        let measured = elapsed.isFinite && elapsed > 0 ? Double(distinct) / elapsed : 0
        let sent = single.filter { $0.submittedUptime != nil }.count
        let gaps = zip(times,times.dropFirst()).map { $1-$0 }
        let span = (times.last ?? 0) - (times.first ?? 0)
        let chronological = replies.sorted { ($0.submittedUptime ?? 0) < ($1.submittedUptime ?? 0) }
        let overlap = zip(chronological,chronological.dropFirst()).contains { pair in
            (pair.1.submittedUptime ?? 0) + 0.000001 < (pair.0.receivedUptime ?? 0)
        }
        // A concentrated burst cannot pass the steady-rate gate.
        let validWindow = rate > 0 && elapsed.isFinite && elapsed > 0 && sent >= 8
        let uniqueReceipts = unique.count == speed.count && distinct == replies.count && !overlap
        let allAnswered = latency.count == replies.count && replies.count == sent && sent == speed.count
        let sustained = measured.isFinite && measured >= Double(rate) * 0.85 && span >= elapsed * 0.75
        let withinGap = rate > 0 && (gaps.max() ?? .infinity) <= max(0.1, 2.5 / Double(rate))
        let withinLatency = rate > 0 && (quantile(0.95) ?? .infinity) <= 1000 / Double(rate)
        let stable = validWindow && uniqueReceipts && allAnswered && sustained && withinGap && withinLatency
        return Self(targetHz: rate, elapsed: elapsed.isFinite ? max(0, elapsed) : 0, sent: sent, received: replies.count, changed: changed,
                    actualHz: measured.isFinite ? measured : 0, p50MS: quantile(0.5), p95MS: quantile(0.95), p99MS: quantile(0.99), stable: stable)
    }
}

// Strict semantic matching, independent of CoreBluetooth. There is no explicit
// request ID echoed by the car: timeout terminates this session, never reuses it.
enum SpeedReplyPolicy {
    static let rates = [2, 5, 10, 15, 20, 25, 30, 40, 50]
    static let board: UInt8 = SpeedVehicleProfile.legacyUART.board
    static let phone: UInt8 = SpeedVehicleProfile.legacyUART.phone
    static let speed: UInt8 = SpeedVehicleProfile.legacyUART.speedRegister
    static let power: UInt8 = 0xbd // historical external callers and fixtures
    static func permitsRead(_ register: UInt8) -> Bool { SpeedVehicleProfile.legacyUART.permitsRead(register) }
    static func decode(source: UInt8, destination: UInt8, command: UInt8, register: UInt8,
                       payload: [UInt8], expectedRegister: UInt8, replyCommand: UInt8?) -> Double? {
        SpeedVehicleProfile.legacyUART.decode(source:source,destination:destination,command:command,register:register,
            payload:payload,expectedRegister:expectedRegister,replyCommand:replyCommand)
    }
}


// Used by both the real collector and the host replay tests. No sample is
// invented when permission is missing or a sensor is slow to warm up.
struct SpeedSensorReadiness: Equatable, Sendable {
    let gpsReady: Bool
    let motionReady: Bool
    let locationAuthorization: String
    var ready: Bool { gpsReady && motionReady && locationAuthorization == "precise" }
    static func gpsFresh(_ value: B82RideEvidence.Location) -> Bool {
        value.valid && value.simulatedBySoftware != true && value.speedMPS >= 0 && value.speedAccuracyMPS >= 0 &&
        value.receivedEpoch-value.sampleEpoch >= -0.1 && value.receivedEpoch-value.sampleEpoch <= 2
    }
    // Conservative research threshold, not a statement of absolute ground truth.
    // Keep all raw samples even when they cannot calibrate vehicle speed.
    static func gpsCalibrationCandidate(_ value: B82RideEvidence.Location) -> Bool {
        gpsFresh(value) && value.speedAccuracyMPS <= 2 && value.preciseAuthorization != false
    }
    // Current live reference quality, aligned with desktop strict eligibility.
    // Historical preview/readiness functions remain readable without provenance.
    static func gpsStrictReferenceCandidate(_ value: B82RideEvidence.Location) -> Bool {
        guard gpsCalibrationCandidate(value), value.preciseAuthorization == true,
              value.simulatedBySoftware == false, value.producedByAccessory == false,
              (0...30).contains(value.horizontalAccuracyM), value.speedMPS <= 300 / 3.6 else { return false }
        let age = value.receivedEpoch - value.sampleEpoch
        return age >= 0 && age <= 2
    }
    // Convert the GPS sample wall-clock to an estimated boot-clock using that
    // callback's clock pair. Never interpret this as the vehicle sample time.
    static func gpsSampleUptime(_ value: B82RideEvidence.Location) -> Double {
        value.receivedUptime - (value.receivedEpoch - value.sampleEpoch)
    }
    static func gpsInWindow(_ value: B82RideEvidence.Location, start: Double, end: Double) -> Bool {
        gpsFresh(value) && value.receivedUptime >= start && value.receivedUptime <= end && gpsSampleUptime(value) >= start - 0.000001 && gpsSampleUptime(value) <= end + 0.000001
    }
    static func imuInWindow(_ value: B82RideEvidence.Motion, start: Double, end: Double) -> Bool {
        imuFresh(value) && value.receivedUptime >= start && value.receivedUptime <= end && value.sampleUptime >= start && value.sampleUptime <= end
    }
    static func imuFresh(_ value: B82RideEvidence.Motion) -> Bool {
        value.valid && value.receivedUptime-value.sampleUptime >= -0.1 && value.receivedUptime-value.sampleUptime <= 0.25
    }
    static func assess(now: Double, since: Double = 0, locations: [B82RideEvidence.Location], motion: [B82RideEvidence.Motion], authorization: String) -> Self {
        let gps = Set(locations.filter { gpsCalibrationCandidate($0) && gpsInWindow($0, start: since, end: now) && now-gpsSampleUptime($0) <= 4 }.map(\.sampleEpoch))
        let imu = Set(motion.filter { imuInWindow($0, start: since, end: now) && now-$0.sampleUptime <= 2 }.map(\.sampleUptime))
        return .init(gpsReady: gps.count >= 2, motionReady: imu.count >= 40, locationAuthorization: authorization)
    }
}

enum SpeedRunPolicy {
    static let warmupMinimum: Double = 3
    static let warmupLimit: Double = 15
    static let rideSeconds: Double = 180
    static let rideDurations = [180, 1800, 7200]
    static let rateSeconds: Double = 5
    static let checkpointInterval: Double = 5
    static func remainingRideSeconds(start: Double, now: Double, duration: Double = rideSeconds) -> Int {
        max(0, Int(ceil(duration - max(0, now-start))))
    }
    static func canContinuePhoneOnly(rideStarted: Bool, elapsed: Double, duration: Double = rideSeconds) -> Bool {
        rideStarted && elapsed.isFinite && elapsed >= 0 && elapsed < duration
    }
    static func sweepProgress(index: Int, elapsed: Double) -> Double {
        min(0.99, max(0, (Double(index)*rateSeconds + max(0,elapsed))/(Double(SpeedReplyPolicy.rates.count)*rateSeconds)))
    }
    enum WarmupDecision: Equatable { case wait, advance, review }
    static func warmup(elapsed: Double, readiness: SpeedSensorReadiness) -> WarmupDecision {
        if elapsed >= warmupMinimum && readiness.ready { return .advance }
        return elapsed >= warmupLimit ? .review : .wait
    }
    static func recoveryRate(current: Int, rates: [SpeedRateSummary], elapsed: Double, alreadyUsed: Bool, duration: Double = rideSeconds) -> Int? {
        guard !alreadyUsed, elapsed < duration-5 else { return nil }
        return rates.filter { $0.stable && $0.targetHz <= current }.map(\.targetHz).sorted().last(where: { $0 < current }) ?? current
    }
}

struct SpeedBenchmarkEvidence: Codable, Sendable, Equatable {
    struct Marker: Codable, Sendable, Equatable {
        let uptime: Double
        let kind: String
        let detail: String
    }
    // Optional additions keep B83 archives readable without migration.
    struct Unmatched: Codable, Sendable, Equatable {
        let uptime: Double
        let source: UInt8
        let destination: UInt8
        let command: UInt8
        let register: UInt8
        let payloadBytes: Int
        let rawPrefix: [UInt8]
        let reason: String
    }
    var alignment: SpeedAlignmentReport? = nil
    var externalReference: SpeedCSCStatus? = nil
    var streams: SpeedStreamManifest? = nil
    var sensorExtension: SpeedSensorExtension? = nil
    var captureBuild: String? = nil
    var captureMode: String? = nil
    var diagnosticWithoutRaw: Bool? = nil
    struct Proof: Codable, Sendable, Equatable { let linkID:UUID; let uptime:Double }
    // Last positive observation per state, scoped to the connection where it occurred.
    var proofs: [String:Proof]? = nil
    var vehicleProfileID: String? = nil
    var recoveredAuthEvidence: String? = nil
    var captureProfile: SpeedVehicleProfile? {
        if vehicleProfileID == nil || vehicleProfileID == SpeedVehicleProfile.legacyUART.id { return .legacyUART }
        return vehicleProfileID == SpeedVehicleProfile.mmax2.id ? .mmax2 : nil
    }
    var recoveredRawCounts: [String:Int]? = nil // complete raw stream object counts, not valid vehicle samples
    var recoveredSummaryScope: String? = nil
    // Optional metadata preserves previous Codable archives. Raw stream counts
    // must not be confused with a bounded in-memory preview.
    var speedSummaryScope: String? = nil
    var hasIncompleteSpeedPreview: Bool { omittedReads > 0 || omittedMotion > 0 || omittedLocations > 0 || omittedMarkers > 0 }
    var phoneOnlyAfterBLELoss: Bool? = nil
    var recoverySnapshot: Bool? = nil
    var targetRideEndUptime: Double? = nil
    var sensorCapabilities: SpeedSensorCapabilities? = nil
    var unmatched: [Unmatched]? = nil
    var omittedUnmatched: Int? = nil
    var integrityRejections: Int? = nil
    var notificationErrors: Int? = nil
    var reconnects: Int? = nil
    var quality: SpeedEvidenceQuality? = nil
    var coverage: SpeedCoverage? = nil
    var schema = "SpeedBenchmark-v1"
    let id: UUID
    let createdEpoch: Double
    let startUptime: Double
    var endEpoch: Double?
    var endUptime: Double?
    var stopReason: String?
    var vehicleModel: UInt16?
    var advertisedVersion: UInt8?
    var authVerified = false
    var maximumWriteLength: Int?
    var writeMode: String?
    var observedRSSI: Int?
    var rideSummary: SpeedRideSummary?
    var replyCommand: UInt8?
    var reads: [SpeedReadObservation] = []
    var markers: [Marker] = []
    var rates: [SpeedRateSummary] = []
    var selectedHz: Int?
    var locationAuthorization = "unknown"
    var requestedMotionHz = 100
    var motionAvailable = false
    var locations: [B82RideEvidence.Location] = []
    var motion: [B82RideEvidence.Motion] = []
    var omittedReads = 0
    var omittedMotion = 0
    var omittedLocations = 0
    var motionErrors = 0
    var locationErrors = 0
    var omittedMarkers = 0
    var projectionTiming = "notObservableInStandaloneTrace"
    var fusionTiming = "notObservableInStandaloneTrace"
    var hciConnectionInterval = "notExposedByPublicCoreBluetooth"
    var vehicleSampleClock = "notProvidedByRegisterReply"
    mutating func recordRate(_ summary: SpeedRateSummary) {
        // A stage can finish through the normal path or the failure/stop path.
        // Commit the result once, not twice (including failed first rate).
        guard !rates.contains(where: { $0.targetHz == summary.targetHz }), rates.count < SpeedReplyPolicy.rates.count else { return }
        rates.append(summary)
    }
    var validClosed: Bool {
        guard schema == "SpeedBenchmark-v1", let endEpoch, let endUptime, stopReason != nil, endEpoch.isFinite, endUptime.isFinite,
              createdEpoch.isFinite, createdEpoch >= 0, startUptime.isFinite, startUptime >= 0, endUptime >= startUptime,
              reads.count <= 24000, motion.count <= 40000, locations.count <= 2000, markers.count <= 1000,
              (streams.map { $0.sessionID == id && $0.valid } ?? true),
              (sensorExtension?.valid ?? true),
              (alignment?.valid ?? true),
              (externalReference?.valid ?? true),
              motion.allSatisfy(\.valid), locations.allSatisfy(\.valid), requestedMotionHz == 100,
              endEpoch >= 0, rates.count <= SpeedReplyPolicy.rates.count,
              Set(rates.map(\.targetHz)).count == rates.count, rates.allSatisfy({ SpeedReplyPolicy.rates.contains($0.targetHz) }),
              (captureBuild.map(SpeedCaptureSchema.validBuild) ?? true),
              (captureMode.map { ["connectionOnly","speed"].contains($0) } ?? true),
              (recoveredRawCounts?.allSatisfy { SpeedStreamArchive.names.contains($0.key) && (0...100_000_000).contains($0.value) } ?? true),
              (unmatched?.count ?? 0) <= 512,
              (unmatched ?? []).allSatisfy({ $0.uptime.isFinite && $0.uptime >= startUptime && $0.uptime <= endUptime && $0.payloadBytes >= $0.rawPrefix.count && $0.rawPrefix.count <= 16 }),
              [omittedUnmatched ?? 0, integrityRejections ?? 0, notificationErrors ?? 0, reconnects ?? 0].allSatisfy({ (0...1_000_000).contains($0) }),
              markers.allSatisfy({ $0.uptime.isFinite && $0.uptime >= startUptime && $0.uptime <= endUptime }),
              [omittedReads,omittedMotion,omittedLocations,omittedMarkers,motionErrors,locationErrors].allSatisfy({ (0...100_000_000).contains($0) }) else { return false }
        guard let profile = captureProfile else { return false }
        if let proofs {
            let allowed = ["credentialValidated","sessionAuthenticated","telemetryVerified","captureHealthy","durableReuseVerified"]
            guard proofs.keys.allSatisfy(allowed.contains), proofs.values.allSatisfy({ $0.uptime.isFinite && (startUptime...endUptime).contains($0.uptime) }) else { return false }
        }
        return reads.enumerated().allSatisfy { index, item in
            if let observedProfile = item.profileID {
                guard observedProfile == profile.id, item.unit == profile.unit(for:item.register) else { return false }
                if item.result == "accepted" {
                    guard let src=item.source, let dst=item.destination, let command=item.command, let raw=item.raw, let value=item.value,
                          profile.decode(source:src,destination:dst,command:command,register:item.register,payload:raw,expectedRegister:item.register,replyCommand:nil) == value else { return false }
                }
            }
            return item.id == index+1 && item.queuedUptime.isFinite && item.queuedUptime >= startUptime && item.queuedUptime <= endUptime &&
                (item.value?.isFinite ?? true) &&
                (item.handledUptime.map { $0.isFinite && $0 >= (item.receivedUptime ?? item.queuedUptime) && $0 <= endUptime } ?? true) &&
                (item.firstNotificationUptime.map { $0.isFinite && $0 >= startUptime && $0 <= (item.receivedUptime ?? endUptime) } ?? true) &&
                (item.writeAcknowledgedUptime.map { $0.isFinite && $0 >= (item.submittedUptime ?? item.queuedUptime) && $0 <= endUptime } ?? true) &&
                (item.firstSubmittedUptime.map { $0.isFinite && $0 >= item.queuedUptime && $0 <= endUptime } ?? true) &&
                (item.submittedUptime.map { $0.isFinite && $0 >= item.queuedUptime && $0 <= endUptime } ?? true) &&
                (item.receivedUptime.map { $0.isFinite && $0 >= (item.submittedUptime ?? item.queuedUptime) && $0 <= endUptime } ?? true) &&
                (0...255).contains(item.chunks) && profile.permitsRead(item.register) &&
                (item.result != "accepted" || (item.receivedUptime != nil && item.submittedUptime != nil && item.value != nil && item.raw?.count == Int(profile.readLength)))
        }
    }
    var incomplete: Bool {
        if diagnosticWithoutRaw == true { return true }
        if captureMode == "connectionOnly" {
            return streams?.complete != true || recoverySnapshot == true || !authVerified ||
                !reads.contains { $0.register == captureProfile?.speedRegister && $0.result == "accepted" } ||
                !["operatorStopped","readyTimeout","completed","background","leftView","connectionVerified"].contains(stopReason ?? "") ||
                (omittedUnmatched ?? 0) > 0 || omittedReads > 0 || omittedMarkers > 0
        }
        return (streams?.complete == false) || (sensorExtension?.incomplete == true) || phoneOnlyAfterBLELoss == true || recoverySnapshot == true || (quality?.usableForCalibration == false) || (omittedUnmatched ?? 0) > 0 || !authVerified || !reads.contains { $0.register == captureProfile?.speedRegister && $0.result == "accepted" } || (rideSummary?.vehicleReplies ?? 0) == 0 || (rideSummary?.vehicleChangedValues ?? 0) == 0 || (rideSummary?.gpsValidSamples ?? 0) == 0 || rideSummary?.motionObservedHz == nil || omittedReads + omittedMotion + omittedLocations + omittedMarkers + motionErrors + locationErrors > 0 || stopReason != "completed" }
}

// Derived only from the riding interval, never inflated by the stationary
// frequency sweep. GPS/IMU update rates are observed, not hardware promises.
struct SpeedRideSummary: Codable, Sendable, Equatable {
    let vehicleReplies: Int
    let vehicleChangedValues: Int
    let vehicleMaxKPH: Double?
    let vehicleActualHz: Double?
    let gpsValidSamples: Int
    let gpsMaxKPH: Double?
    let gpsObservedHz: Double?
    let motionObservedHz: Double?
    let speedSourceCoverage: String
    static func calculate(_ evidence: SpeedBenchmarkEvidence) -> Self? {
        guard let start = evidence.markers.first(where: { $0.kind == "rideStart" })?.uptime,
              let closed = evidence.endUptime, closed > start else { return nil }
        let end = min(closed, evidence.targetRideEndUptime ?? closed)
        guard end > start else { return nil }
        let replies = evidence.reads.filter { $0.stage == "ride" && $0.register == evidence.captureProfile?.speedRegister && $0.result == "accepted" && $0.receivedUptime.map { $0 >= start && $0 <= end } == true }
        let v = replies.compactMap(\.value)
        let gps = evidence.locations.filter { SpeedSensorReadiness.gpsInWindow($0, start: start, end: end) }
        let motion = evidence.motion.filter { SpeedSensorReadiness.imuInWindow($0, start: start, end: end) }
        func observedHz(_ times: [Double]) -> Double? {
            let unique = Array(Set(times)).sorted()
            guard unique.count >= 2, let first = unique.first, let last = unique.last, last > first else { return nil }
            return Double(unique.count-1)/(last-first)
        }
        return .init(vehicleReplies: replies.count, vehicleChangedValues: zip(v,v.dropFirst()).filter { $0.0 != $0.1 }.count,
                     vehicleMaxKPH: v.max(), vehicleActualHz: evidence.omittedReads == 0 ? Double(replies.count)/(end-start) : nil, gpsValidSamples: Set(gps.map(\.sampleEpoch)).count,
                     gpsMaxKPH: gps.map { $0.speedMPS * 3.6 }.max(), gpsObservedHz: evidence.omittedLocations == 0 ? observedHz(gps.map(\.sampleEpoch)) : nil,
                     motionObservedHz: evidence.omittedMotion == 0 ? observedHz(motion.map(\.sampleUptime)) : nil,
                     speedSourceCoverage: evidence.hasIncompleteSpeedPreview ? "boundedPreviewOnly; recompute from complete raw streams" : "compare aligned samples; GPS is not independent ground truth; a flat register does not prove saturation")
    }
}


// Derived quality uses physical observations rather than requested sample rates.
// A report with no ground-truth reference cannot establish absolute accuracy.
struct SpeedEvidenceQuality: Codable, Sendable, Equatable {
    let rideSeconds: Double
    let speedRequests: Int
    let speedReplies: Int
    let speedReplyFraction: Double
    let maxSpeedGapMS: Double?
    let gpsFreshUnique: Int
    let gpsStaleOrInvalid: Int
    let imuFreshUnique: Int
    let imuActualHz: Double?
    let imuMaxGapMS: Double?
    let clockDiscontinuities: Int
    let lowSpeedOnly: Bool
    let usableForCalibration: Bool
    static func calculate(_ e: SpeedBenchmarkEvidence) -> Self {
        let start = e.markers.first(where: { $0.kind == "rideStart" })?.uptime ?? (e.endUptime ?? e.startUptime)
        let closed = e.endUptime ?? start
        let end = min(closed, e.targetRideEndUptime ?? closed)
        let duration = max(0, end-start)
        let reads = e.reads.filter { $0.stage == "ride" && $0.register == e.captureProfile?.speedRegister && $0.queuedUptime >= start && $0.queuedUptime <= end }
        let good = reads.filter { $0.result == "accepted" && $0.value != nil && $0.receivedUptime.map { $0 >= start && $0 <= end } == true }
        let receipts = good.compactMap(\.receivedUptime).sorted()
        func maxGap(_ stamps: [Double]) -> Double? { zip(stamps, stamps.dropFirst()).map { ($1-$0)*1000 }.max() }
        let locations = e.locations.filter { $0.receivedUptime >= start && $0.receivedUptime <= end }
        let fresh = locations.filter { SpeedSensorReadiness.gpsInWindow($0, start: start, end: end) }
        let uniqueGPS = Set(fresh.map(\.sampleEpoch)).count
        let imu = Array(Set(e.motion.filter { SpeedSensorReadiness.imuInWindow($0, start: start, end: end) }.map(\.sampleUptime))).sorted()
        let hz: Double? = imu.count > 1 && imu.last! > imu.first! ? Double(imu.count-1)/(imu.last!-imu.first!) : nil
        let clockOffsets = locations.map { ($0.receivedUptime, $0.receivedEpoch-$0.receivedUptime) } + e.motion.filter { $0.receivedUptime >= start && $0.receivedUptime <= end }.map { ($0.receivedUptime, $0.receivedEpoch-$0.receivedUptime) }
        let sorted = clockOffsets.sorted { $0.0 < $1.0 }
        let discontinuities = zip(sorted,sorted.dropFirst()).filter { abs($1.1-$0.1) > 0.25 }.count
        let fraction = reads.isEmpty ? 0 : Double(good.count)/Double(reads.count)
        let lowOnly = max(good.compactMap(\.value).max() ?? 0, fresh.map { $0.speedMPS*3.6 }.max() ?? 0) <= 25
        let coverage = receipts.first.map { first in (receipts.last ?? first)-first } ?? 0
        // Conservative calibration readiness, not a certification. Raw partial
        // evidence is still exportable and useful for fault investigation.
        let coverageQuality = SpeedCoverage.calculate(e)
        let usable = !e.hasIncompleteSpeedPreview && coverageQuality?.calibrationCoverageOK == true && duration >= 30 && fraction >= 0.95 && coverage >= duration*0.8 && uniqueGPS >= 10 && (hz ?? 0) >= 40 && discontinuities == 0 && e.locationAuthorization == "precise" && (e.rideSummary?.vehicleChangedValues ?? 0) > 0
        return .init(rideSeconds: duration, speedRequests: reads.count, speedReplies: good.count, speedReplyFraction: fraction,
                     maxSpeedGapMS: maxGap(receipts), gpsFreshUnique: uniqueGPS, gpsStaleOrInvalid: locations.count-uniqueGPS,
                     imuFreshUnique: imu.count, imuActualHz: hz, imuMaxGapMS: maxGap(imu), clockDiscontinuities: discontinuities,
                     lowSpeedOnly: lowOnly, usableForCalibration: usable)
    }
}


// Separate presence, sustained coverage and actual motion. Gaps include the
// beginning/end of the ride so short bursts cannot look like a complete run.
struct SpeedCoverage: Codable, Equatable, Sendable {
    let rideSeconds: Double
    let speedMaxGapMS: Double?
    let gpsMaxGapMS: Double?
    let imuMaxGapMS: Double?
    let speedMovingSamples: Int
    let gpsMovingSamples: Int
    let powerReplies: Int
    let gpsCalibrationSamples: Int
    let gpsAccuracyP95MPS: Double?
    let gpsAbove25Samples: Int
    let vehicleAbove25Samples: Int
    let stationaryMovingSamples: Int
    let calibrationCoverageOK: Bool
    static func calculate(_ e: SpeedBenchmarkEvidence) -> Self? {
        guard let start = e.markers.first(where: { $0.kind == "rideStart" })?.uptime,
              let closed = e.endUptime, closed > start else { return nil }
        let end = min(closed, e.targetRideEndUptime ?? closed)
        guard end > start else { return nil }
        let duration = end-start
        let reads = e.reads.filter { $0.stage == "ride" && $0.result == "accepted" && $0.receivedUptime.map { $0 >= start && $0 <= end } == true }
        let speed = reads.filter { $0.register == e.captureProfile?.speedRegister }
        let gps = e.locations.filter { SpeedSensorReadiness.gpsInWindow($0, start: start, end: end) }
        let imu = e.motion.filter { SpeedSensorReadiness.imuInWindow($0, start: start, end: end) }
        func gap(_ input: [Double]) -> Double? {
            guard !input.isEmpty else { return nil }
            let t = [start] + Array(Set(input)).sorted() + [end]
            return zip(t,t.dropFirst()).map { ($1-$0)*1000 }.max()
        }
        let uniqueGPS = Dictionary(grouping: gps, by: \.sampleEpoch).values.compactMap { $0.min(by: { $0.receivedUptime < $1.receivedUptime }) }
        let uniqueIMU = Dictionary(grouping: imu, by: \.sampleUptime).values.compactMap { $0.min(by: { $0.receivedUptime < $1.receivedUptime }) }
        let calibrationGPS = uniqueGPS.filter { SpeedSensorReadiness.gpsCalibrationCandidate($0) }
        let accuracy = uniqueGPS.map(\.speedAccuracyMPS).sorted()
        let p95Accuracy: Double? = accuracy.isEmpty ? nil : accuracy[max(0, Int(ceil(Double(accuracy.count)*0.95))-1)]
        let s = gap(speed.compactMap(\.receivedUptime)), g = gap(calibrationGPS.map(SpeedSensorReadiness.gpsSampleUptime)), m = gap(uniqueIMU.map(\.sampleUptime))
        let sm = speed.filter { ($0.value ?? 0) > 2 }.count
        let gm = calibrationGPS.filter { $0.speedMPS*3.6 > 2 }.count
        let powerReplies = reads.filter { $0.register == e.captureProfile?.powerRegister }.count
        let gpsAbove25 = uniqueGPS.filter { $0.speedMPS * 3.6 > 25 }.count
        let vehicleAbove25 = speed.filter { ($0.value ?? 0) > 25 }.count
        let stationaryMoving = e.reads.filter { sample in
            sample.stage.hasPrefix("rate-") && sample.register == e.captureProfile?.speedRegister && sample.result == "accepted" && (sample.value ?? 0) > 2
        }.count
        let gapsOK = (s ?? Double.infinity) <= 1500 && (g ?? Double.infinity) <= 5000 && (m ?? Double.infinity) <= 500
        let coverageOK = !e.hasIncompleteSpeedPreview && duration >= 30 && gapsOK && sm >= 5 && gm >= 3 && calibrationGPS.count >= 10 && e.phoneOnlyAfterBLELoss != true
        return Self(rideSeconds: duration, speedMaxGapMS: s, gpsMaxGapMS: g, imuMaxGapMS: m,
                    speedMovingSamples: sm, gpsMovingSamples: gm, powerReplies: powerReplies,
                    gpsCalibrationSamples: calibrationGPS.count, gpsAccuracyP95MPS: p95Accuracy,
                    gpsAbove25Samples: gpsAbove25, vehicleAbove25Samples: vehicleAbove25,
                    stationaryMovingSamples: stationaryMoving, calibrationCoverageOK: coverageOK)
    }
}


// Metadata only; no coordinates, account, credentials or raw identity.
struct SpeedSensorCapabilities: Codable, Sendable, Equatable {
    var motionAvailable: Bool
    var accelerometerAvailable: Bool
    var gyroAvailable: Bool
    var referenceFrame: String
    var requestedHz: Int
    var locationServicesEnabled: Bool? // permission and actual samples are separate
}


extension SpeedBenchmarkEvidence {
    mutating func closeEvidence(at uptime: Double, epoch: Double, reason: String, recovery: Bool = false) {
        endUptime = uptime; endEpoch = epoch; stopReason = reason
        recoverySnapshot = recovery ? true : nil
        speedSummaryScope = hasIncompleteSpeedPreview ? "boundedPreviewOnlyUseRawStreams" : "retainedPreviewNotPhysicalGroundTruth"
        rideSummary = SpeedRideSummary.calculate(self)
        coverage = SpeedCoverage.calculate(self)
        quality = SpeedEvidenceQuality.calculate(self)
    }
}

// Live feedback is a separate view of retained observations, NOT a simulation
// of the requested frequency. Windows reset at phase boundaries. The same
// reducer is used by the sensor buffer, vehicle callbacks and host replay.
struct SpeedLiveSignal: Equatable, Sendable {
    enum State: Equatable, Sendable { case waiting, receiving, stale, poorQuality, paused, unavailable }
    var rawCount = 0
    var validCount = 0
    var omitted = 0
    var lastValid: Double?
    var lastRaw: Double?
    var recentHz: Double?
    var lastValue: Double?
    var state: State = .waiting
}

struct SpeedLiveAccumulator: Sendable {
    private(set) var start: Double = 0
    private var rawCount = 0
    private var omitted = 0
    private var accepted: Set<Double> = []
    private var receipts: [Double] = []
    private var lastRaw: Double?
    private var lastValid: Double?
    private var lastReceipt: Double?
    private var lastValue: Double?
    mutating func reset(at now: Double) { self = Self(); start = now }
    // A new link may reuse the previous run but not the previous live value.
    mutating func invalidateFreshness() { lastValid = nil; lastReceipt = nil; lastValue = nil; lastRaw = nil; receipts = [] }
    mutating func noteOmitted() { omitted += 1 }
    mutating func record(sample: Double, received: Double, usable: Bool, retained: Bool, value: Double? = nil, identity: Double? = nil) {
        guard sample.isFinite, received.isFinite, received >= start else { return }
        if !retained { noteOmitted(); return }
        rawCount += 1
        lastRaw = max(lastRaw ?? received, received)
        guard usable, sample >= start, sample <= received + 0.1,
              (identity ?? sample).isFinite, accepted.insert(identity ?? sample).inserted else { return }
        receipts.append(sample)
        receipts.removeAll { received - $0 > 5 }
        // A late batch may be valid history, but must not replace a newer live reading.
        if lastValid.map({ sample >= $0 }) ?? true {
            lastValid = sample; lastReceipt = received; lastValue = value
        }
    }
    func snapshot(now: Double, freshFor: Double, active: Bool, unavailable: Bool = false) -> SpeedLiveSignal {
        let recent = Set(receipts.filter { now >= $0 && now - $0 <= 5 }).sorted()
        let hz: Double? = recent.count >= 2 && recent.last! > recent.first! ? Double(recent.count-1)/(recent.last!-recent.first!) : nil
        let fresh = lastValid.map { now - $0 >= -0.1 && now - $0 <= freshFor } == true && lastReceipt.map { now - $0 >= 0 && now - $0 <= freshFor } == true
        let state: SpeedLiveSignal.State
        if unavailable { state = .unavailable }
        else if !active { state = .paused }
        else if fresh { state = .receiving }
        else if lastRaw.map({ now - $0 <= freshFor }) == true { state = .poorQuality }
        else if rawCount > 0 { state = .stale }
        else if now - start >= freshFor { state = .stale }
        else { state = .waiting }
        return .init(rawCount: rawCount, validCount: accepted.count, omitted: omitted, lastValid: lastValid,
                     lastRaw: lastRaw, recentHz: active && !unavailable && fresh ? hz : nil,
                     lastValue: state == .receiving ? lastValue : nil, state: state)
    }
}

struct SpeedLiveFeedback: Equatable, Sendable {
    var vehicle = SpeedLiveSignal()
    var gps = SpeedLiveSignal()
    var imu = SpeedLiveSignal()
    var power = SpeedLiveSignal()
    var requests = 0
    var timeouts = 0
    var integrityErrors = 0
    var lastLatencyMS: Double?
}

// Actual counts for the saved result, including failed/no-ride/recovered runs.
// Do not infer a successful ride from a finished progress bar or an existing ZIP.
struct SpeedFinalCounts: Equatable, Sendable {
    let scope: String
    let vehicle: Int
    let gps: Int
    let imu: Int
    let power: Int
    static func calculate(_ e: SpeedBenchmarkEvidence) -> Self {
        if e.rideSummary != nil, let q = e.quality {
            return .init(scope: e.hasIncompleteSpeedPreview ? "骑行摘要（部分样本，完整统计请分析 ZIP）" : "骑行有效记录", vehicle: q.speedReplies,
                         gps: e.coverage?.gpsCalibrationSamples ?? q.gpsFreshUnique,
                         imu: q.imuFreshUnique, power: e.coverage?.powerReplies ?? 0)
        }
        return .init(scope: e.hasIncompleteSpeedPreview ? "连接 / 停车摘要（部分样本）" : "连接 / 停车有效记录（未完成骑行）",
                     vehicle: e.reads.filter { $0.register == e.captureProfile?.speedRegister && $0.result == "accepted" && $0.value != nil }.count,
                     gps: Set(e.locations.filter { SpeedSensorReadiness.gpsCalibrationCandidate($0) }.map(\.sampleEpoch)).count,
                     imu: Set(e.motion.filter { SpeedSensorReadiness.imuFresh($0) }.map(\.sampleUptime)).count,
                     power: e.reads.filter { $0.register == e.captureProfile?.powerRegister && $0.result == "accepted" && $0.value != nil }.count)
    }
}

// Build labels are provenance only; version-independent schema bounds are above.
enum SpeedCaptureSchema {
    static func validBuild(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 64 else { return false }
        return value.range(of: #"^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}-B[0-9]{1,9}$"#, options:.regularExpression) != nil
    }
}


/// Public-share representation is built from an allowlist, never a filtered
/// raw JSON object. Counts are from bounded report preview, not full raw streams.
struct SpeedPublicDiagnostic: Codable, Sendable, Equatable {
    let schema: String
    let exporter: String
    let outcome: String
    let authenticationConfirmed: Bool
    let durableReuseObserved: Bool
    let previewCounts: [String: Int]
    let stageCounts: [String: Int]
    let omittedPreview: Bool
    let diagnosticWithoutRaw: Bool
    let transportCounts: [String: Int]
    let firstMilestoneOffsetSeconds: [String: Int]
    init(report: SpeedBenchmarkEvidence) {
        schema = "TracePublicDiagnostic-v1"; exporter = "0.9.80-B108"
        let reasons: Set<String> = ["pairTimeout", "pairWriteBlocked", "pConfirmTimeout", "pairSendFailed", "ownerDecisionTimeout", "ownerDecisionRequired", "pendingCandidateMissing", "authenticationUnconfirmed", "authenticationRejected", "authNotSubmitted", "storedAuthorizationUnconfirmed", "recoveryAuthUnavailable", "systemPairingRemoved", "identityMismatch", "identityStoreUnavailable", "keychainWriteFailed", "unsupportedProfile", "preTimeout", "notFound", "connectTimeout", "streamSetupFailed", "streamStorageFailure", "streamAdmissionFailure", "streamReadinessFailed", "bluetoothUnavailable", "radioUnavailable", "preWriteBlocked", "authWriteBlocked", "writeFailed", "handshakeSendFailed", "handshakeError", "keychainOrPre", "identitySaveFailed", "connectFailed", "disconnected", "discoveryTimeout", "serviceMissing", "characteristicMissing", "subscriptionFailed", "servicesChanged", "previousDisconnectPending", "radioReset", "transportOverload", "lifecycleWriteFailed", "profileUnconfirmed", "identityMissing", "completed", "operatorStopped", "background", "viewLeft"]
        outcome = report.stopReason.flatMap { reasons.contains($0) ? $0 : nil } ?? "other"
        authenticationConfirmed = report.authVerified
        durableReuseObserved = report.proofs?["durableReuseVerified"] != nil
        previewCounts = ["reads": report.reads.count, "motion": report.motion.count, "locations": report.locations.count, "reconnects": max(0, report.reconnects ?? 0)]
        let kinds: Set<String> = ["preAttempt", "preReply", "authTransmission", "auth", "pairRequest", "pairRequestSubmitted", "pairReply", "setupRecoveryAvailable", "systemPairingRemoved", "handshakeWriteCompleted", "handshakeTransportBlocked", "vehicleProtocolResponse", "linkRecovery"]
        var counts: [String: Int] = [:]
        for item in report.markers where kinds.contains(item.kind) { counts[item.kind, default: 0] += 1 }
        stageCounts = counts
        omittedPreview = report.hasIncompleteSpeedPreview
        diagnosticWithoutRaw = report.diagnosticWithoutRaw == true
        // Only fixed event names and known stage prefixes; never copy free-form
        // text, identifiers, absolute timestamps, or payloads into public output.
        var tx: [String:Int] = [:]
        var offsets: [String:Int] = [:]
        for item in report.markers {
            if item.kind == "handshakeWriteCompleted" {
                for stage in ["PRE", "SET", "AUTH"] where item.detail.uppercased().hasPrefix("STAGE=\(stage);") {
                    tx[stage + "Completed",default:0] += 1
                    if item.detail.contains("acknowledged=true") { tx[stage + "Acknowledged",default:0] += 1 }
                }
            } else if item.kind == "handshakeTransportBlocked" { tx["blocked",default:0] += 1 }
            else if item.kind == "pairRequestSubmitted" { tx["SETSubmitted",default:0] += 1 }
            let relative = item.uptime - report.startUptime
            if ["preReply", "pairReply", "vehicleProtocolResponse"].contains(item.kind), offsets[item.kind] == nil,
               relative.isFinite, relative >= 0, relative <= 86400 {
                offsets[item.kind] = Int(relative.rounded(.down))
            }
        }
        transportCounts = tx
        firstMilestoneOffsetSeconds = offsets
    }
    func json() throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
