import SwiftUI
import AppKit
import SwiftData

/// White card with soft border (Figma cards: radius 18–20, 1px line, faint shadow).
struct Card<Content: View>: View {
    var title: String?
    var subtitle: String?
    var trailing: AnyView?
    var content: Content

    init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = nil
        self.content = content()
    }

    init<T: View>(_ title: String?, subtitle: String? = nil, @ViewBuilder trailing: () -> T, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = AnyView(trailing())
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if title != nil || trailing != nil {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let title {
                            Text(title).font(.sBodyStrong).foregroundStyle(Theme.ink)
                        }
                        if let subtitle {
                            Text(subtitle).font(.sCaption).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer(minLength: 8)
                    if let trailing { trailing }
                }
            }
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.03), radius: 3, y: 1)
    }
}

struct PageHeader: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.sDisplay).tightTracking(26, percent: -1.5).foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.sBodyS).foregroundStyle(Theme.gray)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct VerifiedBadge: View {
    var verified: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 10))
            Text(verified ? "Verified" : "Unverified").font(.sMicro)
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Capsule().fill(verified ? Theme.accentSoft : Theme.amberSoft))
        .foregroundStyle(verified ? Theme.accentText : Theme.amber)
        .help(verified ? "This quote was found word for word in the source."
                       : "Shadow could not find this quote in the source. Check before relying on it.")
    }
}

struct QuoteBlock: View {
    var quote: String
    var page: Int?
    var unit: String = "Page"
    var verified: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(verified ? Theme.accent : Theme.orange)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                Text("“\(quote)”").font(.sBodyS).foregroundStyle(Theme.ink).textSelection(.enabled)
                HStack(spacing: 8) {
                    if let page { Text("\(unit) \(page)").font(.sCaption).foregroundStyle(Theme.muted) }
                    VerifiedBadge(verified: verified)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Soft coloured status chip.
struct Pill: View {
    var text: String
    var color: Color = Theme.gray

    var body: some View {
        Text(text)
            .font(.sMicro)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(color.opacity(0.12)))
            .foregroundStyle(color)
    }
}

struct EmptyState: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.muted)
            Text(title).font(.sTitleM).foregroundStyle(Theme.ink)
            Text(message).font(.sBodyS).foregroundStyle(Theme.gray).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 380)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorBanner: View {
    var message: String
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.red)
            Text(message).font(.sBodyS).foregroundStyle(Theme.ink).textSelection(.enabled)
            Spacer()
            Button { onClose() } label: { Image(systemName: "xmark").foregroundStyle(Theme.gray) }.buttonStyle(.plain)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.redSoft))
    }
}

/// Section label like "Teams" / "Projects" in the Figma sidebar.
struct SectionLabel: View {
    var text: String
    var body: some View {
        Text(text).font(.sCaption).foregroundStyle(Theme.muted)
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func priorityColor(_ p: Priority) -> Color {
    switch p {
    case .urgent: return Theme.redText
    case .high: return Theme.orange
    case .medium: return Theme.blue
    case .low: return Theme.muted
    }
}

/// ▲▲▲ impact marks from the Figma decision card.
struct PriorityMarks: View {
    var priority: Priority
    var body: some View {
        HStack(spacing: 5) {
            Text(String(repeating: "▲", count: max(1, 4 - priority.rank)))
                .font(.system(size: 8))
                .foregroundStyle(priorityColor(priority))
            Text(priority.title).font(.sCaption).foregroundStyle(Theme.gray)
        }
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

extension Date {
    var shortDayTime: String { formatted(date: .abbreviated, time: .shortened) }
}

/// Thin progress bar (Figma progress track: soft2 track, green fill).
struct ProgressBar: View {
    var value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.soft2)
                Capsule().fill(Theme.accent).frame(width: max(6, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

/// 1px divider in the Figma line colour.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1)
    }
}
