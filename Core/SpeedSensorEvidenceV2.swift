import Foundation

// Raw APIs and Apple's fused DeviceMotion are deliberately separate streams.
// A requested rate is not a promise; all observed rates use sample timestamps.
struct SpeedRawVectorSample: Codable, Sendable, Equatable {
    let sensor: String
    let sampleUptime: Double
    let receivedUptime: Double
    let receivedEpoch: Double
    let vector: [Double]
    let unit: String
    var valid: Bool {
        [sampleUptime, receivedUptime, receivedEpoch].allSatisfy { $0.isFinite && $0 >= 0 } &&
        vector.count == 3 && vector.allSatisfy(\.isFinite) &&
        ((sensor == "accelerometer" && unit == "gIncludingGravity") || (sensor == "gyroscope" && unit == "radPerSecondUncorrected"))
    }
}

struct SpeedBarometerSample: Codable, Sendable, Equatable {
    let segmentID: UUID
    let sampleUptime: Double
    let receivedUptime: Double
    let receivedEpoch: Double
    let relativeAltitudeM: Double
    let pressureKPa: Double
    var valid: Bool { [sampleUptime,receivedUptime,receivedEpoch].allSatisfy { $0.isFinite && $0 >= 0 } && relativeAltitudeM.isFinite && pressureKPa.isFinite && pressureKPa > 0 }
}

struct SpeedRelativeDisplacement: Codable, Sendable, Equatable {
    let eastM: Double
    let northM: Double
    let combinedHorizontalUncertaintyM: Double
    var method: String = "localTangentApproximationNotSpeedGroundTruth"
}

// Absolute coordinates live only in this non-Codable, run-local projector.
// A relative route is still location-related data; it is not called anonymous.
struct SpeedLocalDisplacementProjector: Sendable {
    private var origin: (latitude: Double, longitude: Double, accuracy: Double)?
    mutating func reset() { origin = nil }
    mutating func project(latitude: Double, longitude: Double, accuracy: Double) -> SpeedRelativeDisplacement? {
        guard latitude.isFinite, longitude.isFinite, accuracy.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude), (0...30).contains(accuracy) else { return nil }
        if origin == nil { origin = (latitude, longitude, accuracy) }
        guard let origin else { return nil }
        let radians = Double.pi / 180, earthRadius = 6_371_000.0
        let north = (latitude-origin.latitude) * radians * earthRadius
        var longitudeDelta = longitude-origin.longitude
        if longitudeDelta > 180 { longitudeDelta -= 360 }
        if longitudeDelta < -180 { longitudeDelta += 360 }
        let scale = cos((latitude+origin.latitude) * 0.5 * radians)
        guard abs(scale) > 0.001 else { return nil }
        let east = longitudeDelta * radians * earthRadius * scale
        guard hypot(east,north) <= 10_000 else { return nil }
        return .init(eastM: east, northM: north, combinedHorizontalUncertaintyM: origin.accuracy+accuracy)
    }
}

struct SpeedGPSObservation: Codable, Sendable, Equatable {
    let location: B82RideEvidence.Location
    let batchID: UUID
    let batchIndex: Int
    let batchCount: Int
    let altitudeM: Double?
    let verticalAccuracyM: Double?
    let ellipsoidalAltitudeM: Double?
    let relativeDisplacement: SpeedRelativeDisplacement?
    var absoluteCoordinatesStored: Bool = false
    var timeMapping: String = "sampleWallClockMappedByCallbackWallUptimePairNotHardwareSynchronization"
}

struct SpeedSensorClockAnchor: Codable, Sendable, Equatable {
    let sensor: String
    let sampleTime: Double
    let sampleClock: String
    let receivedUptime: Double
    let receivedEpoch: Double
    let wallMinusUptime: Double
    let estimatedReceiptDelayMS: Double
    let wallClockDiscontinuity: Bool
    let sensorClockAnomaly: Bool
}

struct SpeedSensorClockSummary: Codable, Sendable, Equatable {
    var anchors = 0
    var wallDiscontinuities = 0
    var sensorClockAnomalies = 0
    var maxWallOffsetStepMS: Double = 0
    var mappingNote = "Wall-to-uptime pairs are observations. CoreMotion boot time and app uptime require continuity checks; vehicle sample clock is unknown."
}

