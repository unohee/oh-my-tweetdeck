import WebKit

/// Reports when the reader clicks or types in the page.
final class ColumnWebView: WKWebView {
    var onUserInput: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onUserInput?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        super.keyDown(with: event)
    }
}
