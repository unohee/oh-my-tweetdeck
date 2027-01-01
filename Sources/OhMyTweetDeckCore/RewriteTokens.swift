import Foundation

/// Compares what a post links to before and after an AI rewrite.
public enum RewriteTokens {
    /// Names every link, mention and hashtag that the rewrite changed, lost or added, or is nil when
    /// all of them are as written. How often and in which order they stand does not matter.
    public static func changes(from draft: String, to rewrite: String) -> String? {
        let draft = UnicodeNormalization.composed(draft), rewrite = UnicodeNormalization.composed(rewrite)
        let old = PostTokens.all(in: draft), new = PostTokens.all(in: rewrite)
        let changes = zip(PostTokens.Kind.allCases, zip(old, new)).flatMap { kind, tokens in
            describe(kind, lost: tokens.0.filter { !tokens.1.contains($0) && !stands($0, kind, in: rewrite) },
                     added: tokens.1.filter { !tokens.0.contains($0) && !stands($0, kind, in: draft) })
        }
        return changes.isEmpty ? nil : changes.joined(separator: " · ")
    }

    private static func describe(_ kind: PostTokens.Kind, lost: [String], added: [String]) -> [String] {
        if lost.count == 1, added.count == 1 { return ["\(kind) changed: \(lost[0]) → \(added[0])"] }
        return [("lost", lost), ("added", added)].filter { !$0.1.isEmpty }.map { what, tokens in
            "\(kind)\(tokens.count > 1 ? "s" : "") \(what): \(tokens.joined(separator: ", "))"
        }
    }

    /// Where a token ends can depend on the words after it, so one that was not found as such still
    /// counts as kept when it stands in the text as a whole.
    private static func stands(_ token: String, _ kind: PostTokens.Kind, in text: String) -> Bool {
        let after = switch kind {
        case .link: #"(?![A-Za-z0-9/?#&=_%+~\-]|[.,:;!@][A-Za-z0-9])"#
        case .mention: #"(?![A-Za-z0-9_]|\.[a-z0-9_])"#
        case .hashtag: #"(?![\p{L}\p{M}\p{N}_])"#
        }
        let before = kind == .link ? #"(?<![A-Za-z0-9_@/.\-])"# : "(?<![A-Za-z0-9_])"
        return text.range(of: before + NSRegularExpression.escapedPattern(for: token) + after, options: .regularExpression) != nil
    }
}
