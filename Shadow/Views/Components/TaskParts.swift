import SwiftUI

// MARK: - Wrapping row of chips

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Colours

func statusColor(_ s: TaskStatus) -> Color {
    switch s {
    case .todo: return Theme.muted
    case .doing: return Theme.blue
    case .blocked: return Theme.redText
    case .done: return Theme.accent
    }
}

func difficultyColor(_ d: Difficulty) -> Color {
    switch d {
    case .easy: return Theme.accentText
    case .medium: return Theme.amber
    case .hard: return Theme.redText
    }
}

// MARK: - Chips

/// Small rounded chip used across task screens.
struct Chip<Content: View>: View {
    var tint: Color = Theme.gray
    var filled = true
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .font(.sMicro)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(filled ? tint.opacity(0.12) : .clear))
            .overlay(Capsule().stroke(filled ? .clear : Theme.line, lineWidth: 1))
    }
}

struct PriorityBadge: View {
    var priority: Priority
    var body: some View {
        Chip(tint: priorityColor(priority)) {
            Image(systemName: priority.icon).font(.system(size: 8, weight: .bold))
            Text(priority.title)
        }
        .help("\(priority.title) priority")
    }
}

struct StatusBadge: View {
    var status: TaskStatus
    var body: some View {
        Chip(tint: statusColor(status)) {
            Image(systemName: status.icon).font(.system(size: 9, weight: .semibold))
            Text(status.title)
        }
    }
}

struct DifficultyMeter: View {
    var difficulty: Difficulty
    var showLabel = true

    var body: some View {
        HStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(1...3, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(i <= difficulty.level ? difficultyColor(difficulty) : Theme.line2)
                        .frame(width: 3.5, height: CGFloat(4 + i * 3))
                }
            }
            if showLabel { Text(difficulty.title).font(.sMicro).foregroundStyle(Theme.gray) }
        }
        .help("Difficulty: \(difficulty.title)")
    }
}

struct DueChip: View {
    var task: TaskItem

    var body: some View {
        if let due = task.dueDate {
            Chip(tint: tint, filled: task.isOverdue || task.isDueToday) {
                Image(systemName: task.isOverdue ? "exclamationmark.circle" : "calendar").font(.system(size: 9))
                Text(label(due))
                if task.recurrence != .none { Image(systemName: "repeat").font(.system(size: 8)) }
            }
        }
    }

    private var tint: Color {
        if task.isDone { return Theme.muted }
        if task.isOverdue { return Theme.redText }
        if task.isDueToday { return Theme.accentText }
        return Theme.gray
    }

    private func label(_ date: Date) -> String {
        let cal = Calendar.current
        var day: String
        if cal.isDateInToday(date) { day = "Today" }
        else if cal.isDateInTomorrow(date) { day = "Tomorrow" }
        else if cal.isDateInYesterday(date) { day = "Yesterday" }
        else { day = date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
        if task.dueHasTime { day += " " + date.formatted(date: .omitted, time: .shortened) }
        return task.isOverdue ? "Overdue · \(day)" : day
    }
}

struct EstimateChip: View {
    var minutes: Int
    var body: some View {
        if minutes > 0 {
            Chip(tint: Theme.gray, filled: false) {
                Image(systemName: "clock").font(.system(size: 9))
                Text(TaskService.formatEstimate(minutes))
            }
        }
    }
}

struct ProjectChip: View {
    var name: String
    var body: some View {
        if !name.isEmpty {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(projectColor(name)).frame(width: 7, height: 7)
                Text(name).font(.sMicro).foregroundStyle(Theme.gray).lineLimit(1)
            }
        }
    }
}

struct TagChip: View {
    var tag: String
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text("#\(tag)").font(.sMicro).foregroundStyle(Theme.blue)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Capsule().fill(Theme.blueSoft))
    }
}

/// Field row used in detail panels: small grey label on the left, control on the right.
struct FieldRow<Content: View>: View {
    var label: String
    var icon: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(label, systemImage: icon)
                .font(.sBodyS)
                .foregroundStyle(Theme.gray)
                .frame(width: 104, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
    }
}

/// Row of selectable pills (for priority, difficulty, status pickers).
struct ChoicePills<T: Hashable>: View {
    var options: [T]
    @Binding var selection: T
    var title: (T) -> String
    var tint: (T) -> Color

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Button { selection = option } label: {
                    Text(title(option))
                        .font(on ? .sCaptionStrong : .sCaption)
                        .foregroundStyle(on ? tint(option) : Theme.gray)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Capsule().fill(on ? tint(option).opacity(0.14) : Theme.soft))
                        .overlay(Capsule().stroke(on ? tint(option).opacity(0.4) : .clear, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Small stat tile used in page headers.
struct StatTile: View {
    var value: String
    var label: String
    var tint: Color = Theme.ink
    var icon: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11)).foregroundStyle(tint) }
                Text(label).font(.sCaption).foregroundStyle(Theme.gray)
            }
            Text(value).font(.custom("InstrumentSans-Medium", size: 24)).foregroundStyle(tint == Theme.ink ? Theme.ink : tint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// Filter dropdown styled like a secondary small button.
struct FilterMenu<T: Hashable>: View {
    var title: String
    var icon: String
    var options: [T]
    @Binding var selection: T?
    var label: (T) -> String

    var body: some View {
        Menu {
            Button("All") { selection = nil }
            MenuDivider()
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    if o == selection { Label(label(o), systemImage: "checkmark") } else { Text(label(o)) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11))
                Text(selection.map(label) ?? title).font(.sBodyS).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.muted)
            }
            .foregroundStyle(selection == nil ? Theme.gray : Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selection == nil ? Theme.card : Theme.soft2))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
