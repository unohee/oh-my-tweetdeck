import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct XPostOutcomeTests {
    typealias Composer = XPostTracker.Composer
    typealias State = CrossPostSession.State

    let draft = Composer(button: .ready, isDraft: true, hasDraft: true, hasContent: true)
    let noButton = Composer(button: .missing, isDraft: true, hasDraft: true, hasContent: true)
    let edited = Composer(button: .ready, isDraft: false, hasDraft: false, hasContent: true)
    let home = Composer(button: .disabled, isDraft: false, hasDraft: false, hasContent: false)
    let unconfirmed = State.unconfirmed(PublishError.unconfirmed(.x).description)
    let failed = State.failed("Cancelled")

    @discardableResult
    func look(_ t: inout XPostTracker, _ page: Composer?, times: Int = 1, canPress: Bool = true) -> XPostTracker.Step {
        var step = XPostTracker.Step.loading
        for _ in 0..<times { step = t.look(page, canPress: canPress) }
        return step
    }

    func pressed() -> XPostTracker {
        var t = XPostTracker()
        #expect(look(&t, draft) == .press)
        t.pressed(true)
        return t
    }

    @Test func aDraftThatLeavesAfterThePressIsPosted() {
        var t = pressed()
        #expect(look(&t, draft, times: 12) == .sending)
        #expect(look(&t, home, times: XPostTracker.looksUntilGone) == .posted)
        #expect(t.outcome == .posted(nil))
    }

    @Test func aMomentWithoutTheDraftIsNotPosted() {
        var t = pressed()
        look(&t, home, times: XPostTracker.looksUntilGone - 1)
        #expect(look(&t, draft) == .sending)
        #expect(look(&t, home) == .sending)
        #expect(t.outcome == unconfirmed)
    }

    @Test func aDraftThatStaysIsRefused() {
        var t = pressed()
        look(&t, draft, times: 5)
        #expect(t.outcome == unconfirmed)
        #expect(look(&t, draft, times: XPostTracker.looksUntilRefused) == .refused)
        #expect(t.outcome == failed)
    }

    @Test func closingTheComposerAfterARefusalIsNotPosted() {
        var t = pressed()
        look(&t, draft, times: 6)
        t.person(.other)
        #expect(look(&t, home, times: 10) == .unclear)
        #expect(t.outcome == unconfirmed)
    }

    @Test func clicksAfterTheDraftLeftChangeNothing() {
        var t = pressed()
        look(&t, home)
        t.person(.other)
        #expect(look(&t, home, times: 2) == .posted)
    }

    @Test func otherTextIsNeverPressed() {
        var t = XPostTracker()
        #expect(look(&t, edited, times: 20) == .otherText)
        #expect(t.outcome == failed)
    }

    @Test func aPressByThePersonIsNotRepeatedByTheApp() {
        var t = XPostTracker()
        look(&t, draft, canPress: false)
        t.person(.post)
        #expect(look(&t, draft, times: 5) == .sending)
        #expect(look(&t, home, times: 3) == .posted)
    }

    @Test func anEditedDraftIsWatchedUntilItLeaves() {
        var t = pressed()
        look(&t, draft, times: 6)
        t.person(.other)
        look(&t, edited, times: 5)
        t.person(.post)
        #expect(look(&t, edited, times: 5) == .sending)
        #expect(look(&t, home, times: 3) == .posted)
    }

    @Test func postedByHandWithoutAKnownButtonIsUnconfirmed() {
        var t = XPostTracker()
        look(&t, noButton)
        t.person(.other)
        #expect(t.outcome == unconfirmed)
        #expect(look(&t, home, times: 4) == .unclear)
        #expect(t.outcome == unconfirmed)
    }

    @Test func afterAnUnknownClickTheAppDoesNotPress() {
        var t = XPostTracker()
        look(&t, noButton)
        t.person(.other)
        #expect(look(&t, draft) == .pressByHand)
    }

    @Test func aClickBeforeTheComposerShowsChangesNothing() {
        let blank = Composer(button: .missing, isDraft: false, hasDraft: false, hasContent: false)
        var t = XPostTracker()
        t.person(.other)
        look(&t, blank)
        t.person(.other)
        #expect(t.outcome == failed)
        #expect(look(&t, draft) == .press)
    }

    @Test func clearingTheTextBeforeAnyPressIsFailed() {
        var t = XPostTracker()
        look(&t, draft, canPress: false)
        t.person(.other)
        look(&t, home, times: 5)
        #expect(t.outcome == failed)
    }

    @Test func nothingDoneIsFailed() {
        var t = XPostTracker()
        #expect(t.outcome == failed)
        look(&t, noButton, times: 60)
        #expect(t.outcome == failed)
        look(&t, home, times: 5)
        #expect(t.outcome == failed)
    }

    @Test func aPressThePageRefusedCanBeRepeated() {
        var t = XPostTracker()
        #expect(look(&t, draft) == .press)
        #expect(t.outcome == unconfirmed)
        t.pressed(false)
        #expect(t.outcome == failed)
        #expect(look(&t, draft) == .press)
    }

    @Test func anUnreadablePageSaysNothing() {
        var t = pressed()
        #expect(look(&t, nil, times: 60) == .sending)
        #expect(t.outcome == unconfirmed)
        #expect(Composer.decode("{\"button\":\"new\"}") == nil)
        #expect(Composer.decode(nil) == nil)
    }
}
