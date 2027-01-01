// Created: 2027-01-01
// Purpose: web logins across launches where .claude/probes/vault and crash do not look: after an update from 0.2.0, a log-out right after a renewal, no cookie left, and a network process of WebKit that died
// Dependencies: testing/run_model_probe.sh; a home folder and a throwaway keychain service per history, both removed at the end; no live site
// Test Status: prints k/N histories whose next launch shows what the web views held last
import Foundation
import OhMyTweetDeckCore
import Security
import WebKit

struct G: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }

let prefix = "dev.unohee.OhMyTweetDeck.modelprobe"

/// One cookie as the store reports it. `domain` keeps its leading dot: that is host-only vs domain.
struct Rec: Codable, Hashable {
    var name = "", value = "", domain = "", path = "/"
    var session = false, secure = true, httpOnly = false, sameSite = "", life: Double? = nil
    var id: String { "\(domain)|\(path)|\(name)" }
    var traits: [String] { ["\(secure)", "\(httpOnly)", sameSite.lowercased()] }
    /// Fixed far date, so no run depends on today; `life` is only for the cookie that must run out.
    var cookie: HTTPCookie {
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if secure { p[.secure] = "TRUE" }
        if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if !sameSite.isEmpty { p[.sameSitePolicy] = sameSite }
        if let life { p[.expires] = Date().addingTimeInterval(life) } else if !session { p[.expires] = Date(timeIntervalSince1970: 2_208_988_800) }
        return HTTPCookie(properties: p)!
    }
    init() {}
    init(_ c: HTTPCookie) {
        name = c.name; value = c.value; domain = c.domain; path = c.path
        session = c.expiresDate == nil; secure = c.isSecure; httpOnly = c.isHTTPOnly; sameSite = c.sameSitePolicy?.rawValue ?? ""
    }
}
enum End: String, Codable { case quit, quitEarly, kill, powerCut }  // powerCut: WebKit's network process goes at the same moment
struct Launch: Codable {
    var set: [Rec] = [], delete: [Rec] = []
    var old = false        // 0.2.0 runs, with its own vault
    var renew: [Rec] = []  // set first, 3 s before the rest
    var touch: [Rec] = []  // set after that
    var dies = false       // WebKit's network process dies after the changes
    var lives = 4.0        // how long after the changes it dies
    var drop: [Rec] = []   // deleted after that
    var byPage = false     // a page changes the cookies with document.cookie, not the app's side with the store
    var pause = 2.0        // how long after the death `drop` and `touch` follow
    var vault = true       // false: look at what WebKit itself kept
    var columns = true     // false: a deck with no web column, so no web view exists yet
    var settle = 0.0
    var end = End.quit
}
struct Seen: Codable { var after: [Rec], end: [Rec] }

// MARK: One launch (child process)

