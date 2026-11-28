import ActivityKit
import Foundation

// No vehicle identifiers, diagnostic payloads, credentials or network data.
struct CaptureActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var sessionOpen: Bool
    }
    let sessionID: UUID
    let beganAt: Date
    let deadline: Date
    var timerRange: ClosedRange<Date>? {
        guard beganAt.timeIntervalSince1970.isFinite, deadline.timeIntervalSince1970.isFinite,
              beganAt <= deadline else { return nil }
        return beganAt...deadline
    }
}
