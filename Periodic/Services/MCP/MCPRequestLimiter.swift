import Foundation

actor MCPRequestLimiter {
    struct Rejection: Sendable {
        let retryAfterMilliseconds: Int
    }

    private struct ClientState: Sendable {
        var activeRequests = 0
        var requestTimes: [Date] = []
        var proposalTimes: [Date] = []
    }

    private var clients: [UUID: ClientState] = [:]

    func acquire(clientID: UUID, isProposal: Bool, now: Date = .now) -> Rejection? {
        var state = clients[clientID] ?? ClientState()
        state.requestTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        state.proposalTimes.removeAll { now.timeIntervalSince($0) >= 10 * 60 }
        if state.activeRequests >= 4 {
            clients[clientID] = state
            return Rejection(retryAfterMilliseconds: 250)
        }
        if state.requestTimes.count >= 60, let first = state.requestTimes.first {
            clients[clientID] = state
            let wait = max(1, Int((60 - now.timeIntervalSince(first)) * 1_000))
            return Rejection(retryAfterMilliseconds: wait)
        }
        if isProposal, state.proposalTimes.count >= 20, let first = state.proposalTimes.first {
            clients[clientID] = state
            let wait = max(1, Int((10 * 60 - now.timeIntervalSince(first)) * 1_000))
            return Rejection(retryAfterMilliseconds: wait)
        }
        state.activeRequests += 1
        state.requestTimes.append(now)
        if isProposal { state.proposalTimes.append(now) }
        clients[clientID] = state
        return nil
    }

    func release(clientID: UUID) {
        guard var state = clients[clientID] else { return }
        state.activeRequests = max(0, state.activeRequests - 1)
        clients[clientID] = state
    }
}
