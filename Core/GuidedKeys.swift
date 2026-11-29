import Foundation

// B53: prompted windows are human annotations, never synthesized hardware input.
// All times use the session's continuous clock. A window is half-open [start,end).
enum WizardGuidedPhase: String, Codable, Sendable {
    case preparing, pressing, gap, awaitingConfirmation, confirmed, cancelled, interrupted
    var active: Bool { self == .preparing || self == .pressing || self == .gap || self == .awaitingConfirmation }
    var timed: Bool { self == .preparing || self == .pressing || self == .gap }
}
enum WizardGuidedInterrupt: String, Codable, Sendable { case timerDelayed, background, sessionEnded, checkpoint, timeLimit, storageError }
struct WizardGuidedAttempt: Codable, Equatable, Sendable {
    let number: Int
    let startSeconds: Double
    var endSeconds: Double
    var down = 0, up = 0, repeated = 0, media = 0, volume = 0
    var consistent: Bool {
        (1...3).contains(number) && startSeconds.isFinite && endSeconds.isFinite && startSeconds >= 0 && endSeconds >= startSeconds && endSeconds <= 900 && endSeconds-startSeconds <= 2.500001
        && [down,up,repeated,media,volume].allSatisfy { (0...1_000_000).contains($0) }
    }
    func contains(_ time: Double) -> Bool { time >= startSeconds && time < endSeconds }
}
struct WizardGuidedGroup: Codable, Equatable, Sendable {
    let id: Int
    let expected: WizardInputKind
    let startedSeconds: Double
    var mediaTestAtStart = false
    var interruption: WizardGuidedInterrupt? = nil
    var phase: WizardGuidedPhase = .preparing
    var deadline: Double? = nil
    var endedSeconds: Double? = nil
    var attempts: [WizardGuidedAttempt] = []
    var consistent: Bool {
        guard (1...24).contains(id), startedSeconds.isFinite, (0..<900).contains(startedSeconds), attempts.count <= 3,
              attempts.enumerated().allSatisfy({ $0.element.consistent && $0.element.number == $0.offset+1 && $0.element.startSeconds >= startedSeconds }),
              zip(attempts,attempts.dropFirst()).allSatisfy({ $0.endSeconds <= $1.startSeconds }) else { return false }
        guard (phase == .interrupted) == (interruption != nil) else { return false }
        if phase.active { guard endedSeconds == nil else { return false } }
        else { guard let endedSeconds, endedSeconds.isFinite, endedSeconds >= (attempts.last?.endSeconds ?? startedSeconds), endedSeconds <= 900 else { return false } }
        if phase.timed { guard let deadline, deadline.isFinite, deadline >= startedSeconds, deadline <= 900 else { return false } }
        else if deadline != nil { return false }
        switch phase {
        case .preparing: return attempts.isEmpty
        case .pressing: return !attempts.isEmpty && deadline == attempts.last?.endSeconds
        case .gap: return (1...2).contains(attempts.count) && (deadline ?? 0) >= (attempts.last?.endSeconds ?? 900)
        case .awaitingConfirmation,.confirmed: return attempts.count == 3 && attempts.allSatisfy { abs(($0.endSeconds-$0.startSeconds)-2.5) < 0.000001 }
        case .cancelled,.interrupted: return true
        }
    }
}
struct WizardGuidedKeys: Codable, Equatable, Sendable {
    static let groupLimit=24
    static let pressSeconds=2.5
    static let maxLate=0.8
    var groups: [WizardGuidedGroup] = []
    var active: Bool { groups.last?.phase.active == true }
    var timed: Bool { groups.last?.phase.timed == true }
    var consistent: Bool {
        groups.count <= Self.groupLimit && groups.enumerated().allSatisfy { $0.element.id == $0.offset+1 && $0.element.consistent && (!$0.element.phase.active || $0.offset == groups.count-1) }
        && zip(groups,groups.dropFirst()).allSatisfy { ($0.endedSeconds ?? 901) <= $1.startedSeconds }
    }
    mutating func start(_ key: WizardInputKind, at time: Double, mediaTest: Bool = false) -> Bool {
        guard !active, groups.count < Self.groupLimit, time.isFinite, time >= (groups.last?.endedSeconds ?? 0), time+14 < 900 else { return false }
        groups.append(.init(id:groups.count+1,expected:key,startedSeconds:time,mediaTestAtStart:mediaTest,deadline:time+1.5));return true
    }
    func fits(inputTotal:Int, mediaTotal:Int, volumeTotal:Int) -> Bool {
        let attempts=groups.flatMap(\.attempts)
        return attempts.reduce(0) { $0+$1.down+$1.up+$1.repeated } <= inputTotal
            && attempts.reduce(0) { $0+$1.media } <= mediaTotal
            && attempts.reduce(0) { $0+$1.volume } <= volumeTotal
    }
    // Use actual cue time, not the precomputed schedule. No catch-up prompts after a stall.
    mutating func tick(at time: Double) -> Bool {
        guard let i=groups.indices.last, let due=groups[i].deadline, time.isFinite, time >= due else { return false }
        guard time-due <= Self.maxLate else { return finish(at:time,as:.interrupted,reason:.timerDelayed) }
        guard time+Self.pressSeconds <= 900 else { return finish(at:time,as:.interrupted,reason:.timeLimit) }
        switch groups[i].phase {
        case .preparing,.gap:
            let n=groups[i].attempts.count+1, end=time+Self.pressSeconds
            groups[i].attempts.append(.init(number:n,startSeconds:time,endSeconds:end))
            groups[i].phase = .pressing;groups[i].deadline=end
        case .pressing:
            if groups[i].attempts.count == 3 { groups[i].phase = .awaitingConfirmation;groups[i].deadline=nil }
            else { groups[i].phase = .gap;groups[i].deadline=time+1 }
        default: return false
        }
        return true
    }
    @discardableResult mutating func finish(at time: Double, as status: WizardGuidedPhase, reason: WizardGuidedInterrupt? = nil) -> Bool {
        guard let i=groups.indices.last, groups[i].phase.active, time.isFinite, time >= groups[i].startedSeconds,
              (status == .interrupted) == (reason != nil), [.confirmed,.cancelled,.interrupted].contains(status), status != .confirmed || groups[i].phase == .awaitingConfirmation else { return false }
        let end=min(900,time)
        guard end >= (groups[i].attempts.last?.startSeconds ?? groups[i].startedSeconds) else { return false }
        if groups[i].phase == .pressing, let j=groups[i].attempts.indices.last {
            groups[i].attempts[j].endSeconds=min(groups[i].attempts[j].endSeconds,max(groups[i].attempts[j].startSeconds,end))
        }
        guard end >= (groups[i].attempts.last?.endSeconds ?? groups[i].startedSeconds) else { return false }
        groups[i].phase=status;groups[i].interruption=reason;groups[i].deadline=nil;groups[i].endedSeconds=end;return true
    }
    // Attribute only accepted callbacks by their receipt times; delayed processing
    // may belong to an earlier window. Counters remain independent of retained detail.
    private mutating func record(at time: Double, _ counter: WritableKeyPath<WizardGuidedAttempt,Int>) {
        guard time.isFinite else { return }
        for i in groups.indices.reversed() where groups[i].startedSeconds <= time {
            for j in groups[i].attempts.indices where groups[i].attempts[j].contains(time) {
                let n=groups[i].attempts[j][keyPath:counter]
                if n < 1_000_000 { groups[i].attempts[j][keyPath:counter]=n+1 };return
            }
        }
    }
    mutating func recordInput(at time: Double, phase: WizardInputPhase) {
        switch phase { case .down:record(at:time,\.down);case .up:record(at:time,\.up);case .repeated:record(at:time,\.repeated);case .move:break }
    }
    mutating func recordMedia(at time: Double, volume: Bool) { record(at:time,volume ? \.volume : \.media) }
}