@MainActor func all() async -> [Rec] {
    let s = WKWebsiteDataStore.default().httpCookieStore
    let c: [HTTPCookie] = await withCheckedContinuation { k in s.getAllCookies { k.resume(returning: $0) } }
    return c.map(Rec.init).sorted { $0.id < $1.id }
}
var web: [WKWebView] = []
func watchdog(_ what: String) -> DispatchWorkItem {
    let w = DispatchWorkItem { fputs("the keychain step \"\(what)\" took over 20 s\n", stderr); _exit(3) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: w); return w
}
/// Preferences ignore CFFIXED_USER_HOME: without this every history would share one file in the person's real home.
func ownDefaults() {
    let mine = UserDefaults(suiteName: URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent().appendingPathComponent("defaults").path)!
    let get: @convention(block) (AnyObject) -> UserDefaults = { _ in mine }
    method_setImplementation(class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard))!, imp_implementationWithBlock(get))
    guard UserDefaults.standard === mine else { _exit(5) }
}
/// The app's vault takes its keychain service from the bundle id, so the model is made while the id reads as this history's.
@MainActor func makeModel(_ service: String) -> AppModel {
    let m = class_getInstanceMethod(Bundle.self, #selector(getter: Bundle.bundleIdentifier))!
    let id: @convention(block) (Bundle) -> NSString? = { _ in service as NSString }
    let real = method_setImplementation(m, imp_implementationWithBlock(id)); defer { method_setImplementation(m, real) }
    guard Bundle.main.bundleIdentifier == service else { _exit(4) }
    return AppModel(credentials: InMemoryCredentialStore([:]))
}
@MainActor func killNetworkProcess() {
    let pid = (WKWebsiteDataStore.default().value(forKey: "_networkProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    guard pid > 0, kill(pid, SIGKILL) == 0 else { _exit(6) }
}
@MainActor func child(_ l: Launch, _ service: String) async {
    let s = WKWebsiteDataStore.default().httpCookieStore
    // The app's order: the model starts the pool's restore task, SwiftUI makes the columns' web views, then the task runs.
    // The pool is never asked for a column, so nothing is loaded.
    func view() { web.append(WKWebView(frame: .zero, configuration: WebViewPool.makeConfiguration())) }
    let model = l.vault && !l.old ? makeModel(service) : nil
    let old = l.old ? Vault020(service: service) : nil
    if let old { await old.restore() }
    if l.columns { view() }
    if let model, l.end != .quitEarly {
        let w = watchdog("restore"); while !model.pool.vault.restored { try? await Task.sleep(for: .milliseconds(5)) }; w.cancel()
    }
    if l.columns || !l.set.isEmpty || !l.delete.isEmpty, web.isEmpty { view() }
    let after = l.columns || !web.isEmpty ? await all() : []
    func write(_ r: Rec, _ value: String, _ age: String) async {
        let text = "\(r.name)=\(value); domain=\(r.domain.trimmingCharacters(in: ["."])); path=\(r.path)\(age)\(r.secure ? "; secure" : "")\(r.sameSite.isEmpty ? "" : "; samesite=\(r.sameSite)")"
        _ = try? await web[0].callAsyncJavaScript("document.cookie = text", arguments: ["text": text], in: nil, contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(100))  // the page's process tells the network process
    }
    func put(_ r: Rec) async {
        if l.byPage { return await write(r, r.value, r.session ? "" : "; expires=Fri, 30 Dec 2033 00:00:00 GMT") }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in s.setCookie(r.cookie) { k.resume() } }
    }
    func drop(_ r: Rec) async {
        if l.byPage { return await write(r, "", "; max-age=0") }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in s.delete(r.cookie) { k.resume() } }
    }
    if l.byPage {
        web[0].loadSimulatedRequest(URLRequest(url: URL(string: "https://www.threads.com/")!), responseHTML: "<title>page</title>")
        while web[0].isLoading || web[0].title != "page" { try? await Task.sleep(for: .milliseconds(20)) }
    }
    for r in l.renew { await put(r) }
    if !l.renew.isEmpty { try? await Task.sleep(for: .seconds(3)) }
    for r in l.delete { await drop(r) }
    for r in l.set { await put(r) }
    let end = l.set.isEmpty && l.delete.isEmpty ? after : await all()
    if l.dies {
        try? await Task.sleep(for: .seconds(l.lives))
        killNetworkProcess()
        try? await Task.sleep(for: .seconds(l.pause))
        for r in l.drop { await drop(r) }
        for r in l.touch {
            await put(r)
            // WebKit itself loses a page's first write after the death, with and without the vault: the site sets it again.
            for _ in 0..<5 where l.byPage {
                if await all().contains(where: { $0.id == r.id && $0.value == r.value }) { break }
                await put(r)
            }
        }
    }
    if l.settle > 0 { try? await Task.sleep(for: .seconds(l.settle)) }
    FileHandle.standardOutput.write(try! JSONEncoder().encode(Seen(after: after, end: end)))
    if l.end == .powerCut { killNetworkProcess() }
    if l.end == .kill || l.end == .powerCut { kill(getpid(), SIGKILL) }
    await old?.saveNow()
    // What the app does on quit: the hook the model set for its delegate, then it terminates.
    if model != nil { let w = watchdog("save"); await AppDelegate.flushOnQuit?(); w.cancel() }
    exit(0)
}

// MARK: The vault of 0.2.0, as released

@MainActor
final class Vault020: NSObject, WKHTTPCookieStoreObserver {
    private let service: String
    private let account = "web.cookies"
    private let store: WKHTTPCookieStore
    private var saveTask: Task<Void, Never>?
    private(set) var restored = false

    /// Cookies for these hosts only; the deck never needs anything else persisted.
    private let hosts = ["x.com", "twitter.com", "threads.com", "threads.net", "instagram.com",
                         "youtube.com", "google.com",
                         "facebook.com", "meta.com", "cdninstagram.com"]
    private let sessionLifetime: TimeInterval = 60 * 60 * 24 * 365

    init(service: String = Bundle.main.bundleIdentifier ?? "dev.unohee.OhMyTweetDeck") {
        self.store = WKWebsiteDataStore.default().httpCookieStore
        self.service = service
        super.init()
    }

    /// Re-adds saved cookies the store no longer has, then starts watching for changes.
    func restore() async {
        let current = await store.allCookies()
        let have = Set(current.map(Self.identity))
        for cookie in loadSnapshot() where !have.contains(Self.identity(cookie)) {
            if let exp = cookie.expiresDate, exp < Date() { continue }
            await store.setCookie(cookie)
        }
        restored = true
        store.add(self)
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.scheduleSave() }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    /// Writes the current cookies immediately (also used on quit).
    func saveNow() async {
        guard restored else { return }  // never overwrite the backup with a not-yet-restored store
        let cookies = await store.allCookies().filter(isDeckCookie)
        guard !cookies.isEmpty else { return }
        let encoded = cookies.compactMap { cookie -> [String: Any]? in
            var props: [String: Any] = [:]
            for (key, value) in cookie.properties ?? [:] { props[key.rawValue] = value }
            props[HTTPCookiePropertyKey.expires.rawValue] =
                (cookie.expiresDate ?? Date().addingTimeInterval(sessionLifetime)).timeIntervalSince1970
            props.removeValue(forKey: HTTPCookiePropertyKey.discard.rawValue)
            return props
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: encoded, format: .binary, options: 0)
        else { return }
        writeKeychain(data)
    }

    private func isDeckCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return hosts.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    private static func identity(_ cookie: HTTPCookie) -> String { "\(cookie.domain)|\(cookie.path)|\(cookie.name)" }

    private func loadSnapshot() -> [HTTPCookie] {
        guard let data = readKeychain(),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return [] }
        return list.compactMap { raw in
            var props: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in raw { props[HTTPCookiePropertyKey(key)] = value }
            if let ts = raw[HTTPCookiePropertyKey.expires.rawValue] as? Double {
                props[.expires] = Date(timeIntervalSince1970: ts)
            }
            return HTTPCookie(properties: props)
        }
    }

    // MARK: Keychain

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func readKeychain() -> Data? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private func writeKeychain(_ data: Data) {
        let update = [kSecValueData as String: data]
        if SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var q = baseQuery
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}


private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { cont in getAllCookies { cont.resume(returning: $0) } }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { cont in setCookie(cookie) { cont.resume() } }
    }
}