struct SpeedSensorClockTracker: Sendable {
    private var wallOffset: Double?
    private var lastAnchorBySensor: [String: Double] = [:]
    private var lastSampleBySensor: [String: Double] = [:]
    private var clockAnomalyActive: Set<String> = []
    private(set) var summary = SpeedSensorClockSummary()
    mutating func record(sensor: String, sample: Double, received: Double, epoch: Double, sampleIsWallClock: Bool = false, force: Bool = false) -> SpeedSensorClockAnchor? {
        guard [sample,received,epoch].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let offset = epoch-received
        let step = wallOffset.map { abs(offset-$0) } ?? 0
        let wallJump = step > 0.25
        summary.maxWallOffsetStepMS = max(summary.maxWallOffsetStepMS,step*1000)
        if wallJump { summary.wallDiscontinuities += 1 }
        wallOffset = offset
        let delay = sampleIsWallClock ? epoch-sample : received-sample
        let backwards = lastSampleBySensor[sensor].map { sample < $0-0.001 } ?? false
        let anomaly = backwards || delay < -0.1 || (!sampleIsWallClock && delay > 5)
        let becameAnomalous = anomaly && !clockAnomalyActive.contains(sensor)
        if becameAnomalous { summary.sensorClockAnomalies += 1; clockAnomalyActive.insert(sensor) }
        if !anomaly { clockAnomalyActive.remove(sensor) }
        lastSampleBySensor[sensor] = max(sample,lastSampleBySensor[sensor] ?? sample)
        guard force || wallJump || becameAnomalous || received-(lastAnchorBySensor[sensor] ?? -.infinity) >= 1 else { return nil }
        lastAnchorBySensor[sensor] = received; summary.anchors += 1
        return .init(sensor: sensor, sampleTime: sample, sampleClock: sampleIsWallClock ? "unixEpoch" : "CoreMotionBootSeconds",
                     receivedUptime: received, receivedEpoch: epoch, wallMinusUptime: offset,
                     estimatedReceiptDelayMS: delay*1000, wallClockDiscontinuity: wallJump, sensorClockAnomaly: anomaly)
    }
}

struct SpeedSensorStreamSummary: Codable, Sendable, Equatable {
    var callbacks = 0
    var uniqueSamples = 0
    var freshSamples = 0
    var duplicateSamples = 0
    var outOfOrderSamples = 0
    var invalidSamples = 0
    var callbackErrors = 0
    var streamRejected = 0
    var firstSample: Double?
    var lastSample: Double?
    var observedHz: Double?
    var maxActiveGapMS: Double?
    var meanReceiptDelayMS: Double?
    var maxReceiptDelayMS: Double?
    var valid: Bool {
        [callbacks,uniqueSamples,freshSamples,duplicateSamples,outOfOrderSamples,invalidSamples,callbackErrors,streamRejected].allSatisfy { (0...1_000_000).contains($0) } &&
        freshSamples <= uniqueSamples && uniqueSamples+duplicateSamples+outOfOrderSamples+invalidSamples+callbackErrors <= callbacks &&
        [firstSample,lastSample,observedHz,maxActiveGapMS,meanReceiptDelayMS,maxReceiptDelayMS].allSatisfy { $0.map { $0.isFinite && $0 >= 0 } ?? true } &&
        (firstSample == nil || lastSample == nil || lastSample! >= firstSample!)
    }
}

struct SpeedSensorRateAccumulator: Sendable {
    private(set) var summary = SpeedSensorStreamSummary()
    private var lastInSegment: Double?
    private var intervals = 0
    private var span: Double = 0
    private var delayTotal: Double = 0
    private var delays = 0
    mutating func beginSegment() { lastInSegment = nil }
    mutating func error() { summary.callbacks += 1; summary.callbackErrors += 1 }
    mutating func record(sample: Double, received: Double, valid: Bool, streamAccepted: Bool, freshness: Double = 0.25) {
        summary.callbacks += 1
        if !streamAccepted { summary.streamRejected += 1 }
        guard valid, sample.isFinite, received.isFinite, sample >= 0, received >= 0 else { summary.invalidSamples += 1; return }
        if let previous = summary.lastSample {
            if sample == previous { summary.duplicateSamples += 1; return }
            if sample < previous { summary.outOfOrderSamples += 1; return }
        }
        if let last = lastInSegment {
            let interval = sample-last
            intervals += 1; span += interval
            summary.maxActiveGapMS = max(summary.maxActiveGapMS ?? 0,interval*1000)
        }
        lastInSegment = sample
        summary.uniqueSamples += 1
        summary.firstSample = min(summary.firstSample ?? sample,sample)
        summary.lastSample = max(summary.lastSample ?? sample,sample)
        let delay = received-sample
        if delay >= -0.1 && delay <= freshness { summary.freshSamples += 1 }
        if delay >= 0 {
            delays += 1; delayTotal += delay*1000
            summary.meanReceiptDelayMS = delayTotal/Double(delays)
            summary.maxReceiptDelayMS = max(summary.maxReceiptDelayMS ?? 0,delay*1000)
        }
        summary.observedHz = intervals > 0 && span > 0 ? Double(intervals)/span : nil
    }
}

