import Foundation

// Local parser for the documented Apple PacketLogger record layout.
// Never stores command contents, event payloads, addresses, keys or ATT values.
// Only fixed-channel, complete ATT messages are classified. Fragmented and
// enhanced ATT channels are out of scope, and a connection handle is NOT a car ID.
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
    struct Parsed {let links:[Link];let coverage:ParseCoverage}
    static func parse(_ data:Data,wallStart:Double,durationMs:Int)throws->[Link] {
        try detailed(data,wallStart:wallStart,durationMs:durationMs).links
    }
    static func detailed(_ data: Data, wallStart: Double, durationMs: Int) throws -> Parsed {
        guard data.count >= 13, data.count <= maxBytes else { throw Failure.size }
        guard wallStart.isFinite, (1...180000).contains(durationMs) else { throw Failure.window }
        let b = Array(data)
        func u32(_ i: Int, _ little: Bool) -> UInt32 {
            if little { return UInt32(b[i]) | UInt32(b[i+1])<<8 | UInt32(b[i+2])<<16 | UInt32(b[i+3])<<24 }
            return UInt32(b[i])<<24 | UInt32(b[i+1])<<16 | UInt32(b[i+2])<<8 | UInt32(b[i+3])
        }
        let be = Int(u32(0,false)), le = Int(u32(0,true))
        func plausible(_ n: Int) -> Bool { n >= 9 && n <= 65535 && n <= b.count-4 }
        guard plausible(be) || plausible(le) else { throw Failure.format }
        let little = !plausible(be) && plausible(le)
        var offset=0, records=0, nextAlias=1
        var coverage=ParseCoverage()
        var active:[Int:Int]=[:], attrs:[Int:[Int:Int]]=[:], links:[Int:Link]=[:]
        while offset < b.count {
            guard b.count-offset >= 13 else { throw Failure.format }
            records += 1
            guard records <= 300000 else { throw Failure.resourceLimit }
            let length=Int(u32(offset,little))
            guard length>=9, length<=65535, length<=b.count-offset-4 else { throw Failure.format }
            let end=offset+4+length, payload=offset+13, type=b[offset+12]
            let sec=u32(offset+4,little), usec=u32(offset+8,little)
            guard usec<1_000_000 else { throw Failure.format }
            let relative=(Double(sec)+Double(usec)/1_000_000-wallStart)*1000
            offset=end
            // Observe disconnection only to separate a reused HCI handle.
            if type == 1, end-payload>=6, b[payload]==0x05, b[payload+2]==0 {
                let handle=(Int(b[payload+3])|Int(b[payload+4])<<8)&0xFFF
                active.removeValue(forKey:handle)
            }
            guard relative>=0,relative<Double(durationMs) else {continue}
            coverage.inWindowRecords+=1
            guard type==2 || type==3 else {coverage.otherRecords+=1;continue}
            guard end-payload>=4 else {coverage.malformedACL+=1;continue}
            let flags=Int(b[payload])|Int(b[payload+1])<<8
            let handle=flags&0xFFF,pb=(flags>>12)&3
            let aclLen=Int(b[payload+2])|Int(b[payload+3])<<8
            guard aclLen==end-payload-4 else {coverage.malformedACL+=1;continue}
            if pb==1 {coverage.fragmentedACL+=1;continue}
            guard aclLen>=4 else {coverage.malformedACL+=1;continue}
            let l2len=Int(b[payload+4])|Int(b[payload+5])<<8
            let cid=Int(b[payload+6])|Int(b[payload+7])<<8
            if l2len>aclLen-4 {coverage.fragmentedACL+=1;continue}
            guard l2len==aclLen-4 else {coverage.malformedACL+=1;continue}
            guard cid==4 else {coverage.otherChannelACL+=1;continue}
            guard l2len>=1 else {coverage.malformedACL+=1;continue}
            let op=b[payload+8]
            let kind: ATTKind
            var hasAttribute=false
            switch op {
            case 0x0A,0x0C: kind = .read; hasAttribute=true
            case 0x12,0x52,0xD2,0x16: kind = .write; hasAttribute=true
            case 0x1B: kind = .notify; hasAttribute=true
            case 0x1D: kind = .indicate; hasAttribute=true
            case 0x1E: kind = .confirm
            case 0x01,0x0B,0x0D,0x13,0x17,0x19: kind = .response
            default: kind = .other
            }
            if hasAttribute && l2len<3 {coverage.malformedACL+=1;continue}
            coverage.completeATT+=1
            let alias: Int
            if let existing=active[handle] { alias=existing }
            else {
                guard nextAlias<=32 else { throw Failure.resourceLimit }
                alias=nextAlias; nextAlias+=1; active[handle]=alias; links[alias]=Link(id:alias)
            }
            var attributeAlias:Int?=nil
            if hasAttribute {
                let attribute=Int(b[payload+9])|Int(b[payload+10])<<8
                if let known=attrs[alias]?[attribute] { attributeAlias=known }
                else if (attrs[alias]?.count ?? 0)<512 {
                    let a=(attrs[alias]?.count ?? 0)+1
                    attrs[alias,default:[:]][attribute]=a; attributeAlias=a
                }
            }
            let event=ATTEvent(ms:Int(relative),direction:type==2 ? .phoneToPeer:.peerToPhone,
                               kind:kind,attributeAlias:attributeAlias,valueBytes:max(0,l2len-(hasAttribute ? 3:1)))
            if links[alias]!.events.count<maxPerLink { links[alias]!.events.append(event) }
            else { links[alias]!.omitted+=1 }
        }
        return Parsed(links:links.values.sorted { $0.id<$1.id },coverage:coverage)
    }
}
