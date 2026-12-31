import Foundation

/// Brings one column back after its web page died or stopped answering, and keeps a load that
/// never ends from blocking the refresh. Everything is counted in ticks of the deck's timer
/// (`AutoRefresh.tick`). Tries are spaced further apart until the page stays well, so a page that
/// dies at every load is not hammered.
public struct ColumnRecovery: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case none
        /// Load the page the column was showing again.
        case reload
        /// The page is stuck: only a new web view, showing the same page, helps.
        case rebuild
        /// The page is shown but its load does not end: it counts as over, and the page stays as it is.
        case loadIsOverdue
    }

    /// A page this many ticks without an answer is stuck.
    public static let ticksUntilStuck = 4
    /// A load this many ticks old no longer blocks the refresh.
    public static let ticksUntilOverdue = 4
    /// A page this many ticks without trouble is well again.
    public static let ticksUntilWell = 4
    public static let longestWait = 10

    /// The page is gone, and no other has been shown since.
    public private(set) var hasLostPage = false
    private var tries = 0
    private var ticksUntilTry = 0
    private var ticksWithoutAnswer: Int?
    private var ticksLoading = 0
    private var isShown = false
    private var ticksWell = 0

    public init() {}

    /// The page has not answered for at least one whole tick.
    public var isSilent: Bool { (ticksWithoutAnswer ?? 0) > 0 }
    public var isLoadOverdue: Bool { ticksLoading >= Self.ticksUntilOverdue }

    public mutating func processDied() -> Step {
        hasLostPage = true
        ticksWithoutAnswer = nil
        ticksWell = 0
        return ticksUntilTry == 0 ? attempt(.reload) : .none
    }

    public mutating func loadStarted() {
        ticksLoading = 0
        isShown = false
    }

    public mutating func pageShown() {
        ticksLoading = 0
        isShown = true
        hasLostPage = false
    }

    /// Whether to ask the page for a sign of life now; report it with `answered()`.
    public mutating func asks() -> Bool {
        guard !hasLostPage, ticksWithoutAnswer == nil else { return false }
        ticksWithoutAnswer = 0
        return true
    }

    public mutating func answered() { ticksWithoutAnswer = nil }

    public mutating func tick(isLoading: Bool) -> Step {
        ticksUntilTry = max(0, ticksUntilTry - 1)
        ticksLoading = isLoading ? ticksLoading + 1 : 0
        if hasLostPage {
            return ticksUntilTry == 0 && (!isLoading || isLoadOverdue) ? attempt(.reload) : .none
        }
        if let silence = ticksWithoutAnswer {
            ticksWithoutAnswer = silence + 1
            ticksWell = 0
            return silence + 1 >= Self.ticksUntilStuck && ticksUntilTry == 0 ? attempt(.rebuild) : .none
        }
        ticksWell += 1
        if ticksWell >= Self.ticksUntilWell { tries = 0 }
        return isShown && ticksLoading == Self.ticksUntilOverdue ? .loadIsOverdue : .none
    }

    private mutating func attempt(_ step: Step) -> Step {
        tries += 1
        ticksUntilTry = min(1 << min(tries - 1, 10), Self.longestWait)
        hasLostPage = true
        ticksWithoutAnswer = nil
        ticksLoading = 0
        return step
    }
}
