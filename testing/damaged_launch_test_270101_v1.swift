// Created: 2027-01-01
// Purpose: Start the built app on a damaged columns.json, read the headers, move a column, check what was saved.
// Dependencies: build/OhMyTweetDeck.app (scripts/build-app.sh debug), Accessibility permission for the terminal
// Test Status: exits 0 when every check passes
// Usage: d=$(mktemp -d) && swiftc testing/damaged_launch_test_270101_v1.swift -o $d/t && $d/t build/OhMyTweetDeck.app
// Runs a copy with its own bundle id, logged out, in the background; the installed app's files are never touched.
import AppKit
import ApplicationServices

let testID = "dev.unohee.OhMyTweetDeck.launchtest"
let home = FileManager.default.homeDirectoryForCurrentUser
let work = FileManager.default.temporaryDirectory.appending(path: "omt-launch-\(UUID().uuidString)")
let copy = work.appending(path: "LaunchTest.app")
let support = home.appending(path: "Library/Application Support/\(testID)")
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

let damaged = Data("""
[{"id":"11111111-1111-4111-8111-111111111111","service":"x","feed":{"title":"Crash path","path":"/a:b[%zz ://"},"width":380},
 {"id":"22222222-2222-4222-8222-222222222222","service":"bluesky","feed":{"title":"Newer service","path":"/"},"width":380},
 {"id":"33333333-3333-4333-8333-333333333333","service":"threads","feed":{"title":"Other host","path":"//example.com:x/"},"width":"wide"},
 {"id":"44444444-4444-4444-8444-444444444444","service":"youtube","feed":{"title":"Pasted","path":"/https://youtu.be/dQw4w9WgXcQ"},"width":380},
 {"id":"55555555-5555-4555-8555-555555555555","service":"instagram","feed":{"title":"Cut o
""".utf8)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
try damaged.write(to: support.appending(path: "columns.json"))
try FileManager.default.copyItem(at: URL(filePath: CommandLine.arguments[1]), to: copy)
let plist = copy.appending(path: "Contents/Info.plist")
let info = NSMutableDictionary(contentsOf: plist)!
info["CFBundleIdentifier"] = testID
info.removeObject(forKey: "SUFeedURL")
try info.write(to: plist)
precondition(run("/usr/bin/codesign", ["--force", "--sign", "-", copy.path]) == 0)

let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
configuration.activates = false
var launched: NSRunningApplication?
NSWorkspace.shared.openApplication(at: copy, configuration: configuration) { running, _ in
    DispatchQueue.main.async { launched = running }
}
for _ in 0..<100 where launched == nil { spin(0.1) }
guard let deck = launched else { fatalError("the app did not start") }

let axApp = AXUIElementCreateApplication(deck.processIdentifier)
func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value as? T : nil
}
func elements(_ root: AXUIElement) -> [AXUIElement] {
    if attribute(root, kAXRoleAttribute) == "AXWebArea" { return [] }
    return [root] + ((attribute(root, kAXChildrenAttribute) as [AXUIElement]?) ?? []).flatMap(elements)
}
func label(_ e: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(e, $0) as String? }.first { !$0.isEmpty } ?? ""
}
let titles = ["Crash path", "Newer service", "Other host", "Pasted", "Cut o"]
func headers() -> [String] {
    elements(axApp).filter { attribute($0, kAXRoleAttribute) == kAXStaticTextRole as String }.map(label).filter(titles.contains)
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

spin(10)
check(!deck.isTerminated, "still running after 10 seconds")
if deck.isTerminated { finish(1) }
print("  headers: \(headers())")
check(headers() == ["Crash path", "Other host", "Pasted"], "every readable column is shown, in order")
let file = support.appending(path: "columns.json"), original = support.appending(path: "columns.original-1.json")
check((try? Data(contentsOf: file)) == damaged && !FileManager.default.fileExists(atPath: original.path), "starting changes no file")

let menus = elements(axApp).filter { attribute($0, kAXRoleAttribute) == kAXMenuButtonRole as String }
var moved = false
for menu in menus where !moved {
    AXUIElementPerformAction(menu, kAXPressAction as CFString)
    spin(1)
    if let item = elements(axApp).first(where: { attribute($0, kAXRoleAttribute) == kAXMenuItemRole as String && label($0) == "Move right" }) {
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        moved = true
        spin(1)
    } else {
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    }
}
print("  headers: \(headers())")
check(headers() == ["Other host", "Crash path", "Pasted"], "moving the first column right works")
check((try? Data(contentsOf: original)) == damaged, "the original is kept byte for byte")
let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [[String: Any]] ?? []
check(saved.count == 3, "the saved deck is whole again")
print("damaged launch: \(failures) checks failed")
finish(failures == 0 ? 0 : 1)
