import Foundation

/// Decides what became of a post made through x.com's own composer, from what the page shows and
/// what the person did in it. The page never says "sent", so the rule is: a draft that leaves the
/// composer after a press of Post went out, unless the person did something else in the page in
/// between, and a draft that is still there did not. Anything less clear is `unconfirmed`.
public struct XPostTracker: Equatable, Sendable {
    /// What the composer page shows; decoded from `XWebIntent.composerScript`.
    public struct Composer: Codable, Equatable, Sendable {
        public enum Button: String, Codable, Sendable { case ready, disabled, missing }
        public var button: Button
        /// The composer holds exactly this draft.
        public var isDraft: Bool
        /// An editor still holds the start of this draft, or the image of a draft without text.
        public var hasDraft: Bool
        /// The composer holds any text or image at all.
        public var hasContent: Bool

        public init(button: Button, isDraft: Bool, hasDraft: Bool, hasContent: Bool) {
            self.button = button
            self.isDraft = isDraft
            self.hasDraft = hasDraft
            self.hasContent = hasContent
        }

        public static func decode(_ json: String?) -> Composer? {
            json.flatMap { try? JSONDecoder().decode(Composer.self, from: Data($0.utf8)) }
        }
    }

    /// Something the person did in the page.
    public enum Act: String, Sendable {
        /// Pressed the Post button, or its keyboard shortcut.
        case post
        case other
    }

    public enum Step: Equatable, Sendable {
        case loading
        case disabled
        /// The app should press Post now, then call `pressed(_:)`.
        case press
        case pressByHand
        case otherText
        case sending
        case refused
        /// The draft is gone and nothing shows whether it was sent.
        case unclear
        case posted
    }

    private enum Phase { case waiting, pressing, pressed, posted }
    private var phase = Phase.waiting
    /// The last readable look at the page.
    private var composer: Composer?
    private var wasSeen = false
    private var goneStreak = 0
    /// Looks since the last press of Post, or since a click while no Post button could be found.
    private var looksSincePress: Int?
    /// Since the last press the person did something that can explain why the draft left, or that
    /// may itself have been a press.
    private var actedElsewhere = false
    /// The person did something else in the page at least once, so the text may no longer be the draft's.
    private var mayBeEdited = false

    /// Looks in a row without the draft before it counts as gone: a page re-rendering is not a send.
    public static let looksUntilGone = 3
    /// A draft still in the composer this many looks after the press was refused.
    public static let looksUntilRefused = 40

    public init() {}

    private var isInComposer: Bool {
        guard let composer else { return false }
        return composer.hasDraft || (mayBeEdited && composer.hasContent)
    }

    /// Takes one look at the page; nil when it could not be read, which says nothing either way.
    /// `canPress`: the app may press Post itself.
    public mutating func look(_ page: Composer?, canPress: Bool) -> Step {
        guard phase != .posted else { return .posted }
        guard phase != .pressing else { return .sending }
        guard let page else { return phase == .pressed ? .sending : .loading }
        if let count = looksSincePress { looksSincePress = count + 1 }
        composer = page
        if isInComposer {
            wasSeen = true
            goneStreak = 0
        } else if wasSeen {
            goneStreak += 1
            guard goneStreak >= Self.looksUntilGone else { return phase == .pressed ? .sending : .loading }
            if actedElsewhere { return .unclear }
            guard phase == .pressed else { return .loading }
            phase = .posted
            return .posted
        }
        if phase == .pressed { return (looksSincePress ?? 0) > Self.looksUntilRefused ? .refused : .sending }
        switch page.button {
        case .missing: return .loading
        case .disabled: return .disabled
        case .ready:
            guard page.isDraft else { return .otherText }
            guard canPress, looksSincePress == nil else { return .pressByHand }
            phase = .pressing
            return .press
        }
    }

    /// The app's press ended. `didPress` false: the page refused it, so nothing was sent.
    public mutating func pressed(_ didPress: Bool) {
        guard phase == .pressing else { return }
        phase = .waiting
        if didPress { startWatching() }
    }

    public mutating func person(_ act: Act) {
        guard phase != .posted, goneStreak == 0 else { return }
        switch act {
        case .post: startWatching()
        case .other:
            // Before a press nothing can have been sent, unless the draft was there with no Post
            // button to recognise: then this may have been a press.
            let mayBePress = phase == .waiting && isInComposer && composer?.button == .missing
            mayBeEdited = true
            if mayBePress { looksSincePress = 0 }
            if mayBePress || phase != .waiting { actedElsewhere = true }
        }
    }

    private mutating func startWatching() {
        // The app's own press is still being answered: it stays the one that counts.
        if phase != .pressing { phase = .pressed }
        looksSincePress = 0
        actedElsewhere = false
    }

    /// The outcome when the sheet is closed now.
    public var outcome: CrossPostSession.State {
        let unconfirmed = CrossPostSession.State.unconfirmed(PublishError.unconfirmed(.x).description)
        let cancelled = CrossPostSession.State.failed("Cancelled")
        switch phase {
        case .posted: return .posted(nil)
        case .pressing: return unconfirmed
        case .pressed, .waiting:
            if !isInComposer { return phase == .pressed || actedElsewhere ? unconfirmed : cancelled }
            guard let looks = looksSincePress else { return cancelled }
            return looks > Self.looksUntilRefused ? cancelled : unconfirmed
        }
    }
}
