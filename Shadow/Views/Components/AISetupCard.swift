import SwiftUI

/// Floating card shown while the local AI is being set up on first launch.
struct AISetupCard: View {
    @State private var runtime = AIRuntime.shared
    @State private var hidden = false

    var body: some View {
        Group {
            if !hidden, runtime.phase != .ready, runtime.phase != .idle {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(isFailed ? Theme.redText : Theme.accentText)
                            .frame(width: 28, height: 28)
                            .background(isFailed ? Theme.redSoft : Theme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.sTitleM).foregroundStyle(Theme.ink)
                            Text(subtitle).font(.sCaption).foregroundStyle(Theme.gray)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button { hidden = true } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.muted)
                        .help("Hide (setup keeps running)")
                    }
                    if let fraction {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .tint(Theme.accent)
                    } else if runtime.isBusy {
                        ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                    }
                    if isFailed {
                        Button("Try again") { runtime.retry() }
                            .buttonStyle(.shadowPrimarySmall)
                    }
                }
                .padding(16)
                .frame(width: 340)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
                .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
                .padding(20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: runtime.phase)
    }

    private var isFailed: Bool {
        if case .failed = runtime.phase { return true }
        return false
    }

    private var icon: String {
        switch runtime.phase {
        case .failed: return "exclamationmark.triangle"
        case .downloadingModel, .downloadingRuntime: return "arrow.down.circle"
        default: return "sparkles"
        }
    }

    private var title: String {
        switch runtime.phase {
        case .checking: return "Checking the local AI"
        case .downloadingRuntime: return "Installing the AI engine"
        case .starting: return "Starting the AI engine"
        case .downloadingModel: return "Downloading \(AISettings.model)"
        case .failed: return "AI setup paused"
        default: return "Local AI"
        }
    }

    private var subtitle: String {
        switch runtime.phase {
        case .downloadingRuntime(let f): return "One-time setup · \(Int(f * 100))%"
        case .downloadingModel(let f, let status): return "One-time, about 5 GB · \(status) \(Int(f * 100))%"
        case .starting, .checking: return "Runs fully on this Mac"
        case .failed(let message): return message
        default: return ""
        }
    }

    private var fraction: Double? {
        switch runtime.phase {
        case .downloadingRuntime(let f): return f
        case .downloadingModel(let f, _): return f
        default: return nil
        }
    }
}

/// Status line for Settings.
struct AISetupStatusRow: View {
    @State private var runtime = AIRuntime.shared

    var body: some View {
        HStack(spacing: 10) {
            switch runtime.phase {
            case .ready:
                Label("Ready · \(AISettings.model) runs on this Mac", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accentText)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.redText)
                Spacer()
                Button("Try again") { runtime.retry() }
            case .idle:
                Text("Not started").foregroundStyle(Theme.gray)
                Spacer()
                Button("Set up now") { runtime.retry() }
            default:
                ProgressView().controlSize(.small)
                Text("Setting up…").foregroundStyle(Theme.gray)
            }
        }
        .font(.callout)
    }
}
