import Foundation

/// Settings and vocabulary of the ad remover. The page-side script (AdBlockScript) hides feed
/// posts that carry one of these labels; it never touches sponsored content it cannot label.
public enum AdBlock {
    /// UserDefaults key holding the on/off switch.
    public static let defaultsKey = "hideAds"

    /// On unless the reader turned it off. A `-hideAds NO` launch argument also lands here.
    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? true : defaults.bool(forKey: defaultsKey)
    }

    /// Labels sites print on paid posts, lowercase. A post is an ad only when an element's whole
    /// text equals one of them, so a post that merely says "ad" or "sponsored by" stays visible.
    public static let labels: [String] = [
        "ad", "promoted", "sponsored",
        "광고", "스폰서", "프로모션",
        "広告", "プロモーション",
        "anzeige", "gesponsert", "publicité", "sponsorisé", "promocionado", "patrocinado", "publicidad",
    ]

    /// Whether `text` (one element's full text) is an ad label.
    public static func isAdLabel(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !t.isEmpty && labels.contains(t)
    }

    /// `labels` as a JSON array literal for the page script.
    public static var labelsJSON: String {
        let data = (try? JSONEncoder().encode(labels)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
