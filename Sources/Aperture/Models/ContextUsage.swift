import Foundation

struct ContextInput: Codable, Equatable, Sendable {
    let selection: Selection
    let tokens: Int
}

struct ContextUsage: Sendable {
    var tokens = 0
    var excludedAttachments = false
    var isEstimated = false

    mutating func include(_ text: String, attachments: [Attachment], files: AttachmentFiles) {
        if !text.isEmpty || !attachments.isEmpty {
            tokens += Self.estimate(text) + 4
            isEstimated = true
        }
        for file in attachments {
            if Task.isCancelled { break }
            if (file.kind == .text || file.kind == .office), let text = try? files.contextText(for: file) {
                tokens += Self.estimate(text)
            } else {
                excludedAttachments = true
            }
        }
    }

    static func history(_ messages: [Message], selection: Selection?, files: AttachmentFiles, summary: String? = nil) -> Self {
        var usage = Self()
        var remainder = messages[...]
        var includesSummary = false
        if let selection, let index = messages.lastIndex(where: { $0.contextInput?.selection == selection }),
           let input = messages[index].contextInput, input.tokens >= 0 {
            usage.tokens = input.tokens
            includesSummary = true
            // Reported input covers the prefix up to the assistant reply at this index.
            remainder = messages[index...]
        }
        if !includesSummary, let summary, !summary.isEmpty {
            usage.tokens += estimate(summary)
            usage.isEstimated = true
        }
        for message in remainder {
            if Task.isCancelled { break }
            usage.include(message.content.trimmed,
                          attachments: message.role == .user ? message.attachments ?? [] : [], files: files)
        }
        return usage
    }

    static func estimate(_ text: String) -> Int {
        (text.utf8.count + 3) / 4
    }
}
