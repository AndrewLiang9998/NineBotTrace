import Foundation
import XCTest
@testable import TraceCore

final class SpeedSensorsB88Tests: XCTestCase {
    private func raw(_ t: Double, sensor: String = "accelerometer", receipt: Double? = nil) -> SpeedRawVectorSample {
        .init(sensor: sensor,sampleUptime: t,receivedUptime: receipt ?? t+0.001,receivedEpoch: 1_700_000_000+(receipt ?? t+0.001),
              vector: sensor == "accelerometer" ? [0.001,-0.001,1] : [0.001,-0.001,0.002],
              unit: sensor == "accelerometer" ? "gIncludingGravity" : "radPerSecondUncorrected")
    }
    private func motion(_ t: Double, acceleration: Double = 0) -> B82RideEvidence.Motion {
        .init(sampleUptime: t,receivedUptime: t+0.001,receivedEpoch: 1_700_000_000+t+0.001,
              accelerationG: [acceleration,0,0],gravityG: [0,0,-1],rotationRadPerSecond: [0.001,0,0],attitudeQuaternion: [0,0,0,1])
    }
    private func gps(_ t: Double, speed: Double = 0, quality: Double = 0.3) -> SpeedGPSObservation {
        var l = B82RideEvidence.Location(sampleEpoch: 1_700_000_000+t,receivedEpoch: 1_700_000_000+t+0.1,receivedUptime: t+0.1,
            speedMPS: speed/3.6,speedAccuracyMPS: quality,horizontalAccuracyM: 3,courseDegrees: 0,courseAccuracyDegrees: 3)
        l.preciseAuthorization = true
        return .init(location: l,batchID: UUID(),batchIndex: 0,batchCount: 1,altitudeM: 10,verticalAccuracyM: 4,ellipsoidalAltitudeM: 15,relativeDisplacement: nil)
    }
    func testRawUnitsAndMalformedValues() throws {
        XCTAssertTrue(raw(1).valid); XCTAssertTrue(raw(1,sensor: "gyroscope").valid)
        XCTAssertFalse(SpeedRawVectorSample(sensor: "accelerometer",sampleUptime: 1,receivedUptime: 1,receivedEpoch: 10,vector: [1,2],unit: "gIncludingGravity").valid)
        XCTAssertFalse(SpeedRawVectorSample(sensor: "gyroscope",sampleUptime: 1,receivedUptime: 1,receivedEpoch: 10,vector: [1,.nan,2],unit: "radPerSecondUncorrected").valid)
        XCTAssertEqual(try JSONDecoder().decode(SpeedRawVectorSample.self,from: JSONEncoder().encode(raw(4))),raw(4))
    }
    func testGenerationRejectsStoppedAndPreviousRunCallbacks() {
        var gate = SpeedSensorGeneration()
        let first = gate.begin(); XCTAssertTrue(gate.accepts(first)); gate.stop(); XCTAssertFalse(gate.accepts(first))
        let second = gate.begin(); XCTAssertFalse(gate.accepts(first)); XCTAssertTrue(gate.accepts(second))
    }
    func testActualRateUsesSamplesNotBatchReceiptAndOmitsPauses() {
        var rate = SpeedSensorRateAccumulator(); rate.beginSegment()
        for i in 0...100 { rate.record(sample: 1+Double(i)/100,received: 2.1,valid: true,streamAccepted: true) }
        XCTAssertEqual(rate.summary.observedHz ?? -1,100,accuracy: 0.0001)
        XCTAssertEqual(rate.summary.uniqueSamples,101)
        XCTAssertLessThan(rate.summary.freshSamples,101)
        rate.beginSegment()
        for i in 0...100 { rate.record(sample: 20+Double(i)/100,received: 20+Double(i)/100+0.001,valid: true,streamAccepted: true) }
        XCTAssertEqual(rate.summary.observedHz ?? -1,100,accuracy: 0.0001)
        XCTAssertEqual(rate.summary.maxActiveGapMS ?? -1,10,accuracy: 0.0001)
    }
    func testDuplicatesReorderingAndRejectedStreamAreVisible() {
        var rate = SpeedSensorRateAccumulator()
        rate.record(sample: 2,received: 2.01,valid: true,streamAccepted: true)
        rate.record(sample: 2,received: 2.02,valid: true,streamAccepted: true)
        rate.record(sample: 1,received: 2.03,valid: true,streamAccepted: true)
        rate.record(sample: .nan,received: 2.03,valid: false,streamAccepted: false)
        rate.error()
        XCTAssertEqual(rate.summary.uniqueSamples,1); XCTAssertEqual(rate.summary.duplicateSamples,1)
        XCTAssertEqual(rate.summary.outOfOrderSamples,1); XCTAssertEqual(rate.summary.invalidSamples,1)
        XCTAssertEqual(rate.summary.streamRejected,1); XCTAssertEqual(rate.summary.callbackErrors,1)
    }
    func testWallClockStepAndSensorClockMismatchAreFlaggedAndThrottled() {
        var tracker = SpeedSensorClockTracker()
        XCTAssertNotNil(tracker.record(sensor: "raw",sample: 1,received: 1.001,epoch: 1001.001))
        XCTAssertNil(tracker.record(sensor: "raw",sample: 1.01,received: 1.011,epoch: 1001.011))
        let jump = tracker.record(sensor: "raw",sample: 1.02,received: 1.021,epoch: 1031.021)
        XCTAssertEqual(jump?.wallClockDiscontinuity,true); XCTAssertEqual(tracker.summary.wallDiscontinuities,1)
        XCTAssertEqual(tracker.record(sensor: "raw",sample: 1.03,received: 8,epoch: 1038)?.sensorClockAnomaly,true)
        XCTAssertNil(tracker.record(sensor: "raw",sample: 1.04,received: 8.01,epoch: 1038.01))
        XCTAssertEqual(tracker.summary.sensorClockAnomalies,1)
    }
    func testGPSWallTimeUsesItsOwnCallbackPair() {
        var tracker = SpeedSensorClockTracker()
        let a = tracker.record(sensor: "GPS",sample: 1000,received: 2.2,epoch: 1000.2,sampleIsWallClock: true)
        XCTAssertEqual(a?.estimatedReceiptDelayMS ?? -1,200,accuracy: 0.001)
        XCTAssertEqual(a?.sensorClockAnomaly,false); XCTAssertEqual(a?.sampleClock,"unixEpoch")
    }
    func testStationaryCalibrationRequiresContinuousQuietSegmentAndFreezes() {
        var calibration = SpeedStaticCalibration()
        for i in 0...201 { calibration.record(motion(1+Double(i)/100,acceleration: 0.001)) }
        XCTAssertTrue(calibration.summary.ready)
        XCTAssertEqual(calibration.summary.meanUserAccelerationG[0],0.001,accuracy: 0.000001)
        calibration.record(motion(3.02,acceleration: 0.5)); XCTAssertFalse(calibration.summary.ready)
        for i in 0...201 { calibration.record(motion(4+Double(i)/100)) }
        let before = calibration.summary; calibration.freeze(); calibration.record(motion(6.02,acceleration: 1))
        XCTAssertEqual(before,calibration.summary)
    }
    func testCalibrationGapCannotFakeContinuousCoverage() {
        var calibration = SpeedStaticCalibration()
        for i in 0..<100 { calibration.record(motion(1+Double(i)/100)) }
        for i in 0..<110 { calibration.record(motion(8+Double(i)/100)) }
        XCTAssertFalse(calibration.summary.ready); XCTAssertEqual(calibration.summary.samples,110)
    }
    func testRelativeProjectionDatelineLimitsAndNoAbsoluteCoordinatesInExport() throws {
        var projector = SpeedLocalDisplacementProjector()
        let zero = projector.project(latitude: 22,longitude: 179.999,accuracy: 3)
        XCTAssertEqual(zero?.eastM,0); XCTAssertEqual(zero?.northM,0)
        let point = projector.project(latitude: 22,longitude: -179.999,accuracy: 4)
        XCTAssertGreaterThan(point?.eastM ?? 0,100); XCTAssertLessThan(point?.eastM ?? 999,300)
        XCTAssertEqual(point?.combinedHorizontalUncertaintyM,7)
        XCTAssertNil(projector.project(latitude: 22.3,longitude: 179.999,accuracy: 3))
        XCTAssertNil(projector.project(latitude: 22,longitude: 179.999,accuracy: -1))
        let bytes = try JSONEncoder().encode(point)
        let text = String(decoding: bytes,as: UTF8.self)
        XCTAssertFalse(text.contains("latitude")); XCTAssertFalse(text.contains("longitude"))
    }
    func testMotionPhasesIgnorePoorGPSAndDuplicates() {
        var phases = SpeedMotionPhaseTracker()
        XCTAssertNil(phases.record(speedKPH: 0,sample: 1,usable: false))
        XCTAssertNil(phases.record(speedKPH: 0,sample: 1,usable: true))
        XCTAssertEqual(phases.record(speedKPH: 0,sample: 2,usable: true)?.phase,"stationary")
        XCTAssertNil(phases.record(speedKPH: 100,sample: 2,usable: true))
        XCTAssertEqual(phases.record(speedKPH: 5,sample: 3,usable: true)?.phase,"starting")
        _ = phases.record(speedKPH: 10,sample: 4,usable: true)
        _ = phases.record(speedKPH: 10,sample: 5,usable: true)
        XCTAssertEqual(phases.record(speedKPH: 10,sample: 6,usable: true)?.phase,"steady")
        _ = phases.record(speedKPH: 6,sample: 7,usable: true)
        XCTAssertEqual(phases.record(speedKPH: 2,sample: 8,usable: true)?.phase,"slowing")
        XCTAssertFalse(phases.observedPhases.contains("independentGroundTruth"))
    }
    func testProductionBufferGenerationCapacityAndMissingSinkDoNotPretendSuccess() {
        let buffer = SpeedSensorBuffer(motionLimit: 2)
        buffer.beginLiveWindow(at: 1)
        let old = buffer.begin()
        buffer.append(motion(1),ticket: old); buffer.append(motion(1.01),ticket: old); buffer.append(motion(1.02),ticket: old)
        buffer.appendRaw(raw(1),sensor: "accelerometer",ticket: old)
        buffer.stop(); let current = buffer.begin()
        buffer.appendRaw(raw(2),sensor: "accelerometer",ticket: old)
        buffer.appendRaw(raw(2.01),sensor: "accelerometer",ticket: current)
        XCTAssertEqual(buffer.snapshot().0.count,2); XCTAssertEqual(buffer.snapshot().1,1)
        let summary = buffer.extendedSummary()
        XCTAssertEqual(summary.rawAccelerometer.callbacks,2)
        XCTAssertEqual(summary.rejectedOldCallbacks,1)
        XCTAssertEqual(summary.rawAccelerometer.streamRejected,2)
        XCTAssertTrue(summary.incomplete)
        XCTAssertNotEqual(buffer.extensionLiveSnapshots(at: 2.02,accelerometerAvailable: true,gyroAvailable: true,barometerAvailable: true).accelerometer.state,.receiving)
    }
    func testActualProductionThreeStreamsGPSBarometerAndManifestRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b88-sensors-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.reserveBytes = 0
        let recorder = try SpeedStreamRecorder(root: root,sessionID: UUID(),limits: limits)
        let buffer = SpeedSensorBuffer(); buffer.attach(recorder); buffer.beginLiveWindow(at: 1)
        let ticket = buffer.begin()
        for i in 0...1000 {
            let t = 1+Double(i)/100
            buffer.append(motion(t),ticket: ticket)
            buffer.appendRaw(raw(t),sensor: "accelerometer",ticket: ticket)
            buffer.appendRaw(raw(t,sensor: "gyroscope"),sensor: "gyroscope",ticket: ticket)
            if i%100 == 0 {
                buffer.appendGPS(gps(t,speed: i > 200 ? 12 : 0),ticket: ticket)
                buffer.appendBarometer(.init(segmentID: ticket,sampleUptime: t,receivedUptime: t+0.01,receivedEpoch: 1_700_000_000+t+0.01,relativeAltitudeM: Double(i)/1000,pressureKPa: 101.2),ticket: ticket)
            }
            if i%200 == 0 { try recorder.flush() }
        }
        let live = buffer.extensionLiveSnapshots(at: 11.02,accelerometerAvailable: true,gyroAvailable: true,barometerAvailable: true)
        XCTAssertEqual(live.accelerometer.validCount,1001); XCTAssertEqual(live.gyroscope.validCount,1001)
        XCTAssertEqual(live.accelerometer.recentHz ?? -1,100,accuracy: 0.001)
        buffer.enterRide(); buffer.stop()
        let summary = buffer.extendedSummary(), manifest = try recorder.finish()
        XCTAssertFalse(summary.incomplete); XCTAssertTrue(manifest.valid); XCTAssertTrue(manifest.complete)
        XCTAssertEqual(manifest.metrics.durableCounts["RawAccelerometer"],1001)
        XCTAssertEqual(manifest.metrics.durableCounts["RawGyroscope"],1001)
        XCTAssertEqual(manifest.metrics.durableCounts["DeviceMotion"],1001)
        XCTAssertEqual(manifest.metrics.durableCounts["GPS"],11)
        XCTAssertEqual(manifest.metrics.durableCounts["Barometer"],11)
        XCTAssertEqual(summary.rawAccelerometer.observedHz ?? -1,100,accuracy: 0.001)
        XCTAssertTrue(summary.calibration?.ready == true)
        XCTAssertTrue(summary.observedMotionPhases.contains("stationary"))
        XCTAssertTrue(summary.observedMotionPhases.contains("steady"))
        XCTAssertEqual(try JSONDecoder().decode(SpeedSensorExtension.self,from: JSONEncoder().encode(summary)),summary)
    }
    func testNoDataSensorStateCannotBecomeReceiving() {
        let buffer = SpeedSensorBuffer(); buffer.beginLiveWindow(at: 10); _ = buffer.begin()
        let live = buffer.extensionLiveSnapshots(at: 20,accelerometerAvailable: true,gyroAvailable: false,barometerAvailable: false)
        XCTAssertEqual(live.accelerometer.state,.stale)
        XCTAssertEqual(live.gyroscope.state,.unavailable); XCTAssertEqual(live.barometer.state,.unavailable)
        XCTAssertEqual(buffer.extendedSummary().rawAccelerometer.uniqueSamples,0)
    }
    func testBarometerRejectsImpossiblePressure() {
        XCTAssertFalse(SpeedBarometerSample(segmentID: UUID(),sampleUptime: 1,receivedUptime: 1,receivedEpoch: 1001,relativeAltitudeM: 0,pressureKPa: 0).valid)
        XCTAssertTrue(SpeedBarometerSample(segmentID: UUID(),sampleUptime: 1,receivedUptime: 1,receivedEpoch: 1001,relativeAltitudeM: -2,pressureKPa: 101).valid)
    }
}

