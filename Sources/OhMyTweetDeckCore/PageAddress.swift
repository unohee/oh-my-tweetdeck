import Foundation

extension Service {
    /// Other hosts whose pages have the same path on `origin`.
    private var aliases: [String] {
        switch self {
        case .x: return ["x.com", "mobile.x.com", "twitter.com", "mobile.twitter.com"]
        case .threads: return ["threads.com", "threads.net"]
        case .instagram: return ["instagram.com", "m.instagram.com"]
        case .youtube: return ["youtube.com", "m.youtube.com"]
        }
    }

    /// The page of this service that `typed` names: a path (`/home`, `search?q=a`) or a pasted
    /// address. Always on `origin`, whatever the text holds.
    public func page(for typed: String) -> URL {
        let (host, rest) = Self.split(typed)
        var path = rest
        if let host, !isOwn(host) {
            path = host == "youtu.be" && self == .youtube ? Self.watchPath(rest) : Self.clean(typed)
        }
        let (beforeFragment, fragment) = Self.cut(path, at: "#")
        let (name, query) = Self.cut(beforeFragment, at: "?")
        var address = origin.absoluteString + "/" + Self.encoded(String(name.drop { $0 == "/" }), allowing: Self.pathBytes)
        if let query { address += "?" + Self.encoded(query, allowing: Self.queryBytes) }
        if let fragment { address += "#" + Self.encoded(fragment, allowing: Self.queryBytes) }
        return URL(string: address) ?? origin
    }

    /// The feed for what the reader typed, stored as a plain path that every version can load.
    public func feed(for typed: String, title: String = "") -> Feed {
        let path = String(page(for: typed).absoluteString.dropFirst(origin.absoluteString.count))
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Feed(title: name.isEmpty ? path.removingPercentEncoding ?? path : name, path: path)
    }

    /// The host of a pasted `http(s)` address that is not one of this service's pages.
    public func foreignHost(in typed: String) -> String? {
        let (host, _) = Self.split(typed)
        guard let host, Self.clean(typed).drop(while: Self.isLeading).lowercased().hasPrefix("http"),
              !isOwn(host), !(host == "youtu.be" && self == .youtube) else { return nil }
        return host
    }

    private func isOwn(_ host: String) -> Bool {
        aliases.contains(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }

    /// Text without the spaces around it and without line breaks, which a paste may bring along.
    private static func clean(_ typed: String) -> String {
        String(String.UnicodeScalarView(typed.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isLeading(_ c: Character) -> Bool { c == "/" || c.isWhitespace }

    /// Host and remainder of an address, with or without `https://`. Paths saved by 0.2.0 start with
    /// a "/" even when an address was pasted. A first path segment without a scheme only counts as
    /// a host when it has a dot.
    private static func split(_ typed: String) -> (host: String?, rest: String) {
        let text = clean(typed)
        var address = text.drop(while: isLeading)
        var hasScheme = false
        for scheme in ["https://", "http://"] where address.lowercased().hasPrefix(scheme) {
            address = address.dropFirst(scheme.count)
            hasScheme = true
            break
        }
        let end = address.firstIndex { "/?#\\".contains($0) } ?? address.endIndex
        var host = address[..<end].lowercased()
        for port in [":443", ":80"] where host.hasSuffix(port) { host.removeLast(port.count) }
        guard !host.isEmpty, hasScheme || host.contains(".") else { return (nil, text) }
        return (host, String(address[end...]))
    }

    /// `youtu.be/<id>?t=10` is `/watch?v=<id>&t=10`.
    private static func watchPath(_ rest: String) -> String {
        let (path, query) = cut(rest, at: "?")
        let id = path.split(separator: "/").first.map(String.init) ?? ""
        return id.isEmpty ? "/" : "/watch?v=" + id + (query.map { "&" + $0 } ?? "")
    }

    private static func cut(_ text: String, at mark: Character) -> (String, String?) {
        guard let i = text.firstIndex(of: mark) else { return (text, nil) }
        return (String(text[..<i]), String(text[text.index(after: i)...]))
    }

    private static let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    private static let pathBytes = Set((unreserved + "!$&'()*+,;=:@/").utf8)
    private static let queryBytes = Set((unreserved + "!$&'()*+,;=:@/?").utf8)

    /// Percent-encodes what may not appear in a URL and keeps escapes that are already there.
    private static func encoded(_ text: String, allowing allowed: Set<UInt8>) -> String {
        let bytes = Array(text.utf8)
        func isHex(_ i: Int) -> Bool { i < bytes.count && Character(UnicodeScalar(bytes[i])).isHexDigit }
        return bytes.indices.map { i in
            let byte = bytes[i]
            if allowed.contains(byte) || (byte == UInt8(ascii: "%") && isHex(i + 1) && isHex(i + 2)) {
                return String(UnicodeScalar(byte))
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }
}
