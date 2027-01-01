import Foundation
import Security
import WebKit

/// Keeps the web logins across launches. WKWebView drops session cookies (no Expires) when the
/// app quits and can lose recent writes if the app exits before WebKit flushes to disk, which
/// makes X / Threads / Instagram ask to log in again every launch. This mirrors the cookies of
/// the shared data store into the Keychain (cookies are credentials: never a plain file) and
/// restores whatever is missing before the first page loads. Session cookies stay without a date:
/// with one, WebKit keeps the old value on disk after the site has renewed it.
@MainActor
final class CookieVault: NSObject, WKHTTPCookieStoreObserver {
    private let service: String
    private let account = "web.cookies"
    private let store: WKHTTPCookieStore
    private var saveTask: Task<Void, Never>?
    /// Saves run one after the other: one that reads while another puts the logins back would save half of them.
    private var lastSave: Task<Void, Never>?
    private var hasUnsavedChange = false
    private(set) var restored = false
    /// What the Keychain holds; nil when it refused to say, and then it is left alone.
    private var saved: [HTTPCookie]?
    /// Values the site renewed or logged out, and when that was saved. WebKit writes its own file about 2 s after a
    /// change, so these can come back from it.
    private var replaced: [String: Date] = [:]
    private static let replacedKey = "OhMyTweetDeckReplaced"
    /// Measured 2027-01-01 on macOS 26.5: every data store shares one network process. When it dies, the
    /// session cookies of all of them are gone, and sometimes the dated ones until the next launch, a read
    /// under way answers with no cookie at all, and the observer is never called again. An empty canary tells
    /// that this happened.
    private static let canary = WKWebsiteDataStore.nonPersistent()
    private var hasCanary = false

    /// Cookies for these hosts only; the deck never needs anything else persisted.
    private let hosts = ["x.com", "twitter.com", "threads.com", "threads.net", "instagram.com",
                         "youtube.com", "google.com",
                         "facebook.com", "meta.com", "cdninstagram.com"]

    init(service: String = Bundle.main.bundleIdentifier ?? "dev.unohee.OhMyTweetDeck") {
        self.store = WKWebsiteDataStore.default().httpCookieStore
        self.service = service
        super.init()
    }

    /// Re-adds saved cookies the store no longer has, then starts watching for changes.
    func restore() async {
        await restoreSaved()
        restored = true
        store.add(self)
        Task { [weak self] in
            await self?.plantCanary()
            while self != nil {
                try? await Task.sleep(for: .seconds(0.5), tolerance: .seconds(0.1))
                if await self?.networkProcessDied() == true { await self?.saveNow() }
            }
        }
    }

    /// A saved session cookie also replaces a dated one of the same name: that is the copy 0.2.0 left on disk.
    private func restoreSaved() async {
        (saved, replaced) = loadSnapshot()
        await putBack { $1 == nil || $0.expiresDate == nil && $1 != $0.value }
    }

    /// `isMissing` gets a saved cookie and the value the store holds for it.
    private func putBack(_ isMissing: (HTTPCookie, String?) -> Bool) async {
        for cookie in await store.allCookies() where replaced[Self.version(cookie)] != nil {
            await store.deleteCookie(cookie)
        }
        let held = Dictionary(await store.allCookies().map { (Self.identity($0), $0.value) }) { first, _ in first }
        for cookie in saved ?? [] where isMissing(cookie, held[Self.identity(cookie)]) && cookie.expiresDate.map({ $0 > Date() }) != false {
            await store.setCookie(cookie)
        }
    }

    private func plantCanary() async {
        await Self.canary.httpCookieStore.setCookie(
            HTTPCookie(properties: [.name: "alive", .value: "1", .domain: "canary.invalid", .path: "/"])!)
        hasCanary = true
    }

    private func networkProcessDied() async -> Bool {
        guard hasCanary else { return false }
        return await Self.canary.httpCookieStore.allCookies().isEmpty
    }

    /// Nil when WebKit's network process keeps dying.
    private func currentCookies() async -> [HTTPCookie]? {
        for _ in 0..<5 {
            let cookies = await store.allCookies()
            guard await networkProcessDied() else { return cookies }
            await plantCanary()
            store.remove(self)
            store.add(self)
            await putBack { $1 == nil }
        }
        return nil
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.scheduleSave() }
    }

    private func scheduleSave() {
        hasUnsavedChange = true
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            while self?.hasUnsavedChange == true {
                self?.hasUnsavedChange = false
                await self?.saveNow()
                try? await Task.sleep(for: .seconds(0.2))
            }
            self?.saveTask = nil
        }
    }

    /// Writes the current cookies immediately (also used on quit).
    func saveNow() async {
        let task = Task { [lastSave] in
            await lastSave?.value
            await save()
        }
        lastSave = task
        await task.value
    }

    private func save() async {
        guard restored else { return }  // never overwrite the backup with a not-yet-restored store
        guard saved != nil, let cookies = await currentCookies()?.filter(isDeckCookie) else { return }
        guard Self.fields(cookies) != saved.map(Self.fields) else { return }
        let current = Set(cookies.map(Self.version)), now = Date()
        var replaced = replaced.filter { now.timeIntervalSince($0.value) < 60 && !current.contains($0.key) }
        for cookie in saved ?? [] where !current.contains(Self.version(cookie)) { replaced[Self.version(cookie)] = now }
        let encoded = cookies.compactMap { cookie -> [String: Any]? in
            var props: [String: Any] = [:]
            for (key, value) in cookie.properties ?? [:] { props[key.rawValue] = value }
            props[HTTPCookiePropertyKey.expires.rawValue] = cookie.expiresDate?.timeIntervalSince1970
            return props
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: encoded + [[Self.replacedKey: replaced]], format: .binary, options: 0)
        else { return }
        if writeKeychain(data) { (saved, self.replaced) = (cookies, replaced) }
    }

    private func isDeckCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return hosts.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    private static func identity(_ cookie: HTTPCookie) -> String { "\(cookie.domain)|\(cookie.path)|\(cookie.name)" }
    private static func version(_ cookie: HTTPCookie) -> String { identity(cookie) + "=" + cookie.value }

    /// `HTTPCookie` calls two cookies equal that differ only in their expiry date.
    private static func fields(_ cookies: [HTTPCookie]) -> Set<NSDictionary> {
        Set(cookies.map { ($0.properties ?? [:]) as NSDictionary })
    }

    private func loadSnapshot() -> ([HTTPCookie]?, [String: Date]) {
        guard let data = readKeychain() else { return (nil, [:]) }
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return ([], [:]) }
        let cookies = list.compactMap { raw in
            var props: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in raw { props[HTTPCookiePropertyKey(key)] = value }
            if let ts = raw[HTTPCookiePropertyKey.expires.rawValue] as? Double {
                props[.expires] = Date(timeIntervalSince1970: ts)
            }
            return HTTPCookie(properties: props)
        }
        return (cookies, list.lazy.compactMap { $0[Self.replacedKey] as? [String: Date] }.first ?? [:])
    }

    // MARK: Keychain

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Empty when nothing was saved yet, nil when the Keychain refuses.
    private func readKeychain() -> Data? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &item) {
        case errSecSuccess: return item as? Data
        case errSecItemNotFound: return Data()
        default: return nil
        }
    }

    private func writeKeychain(_ data: Data) -> Bool {
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var q = baseQuery
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { cont in getAllCookies { cont.resume(returning: $0) } }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { cont in setCookie(cookie) { cont.resume() } }
    }

    func deleteCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { cont in delete(cookie) { cont.resume() } }
    }
}
