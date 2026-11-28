import Foundation

// Local parser for the documented Apple PacketLogger record layout.
// Never stores command contents, event payloads, addresses, keys or ATT values.
// Fixed-channel ATT uses bounded ACL reassembly. Enhanced ATT channels remain
// unclassified, and a connection handle is NOT a car ID.
enum PacketLogger {
    static let maxBytes = 32 * 1024 * 1024
    static let maxPerLink = 2500
    struct Link: Identifiable {
        let id: Int
        var events: [ATTEvent] = []
        var omitted = 0
        var selection: HCISelection {
            HCISelection(linkAlias:id,events:events,omitted:omitted,source:"PacketLogger ACL ATT metadata")
        }
    }
    enum Failure: Error { case size, format, window, resourceLimit }
    struct Parsed {let links:[Link];let coverage:ParseCoverage; let classicHID: ClassicHIDSummary; let totalRecords: Int; let sessionChecks: [WizardLogWindowCheck]?; let protocolEvidence: WizardProtocolEvidence}
    static func parse(_ data:Data,wallStart:Double,durationMs:Int)throws->[Link] {
        try detailed(data,wallStart:wallStart,durationMs:durationMs).links
    }
    static func detailed(_ data: Data, wallStart: Double, durationMs: Int) throws -> Parsed {
        let parser = try Stream(wallStart: wallStart, durationMs: durationMs)
        try data.withUnsafeBytes { bytes in
            try parser.append(bytes.bindMemory(to: UInt8.self))
        }
        return try parser.finish()
    }
    static func detailed(_ url: URL, wallStart: Double, durationMs: Int) throws -> Parsed {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size >= 13, size <= maxBytes else { throw Failure.size }
        let parser = try Stream(wallStart: wallStart, durationMs: durationMs)
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        while let data = try file.read(upToCount: 65536), !data.isEmpty {
            try data.withUnsafeBytes { try parser.append($0.bindMemory(to: UInt8.self)) }
        }
        guard parser.totalBytes == size else { throw Failure.format }
        return try parser.finish()
    }

