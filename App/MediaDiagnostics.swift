import AVFoundation
import MediaPlayer
import Foundation
import UIKit

// An explicit, finite audible playback experiment; never a global key monitor.
private final class B50CommandLease: @unchecked Sendable {
    private let lock=NSLock()
    private var active=true
    func close() { lock.lock();active=false;lock.unlock() }
    func isOpen() -> Bool { lock.lock();defer{lock.unlock()};return active }
}
@MainActor
final class B50MediaProbe {
    typealias Sink = (B50MediaKind, Double, Double?, Double?, [String]?) -> Void
    private let clock: @Sendable () -> Double
    private let emit: Sink
    private var token: UUID?
    private var volume: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var player: AVAudioPlayer?
    private var deadline: Timer?
    private var deadlineAt: Double?
    private var expectsPlayback = false
    private var targets: [(MPRemoteCommand, Any, Bool)] = []
    private var testID: UUID?
    private var lease: B50CommandLease?
    private var oldCategory: AVAudioSession.Category?
    private var oldMode: AVAudioSession.Mode = .default
    private var oldOptions: AVAudioSession.CategoryOptions = []
    private var didActivate = false
    private var oldInfo: [String:Any]?
    private var track = 0
    var testActive: Bool { testID != nil }
    init(clock: @escaping @Sendable () -> Double, emit: @escaping Sink) { self.clock=clock;self.emit=emit }
    private func note(_ kind: B50MediaKind, routes: [String]?=nil) { emit(kind,clock(),nil,nil,routes) }

    private static func routes(_ audio: AVAudioSession) -> [String] {
        let names = audio.currentRoute.outputs.map { port -> String in
            switch port.portType {
            case .builtInSpeaker: return "speaker"
            case .builtInReceiver: return "receiver"
            case .bluetoothA2DP: return "bluetoothA2DP"
            case .bluetoothHFP: return "bluetoothHFP"
            case .bluetoothLE: return "bluetoothLE"
            case .headphones: return "headphones"
            case .carAudio: return "carAudio"
            case .airPlay: return "airPlay"
            case .usbAudio: return "usb"
            default: return "other"
            }
        }
        return Array(Set(names)).sorted()
    }
    func beginObservation() {
        guard token == nil else { return }
        let id=UUID(), time=clock;token=id
        let audio=AVAudioSession.sharedInstance()
        note(.observing,routes:Self.routes(audio))
        volume=audio.observe(\.outputVolume,options:[.old,.new]) { [weak self] _, change in
            guard let old=change.oldValue,let new=change.newValue,old != new else { return }
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                self.emit(.volume,timestamp,Double(old),Double(new),nil)
            }
        }
        let nc=NotificationCenter.default
        notifications.append(nc.addObserver(forName:AVAudioSession.routeChangeNotification,object:audio,queue:.main) { [weak self] n in
            let reason=(n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                self.emit(.route,timestamp,nil,nil,Self.routes(AVAudioSession.sharedInstance()))
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue || reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue { self.endTest() }
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.interruptionNotification,object:audio,queue:.main) { [weak self] n in
            let began=(n.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue == AVAudioSession.InterruptionType.began.rawValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id,began else { return }
                self.emit(.interruption,timestamp,nil,nil,nil);self.endTest()
            }
        })
    }
    func suspend() {
        endTest()
        guard token != nil else { return }
        token=nil;volume?.invalidate();volume=nil
        for n in notifications { NotificationCenter.default.removeObserver(n) }
        notifications.removeAll();note(.suspended)
    }

