import Foundation

actor MCPRequestLimiter {
    struct Rejection: Sendable {
        let retryAfterMilliseconds: Int
    }

    private struct CredentialState: Sendable {
        var activeRequests = 0
        var requestTimes: [Date] = []
        var proposalTimes: [Date] = []
    }

    private var credentials: [UUID: CredentialState] = [:]

    func acquire(credentialID: UUID, isProposal: Bool, now: Date = .now) -> Rejection? {
        var state = credentials[credentialID] ?? CredentialState()
        state.requestTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        state.proposalTimes.removeAll { now.timeIntervalSince($0) >= 10 * 60 }
        if state.activeRequests >= 4 {
            credentials[credentialID] = state
            return Rejection(retryAfterMilliseconds: 250)
        }
        if state.requestTimes.count >= 60, let first = state.requestTimes.first {
            credentials[credentialID] = state
            let wait = max(1, Int((60 - now.timeIntervalSince(first)) * 1_000))
            return Rejection(retryAfterMilliseconds: wait)
        }
        if isProposal, state.proposalTimes.count >= 20, let first = state.proposalTimes.first {
            credentials[credentialID] = state
            let wait = max(1, Int((10 * 60 - now.timeIntervalSince(first)) * 1_000))
            return Rejection(retryAfterMilliseconds: wait)
        }
        state.activeRequests += 1
        state.requestTimes.append(now)
        if isProposal { state.proposalTimes.append(now) }
        credentials[credentialID] = state
        return nil
    }

    func release(credentialID: UUID) {
        guard var state = credentials[credentialID] else { return }
        state.activeRequests = max(0, state.activeRequests - 1)
        credentials[credentialID] = state
    }
}
