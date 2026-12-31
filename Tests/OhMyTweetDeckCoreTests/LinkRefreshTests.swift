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

/// Links wrapped in up to four redirectors, in any mix, from every service's column.
@Suite struct NestedRedirectTests {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static let wrappers = [
        "https://l.threads.com/?e=x&u=", "https://l.instagram.com/?u=", "https://l.facebook.com/l.php?u=",
        "https://www.youtube.com/redirect?event=c&q=", "https://www.google.com/url?q=", "http://L.THREADS.NET/?u=",
    ]
    private static let own: [Service: [String]] = [
        .x: ["x.com", "mobile.twitter.com"], .threads: ["www.threads.com", "threads.net"],
        .instagram: ["www.instagram.com"], .youtube: ["www.youtube.com", "youtu.be"],
    ]
    private static let external = ["github.com", "x.com.evil.org", "evil-threads.com", "example.co.kr"]
    private static let unsafe = ["javascript:alert(1)", "file:///etc/passwd", "shortcuts://run", "tel:123"]
    private static let paths = ["/", "/a?b=c&d=%26", "/p#frag", "/%ED%95%9C"]

    @Test func everyLayerIsUnwrapped() {
        var g = Generator(state: 1)
        var wrong = 0
        for i in 0..<20_000 {
            let service = Service.allCases.randomElement(using: &g)!
            let path = Self.paths.randomElement(using: &g)!
            let target: String
            switch i % 3 {
            case 0: target = "https://" + Self.own[service]!.randomElement(using: &g)! + path
            case 1: target = "https://" + Self.external.randomElement(using: &g)! + path
            default: target = Self.unsafe.randomElement(using: &g)!
            }
            var link = target
            for _ in 0..<Int.random(in: 1...4, using: &g) {
                link = Self.wrappers.randomElement(using: &g)! + link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            }
            let url = URL(string: target)!
            let want: LinkPolicy.Destination = [.column(url), .browser(url), .ignore][i % 3]
            if LinkPolicy.destination(for: URL(string: link)!, from: service) != want { wrong += 1 }
        }
        #expect(wrong == 0)
    }

    @Test func anotherServiceBehindTwoWrappersIsStillAnotherSite() {
        let inner = "https%3A%2F%2Fwww.google.com%2Furl%3Fq%3Dhttps%253A%252F%252Fx.com%252Fa"
        let url = URL(string: "https://l.threads.com/?u=" + inner)!
        #expect(LinkPolicy.destination(for: url, from: .threads) == .browser(URL(string: "https://x.com/a")!))
    }

    @Test func anEmptyInnerWrapperGoesToTheBrowser() {
        let url = URL(string: "https://l.threads.com/?u=https%3A%2F%2Fl.instagram.com%2F%3Fe%3D1")!
        #expect(LinkPolicy.destination(for: url, from: .threads) == .browser(URL(string: "https://l.instagram.com/?e=1")!))
    }
}

/// Redirectors nobody listed, and the pages that only look like one.
@Suite struct UnlistedRedirectTests {
    static let outside = "https%3A%2F%2Fexample.com%2Fa"

    @Test(arguments: [
        "https://music.youtube.com/redirect?event=x&q=", "https://www.facebook.com/l.php?h=1&u=", "https://m.facebook.com/flx/warn/?u=",
        "https://www.threads.com/linkshim/?u=", "https://x.com/i/redirect?url=", "https://l.meta.com/?u=", "https://news.google.com/url?x=1&target=",
    ])
    func anOutsideAddressLeaves(wrapper: String) {
        let url = URL(string: wrapper + Self.outside)!
        for service in Service.allCases {
            #expect(LinkPolicy.destination(for: url, from: service) == .browser(URL(string: "https://example.com/a")!))
            #expect(reroute(url, from: service, isClick: false) != nil)
        }
    }

