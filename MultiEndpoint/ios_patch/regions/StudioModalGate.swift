// Shared, independently testable modal lifecycle. One request at a time;
// an old delegate result cannot unlock or alter a newer request.
struct StudioModalGate {
    private(set) var id: UUID?
    private var awaitsDelivery = false
    var isLocked: Bool { id != nil }
    mutating func begin(_ request: UUID, delivery: Bool) -> Bool {
        guard id == nil else { return false }
        id = request; awaitsDelivery = delivery
        return true
    }
    mutating func receive(_ request: UUID) -> Bool {
        guard id == request, awaitsDelivery else { return false }
        awaitsDelivery = false
        return true
    }
    // Returns true only if a delivery was dismissed without a delegate result.
    mutating func dismiss() -> Bool {
        let cancelled = id != nil && awaitsDelivery
        id = nil; awaitsDelivery = false
        return cancelled
    }
}