// MARK: Parent

let run = "\(prefix).\(getpid())"
let root = FileManager.default.temporaryDirectory.appendingPathComponent("omt-logins-\(UUID().uuidString)")
let lock = NSLock()
var services: Set<String> = []
func wipe(_ service: String) {
    precondition(service.hasPrefix(prefix + "."))
    let q = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary
    for _ in 0..<5 where SecItemDelete(q) != errSecSuccess { break }
}
var children: Set<Process> = []
func cleanUp() {
    lock.lock(); let s = services, c = children; stopping = true; lock.unlock()
    c.forEach { kill($0.processIdentifier, SIGKILL) }; if !c.isEmpty { Thread.sleep(forTimeInterval: 0.3) }
    s.forEach(wipe)
}
var stopping = false
func broken(_ why: String) -> Never { cleanUp(); print("login_histories_probe: the harness did not work: \(why)"); _exit(2) }

/// One person's Mac: its own home folder (so its own WebKit store) and its own keychain service.
final class Mac {
    let service: String
    private(set) var home: URL
    private var homes = 0
    private let base: URL
    init(_ n: Int) {
        service = "\(run).\(n)"; base = root.appendingPathComponent("\(n)"); home = base
        lock.lock(); services.insert(service); lock.unlock(); newHome()
    }
    func newHome() { homes += 1; home = base.appendingPathComponent("home\(homes)"); try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true) }
    var file: URL { home.appendingPathComponent("Library/HTTPStorages/\(prefix).binarycookies") }

    func launch(_ l: Launch) -> Seen {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = ["launch", service, String(decoding: try! JSONEncoder().encode(l), as: UTF8.self)]
        var env = ProcessInfo.processInfo.environment; env["CFFIXED_USER_HOME"] = home.path; p.environment = env
        p.standardOutput = out
        lock.lock()
        if stopping { lock.unlock(); while true { sleep(1) } }
        do { try p.run() } catch { lock.unlock(); broken("no child: \(error)") }
        children.insert(p); lock.unlock()
        let guardTimer = DispatchWorkItem { kill(p.processIdentifier, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: guardTimer)
        let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); guardTimer.cancel()
        lock.lock(); children.remove(p); let stop = stopping; lock.unlock(); if stop { while true { sleep(1) } }
        guard let seen = try? JSONDecoder().decode(Seen.self, from: data), l.end == .kill || l.end == .powerCut || p.terminationStatus == 0 else { broken("a launch ended with \(p.terminationStatus)") }
        Thread.sleep(forTimeInterval: 0.25)  // nobody reopens an app faster; WebKit's own process writes its file meanwhile
        return seen
    }
}

