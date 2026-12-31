import Foundation

/// The fact-checker. The AI must back every claim with a quote; this code (not the AI)
/// checks that each quote really exists in the source, and finds the page it is on.
enum Grounding {
    static func normalize(_ text: String) -> String {
        var t = text.lowercased()
        let replacements: [String: String] = [
            "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
            "\u{2013}": "-", "\u{2014}": "-", "\u{00A0}": " ", "\u{2026}": "...",
        ]
        for (from, to) in replacements {
            t = t.replacingOccurrences(of: from, with: to)
        }
        // Keep letters and digits only, so punctuation and line breaks never cause false "not found".
        let characters = t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(characters).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Returns the 1-based page/part number where the quote appears, or nil if it cannot be found.
    static func locate(_ quote: String?, in normalizedPages: [String]) -> Int? {
        guard let quote else { return nil }
        let pieces = quote
            .replacingOccurrences(of: "\u{2026}", with: "...")
            .components(separatedBy: "...")
            .map(normalize)
            .filter { $0.count >= 4 }
        guard !pieces.isEmpty, pieces.joined(separator: " ").count >= 8 else { return nil }

        for (index, page) in normalizedPages.enumerated() where pieces.allSatisfy({ page.contains($0) }) {
            return index + 1
        }
        // A quote can run across a page break.
        if normalizedPages.count > 1 {
            for index in 0..<(normalizedPages.count - 1) {
                let joined = normalizedPages[index] + " " + normalizedPages[index + 1]
                if pieces.allSatisfy({ joined.contains($0) }) { return index + 1 }
            }
        }
        return nil
    }

    /// Index of the transcript line (or run of up to 3 lines) that contains the quote.
    static func locateLine(_ quote: String?, in normalizedLines: [String]) -> Int? {
        guard let quote else { return nil }
        let pieces = quote.replacingOccurrences(of: "\u{2026}", with: "...")
            .components(separatedBy: "...")
            .map(normalize)
            .filter { $0.count >= 4 }
        guard !pieces.isEmpty, pieces.joined(separator: " ").count >= 8 else { return nil }
        for window in 1...3 {
            for start in normalizedLines.indices {
                let end = min(normalizedLines.count, start + window)
                let joined = normalizedLines[start..<end].joined(separator: " ")
                if pieces.allSatisfy({ joined.contains($0) }) { return start }
            }
        }
        return nil
    }

    /// True if the quote appears in the text (punctuation and case ignored).
    static func contains(_ quote: String?, in text: String) -> Bool {
        guard let quote else { return false }
        let pieces = quote.components(separatedBy: "...").map(normalize).filter { $0.count >= 3 }
        guard !pieces.isEmpty else { return false }
        let hay = normalize(text)
        return pieces.allSatisfy { hay.contains($0) }
    }
}
