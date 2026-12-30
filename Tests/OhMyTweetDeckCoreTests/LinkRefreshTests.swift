import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct LinkPolicyTests {
    func go(_ url: String, _ service: Service = .threads) -> LinkPolicy.Destination {
        LinkPolicy.destination(for: URL(string: url)!, from: service)
    }
    func browser(_ url: String) -> LinkPolicy.Destination { .browser(URL(string: url)!) }
    func column(_ url: String) -> LinkPolicy.Destination { .column(URL(string: url)!) }

    @Test(arguments: [
        ("https://x.com/a/status/1", Service.x), ("https://www.threads.com/@a/post/b", .threads),
        ("https://www.instagram.com/p/abc/", .instagram), ("https://www.youtube.com/watch?v=1", .youtube),
        ("https://accounts.google.com/signin", .youtube), ("https://www.instagram.com/accounts/login/", .threads),
    ])
    func deckPagesStay(url: String, service: Service) { #expect(go(url, service) == column(url)) }

    @Test func otherSitesLeave() {
        for url in ["https://t.co/abc", "https://example.com/", "https://evil-threads.com/", "https://threads.com.evil.io/",
                    "mailto:a@example.com"] {
            #expect(go(url) == browser(url))
        }
    }

    @Test func redirectorsAreUnwrapped() {
        let target = "https%3A%2F%2Fexample.com%2Fa%3Fb%3D1%26c%3D2"
        let want = browser("https://example.com/a?b=1&c=2")
        #expect(go("https://l.threads.com/?u=\(target)&e=x") == want)
        #expect(go("https://l.instagram.com/?u=\(target)", .instagram) == want)
        #expect(go("https://l.facebook.com/l.php?u=\(target)") == want)
        #expect(go("https://www.youtube.com/redirect?event=d&q=\(target)", .youtube) == want)
        #expect(go("https://www.google.com/url?url=\(target)", .youtube) == want)
    }

    @Test func redirectBackToTheSameServiceStays() {
        #expect(go("https://l.threads.com/?u=https%3A%2F%2Fwww.threads.com%2F%40a") == column("https://www.threads.com/@a"))
        // Another deck service is still another site.
        #expect(go("https://l.threads.com/?u=https%3A%2F%2Fx.com%2Fa") == browser("https://x.com/a"))
    }

    @Test func redirectWithoutTargetGoesToTheBrowser() {
        #expect(go("https://l.threads.com/?e=1") == browser("https://l.threads.com/?e=1"))
    }

    @Test func unsafeSchemesAreIgnored() {
        for url in ["about:blank", "javascript:alert(1)", "file:///etc/passwd", "shortcuts://run",
                    "https://l.threads.com/?u=file%3A%2F%2F%2Fetc%2Fpasswd", "https://l.threads.com/?u=shortcuts%3A%2F%2Frun"] {
            #expect(go(url) == .ignore)
        }
    }
}

@Suite struct ManualRefreshTests {
    @Test func onlyADraftStopsIt() {
        #expect(AutoRefresh.allowsManualRefresh(nil))
        #expect(AutoRefresh.allowsManualRefresh(.init(scrollTop: 900, editing: true, playing: true, modal: true)))
        let draft = AutoRefresh.PageState(draft: true)
        #expect(AutoRefresh.allowsManualRefresh(draft) == false)
    }

    @Test func draftDecodes() {
        let json = #"{"scrollTop":0,"editing":true,"draft":true,"playing":false,"modal":false}"#
        #expect(AutoRefresh.PageState.decode(json) == .init(editing: true, draft: true))
    }

    @Test func loadStateTransitions() {
        var s = LoadState()
        s.keptDraft = true
        s.started()
        #expect(s.isLoading && !s.keptDraft)
        let t = Date(timeIntervalSince1970: 1)
        s.finished(at: t)
        #expect(!s.isLoading && s.updated == t)
        // A link sent to the browser is not a failure; neither is a load replaced by a newer one.
        s.ended(with: NSError(domain: "WebKitErrorDomain", code: 102), stillLoading: false)
        #expect(!s.failed)
        s.ended(with: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), stillLoading: true)
        #expect(!s.failed && s.isLoading)
        s.ended(with: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet), stillLoading: false)
        #expect(s.failed && !s.isLoading && s.updated == t)
    }
}
