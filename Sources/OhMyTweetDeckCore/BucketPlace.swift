import Foundation

/// Where uploads go and where they can be read, with a bucket that was typed twice counted once.
struct BucketPlace {
    let endpoint: URL
    let bucket: String
    let region: String
    let publicBase: URL

    init(endpoint typed: URL, bucket: String, region: String?, publicBase: URL) throws {
        let host = typed.host?.lowercased() ?? "", publicHost = publicBase.host?.lowercased() ?? ""
        if host.hasSuffix(".r2.dev") { throw TypedValueError("Endpoint is a public r2.dev address, it must be the S3 API address") }
        if publicHost.hasSuffix(".r2.cloudflarestorage.com") {
            throw TypedValueError("Public URL is the S3 API address, it must be the bucket's r2.dev address or your own domain")
        }
        if PrivateHost.contains(publicHost) { throw TypedValueError("Public URL is on a private network, Threads and Instagram cannot reach it") }

        let name = String(bucket.prefix { $0 != "/" }), folder = String(bucket.dropFirst(name.count))
        let service = StorageService.find(in: host, name), once = Self.withoutBucket(typed, name, service, publicBase)
        let reader = Reader(publicBase, name, endpoint: once)
        let root = once.path + "/" + name
        let typedPath = (service?.hasBucketInFront == true ? "/" + name : "") + typed.path + "/" + bucket
        let typedFolder = typedPath.hasPrefix(root + "/") ? String(typedPath.dropFirst(root.count)) : nil

        let named = region.flatMap { $0.lowercased() == "auto" ? nil : $0 }
        if once != typed, let typedFolder, reader.reads(typedFolder) {
            endpoint = typed
        } else {
            if let service, !once.path.isEmpty { throw TypedValueError("Endpoint must be https://\(service.host) alone") }
            if !reader.reads(folder) { throw TypedValueError(folder.isEmpty ? "Public URL must be \(reader.root)" : "Bucket must be \(name) alone, without a folder") }
            endpoint = Self.regional(once, region: named)
        }
        self.bucket = bucket
        self.publicBase = publicBase
        let signer = StorageService.find(in: endpoint.host ?? "", name)
        self.region = (signer?.takesOneRegion == true ? signer?.region : named ?? signer?.region) ?? "auto"
    }

    /// A path that ends like the bucket can be the server's own. It is taken for the bucket where the
    /// service's API has no such path, or where the Public URL finds the bucket without it.
    /// https://supabase.com/docs/guides/storage/s3/authentication
    private static func withoutBucket(_ endpoint: URL, _ name: String, _ service: StorageService?, _ publicBase: URL) -> URL {
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return endpoint }
        let isOnSameServer = publicBase.host?.lowercased() == endpoint.host?.lowercased() && (publicBase.port ?? 443) == (endpoint.port ?? 443)
        if service != nil || parts.path.hasPrefix("/storage/v1/s3/") || isOnSameServer && publicBase.path == endpoint.path {
            while parts.path.hasSuffix("/" + name), parts.path != "/storage/v1/s3" { parts.path.removeLast(name.count + 1) }
        }
        if let service, service.hasBucketInFront { parts.host = service.host }
        return parts.url ?? endpoint
    }

    /// "the path-style syntax requires that you use the Region-specific endpoint":
    /// https://docs.aws.amazon.com/AmazonS3/latest/userguide/VirtualHosting.html
    private static func regional(_ endpoint: URL, region: String?) -> URL {
        guard let region, region != "us-east-1", endpoint.host?.lowercased() == "s3.amazonaws.com",
              var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return endpoint }
        parts.host = "s3.\(region).amazonaws.com"
        return parts.url ?? endpoint
    }
}

/// What the Public URL shows: a folder of the bucket, as far as its host tells.
private struct Reader {
    let root: String
    private let path: String
    /// The part of `path` that names the bucket, or nil when only the server knows what the path means.
    private let bucketPath: String?

    init(_ publicBase: URL, _ name: String, endpoint: URL) {
        let host = publicBase.host?.lowercased() ?? ""
        path = publicBase.path
        if let service = StorageService.find(in: host, name) {
            bucketPath = service.hasBucketInFront ? "" : "/" + name
        } else if host == endpoint.host?.lowercased(), (publicBase.port ?? 443) == (endpoint.port ?? 443),
                  path == endpoint.path || (path + "/").hasPrefix(endpoint.path + "/" + name + "/") {
            bucketPath = endpoint.path + "/" + name
        } else {
            bucketPath = nil
        }
        root = "https://" + host + (publicBase.port.map { ":\($0)" } ?? "") + (bucketPath ?? "")
    }

    func reads(_ folder: String) -> Bool {
        bucketPath.map { path == $0 + folder } ?? path.hasSuffix(folder)
    }
}

/// A service whose API host names are known: each serves every bucket of an account as `/<bucket>/<key>`.
/// In front of such a host the bucket's name is the bucket typed twice; on any other host it may be part of the name.
private struct StorageService {
    let host: String
    let hasBucketInFront: Bool
    /// What requests are signed for. AWS and R2 take nothing else.
    let region: String
    let takesOneRegion: Bool

    private static let known: [(host: NSRegularExpression, region: String?, takesOneRegion: Bool)] = [
        // https://docs.aws.amazon.com/general/latest/gr/s3.html
        (#"s3(?:-fips)?(?:\.dualstack)?[.-]([a-z]{2}(?:-[a-z]+)+-\d+)\.amazonaws\.com(?:\.cn)?"#, nil, true),
        (#"s3\.amazonaws\.com"#, "us-east-1", true),
        // https://developers.cloudflare.com/r2/api/s3/api/
        (#"[0-9a-f]{32}(?:\.[a-z]+)?\.r2\.cloudflarestorage\.com"#, "auto", true),
        // https://www.backblaze.com/docs/cloud-storage-call-the-s3-compatible-api
        (#"s3\.([a-z]{2}-[a-z]+-\d+)\.backblazeb2\.com"#, nil, false),
        // https://docs.digitalocean.com/products/spaces/how-to/use-aws-sdks/
        (#"([a-z]{3}\d)\.digitaloceanspaces\.com"#, nil, false),
        // https://docs.wasabi.com/docs/what-are-the-service-urls-for-wasabis-different-storage-regions
        (#"s3\.([a-z]{2}-[a-z]+-\d)\.wasabisys\.com"#, nil, false),
        (#"s3\.wasabisys\.com"#, "us-east-1", false),
    ].map { (try! NSRegularExpression(pattern: "^\($0.0)$"), $0.1, $0.2) }

    static func find(in typedHost: String, _ bucket: String) -> StorageService? {
        let host = typedHost.lowercased(), label = bucket.lowercased() + "."
        for candidate in [host] + (host.hasPrefix(label) ? [String(host.dropFirst(label.count))] : []) {
            for service in known {
                guard let found = service.host.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) else { continue }
                let region = service.region ?? Range(found.range(at: 1), in: candidate).map { String(candidate[$0]) }
                return StorageService(host: candidate, hasBucketInFront: candidate != host, region: region ?? "auto", takesOneRegion: service.takesOneRegion)
            }
        }
        return nil
    }
}