extension SpeedSensorsB88Tests {
    func testRawQuietStatisticsKeepGravityAndNeverGenerateSpeed() {
        var c = SpeedRawStationaryCalibration()
        for i in 0...201 {
            c.record(raw(1+Double(i)/100))
            c.record(raw(1+Double(i)/100,sensor: "gyroscope"))
        }
        XCTAssertTrue(c.summary.ready)
        XCTAssertEqual(c.summary.meanAccelerationIncludingGravityG[2],1)
        XCTAssertEqual(c.summary.meanUncorrectedGyroRadPerSecond[0],0.001,accuracy: 0.000001)
        XCTAssertTrue(c.summary.valid)
        let before = c.summary
        c.freeze(); c.record(raw(90))
        XCTAssertEqual(c.summary,before)
    }
    func testAvailableSilentRawSensorAndErrorsCannotPassQuality() {
        var e = SpeedSensorExtension(); e.acquisitionSegments = 1
        e.accelerometerAvailable = true
        XCTAssertTrue(e.incomplete)
        e.rawAccelerometer.uniqueSamples = 1; e.rawAccelerometer.freshSamples = 1; e.rawAccelerometer.callbacks = 1
        XCTAssertFalse(e.incomplete); XCTAssertTrue(e.valid)
        e.rawGyroscope.callbackErrors = 1; e.rawGyroscope.callbacks = 1
        XCTAssertTrue(e.incomplete)
        e.rawGyroscope.callbackErrors = 0; e.barometer.callbackErrors = 1; e.barometer.callbacks = 1
        XCTAssertFalse(e.incomplete) // optional barometer has its own status/warnings
        e.rawAccelerometer.observedHz = .infinity
        XCTAssertFalse(e.valid)
    }
    func testGPSCachedIdentityIsNotInflatedByReceiptClockPairJitter() {
        let buffer = SpeedSensorBuffer(); let ticket = buffer.begin()
        let first = gps(10)
        buffer.appendGPS(first,ticket: ticket)
        var l = first.location
        l = .init(sampleEpoch: l.sampleEpoch,receivedEpoch: l.receivedEpoch+0.1,receivedUptime: l.receivedUptime+0.100001,
            speedMPS: l.speedMPS,speedAccuracyMPS: l.speedAccuracyMPS,horizontalAccuracyM: l.horizontalAccuracyM,
            courseDegrees: l.courseDegrees,courseAccuracyDegrees: l.courseAccuracyDegrees)
        buffer.appendGPS(.init(location: l,batchID: UUID(),batchIndex: 0,batchCount: 1,altitudeM: nil,verticalAccuracyM: nil,ellipsoidalAltitudeM: nil,relativeDisplacement: nil),ticket: ticket)
        XCTAssertEqual(buffer.extendedSummary().gps.uniqueSamples,1)
        XCTAssertEqual(buffer.extendedSummary().gps.duplicateSamples,1)
    }
    func testCallbackErrorsHaveStructuredExportWithoutLocalizedText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b88-sensor-error-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.reserveBytes = 0
        let id = UUID(),recorder = try SpeedStreamRecorder(root: root,sessionID: id,limits: limits)
        let buffer = SpeedSensorBuffer(); buffer.attach(recorder); let ticket = buffer.begin()
        let error = NSError(domain: "CMErrorDomain",code: 105,userInfo: [NSLocalizedDescriptionKey:"must-not-export-localized-text"])
        buffer.appendRaw(nil,sensor: "gyroscope",ticket: ticket,issue: .callback(sensor: "RawGyroscope",received: 1,error: error))
        buffer.stop(); let manifest = try recorder.finish()
        XCTAssertEqual(manifest.metrics.durableCounts["SensorEvents"],1)
        let text = try String(contentsOf: root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString+"/SensorEvents.jsonl"),encoding: .utf8)
        XCTAssertTrue(text.contains("CMErrorDomain")); XCTAssertTrue(text.contains("105"))
        XCTAssertFalse(text.contains("must-not-export-localized-text"))
        XCTAssertTrue(buffer.extendedSummary().incomplete)
    }
    func testUncertainGPSDoesNotInventStationaryOrMovingPhase() {
        var phases = SpeedMotionPhaseTracker()
        for i in 0..<10 { XCTAssertNil(phases.record(speedKPH: 3,sample: Double(i),usable: true,speedAccuracyKPH: 7.2)) }
        XCTAssertTrue(phases.observedPhases.isEmpty)
    }
}

