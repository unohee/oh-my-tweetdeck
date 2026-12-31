// Created: 2027-01-01
// Purpose: Count the pages on which AutoRefresh.probeScript misjudges `draft`, in a real WKWebView with local pages.
// Dependencies: WebKit, Sources/OhMyTweetDeckCore/AutoRefresh.swift
// Test Status: manual; exits 0 when no page is misjudged
// Usage: d=$(mktemp -d) && cp testing/draft_probe_270101_v3.swift $d/main.swift && swiftc $d/main.swift Sources/OhMyTweetDeckCore/AutoRefresh.swift -o $d/p && $d/p
import AppKit
import WebKit

let shadow = "const r = document.getElementById('h').attachShadow({mode: 'open'});"
let cases: [(name: String, html: String, setup: String, draft: Bool)] = [
    ("empty feed", "<p>feed</p>", "", false),
    ("contenteditable=true", "<div contenteditable='true'>reply</div>", "", true),
    ("contenteditable empty value", "<div contenteditable=''>reply</div>", "", true),
    ("contenteditable bare", "<div contenteditable>reply</div>", "", true),
    ("contenteditable plaintext-only", "<div contenteditable='plaintext-only'>reply</div>", "", true),
    ("contenteditable upper case", "<div contenteditable='TRUE'>reply</div>", "", true),
    ("empty editor focused", "<div id=e contenteditable='true'><br></div>", "document.getElementById('e').focus()", false),
    ("whitespace editor", "<div contenteditable='true'> &nbsp;<br></div>", "", false),
    ("contenteditable=false", "<div contenteditable='false'>label</div>", "", false),
    ("typed textarea", "<textarea id=t></textarea>", "document.getElementById('t').value = 'reply'", true),
    ("edited prefilled textarea", "<textarea id=t>old bio</textarea>", "document.getElementById('t').value = 'new bio'", true),
    // React keeps defaultValue equal to value in controlled textareas, so the two cannot tell typed
    // text from prefilled text: both count as a draft.
    ("React controlled textarea", "<textarea id=t></textarea>", "const t = document.getElementById('t'); t.value = 'reply'; t.defaultValue = 'reply'", true),
    ("prefilled textarea", "<textarea>old bio</textarea>", "", true),
    ("read-only textarea", "<textarea id=t readonly></textarea>", "document.getElementById('t').value = 'link to copy'", false),
    ("disabled textarea", "<textarea id=t disabled></textarea>", "document.getElementById('t').value = 'x'", false),
    // A collapsed composer may still hold text. No idle page had a filled hidden editor (idle_probe_270101_v1).
    ("hidden editor", "<div style='display:none'><div contenteditable='true'>reply</div></div>", "", true),
    ("hidden textarea", "<textarea id=t style='display:none'></textarea>", "document.getElementById('t').value = 'reply'", true),
    ("search field", "<input type=search id=s>", "document.getElementById('s').value = 'query'", false),
    ("editor in shadow root", "<div id=h></div>", shadow + "r.innerHTML = \"<div contenteditable='true'>reply</div>\"", true),
    ("empty editor in shadow root", "<div id=h></div>", shadow + "r.innerHTML = \"<div contenteditable='true'></div>\"", false),
    ("editor in same-origin frame", "<iframe id=f></iframe>", "document.getElementById('f').contentDocument.body.innerHTML = \"<div contenteditable='true'>reply</div>\"", true),
    ("cross-origin frame", "<iframe src='data:text/html,<textarea>x</textarea>'></iframe>", "", false),
    ("draft after an empty editor", "<div contenteditable='true'></div><div contenteditable='true'>reply</div>", "", true),
]

@MainActor final class Runner: NSObject, WKNavigationDelegate {
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
    var i = 0, wrong = 0
    func next() {
        guard i < cases.count else {
            print("draft: \(wrong) of \(cases.count) pages misjudged")
            exit(wrong == 0 ? 0 : 1)
        }
        web.navigationDelegate = self
        web.loadHTMLString("<body>\(cases[i].html)</body>", baseURL: URL(string: "https://example.com"))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(cases[i].setup + ";0") { _, setupError in
            webView.evaluateJavaScript(AutoRefresh.probeScript) { result, error in
                let c = cases[self.i]
                let state = AutoRefresh.PageState.decode(result as? String)
                if setupError != nil || state?.draft != c.draft {
                    self.wrong += 1
                    print("  \(c.name): want \(c.draft), got \(result as? String ?? "\(String(describing: setupError ?? error))")")
                }
                self.i += 1
                self.next()
            }
        }
    }
}
setvbuf(stdout, nil, _IONBF, 0)
var keep: [AnyObject] = []  // delegates are weak
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let runner = Runner()
    let window = NSWindow(contentRect: runner.web.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = runner.web
    window.orderBack(nil)
    keep = [runner, window]
    runner.next()
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("timeout"); exit(2) }
app.run()
