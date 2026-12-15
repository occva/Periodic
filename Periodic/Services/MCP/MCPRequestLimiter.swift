import Foundation

actor MCPRequestLimiter {
    struct Rejection: Sendable {
        let retryAfterMilliseconds: Int
    }

    private struct CredentialState: Sendable {
        var activeRequests = 0
        var requestTimes: [Date] = []

        mutating func acquire(now: Date) -> Rejection? {
            guard activeRequests < 4 else { return Rejection(retryAfterMilliseconds: 250) }
            let window: TimeInterval = 60
            if let first = requestTimes.first, now.timeIntervalSince(first) >= window {
                requestTimes.removeAll { now.timeIntervalSince($0) >= window }
            }
            if requestTimes.count >= 120, let first = requestTimes.first {
                let remaining = window - now.timeIntervalSince(first)
                return Rejection(retryAfterMilliseconds: max(1, Int((remaining * 1_000).rounded(.up))))
            }
            activeRequests += 1
            requestTimes.append(now)
            return nil
        }
    }

    private var credentials: [UUID: CredentialState] = [:]

    func acquire(credentialID: UUID, now: Date = .now) -> Rejection? {
        credentials[credentialID, default: CredentialState()].acquire(now: now)
    }

    func release(credentialID: UUID) {
        guard let active = credentials[credentialID]?.activeRequests, active > 0 else { return }
        credentials[credentialID]?.activeRequests -= 1
    }
}