struct SpeedSensorGeneration: Sendable {
    private(set) var token = UUID()
    private(set) var active = false
    mutating func begin() -> UUID { token = UUID(); active = true; return token }
    mutating func stop() { active = false; token = UUID() }
    func accepts(_ ticket: UUID) -> Bool { active && token == ticket }
}

struct SpeedSensorMoments: Sendable {
    private(set) var count = 0
    private(set) var mean = [Double](repeating: 0,count: 3)
    private var m2 = [Double](repeating: 0,count: 3)
    mutating func add(_ v: [Double]) {
        guard v.count == 3, v.allSatisfy(\.isFinite) else { return }
        count += 1
        for i in 0..<3 { let d = v[i]-mean[i]; mean[i] += d/Double(count); m2[i] += d*(v[i]-mean[i]) }
    }
    var standardDeviation: [Double] { count > 1 ? m2.map { sqrt(max(0,$0/Double(count-1))) } : [0,0,0] }
}

struct SpeedStaticCalibrationSummary: Codable, Sendable, Equatable {
    let samples: Int
    let durationSeconds: Double
    let ready: Bool
    let meanUserAccelerationG: [Double]
    let accelerationStdDevG: [Double]
    let meanRotationRadPerSecond: [Double]
    let meanGravityG: [Double]
    var note: String = "Low-motion parked segment; not an absolute speed reference or proof the vehicle is stationary. Values are diagnostic and never integrated into displayed vehicle speed."
}

struct SpeedStaticCalibration: Sendable {
    private var acceleration = SpeedSensorMoments(), rotation = SpeedSensorMoments(), gravity = SpeedSensorMoments()
    private var start: Double?, last: Double?
    private(set) var frozen = false
    mutating func freeze() { frozen = true }
    mutating func record(_ motion: B82RideEvidence.Motion) {
        guard !frozen, motion.valid else { return }
        let normA = sqrt(motion.accelerationG.reduce(0) { $0+$1*$1 })
        let normR = sqrt(motion.rotationRadPerSecond.reduce(0) { $0+$1*$1 })
        guard normA <= 0.04, normR <= 0.05 else { resetWindow(); return }
        if let last, motion.sampleUptime <= last || motion.sampleUptime-last > 0.2 { resetWindow() }
        if start == nil { start = motion.sampleUptime }
        last = motion.sampleUptime
        acceleration.add(motion.accelerationG); rotation.add(motion.rotationRadPerSecond); gravity.add(motion.gravityG)
    }
    private mutating func resetWindow() { acceleration = .init(); rotation = .init(); gravity = .init(); start = nil; last = nil }
    var summary: SpeedStaticCalibrationSummary {
        let duration = max(0,(last ?? 0)-(start ?? 0))
        return .init(samples: acceleration.count, durationSeconds: duration, ready: acceleration.count >= 200 && duration >= 2,
                     meanUserAccelerationG: acceleration.mean, accelerationStdDevG: acceleration.standardDeviation,
                     meanRotationRadPerSecond: rotation.mean, meanGravityG: gravity.mean)
    }
}

struct SpeedMotionPhaseEvent: Codable, Sendable, Equatable {
    let phase: String
    let sampleUptime: Double
    let source: String
    let observedSpeedKPH: Double
    let estimatedAccelerationMPS2: Double?
    var confidence: String = "GPSRelativeClassificationNotIndependentGroundTruth"
}

