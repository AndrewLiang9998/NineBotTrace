import Foundation

// Cumulative detail removals caused by the metadata byte budget. Parser limits
// remain in their original omission counters. This never represents raw-file loss.
struct WizardMetadataBudgetStatus: Codable, Equatable, Sendable {
    var protocolSamplesRemoved = 0
    var markChecksRemoved = 0
    var inputEventsRemoved = 0
    var legacyInputEventsRemoved = 0
    var inputSourcesRemoved = 0
    var mediaDetailsRemoved: Int? = nil
    var consistent: Bool {
        let values = [protocolSamplesRemoved,markChecksRemoved,inputEventsRemoved,legacyInputEventsRemoved,inputSourcesRemoved,mediaDetailsRemoved ?? 0]
        return values.allSatisfy { (0...1_000_000_000).contains($0) } && values.contains { $0 > 0 }
    }
}

enum WizardMetadataBudget {
    static let hardLimit = 1_000_000
    static let targetBytes = 900_000
    enum Failure: Error { case invalidEvidence, irreducibleMetadata }
    struct Sizes {
        let compactDraft: Int, prettyDraft: Int, compactReport: Int, prettyReport: Int
        var maximum: Int { max(compactDraft,prettyDraft,compactReport,prettyReport) }
    }
    private enum Detail: CaseIterable { case protocolSamples, markChecks, inputEvents, legacyEvents, sources, mediaDetails }

    // A single report constructor also lets callers measure running checkpoints
    // exactly; it does not require the session to be complete or export anything.
    static func report(for draft: WizardDraft) -> WizardSanitizedReport {
        let state = draft.originalsPurged == true ? "originals_removed" : draft.localLogs.isEmpty ? "not_imported" : "retained_unverified"
        return WizardSanitizedReport(clockValid:draft.clockValid,omittedEvents:draft.omittedEvents,before:draft.before,after:draft.after,
            outcome:draft.outcome,timeline:draft.timeline,localLogCount:draft.localLogs.count,logEvidence:state,
            logChecks:draft.logChecks,beforeQuality:.assess(draft.before?.bleWindow),afterQuality:.assess(draft.after?.bleWindow),
            userNotes:draft.userNotes,operationEvidence:draft.operationEvidence,vehicleProfile:draft.vehicleProfile,
            bleBroadcastStats:draft.bleBroadcastStats,sdkEvidence:draft.sdkEvidence,metadataBudget:draft.metadataBudget,
            captureBuild:draft.captureBuild,buttonOnly:draft.buttonOnly,automaticGuidance:draft.automaticGuidance)
    }
    static func sizes(of draft: WizardDraft) throws -> Sizes {
        let encoder = JSONEncoder(), report = report(for:draft)
        let compactDraft = try encoder.encode(draft).count, compactReport = try encoder.encode(report).count
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        return try Sizes(compactDraft:compactDraft,prettyDraft:encoder.encode(draft).count,
                         compactReport:compactReport,prettyReport:encoder.encode(report).count)
    }

    static func compact(_ original: WizardDraft) throws -> WizardDraft {
        guard let phase = WizardStep(rawValue:original.step), original.isValid(step:phase) else { throw Failure.invalidEvidence }
        // Avoid first allocating a multi-megabyte JSON document merely to discover
        // that its bounded arrays exceed the limit. This is a strict LOWER bound;
        // only the final actual four encodings decide whether a result can return.
        if minimumDetailBytes(original) < hardLimit, try sizes(of:original).maximum < hardLimit { return original }
        var value = original
        for _ in 0..<80 {
            let choices = Detail.allCases.map { ($0, estimatedCost($0,in:value)) }
            guard let choice = choices.max(by: { $0.1 < $1.1 }), choice.1 > 0 else { throw Failure.irreducibleMetadata }
            var status = value.metadataBudget ?? WizardMetadataBudgetStatus()
            let removed = shrink(choice.0,in:&value)
            guard removed > 0 else { throw Failure.irreducibleMetadata }
            switch choice.0 {
            case .protocolSamples: status.protocolSamplesRemoved += removed
            case .markChecks: status.markChecksRemoved += removed
            case .inputEvents: status.inputEventsRemoved += removed
            case .legacyEvents: status.legacyInputEventsRemoved += removed
            case .sources: status.inputSourcesRemoved += removed
            case .mediaDetails: status.mediaDetailsRemoved = (status.mediaDetailsRemoved ?? 0)+removed
            }
            value.metadataBudget = status
            guard status.consistent, value.isValid(step:phase) else { throw Failure.invalidEvidence }
            if minimumDetailBytes(value) <= targetBytes, try sizes(of:value).maximum <= targetBytes { return value }
        }
        throw Failure.irreducibleMetadata
    }

