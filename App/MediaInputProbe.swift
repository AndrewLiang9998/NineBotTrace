import AVFoundation
@preconcurrency import MediaPlayer
import Foundation
import UIKit

// An explicit, finite audible playback experiment; never a global key monitor.
private final class B50CommandLease: @unchecked Sendable {
    private let lock=NSLock()
    private var active=true
    private var expires: Double = 0
    func close() { lock.lock();active=false;lock.unlock() }
    func setExpires(_ value: Double) { lock.lock();expires=value;lock.unlock() }
    func isOpen() -> Bool { lock.lock();defer{lock.unlock()};return active }
    func accepts(_ timestamp: Double) -> Bool {
        lock.lock();defer{lock.unlock()}
        return active && timestamp.isFinite && timestamp < expires
    }
}
private final class B50DeinitCleanup: @unchecked Sendable {
    let owned: [(MPRemoteCommand, Any, Bool)]
    let player: AVAudioPlayer?
    let deadline: Timer?
    init(owned: [(MPRemoteCommand, Any, Bool)], player: AVAudioPlayer?, deadline: Timer?) {
        self.owned = owned
        self.player = player
        self.deadline = deadline
    }
}
@MainActor
final class B50MediaProbe {
    typealias Sink = (B50MediaKind, Double, Double?, Double?, [String]?, Double?, String?, Double?) -> Void
    private let clock: @Sendable () -> Double
    private let emit: Sink
    // Both the wizard and Return Lab use this probe. A weak, main-actor owner
    // prevents accidental simultaneous audio-session/command-center changes.
    private static weak var sessionOwner: B50MediaProbe?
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
    private var passiveConfigured = false
    private var suspendGeneration: UInt = 0
    var onTestStateChanged: ((Bool) -> Void)?
    var keepPlaybackForKeyCapture = false
    private var oldInfo: [String:Any]?
    private var track = 0
    private var savedSkipIntervals: ([NSNumber],[NSNumber])?
    private var savedPlaybackRates: [NSNumber]?
    private var seeking: B50MediaKind? = nil
    private var lastSeekTick: Double? = nil
    var testActive: Bool { testID != nil }
    var observationActive: Bool { token != nil }
    var testRemainingSeconds: Double {
        guard testActive, let deadlineAt else { return 0 }
        return max(0, deadlineAt - clock())
    }
    init(clock: @escaping @Sendable () -> Double, emit: @escaping Sink) { self.clock=clock;self.emit=emit }
    private func note(_ kind: B50MediaKind, routes: [String]?=nil, level: Double?=nil) { emit(kind,clock(),nil,nil,routes,level,nil,nil) }

