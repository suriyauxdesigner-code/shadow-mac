import Foundation
import AppKit
import Security
import CryptoKit

/// macOS remembers Microphone, Screen Recording and Accessibility per *signature*.
/// GitHub builds are ad-hoc signed, so every update looked like a brand-new app and the
/// permissions reset. Shadow now makes its own signing key on this Mac (it never leaves it)
/// and signs each update with it before installing, so macOS sees the same app every time.
enum LocalSigner {
    static let name = "Shadow Local Signing"

    static var enabled: Bool { UserDefaults.standard.object(forKey: "keepPermissions") as? Bool ?? true }

    static var lastError: String? {
        get { UserDefaults.standard.string(forKey: "localSignError") }
        set { UserDefaults.standard.set(newValue, forKey: "localSignError") }
    }

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shadow/Signing", isDirectory: true)
    }
    private static var keychain: URL { dir.appendingPathComponent("shadow-signing.keychain-db") }
    private static var passFile: URL { dir.appendingPathComponent(".keychain-pass") }
    private static var certFile: URL { dir.appendingPathComponent("signing-cert.pem") }

    // MARK: Status

    static var runningIsLocallySigned: Bool { isLocallySigned(Bundle.main.bundleURL) }

    static func isLocallySigned(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else { return false }
        return (SecCertificateCopySubjectSummary(leaf) as String?) == name
    }

    /// Running from a normal place (e.g. /Applications), not from the DMG or a translocated copy.
    private static var canReplaceRunningApp: Bool {
        let path = Bundle.main.bundleURL.path
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") { return false }
        return FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path)
    }

    // MARK: Launch

    /// Called first thing at launch. Returns true when Shadow is about to restart itself signed.
    @MainActor
    static func prepareAtLaunch() -> Bool {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if runningIsLocallySigned {
            lastError = nil
            // The old ad-hoc entries in Privacy & Security point at a signature that no longer exists:
            // they show as "on" but don't work. Clear Shadow's own entries once so the prompts are real.
            if !UserDefaults.standard.bool(forKey: "tccClearedForLocalSign") {
                UserDefaults.standard.set(true, forKey: "tccClearedForLocalSign")
                resetOwnPermissions("All")
            }
            return false
        }
        guard enabled, canReplaceRunningApp,
              UserDefaults.standard.string(forKey: "localSignTried") != version else { return false }
        UserDefaults.standard.set(version, forKey: "localSignTried")
        selfSignAndRelaunch()
        return true
    }

    /// Copies the running app, signs the copy, then swaps it in and reopens.
    @MainActor
    static func selfSignAndRelaunch() {
        let source = Bundle.main.bundleURL
        Task.detached {
            do {
                let staged = FileManager.default.temporaryDirectory.appendingPathComponent("Shadow-signed-\(UUID().uuidString).app")
                try run("/usr/bin/ditto", [source.path, staged.path])
                try sign(staged)
                await MainActor.run {
                    do { try Updater.shared.relaunch(replacingWith: staged) }
                    catch { lastError = error.localizedDescription }
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// Clears Shadow's own entries in Privacy & Security (no effect on other apps).
    static func resetOwnPermissions(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        _ = try? run("/usr/bin/tccutil", ["reset", service, id])
    }

    // MARK: Signing

    /// Signs an app bundle with the local key. Creates the key the first time.
    nonisolated static func sign(_ app: URL) throws {
        let hash = try ensureIdentity()
        let pass = try String(contentsOf: passFile, encoding: .utf8)
        try run("/usr/bin/security", ["unlock-keychain", "-p", pass, keychain.path])
        let args = ["--force", "--deep", "--options", "runtime", "--preserve-metadata=entitlements",
                    "--timestamp=none", "--keychain", keychain.path, "-s", hash, app.path]
        do {
            try run("/usr/bin/codesign", args)
        } catch {
            // Some macOS versions only sign with a key the user trusts for code signing.
            // macOS asks for the Mac password once; the trust is limited to code signing.
            _ = try? run("/usr/bin/security", ["add-trusted-cert", "-r", "trustRoot", "-p", "codeSign",
                                               "-k", keychain.path, certFile.path])
            try run("/usr/bin/codesign", args)
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", app.path])
        lastError = nil
    }

    nonisolated private static func ensureIdentity() throws -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: keychain.path), fm.fileExists(atPath: passFile.path), let hash = identityHash() { return hash }

        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let pass = randomPassword()
        try pass.write(to: passFile, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: passFile.path)

        let tmp = fm.temporaryDirectory.appendingPathComponent("shadow-sign-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        let conf = tmp.appendingPathComponent("req.cnf")
        let key = tmp.appendingPathComponent("key.pem")
        let p12 = tmp.appendingPathComponent("identity.p12")
        try """
        [req]
        distinguished_name = dn
        prompt = no
        x509_extensions = ext
        [dn]
        CN = \(name)
        [ext]
        basicConstraints = critical, CA:false
        keyUsage = critical, digitalSignature
        extendedKeyUsage = critical, codeSigning
        subjectKeyIdentifier = hash
        """.write(to: conf, atomically: true, encoding: .utf8)

        try run("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
                                     "-keyout", key.path, "-out", certFile.path, "-days", "7300", "-config", conf.path])
        try run("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key.path, "-in", certFile.path,
                                     "-name", name, "-out", p12.path, "-passout", "pass:\(pass)"])
        try run("/usr/bin/security", ["create-keychain", "-p", pass, keychain.path])
        try run("/usr/bin/security", ["set-keychain-settings", keychain.path])          // never auto-lock
        try run("/usr/bin/security", ["unlock-keychain", "-p", pass, keychain.path])
        try run("/usr/bin/security", ["import", p12.path, "-k", keychain.path, "-P", pass,
                                      "-T", "/usr/bin/codesign", "-x"])                     // key can't be exported
        _ = try? run("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:",
                                           "-s", "-k", pass, keychain.path])
        guard let hash = identityHash() else { throw RuntimeError("Couldn’t read the signing certificate.") }
        return hash
    }

    /// SHA-1 of the certificate, which is how codesign names an identity.
    nonisolated private static func identityHash() -> String? {
        guard let pem = try? String(contentsOf: certFile, encoding: .utf8) else { return nil }
        let body = pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") && !$0.isEmpty }.joined()
        guard let der = Data(base64Encoded: body) else { return nil }
        return Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    nonisolated private static func randomPassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard p.terminationStatus == 0 else {
            let tail = message.split(separator: "\n").last.map(String.init) ?? ""
            throw RuntimeError("\((tool as NSString).lastPathComponent) failed: \(tail.isEmpty ? "code \(p.terminationStatus)" : tail)")
        }
        return message
    }
}
