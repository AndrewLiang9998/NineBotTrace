import Foundation

// The bytes below are the fields delivered by CoreBluetooth, not an over-air
// advertising PDU. Missing OS callbacks and fields the OS did not expose cannot
// be reconstructed. Discovery candidates are deliberately not part of this file.
struct RadioSurveyClock: Codable, Equatable, Sendable {
    var epochSeconds: Double
    var uptime: Double
    func consistent(epoch: Double, uptime: Double) -> Bool {
        epoch.isFinite && uptime.isFinite && abs(epochSeconds + uptime - self.uptime - epoch) <= 2
    }
}

struct RadioSurveyLimits: Codable, Equatable, Sendable {
    var samples: Int
    var payloadBytes: Int
    var sampleJSONBytes: Int
    var bytesPerField: Int
    var bytesPerSample: Int
    var serviceDataEntries: Int
    var uuidsPerList: Int
    init(samples: Int = 4_000, payloadBytes: Int = 2 * 1024 * 1024,
         sampleJSONBytes: Int = 8 * 1024 * 1024, bytesPerField: Int = 2_048,
         bytesPerSample: Int = 8_192, serviceDataEntries: Int = 16, uuidsPerList: Int = 32) {
        self.samples = min(4_000, max(1, samples))
        self.payloadBytes = min(2 * 1024 * 1024, max(1, payloadBytes))
        self.sampleJSONBytes = min(8 * 1024 * 1024, max(1, sampleJSONBytes))
        self.bytesPerField = min(2_048, max(0, bytesPerField))
        self.bytesPerSample = min(8_192, max(0, bytesPerSample))
        self.serviceDataEntries = min(16, max(0, serviceDataEntries))
        self.uuidsPerList = min(32, max(0, uuidsPerList))
    }
}

struct RadioSurveyTarget: Codable, Equatable, Sendable {
    let identifier: String
    var identifierKind = "CoreBluetoothPeripheralUUIDNotBluetoothMAC"
    let displayName: String?
    let nameWasTruncated: Bool
    init(identifier: String, displayName: String?) {
        self.identifier = identifier
        self.displayName = displayName.map { String($0.prefix(80)) }
        self.nameWasTruncated = (displayName?.count ?? 0) > 80
    }
}

struct RadioSurveyBytes: Codable, Equatable, Sendable {
    var originalLength: Int
    var capturedLength: Int
    var truncatedBytes: Int
    var base64: String
    var hex: String
    init(_ data: Data, maximum: Int) {
        let captured = Data(data.prefix(max(0, maximum)))
        originalLength = data.count; capturedLength = captured.count
        truncatedBytes = data.count - captured.count
        base64 = captured.base64EncodedString()
        hex = captured.map { String(format: "%02X", $0) }.joined()
    }
}

struct RadioSurveyUUIDList: Codable, Equatable, Sendable {
    var values: [String]
    var reportedCount: Int
    var omittedCount: Int
    init(_ values: [String], maximum: Int) {
        // Production values come only from CBUUID.uuidString (at most 36 chars).
        self.values = values.prefix(max(0, maximum)).map { String($0.prefix(64)) }
        reportedCount = values.count; omittedCount = values.count - self.values.count
    }
}

struct RadioSurveyServiceData: Codable, Equatable, Sendable {
    var uuid: String
    var bytes: RadioSurveyBytes
}

// A short-lived typed bridge from Apple's advertisementData dictionary. Raw
// fields are built only after the selected peripheral identifier has matched.
struct RadioSurveyRawAdvertisement: Sendable {
    var manufacturerData: Data? = nil
    var serviceData: [String: Data] = [:]
    var serviceUUIDs: [String] = []
    var overflowServiceUUIDs: [String] = []
    var solicitedServiceUUIDs: [String] = []
    var localName: String? = nil
    var txPowerDbm: Int? = nil
    var connectable: Bool? = nil
    var presentFields: [String] = []
    var unsupportedFields: [String] = []
    var malformedFields: [String] = []
}