    @Test(arguments: [
        "https://accounts.google.com/ServiceLogin?continue=", "https://accounts.google.com/signin/redirect?continue=",
        "https://www.instagram.com/oauth/authorize?redirect_uri=", "https://www.facebook.com/login.php?next=",
        "https://www.facebook.com/v18.0/dialog/oauth?redirect_uri=", "https://appleid.apple.com/auth/authorize?redirect_uri=",
        "https://x.com/intent/post?url=", "https://x.com/search?q=", "https://www.youtube.com/results?search_query=",
        "https://www.threads.com/intent/post?url=",
    ])
    func signInShareAndSearchPagesStay(page: String) {
        let url = URL(string: page + Self.outside)!
        for service in Service.allCases {
            #expect(reroute(url, from: service, isClick: true) == nil)
        }
    }

    @Test func aSignInHopThroughTheSameSitesIsNotTouched() {
        let hop = URL(string: "https://www.facebook.com/x/redirect?u=https%3A%2F%2Fwww.instagram.com%2Faccounts%2Flogin%2F")!
        #expect(reroute(hop, from: .instagram, isClick: false) == nil)
    }

    @Test func theAddressInTheUsualParameterDecides() {
        let own = URL(string: "https://x.com/i/redirect?ref=https%3A%2F%2Fads.example%2F&url=https%3A%2F%2Ftwitter.com%2Fgithub")!
        #expect(reroute(own, from: .x, isClick: true) == nil)
    }

    private func reroute(_ url: URL, from service: Service, isClick: Bool) -> LinkPolicy.Destination? {
        var follower = LinkFollower()
        return follower.reroute(url, from: service, isClick: isClick, page: service.origin)
    }
}

@Suite struct LinkFollowerTests {
    let page = URL(string: "https://www.youtube.com/watch?v=1")!
    let about = URL(string: "https://www.youtube.com/about/")!
    let signIn = URL(string: "https://accounts.google.com/ServiceLogin")!
    let outside = URL(string: "https://idp.example.com/sso")!
    let start = Date(timeIntervalSince1970: 0)

    private func hop(_ follower: inout LinkFollower, _ url: URL, isClick: Bool = false,
                     after seconds: TimeInterval = 0) -> LinkPolicy.Destination? {
        follower.reroute(url, from: .youtube, isClick: isClick, page: page, at: start + seconds)
    }

    @Test func aServerRedirectOfALinkLeaves() {
        var follower = LinkFollower()
        #expect(hop(&follower, about, isClick: true) == nil)
        #expect(hop(&follower, URL(string: "https://www.youtube.com/about2/")!) == nil)
        #expect(hop(&follower, outside) == .browser(outside))
    }

    @Test func aDeckPageNeverTakesTheColumnElsewhere() {
        var follower = LinkFollower()
        follower.settled(on: page)
        #expect(hop(&follower, outside) == .browser(outside))
        for retry in stride(from: 1.0, through: 20, by: 1) { #expect(hop(&follower, outside, after: retry) == .ignore) }
        #expect(hop(&follower, outside, isClick: true, after: 21) == .browser(outside))
        #expect(hop(&follower, outside, after: 3600) == .browser(outside))
        #expect(hop(&follower, about) == nil)
    }

    @Test func aLoadTheAppStartedMayHopAnywhere() {
        var follower = LinkFollower()
        #expect(hop(&follower, page) == nil)
        #expect(hop(&follower, outside) == nil)
        follower.settled(on: nil)
        #expect(hop(&follower, outside) == nil)
    }

    @Test func aLinkWithinASignInPageChangesNothing() {
        var follower = LinkFollower()
        follower.settled(on: signIn)
        let anchor = URL(string: signIn.absoluteString + "#help")!
        #expect(follower.reroute(anchor, from: .youtube, isClick: true, page: signIn) == nil)
        #expect(hop(&follower, outside) == nil)
        #expect(hop(&follower, outside, isClick: true) == .browser(outside))
    }

    @Test(arguments: [true, false]) func aSignInPageMayRedirectAnywhere(redirectsAreClicks: Bool) {
        var follower = LinkFollower()
        follower.settled(on: page)
        #expect(hop(&follower, URL(string: "https://www.youtube.com/signin")!, isClick: true) == nil)
        #expect(hop(&follower, signIn, isClick: redirectsAreClicks) == nil)
        #expect(hop(&follower, outside, isClick: redirectsAreClicks) == nil)
        follower.settled(on: outside)
        #expect(hop(&follower, URL(string: "https://idp2.example.com/")!) == nil)
        #expect(hop(&follower, page) == nil)
    }
}
