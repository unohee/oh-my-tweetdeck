import Foundation

/// How far one part of Accounts is set up.
public enum AccountSetup<Value> {
    case empty
    case incomplete(missing: [CredentialKey])
    /// One sentence for each field that cannot be used as it is, with the field's name in it.
    case unusable([String])
    case ready(Value)

    public var value: Value? {
        if case .ready(let value) = self { return value } else { return nil }
    }

    /// What is left to do, or nil when nothing was typed yet or all is ready.
    public var problem: String? {
        switch self {
        case .empty, .ready: return nil
        case .incomplete(let missing): return "\(missing.map(\.label).joined(separator: ", ")) still empty"
        case .unusable(let reasons): return reasons.joined(separator: " · ")
        }
    }
}

public struct GraphAccount: Equatable, Sendable {
    public var userID: String
    public var accessToken: String
}

/// Reads what was typed in Accounts the way the app uses it. Whatever is `ready` here can be sent with,
/// so the window, the composer and the publishers all ask this.
public struct AccountSettings {
    private let typed: (CredentialKey) -> String?

    public init(_ typed: @escaping (CredentialKey) -> String?) {
        self.typed = typed
    }

    public var threads: AccountSetup<GraphAccount> { graphAccount(.threadsUserID, .threadsAccessToken) }
    public var instagram: AccountSetup<GraphAccount> { graphAccount(.instagramUserID, .instagramAccessToken) }

    private func graphAccount(_ id: CredentialKey, _ token: CredentialKey) -> AccountSetup<GraphAccount> {
        var form = Form(typed: typed)
        let userID = form.required(id, TypedValue.accountID), accessToken = form.required(token, TypedValue.secret)
        return form.setup { userID.flatMap { id in accessToken.map { GraphAccount(userID: id, accessToken: $0) } } }
    }

    public var storage: AccountSetup<ObjectStorageConfig> {
        var form = Form(typed: typed)
        let endpoint = form.required(.storageEndpoint, TypedValue.storageAddress)
        let bucket = form.required(.storageBucket, TypedValue.bucket)
        let keyID = form.required(.storageAccessKeyID, TypedValue.secret)
        let secret = form.required(.storageSecretAccessKey, TypedValue.secret)
        let publicBase = form.required(.storagePublicBaseURL, TypedValue.storageAddress)
        let region = form.optional(.storageRegion, TypedValue.secret)
        var place: BucketPlace?
        if let endpoint, let bucket, let publicBase {
            place = form.checked { try BucketPlace(endpoint: endpoint, bucket: bucket, region: region, publicBase: publicBase) }
        }
        return form.setup {
            guard let place, let keyID, let secret else { return nil }
            return ObjectStorageConfig(endpoint: place.endpoint, region: place.region, bucket: place.bucket,
                                       accessKeyID: keyID, secretAccessKey: secret, publicBaseURL: place.publicBase)
        }
    }

    public var ai: AccountSetup<AIProvider> { ai(needsAll: true) }

    /// The same provider as far as its list of models needs it: OpenRouter gives that without a key.
    public var aiServer: AccountSetup<AIProvider> { ai(needsAll: false) }

    private func ai(needsAll: Bool) -> AccountSetup<AIProvider> {
        let kind = typed(.aiProvider).flatMap(AIProvider.Kind.init(rawValue:)) ?? .openRouter
        var form = Form { key in key == .aiBaseURL && typed(key) == kind.defaultBaseURL ? nil : typed(key) }
        let base = kind.defaultBaseURL.isEmpty
            ? form.required(.aiBaseURL) { try TypedValue.aiAddress($0, kind: kind) }
            : form.optional(.aiBaseURL) { try TypedValue.aiAddress($0, kind: kind) } ?? URL(string: kind.defaultBaseURL)
        let apiKey = kind.needsKey && needsAll ? form.required(.aiAPIKey, TypedValue.secret) : form.optional(.aiAPIKey, TypedValue.secret)
        let model = needsAll ? form.required(.aiModel, TypedValue.line) : form.optional(.aiModel, TypedValue.line) ?? ""
        return form.setup { base.flatMap { base in model.map { AIProvider(kind: kind, baseURL: base, apiKey: apiKey, model: $0) } } }
    }
}

/// Collects what is missing or wrong while the fields of one part are read.
private struct Form {
    let typed: (CredentialKey) -> String?
    private var missing: [CredentialKey] = [], reasons: [String] = [], isTouched = false

    init(typed: @escaping (CredentialKey) -> String?) {
        self.typed = typed
    }

    mutating func required<T>(_ key: CredentialKey, _ read: (String) throws -> T) -> T? {
        let count = reasons.count, value = optional(key, read)
        if value == nil, reasons.count == count { missing.append(key) }
        return value
    }

    mutating func optional<T>(_ key: CredentialKey, _ read: (String) throws -> T) -> T? {
        guard let text = typed(key).map(TypedValue.unwrapped), !text.isEmpty else { return nil }
        isTouched = true
        do { return try read(text) } catch {
            reasons.append("\(key.label) \(error)")
            return nil
        }
    }

    mutating func checked<T>(_ make: () throws -> T) -> T? {
        do { return try make() } catch {
            reasons.append("\(error)")
            return nil
        }
    }

    func setup<Value>(_ make: () -> Value?) -> AccountSetup<Value> {
        if !reasons.isEmpty { return .unusable(reasons) }
        if let value = make(), missing.isEmpty { return .ready(value) }
        return isTouched ? .incomplete(missing: missing) : .empty
    }
}

extension CredentialKey {
    /// The name of the field in Accounts.
    public var label: String {
        switch self {
        case .threadsUserID: return "User ID"
        case .instagramUserID: return "Account ID"
        case .threadsAccessToken, .instagramAccessToken: return "Access token"
        case .storageEndpoint: return "Endpoint"
        case .storageRegion: return "Region"
        case .storageBucket: return "Bucket"
        case .storageAccessKeyID: return "Access key ID"
        case .storageSecretAccessKey: return "Secret access key"
        case .storagePublicBaseURL: return "Public URL"
        case .aiProvider: return "Provider"
        case .aiBaseURL: return "Base URL"
        case .aiAPIKey: return "API key"
        case .aiModel: return "Model"
        }
    }
}