    // One record at a time; same metadata-only classifier and same resource caps.
    // Neither input payloads nor whole archive members are retained in the result.
    final class Stream {
        private let wallStart: Double, durationMs: Int
        private var buffer: [UInt8] = []
        private var little: Bool?
        private var expected = 4
        private(set) var totalBytes = 0
        private var records = 0, nextAlias = 1
        private var coverage = ParseCoverage()
        private var hidObserver: ClassicHIDObserver
        private var tracker: WizardLogWindowTracker?
        private var active: [Int:Int] = [:], attrs: [Int:[Int:Int]] = [:], links: [Int:Link] = [:]
        init(wallStart: Double, durationMs: Int, window: WizardLogWindowSpec? = nil) throws {
            guard wallStart.isFinite, (1...180000).contains(durationMs) else { throw Failure.window }
            self.wallStart = wallStart; self.durationMs = durationMs; self.tracker = window.map(WizardLogWindowTracker.init)
            self.hidObserver = ClassicHIDObserver(window:window)
        }
        private func u32(_ b: [UInt8], _ i: Int, _ little: Bool) -> UInt32 {
            if little { return UInt32(b[i]) | UInt32(b[i+1])<<8 | UInt32(b[i+2])<<16 | UInt32(b[i+3])<<24 }
            return UInt32(b[i])<<24 | UInt32(b[i+1])<<16 | UInt32(b[i+2])<<8 | UInt32(b[i+3])
        }
        func append(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            try Task.checkCancellation()
            guard bytes.count <= maxBytes - totalBytes else { throw Failure.size }
            totalBytes += bytes.count
            var position = 0
            while position < bytes.count {
                try Task.checkCancellation()
                let n = min(expected - buffer.count, bytes.count - position)
                buffer.append(contentsOf: bytes[position..<(position+n)])
                position += n
                if buffer.count != expected { continue }
                if expected == 4 {
                    if little == nil {
                        let be = Int(u32(buffer, 0, false)), le = Int(u32(buffer, 0, true))
                        guard (9...65535).contains(be) || (9...65535).contains(le) else { throw Failure.format }
                        little = !(9...65535).contains(be)
                    }
                    guard let little else { throw Failure.format }
                    let length = Int(u32(buffer, 0, little))
                    guard (9...65535).contains(length) else { throw Failure.format }
                    expected = 4 + length
                } else {
                    guard let little else { throw Failure.format }
                    try record(buffer, little: little)
                    buffer.removeAll(keepingCapacity: true); expected = 4
                }
            }
        }
        func finish() throws -> Parsed {
            try Task.checkCancellation()
            guard totalBytes >= 13 else { throw Failure.size }
            guard buffer.isEmpty, records > 0 else { throw Failure.format }
            return Parsed(links: links.values.sorted { $0.id < $1.id }, coverage: coverage, classicHID: hidObserver.summary, totalRecords: records, sessionChecks: tracker?.finish(),protocolEvidence:hidObserver.protocolEvidence)
        }
        private func record(_ b: [UInt8], little: Bool) throws {
            records += 1
            guard records <= 300000 else { throw Failure.resourceLimit }
            let end = b.count, payload = 13, type = b[12]
            let sec = u32(b, 4, little), usec = u32(b, 8, little)
            guard usec < 1_000_000 else { throw Failure.format }
            let epoch = Double(sec) + Double(usec)/1_000_000
            let raw = Array(b[payload..<end]), previousMalformed = hidObserver.protocolEvidence.acl.malformed
            let hidKind = hidObserver.observe(type:type,data:raw,epoch:epoch)
            tracker?.observe(epoch:epoch,hid:hidKind)
            let relative = (epoch-wallStart)*1000
            if let boundary = BluetoothGenerationBoundary.detect(type:type,data:raw) {
                switch boundary { case .all: active.removeAll(); case .handle(let handle): active.removeValue(forKey:handle) }
            }
            guard relative>=0,relative<Double(durationMs) else {return}
            coverage.inWindowRecords+=1
            guard type==2 || type==3 else {coverage.otherRecords+=1;return}
            guard let sdu = hidObserver.lastSDU else {
                if hidObserver.protocolEvidence.acl.malformed > previousMalformed { coverage.malformedACL += 1 }
                else { coverage.fragmentedACL += 1 }
                return
            }
            let handle = sdu.handle, data = sdu.data, l2len = data.count
            guard sdu.cid==4 else {coverage.otherChannelACL+=1;return}
            guard l2len>=1 else {coverage.malformedACL+=1;return}
            let op=data[0]
            let kind: ATTKind
            var hasAttribute=false
            switch op {
            case 0x0A,0x0C: kind = .read; hasAttribute=true
            case 0x12,0x52,0xD2,0x16: kind = .write; hasAttribute=true
            case 0x1B: kind = .notify; hasAttribute=true
            case 0x1D: kind = .indicate; hasAttribute=true
            case 0x1E: kind = .confirm
            case 0x17: kind = .response; hasAttribute=true
            case 0x01,0x0B,0x0D,0x13,0x19: kind = .response
            default: kind = .other
            }
            if hasAttribute && l2len<3 {coverage.malformedACL+=1;return}
            let valueOffset = [0x0C,0x16,0x17].contains(op) ? 5 : op == 0xD2 ? 15 : (hasAttribute ? 3 : 1)
            guard l2len >= valueOffset else { coverage.malformedACL += 1; return }
            coverage.completeATT+=1
            let alias: Int
            if let existing=active[handle] { alias=existing }
            else {
                guard nextAlias<=32 else { throw Failure.resourceLimit }
                alias=nextAlias; nextAlias+=1; active[handle]=alias; links[alias]=Link(id:alias)
            }
            var attributeAlias:Int?=nil
            if hasAttribute {
                let attribute=Int(data[1])|Int(data[2])<<8
                if let known=attrs[alias]?[attribute] { attributeAlias=known }
                else if (attrs[alias]?.count ?? 0)<512 {
                    let a=(attrs[alias]?.count ?? 0)+1
                    attrs[alias,default:[:]][attribute]=a; attributeAlias=a
                }
            }
            let event=ATTEvent(ms:Int(relative),direction:type==2 ? .phoneToPeer:.peerToPhone,
                               kind:kind,attributeAlias:attributeAlias,valueBytes:l2len-valueOffset)
            if links[alias]!.events.count<maxPerLink { links[alias]!.events.append(event) }
            else { links[alias]!.omitted+=1 }
        }
    }
}
