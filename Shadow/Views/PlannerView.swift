import SwiftUI
import SwiftData
import AppKit

struct PlannerView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query private var allBlocks: [PlanBlock]
    @Query private var allTasks: [TaskItem]
    @State private var weekOffset = 0
    @AppStorage("plannerStart") private var dayStart = 9
    @AppStorage("plannerEnd") private var dayEnd = 18

    private let hourHeight: CGFloat = 56
    private var cal: Calendar { Calendar.current }
    private var firstHour: Int { max(0, dayStart - 1) }
    private var lastHour: Int { min(24, dayEnd + 2) }

    private var week: [Date] {
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)
        let monday = cal.date(byAdding: .day, value: -((weekday + 5) % 7) + weekOffset * 7, to: today) ?? today
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: monday) }
    }

    private var blocks: [PlanBlock] {
        guard let first = week.first, let last = week.last.flatMap({ cal.date(byAdding: .day, value: 1, to: $0) }) else { return [] }
        return allBlocks.filter { $0.spaceRaw == space.rawValue && $0.start >= first && $0.start < last }
    }

    private var unscheduled: [TaskItem] {
        let planned = Set(blocks.compactMap(\.taskID))
        return allTasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone && !planned.contains($0.id) }
            .sorted { a, b in
                if a.isOverdue != b.isOverdue { return a.isOverdue }
                if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
                return (a.dueDate ?? .distantFuture) < (b.dueDate ?? .distantFuture)
            }
    }

    var body: some View {
        HStack(spacing: 0) {
            taskPanel.frame(width: 290)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                Hairline()
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hourLabels
                        ForEach(week, id: \.self) { day in
                            dayColumn(day)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(weekTitle).font(.sTitleL)
                let minutes = blocks.reduce(0) { $0 + $1.minutes }
                Text("\(formatDuration(Double(minutes) * 60)) planned · \(blocks.filter(\.done).count) of \(blocks.count) done")
                    .font(.sCaption).foregroundStyle(Theme.muted)
            }
            Spacer()
            HStack(spacing: 4) {
                RoundIconButton(icon: "chevron.left", help: "Previous week") { weekOffset -= 1 }
                Button("This week") { weekOffset = 0 }.buttonStyle(.shadowSecondarySmall)
                RoundIconButton(icon: "chevron.right", help: "Next week") { weekOffset += 1 }
            }
            Button { autoPlan() } label: { Label("Auto-plan week", systemImage: "wand.and.stars") }
                .buttonStyle(.shadowPrimarySmall)
            Menu {
                Menu("Day starts") {
                    ForEach(6...12, id: \.self) { h in Button(hourName(h)) { dayStart = h } }
                }
                Menu("Day ends") {
                    ForEach(15...22, id: \.self) { h in Button(hourName(h)) { dayEnd = h } }
                }
                MenuDivider()
                Button(role: .destructive) { clearWeek() } label: { Label("Clear this week’s plan", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var weekTitle: String {
        guard let f = week.first, let l = week.last else { return "Planner" }
        return "\(f.formatted(.dateTime.day().month(.abbreviated))) – \(l.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    private func hourName(_ h: Int) -> String {
        let d = cal.date(bySettingHour: h, minute: 0, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    // MARK: Unscheduled tasks

    private var taskPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("To schedule").font(.sBodyStrong)
                Text("Drag tasks onto the week.").font(.sCaption).foregroundStyle(Theme.muted)
            }
            .padding(16)
            Hairline()
            ScrollView {
                VStack(spacing: 6) {
                    if unscheduled.isEmpty {
                        Text("Everything open is planned. Nice.").font(.sBodyS).foregroundStyle(Theme.gray).padding(.top, 20)
                    }
                    ForEach(unscheduled) { task in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(task.title).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(2)
                            HStack(spacing: 6) {
                                PriorityBadge(priority: task.priority)
                                EstimateChip(minutes: task.estimateMinutes > 0 ? task.estimateMinutes : 60)
                                if task.dueDate != nil { DueChip(task: task) }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                        .draggable("task:\(task.id.uuidString)")
                    }
                }
                .padding(12)
            }
        }
        .background(Theme.bg)
    }

    // MARK: Grid

    private var hourLabels: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 54)
            ForEach(firstHour..<lastHour, id: \.self) { h in
                Text(hourName(h)).font(.sMicro).foregroundStyle(Theme.muted)
                    .frame(width: 52, height: hourHeight, alignment: .topTrailing)
                    .padding(.trailing, 6)
                    .offset(y: -6)
            }
        }
    }

    private func dayColumn(_ day: Date) -> some View {
        let dayBlocks = blocks.filter { cal.isDate($0.start, inSameDayAs: day) }
        let planned = dayBlocks.reduce(0) { $0 + $1.minutes }
        let capacity = max(60, (dayEnd - dayStart) * 60)
        let isToday = cal.isDateInToday(day)
        return VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.sCaption).foregroundStyle(isToday ? Theme.accentText : Theme.muted)
                Text(day.formatted(.dateTime.day())).font(.sTitleM).foregroundStyle(isToday ? Theme.accentText : Theme.ink)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.soft2)
                        Capsule().fill(planned > capacity ? Theme.orange : Theme.accent)
                            .frame(width: g.size.width * min(1, Double(planned) / Double(capacity)))
                    }
                }
                .frame(height: 4)
                .padding(.horizontal, 10)
            }
            .frame(height: 54)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(firstHour..<lastHour, id: \.self) { h in
                        Rectangle()
                            .fill(h >= dayStart && h < dayEnd ? Theme.card : Theme.soft)
                            .frame(height: hourHeight)
                            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                    }
                }
                if isToday { nowLine }
                ForEach(dayBlocks) { block in
                    BlockView(block: block, hourHeight: hourHeight, task: allTasks.first { $0.id == block.taskID }) {
                        context.delete(block)
                        try? context.save()
                    }
                    .padding(.horizontal, 3)
                    .offset(y: yOffset(block.start))
                }
            }
            .frame(height: CGFloat(lastHour - firstHour) * hourHeight, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
            .dropDestination(for: String.self) { items, location in
                handleDrop(items, at: location, day: day)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 3)
    }

    private var nowLine: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let y = yOffset(Date())
            HStack(spacing: 0) {
                Circle().fill(Theme.red).frame(width: 7, height: 7)
                Rectangle().fill(Theme.red).frame(height: 1.5)
            }
            .offset(y: y - 3.5)
        }
    }

    private func yOffset(_ date: Date) -> CGFloat {
        let h = cal.component(.hour, from: date), m = cal.component(.minute, from: date)
        return CGFloat(Double(h - firstHour) + Double(m) / 60) * hourHeight
    }

    private func time(at y: CGFloat, day: Date) -> Date {
        let minutes = Int((Double(y) / Double(hourHeight)) * 60) + firstHour * 60
        let snapped = max(firstHour * 60, min((lastHour * 60) - 15, (minutes / 15) * 15))
        return cal.date(bySettingHour: snapped / 60, minute: snapped % 60, second: 0, of: day) ?? day
    }

    private func handleDrop(_ items: [String], at location: CGPoint, day: Date) -> Bool {
        guard let item = items.first else { return false }
        let start = time(at: location.y, day: day)
        if item.hasPrefix("task:"), let id = UUID(uuidString: String(item.dropFirst(5))),
           let task = allTasks.first(where: { $0.id == id }) {
            let minutes = task.estimateMinutes > 0 ? min(task.estimateMinutes, 480) : 60
            context.insert(PlanBlock(title: task.title, start: start, minutes: minutes, space: space, taskID: task.id))
            if cal.isDateInToday(day) { task.plannedFor = day }
            try? context.save()
            return true
        }
        if item.hasPrefix("block:"), let id = UUID(uuidString: String(item.dropFirst(6))),
           let block = allBlocks.first(where: { $0.id == id }) {
            block.start = start
            if let t = allTasks.first(where: { $0.id == block.taskID }), cal.isDateInToday(day) { t.plannedFor = day }
            try? context.save()
            return true
        }
        return false
    }

    private func autoPlan() {
        let n = PlannerService.autoPlan(week: week, tasks: allTasks, blocks: blocks, space: space, context: context)
        overlay?.showToast(n == 0 ? "No free time left for open tasks" : "Planned \(n) task\(n == 1 ? "" : "s")")
    }

    private func clearWeek() {
        overlay?.confirm("Clear this week’s plan?", message: "Removes the time blocks only. Tasks stay in Tasks.", confirmTitle: "Clear", destructive: true) {
            blocks.forEach { context.delete($0) }
            try? context.save()
        }
    }
}

