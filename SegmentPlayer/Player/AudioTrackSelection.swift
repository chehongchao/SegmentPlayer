import Foundation

/// One requested track at a time. A queued setter is not a successful selection.
/// All times are monotonic; discovery and confirmation have separate deadlines.
struct AudioTrackSelection {
    struct Request: Equatable {
        let token = UUID()
        let id: Int32
        let userInitiated: Bool
    }
    struct Result: Equatable {
        let request: Request
        let confirmed: Bool
    }
    private enum Phase {
        case discovering(deadline: TimeInterval?)
        case executing
        case confirming(deadline: TimeInterval)
    }
    private(set) var pending: Request?
    private(set) var result: Result?
    private var phase: Phase = .discovering(deadline: nil)

    mutating func begin(_ id: Int32, userInitiated: Bool) {
        pending = Request(id: id, userInitiated: userInitiated)
        result = nil
        phase = .discovering(deadline: nil)
    }

    /// Returns a command once, after its ID is present in the actual VLC track list.
    mutating func command(available: [Int32], at now: TimeInterval) -> Request? {
        guard let pending, case .discovering(let deadline) = phase else { return nil }
        if available.contains(pending.id) {
            phase = .executing
            return pending
        }
        if let deadline, now >= deadline { finish(confirmed: false) }
        else if deadline == nil { phase = .discovering(deadline: now + 5) }
        return nil
    }

    /// A newer selection supersedes all callbacks from the previous command.
    mutating func didExecute(_ request: Request, current: Int32?, at now: TimeInterval) {
        guard pending == request, case .executing = phase else { return }
        phase = .confirming(deadline: now + 5)
        observe(current: current, at: now)
    }

    mutating func observe(current: Int32?, at now: TimeInterval) {
        guard let pending, case .confirming(let deadline) = phase else { return }
        if current == pending.id { finish(confirmed: true) }
        else if now >= deadline { finish(confirmed: false) }
    }

    private mutating func finish(confirmed: Bool) {
        guard let pending else { return }
        result = Result(request: pending, confirmed: confirmed)
        self.pending = nil
    }
}