// MARK: Seeded jars

let sites: [(host: String, login: [String], device: [String])] = [
    ("x.com", ["auth_token", "ct0", "twid", "kdt"], ["guest_id", "personalization_id"]),
    ("threads.com", ["sessionid", "ds_user_id", "rur"], ["csrftoken", "mid", "ig_did"]),
    ("instagram.com", ["sessionid", "ds_user_id", "rur"], ["csrftoken", "mid", "ig_did"]),
    ("youtube.com", ["SID", "HSID", "LOGIN_INFO", "__Secure-1PSID"], ["VISITOR_INFO1_LIVE", "PREF"]),
]
let foreignHosts = ["notx.com", "x.com.evil.example", "fake-threads.com", "instagram.com.co", "myyoutube.com", "doubleclick.net", "tracker.example", "x.co"]
func token(_ g: inout G) -> String {
    let a = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789%-_.:/=+&|!~*'()")
    return String((0..<[8, 40, 160, 900].randomElement(using: &g)!).map { _ in a.randomElement(using: &g)! })
}
func make(_ name: String, _ host: String, session: Bool, _ g: inout G) -> Rec {
    var r = Rec(); r.name = name; r.value = token(&g); r.session = session
    r.domain = [".\(host)", ".\(host)", host, "www.\(host)"].randomElement(using: &g)!
    if r.domain == "www.x.com" { r.domain = "x.com" }
    r.path = Int.random(in: 0..<6, using: &g) == 0 ? "/i" : "/"
    r.secure = name.hasPrefix("__Secure-") || Int.random(in: 0..<5, using: &g) > 0
    r.httpOnly = Bool.random(using: &g); r.sameSite = ["", "lax", "strict"].randomElement(using: &g)!
    return r
}
/// `session`: nil mixes cookies with and without an expiry date.
func login(_ i: Int, session: Bool? = nil, _ g: inout G) -> [Rec] {
    var out = sites[i].login.map { n in make(n, sites[i].host, session: session ?? Bool.random(using: &g), &g) }
    if Int.random(in: 0..<3, using: &g) == 0 { var twin = out[0]; twin.path = twin.path == "/" ? "/settings" : "/"; twin.value = token(&g); out.append(twin) }
    if Int.random(in: 0..<3, using: &g) == 0 { var twin = out[1]; twin.domain = twin.domain.hasPrefix(".") ? sites[i].host : ".\(sites[i].host)"; twin.value = token(&g); out.append(twin) }
    return out
}
func device(_ i: Int, _ g: inout G) -> [Rec] { sites[i].device.map { make($0, sites[i].host, session: false, &g) } }
func pick(_ n: ClosedRange<Int>, _ g: inout G) -> [Int] { Array(Array(0..<4).shuffled(using: &g).prefix(Int.random(in: n, using: &g))) }
/// Logging in as somebody else, or a site renewing its tokens: same cookies, new values.
func renewed(_ r: [Rec], _ g: inout G) -> [Rec] { r.map { var c = $0; c.value = token(&g); return c } }

