// Optional source for the official NBIoTBleKit Swift demo project.
// Not built or linked into NineBotTrace. No network, credential handling, or vehicle control.
import Foundation

struct NBTSDKReadOnlyExporter {
    struct Values: Codable {
        let powerPercent: Int
        let speedMode: Int
        let currentSpeed: Int
        let totalRange: Int
        let remainingRange: Int
    }
    private struct Receipt: Encodable {
        let kind = "ninebot_authorized_sdk_readonly_result"
        let schema = 1
        let sdkVersion: String
        let startedAt: Double
        let endedAt: Double
        let outcome: String
        let values: Values?
    }
    // Called at the start of an explicitly authorized read-only query; no automatic actions.
    static func start() -> Double { Date().timeIntervalSince1970 }
    static func write(sdkVersion: String, startedAt: Double, values: Values?, to directory: URL,
                      endedAt: Double = Date().timeIntervalSince1970) throws -> URL {
        guard startedAt.isFinite, endedAt.isFinite, startedAt>0, endedAt>=startedAt, endedAt<=4_102_444_800, endedAt-startedAt<=120,
              !sdkVersion.isEmpty, sdkVersion.count<=40,
              sdkVersion.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " ._-/()+".unicodeScalars.contains($0) }),
              sdkVersion.range(of:"[0-9]{7,}|(?i:password|secret|token|devicekey|imei|serial|密码|密钥|序列号)",options:.regularExpression)==nil else {throw CocoaError(.coderInvalidValue)}
        if let v=values {guard (0...100).contains(v.powerPercent),(0...3).contains(v.speedMode),(0...300).contains(v.currentSpeed),(0...100_000_000).contains(v.totalRange),(0...1_000_000).contains(v.remainingRange) else{throw CocoaError(.coderInvalidValue)}}
        let receipt=Receipt(sdkVersion:sdkVersion,startedAt:startedAt,endedAt:endedAt,outcome:values == nil ? "queryFailure":"querySuccess",values:values)
        let url=directory.appendingPathComponent("NBT-SDK-\(UUID().uuidString).nbtsdk")
        #if os(iOS)
        try JSONEncoder().encode(receipt).write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(receipt).write(to:url,options:.atomic)
        #endif
        return url
    }
}

#if canImport(NBIoTBleKit)
import NBIoTBleKit
extension NBTSDKReadOnlyExporter {
    // Only documented callback fields, never the description, credentials or raw bytes.
    static func writeOfficialCallback(sdkVersion:String,startedAt:Double,info:NBVehicleInfo?,error:Error?,to directory:URL)throws->URL {
        let values:Values? = error == nil ? info.map { Values(powerPercent:Int($0.powerPercent),speedMode:Int($0.speedMode.rawValue),currentSpeed:Int($0.currentSpeed),totalRange:Int($0.totalRange),remainingRange:Int($0.remainingRange)) } : nil
        return try write(sdkVersion:sdkVersion,startedAt:startedAt,values:values,to:directory)
    }
}
#endif