    private static func routes(_ audio: AVAudioSession) -> [String] {
        let outputNames = audio.currentRoute.outputs.map { port -> String in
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
        let externalInputNames = audio.currentRoute.inputs.compactMap { port -> String? in
            switch port.portType {
            case .bluetoothHFP: return "bluetoothHFP"
            case .bluetoothLE: return "bluetoothLE"
            case .carAudio: return "carAudio"
            case .usbAudio: return "usb"
            default: return nil
            }
        }
        return Array(Set(outputNames + externalInputNames)).sorted()
    }
    private func ensurePassiveAudioSession(_ audio: AVAudioSession) {
        guard !testActive else { return }
        if passiveOldCategory == nil {
            passiveOldCategory = audio.category
            passiveOldMode = audio.mode
            passiveOldOptions = audio.categoryOptions
        }
        // Ambient mixes cleanly with other audio and ensures outputVolume KVO fires on real iOS devices.
        do {
            try audio.setCategory(.ambient, mode: .default, options: [])
            passiveConfigured = true
            try audio.setActive(true)
            passiveActivated = true
        } catch { note(.testFailed) }
    }
    @discardableResult
    func beginObservation() -> Bool {
        guard token == nil else { return true }
        guard Self.sessionOwner == nil || Self.sessionOwner === self else { return false }
        Self.sessionOwner = self
        let id=UUID(), time=clock;token=id
        let audio=AVAudioSession.sharedInstance()
        ensurePassiveAudioSession(audio)
        guard token == id else { return false }
        note(.observing,routes:Self.routes(audio),level:Double(audio.outputVolume))
        // A sink may synchronously fail persistence and suspend this probe.
        guard token == id else { return false }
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
                guard self.token == id else { return }
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self.endTest()
                } else if reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue,
                          self.testActive, self.expectsPlayback, self.player?.isPlaying != true {
                    if self.player?.play() == true { self.publishPlayback() }
                }
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.interruptionNotification,object:audio,queue:.main) { [weak self] n in
            let rawType=(n.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            let began = rawType == AVAudioSession.InterruptionType.began.rawValue
            let ended = rawType == AVAudioSession.InterruptionType.ended.rawValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                if began {
                    self.emit(.interruption,timestamp,nil,nil,nil,nil,nil,nil)
                    guard self.token == id else { return };self.endTest()
                } else if ended {
                    self.emit(.interruptionEnded,timestamp,nil,nil,nil,nil,nil,nil)
                }
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.silenceSecondaryAudioHintNotification,object:audio,queue:.main) { [weak self] n in
            let hint=(n.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? NSNumber)?.uintValue
            let timestamp=time()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                switch hint {
                case AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue:
                    self.emit(.secondaryAudioSilenced,timestamp,nil,nil,nil,nil,nil,nil)
                case AVAudioSession.SilenceSecondaryAudioHintType.end.rawValue:
                    self.emit(.secondaryAudioResumed,timestamp,nil,nil,nil,nil,nil,nil)
                default: break // An unknown hint is not evidence of interruption.
                }
            }
        })
        notifications.append(nc.addObserver(forName:UIApplication.willResignActiveNotification,object:nil,queue:.main) { [weak self] _ in
            // Stop before background suspension can freeze the polling timer.
            // NotificationCenter delivers this observer on the main queue.
            MainActor.assumeIsolated {
                guard let self,self.token == id else { return }
                self.endTest(restorePassive: false)
            }
        })
        notifications.append(nc.addObserver(forName:AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else { return }
                if self.testActive { self.note(.testFailed) }
                guard self.token == id else { return }
                let expected = self.suspendGeneration &+ 1
                self.suspend()
                // suspend emits stopped/suspended too. A nested owner stop from
                // either sink must not be mistaken for this reset's cleanup.
                guard self.suspendGeneration == expected, UIApplication.shared.applicationState == .active else { return }
                self.beginObservation()
            }
        })
        return true
    }
    func suspend() {
        suspendGeneration &+= 1
        endTest(restorePassive: false)
        guard token != nil else { return }
        token=nil;volume?.invalidate();volume=nil
        for n in notifications { NotificationCenter.default.removeObserver(n) }
        notifications.removeAll()
        if passiveActivated || passiveConfigured {
            let audio = AVAudioSession.sharedInstance()
            if passiveActivated { try? audio.setActive(false, options: [.notifyOthersOnDeactivation]) }
            if passiveConfigured, let cat = passiveOldCategory {
                try? audio.setCategory(cat, mode: passiveOldMode, options: passiveOldOptions)
            }
        }
        passiveActivated = false; passiveConfigured = false; passiveOldCategory = nil
        if Self.sessionOwner === self { Self.sessionOwner = nil }
        note(.suspended)
    }

    // Original finite test tones are generated at packaging time, not on the
    // main actor. The app reads only its own local bundled resource.
    private func loadTrack(_ index:Int) throws {
        guard (0...1).contains(index), let url=Bundle.main.url(forResource:"DiagnosticTone\(index)",withExtension:"wav") else {
            throw NSError(domain:"B52MediaProbe",code:1)
        }
        let p=try AVAudioPlayer(contentsOf:url)
        guard p.duration.isFinite, p.duration >= B67MediaRenewalPlan.windowSeconds else {
            throw NSError(domain:"B67MediaProbe",code:3)
        }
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
        guard let observationID = token,!testActive,!ending,UIApplication.shared.applicationState == .active else { return }
        let audio=AVAudioSession.sharedInstance()
        guard !audio.isOtherAudioPlaying else { note(.testBlocked);return }
        let id=UUID(), time=clock, ticket=B50CommandLease();testID=id;lease=ticket
        let expires=time()+B67MediaRenewalPlan.windowSeconds;deadlineAt=expires;ticket.setExpires(expires)
        oldCategory=audio.category;oldMode=audio.mode;oldOptions=audio.categoryOptions
        oldInfo=MPNowPlayingInfoCenter.default().nowPlayingInfo
        do {
            // Exclusive playback (no .mixWithOthers) is required on iOS for MPRemoteCommandCenter / AVRCP delivery.
            try audio.setCategory(.playback,mode:.default,options:[])
            try audio.setActive(true);didActivate=true
            try loadTrack(0)
            let cc=MPRemoteCommandCenter.shared()
            savedSkipIntervals=(cc.skipForwardCommand.preferredIntervals,cc.skipBackwardCommand.preferredIntervals)
            savedPlaybackRates=cc.changePlaybackRateCommand.supportedPlaybackRates
            cc.skipForwardCommand.preferredIntervals=[5];cc.skipBackwardCommand.preferredIntervals=[5]
            cc.changePlaybackRateCommand.supportedPlaybackRates=[0.5,1.0,1.5,2.0]
            let pairs:[(MPRemoteCommand,B50MediaKind)]=[
                (cc.playCommand,.play),(cc.pauseCommand,.pause),(cc.togglePlayPauseCommand,.toggle),
                (cc.nextTrackCommand,.next),(cc.previousTrackCommand,.previous),(cc.stopCommand,.stop),
                (cc.skipForwardCommand,.skipForward),(cc.skipBackwardCommand,.skipBackward),
                (cc.seekForwardCommand,.seekForward),(cc.seekBackwardCommand,.seekBackward),
                (cc.likeCommand,.like),(cc.dislikeCommand,.dislike),(cc.bookmarkCommand,.bookmark),
                (cc.changeRepeatModeCommand,.changeRepeatMode),(cc.changeShuffleModeCommand,.changeShuffleMode),
                (cc.changePlaybackRateCommand,.changePlaybackRate),(cc.changePlaybackPositionCommand,.changePlaybackPosition)
            ]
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
                    guard ticket.accepts(timestamp) else { return .commandFailed }
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.testID == id,ticket.isOpen() else { return }
                        self.receive(kind,at:timestamp,seekPhase:seekPhase,skipSeconds:skipSeconds)
                    }
                    return .success // accepted for this test, not proof of a physical key
                }
                targets.append((command,handler,enabled))
            }
            guard player?.play() == true else { throw NSError(domain:"B50MediaProbe",code:1) }
            expectsPlayback=true;onTestStateChanged?(true)
            guard token == observationID, testID == id else { return }
            note(.testStarted)
            guard token == observationID, testID == id else { return }
            publishPlayback()
            let timer=Timer(timeInterval:0.25,repeats:true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.testID == id else { return }
                    let currentDeadline = self.deadlineAt ?? expires
                    if self.clock() >= currentDeadline || UIApplication.shared.applicationState != .active || AVAudioSession.sharedInstance().isOtherAudioPlaying || (self.expectsPlayback && self.player?.isPlaying != true) { self.endTest() }
                    else { self.advanceSeek() }
                }
            }
            deadline=timer;RunLoop.main.add(timer,forMode:.common)
        } catch { note(.testFailed);endTest() }
    }
    func renewTest() {
        guard testActive, let ticket = lease, let currentDeadline = deadlineAt,
              let p = player, UIApplication.shared.applicationState == .active else { return }
        let now=clock()
        guard ticket.accepts(now), now < currentDeadline,
              !AVAudioSession.sharedInstance().isOtherAudioPlaying else { endTest();return }
        guard let plan=B67MediaRenewalPlan.make(now:now,currentDeadline:currentDeadline,
                                               trackDuration:p.duration,currentTime:p.currentTime) else {
            note(.testFailed);endTest();return
        }
        // A renewal at t=30 must not leave only 30 seconds of the 60-second WAV.
        // Never use infinite looping, and never resume a deliberately paused test.
        seeking=nil;lastSeekTick=nil
        if plan.restartFromBeginning { p.currentTime=0 }
        if expectsPlayback && !p.isPlaying && !p.play() { note(.testFailed);endTest();return }
        deadlineAt=plan.deadline;ticket.setExpires(plan.deadline)
        publishPlayback()
        onTestStateChanged?(true)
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
        guard let observationID = token,let id = testID,UIApplication.shared.applicationState == .active,let player,let deadlineAt else { return }
        guard timestamp < deadlineAt, clock() < deadlineAt else { endTest();return }
        emit(kind,timestamp,nil,nil,nil,nil,seekPhase,skipSeconds)
        guard token == observationID, testID == id else { return }
        if !kind.seek { seeking=nil;lastSeekTick=nil }
        do {
            switch kind {
            case .play: if !player.play() { throw NSError(domain:"B50MediaProbe",code:2) }
            case .pause: if !keepPlaybackForKeyCapture { player.pause() }
            case .toggle:
                if keepPlaybackForKeyCapture { if !player.isPlaying { _ = player.play() } }
                else if player.isPlaying { player.pause() }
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
        if let rates=savedPlaybackRates {
            MPRemoteCommandCenter.shared().changePlaybackRateCommand.supportedPlaybackRates=rates
        };savedPlaybackRates=nil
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
        let cleanup = B50DeinitCleanup(owned: targets, player: player, deadline: deadline)
        DispatchQueue.main.async {
            cleanup.deadline?.invalidate(); cleanup.player?.stop()
            for (command, handler, enabled) in cleanup.owned {
                command.removeTarget(handler)
                // Delayed deinit cleanup must not change a newer probe's state.
                if B50MediaProbe.sessionOwner == nil { command.isEnabled = enabled }
            }
        }
    }
}