// MARK: The oracle

/// What the next launch shows against what the web views held when the app last closed.
func judge(_ was: [Rec], _ now: [Rec], older: [Rec] = []) -> [String] {
    let w = Dictionary(uniqueKeysWithValues: was.map { ($0.id, $0) }), n = Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0) })
    var out: [String] = []
    for r in was {
        guard let x = n[r.id] else { out.append("lost \(r.id)"); continue }
        if x.value != r.value { out.append(older.contains { $0.id == r.id && $0.value == x.value } ? "old value back in \(r.id)" : "altered value of \(r.id)") }
        else if x.traits != r.traits { out.append("altered flags of \(r.id): \(r.traits) -> \(x.traits)") }
    }
    for x in now where w[x.id] == nil { out.append("logged out, yet back: \(x.id)") }
    return out
}
func need(_ ok: Bool, _ why: @autoclosure () -> String) { if !ok { broken(why()) } }
func holds(_ s: Seen, _ r: [Rec]) { for x in r { need(s.end.contains { $0.id == x.id && $0.value == x.value }, "WebKit did not take the seeded cookie \(x.id)") } }

typealias Story = (Mac, inout G) -> [String]
/// A login that a page of www.threads.com can set itself.
func pageLogin(session: Bool?, _ g: inout G) -> [Rec] {
    sites[1].login.map { var r = make($0, "threads.com", session: session ?? Bool.random(using: &g), &g); r.domain = ".threads.com"; r.httpOnly = false; return r }
}
/// Two launches of 0.2.0: its second one brings cookies without a date back with one.
func from020(_ m: Mac, _ jar: [Rec]) -> Seen { _ = m.launch(Launch(set: jar, old: true)); return m.launch(Launch(old: true)) }
let stories: [(name: String, seed: Int, count: Int, run: Story)] = [
    ("updated from 0.2.0, nothing changed", 40, 6, { m, g in
        let jar = pick(2...4, &g).flatMap { login($0, &g) }, a = from020(m, jar)
        return judge(a.end, m.launch(Launch()).after) + judge(a.end, m.launch(Launch()).after)
    }),
    ("updated from 0.2.0, tokens renewed (no date), quit", 41, 6, { m, g in
        let jar = pick(1...3, &g).flatMap { login($0, session: true, &g) }, a = from020(m, jar), new = renewed(jar, &g)
        let b = m.launch(Launch(set: new)); holds(b, new)
        return judge(b.end, m.launch(Launch()).after, older: a.end)
    }),
    ("updated from 0.2.0, tokens renewed (no date), crash 1 s later", 42, 6, { m, g in
        let jar = pick(1...3, &g).flatMap { login($0, session: true, &g) }, a = from020(m, jar), new = renewed(jar, &g)
        let b = m.launch(Launch(set: new, settle: 1, end: .kill)); holds(b, new)
        return judge(b.end, m.launch(Launch()).after, older: a.end)
    }),
    ("updated from 0.2.0, tokens renewed (no date), logged out, quit", 43, 6, { m, g in
        let who = pick(2...4, &g), jars = who.map { login($0, session: true, &g) }; _ = from020(m, jars.flatMap { $0 })
        let b = m.launch(Launch(delete: jars[0], renew: renewed(jars[0], &g)))
        return judge(b.end, m.launch(Launch()).after)
    }),
    ("renewed (no date), logged out, crash 1 s later", 44, 6, { m, g in
        let who = pick(2...4, &g), jars = who.map { login($0, session: true, &g) }; _ = m.launch(Launch(set: jars.flatMap { $0 })); _ = m.launch(Launch())
        let b = m.launch(Launch(delete: jars[0], renew: renewed(jars[0], &g), settle: 1, end: .kill))
        return judge(b.end, m.launch(Launch()).after)
    }),
    ("logged out with no cookie left, quit", 45, 6, { m, g in
        let jar = pick(1...4, &g).flatMap { login($0, &g) }; _ = m.launch(Launch(set: jar)); _ = m.launch(Launch())
        let b = m.launch(Launch(delete: jar)); need(b.end.isEmpty, "cookies are left")
        return judge(b.end, m.launch(Launch()).after)
    }),
    ("the network process dies, quit", 46, 6, { m, g in
        let jar = pick(1...4, &g).flatMap { login($0, &g) }
        let a = m.launch(Launch(set: jar, dies: true, settle: 3)); holds(a, jar)
        return judge(a.end, m.launch(Launch()).after)
    }),
    ("the network process dies after a relaunch, the site sets a cookie, quit", 47, 6, { m, g in
        let who = pick(1...4, &g), jar = who.flatMap { login($0, &g) }, dev = device(who[0], &g)
        _ = m.launch(Launch(set: jar)); let a = m.launch(Launch(touch: dev, dies: true, settle: 3))
        return judge(a.end + dev, m.launch(Launch()).after)
    }),
    ("the network process dies, the site sets a cookie, crash 1 s later", 48, 6, { m, g in
        let who = pick(1...4, &g), jar = who.flatMap { login($0, session: true, &g) }, dev = device(who[0], &g)
        _ = m.launch(Launch(set: jar)); let a = m.launch(Launch(touch: dev, dies: true, settle: 1, end: .kill))
        return judge(a.end + dev, m.launch(Launch()).after)
    }),
    ("the network process dies, log out of a dated login, quit", 49, 6, { m, g in
        let who = pick(2...4, &g), jars = who.map { login($0, session: $0 == who[0] ? false : nil, &g) }; _ = m.launch(Launch(set: jars.flatMap { $0 }))
        let a = m.launch(Launch(dies: true, drop: jars[0], settle: 1))
        return judge(a.end.filter { r in !jars[0].contains { $0.id == r.id } }, m.launch(Launch()).after)
    }),
    ("the network process dies, tokens renewed (no date) later, crash 1 s after", 50, 6, { m, g in
        let jar = pick(1...3, &g).flatMap { login($0, session: true, &g) }, new = renewed(jar, &g)
        _ = m.launch(Launch(set: jar)); let a = m.launch(Launch(touch: new, dies: true, settle: 1, end: .kill))
        return judge(new, m.launch(Launch()).after, older: a.end)
    }),
    ("the Keychain refuses to give the saved logins: they are not overwritten", 51, 3, { m, g in
        let mine = ["-s", m.service, "-a", "web.cookies"]
        func security(_ a: [String]) -> String {
            let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security"); p.arguments = a; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try! p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self)
        }
        // Only the `security` tool may read this item.
        _ = security(["add-generic-password"] + mine + ["-w", "kept", "-T", "/usr/bin/security"])
        // Its attributes only: asking for the secret of an item that the app has taken over opens a password window.
        let changed = { security(["find-generic-password"] + mine).split(separator: "\n").first { $0.contains("\"mdat\"") } }, before = changed()
        need(before != nil, "no item of its own"); Thread.sleep(forTimeInterval: 1.1)
        _ = m.launch(Launch(set: login(0, &g)))
        defer { _ = security(["delete-generic-password"] + mine) }
        return changed() == before ? [] : ["the saved logins were overwritten"]
    }),
    ("a page logs in and renews its token (no date), crash 1 s later", 60, 6, { m, g in
        let jar = pageLogin(session: true, &g), new = renewed(jar, &g)
        let a = m.launch(Launch(set: jar, byPage: true)); holds(a, jar)
        let b = m.launch(Launch(set: new, byPage: true, settle: 1, end: .kill)); holds(b, new)
        return judge(b.end, m.launch(Launch()).after, older: a.end)
    }),
    ("a page logs out, crash 1 s later", 61, 6, { m, g in
        let jar = pageLogin(session: nil, &g), other = login(0, &g)
        _ = m.launch(Launch(set: other)); let a = m.launch(Launch(set: jar, byPage: true)); holds(a, jar)
        let b = m.launch(Launch(delete: jar, byPage: true, settle: 1, end: .kill))
        need(!b.end.contains { r in jar.contains { $0.id == r.id } }, "the page did not log out")
        return judge(b.end, m.launch(Launch()).after)
    }),
    ("the network process dies, crash while the logins are put back", 64, 16, { m, g in
        let jar = (0..<4).flatMap { login($0, session: true, &g) }
        _ = m.launch(Launch(set: jar)); let a = m.launch(Launch(dies: true, pause: 0.02 + Double.random(in: 0..<0.8, using: &g), end: .kill)); holds(a, jar)
        return judge(jar, m.launch(Launch()).after)
    }),
    ("the network process dies, a page renews its token (no date) later, crash 1 s after", 62, 6, { m, g in
        let jar = pageLogin(session: true, &g), new = renewed(jar, &g)
        _ = m.launch(Launch(set: jar, byPage: true)); let a = m.launch(Launch(touch: new, dies: true, byPage: true, settle: 1, end: .kill))
        return judge(new, m.launch(Launch()).after, older: a.end)
    }),
    ("the network process dies, a page renews its token (no date) at once, crash 1 s after", 63, 6, { m, g in
        let jar = pageLogin(session: true, &g), new = renewed(jar, &g)
        _ = m.launch(Launch(set: jar, byPage: true)); let a = m.launch(Launch(touch: new, dies: true, byPage: true, pause: 0.3, settle: 1, end: .kill))
        return judge(new, m.launch(Launch()).after, older: a.end)
    }),
    ("a dated login is renewed, power cut 1 s later", 70, 6, { m, g in
        let jar = pick(1...3, &g).flatMap { login($0, session: false, &g) }, new = renewed(jar, &g)
        let a = m.launch(Launch(set: jar)), b = m.launch(Launch(set: new, settle: 1, end: .powerCut)); holds(b, new)
        return judge(b.end, m.launch(Launch()).after, older: a.end)
    }),
    ("log out of a dated login, power cut 1 s later", 71, 6, { m, g in
        let who = pick(2...4, &g), jars = who.map { login($0, session: $0 == who[0] ? false : nil, &g) }; _ = m.launch(Launch(set: jars.flatMap { $0 }))
        let b = m.launch(Launch(delete: jars[0], settle: 1, end: .powerCut))
        return judge(b.end, m.launch(Launch()).after)
    }),
    ("a dated login is renewed, the network process dies 1 s later, quit", 72, 6, { m, g in
        let jar = pick(1...3, &g).flatMap { login($0, session: false, &g) }, new = renewed(jar, &g)
        let a = m.launch(Launch(set: jar)), b = m.launch(Launch(set: new, dies: true, lives: 1)); holds(b, new)
        return judge(b.end, m.launch(Launch()).after, older: a.end)
    }),
    ("log out of a dated login, the network process dies 1 s later, quit", 73, 6, { m, g in
        let who = pick(2...4, &g), jars = who.map { login($0, session: $0 == who[0] ? false : nil, &g) }; _ = m.launch(Launch(set: jars.flatMap { $0 }))
        let b = m.launch(Launch(delete: jars[0], dies: true, lives: 1))
        return judge(b.end, m.launch(Launch()).after)
    }),
]
let t00 = Date()
func main() {
    need(Bundle.main.bundleIdentifier == prefix, "bundle id \(Bundle.main.bundleIdentifier ?? "none")")
    need(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil && NSHomeDirectory() == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], "not its own home")
    // Keychain round trip first: a locked keychain would look like lost logins.
    let check = Mac(0), w = watchdog("preflight")
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: check.service, kSecAttrAccount as String: "check"]
    var add = q; add[kSecValueData as String] = Data("ok".utf8); var get = q; get[kSecReturnData as String] = true; var got: CFTypeRef?
    let s1 = SecItemAdd(add as CFDictionary, nil), s2 = SecItemCopyMatching(get as CFDictionary, &got); wipe(check.service); w.cancel()
    need(s1 == errSecSuccess && s2 == errSecSuccess && got as? Data == Data("ok".utf8), "no usable keychain (\(s1), \(s2))")
    // WebKit alone keeps dated cookies and drops session ones; else "relaunch" means nothing here.
    var g0 = G(s: 1); let d = login(0, session: false, &g0), e = login(1, session: true, &g0)
    _ = check.launch(Launch(set: d + e, vault: false)); let kept = Set(check.launch(Launch(vault: false)).after.map(\.id))
    need(kept == Set(d.map(\.id)), "WebKit kept \(kept.count) cookies, expected \(d.count)")

    var jobs: [(Int, Int)] = []
    for (c, s) in stories.enumerated() { for i in 0..<s.count { jobs.append((c, i)) } }
    var results = [[[String]]](repeating: [], count: stories.count)
    for (c, s) in stories.enumerated() { results[c] = .init(repeating: [], count: s.count) }
    DispatchQueue.concurrentPerform(iterations: jobs.count) { j in
        let (c, i) = jobs[j]; var g = G(s: UInt64(27_000 + stories[c].seed * 1000 + i)); let m = Mac(j + 1)
        let t = Date(); let r = stories[c].run(m, &g); wipe(m.service)
        if ProcessInfo.processInfo.environment["VT"] != nil { fputs("\(c) \(i) \(Date().timeIntervalSince(t)) at \(Date().timeIntervalSince(t00))\n", stderr) }
        lock.lock(); results[c][i] = r; lock.unlock()
    }
    var shown = 0, bad = 0
    for (c, s) in stories.enumerated() {
        for (i, r) in results[c].enumerated().filter({ !$0.element.isEmpty }).prefix(2) where shown < 8 {
            shown += 1; print("  \(s.name) #\(i): \(r[0])\(r.count > 1 ? " (+\(r.count - 1))" : "")")
        }
    }
    for (c, s) in stories.enumerated() { let k = results[c].filter { !$0.isEmpty }.count; bad += k; print("  \(k) of \(s.count)  \(s.name)") }
    cleanUp()
    print("login_histories_probe: \(jobs.count - bad)/\(jobs.count)"); exit(bad == 0 ? 0 : 1)
}

setvbuf(stdout, nil, _IONBF, 0)
SecKeychainSetUserInteractionAllowed(false)  // never raise a keychain prompt; a refusal ends in exit 2
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "launch" {
    let service = CommandLine.arguments[2]; precondition(service.hasPrefix(prefix + "."))
    let l = try! JSONDecoder().decode(Launch.self, from: Data(CommandLine.arguments[3].utf8))
    ownDefaults()
    Task { @MainActor in await child(l, service) }
    RunLoop.main.run()
}
signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
let stops = [SIGINT, SIGTERM].map { n -> DispatchSourceSignal in let s = DispatchSource.makeSignalSource(signal: n, queue: .global()); s.setEventHandler { broken("stopped") }; s.resume(); return s }
DispatchQueue.global().asyncAfter(deadline: .now() + 240) { broken("over 240 s") }
main()