extension SpeedSensorsB88Tests {
    func testSegmentRestartStillRejectsCachedSampleInRateCounts() {
        var rate = SpeedSensorRateAccumulator()
        rate.record(sample: 10,received: 10.001,valid: true,streamAccepted: true)
        rate.beginSegment()
        rate.record(sample: 10,received: 12.001,valid: true,streamAccepted: true)
        rate.record(sample: 9,received: 12.002,valid: true,streamAccepted: true)
        rate.record(sample: 12,received: 12.003,valid: true,streamAccepted: true)
        XCTAssertEqual(rate.summary.uniqueSamples,2)
        XCTAssertEqual(rate.summary.duplicateSamples,1); XCTAssertEqual(rate.summary.outOfOrderSamples,1)
        XCTAssertNil(rate.summary.observedHz) // no false interval spanning the pause
        XCTAssertTrue(rate.summary.valid)
    }
    func testProductionBufferConcurrentOldCallbacksCannotLeakIntoRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b88-stale-callbacks-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.reserveBytes = 0
        let recorder = try SpeedStreamRecorder(root: root,sessionID: UUID(),limits: limits)
        let buffer = SpeedSensorBuffer(); buffer.attach(recorder); let old = buffer.begin()
        buffer.stop(); let current = buffer.begin()
        DispatchQueue.concurrentPerform(iterations: 1000) { i in
            let t = 1+Double(i)/100
            let value = SpeedRawVectorSample(sensor: "accelerometer",sampleUptime: t,receivedUptime: t+0.001,receivedEpoch: 1000+t+0.001,vector: [0,0,1],unit: "gIncludingGravity")
            buffer.appendRaw(value,sensor: "accelerometer",ticket: old)
        }
        buffer.appendRaw(raw(20),sensor: "accelerometer",ticket: current)
        buffer.stop(); let manifest = try recorder.finish()
        XCTAssertEqual(manifest.metrics.durableCounts["RawAccelerometer"],1)
        XCTAssertEqual(buffer.extendedSummary().rejectedOldCallbacks,1000)
        XCTAssertEqual(buffer.extendedSummary().rawAccelerometer.uniqueSamples,1)
    }
}