    // Two finite, original, low-gain audible test tones. No bundled or network media.
    private static func wave(_ index: Int) -> Data {
        let rate=16_000,samples=rate*20
        var d=Data()
        func str(_ s:String) { d.append(contentsOf:s.utf8) }
        func u16(_ n:UInt16) { d.append(UInt8(truncatingIfNeeded:n));d.append(UInt8(truncatingIfNeeded:n>>8)) }
        func u32(_ n:UInt32) { for shift in stride(from:0,through:24,by:8) { d.append(UInt8(truncatingIfNeeded:n>>shift)) } }
        str("RIFF");u32(UInt32(36+samples*2));str("WAVEfmt ");u32(16);u16(1);u16(1);u32(UInt32(rate));u32(UInt32(rate*2));u16(2);u16(16)
        str("data");u32(UInt32(samples*2))
        let frequency=index == 0 ? 330.0 : 440.0
        for i in 0..<samples {
            let t=Double(i)/Double(rate)
            let envelope=min(1.0,min(t*12,Double(samples-i)/Double(rate)*12))
            let amplitude=0.12*envelope*(0.65+0.35*sin(t*2*Double.pi*0.5))
            u16(UInt16(bitPattern:Int16((32767*amplitude*sin(t*2*Double.pi*frequency)).rounded())))
        }
        return d
    }
    private func loadTrack(_ index:Int) throws {
        let p=try AVAudioPlayer(data:Self.wave(index))
        p.volume=0.3;p.numberOfLoops = 0;p.prepareToPlay()
        player?.stop();player=p;track=index
    }
    private func publishPlayback() {
        guard let player,testActive else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo=[
            MPMediaItemPropertyTitle:"NineBotTrace diagnostic tone \(track+1)",
            MPMediaItemPropertyPlaybackDuration:player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime:player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate:player.isPlaying ? 1.0 : 0.0
        ]
    }
    func beginTest() {
        guard token != nil,!testActive,UIApplication.shared.applicationState == .active else { return }
        let audio=AVAudioSession.sharedInstance()
        guard !audio.isOtherAudioPlaying else { note(.testBlocked);return }
        let id=UUID(), time=clock, ticket=B50CommandLease();testID=id;lease=ticket
        let expires=time()+60;deadlineAt=expires
        oldCategory=audio.category;oldMode=audio.mode;oldOptions=audio.categoryOptions
        oldInfo=MPNowPlayingInfoCenter.default().nowPlayingInfo
        do {
            try audio.setCategory(.playback,mode:.default,options:[.mixWithOthers])
            try audio.setActive(true);didActivate=true
            try loadTrack(0)
            let cc=MPRemoteCommandCenter.shared()
            let pairs:[(MPRemoteCommand,B50MediaKind)]=[(cc.playCommand,.play),(cc.pauseCommand,.pause),(cc.togglePlayPauseCommand,.toggle),(cc.nextTrackCommand,.next),(cc.previousTrackCommand,.previous),(cc.stopCommand,.stop)]
            for (command,kind) in pairs {
                let enabled=command.isEnabled;command.isEnabled=true
                let handler=command.addTarget { [weak self] _ in
                    let timestamp=time()
                    guard ticket.isOpen(), timestamp < expires else { return .commandFailed }
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.testID == id,ticket.isOpen() else { return }
                        self.receive(kind,at:timestamp)
                    }
                    return .success // accepted for this test, not proof of a physical key
                }
                targets.append((command,handler,enabled))
            }
            guard player?.play() == true else { throw NSError(domain:"B50MediaProbe",code:1) }
            expectsPlayback=true;note(.testStarted);publishPlayback()
            let timer=Timer(timeInterval:0.25,repeats:true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.testID == id else { return }
                    if self.clock() >= expires || UIApplication.shared.applicationState != .active || (self.expectsPlayback && self.player?.isPlaying != true) { self.endTest() }
                }
            }
            deadline=timer;RunLoop.main.add(timer,forMode:.common)
        } catch { note(.testFailed);endTest() }
    }
    private func receive(_ kind:B50MediaKind,at timestamp:Double) {
        guard testActive,UIApplication.shared.applicationState == .active,let player,let deadlineAt else { return }
        guard timestamp < deadlineAt, clock() < deadlineAt else { endTest();return }
        emit(kind,timestamp,nil,nil,nil)
        do {
            switch kind {
            case .play: if !player.play() { throw NSError(domain:"B50MediaProbe",code:2) }
            case .pause: player.pause()
            case .toggle:
                if player.isPlaying { player.pause() }
                else if !player.play() { throw NSError(domain:"B50MediaProbe",code:2) }
            case .next,.previous:
                try loadTrack(1-track)
                guard self.player?.play() == true else { throw NSError(domain:"B50MediaProbe",code:2) }
            case .stop: endTest();return
            default: return
            }
            expectsPlayback=self.player?.isPlaying == true;publishPlayback()
        } catch { note(.testFailed);endTest() }
    }
    func endTest() {
        guard testID != nil else { return }
        lease?.close();lease=nil;testID=nil;deadlineAt=nil;expectsPlayback=false
        deadline?.invalidate();deadline=nil;player?.stop();player=nil
        for (command,handler,enabled) in targets { command.removeTarget(handler);command.isEnabled=enabled }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo=oldInfo;oldInfo=nil
        let audio=AVAudioSession.sharedInstance()
        if didActivate {
            do { try audio.setActive(false,options:[.notifyOthersOnDeactivation]) }
            catch { note(.testFailed) }
        }
        didActivate=false
        if let category=oldCategory {
            do { try audio.setCategory(category,mode:oldMode,options:oldOptions) }
            catch { note(.testFailed) }
        }
        oldCategory=nil;note(.testStopped)
    }
    deinit {
        lease?.close();volume?.invalidate()
        for n in notifications { NotificationCenter.default.removeObserver(n) }
        // Normal teardown calls suspend on main. Fallback stops only owned resources.
        let owned=targets,a=player,t=deadline
        DispatchQueue.main.async {
            t?.invalidate();a?.stop()
            for (command,handler,enabled) in owned { command.removeTarget(handler);command.isEnabled=enabled }
        }
    }
}
