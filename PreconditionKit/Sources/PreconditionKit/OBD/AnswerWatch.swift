import Foundation

/// Whether the car is really answering, and when to set the adapter up again because it isn't.
public struct AnswerWatch: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Just started asking.
        case waiting
        case answering
        /// The adapter is there, but no module has answered for a while.
        case silent
    }

    /// No answer from any module for this long isn't live.
    public static let silentAfter = 5.0
    /// Between attempts to recover: quickly at first, then rarely, as the car may simply be off.
    static let retryAfter: [Double] = [0, 10, 20, 40, 60]

    private var startedAt: Date
    private var answeredAt: Date?
    /// Attempts to recover since the last answer.
    public private(set) var attempts = 0
    private var attemptAt: Date?

    public init(startedAt: Date) {
        self.startedAt = startedAt
    }

    public mutating func answered(at: Date) {
        if let answeredAt, at <= answeredAt { return }
        answeredAt = at
        attempts = 0
        attemptAt = nil
    }

    public func state(at now: Date) -> State {
        if now.timeIntervalSince(answeredAt ?? startedAt) > Self.silentAfter { return .silent }
        return answeredAt == nil ? .waiting : .answering
    }

    public func shouldRecover(at now: Date) -> Bool {
        guard state(at: now) == .silent else { return false }
        guard let attemptAt else { return true }
        return now.timeIntervalSince(attemptAt) >= Self.retryAfter[min(attempts, Self.retryAfter.count - 1)]
    }

    public mutating func recovering(at now: Date) {
        attempts += 1
        attemptAt = now
    }
}
