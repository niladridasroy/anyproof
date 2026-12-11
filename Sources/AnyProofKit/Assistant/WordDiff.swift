import Foundation

/// Word-level difference between a sentence and its suggested rewrite, for showing struck-out and new words inline.
public enum WordDiff {
    public enum Part: Equatable {
        case same(String), removed(String), added(String)
    }

    // shortcut: beyond this many words a side, the whole sentence shows as replaced; sentences are far shorter.
    private static let maxTokens = 400

    public static func parts(from original: String, to replacement: String) -> [Part] {
        let old = tokens(original), new = tokens(replacement)
        guard old.count <= maxTokens, new.count <= maxTokens else {
            return merged([.removed(original), .added(replacement)])
        }
        // Longest common subsequence table, filled from the end so the walk below goes forwards.
        var common = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                common[i][j] = old[i] == new[j] ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1])
            }
        }
        var result: [Part] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] {
                result.append(.same(old[i])); i += 1; j += 1
            } else if j < new.count, i == old.count || common[i][j + 1] >= common[i + 1][j] {
                result.append(.added(new[j])); j += 1
            } else {
                result.append(.removed(old[i])); i += 1
            }
        }
        return merged(result)
    }

    /// Words and the spaces between them as separate tokens, so a changed word does not drag its spacing along.
    private static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            if let last = current.last, last.isWhitespace != character.isWhitespace {
                result.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Joins neighbours of the same kind, and puts each removed run before the added run it pairs with.
    private static func merged(_ parts: [Part]) -> [Part] {
        var result: [Part] = []
        for part in parts {
            switch (result.last, part) {
            case (.same(let a)?, .same(let b)): result[result.count - 1] = .same(a + b)
            case (.removed(let a)?, .removed(let b)): result[result.count - 1] = .removed(a + b)
            case (.added(let a)?, .added(let b)): result[result.count - 1] = .added(a + b)
            case (.added(let a)?, .removed(let b)):
                // Keep "struck old, then new" order: a removal found after an addition moves in front of it.
                if case .removed(let earlier)? = result.dropLast().last {
                    result[result.count - 2] = .removed(earlier + b)
                } else {
                    result[result.count - 1] = .removed(b)
                    result.append(.added(a))
                }
            default: result.append(part)
            }
        }
        return result
    }
}
