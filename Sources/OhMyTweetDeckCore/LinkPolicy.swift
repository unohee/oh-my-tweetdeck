import Foundation

/// Decides where a link opened from a column goes: pages of the deck's own sites stay in the
/// column (permalinks, profiles, login), everything else goes to the default browser.
public enum LinkPolicy {
    public enum Destination: Equatable, Sendable {
        case column(URL)
        case browser(URL)
        /// Not something to open anywhere (`about:blank`, `javascript:`, another app's scheme).
        case ignore
    }

    /// Sites that may load inside a column. Login flows hop through some of them (Threads →
    /// Instagram, Meta accounts center, YouTube → Google accounts / consent).
    static let deckHosts = ["x.com", "twitter.com", "threads.com", "threads.net", "instagram.com",
                            "youtube.com", "youtu.be", "google.com", "facebook.com", "meta.com",
                            "appleid.apple.com"]

    /// Where a clicked link or a popup opened by `service`'s column goes.
    public static func destination(for url: URL, from service: Service) -> Destination {
        if isRedirector(url) { return redirectDestination(url, from: service) }
        if isWeb(url), matches(url, deckHosts) { return .column(url) }
        return isOpenable(url) ? .browser(url) : .ignore
    }

    /// True for the "you are leaving" addresses the sites wrap external links in. They live on the
    /// site's own domain, so a host check alone would load the external page inside the column.
    /// Threads and YouTube measured 2026-12-30: Threads links to l.threads.com/?u=…, YouTube opens
    /// /redirect?…&q=… with window.open (so the navigation is not of the "link" type).
    public static func isRedirector(_ url: URL) -> Bool { targetParameters(url) != nil || unlistedTarget(url) != nil }

    private static let redirectorNames: Set<String> = [
        "redirect", "redirect.php", "redir", "url", "l.php", "linkshim", "warn", "out", "away",
    ]
    private static let signInHostPrefixes = ["accounts.", "accountscenter.", "appleid.", "auth.", "login."]

    static func isDeckPage(_ url: URL) -> Bool { isWeb(url) && matches(url, deckHosts) }

    static func isSignIn(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return signInHostPrefixes.contains(where: host.hasPrefix)
    }

    /// The outside address carried by a page of a deck site that is named like a redirector, such as
    /// www.facebook.com/l.php?u=… or music.youtube.com/redirect?q=… (both seen live 2027-01-01).
    private static func unlistedTarget(_ url: URL) -> URL? {
        guard isWeb(url), matches(url, deckHosts), let host = url.host?.lowercased(),
              !isSignIn(url),
              redirectorNames.contains(url.lastPathComponent.lowercased()) || host.hasPrefix("l.") || host.hasPrefix("lm.")
        else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let addresses = items.compactMap { item in
            item.value.flatMap(URL.init(string:)).flatMap { isWeb($0) && $0.host != nil ? (name: item.name, url: $0) : nil }
        }
        // Another parameter may carry an address too (a referrer), so the usual names go first.
        let target = (addresses.first { ["u", "url", "q"].contains($0.name) } ?? addresses.first)?.url
        return target.flatMap { !matches($0, deckHosts) || isRedirector($0) ? $0 : nil }
    }

    private static func redirectDestination(_ url: URL, from service: Service) -> Destination {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let listed = (targetParameters(url) ?? []).lazy
            .compactMap { name in items.first { $0.name == name }?.value }.first.flatMap(URL.init(string:))
        guard let target = listed ?? unlistedTarget(url), target.scheme != nil else { return .browser(url) }
        guard isWeb(target) else { return .ignore }
        if isRedirector(target) { return redirectDestination(target, from: service) }
        return matches(target, hosts(of: service)) ? .column(target) : .browser(target)
    }

    private static func targetParameters(_ url: URL) -> [String]? {
        guard isWeb(url), let host = url.host?.lowercased() else { return nil }
        switch host {
        case "l.threads.com", "l.threads.net", "l.instagram.com", "l.facebook.com", "lm.facebook.com":
            return ["u"]
        case "youtube.com", "www.youtube.com", "m.youtube.com":
            return url.path == "/redirect" ? ["q"] : nil
        case "google.com", "www.google.com":
            return url.path == "/url" ? ["q", "url"] : nil
        default:
            return nil
        }
    }

    private static func hosts(of service: Service) -> [String] {
        switch service {
        case .x: return ["x.com", "twitter.com"]
        case .threads: return ["threads.com", "threads.net"]
        case .instagram: return ["instagram.com"]
        case .youtube: return ["youtube.com", "youtu.be"]
        }
    }

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) }

    private static func isOpenable(_ url: URL) -> Bool { isWeb(url) || url.scheme?.lowercased() == "mailto" }

    private static func matches(_ url: URL, _ hosts: [String]) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Decides the main-frame navigations of one column. A page of the deck's sites never takes the
/// column to another site, however it tries: link, script, meta refresh, form or server redirect.
/// Only sign-in pages may, because they hop through hosts nobody can list.
public struct LinkFollower: Sendable {
    /// `other`: a load the app started, or a sign-in or outside page. `signIn`: a load passing
    /// through a sign-in host.
    private enum Origin { case other, deckPage, signIn }
    private var origin = Origin.other
    private var redirected: (to: LinkPolicy.Destination, at: Date)?

    public init() {}

    /// Where a navigation goes instead, or nil to let the column load it.
    /// - isClick: WebKit reports it as an activated link.
    /// - page: the address the column shows.
    public mutating func reroute(_ url: URL, from service: Service, isClick: Bool, page: URL?,
                                 at now: Date = Date()) -> LinkPolicy.Destination? {
        let destination = LinkPolicy.destination(for: url, from: service)
        guard destination == .column(url) else {
            // WebKit keeps reporting the redirects of a clicked link as clicks.
            if origin == .signIn { return nil }
            if isClick { return destination }
            guard origin == .deckPage || LinkPolicy.isRedirector(url) else { return nil }
            // A page may redirect twice, by script and by meta refresh in case scripts are off, or
            // keep trying because it never got away.
            defer { redirected = (destination, now) }
            if let last = redirected, last.to == destination, now.timeIntervalSince(last.at) < 5 { return .ignore }
            return destination
        }
        // WebKit starts no load for a link within the page, so the page stays what it was.
        if isClick, url.fragment != nil, Self.withoutFragment(url) == page.map(Self.withoutFragment) { return nil }
        if LinkPolicy.isSignIn(url) { origin = .signIn } else if isClick { origin = .deckPage }
        return nil
    }

    /// The column is about to load a link itself (target=_blank, or an unwrapped redirector).
    public mutating func willLoadLink() { origin = .deckPage }

    /// A load showed its page, or ended and left `page` in the column.
    public mutating func settled(on page: URL?) {
        origin = page.map { LinkPolicy.isDeckPage($0) && !LinkPolicy.isSignIn($0) } == true ? .deckPage : .other
    }

    private static func withoutFragment(_ url: URL) -> String {
        String(url.absoluteString.prefix { $0 != "#" })
    }
}
