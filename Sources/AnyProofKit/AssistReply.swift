import Foundation
import WaCore

/// The JSON every hosted model is asked for, `{"suggestions":[{"sentence","rewrite","category"}]}`, and its parsing,
/// shared by the Claude and OpenAI-compatible providers.
enum AssistReply {
    static let categories = ["clarity", "tone", "conciseness", "word_choice", "fluency"]

    static let schema: [String: Any] = [
        "type": "object",
        "properties": ["suggestions": [
            "type": "array",
            "items": [
                "type": "object",
                "properties": [
                    "sentence": ["type": "integer"],
                    "rewrite": ["type": "string"],
                    "category": ["type": "string", "enum": categories],
                ],
                "required": ["sentence", "rewrite", "category"],
                "additionalProperties": false,
            ],
        ]],
        "required": ["suggestions"],
        "additionalProperties": false,
    ]

    /// Small local models often wrap JSON in a Markdown code fence, so a fence is stripped before parsing.
    static func items(fromJSONText text: String, sentenceCount: Int) throws -> [AssistItem] {
        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```") {
            json = json.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
            if let fence = json.range(of: "```", options: .backwards) { json = String(json[..<fence.lowerBound]) }
        }
        guard let reply = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let suggestions = reply["suggestions"] as? [[String: Any]] else {
            throw ProviderError.SchemaViolation
        }
        var items = (0..<sentenceCount).map { AssistItem(sentenceId: UInt32($0), rewrite: nil, category: categories[0]) }
        for suggestion in suggestions {
            guard let index = suggestion["sentence"] as? Int, items.indices.contains(index),
                  let rewrite = suggestion["rewrite"] as? String, let category = suggestion["category"] as? String else {
                throw ProviderError.SchemaViolation
            }
            items[index] = AssistItem(sentenceId: UInt32(index), rewrite: rewrite.isEmpty ? nil : rewrite, category: category)
        }
        return items
    }
}

/// What a connection test found, in words the setup window can show.
public enum ConnectionTest: Equatable {
    case works, invalidKey, noNetwork, rateLimited, modelNotFound, failed
}

/// Runs one request on a background session and maps transport failures the same way for every hosted provider.
final class ProviderTransport: @unchecked Sendable {
    let session: URLSession
    private let lock = NSLock()
    private var running: [UInt64: URLSessionDataTask] = [:]
    private var cancelledEarly: Set<UInt64> = []

    init(configuration: URLSessionConfiguration) {
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    /// Blocks the core's call thread, never the main thread, until the response or a cancel arrives.
    func send(_ request: URLRequest, requestId: UInt64) throws -> (Data, Int) {
        let done = DispatchSemaphore(value: 0)
        let box = ReceivedBox()
        let task = session.dataTask(with: request) { data, response, error in
            box.received = (data, response, error)
            done.signal()
        }
        lock.withLock {
            running[requestId] = task
            if cancelledEarly.remove(requestId) != nil { task.cancel() }
        }
        task.resume()
        done.wait()
        lock.withLock { running[requestId] = nil }
        let (data, response, error) = box.received
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: throw ProviderError.Cancelled
            case .timedOut: throw ProviderError.Timeout
            case .cannotConnectToHost, .cannotFindHost: throw ProviderError.Unavailable
            default: throw ProviderError.Transport
            }
        }
        guard error == nil, let status = (response as? HTTPURLResponse)?.statusCode else { throw ProviderError.Transport }
        return (data ?? Data(), status)
    }

    func cancel(requestId: UInt64) {
        lock.withLock {
            if let task = running[requestId] { task.cancel() } else { cancelledEarly.insert(requestId) }
        }
    }

    static func test(_ request: URLRequest, configuration: URLSessionConfiguration) async -> ConnectionTest {
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return .works
            case 401, 403: return .invalidKey
            case 404: return .modelNotFound
            case 429: return .rateLimited
            default: return .failed
            }
        } catch let error as URLError where error.code != .cancelled {
            return .noNetwork
        } catch {
            return .failed
        }
    }

    /// Model ids from a `{"data":[{"id":...}]}` listing, which both Anthropic and OpenAI-compatible servers return.
    static func modelIds(_ request: URLRequest, configuration: URLSessionConfiguration) async -> [String]? {
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let listing = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = listing["data"] as? [[String: Any]] else { return nil }
        return models.compactMap { $0["id"] as? String }.sorted()
    }
}

private final class ReceivedBox: @unchecked Sendable {
    var received: (Data?, URLResponse?, Error?) = (nil, nil, nil)
}
