import Foundation

/// The hashtags, @ tags and links of a post, as far as Meta's limits count them.
enum PostTokens {
    static func hashtagCount(in text: String) -> Int {
        ranges(of: hashtags, in: withoutLinks(text)).reduce(0) { $0 + $1.filter { $0 == "#" }.count }
    }

    static func mentionCount(in text: String) -> Int { ranges(of: mentions, in: withoutLinks(text)).count }

    /// "All unique URLs found in the text field are counted as links":
    /// https://developers.facebook.com/documentation/threads/posts
    static func uniqueLinks(in text: String) -> Set<String> {
        Set(ranges(of: links, in: text).map(trimmed).map(withLowercasedHost))
    }

    private static let hashtags = regex(#"(?<![A-Za-z0-9_&/])(?:#[\p{L}\p{M}\p{N}_\p{So}\p{Sk}\x{200D}\x{FE0F}]+)+"#)
    private static let mentions = regex(#"(?<![A-Za-z0-9_.%+\-/])@[A-Za-z0-9_][A-Za-z0-9_.]*"#)
    private static let links = regex(##"""
        (?xi)
        (?: https?:// | (?<![a-z0-9_@./\-]) www\. )
        (?: [^\s/?\#:@]+ (?: :[^\s/?\#@]* )? @ )?
        (?: [\p{L}\p{M}\p{N}_\-]+ \. )*  (?: [a-z0-9\-]+ | [\p{L}\p{M}]+ | \[[0-9a-f:.]+\] )
        (?: :\d+ )?
        (?: [/?\#] (?: (?! (?<![a-z0-9=/?&:\#%+._~\-]) (?:https?://|www\.) ) [^\s<>"\x{201C}\x{201D}] )* )?
        """##)

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func ranges(of pattern: NSRegularExpression, in text: String) -> [Substring] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { text[$0] } }
    }

    private static func withoutLinks(_ text: String) -> String {
        links.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    private static let sentenceMarks = Set<Character>(".,!?:;'*~…、。，！？」』）\u{2019}")

    private static func trimmed(_ link: Substring) -> Substring {
        let closers = Set(")]".filter { !link.contains($0 == ")" ? "(" : "[") })
        guard let last = link.lastIndex(where: { !sentenceMarks.contains($0) && !closers.contains($0) }) else { return link }
        return link[...last]
    }

    private static func withLowercasedHost(_ link: Substring) -> String {
        let hostStart = link.range(of: "://")?.upperBound ?? link.startIndex
        let hostEnd = link[hostStart...].firstIndex { "/?#".contains($0) } ?? link.endIndex
        return link[..<hostEnd].lowercased() + link[hostEnd...]
    }
}
