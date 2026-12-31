// Created: 2027-01-01
// Purpose: Press the real Cmd-R in the built app and check every column: reload, loading, failure, update time, kept draft.
// Dependencies: build/OhMyTweetDeck.app (scripts/build-app.sh debug), clang, Accessibility permission for the terminal
// Test Status: exits 0 when every check passes
// Usage: d=$(mktemp -d) && swiftc testing/manual_refresh_test_270101_v1.swift -o $d/t && $d/t build/OhMyTweetDeck.app
// Runs a copy with its own bundle id, so the installed app's logins, layout and keychain are never read.
// Columns always load their own service, so a library put into the copy sends those loads to localhost. The copy takes the keyboard focus for about 80 seconds,
// and macOS may ask whether it may use the local network; the test passes without an answer.
import AppKit
import ApplicationServices
import Network

let testID = "dev.unohee.OhMyTweetDeck.refreshtest"
let home = FileManager.default.homeDirectoryForCurrentUser
let work = FileManager.default.temporaryDirectory.appending(path: "omt-refresh-\(UUID().uuidString)")
let copy = work.appending(path: "RefreshTest.app")
let names = ["plain", "draft", "slow", "broken"]
var failures = 0

func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok    \(what)" : "  FAIL  \(what)")
    if !ok { failures += 1 }
}
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@discardableResult func run(_ tool: String, _ arguments: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(filePath: tool)
    p.arguments = arguments
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

// MARK: Pages

var hits: [String: Int] = [:]
var isBroken = false
let listener = try NWListener(using: .tcp)
listener.newConnectionHandler = { connection in
    connection.start(queue: .main)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
        let name = String(path.dropFirst())
        guard names.contains(name) else { return connection.cancel() }
        hits[name, default: 0] += 1
        if name == "broken", isBroken { return connection.cancel() }
        let html = name == "draft" ? "<textarea style='width:100%;height:90vh'></textarea>" : name
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(html.utf8.count)\r\n\r\n"
        DispatchQueue.main.asyncAfter(deadline: .now() + (name == "slow" ? 3 : 0)) {
            connection.send(content: Data((head + html).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
listener.start(queue: .main)
while listener.port == nil || listener.port == 0 { spin(0.05) }

// MARK: Isolated copy

let support = home.appending(path: "Library/Application Support/\(testID)")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
try FileManager.default.copyItem(at: URL(filePath: CommandLine.arguments[1]), to: copy)
let plist = copy.appending(path: "Contents/Info.plist")
let info = NSMutableDictionary(contentsOf: plist)!
info["CFBundleIdentifier"] = testID
info["NSAppTransportSecurity"] = ["NSAllowsLocalNetworking": true]
info.removeObject(forKey: "SUFeedURL")
try info.write(to: plist)
precondition(run("/usr/bin/codesign", ["--force", "--sign", "-", copy.path]) == 0)
let hookSource = work.appending(path: "hook.m"), hook = work.appending(path: "hook.dylib")
try """
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
static id (*original)(id, SEL, NSURLRequest *);
static id toLocalhost(id web, SEL name, NSURLRequest *request) {
    NSString *address = [@"http://localhost:\(listener.port!.rawValue)" stringByAppendingString:request.URL.path];
    return original(web, name, [NSURLRequest requestWithURL:[NSURL URLWithString:address]]);
}
__attribute__((constructor)) static void install(void) {
    Method load = class_getInstanceMethod(WKWebView.class, @selector(loadRequest:));
    original = (void *)method_setImplementation(load, (IMP)toLocalhost);
}
""".write(to: hookSource, atomically: true, encoding: .utf8)
precondition(run("/usr/bin/clang", ["-dynamiclib", "-fobjc-arc", "-framework", "WebKit", "-framework", "Foundation",
                                   hookSource.path, "-o", hook.path]) == 0)
let columns = names.map { name in
    ["id": UUID().uuidString, "service": "x", "width": 380,
     "feed": ["title": name, "path": "/\(name)"]] as [String: Any]
}
try JSONSerialization.data(withJSONObject: columns).write(to: support.appending(path: "columns.json"))
run("/usr/bin/defaults", ["write", testID, "autoRefreshSeconds", "-int", "0"])

let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
configuration.environment = ["DYLD_INSERT_LIBRARIES": hook.path]
var launched: NSRunningApplication?
NSWorkspace.shared.openApplication(at: copy, configuration: configuration) { running, _ in
    DispatchQueue.main.async { launched = running }
}
for _ in 0..<100 where launched == nil { spin(0.1) }
guard let deck = launched else { fatalError("the app did not start") }

// MARK: Reading and driving the app

let axApp = AXUIElementCreateApplication(deck.processIdentifier)
func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value as? T : nil
}
func collect(_ element: AXUIElement, _ into: inout [AXUIElement], where matches: (String) -> Bool) {
    let role: String = attribute(element, kAXRoleAttribute) ?? ""
    if matches(role) { into.append(element) }
    if role == "AXWebArea" { return }
    for child in (attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { collect(child, &into, where: matches) }
}
func reloadButtons() -> [AXUIElement] {
    var buttons: [AXUIElement] = []
    collect(axApp, &buttons) { $0 == kAXButtonRole as String }
    return buttons.filter { attribute($0, kAXDescriptionAttribute) == "Reload" }
}
func states() -> [String] { reloadButtons().map { attribute($0, kAXValueAttribute) ?? "-" } }
func takeFocus() {
    AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != deck.processIdentifier { spin(0.1) }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == deck.processIdentifier else {
        print("the app is not in front (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") is): no key was sent"); finish(2)
    }
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.postToPid(deck.processIdentifier)
        spin(0.05)
    }
}
func pressCommandR() {
    takeFocus()
    key(15, .maskCommand)
}
func finish(_ status: Int32) -> Never {
    deck.terminate()
    for _ in 0..<100 where !deck.isTerminated { spin(0.1) }
    run("/usr/bin/security", ["delete-generic-password", "-s", testID])
    run("/usr/bin/defaults", ["delete", testID])
    for item in ["Application Support/\(testID)", "WebKit/\(testID)", "Caches/\(testID)", "HTTPStorages/\(testID)",
                 "HTTPStorages/\(testID).binarycookies", "Preferences/\(testID).plist"] {
        try? FileManager.default.moveItem(at: home.appending(path: "Library/\(item)"),
                                          to: work.appending(path: item.replacingOccurrences(of: "/", with: "-")))
    }
    exit(status)
}

// MARK: The test

for _ in 0..<150 where states().filter({ $0.hasPrefix("Reload · Updated") }).count < names.count { spin(0.1) }
print("after launch: \(states()) hits \(hits)")
check(names.allSatisfy { hits[$0] == 1 }, "every column loaded once")
if hits.isEmpty { finish(2) }
let before = states()
check(before.count == 4 && before.allSatisfy { $0.hasPrefix("Reload · Updated") }, "every header shows an update time")

takeFocus()
var areas: [AXUIElement] = []
collect(axApp, &areas) { $0 == "AXWebArea" }
var fields: [AXUIElement] = []
for area in areas {
    for child in (attribute(area, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { collect(child, &fields) { $0 == kAXTextAreaRole as String } }
}
if let field = fields.first {
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    spin(0.5)
    for code: CGKeyCode in [4, 34] { key(code) }
    spin(0.5)
    let typed: String = attribute(field, kAXValueAttribute) ?? ""
    check(!typed.isEmpty, "typed a draft into the page: \(typed)")
} else { check(false, "found the text field") }

let minute = Calendar.current.component(.minute, from: Date())
while Calendar.current.component(.minute, from: Date()) == minute { spin(0.5) }
isBroken = true
pressCommandR()
spin(1.2)
print("1 s after Cmd-R: \(states())")
check(states().count == 4 && states()[2] == "Loading…", "the slow column shows that it is loading")
spin(4)
let after = states()
print("5 s after Cmd-R: \(after) hits \(hits)")
// WebKit itself asks again a few times when a connection drops.
let brokenHits = hits["broken"] ?? 0
check(hits["plain"] == 2 && hits["slow"] == 2 && brokenHits >= 2 && hits["draft"] == 1, "Cmd-R reloaded every column except the one with the draft")
check(after[0].hasPrefix("Reload · Updated") && after[0] != before[0], "the update time moved on")
check(after[1].hasPrefix("Not refreshed: this column has unsent text"), "the draft column says why it was kept")
check(after[2] == after[0], "the slow column finished")
check(after[3].hasPrefix("Could not load. Click to retry"), "the failed column says so")

isBroken = false
AXUIElementPerformAction(reloadButtons()[1], kAXPressAction as CFString)
spin(2)
check(hits["draft"] == 2 && states()[1].hasPrefix("Reload · Updated"), "the column's own button reloads it anyway")
pressCommandR()
spin(5)
print("after the second Cmd-R: \(states()) hits \(hits)")
check(hits == ["plain": 3, "slow": 3, "broken": brokenHits + 1, "draft": 3], "Cmd-R reloaded all four columns")
check(states().allSatisfy { $0.hasPrefix("Reload · Updated") }, "the failed column recovered")
print("manual refresh: \(failures) checks failed")
finish(failures == 0 ? 0 : 1)
