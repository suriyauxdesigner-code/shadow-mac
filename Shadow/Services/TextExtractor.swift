import Foundation
import PDFKit
import Vision
import AppKit

struct ExtractedText {
    var pages: [String]
    var ocrUsed: Bool
    var unitName: String
}

enum ExtractError: LocalizedError {
    case unreadable
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: return "The file could not be opened."
        case .unsupported(let ext): return "Files of type .\(ext) are not supported yet."
        }
    }
}

/// Copies text out of documents exactly. No AI is involved here, so nothing can be invented.
/// Scans and images are read with Apple's on-device text recognition (Vision).
enum TextExtractor {
    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp", "webp"]
    static let richExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "webarchive", "pages"]
    static let plainExts: Set<String> = ["txt", "md", "markdown", "csv", "json", "log", "text"]

    static func extract(from url: URL) async throws -> ExtractedText {
        let ext = url.pathExtension.lowercased()
        return try await Task.detached(priority: .userInitiated) { () throws -> ExtractedText in
            if ext == "pdf" {
                return try TextExtractor.extractPDF(url)
            }
            if TextExtractor.imageExts.contains(ext) {
                guard let image = NSImage(contentsOf: url),
                      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    throw ExtractError.unreadable
                }
                return ExtractedText(pages: [try TextExtractor.ocr(cg)], ocrUsed: true, unitName: "Image")
            }
            if TextExtractor.richExts.contains(ext) {
                let attributed = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
                return ExtractedText(pages: TextExtractor.split(attributed.string), ocrUsed: false, unitName: "Part")
            }
            if TextExtractor.plainExts.contains(ext) {
                let text = try (try? String(contentsOf: url, encoding: .utf8))
                    ?? String(contentsOf: url, encoding: .isoLatin1)
                return ExtractedText(pages: TextExtractor.split(text), ocrUsed: false, unitName: "Part")
            }
            throw ExtractError.unsupported(ext)
        }.value
    }

    static func extractPDF(_ url: URL) throws -> ExtractedText {
        guard let document = PDFDocument(url: url) else { throw ExtractError.unreadable }
        var pages: [String] = []
        var usedOCR = false
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                pages.append("")
                continue
            }
            var text = page.string ?? ""
            // A page with almost no selectable text is probably a scan: read it with OCR.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 25 {
                let bounds = page.bounds(for: .mediaBox)
                let scale: CGFloat = 2.5
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                let image = page.thumbnail(of: size, for: .mediaBox)
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let recognised = try? ocr(cg),
                   !recognised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = recognised
                    usedOCR = true
                }
            }
            pages.append(text)
        }
        return ExtractedText(pages: pages, ocrUsed: usedOCR, unitName: "Page")
    }

    static func ocr(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    /// Splits long text into parts of about `size` characters at paragraph breaks,
    /// so quotes can point to "Part 3" in Word and text files.
    static func split(_ text: String, size: Int = 3500) -> [String] {
        let paragraphs = text.components(separatedBy: "\n")
        var parts: [String] = []
        var current = ""
        for paragraph in paragraphs {
            if current.count + paragraph.count > size, !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current += paragraph + "\n"
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(current)
        }
        return parts.isEmpty ? [""] : parts
    }
}
