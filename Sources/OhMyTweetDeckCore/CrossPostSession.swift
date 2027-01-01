import Foundation

/// Which services the composer sends to, and what became of each send. Holds the rule that
/// matters most here: a service that got the post, or may have got it, is not sent it again
/// unless the person asks for that service by name.
public struct CrossPostSession: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        case posted(String?)
        /// The service may have published the post; only the person can tell.
        case unconfirmed(String)
        case failed(String)
    }

    /// Services the next press of Post sends to.
    public private(set) var targets: Set<Service>
    /// Services taken out of `targets` because this draft is, or may be, already there.
    public private(set) var delivered: Set<Service> = []
    public private(set) var outcomes: [Service: State] = [:]
    /// Services being sent to that may have the post already.
    private var publishing: Set<Service> = []

    public init(targets: Set<Service> = Set(Service.postTargets)) {
        self.targets = targets
    }

    /// Brings back what `ifCutOff` gave.
    init(targets: Set<Service>, outcomes: [Service: State]) {
        self.outcomes = outcomes.filter { $0.value != .sending }
        for (service, state) in self.outcomes {
            if case .failed = state { continue }
            delivered.insert(service)
        }
        self.targets = targets.subtracting(delivered)
    }

    public var isPosting: Bool { outcomes.values.contains(.sending) }

    /// The person clicked a service. Picking a delivered one means "send it there again".
    public mutating func toggle(_ service: Service) {
        guard !isPosting else { return }
        if targets.remove(service) == nil {
            targets.insert(service)
            if delivered.remove(service) != nil { outcomes[service] = nil }
        }
    }

    /// Starts a round and returns the services to send to; empty while one is still running.
    public mutating func begin() -> Set<Service> {
        guard !isPosting else { return [] }
        outcomes = outcomes.filter { delivered.contains($0.key) }
        for service in targets { outcomes[service] = .sending }
        publishing = []
        return targets
    }

    /// From here on the service may have the post. A send cut off earlier, for example while the
    /// picture uploads or the service prepares it, has put nothing out.
    public mutating func willPublish(to service: Service) {
        if outcomes[service] == .sending { publishing.insert(service) }
    }

    /// What is true of this draft if the app goes away now: a service being published to may have
    /// the post, one not yet published to is simply still to be sent to.
    func ifCutOff() -> CrossPostSession {
        var kept = self
        for (service, state) in outcomes where state == .sending {
            if publishing.contains(service) {
                _ = kept.finish(service, .unconfirmed(PublishError.unconfirmed(service).description))
            } else {
                kept.outcomes[service] = nil
            }
        }
        // What is left of the post before this draft does not describe this draft.
        kept.outcomes = kept.outcomes.filter { service, state in
            if case .failed = state { return true } else { return kept.delivered.contains(service) }
        }
        return kept
    }

    /// Records one service's result. Later reports for the same send are ignored. Returns true when
    /// this ended the round with the draft confirmed everywhere it was meant to go, so it can be
    /// cleared; the services are then selected again for the next post.
    public mutating func finish(_ service: Service, _ state: State) -> Bool {
        guard outcomes[service] == .sending, state != .sending else { return false }
        outcomes[service] = state
        publishing.remove(service)
        switch state {
        case .posted, .unconfirmed:
            targets.remove(service)
            delivered.insert(service)
        case .failed, .sending: break
        }
        let confirmed = delivered.allSatisfy { if case .posted = outcomes[$0] { return true } else { return false } }
        guard !isPosting, targets.isEmpty, confirmed else { return false }
        restoreTargets()
        return true
    }

    /// The person emptied the draft: what comes next is a new post, for every service again.
    /// Editing the text is not enough, because fixing a typo before a retry is the usual case.
    public mutating func draftEmptied() {
        guard !isPosting, !delivered.isEmpty else { return }
        restoreTargets()
        outcomes = [:]
    }

    private mutating func restoreTargets() {
        targets.formUnion(delivered)
        delivered = []
    }
}

extension CrossPostSession.State {
    public init(_ outcome: PostOutcome) {
        switch outcome {
        case .posted(let receipt): self = .posted(receipt.postID)
        case .unconfirmed(let message): self = .unconfirmed(message)
        case .failed(let message): self = .failed(message)
        }
    }
}
