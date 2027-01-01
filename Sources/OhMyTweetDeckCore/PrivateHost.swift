import Foundation

enum PrivateHost {
    static func contains(_ host: String) -> Bool {
        var name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name.hasSuffix(".") { name.removeLast() }
        if let address = ipv6(name) { return isPrivate(ipv6: address) }
        if let address = ipv4(name) { return isPrivate(ipv4: address) }
        return !name.isEmpty && (!name.contains(".") || name.hasSuffix(".local") || name.hasSuffix(".localhost"))
    }

    /// Whether App Transport Security lets an app without exceptions of its own open http:// on `host`.
    /// It counts neither 100.64.0.0/10 (Tailscale), 0.0.0.0/8, *.localhost nor short forms such as 127.1
    /// as local; measured on macOS 26 with testing/run_ats_probe.sh.
    static func allowsPlainHTTP(_ host: String) -> Bool {
        guard contains(host), !host.lowercased().hasSuffix(".localhost") else { return false }
        guard let address = ipv4(host) else { return true }
        return host.split(separator: ".").count == 4 && address >> 24 != 0 && address >> 22 != 0x6440_0000 >> 22
    }

    /// `inet_aton` also reads the short and hexadecimal forms that curl accepts, such as 127.1.
    private static func ipv4(_ name: String) -> UInt32? {
        var address = in_addr()
        return inet_aton(name, &address) == 1 ? UInt32(bigEndian: address.s_addr) : nil
    }

    private static func ipv6(_ name: String) -> [UInt8]? {
        var address = in6_addr()
        let withoutZone = String(name.prefix { $0 != "%" })
        return inet_pton(AF_INET6, withoutZone, &address) == 1 ? withUnsafeBytes(of: address) { Array($0) } : nil
    }

    /// The private and local blocks of https://www.iana.org/assignments/iana-ipv4-special-registry,
    /// without its documentation, benchmarking and reserved ones.
    private static let privateIPv4: [(network: UInt32, bits: UInt32)] = [
        (0x0000_0000, 8),   // 0.0.0.0/8
        (0x0A00_0000, 8),   // 10.0.0.0/8
        (0x6440_0000, 10),  // 100.64.0.0/10
        (0x7F00_0000, 8),   // 127.0.0.0/8
        (0xA9FE_0000, 16),  // 169.254.0.0/16
        (0xAC10_0000, 12),  // 172.16.0.0/12
        (0xC0A8_0000, 16),  // 192.168.0.0/16
    ]

    private static func isPrivate(ipv4 address: UInt32) -> Bool {
        privateIPv4.contains { address >> (32 - $0.bits) == $0.network >> (32 - $0.bits) }
    }

    private static func isPrivate(ipv6 bytes: [UInt8]) -> Bool {
        let isMappedIPv4 = bytes[..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isMappedIPv4 { return isPrivate(ipv4: bytes[12...].reduce(0) { $0 << 8 | UInt32($1) }) }
        let isLoopbackOrUnspecified = bytes[..<15].allSatisfy { $0 == 0 } && bytes[15] <= 1
        let isUniqueLocal = bytes[0] & 0xFE == 0xFC
        let isLinkLocal = bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
        return isLoopbackOrUnspecified || isUniqueLocal || isLinkLocal
    }
}
