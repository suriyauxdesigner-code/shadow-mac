import SwiftUI
import LocalAuthentication

/// Optional Touch ID lock for the main window (Settings → Privacy).
@Observable
final class AppLock {
    var isUnlocked = false
    var lastError: String?

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "touchIDLock")
    }

    func unlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No Touch ID or password available: don't lock the person out.
            isUnlocked = true
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock Shadow") { success, err in
            DispatchQueue.main.async {
                self.isUnlocked = success
                self.lastError = success ? nil : err?.localizedDescription
            }
        }
    }
}

struct LockGate<Content: View>: View {
    var lock: AppLock
    @ViewBuilder var content: () -> Content

    var body: some View {
        if !lock.isEnabled || lock.isUnlocked {
            content()
        } else {
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.system(size: 42)).foregroundStyle(.secondary)
                Text("Shadow is locked").font(.title2.weight(.semibold))
                if let message = lock.lastError {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                Button("Unlock with Touch ID") { lock.unlock() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { lock.unlock() }
        }
    }
}
