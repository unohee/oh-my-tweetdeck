import Foundation

/// What a column header shows about its page load.
public struct LoadState: Equatable, Sendable {
    public var isLoading = false
    /// Last load that succeeded.
    public var updated: Date?
    public var failed = false
    /// "Refresh all" left this column alone because it holds unsent text.
    public var keptDraft = false

    public init() {}

    public mutating func started() {
        isLoading = true
        failed = false
        keptDraft = false
    }

    public mutating func finished(at date: Date) {
        isLoading = false
        failed = false
        updated = date
    }

    /// `stillLoading`: a newer load has already replaced the one that ended.
    public mutating func ended(with error: Error, stillLoading: Bool) {
        isLoading = stillLoading
        if !Self.isCancellation(error) { failed = true }
    }

    /// A load replaced by a newer one, or a link that was sent to the browser instead (WebKit
    /// reports that as "frame load interrupted", 102). Neither is a failure.
    public static func isCancellation(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled)
            || (e.domain == "WebKitErrorDomain" && e.code == 102)
    }
}
