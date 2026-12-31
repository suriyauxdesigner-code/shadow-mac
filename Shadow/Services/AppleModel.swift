import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's built-in on-device model (macOS 26 with Apple Intelligence). Free, instant, private.
enum AppleModel {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return ""
            default: return "Turn on Apple Intelligence in System Settings to use it."
            }
        }
        #endif
        return "Needs macOS 26 or later."
    }

    static func respond(system: String, user: String, json: Bool) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard isAvailable else { throw AIError.server(unavailableReason) }
            let instructions = json ? system + "\nReply with JSON only." : system
            let session = LanguageModelSession(instructions: instructions)
            let reply = try await session.respond(to: user)
            return reply.content
        }
        #endif
        throw AIError.server("Apple’s on-device model needs macOS 26 or later.")
    }
}
