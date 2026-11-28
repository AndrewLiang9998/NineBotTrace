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
    typealias Sink = (B50MediaKind, Double, Double?, Double?, [String]?, Double?, String?, Double?) -> Void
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
    private var ending = false
    private var passiveOldCategory: AVAudioSession.Category?
    private var passiveOldMode: AVAudioSession.Mode = .default
    private var passiveOldOptions: AVAudioSession.CategoryOptions = []
    private var passiveActivated = false
    var onTestStateChanged: ((Bool) -> Void)?
    private var oldInfo: [String:Any]?
    private var track = 0
    private var savedSkipIntervals: ([NSNumber],[NSNumber])?
    private var seeking: B50MediaKind? = nil
    private var lastSeekTick: Double? = nil
    var testActive: Bool { testID != nil }
    var testRemainingSeconds: Double {
        guard testActive, let deadlineAt else { return 0 }
        return max(0, deadlineAt - clock())
    }
    init(clock: @escaping @Sendable () -> Double, emit: @escaping Sink) { self.clock=clock;self.emit=emit }
    private func note(_ kind: B50MediaKind, routes: [String]?=nil, level: Double?=nil) { emit(kind,clock(),nil,nil,routes,level,nil,nil) }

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
    private func ensurePassiveAudioSession(_ audio: AVAudioSession) {
        guard !testActive else { return }
        if !passiveActivated {
            passiveOldCategory = audio.category
            passiveOldMode = audio.mode
            passiveOldOptions = audio.categoryOptions
        }
        // Ambient mixes cleanly with other audio and ensures outputVolume KVO fires on real iOS devices.
        try? audio.setCategory(.ambient, mode: .default, options: [])
        if (try? audio.setActive(true)) != nil { passiveActivated = true }
    }
    func beginObservation() {
        guard token == nil else { return }
        let id=UUID(), time=clock;token=id
        let audio=AVAudioSession.sharedInstance()
        ensurePassiveAudioSession(audio)
        note(.observing,routes:Self.routes(audio),level:Double(audio.outputVolume))
        volume=audio.observe(\.outputVolume,options:[.old,.new]) { [weak self] _, change in
            guard let old=change.oldValue,let new=change.newValue,old != new else { return }
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                self.emit(.volume,timestamp,Double(old),Double(new),nil,nil,nil,nil)
            }
        }
        let nc=NotificationCenter.default
        notifications.append(nc.addObserver(forName:AVAudioSession.routeChangeNotification,object:audio,queue:.main) { [weak self] n in
            let reason=(n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                let session=AVAudioSession.sharedInstance()
                self.emit(.route,timestamp,nil,nil,Self.routes(session),Double(session.outputVolume),nil,nil)
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self.endTest()
                } else if reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue,
                          self.testActive, self.expectsPlayback, self.player?.isPlaying != true {
                    if self.player?.play() == true { self.publishPlayback() }
                }
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.interruptionNotification,object:audio,queue:.main) { [weak self] n in
            let began=(n.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue == AVAudioSession.InterruptionType.began.rawValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id,began else { return }
                self.emit(.interruption,timestamp,nil,nil,nil,nil,nil,nil);self.endTest()
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                if self.testActive { self.note(.testFailed) }
                self.suspend();self.beginObservation()
            }
        })
    }
    func suspend() {
        endTest(restorePassive: false)
        guard token != nil else { return }
        token=nil;volume?.invalidate();volume=nil
        for n in notifications { NotificationCenter.default.removeObserver(n) }
        notifications.removeAll()
        if passiveActivated {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
            if let cat = passiveOldCategory {
                try? audio.setCategory(cat, mode: passiveOldMode, options: passiveOldOptions)
            }
            passiveActivated = false; passiveOldCategory = nil
        }
        note(.suspended)
    }

    // Original finite test tones are generated at packaging time, not on the
    // main actor. The app reads only its own local bundled resource.
    private func loadTrack(_ index:Int) throws {
        guard (0...1).contains(index), let url=Bundle.main.url(forResource:"DiagnosticTone\(index)",withExtension:"wav") else {
            throw NSError(domain:"B52MediaProbe",code:1)
        }
        let p=try AVAudioPlayer(contentsOf:url)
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
            // Exclusive playback (no .mixWithOthers) is required on iOS for MPRemoteCommandCenter / AVRCP delivery.
            try audio.setCategory(.playback,mode:.default,options:[])
            try audio.setActive(true);didActivate=true
            try loadTrack(0)
            let cc=MPRemoteCommandCenter.shared()
            savedSkipIntervals=(cc.skipForwardCommand.preferredIntervals,cc.skipBackwardCommand.preferredIntervals)
            cc.skipForwardCommand.preferredIntervals=[5];cc.skipBackwardCommand.preferredIntervals=[5]
            let pairs:[(MPRemoteCommand,B50MediaKind)]=[(cc.playCommand,.play),(cc.pauseCommand,.pause),(cc.togglePlayPauseCommand,.toggle),(cc.nextTrackCommand,.next),(cc.previousTrackCommand,.previous),(cc.stopCommand,.stop),
                (cc.skipForwardCommand,.skipForward),(cc.skipBackwardCommand,.skipBackward),(cc.seekForwardCommand,.seekForward),(cc.seekBackwardCommand,.seekBackward)]
            for (command,kind) in pairs {
                let enabled=command.isEnabled;command.isEnabled=true
                let handler=command.addTarget { [weak self] event in
                    let timestamp=time()
                    let seekPhase: String?
                    if kind.seek {
                        if let seek=event as? MPSeekCommandEvent {
                            switch seek.type {
                            case .beginSeeking: seekPhase="begin"
                            case .endSeeking: seekPhase="end"
                            @unknown default: seekPhase="unknown"
                            }
                        } else { seekPhase="unknown" }
                    } else { seekPhase=nil }
                    let requested=(event as? MPSkipIntervalCommandEvent)?.interval
                    let skipSeconds=kind.skip ? requested.flatMap { $0.isFinite && (0...3600).contains($0) ? $0 : nil } : nil
                    guard ticket.isOpen(), timestamp < expires else { return .commandFailed }
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.testID == id,ticket.isOpen() else { return }
                        self.receive(kind,at:timestamp,seekPhase:seekPhase,skipSeconds:skipSeconds)
                    }
                    return .success // accepted for this test, not proof of a physical key
                }
                targets.append((command,handler,enabled))
            }
            guard player?.play() == true else { throw NSError(domain:"B50MediaProbe",code:1) }
            expectsPlayback=true;onTestStateChanged?(true);note(.testStarted);publishPlayback()
            let timer=Timer(timeInterval:0.25,repeats:true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.testID == id else { return }
                    if self.clock() >= expires || UIApplication.shared.applicationState != .active || AVAudioSession.sharedInstance().isOtherAudioPlaying || (self.expectsPlayback && self.player?.isPlaying != true) { self.endTest() }
                    else { self.advanceSeek() }
                }
            }
            deadline=timer;RunLoop.main.add(timer,forMode:.common)
        } catch { note(.testFailed);endTest() }
    }
    private func shift(_ seconds:Double) {
        guard let player else { return }
        player.currentTime=min(max(0,player.currentTime+seconds),max(0,player.duration-0.1))
    }
    private func advanceSeek() {
        guard let seeking,let last=lastSeekTick else { return }
        let now=clock(),dt=max(0,min(0.5,now-last));lastSeekTick=now
        shift((seeking == .seekForward ? 1 : -1)*dt*4)
        publishPlayback()
    }
    private func receive(_ kind:B50MediaKind,at timestamp:Double,seekPhase:String?,skipSeconds:Double?) {
        guard testActive,UIApplication.shared.applicationState == .active,let player,let deadlineAt else { return }
        guard timestamp < deadlineAt, clock() < deadlineAt else { endTest();return }
        emit(kind,timestamp,nil,nil,nil,nil,seekPhase,skipSeconds)
        if !kind.seek { seeking=nil;lastSeekTick=nil }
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
            case .skipForward,.skipBackward:
                shift((kind == .skipForward ? 1 : -1)*(skipSeconds ?? 5))
            case .seekForward,.seekBackward:
                if seekPhase == "begin" { seeking=kind;lastSeekTick=clock() }
                else if seeking == kind { seeking=nil;lastSeekTick=nil }
            case .stop: player.pause()
            default: return
            }
            expectsPlayback=self.player?.isPlaying == true;publishPlayback()
        } catch { note(.testFailed);endTest() }
    }
    func endTest(restorePassive: Bool = true) {
        guard testID != nil, !ending else { return }
        ending = true
        defer { ending = false }
        lease?.close();lease=nil;testID=nil;deadlineAt=nil;expectsPlayback=false;seeking=nil;lastSeekTick=nil
        deadline?.invalidate();deadline=nil;player?.stop();player=nil
        for (command,handler,enabled) in targets { command.removeTarget(handler);command.isEnabled=enabled }
        targets.removeAll()
        if let intervals=savedSkipIntervals {
            let cc=MPRemoteCommandCenter.shared();cc.skipForwardCommand.preferredIntervals=intervals.0;cc.skipBackwardCommand.preferredIntervals=intervals.1
        };savedSkipIntervals=nil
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
        oldCategory=nil
        if restorePassive, token != nil { ensurePassiveAudioSession(audio) }
        onTestStateChanged?(false);note(.testStopped)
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
