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
    public static func isRedirector(_ url: URL) -> Bool { targetParameters(url) != nil }

    private static func redirectDestination(_ url: URL, from service: Service) -> Destination {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let raw = (targetParameters(url) ?? []).lazy
            .compactMap { name in items.first { $0.name == name }?.value }.first
        // No readable target: let the browser follow the redirect itself.
        guard let raw, let target = URL(string: raw), target.scheme != nil else { return .browser(url) }
        guard isWeb(target) else { return .ignore }
        if isRedirector(target) { return redirectDestination(target, from: service) }
        return matches(target, hosts(of: service)) ? .column(target) : .browser(target)
    }

    /// Query parameters that hold the real address, or nil when `url` is not a redirector.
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

    /// Pages choose these URLs, so only schemes that cannot drive another app are handed out.
    private static func isOpenable(_ url: URL) -> Bool { isWeb(url) || url.scheme?.lowercased() == "mailto" }

    private static func matches(_ url: URL, _ hosts: [String]) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
