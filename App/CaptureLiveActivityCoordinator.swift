import ActivityKit
import Foundation
import UIKit

@MainActor
final class CaptureLiveActivityCoordinator {
    private var attemptedSession: UUID?
    private var current: Activity<CaptureActivityAttributes>?
    private var stateTask: Task<Void, Never>?
    private var authorizationTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private(set) var status: WizardLiveDisplayStatus = .idle
    var onAvailabilityChanged: (() -> Void)?

    func permitsPublicObservationEnhancement(sessionID: UUID, now: Date = Date()) -> Bool {
        guard #available(iOS 26.0, *), let current,
              current.attributes.sessionID == sessionID, current.activityState == .active,
              current.attributes.deadline > now, !endingIDs.contains(current.id),
              WizardLiveWindow.isCurrent(began: current.attributes.beganAt, deadline: current.attributes.deadline, now: now),
              ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        return true
    }
    private var endingIDs = Set<String>()
    private func updateStatus(_ next: WizardLiveDisplayStatus) {
        guard status != next else { return }
        status = next
        onAvailabilityChanged?()
    }
    private var activeStatus: WizardLiveDisplayStatus {
        if #available(iOS 26.0, *) { return WizardLiveDisplayStatus.activeStatus(supportsEnhancement: true) }
        return WizardLiveDisplayStatus.activeStatus(supportsEnhancement: false)
    }

    // ActivityKit provides user-visible status and eligibility only. It is not an input or radio observer.
    // Restoring a draft can adopt its valid activity, but must not recreate a
    // dismissed activity without a fresh user-initiated diagnostic session.
    func begin(sessionID: UUID, elapsed: Double, allowNew: Bool) {
        guard UIApplication.shared.applicationState == .active else {
            if current == nil { updateStatus(.waitingForForeground) }
            return
        }
        let now = Date()
        guard let window = WizardLiveWindow.make(now: now, elapsed: elapsed) else { endAll(reason: .invalidWindow); return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { endAll(reason: .disabled); return }
        let existing = Activity<CaptureActivityAttributes>.activities
        if let matching = existing.first(where: {
            $0.attributes.sessionID == sessionID && $0.activityState == .active &&
            window.matchesExisting(began: $0.attributes.beganAt, deadline: $0.attributes.deadline, now: now) &&
            !endingIDs.contains($0.id)
        }) {
            attemptedSession = sessionID
            adopt(matching)
            for other in existing where other.id != matching.id { end(other) }
            return
        }
        // Do not turn a previous request failure into an apparent success or
        // repeatedly request a user-dismissed activity when returning foreground.
        // Reconcile the current object before dropping ownership. A delayed
        // state stream must not overwrite a terminal/expired status on resume.
        if let owned = current, owned.attributes.sessionID == sessionID {
            _ = reconcileOwnedActivity(owned)
        }
        let fallback: WizardLiveDisplayStatus = attemptedSession == sessionID && current == nil ? status : .unavailable
        endAll(reason: fallback)
        guard allowNew, attemptedSession != sessionID else { return }
        attemptedSession = sessionID
        let deadline = window.deadline
        let attributes = CaptureActivityAttributes(sessionID: sessionID, beganAt: window.beganAt, deadline: deadline)
        do {
            let activity = try Activity.request(attributes: attributes,
                content: ActivityContent(state: .init(sessionOpen: true), staleDate: deadline), pushType: nil)
            adopt(activity)
        } catch {
            // Disabled, unsupported or unavailable: diagnostic session is unaffected.
            current = nil
            updateStatus(.unavailable)
        }
    }

    private func adopt(_ activity: Activity<CaptureActivityAttributes>) {
        if current?.id == activity.id, stateTask != nil {
            _ = reconcileOwnedActivity(activity)
            return
        }
        stateTask?.cancel(); authorizationTask?.cancel(); deadlineTask?.cancel()
        current = activity
        guard reconcileOwnedActivity(activity) else { return }
        onAvailabilityChanged?()
        // Stale-date transitions may arrive late. A bounded local task clears
        // the display when this process is scheduled; it is not a background keepalive.
        if let remaining = WizardLiveDisplayStatus.deadlineRemaining(now: Date(), deadline: activity.attributes.deadline) {
            deadlineTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
                guard !Task.isCancelled, let self, self.current?.id == activity.id else { return }
                self.endAll(reason: .expired)
            }
        } else { endAll(reason: .expired); return }
        authorizationTask = Task { [weak self] in
            let authorization = ActivityAuthorizationInfo()
            guard !Task.isCancelled, self?.current?.id == activity.id else { return }
            if !authorization.areActivitiesEnabled { self?.endAll(reason: .disabled); return }
            for await _ in authorization.activityEnablementUpdates {
                guard !Task.isCancelled, let self, self.current?.id == activity.id else { return }
                guard self.reconcileOwnedActivity(activity) else { return }
            }
            guard !Task.isCancelled, let self, self.current?.id == activity.id else { return }
            self.endAll(reason: .unavailable)
        }
        stateTask = Task { [weak self] in
            guard !Task.isCancelled, self?.current?.id == activity.id,
                  self?.reconcileOwnedActivity(activity) == true else { return }
            for await _ in activity.activityStateUpdates {
                guard !Task.isCancelled, let self, self.current?.id == activity.id else { return }
                guard self.reconcileOwnedActivity(activity) else { return }
            }
            // An unexpectedly closed stream is not proof of an active display.
            guard !Task.isCancelled, let self, self.current?.id == activity.id else { return }
            self.endAll(reason: .unavailable)
        }
    }