private struct BlockView: View {
    @Bindable var block: PlanBlock
    let hourHeight: CGFloat
    let task: TaskItem?
    var onRemove: () -> Void
    @Environment(\.modelContext) private var context
    @State private var extra: CGFloat = 0
    @State private var hover = false

    private var height: CGFloat { max(22, CGFloat(block.minutes) / 60 * hourHeight + extra - 2) }
    private var tint: Color { task.map { priorityColor($0.priority) } ?? Theme.blue }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: block.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 10))
                    .foregroundStyle(block.done ? Theme.accent : tint)
                    .onTapGesture { toggleDone() }
                Text(block.title).font(.sCaptionStrong).foregroundStyle(Theme.ink).lineLimit(height > 40 ? 3 : 1)
                    .strikethrough(block.done)
            }
            if height > 36 {
                Text("\(block.start.formatted(date: .omitted, time: .shortened)) · \(formatDuration(Double(block.minutes) * 60))")
                    .font(.sMicro).foregroundStyle(Theme.gray)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(block.done ? 0.06 : 0.13)))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 3).padding(.vertical, 4) }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.clear).frame(height: 8).contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                .gesture(DragGesture()
                    .onChanged { g in extra = g.translation.height }
                    .onEnded { g in
                        let minutes = Int((CGFloat(block.minutes) / 60 * hourHeight + g.translation.height) / hourHeight * 60)
                        block.minutes = max(15, (minutes / 15) * 15)
                        extra = 0
                    })
        }
        .opacity(hover ? 0.92 : 1)
        .onHover { hover = $0 }
        .draggable("block:\(block.id.uuidString)")
        .shadowContextMenu {
            Button { toggleDone() } label: { Label(block.done ? "Mark not done" : "Mark done", systemImage: "checkmark.circle") }
            Menu("Length") {
                ForEach([15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { m in
                    Button(formatDuration(Double(m) * 60)) { block.minutes = m }
                }
            }
            if task != nil {
                Button { AppNav.shared.go(.tasks, search: block.title) } label: { Label("Open task", systemImage: "arrow.up.right") }
            }
            MenuDivider()
            Button(role: .destructive) { onRemove() } label: { Label("Remove from plan", systemImage: "trash") }
        }
        .help("\(block.title) · drag to move, drag the bottom edge to resize, right-click for options")
    }

    private func toggleDone() {
        block.done.toggle()
        if let task, block.done, !task.isDone {
            TaskService.setStatus(task, .done, context: context)
        }
    }
}
