import Testing
@testable import OhMyTweetDeckCore

@Suite struct ColumnRecoveryTests {
    typealias Step = ColumnRecovery.Step

    /// Ticks with a page that answers every question.
    @discardableResult
    func well(_ r: inout ColumnRecovery, ticks: Int, isLoading: Bool = false) -> [Step] {
        (0..<ticks).map { _ in
            let step = r.tick(isLoading: isLoading)
            if r.asks() { r.answered() }
            return step
        }
    }

    // #expect cannot call mutating members itself.
    func tick(_ r: inout ColumnRecovery, isLoading: Bool) -> Step { r.tick(isLoading: isLoading) }
    func died(_ r: inout ColumnRecovery) -> Step { r.processDied() }
    func asks(_ r: inout ColumnRecovery) -> Bool { r.asks() }

    @Test func aDeadPageIsReloadedAtOnce() {
        var r = ColumnRecovery()
        well(&r, ticks: 10)
        #expect(died(&r) == .reload)
        #expect(r.hasLostPage)
        r.loadStarted()
        r.pageShown()
        #expect(!r.hasLostPage)
        #expect(well(&r, ticks: 20).allSatisfy { $0 == .none })
    }

    @Test func aPageThatDiesAtEveryLoadIsTriedLessAndLess() {
        var r = ColumnRecovery(), tries: [Int] = []
        if r.processDied() == .reload { tries.append(0) }
        for tick in 1...60 {
            guard r.tick(isLoading: false) == .reload else { continue }
            tries.append(tick)
            r.loadStarted()
            r.pageShown()
            #expect(died(&r) == .none)
        }
        #expect(tries == [0, 1, 3, 7, 15, 25, 35, 45, 55])
    }

    @Test func aPageThatStaysWellStartsAfresh() {
        var r = ColumnRecovery()
        for _ in 0..<5 {
            #expect(died(&r) == .reload)
            r.pageShown()
            well(&r, ticks: ColumnRecovery.ticksUntilWell + 1)
        }
    }

    @Test func aReloadThatFailsIsTriedAgain() {
        var r = ColumnRecovery()
        #expect(died(&r) == .reload)
        r.loadStarted()
        #expect(tick(&r, isLoading: false) == .reload)
        r.loadStarted()
        #expect(tick(&r, isLoading: true) == .none)
        #expect(tick(&r, isLoading: true) == .none)
        #expect(tick(&r, isLoading: false) == .reload)
    }

    @Test func aStuckPageIsRebuiltOnlyAfterAWhile() {
        var r = ColumnRecovery()
        #expect(asks(&r))
        #expect(!asks(&r))
        #expect(!r.isSilent)
        for _ in 1..<ColumnRecovery.ticksUntilStuck {
            #expect(tick(&r, isLoading: false) == .none)
            #expect(r.isSilent)
            #expect(!asks(&r))
        }
        #expect(tick(&r, isLoading: false) == .rebuild)
        #expect(!r.isSilent && r.hasLostPage)
        r.pageShown()
        #expect(asks(&r))
    }

    @Test func aLateAnswerKeepsThePage() {
        var r = ColumnRecovery()
        for _ in 0..<20 {
            #expect(asks(&r))
            for _ in 1..<ColumnRecovery.ticksUntilStuck { #expect(tick(&r, isLoading: false) == .none) }
            r.answered()
            #expect(!r.isSilent)
        }
    }

    @Test func aLoadThatNeverEndsIsReportedOnce() {
        var r = ColumnRecovery()
        r.loadStarted()
        r.pageShown()
        #expect(well(&r, ticks: 10, isLoading: true).filter { $0 == .loadIsOverdue }.count == 1)
        #expect(r.isLoadOverdue)
        r.loadStarted()
        #expect(!r.isLoadOverdue)
    }

    @Test func aLoadThatShowedNothingIsNotOver() {
        var r = ColumnRecovery()
        r.loadStarted()
        #expect(well(&r, ticks: 10, isLoading: true).allSatisfy { $0 == .none })
        r.pageShown()
        #expect(!r.isLoadOverdue)
        #expect(well(&r, ticks: ColumnRecovery.ticksUntilOverdue, isLoading: true).last == .loadIsOverdue)
    }
}