    @discardableResult
    private func reconcileOwnedActivity(_ activity: Activity<CaptureActivityAttributes>, now: Date = Date()) -> Bool {
        guard current?.id == activity.id, !endingIDs.contains(activity.id) else { return false }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { endAll(reason: .disabled); return false }
        // Read the current snapshot, not a possibly queued old stream value.
        let state = activity.activityState
        if state == .ended || state == .dismissed || state == .stale {
            lostActivity(activity); return false
        }
        guard WizardLiveWindow.isCurrent(began: activity.attributes.beganAt, deadline: activity.attributes.deadline, now: now) else {
            endAll(reason: activity.attributes.deadline <= now ? .expired : .invalidWindow); return false
        }
        updateStatus(state == .active ? self.activeStatus : .waitingForActivity)
        return true
    }

    private func lostActivity(_ activity: Activity<CaptureActivityAttributes>) {
        guard current?.id == activity.id else { return }
        current = nil
        stateTask?.cancel(); stateTask = nil
        authorizationTask?.cancel(); authorizationTask = nil
        deadlineTask?.cancel(); deadlineTask = nil
        updateStatus(activity.activityState == .stale ? .expired : .ended)
        onAvailabilityChanged?()
        // A stale display should not linger; don't end or restart diagnostics.
        if activity.activityState == .stale { end(activity) }
    }

    func endAll(reason: WizardLiveDisplayStatus = .ended) {
        stateTask?.cancel(); stateTask = nil
        authorizationTask?.cancel(); authorizationTask = nil
        deadlineTask?.cancel(); deadlineTask = nil
        let owned = current
        current = nil
        updateStatus(reason)
        if let owned { onAvailabilityChanged?(); end(owned) }
        for activity in Activity<CaptureActivityAttributes>.activities { end(activity) }
    }

    private func end(_ activity: Activity<CaptureActivityAttributes>) {
        guard activity.activityState != .dismissed, activity.activityState != .ended,
              endingIDs.insert(activity.id).inserted else { return }
        Task { [weak self] in
            await activity.end(ActivityContent(state: .init(sessionOpen: false), staleDate: nil), dismissalPolicy: .immediate)
            self?.endingIDs.remove(activity.id)
        }
    }

    deinit { stateTask?.cancel(); authorizationTask?.cancel(); deadlineTask?.cancel() }
}
