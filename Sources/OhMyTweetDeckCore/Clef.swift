import Foundation

public struct ClefError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public var description: String { message }
}

/// Client for a local Clef / SystemOne decision server (`clef_mlx.py serve`, see ~/dev/clef-flash).
/// One forward pass per post turns the post into probabilities for typed questions.
/// Feed text goes only to `settings.baseURL`, which is expected to be a local server.
public struct ClefClassifier: Sendable {
    public let settings: ClefSettings
    let transport: HTTPTransport

    /// Inference time grows roughly linearly with input; long posts are cut here.
    public static let maxTextLength = 1500

    public init(settings: ClefSettings, transport: HTTPTransport = URLSession.shared) {
        self.settings = settings
        self.transport = transport
    }

    var base: URL? {
        URL(string: settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.scheme == "http" || $0.scheme == "https" ? $0 : nil }
    }

    /// What the reader wants to see; nil when the setting is empty and the question is not asked.
    private var want: String? {
        let want = settings.want.trimmingCharacters(in: .whitespacesAndNewlines)
        return want.isEmpty ? nil : want
    }

    /// The SystemOne request body for one post.
    func requestBody(for post: FeedPost) -> [String: Any] {
        var questions: [String: Any] = [
            "avoid": ["type": "noul",
                      "instructions": "Is this social media post one the reader does NOT want to see? The reader wants to avoid: \(settings.avoid)"],
        ]
        if let want {
            questions["want"] = ["type": "noul",
                                 "instructions": "Is this social media post one the reader wants to see? The reader wants: \(want)"]
        }
        let state = "Threads post by @\(post.handle):\n\(post.text.prefix(Self.maxTextLength))"
        return ["model": "clef-flash", "state": state, "questions": questions]
    }

    /// Raw probabilities from the server. Throws on transport and HTTP errors, and when a question
    /// that was asked has no answer between 0 and 1.
    public func probabilities(for post: FeedPost) async throws -> (avoid: Double, want: Double?) {
        guard let base else { throw ClefError(message: "Invalid Clef server URL") }
        var request = URLRequest(url: base.appending(path: "v1/systemone"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody(for: post))
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw ClefError(message: "HTTP \(response.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = json["answers"] as? [String: Any]
        else { throw ClefError(message: "Unexpected response from Clef") }
        return (try Self.probability("avoid", in: answers), try want.map { _ in try Self.probability("want", in: answers) })
    }

    /// Show/hide decision. Any failure shows the post: the filter never hides on error.
    public func classify(_ post: FeedPost) async -> (verdict: FeedVerdict, error: ClefError?) {
        do {
            let p = try await probabilities(for: post)
            return (Self.decide(avoid: p.avoid, want: p.want, threshold: settings.threshold), nil)
        } catch let error as ClefError {
            return (.show, error)
        } catch {
            return (.show, ClefError(message: error.localizedDescription))
        }
    }

    static func decide(avoid: Double, want: Double?, threshold: Double) -> FeedVerdict {
        if let want, want >= 0.5 { return .show }
        guard avoid >= threshold else { return .show }
        return .hide(reason: String(format: "Clef %.0f%%", avoid * 100))
    }

    /// True when `GET /v1/models` answers 2xx and lists a Clef model. Checking the model id,
    /// not just `/health`, catches another local service listening on the same port.
    public func health() async -> Bool {
        guard let base else { return false }
        var request = URLRequest(url: base.appending(path: "v1/models"))
        request.timeoutInterval = 5
        guard let (data, response) = try? await transport.send(request),
              (200..<300).contains(response.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]] else { return false }
        return models.contains { ($0["id"] as? String)?.lowercased().contains("clef") == true }
    }

    private static func probability(_ question: String, in answers: [String: Any]) throws -> Double {
        // JSONSerialization turns true and false into NSNumber as well.
        guard let number = (answers[question] as? [String: Any])?["noul"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(), (0...1).contains(number.doubleValue)
        else { throw ClefError(message: "No probability from Clef for \"\(question)\"") }
        return number.doubleValue
    }
}
