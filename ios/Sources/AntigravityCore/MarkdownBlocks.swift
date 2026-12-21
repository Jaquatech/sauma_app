import Foundation

public enum MarkdownSegment: Identifiable, Sendable, Equatable {
    case prose(id: Int, text: String)
    case code(id: Int, language: String?, code: String)

    public var id: Int {
        switch self {
        case .prose(let id, _): return id
        case .code(let id, _, _): return id
        }
    }
}

public enum MarkdownBlocks {
    /// Splits markdown text into alternating prose blocks and fenced code blocks.
    public static func parse(_ markdown: String) -> [MarkdownSegment] {
        let lines = markdown.components(separatedBy: "\n")
        var segments: [MarkdownSegment] = []
        var buffer: [String] = []
        var inCode = false
        var currentLanguage: String?
        var nextID = 0

        func flushProse() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                segments.append(.prose(id: nextID, text: joined))
                nextID += 1
            }
            buffer.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            let joined = buffer.joined(separator: "\n")
            segments.append(.code(id: nextID, language: currentLanguage, code: joined))
            nextID += 1
            buffer.removeAll(keepingCapacity: true)
            currentLanguage = nil
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushProse()
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    currentLanguage = lang.isEmpty ? nil : lang
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }

        if inCode {
            flushCode()
        } else {
            flushProse()
        }

        return segments
    }
}
