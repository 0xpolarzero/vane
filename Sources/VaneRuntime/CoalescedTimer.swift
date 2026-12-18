import Dispatch
import Foundation

/// Single coalesced `DispatchSourceTimer` running on a dedicated serial `.utility` queue.
/// Guarantees strict `suspend()` / `resume()` balancing so lifecycle transitions never trap,
/// and supports zero-wakeup suspension while sleeping.
public final class CoalescedTimer: @unchecked Sendable {
    private let queue: DispatchQueue
    private let timer: DispatchSourceTimer
    private var handler: (@Sendable () -> Void)?

    private var isSuspended: Bool = true
    private var isCancelled: Bool = false
    private var currentInterval: DispatchTimeInterval = .never
    private var currentLeeway: DispatchTimeInterval = .milliseconds(500)

    public init(
        label: String = "com.vane.monitor.telemetry.timer",
        qos: DispatchQoS = .utility,
        handler: (@Sendable () -> Void)? = nil
    ) {
        self.queue = DispatchQueue(label: label, qos: qos, autoreleaseFrequency: .workItem)
        self.timer = DispatchSource.makeTimerSource(flags: [], queue: queue)
        self.handler = handler
        self.queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
        if let handler {
            self.timer.setEventHandler(handler: handler)
        }
    }

    /// Sets or replaces the timer's tick handler on the timer's serial queue.
    public func setHandler(_ newHandler: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.handler = newHandler
            self.timer.setEventHandler(handler: newHandler)
        }
    }

    deinit {
        cancel()
    }

    /// Underlying serial queue used for telemetry sampling ticks.
    public var dispatchQueue: DispatchQueue { queue }

    /// Reconfigures the timer cadence and resumes it if suspended.
    /// - Parameters:
    ///   - interval: Repeating tick interval (e.g. 3s idle, 1s active).
    ///   - leeway: Timer coalescing leeway for macOS energy efficiency (e.g. 500ms idle, 100ms active).
    ///   - fireImmediately: When `true`, schedules the first tick immediately (`.now()`); otherwise after `interval`.
    public func schedule(
        interval: DispatchTimeInterval,
        leeway: DispatchTimeInterval,
        fireImmediately: Bool = false
    ) {
        queue.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            let changed = self.currentInterval != interval || self.currentLeeway != leeway
            self.currentInterval = interval
            self.currentLeeway = leeway

            if changed || fireImmediately || self.isSuspended {
                let deadline: DispatchTime = fireImmediately ? .now() : .now() + interval
                self.timer.schedule(deadline: deadline, repeating: interval, leeway: leeway)
            }

            if self.isSuspended {
                self.isSuspended = false
                self.timer.resume()
            }
        }
    }

    /// Suspends the timer completely (0 wakeups/sec while display is asleep or session inactive).
    /// Safe to call repeatedly.
    public func suspend() {
        queue.async { [weak self] in
            guard let self, !self.isCancelled, !self.isSuspended else { return }
            self.isSuspended = true
            self.timer.suspend()
        }
    }

    /// Triggers an immediate asynchronous tick on the timer's serial queue without altering schedule.
    public func triggerNow() {
        queue.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.handler?()
        }
    }

    /// Enqueues work synchronously or asynchronously on the timer's serial queue to coordinate state updates.
    public func async(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    /// Permanently cancels the timer, safely balancing suspension state beforehand.
    public func cancel() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            cancelLocked()
        } else {
            queue.sync {
                self.cancelLocked()
            }
        }
    }

    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    private func cancelLocked() {
        guard !isCancelled else { return }
        isCancelled = true
        timer.setEventHandler(handler: nil)
        if isSuspended {
            isSuspended = false
            timer.resume()
        }
        timer.cancel()
    }
}