    private static func protocols(_ draft: WizardDraft) -> [WizardProtocolEvidence] {
        (draft.logChecks ?? []).flatMap { check in
            (check.protocolEvidence.map { [$0] } ?? []) + (check.archiveHID?.members.compactMap(\.protocolEvidence) ?? [])
        }
    }
    private static func minimumDetailBytes(_ draft: WizardDraft) -> Int {
        let protocols = protocols(draft)
        // Each encoded sample has required named fields (>100 ASCII bytes),
        // each mark has five (>90); these terms ignore indentation and optional data.
        return protocols.reduce(0) { $0 + $1.hidSamples.count*100 + ($1.markChecks?.count ?? 0)*90 }
    }
    private static func estimatedCost(_ detail: Detail, in draft: WizardDraft) -> Int {
        switch detail {
        case .protocolSamples:
            return protocols(draft).reduce(0) { sum,p in sum + p.hidSamples.reduce(0) { $0+240+($1.windows?.count ?? 0)*130 } }
        case .markChecks: return protocols(draft).reduce(0) { $0+($1.markChecks?.count ?? 0)*230 }
        case .inputEvents: return (draft.operationEvidence?.inputCapture?.events.count ?? 0)*320
        case .legacyEvents: return (draft.operationEvidence?.inputEvents.count ?? 0)*180
        case .mediaDetails: return (draft.operationEvidence?.mediaCapture?.events.count ?? 0)*350 + protocols(draft).reduce(0) { $0+($1.mediaWire?.samples.count ?? 0)*450 }
        case .sources:
            return draft.operationEvidence?.inputCapture?.sources.reduce(0) { $0+300+$1.elements.count*80+$1.remappings.count*200 } ?? 0
        }
    }
    private static func modifyProtocols(_ draft: inout WizardDraft, _ transform: (inout WizardProtocolEvidence) -> Int) -> Int {
        guard var checks = draft.logChecks else { return 0 }
        var removed = 0
        for i in checks.indices {
            if var protocolEvidence = checks[i].protocolEvidence {
                removed += transform(&protocolEvidence); checks[i].protocolEvidence = protocolEvidence
            }
            if var archive = checks[i].archiveHID {
                for j in archive.members.indices {
                    if var protocolEvidence = archive.members[j].protocolEvidence {
                        removed += transform(&protocolEvidence); archive.members[j].protocolEvidence = protocolEvidence
                    }
                }
                checks[i].archiveHID = archive
            }
        }
        draft.logChecks = checks
        return removed
    }
    private static func shrink(_ detail: Detail, in draft: inout WizardDraft) -> Int {
        switch detail {
        case .protocolSamples:
            return modifyProtocols(&draft) { evidence in
                let removed = evidence.hidSamples.count-evidence.hidSamples.count/2
                evidence.hidSamples = Array(evidence.hidSamples.prefix(evidence.hidSamples.count/2))
                evidence.omittedHIDSamples += removed
                return removed
            }
        case .markChecks:
            return modifyProtocols(&draft) { evidence in
                guard let marks = evidence.markChecks, !marks.isEmpty else { return 0 }
                // Keep whole mark groups: all tested offsets for a retained mark
                // stay together; never silently favor one clock hypothesis.
                let indices = Array(Set(marks.map(\.markIndex))).sorted()
                let retained = Set(indices.prefix(indices.count/2))
                let kept = marks.filter { retained.contains($0.markIndex) }
                evidence.markChecks = kept.isEmpty ? nil : kept
                return marks.count-kept.count
            }
        case .inputEvents:
            guard var operation = draft.operationEvidence, var capture = operation.inputCapture else { return 0 }
            let removed = capture.events.count-capture.events.count/2
            capture.events = Array(capture.events.prefix(capture.events.count/2))
            capture.omittedEvents = capture.totalEvents-capture.events.count
            operation.inputCapture = capture; draft.operationEvidence = operation
            return removed
        case .legacyEvents:
            guard var operation = draft.operationEvidence else { return 0 }
            let removed = operation.inputEvents.count-operation.inputEvents.count/2
            operation.inputEvents = Array(operation.inputEvents.prefix(operation.inputEvents.count/2))
            operation.omittedInputEvents = min(1_000_000,operation.omittedInputEvents+removed)
            draft.operationEvidence = operation
            return removed
        case .mediaDetails:
            var removed=modifyProtocols(&draft) { evidence in evidence.mediaWire?.trim() ?? 0 }
            if var operation=draft.operationEvidence, var capture=operation.mediaCapture { removed += capture.trim();operation.mediaCapture=capture;draft.operationEvidence=operation }
            return removed
        case .sources:
            guard var operation = draft.operationEvidence, var capture = operation.inputCapture else { return 0 }
            let removed = capture.sources.count-capture.sources.count/2
            capture.sources = Array(capture.sources.prefix(capture.sources.count/2))
            capture.omittedSources = min(1_000_000,capture.omittedSources+removed)
            operation.inputCapture = capture; draft.operationEvidence = operation
            return removed
        }
    }
}