struct SpeedMotionPhaseTracker: Sendable {
    private(set) var phase = "waitingForFreshSpeed"
    private(set) var observedPhases: [String] = []
    private var last: (sample: Double,speed: Double)?
    private var candidate = "", candidateCount = 0
    mutating func record(speedKPH: Double, sample: Double, usable: Bool, speedAccuracyKPH: Double = 0) -> SpeedMotionPhaseEvent? {
        guard usable, speedKPH.isFinite, sample.isFinite, speedKPH >= 0, sample >= 0 else { return nil }
        guard speedAccuracyKPH.isFinite, speedAccuracyKPH >= 0,
              speedKPH+speedAccuracyKPH <= 1.8 || speedKPH-speedAccuracyKPH > 1.8 else { return nil }
        guard last.map({ sample > $0.sample }) ?? true else { return nil }
        let previous = last; last = (sample,speedKPH)
        let dt = previous.map { sample-$0.sample }
        let acceleration: Double? = dt.flatMap { gap in gap >= 0.2 && gap <= 3 ? (speedKPH-(previous?.speed ?? speedKPH))/3.6/gap : nil }
        let next: String
        if speedKPH <= 1.8 { next = "stationary" }
        else if (previous?.speed ?? speedKPH) <= 2 && speedKPH > 3 { next = "starting" }
        else if let acceleration, acceleration < -0.4 { next = "slowing" }
        else if let acceleration, acceleration > 0.4 { next = "accelerating" }
        else if speedKPH > 3, let acceleration, abs(acceleration) <= 0.3 { next = "steady" }
        else { next = "moving" }
        if next == candidate { candidateCount += 1 } else { candidate = next; candidateCount = 1 }
        // A single start event is useful; steady/stop require two distinct samples.
        guard next != phase, next == "starting" || candidateCount >= 2 else { return nil }
        phase = next
        if !observedPhases.contains(next) { observedPhases.append(next) }
        return .init(phase: next, sampleUptime: sample, source: "CoreLocationSpeed", observedSpeedKPH: speedKPH, estimatedAccelerationMPS2: acceleration)
    }
    var guidance: String {
        switch phase {
        case "stationary": return "已记录静止段；按正常路线行驶即可。"
        case "starting", "accelerating": return "已记录起步变化；继续正常行驶，无需操作手机。"
        case "steady": return "已记录稳定行驶段，数据继续自动保存。"
        case "slowing": return "已记录减速段；停车后再查看结果。"
        case "moving": return "已记录移动数据，继续正常行驶即可。"
        default: return "等待有效速度；采集自动进行，停车后再查看手机。"
        }
    }
}

struct SpeedSensorExtension: Codable, Sendable, Equatable {
    var schema = "SpeedSensors-v2"
    var requestedRawAccelerometerHz = 100
    var requestedRawGyroscopeHz = 100
    var accelerometerAvailable = false
    var gyroscopeAvailable = false
    var barometerAvailable = false
    var motionAuthorization = "unknown"
    var motionAuthorizationSource = "CMAltimeter.authorizationStatus; raw sensor availability and actual samples are evaluated separately"
    var relativePositionEnabled = true
    var acquisitionSegments = 0
    var rawAccelerometer = SpeedSensorStreamSummary()
    var rawGyroscope = SpeedSensorStreamSummary()
    var deviceMotion = SpeedSensorStreamSummary()
    var gps = SpeedSensorStreamSummary()
    var barometer = SpeedSensorStreamSummary()
    var clock = SpeedSensorClockSummary()
    var calibration: SpeedStaticCalibrationSummary?
    var rawCalibration: SpeedRawCalibrationSummary?
    var observedMotionPhases: [String] = []
    var rejectedOldCallbacks = 0
    var diagnosticStreamRejected = 0
    var barometerStatus = "notStarted"
    var coordinatePolicy = "No latitude/longitude exported; optional relative local route is location-related and cannot reconstruct an exact map."
    var rateScope = "Actual sample intervals within active acquisition segments; phase pauses are excluded, missing callbacks while active are included."
    var valid: Bool {
        schema == "SpeedSensors-v2" && requestedRawAccelerometerHz == 100 && requestedRawGyroscopeHz == 100 &&
        (0...1000).contains(acquisitionSegments) && (0...1_000_000).contains(rejectedOldCallbacks) &&
        (0...1_000_000).contains(diagnosticStreamRejected) &&
        [rawAccelerometer,rawGyroscope,deviceMotion,gps,barometer].allSatisfy(\.valid) &&
        [clock.anchors,clock.wallDiscontinuities,clock.sensorClockAnomalies].allSatisfy { (0...1_000_000).contains($0) } &&
        clock.maxWallOffsetStepMS.isFinite && clock.maxWallOffsetStepMS >= 0 &&
        (calibration.map { $0.valid } ?? true) && (rawCalibration.map { $0.valid } ?? true) &&
        observedMotionPhases.count <= 7 && Set(observedMotionPhases).count == observedMotionPhases.count &&
        observedMotionPhases.allSatisfy { ["stationary","starting","accelerating","steady","slowing","moving"].contains($0) }
    }
    var incomplete: Bool {
        rawAccelerometer.streamRejected + rawGyroscope.streamRejected + deviceMotion.streamRejected + gps.streamRejected + barometer.streamRejected + diagnosticStreamRejected > 0 ||
        rawAccelerometer.invalidSamples + rawGyroscope.invalidSamples + deviceMotion.invalidSamples + gps.invalidSamples + barometer.invalidSamples > 0 ||
        rawAccelerometer.callbackErrors + rawGyroscope.callbackErrors + deviceMotion.callbackErrors + gps.callbackErrors > 0 ||
        (acquisitionSegments > 0 && accelerometerAvailable && rawAccelerometer.freshSamples == 0) ||
        (acquisitionSegments > 0 && gyroscopeAvailable && rawGyroscope.freshSamples == 0) ||
        clock.wallDiscontinuities + clock.sensorClockAnomalies > 0
    }
}