struct RadioSurveySample: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var epochSeconds: Double
    var uptime: Double
    var rssiDbm: Int
    var txPowerDbm: Int?
    var connectable: Bool?
    var localName: String?
    var localNameOriginalLength: Int?
    var truncatedTextCharacters: Int
    var manufacturerData: RadioSurveyBytes?
    var serviceData: [RadioSurveyServiceData]
    var serviceDataReportedCount: Int
    var omittedServiceDataEntries: Int
    var omittedServiceDataBytes: Int
    var serviceUUIDs: RadioSurveyUUIDList
    var overflowServiceUUIDs: RadioSurveyUUIDList
    var solicitedServiceUUIDs: RadioSurveyUUIDList
    var presentFields: [String]
    var unsupportedFields: [String]
    var unsupportedFieldCount: Int
    var malformedFields: [String]
    var malformedFieldCount: Int
    var omittedFieldNames: Int
    var capturedPayloadBytes: Int {
        (manufacturerData?.capturedLength ?? 0) + serviceData.reduce(0) { $0 + $1.bytes.capturedLength }
    }
    var truncatedPayloadBytes: Int {
        (manufacturerData?.truncatedBytes ?? 0) + serviceData.reduce(0) { $0 + $1.bytes.truncatedBytes }
    }
    var omittedUUIDs: Int {
        serviceUUIDs.omittedCount + overflowServiceUUIDs.omittedCount + solicitedServiceUUIDs.omittedCount
    }
}

enum RadioSurveyAppendResult: Equatable, Sendable {
    case accepted, ignoredOtherTarget, notRecording, invalidTimestamp, deadlineReached, clockDiscontinuity
    case limitReached(String)
}

struct RadioSurveyReport: Codable, Equatable, Sendable {
    var schema = "RadioSurvey-v1"
    var id: String
    var build: String
    var createdEpoch: Double
    var clockAnchor: RadioSurveyClock
    var target: RadioSurveyTarget
    var durationSeconds: Int
    var status = "recording"
    var endedEpoch: Double?
    var endedUptime: Double?
    var stopReason: String?
    var samples: [RadioSurveySample] = []
    var retainedSamples = 0
    var totalTargetCallbacks = 0
    var droppedSamples = 0
    var capturedPayloadBytes = 0
    var retainedSampleJSONBytes = 0
    var truncatedPayloadBytes = 0
    var truncatedTextCharacters = 0
    var omittedServiceDataEntries = 0
    var omittedServiceDataBytes = 0
    var omittedUUIDs = 0
    var unsupportedFieldCount = 0
    var malformedFieldCount = 0
    var omittedFieldNames = 0
    var clockDiscontinuities = 0
    var duplicatesRequested = true
    var completeAirPacketAvailable = false
    var systemDroppedAdvertisementsKnown = false
    var timestampSource = "CoreBluetoothDelegateCallbackArrival"
    var captureScope = "Selected peripheral; CoreBluetooth didDiscover advertisementData only"
    var limits: RadioSurveyLimits

    init(id: String = UUID().uuidString, build: String, target: RadioSurveyTarget,
         started: RadioSurveyClock, durationSeconds: Int, limits: RadioSurveyLimits = .init()) {
        self.id = id; self.build = String(build.prefix(80)); self.target = target
        createdEpoch = started.epochSeconds; clockAnchor = started
        self.durationSeconds = min(120, max(1, durationSeconds)); self.limits = limits
    }

    var reachedLimit: String? {
        if samples.count >= limits.samples { return "sampleLimit" }
        if capturedPayloadBytes >= limits.payloadBytes { return "payloadLimit" }
        if retainedSampleJSONBytes >= limits.sampleJSONBytes { return "recordSizeLimit" }
        return nil
    }
    var hasLoss: Bool {
        droppedSamples > 0 || truncatedPayloadBytes > 0 || omittedServiceDataEntries > 0 ||
        omittedUUIDs > 0 || unsupportedFieldCount > 0 || malformedFieldCount > 0 ||
        truncatedTextCharacters > 0 || omittedFieldNames > 0 || clockDiscontinuities > 0
    }