extension SpeedSensorsB88Tests {
    // Real production writer: the preview must stop growing without freezing
    // live state or falsely reporting a sensor interruption.
    func testR4LiveHealthBeyondPreviewCapacity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r4-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.reserveBytes = 0
        let recorder = try SpeedStreamRecorder(root: root, sessionID: UUID(), limits: limits)
        let buffer = SpeedSensorBuffer(motionLimit: 32)
        buffer.attach(recorder); buffer.beginLiveWindow(at: 1)
        let ticket = buffer.begin()
        for i in 0..<60000 {
            let t = 1 + Double(i) / 100
            buffer.append(motion(t), ticket: ticket)
            if i % 200 == 0 { try recorder.flush() }
        }
        try recorder.flush()
        let live = buffer.liveSnapshot(at: 601.01, available: true)
        XCTAssertEqual(buffer.snapshot().0.count, 32)
        XCTAssertEqual(buffer.snapshot().1, 59968)
        XCTAssertEqual(live.state, .receiving)
        XCTAssertEqual(live.validCount, 60000)
        XCTAssertEqual(live.omitted, 0)
        XCTAssertEqual(live.recentHz ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(recorder.metrics().durableCounts["DeviceMotion"], 60000)
        buffer.stop()
        XCTAssertTrue(try recorder.finish().complete)
    }
    func testR4GPSAdmissionAndStrictSourcePolicy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r4-gps-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.reserveBytes = 0
        let recorder = try SpeedStreamRecorder(root: root, sessionID: UUID(), limits: limits)
        let buffer = SpeedSensorBuffer(); buffer.attach(recorder)
        let ticket = buffer.begin()
        var location = gps(1, speed: 20).location
        XCTAssertFalse(SpeedSensorReadiness.gpsStrictReferenceCandidate(location))
        location.simulatedBySoftware = false; location.producedByAccessory = false
        XCTAssertTrue(SpeedSensorReadiness.gpsStrictReferenceCandidate(location))
        location.producedByAccessory = true
        XCTAssertFalse(SpeedSensorReadiness.gpsStrictReferenceCandidate(location))
        location.producedByAccessory = false
        var poor = B82RideEvidence.Location(sampleEpoch: location.sampleEpoch, receivedEpoch: location.receivedEpoch,
            receivedUptime: location.receivedUptime, speedMPS: location.speedMPS, speedAccuracyMPS: location.speedAccuracyMPS,
            horizontalAccuracyM: 31, courseDegrees: 0, courseAccuracyDegrees: 3)
        poor.preciseAuthorization = true; poor.simulatedBySoftware = false; poor.producedByAccessory = false
        XCTAssertFalse(SpeedSensorReadiness.gpsStrictReferenceCandidate(poor))
        XCTAssertTrue(buffer.appendGPS(gps(1), ticket: ticket))
        buffer.stop()
        XCTAssertFalse(buffer.appendGPS(gps(2), ticket: ticket))
        XCTAssertTrue(try recorder.finish().complete)
        let next = buffer.begin()
        XCTAssertFalse(buffer.appendGPS(gps(3), ticket: next))
    }
    func testR4NoSinkCannotQualifyLiveMotion() {
        let buffer = SpeedSensorBuffer(motionLimit: 32)
        buffer.beginLiveWindow(at: 1)
        let ticket = buffer.begin()
        for i in 0..<100 { buffer.append(motion(1 + Double(i)/100), ticket: ticket) }
        XCTAssertFalse(buffer.liveSnapshot(at: 2.01, available: true).state == .receiving)
        XCTAssertTrue(buffer.recent().isEmpty)
        XCTAssertEqual(buffer.snapshot().0.count, 32)
    }
    func testR4SameSampleTimeCannotInflateLiveHz() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 1)
        for i in 0..<1000 {
            signal.record(sample: 1 + Double(i/10)/100, received: 2.0, usable: true, retained: true, identity: Double(i))
        }
        let status = signal.snapshot(now: 2.01, freshFor: 3, active: true)
        XCTAssertEqual(status.validCount, 1000)
        XCTAssertEqual(status.recentHz ?? -1, 100, accuracy: 0.001)
    }
}
