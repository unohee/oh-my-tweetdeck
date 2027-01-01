import Foundation

/// Why a typed value cannot be used. Reads on from the name of its field: "Endpoint" + "has no server name".
struct TypedValueError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// One field of Accounts, freed of what a paste adds to it.
enum TypedValue {
    private static let wrappers: [Character: Character] = [
        "\"": "\"", "'": "'", "`": "`", "<": ">", "(": ")", "[": "]",
        "\u{201C}": "\u{201D}", "\u{2018}": "\u{2019}", "\u{201E}": "\u{201C}", "\u{AB}": "\u{BB}",
        "\u{300C}": "\u{300D}", "\u{300E}": "\u{300F}", "\u{3008}": "\u{3009}", "\u{300A}": "\u{300B}",
    ]

    /// `controlCharacters` holds the invisible format characters too, such as U+200B.
    private static let blanks = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    static func unwrapped(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: blanks)
        while text.count > 1, let first = text.first, let closing = wrappers[first], text.last == closing {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: blanks)
        }
        return text
    }

    private static func withoutBlanks(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !blanks.contains($0) }))
    }

    /// A value that goes into a header. URLSession drops a header whole when a line break is in it.
    static func secret(_ text: String) throws -> String {
        var text = text
        while let scheme = text.range(of: #"^(authorization\s*:\s*)?bearer\s+"#, options: [.regularExpression, .caseInsensitive]) {
            text = unwrapped(String(text[scheme.upperBound...]))
        }
        let value = withoutBlanks(text)
        guard value.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw TypedValueError("has a character that cannot be part of it, copy it again")
        }
        return value
    }

    static func accountID(_ text: String) throws -> String {
        let value = withoutBlanks(text)
        guard value == "me" || value.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { throw TypedValueError("must be a number, not a name") }
        return value
    }

    static func line(_ text: String) -> String { text.filter { !$0.isNewline } }

    static func bucket(_ text: String) throws -> String {
        let isS3Address = text.lowercased().hasPrefix("s3://")
        let value = String(text.dropFirst(isS3Address ? 5 : 0)).trimmingCharacters(in: CharacterSet(charactersIn: "/").union(blanks))
        guard !value.isEmpty, value.utf8.allSatisfy({ isNameByte($0) || $0 == UInt8(ascii: "/") }) else {
            throw TypedValueError("must be the bucket's name alone")
        }
        return value
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"): return true
        default: return false
        }
    }

    // MARK: Addresses

    static func storageAddress(_ text: String) throws -> URL {
        let url = try address(text) { _ in "https" }
        guard url.scheme == "https" else { throw TypedValueError("must start with https://") }
        guard url.user == nil, url.query == nil, url.fragment == nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw TypedValueError("must be an address without ?, # or a user name")
        }
        parts.percentEncodedPath = parts.percentEncodedPath.replacingOccurrences(of: "/{2,}", with: "/", options: .regularExpression)
        return parts.url ?? url
    }

    static func aiAddress(_ text: String, kind: AIProvider.Kind) throws -> URL {
        // Ollama's OLLAMA_HOST=0.0.0.0 is what a server listens on, not where it can be reached.
        let typed = text.replacingOccurrences(of: #"^(?:(https?):/*)?0\.0\.0\.0(?=[:/]|$)"#, with: "http://127.0.0.1", options: [.regularExpression, .caseInsensitive])
        var url = try address(typed) { PrivateHost.allowsPlainHTTP($0) ? "http" : "https" }
        guard url.scheme == "https" || PrivateHost.allowsPlainHTTP(url.host ?? "") else {
            throw TypedValueError("must start with https://, macOS lets apps use http only on your own network")
        }
        let standard = URL(string: kind.defaultBaseURL), call = "/chat/completions"
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw TypedValueError("is not a web address") }
        if parts.percentEncodedPath.hasSuffix(call) { parts.percentEncodedPath.removeLast(call.count) }
        if parts.percentEncodedPath.isEmpty, let standard, kind == .ollama || url.host == standard.host { parts.percentEncodedPath = standard.path }
        url = parts.url ?? url
        return url
    }

    /// An http or https address with a host and without a slash at its end.
    private static func address(_ text: String, schemeFor: (String) -> String) throws -> URL {
        let (scheme, rest) = split(text)
        guard !rest.isEmpty else { throw TypedValueError("has no server name") }
        guard ["http", "https", nil].contains(scheme) else { throw TypedValueError("must start with https://") }
        guard let probe = ImageAddress.parse("https://" + rest), let host = probe.host, isHost(host), (1...65535).contains(probe.port ?? 443),
              let url = ImageAddress.parse((scheme ?? schemeFor(host)) + "://" + rest),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw TypedValueError("is not a web address") }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let clean = parts.url else { throw TypedValueError("is not a web address") }
        return clean
    }

    /// "host:8080" has no scheme, though `URL` reads "host" as one. "https:/host" and "https:host" have.
    private static func split(_ text: String) -> (scheme: String?, rest: String) {
        let pattern = #"^(?:([A-Za-z][A-Za-z0-9+.\-]*)://|(https?):)?/*"#
        let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive])!
        let scheme = text[match].prefix { $0 != ":" && $0 != "/" }.lowercased()
        return (scheme.isEmpty ? nil : scheme, String(text[match.upperBound...]))
    }

    private static func isHost(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let labels = (host.hasSuffix(".") ? host.dropLast() : host[...]).split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy(isNameByte) }
    }
}