// This exact, generation-gated pipeline is used by the iPhone callbacks and the
// host tests. Only the framework adapters live in App/SpeedSensorCollector.swift.
final class SpeedSensorBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = SpeedSensorGeneration()
    private var recorder: SpeedStreamRecorder?
    private var values: [B82RideEvidence.Motion] = []
    private var recentValues: [B82RideEvidence.Motion] = []
    private var limit = 40000
    private var omitted = 0, errors = 0, oldCallbacks = 0, diagnosticRejected = 0
    private var live = SpeedLiveAccumulator(), liveAccelerometer = SpeedLiveAccumulator()
    private var liveGyroscope = SpeedLiveAccumulator(), liveBarometer = SpeedLiveAccumulator()
    private var accelerometer = SpeedSensorRateAccumulator(), gyroscope = SpeedSensorRateAccumulator()
    private var deviceMotion = SpeedSensorRateAccumulator(), gps = SpeedSensorRateAccumulator(), barometer = SpeedSensorRateAccumulator()
    private var clock = SpeedSensorClockTracker(), calibration = SpeedStaticCalibration(), phases = SpeedMotionPhaseTracker()
    private var rawCalibration = SpeedRawStationaryCalibration()
    private var acquisitionSegments = 0
    private var lastGPSIdentity: Double?

    init(motionLimit: Int = 40000) { limit = max(0,min(40000,motionLimit)) }
    func attach(_ recorder: SpeedStreamRecorder?) { lock.lock(); defer { lock.unlock() }; self.recorder = recorder }
    func reset() {
        lock.lock(); defer { lock.unlock() }
        gate.stop(); recorder = nil; values = []; recentValues = []; omitted = 0; errors = 0
        live = .init(); liveAccelerometer = .init(); liveGyroscope = .init(); liveBarometer = .init()
        accelerometer = .init(); gyroscope = .init(); deviceMotion = .init(); gps = .init(); barometer = .init()
        clock = .init(); calibration = .init(); rawCalibration = .init(); phases = .init(); oldCallbacks = 0; diagnosticRejected = 0
        acquisitionSegments = 0; lastGPSIdentity = nil
    }
    func begin() -> UUID {
        lock.lock(); defer { lock.unlock() }
        accelerometer.beginSegment(); gyroscope.beginSegment(); deviceMotion.beginSegment(); gps.beginSegment(); barometer.beginSegment()
        acquisitionSegments += 1
        return gate.begin()
    }
    func stop() { lock.lock(); defer { lock.unlock() }; gate.stop() }
    private func accepted(_ ticket: UUID) -> Bool { if gate.accepts(ticket) { return true }; oldCallbacks += 1; return false }
    private func enqueue<T: Encodable & Sendable>(_ stream: String,_ value: T) -> Bool { recorder?.append(stream,value) ?? false }
    private func recordIssue(_ issue: SpeedSensorIssue?,sensor: String) {
        let item = issue ?? .init(sensor: sensor,kind: "invalidOrEmptyCallback",receivedUptime: ProcessInfo.processInfo.systemUptime,errorDomain: nil,errorCode: nil)
        if !enqueue("SensorEvents",item) { diagnosticRejected += 1 }
    }
    private func recordClock(sensor: String,sample: Double,receipt: Double,wall: Double,isWall: Bool = false) {
        if let anchor = clock.record(sensor: sensor,sample: sample,received: receipt,epoch: wall,sampleIsWallClock: isWall), !enqueue("ClockSynchronization",anchor) { diagnosticRejected += 1 }
    }
    func append(_ value: B82RideEvidence.Motion?,ticket: UUID,issue: SpeedSensorIssue? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard accepted(ticket) else { return }
        guard let value,value.valid else { errors += 1; deviceMotion.error(); live.noteOmitted(); recordIssue(issue,sensor: "DeviceMotion"); return }
        let streamed = enqueue("DeviceMotion",value)
        deviceMotion.record(sample: value.sampleUptime,received: value.receivedUptime,valid: true,streamAccepted: streamed)
        recordClock(sensor: "DeviceMotion",sample: value.sampleUptime,receipt: value.receivedUptime,wall: value.receivedEpoch)
        calibration.record(value)
        let retained = values.count < limit
        if retained { values.append(value) } else { omitted += 1 }
        // Live health follows admission to the raw stream, not the bounded summary preview.
        live.record(sample: value.sampleUptime,received: value.receivedUptime,usable: SpeedSensorReadiness.imuFresh(value),retained: streamed)
        if streamed {
            recentValues.append(value)
            if recentValues.count > 512 { recentValues.removeFirst(128) }
        }
    }
    func appendRaw(_ value: SpeedRawVectorSample?,sensor: String,ticket: UUID,issue: SpeedSensorIssue? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard accepted(ticket) else { return }
        let isAccelerometer = sensor == "accelerometer"
        guard let value,value.valid,value.sensor == sensor else {
            if isAccelerometer { accelerometer.error(); liveAccelerometer.noteOmitted() }
            else { gyroscope.error(); liveGyroscope.noteOmitted() }
            recordIssue(issue,sensor: isAccelerometer ? "RawAccelerometer" : "RawGyroscope")
            return
        }
        let streamed = enqueue(isAccelerometer ? "RawAccelerometer" : "RawGyroscope",value)
        rawCalibration.record(value)
        let fresh = value.receivedUptime-value.sampleUptime >= -0.1 && value.receivedUptime-value.sampleUptime <= 0.25
        if isAccelerometer {
            accelerometer.record(sample: value.sampleUptime,received: value.receivedUptime,valid: true,streamAccepted: streamed)
            liveAccelerometer.record(sample: value.sampleUptime,received: value.receivedUptime,usable: fresh,retained: streamed)
        } else {
            gyroscope.record(sample: value.sampleUptime,received: value.receivedUptime,valid: true,streamAccepted: streamed)
            liveGyroscope.record(sample: value.sampleUptime,received: value.receivedUptime,usable: fresh,retained: streamed)
        }
        recordClock(sensor: isAccelerometer ? "RawAccelerometer" : "RawGyroscope",sample: value.sampleUptime,receipt: value.receivedUptime,wall: value.receivedEpoch)
    }
    func appendBarometer(_ value: SpeedBarometerSample?,ticket: UUID,issue: SpeedSensorIssue? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard accepted(ticket) else { return }
        guard let value,value.valid else { barometer.error(); liveBarometer.noteOmitted(); recordIssue(issue,sensor: "Barometer"); return }
        let streamed = enqueue("Barometer",value)
        barometer.record(sample: value.sampleUptime,received: value.receivedUptime,valid: true,streamAccepted: streamed,freshness: 3)
        liveBarometer.record(sample: value.sampleUptime,received: value.receivedUptime,
                             usable: value.receivedUptime-value.sampleUptime >= -0.1 && value.receivedUptime-value.sampleUptime <= 3,
                             retained: streamed,value: value.relativeAltitudeM)
        recordClock(sensor: "Barometer",sample: value.sampleUptime,receipt: value.receivedUptime,wall: value.receivedEpoch)
    }
    @discardableResult func appendGPS(_ value: SpeedGPSObservation,ticket: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard accepted(ticket) else { return false }
        let item = value.location
        let streamed = item.valid && enqueue("GPS",value)
        if !item.valid { recordIssue(nil,sensor: "GPS") }
        // Use the original GPS clock for rate/deduplication, avoiding tiny
        // callback clock-pair offsets turning a cached sample into a new one.
        gps.record(sample: item.sampleEpoch,received: item.receivedEpoch,valid: item.valid,streamAccepted: streamed,freshness: 2)
        recordClock(sensor: "GPS",sample: item.sampleEpoch,receipt: item.receivedUptime,wall: item.receivedEpoch,isWall: true)
        if lastGPSIdentity.map({ item.sampleEpoch > $0 }) ?? true {
            if let phase = phases.record(speedKPH: item.speedMPS*3.6,sample: SpeedSensorReadiness.gpsSampleUptime(item),usable: SpeedSensorReadiness.gpsCalibrationCandidate(item),speedAccuracyKPH: item.speedAccuracyMPS*3.6), !enqueue("MotionPhases",phase) { diagnosticRejected += 1 }
            if item.sampleEpoch.isFinite { lastGPSIdentity = item.sampleEpoch }
        }
        return streamed
    }
    func gpsError(ticket: UUID,issue: SpeedSensorIssue? = nil) {
        lock.lock(); defer { lock.unlock() }; if accepted(ticket) { gps.error(); recordIssue(issue,sensor: "GPS") }
    }
    func snapshot() -> ([B82RideEvidence.Motion],Int,Int) { lock.lock(); defer { lock.unlock() }; return (values,omitted,errors) }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
    func recent() -> [B82RideEvidence.Motion] { lock.lock(); defer { lock.unlock() }; return recentValues }
    var guidance: String { lock.lock(); defer { lock.unlock() }; return phases.guidance }
    func beginLiveWindow(at now: Double) {
        lock.lock(); defer { lock.unlock() }
        live.reset(at: now); liveAccelerometer.reset(at: now); liveGyroscope.reset(at: now); liveBarometer.reset(at: now)
    }
    func liveSnapshot(at now: Double,available: Bool) -> SpeedLiveSignal {
        lock.lock(); defer { lock.unlock() }
        return live.snapshot(now: now,freshFor: 0.75,active: gate.active,unavailable: !available)
    }
    func extensionLiveSnapshots(at now: Double,accelerometerAvailable: Bool,gyroAvailable: Bool,barometerAvailable: Bool) -> (accelerometer: SpeedLiveSignal,gyroscope: SpeedLiveSignal,barometer: SpeedLiveSignal) {
        lock.lock(); defer { lock.unlock() }
        return (liveAccelerometer.snapshot(now: now,freshFor: 0.75,active: gate.active,unavailable: !accelerometerAvailable),
                liveGyroscope.snapshot(now: now,freshFor: 0.75,active: gate.active,unavailable: !gyroAvailable),
                liveBarometer.snapshot(now: now,freshFor: 4,active: gate.active,unavailable: !barometerAvailable))
    }
    func extendedSummary() -> SpeedSensorExtension {
        lock.lock(); defer { lock.unlock() }
        var result = SpeedSensorExtension()
        result.rawAccelerometer = accelerometer.summary; result.rawGyroscope = gyroscope.summary; result.deviceMotion = deviceMotion.summary
        result.gps = gps.summary; result.barometer = barometer.summary; result.clock = clock.summary
        result.calibration = calibration.summary; result.observedMotionPhases = phases.observedPhases
        result.rawCalibration = rawCalibration.summary; result.acquisitionSegments = acquisitionSegments
        result.rejectedOldCallbacks = oldCallbacks; result.diagnosticStreamRejected = diagnosticRejected
        return result
    }
    func enterRide() { lock.lock(); defer { lock.unlock() }; calibration.freeze(); rawCalibration.freeze() }
}

