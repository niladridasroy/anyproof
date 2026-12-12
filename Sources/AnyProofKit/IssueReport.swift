import Foundation

/// A prefilled new-issue page on GitHub. The person reads, edits and submits it in the browser; nothing is sent from the app.
public enum IssueReport {
    public static let newIssuePage = "https://github.com/niladridasroy/anyproof/issues/new"
    private static let sentenceLimit = 1_000
    // GitHub reads "+" in a query as a space, so only unreserved characters stay unescaped.
    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    public static func url(title: String, body: String) -> URL? {
        let query = [("title", title), ("body", body)]
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
            .joined(separator: "&")
        return URL(string: "\(newIssuePage)?\(query)")
    }

    /// The AnyProof and macOS versions, from the running app.
    public static var environment: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let macOS = ProcessInfo.processInfo.operatingSystemVersion
        return "AnyProof \(version), macOS \(macOS.majorVersion).\(macOS.minorVersion).\(macOS.patchVersion)"
    }

    public static func generalBody(environment: String) -> String {
        """
        **What happened?**


        **What did you expect?**


        ---
        \(environment)
        """
    }

    /// A report on one suggestion: the sentence it was in, what was underlined, the fix offered and where it came from.
    public static func suggestionBody(sentence: String, underlined: String, suggested: String, explanation: String,
                                      source: String, app: String, environment: String) -> String {
        let trimmed = sentence.count > sentenceLimit ? String(sentence.prefix(sentenceLimit)) + "\u{2026}" : sentence
        let quoted = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        return """
        **What is wrong with this suggestion?**


        **Sentence**
        \(quoted)

        - Underlined: \u{201C}\(underlined)\u{201D}
        - Suggested: \u{201C}\(suggested)\u{201D}
        - Explanation: \(explanation)
        - From: \(source)
        - App: \(app)

        GitHub issues are public. Edit or remove the sentence above if it is private.

        ---
        \(environment)
        """
    }
}
