import Foundation
import CoreLocation
import CoreMotion

// CLLocationManager is constructed on MainActor; Apple delivers callbacks on its creation run loop.
// Keep synchronous delivery and use a scoped compatibility conformance for older SDK annotations.
@MainActor final class SpeedSensorCollector: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let queue: OperationQueue = {
        let q = OperationQueue(); q.name = "NineBotTrace.speed.motion"; q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated; return q
    }()
    private let buffer = SpeedSensorBuffer()
    private var manager: CLLocationManager?
    private var ticket = UUID()
    private var locations: [B82RideEvidence.Location] = []
    private var recentLocations: [B82RideEvidence.Location] = []
    private var locationLimit = 2000
    private var omittedLocations = 0
    private var locationErrors = 0
    private var authorization = "unknown"
    private var liveGPS = SpeedLiveAccumulator()
    private var active = false
    private var projector = SpeedLocalDisplacementProjector()
    private var relativePositionEnabled = true
    private var referenceFrame = "xArbitraryZVertical"
    private var locationServicesEnabled: Bool?
    var motionCount: Int { buffer.count }
    var locationCount: Int { locations.count }
    var motionGuidance: String { buffer.guidance }
    func attachRecorder(_ recorder: SpeedStreamRecorder?) { buffer.attach(recorder) }
    func configureRelativeDisplacement(enabled: Bool) { guard !active else { return }; relativePositionEnabled = enabled; projector.reset() }
    func readiness(at now: Double,since: Double) -> SpeedSensorReadiness {
        SpeedSensorReadiness.assess(now: now,since: since,locations: recentLocations,motion: buffer.recent(),authorization: authorization)
    }
    func reset() {
        stop(); buffer.reset(); locations = []; recentLocations = []; locationLimit = 2000
        omittedLocations = 0; locationErrors = 0; authorization = "unknown"; liveGPS.reset(at: 0); projector.reset(); locationServicesEnabled = nil
    }
    func start() {
        guard !active else { return }; active = true
        ticket = buffer.begin()
        let m = CLLocationManager(); manager = m; m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyBestForNavigation; m.distanceFilter = kCLDistanceFilterNone
        m.activityType = .automotiveNavigation; m.pausesLocationUpdatesAutomatically = false
        configure(m)
        let currentTicket = ticket,target = buffer
        // This global query can block; never perform it on the UI/sensor queue.
        Task.detached(priority: .utility) { [weak self] in
            let enabled = CLLocationManager.locationServicesEnabled()
            await self?.resolvedLocationServices(enabled,ticket: currentTicket)
        }
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.01
            let handler: CMDeviceMotionHandler = { sample,error in
                let receipt = ProcessInfo.processInfo.systemUptime,wall = Date().timeIntervalSince1970
                guard let sample,error == nil else { target.append(nil,ticket: currentTicket,issue: .callback(sensor: "DeviceMotion",received: receipt,error: error as NSError?)); return }
                let a = sample.userAcceleration,g = sample.gravity,r = sample.rotationRate,q = sample.attitude.quaternion
                target.append(.init(sampleUptime: sample.timestamp,receivedUptime: receipt,receivedEpoch: wall,
                    accelerationG: [a.x,a.y,a.z],gravityG: [g.x,g.y,g.z],rotationRadPerSecond: [r.x,r.y,r.z],
                    attitudeQuaternion: [q.x,q.y,q.z,q.w]),ticket: currentTicket)
            }
            if CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryZVertical) {
                referenceFrame = "xArbitraryZVertical"
                motion.startDeviceMotionUpdates(using: .xArbitraryZVertical,to: queue,withHandler: handler)
            } else {
                referenceFrame = "systemDefaultReferenceFrame"
                motion.startDeviceMotionUpdates(to: queue,withHandler: handler)
            }
        }
        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.01
            motion.startAccelerometerUpdates(to: queue) { sample,error in
                let receipt = ProcessInfo.processInfo.systemUptime,wall = Date().timeIntervalSince1970
                guard let sample,error == nil else { target.appendRaw(nil,sensor: "accelerometer",ticket: currentTicket,issue: .callback(sensor: "RawAccelerometer",received: receipt,error: error as NSError?)); return }
                let a = sample.acceleration
                target.appendRaw(.init(sensor: "accelerometer",sampleUptime: sample.timestamp,receivedUptime: receipt,
                    receivedEpoch: wall,vector: [a.x,a.y,a.z],unit: "gIncludingGravity"),sensor: "accelerometer",ticket: currentTicket)
            }
        }
        if motion.isGyroAvailable {
            motion.gyroUpdateInterval = 0.01
            motion.startGyroUpdates(to: queue) { sample,error in
                let receipt = ProcessInfo.processInfo.systemUptime,wall = Date().timeIntervalSince1970
                guard let sample,error == nil else { target.appendRaw(nil,sensor: "gyroscope",ticket: currentTicket,issue: .callback(sensor: "RawGyroscope",received: receipt,error: error as NSError?)); return }
                let r = sample.rotationRate
                target.appendRaw(.init(sensor: "gyroscope",sampleUptime: sample.timestamp,receivedUptime: receipt,
                    receivedEpoch: wall,vector: [r.x,r.y,r.z],unit: "radPerSecondUncorrected"),sensor: "gyroscope",ticket: currentTicket)
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable(),CMAltimeter.authorizationStatus() != .denied,CMAltimeter.authorizationStatus() != .restricted {
            altimeter.startRelativeAltitudeUpdates(to: queue) { sample,error in
                let receipt = ProcessInfo.processInfo.systemUptime,wall = Date().timeIntervalSince1970
                guard let sample,error == nil else { target.appendBarometer(nil,ticket: currentTicket,issue: .callback(sensor: "Barometer",received: receipt,error: error as NSError?)); return }
                target.appendBarometer(.init(segmentID: currentTicket,sampleUptime: sample.timestamp,receivedUptime: receipt,
                    receivedEpoch: wall,relativeAltitudeM: sample.relativeAltitude.doubleValue,pressureKPa: sample.pressure.doubleValue),ticket: currentTicket)
            }
        }
    }
    private func configure(_ m: CLLocationManager) {
        guard active,m === manager else { return }
        switch m.authorizationStatus {
        case .notDetermined: authorization = "notDetermined"; m.requestWhenInUseAuthorization()
        case .authorizedAlways,.authorizedWhenInUse:
            authorization = m.accuracyAuthorization == .fullAccuracy ? "precise" : "reduced"; m.startUpdatingLocation()
        case .denied,.restricted: authorization = "deniedOrRestricted"
        @unknown default: authorization = "unknown"
        }
    }
    private func resolvedLocationServices(_ enabled: Bool,ticket: UUID) {
        guard active,self.ticket == ticket else { return }; locationServicesEnabled = enabled
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { configure(manager) }
    func locationManager(_ manager: CLLocationManager,didUpdateLocations updates: [CLLocation]) {
        guard active,manager === self.manager else { return }
        let wall = Date().timeIntervalSince1970,now = ProcessInfo.processInfo.systemUptime,batch = UUID()
        for (index,sample) in updates.enumerated() {
            var item = B82RideEvidence.Location(sampleEpoch: sample.timestamp.timeIntervalSince1970,receivedEpoch: wall,
                receivedUptime: now,speedMPS: sample.speed,speedAccuracyMPS: sample.speedAccuracy,
                horizontalAccuracyM: sample.horizontalAccuracy,courseDegrees: sample.course,courseAccuracyDegrees: sample.courseAccuracy)
            item.simulatedBySoftware = sample.sourceInformation?.isSimulatedBySoftware
            item.producedByAccessory = sample.sourceInformation?.isProducedByAccessory
            item.preciseAuthorization = manager.accuracyAuthorization == .fullAccuracy
            let verticalValid = sample.verticalAccuracy.isFinite && sample.verticalAccuracy > 0
            let displacement = relativePositionEnabled && item.preciseAuthorization == true && SpeedSensorReadiness.gpsFresh(item) ?
                projector.project(latitude: sample.coordinate.latitude,longitude: sample.coordinate.longitude,accuracy: sample.horizontalAccuracy) : nil
            let streamed = buffer.appendGPS(.init(location: item,batchID: batch,batchIndex: index,batchCount: updates.count,
                altitudeM: verticalValid && sample.altitude.isFinite ? sample.altitude : nil,
                verticalAccuracyM: verticalValid ? sample.verticalAccuracy : nil,
                ellipsoidalAltitudeM: verticalValid && sample.ellipsoidalAltitude.isFinite ? sample.ellipsoidalAltitude : nil,
                relativeDisplacement: displacement),ticket: ticket)
            if item.valid {
                if streamed {
                    recentLocations.append(item)
                    if recentLocations.count > 64 { recentLocations.removeFirst(16) }
                }
                let retained = locations.count < locationLimit
                if retained { locations.append(item) } else { omittedLocations += 1 }
                liveGPS.record(sample: SpeedSensorReadiness.gpsSampleUptime(item),received: now,
                               usable: SpeedSensorReadiness.gpsStrictReferenceCandidate(item),retained: streamed,value: item.speedMPS*3.6,identity: item.sampleEpoch)
            } else { omittedLocations += 1; liveGPS.noteOmitted() }
        }
    }
    func locationManager(_ manager: CLLocationManager,didFailWithError error: Error) {
        if active,manager === self.manager { locationErrors += 1; buffer.gpsError(ticket: ticket,issue: .callback(sensor: "GPS",received: ProcessInfo.processInfo.systemUptime,error: error as NSError)) }
    }
    func beginLiveWindow(at now: Double) { liveGPS.reset(at: now); buffer.beginLiveWindow(at: now) }
    func liveSnapshots(at now: Double) -> (gps: SpeedLiveSignal,imu: SpeedLiveSignal) {
        (liveGPS.snapshot(now: now,freshFor: 3,active: active,unavailable: authorization == "deniedOrRestricted"),
         buffer.liveSnapshot(at: now,available: motion.isDeviceMotionAvailable))
    }
    func extensionLiveSnapshots(at now: Double) -> (accelerometer: SpeedLiveSignal,gyroscope: SpeedLiveSignal,barometer: SpeedLiveSignal) {
        buffer.extensionLiveSnapshots(at: now,accelerometerAvailable: motion.isAccelerometerAvailable,gyroAvailable: motion.isGyroAvailable,
            barometerAvailable: CMAltimeter.isRelativeAltitudeAvailable() && CMAltimeter.authorizationStatus() != .denied && CMAltimeter.authorizationStatus() != .restricted)
    }
    func enterRide() { buffer.enterRide(); locationLimit = 2000 }
    func stop() {
        active = false; buffer.stop()
        motion.stopDeviceMotionUpdates(); motion.stopAccelerometerUpdates(); motion.stopGyroUpdates(); altimeter.stopRelativeAltitudeUpdates()
        manager?.stopUpdatingLocation(); manager?.delegate = nil; manager = nil
    }
    func populate(_ evidence: inout SpeedBenchmarkEvidence) {
        let (values,omitted,errors) = buffer.snapshot()
        evidence.motionAvailable = motion.isDeviceMotionAvailable; evidence.motion = values
        evidence.sensorCapabilities = .init(motionAvailable: motion.isDeviceMotionAvailable,accelerometerAvailable: motion.isAccelerometerAvailable,
            gyroAvailable: motion.isGyroAvailable,referenceFrame: referenceFrame,requestedHz: 100,locationServicesEnabled: locationServicesEnabled)
        evidence.omittedMotion = omitted; evidence.motionErrors = errors; evidence.locations = locations
        evidence.locationAuthorization = authorization; evidence.omittedLocations = omittedLocations; evidence.locationErrors = locationErrors
        var extended = buffer.extendedSummary()
        extended.accelerometerAvailable = motion.isAccelerometerAvailable; extended.gyroscopeAvailable = motion.isGyroAvailable
        extended.barometerAvailable = CMAltimeter.isRelativeAltitudeAvailable(); extended.relativePositionEnabled = relativePositionEnabled
        switch CMAltimeter.authorizationStatus() {
        case .authorized: extended.motionAuthorization = "authorized"
        case .notDetermined: extended.motionAuthorization = "notDetermined"
        case .denied: extended.motionAuthorization = "denied"
        case .restricted: extended.motionAuthorization = "restricted"
        @unknown default: extended.motionAuthorization = "unknown"
        }
        if !extended.barometerAvailable { extended.barometerStatus = "notSupported" }
        else if extended.motionAuthorization == "denied" || extended.motionAuthorization == "restricted" { extended.barometerStatus = "permissionDenied" }
        else if extended.barometer.callbackErrors > 0 { extended.barometerStatus = "callbackErrors" }
        else if extended.barometer.streamRejected > 0 { extended.barometerStatus = "storageRejected" }
        else if extended.barometer.uniqueSamples == 0 { extended.barometerStatus = "noSamples" }
        else { extended.barometerStatus = "captured" }
        evidence.sensorExtension = extended
    }
}
