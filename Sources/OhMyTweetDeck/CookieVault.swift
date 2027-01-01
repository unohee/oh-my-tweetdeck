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
    private var hasUnsavedChange = false
    private(set) var restored = false
    /// What the Keychain holds; nil when it refused to say, and then it is left alone.
    private var saved: [HTTPCookie]?
    /// Measured 2027-01-01 on macOS 26.5: every data store shares one network process. When it dies, the
    /// session cookies of all of them are gone, the read under way answers with no cookie at all, and the
    /// observer is never called again. An empty canary tells that this happened.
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
        Task { await plantCanary() }
    }

    private func restoreSaved() async {
        saved = loadSnapshot()
        let held = Dictionary(grouping: await store.allCookies(), by: Self.identity).compactMapValues(\.first)
        for cookie in saved ?? [] {
            if let expiry = cookie.expiresDate {
                if expiry < Date() || held[Self.identity(cookie)] != nil { continue }
            } else if held[Self.identity(cookie)]?.value == cookie.value { continue }
            await store.setCookie(cookie)
        }
    }

    private func plantCanary() async {
        await Self.canary.httpCookieStore.setCookie(
            HTTPCookie(properties: [.name: "alive", .value: "1", .domain: "canary.invalid", .path: "/"])!)
        hasCanary = true
    }

    /// Nil when WebKit's network process keeps dying.
    private func currentCookies() async -> [HTTPCookie]? {
        for _ in 0..<5 {
            let cookies = await store.allCookies()
            guard hasCanary, await Self.canary.httpCookieStore.allCookies().isEmpty else { return cookies }
            await plantCanary()
            store.remove(self)
            store.add(self)
            let held = Set(await store.allCookies().map(Self.identity))
            for cookie in saved ?? [] where cookie.expiresDate == nil && !held.contains(Self.identity(cookie)) {
                await store.setCookie(cookie)
            }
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

    /// Writes the current cookies immediately (also used on quit and by the pool's timer).
    func saveNow() async {
        guard restored else { return }  // never overwrite the backup with a not-yet-restored store
        guard saved != nil, let cookies = await currentCookies()?.filter(isDeckCookie) else { return }
        guard Set(cookies) != saved.map(Set.init) else { return }
        let encoded = cookies.compactMap { cookie -> [String: Any]? in
            var props: [String: Any] = [:]
            for (key, value) in cookie.properties ?? [:] { props[key.rawValue] = value }
            props[HTTPCookiePropertyKey.expires.rawValue] = cookie.expiresDate?.timeIntervalSince1970
            return props
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: encoded, format: .binary, options: 0)
        else { return }
        if writeKeychain(data) { saved = cookies }
    }

    private func isDeckCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return hosts.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    private static func identity(_ cookie: HTTPCookie) -> String { "\(cookie.domain)|\(cookie.path)|\(cookie.name)" }

    private func loadSnapshot() -> [HTTPCookie]? {
        guard let data = readKeychain() else { return nil }
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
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
}
