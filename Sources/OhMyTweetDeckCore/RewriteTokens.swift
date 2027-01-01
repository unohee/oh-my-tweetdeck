import Foundation

/// Compares what a post links to before and after an AI rewrite.
public enum RewriteTokens {
    /// Names every link, mention and hashtag that the rewrite changed, lost or added, or is nil when
    /// all of them are as written. How often and in which order they stand does not matter.
    /// With `current`, the text as the person went on with it, only what is not put right there counts.
    public static func changes(from draft: String, to rewrite: String, in current: String? = nil) -> String? {
        let old = Post(draft), new = Post(rewrite), current = current.map(Post.init) ?? new
        let changes = zip(PostTokens.Kind.allCases, zip(old.tokens, new.tokens)).flatMap { kind, tokens in
            describe(kind, lost: tokens.0.filter { !new.holds($0, kind) && !current.holds($0, kind) },
                     added: tokens.1.filter { !old.holds($0, kind) && current.holds($0, kind) })
        }
        return changes.isEmpty ? nil : changes.joined(separator: " · ")
    }

    private struct Post {
        let text: String
        let tokens: [[String]]

        init(_ text: String) {
            self.text = UnicodeNormalization.composed(text)
            tokens = PostTokens.all(in: self.text)
        }

        func holds(_ token: String, _ kind: PostTokens.Kind) -> Bool {
            zip(PostTokens.Kind.allCases, tokens).contains { $0 == kind && $1.contains(token) } || stands(token, kind, in: text)
        }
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