    @discardableResult
    mutating func append(identifier: String, epoch: Double, uptime: Double, rssiDbm: Int,
                         advertisement raw: RadioSurveyRawAdvertisement) -> RadioSurveyAppendResult {
        guard status == "recording" else { return .notRecording }
        guard identifier == target.identifier else { return .ignoredOtherTarget }
        guard epoch.isFinite, uptime.isFinite, uptime >= clockAnchor.uptime else {
            totalTargetCallbacks += 1; droppedSamples += 1; return .invalidTimestamp
        }
        guard uptime < clockAnchor.uptime + Double(durationSeconds) else { return .deadlineReached }
        totalTargetCallbacks += 1
        guard clockAnchor.consistent(epoch: epoch, uptime: uptime) else {
            droppedSamples += 1; clockDiscontinuities += 1; return .clockDiscontinuity
        }
        if let reason = reachedLimit { droppedSamples += 1; return .limitReached(reason) }
        var available = min(limits.bytesPerSample, max(0, limits.payloadBytes - capturedPayloadBytes))
        func capture(_ data: Data) -> RadioSurveyBytes {
            let bytes = RadioSurveyBytes(data, maximum: min(limits.bytesPerField, available))
            available -= bytes.capturedLength
            return bytes
        }
        let manufacturer = raw.manufacturerData.map(capture)
        let serviceEntries = raw.serviceData.sorted { $0.key < $1.key }
        let kept = serviceEntries.prefix(limits.serviceDataEntries)
        let serviceData = kept.map { RadioSurveyServiceData(uuid: String($0.key.prefix(64)), bytes: capture($0.value)) }
        let omittedEntries = serviceEntries.dropFirst(kept.count)
        let omittedBytes = omittedEntries.reduce(0) { $0 + $1.value.count }
        func fields(_ values: [String]) -> [String] { values.sorted().prefix(16).map { String($0.prefix(64)) } }
        let present = fields(raw.presentFields), unsupported = fields(raw.unsupportedFields), malformed = fields(raw.malformedFields)
        let sample = RadioSurveySample(id: totalTargetCallbacks, epochSeconds: epoch, uptime: uptime, rssiDbm: rssiDbm,
            txPowerDbm: raw.txPowerDbm, connectable: raw.connectable,
            localName: raw.localName.map { String($0.prefix(80)) }, localNameOriginalLength: raw.localName?.count,
            truncatedTextCharacters: max(0, (raw.localName?.count ?? 0) - 80), manufacturerData: manufacturer,
            serviceData: serviceData, serviceDataReportedCount: serviceEntries.count,
            omittedServiceDataEntries: omittedEntries.count, omittedServiceDataBytes: omittedBytes,
            serviceUUIDs: .init(raw.serviceUUIDs, maximum: limits.uuidsPerList),
            overflowServiceUUIDs: .init(raw.overflowServiceUUIDs, maximum: limits.uuidsPerList),
            solicitedServiceUUIDs: .init(raw.solicitedServiceUUIDs, maximum: limits.uuidsPerList),
            presentFields: present, unsupportedFields: unsupported, unsupportedFieldCount: raw.unsupportedFields.count,
            malformedFields: malformed, malformedFieldCount: raw.malformedFields.count,
            omittedFieldNames: raw.presentFields.count - present.count + raw.unsupportedFields.count - unsupported.count + raw.malformedFields.count - malformed.count)
        guard let encodedSize = try? JSONEncoder().encode(sample).count,
              encodedSize <= limits.sampleJSONBytes - retainedSampleJSONBytes else {
            droppedSamples += 1; return .limitReached("recordSizeLimit")
        }
        samples.append(sample)
        retainedSamples = samples.count
        retainedSampleJSONBytes += encodedSize; capturedPayloadBytes += sample.capturedPayloadBytes
        truncatedPayloadBytes += sample.truncatedPayloadBytes; truncatedTextCharacters += sample.truncatedTextCharacters
        omittedServiceDataEntries += sample.omittedServiceDataEntries; omittedServiceDataBytes += sample.omittedServiceDataBytes
        omittedUUIDs += sample.omittedUUIDs; unsupportedFieldCount += sample.unsupportedFieldCount
        malformedFieldCount += sample.malformedFieldCount; omittedFieldNames += sample.omittedFieldNames
        return .accepted
    }

    mutating func close(reason: String, at now: RadioSurveyClock) {
        guard status == "recording" else { return }
        status = "closed"; stopReason = String(reason.prefix(80))
        endedUptime = now.uptime.isFinite ? max(clockAnchor.uptime, now.uptime) : clockAnchor.uptime
        endedEpoch = now.epochSeconds.isFinite ? now.epochSeconds : createdEpoch
    }
}
