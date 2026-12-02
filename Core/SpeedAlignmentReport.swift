import Foundation

struct SpeedAlignmentPair: Codable, Sendable, Equatable {
    let gpsSampleEpoch: Double
    let estimatedGPSSampleUptime: Double
    let vehicleReplyUptime: Double
    let vehicleKPH: Double
    let gpsKPH: Double
    let gpsAccuracyKPH: Double
    let alignmentDistanceSeconds: Double
    var valid: Bool {
        [gpsSampleEpoch,estimatedGPSSampleUptime,vehicleReplyUptime].allSatisfy { $0.isFinite && $0 >= 0 } &&
        [vehicleKPH,gpsKPH].allSatisfy { $0.isFinite && (0...300).contains($0) } &&
        gpsAccuracyKPH.isFinite && (0...7.2).contains(gpsAccuracyKPH) &&
        alignmentDistanceSeconds.isFinite && (0...0.500001).contains(alignmentDistanceSeconds) &&
        abs(abs(vehicleReplyUptime-estimatedGPSSampleUptime)-alignmentDistanceSeconds) < 0.000001
    }
}

struct SpeedAlignmentReport: Codable, Sendable, Equatable {
    var schema = "SpeedAlignment-v1"
    var pairs: [SpeedAlignmentPair] = []
    var medianVehicleMinusGPSKPH: Double?
    var p95AbsoluteDifferenceKPH: Double?
    var medianGPSAccuracyKPH: Double?
    var apparentLagSeconds: Double?
    var apparentLagCorrelation: Double?
    var lagCommonSamples = 0
    var lagSearchStepSeconds: Double = 0.05
    var reason = "insufficientOverlap"
    var interpretation = "Comparison only. Vehicle timestamps are reply receipts, GPS time is estimated from wall/uptime anchors. Neither proves physical speed accuracy. Positive apparent lag means a later vehicle reply best matches GPS. The lag is a search-grid estimate, not measured display/GPS delay or a confidence bound."
    var valid: Bool {
        guard schema == "SpeedAlignment-v1", pairs.count <= 2000, pairs.allSatisfy(\.valid),
              Set(pairs.map(\.gpsSampleEpoch)).count == pairs.count,
              (0...2000).contains(lagCommonSamples), lagSearchStepSeconds == 0.05,
              medianVehicleMinusGPSKPH.map({ $0.isFinite && (-300...300).contains($0) }) ?? true,
              p95AbsoluteDifferenceKPH.map({ $0.isFinite && (0...300).contains($0) }) ?? true,
              medianGPSAccuracyKPH.map({ $0.isFinite && (0...7.2).contains($0) }) ?? true else { return false }
        if pairs.isEmpty && [medianVehicleMinusGPSKPH,p95AbsoluteDifferenceKPH,medianGPSAccuracyKPH].contains(where: { $0 != nil }) { return false }
        if apparentLagSeconds == nil { return apparentLagCorrelation == nil }
        guard let lag = apparentLagSeconds, let correlation = apparentLagCorrelation else { return false }
        return lag.isFinite && abs(lag) < 1.5 && correlation.isFinite && (0.9...1).contains(correlation) &&
            lagCommonSamples >= 20 && pairs.count >= 10 && reason == "apparentLagEstimateRequiresIndependentReference"
    }
    static func calculate(_ evidence: SpeedBenchmarkEvidence) -> Self {
        var output = Self()
        guard !evidence.hasIncompleteSpeedPreview else {
            output.reason = "boundedPreviewRequiresRawAnalysis"; return output
        }
        guard let start = evidence.markers.first(where: { $0.kind == "rideStart" })?.uptime,
              let close = evidence.endUptime, start.isFinite, close.isFinite, start >= 0 else { return output }
        guard evidence.targetRideEndUptime.map({ $0.isFinite && $0 >= start }) ?? true else { return output }
        let end = min(close,evidence.targetRideEndUptime ?? close)
        guard end.isFinite, end > start else { return output }
        guard (evidence.sensorExtension?.clock.wallDiscontinuities ?? 0) == 0,
              (evidence.quality?.clockDiscontinuities ?? 0) == 0 else { output.reason = "wallClockDiscontinuity"; return output }
        // Also check the raw callback pairs. Legacy archives and recovered runs
        // may not have an extended clock summary at all.
        let rawGPS = evidence.locations.filter { $0.valid && $0.receivedUptime >= start && $0.receivedUptime <= end }
            .sorted { $0.receivedUptime < $1.receivedUptime }
        let offsets = rawGPS.map { $0.receivedEpoch-$0.receivedUptime }
        guard !zip(offsets,offsets.dropFirst()).contains(where: { abs($1-$0) > 0.25 }) else {
            output.reason = "wallClockDiscontinuity"; return output
        }
        let candidates = evidence.reads.compactMap { item -> (t: Double,v: Double)? in
            guard item.stage == "ride", item.register == evidence.captureProfile?.speedRegister, item.result == "accepted",
                  let t = item.receivedUptime, let v = item.value, t.isFinite, v.isFinite, (0...300).contains(v), t >= start, t <= end else { return nil }
            return (t,v)
        }
        let vehicle = Dictionary(grouping:candidates,by: { $0.t }).values.compactMap { samples -> (t:Double,v:Double)? in
            guard let first = samples.first, samples.allSatisfy({ $0.v == first.v }) else { return nil }
            return first
        }.sorted { $0.t < $1.t }
        let gpsCandidates = rawGPS.filter {
            SpeedSensorReadiness.gpsCalibrationCandidate($0) && SpeedSensorReadiness.gpsInWindow($0,start: start,end: end) &&
                (0...300).contains($0.speedMPS*3.6)
        }
        let gps = Dictionary(grouping:gpsCandidates,by: \.sampleEpoch).values.compactMap { samples -> B82RideEvidence.Location? in
            guard let first = samples.first, samples.allSatisfy({ sample in
                sample.speedMPS == first.speedMPS && sample.speedAccuracyMPS == first.speedAccuracyMPS &&
                abs(SpeedSensorReadiness.gpsSampleUptime(sample)-SpeedSensorReadiness.gpsSampleUptime(first)) <= 0.05
            }) else { return nil }
            return samples.min(by: { $0.receivedUptime < $1.receivedUptime })
        }.sorted { $0.sampleEpoch < $1.sampleEpoch }
        guard !vehicle.isEmpty, !gps.isEmpty else { return output }
        guard gps.count <= 2000 else { output.reason = "inputLimitExceeded"; return output }
        func nearest(_ time: Double) -> (t: Double,v: Double)? {
            guard time.isFinite else { return nil }
            var lo = 0, hi = vehicle.count
            while lo < hi { let mid = (lo+hi)/2; if vehicle[mid].t < time { lo = mid+1 } else { hi = mid } }
            let candidates = [lo-1,lo].filter { $0 >= 0 && $0 < vehicle.count }
            guard let i = candidates.min(by: { abs(vehicle[$0].t-time) < abs(vehicle[$1].t-time) }), abs(vehicle[i].t-time) <= 0.5 else { return nil }
            return vehicle[i]
        }
        for sample in gps {
            let t = SpeedSensorReadiness.gpsSampleUptime(sample)
            guard let matched = nearest(t) else { continue }
            output.pairs.append(.init(gpsSampleEpoch: sample.sampleEpoch,estimatedGPSSampleUptime: t,
                vehicleReplyUptime: matched.t,vehicleKPH: matched.v,gpsKPH: sample.speedMPS*3.6,
                gpsAccuracyKPH: sample.speedAccuracyMPS*3.6,alignmentDistanceSeconds: abs(matched.t-t)))
        }
        func quantile(_ values: [Double],_ p: Double) -> Double? {
            let sorted = values.sorted(); guard !sorted.isEmpty else { return nil }
            return sorted[min(sorted.count-1,max(0,Int(ceil(Double(sorted.count)*p))-1))]
        }
        output.medianVehicleMinusGPSKPH = quantile(output.pairs.map { $0.vehicleKPH-$0.gpsKPH },0.5)
        output.p95AbsoluteDifferenceKPH = quantile(output.pairs.map { abs($0.vehicleKPH-$0.gpsKPH) },0.95)
        output.medianGPSAccuracyKPH = quantile(output.pairs.map(\.gpsAccuracyKPH),0.5)
        output.reason = output.pairs.count >= 10 ? "comparisonAvailableLagUnproven" : "insufficientOverlap"
        guard gps.count >= 20, let minSpeed = gps.map(\.speedMPS).min(), let maxSpeed = gps.map(\.speedMPS).max(),
              (maxSpeed-minSpeed)*3.6 >= 10 else { return output }
        let lags = (-30...30).map { Double($0)*0.05 }
        // Every lag trial uses the SAME GPS observations. Otherwise a trial can
        // look better simply by dropping difficult edge/gap samples.
        let common = gps.filter { g in
            let t = SpeedSensorReadiness.gpsSampleUptime(g)
            return lags.allSatisfy { nearest(t+$0) != nil }
        }
        guard common.count >= 20, Double(common.count) >= Double(gps.count)*0.9 else { return output }
        output.lagCommonSamples = common.count
        var trials: [(lag: Double,error: Double,correlation: Double)] = []
        for lag in lags {
            let pairs = common.compactMap { g -> (Double,Double)? in
                guard let v = nearest(SpeedSensorReadiness.gpsSampleUptime(g)+lag) else { return nil }
                return (g.speedMPS*3.6,v.v)
            }
            guard pairs.count == common.count else { continue }
            let n = Double(pairs.count), gx = pairs.reduce(0) { $0+$1.0 }/n, vy = pairs.reduce(0) { $0+$1.1 }/n
            let xx = pairs.reduce(0) { $0+pow($1.0-gx,2) }, yy = pairs.reduce(0) { $0+pow($1.1-vy,2) }
            guard xx > 1, yy > 1 else { continue }
            let correlation = max(-1,min(1,pairs.reduce(0) { $0+($1.0-gx)*($1.1-vy) }/sqrt(xx*yy)))
            let error = sqrt(pairs.reduce(0) { $0+pow(($1.1-vy)-($1.0-gx),2) }/n)
            guard correlation.isFinite,error.isFinite else { continue }
            trials.append((lag,error,correlation))
        }
        guard let best = trials.min(by: { $0.error < $1.error }), let zero = trials.first(where: { $0.lag == 0 }),
              best.correlation >= 0.9, zero.error-best.error >= 0.3, abs(best.lag) < 1.5,
              let alternate = trials.filter({ abs($0.lag-best.lag) >= 0.25 }).min(by: { $0.error < $1.error }), alternate.error-best.error >= 0.1 else { return output }
        output.apparentLagSeconds = best.lag; output.apparentLagCorrelation = best.correlation
        output.reason = "apparentLagEstimateRequiresIndependentReference"
        return output
    }
}