struct SpeedRawCalibrationSummary: Codable, Sendable, Equatable {
    let accelerometerSamples: Int
    let gyroSamples: Int
    let accelerometerDurationSeconds: Double
    let gyroDurationSeconds: Double
    let meanAccelerationIncludingGravityG: [Double]
    let accelerationStdDevG: [Double]
    let meanUncorrectedGyroRadPerSecond: [Double]
    let gyroStdDevRadPerSecond: [Double]
    let ready: Bool
    var note = "Raw low-motion observations during parked preparation. Gravity is retained. Gyro mean is a bias candidate, not guaranteed calibration; no speed is synthesized."
    var valid: Bool {
        [accelerometerSamples,gyroSamples].allSatisfy { (0...1_000_000).contains($0) } &&
        [accelerometerDurationSeconds,gyroDurationSeconds].allSatisfy { $0.isFinite && $0 >= 0 } &&
        [meanAccelerationIncludingGravityG,accelerationStdDevG,meanUncorrectedGyroRadPerSecond,gyroStdDevRadPerSecond].allSatisfy { $0.count == 3 && $0.allSatisfy(\.isFinite) } &&
        (accelerationStdDevG+gyroStdDevRadPerSecond).allSatisfy { $0 >= 0 } &&
        (!ready || (accelerometerSamples >= 200 && gyroSamples >= 200 && accelerometerDurationSeconds >= 2 && gyroDurationSeconds >= 2))
    }
}

struct SpeedRawStationaryCalibration: Sendable {
    private var acceleration = SpeedSensorMoments(), gyro = SpeedSensorMoments()
    private var accelStart: Double?, accelLast: Double?, gyroStart: Double?, gyroLast: Double?
    private var frozen = false
    mutating func freeze() { frozen = true }
    mutating func record(_ value: SpeedRawVectorSample) {
        guard !frozen,value.valid else { return }
        let norm = sqrt(value.vector.reduce(0) { $0+$1*$1 })
        if value.sensor == "accelerometer" {
            guard abs(norm-1) <= 0.07 else { acceleration = .init(); accelStart = nil; accelLast = nil; return }
            if let last = accelLast,value.sampleUptime <= last || value.sampleUptime-last > 0.2 { acceleration = .init(); accelStart = nil }
            if accelStart == nil { accelStart = value.sampleUptime }; accelLast = value.sampleUptime; acceleration.add(value.vector)
        } else {
            guard norm <= 0.05 else { gyro = .init(); gyroStart = nil; gyroLast = nil; return }
            if let last = gyroLast,value.sampleUptime <= last || value.sampleUptime-last > 0.2 { gyro = .init(); gyroStart = nil }
            if gyroStart == nil { gyroStart = value.sampleUptime }; gyroLast = value.sampleUptime; gyro.add(value.vector)
        }
    }
    var summary: SpeedRawCalibrationSummary {
        let accelSpan = max(0,(accelLast ?? 0)-(accelStart ?? 0)),gyroSpan = max(0,(gyroLast ?? 0)-(gyroStart ?? 0))
        let accelerationQuiet = acceleration.standardDeviation.allSatisfy { $0 <= 0.02 }
        let gyroQuiet = gyro.standardDeviation.allSatisfy { $0 <= 0.01 }
        return .init(accelerometerSamples: acceleration.count,gyroSamples: gyro.count,accelerometerDurationSeconds: accelSpan,
            gyroDurationSeconds: gyroSpan,meanAccelerationIncludingGravityG: acceleration.mean,
            accelerationStdDevG: acceleration.standardDeviation,meanUncorrectedGyroRadPerSecond: gyro.mean,
            gyroStdDevRadPerSecond: gyro.standardDeviation,
            ready: acceleration.count >= 200 && gyro.count >= 200 && accelSpan >= 2 && gyroSpan >= 2 && accelerationQuiet && gyroQuiet)
    }
}

extension SpeedStaticCalibrationSummary {
    var valid: Bool {
        (0...1_000_000).contains(samples) && durationSeconds.isFinite && durationSeconds >= 0 &&
        [meanUserAccelerationG,accelerationStdDevG,meanRotationRadPerSecond,meanGravityG].allSatisfy { $0.count == 3 && $0.allSatisfy(\.isFinite) } &&
        accelerationStdDevG.allSatisfy { $0 >= 0 } &&
        (!ready || (samples >= 200 && durationSeconds >= 2))
    }
}

struct SpeedSensorIssue: Codable, Sendable, Equatable {
    let sensor: String
    let kind: String
    let receivedUptime: Double
    let errorDomain: String?
    let errorCode: Int?
    // Never persist localized descriptions: system domain/code is sufficient
    // to diagnose authorization and sensor failures without incidental text.
    static func callback(sensor: String,received: Double,error: NSError?) -> Self {
        .init(sensor: sensor,kind: error == nil ? "emptyCallback" : "callbackError",receivedUptime: received,
              errorDomain: error.map { String($0.domain.prefix(128)) },errorCode: error?.code)
    }
}
