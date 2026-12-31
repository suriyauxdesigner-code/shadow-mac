import SwiftUI
import AppKit

// Shadow's own controls. `Menu`, `Toggle`, `ProgressView` and `DatePicker` below replace the
// SwiftUI versions everywhere in the app, so nothing falls back to the macOS look.

// MARK: - Menus

struct MenuList<C: View>: View {
    @ViewBuilder var content: C

    var body: some View {
        VStack(alignment: .leading, spacing: 1) { content }
            .buttonStyle(MenuRowButtonStyle())
            .labelStyle(MenuLabelStyle())
            .environment(\.inShadowMenu, true)
            .padding(5)
            .frame(minWidth: 210, alignment: .leading)
    }
}

struct MenuRowButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { MenuRow(configuration: configuration) }
}

private struct MenuRow: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @Environment(\.popupClose) private var close
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        configuration.label
            .font(.sBodyS)
            .foregroundStyle(configuration.role == .destructive ? Theme.redText : Theme.ink)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover && enabled ? Theme.soft2 : .clear))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture {
                guard enabled else { return }
                configuration.trigger()
                close()
            }
            .opacity(enabled ? 1 : 0.4)
    }
}

struct MenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 9) {
            configuration.icon
                .font(.system(size: 12))
                .foregroundStyle(Theme.gray)
                .frame(width: 16)
            configuration.title
        }
    }
}

/// Divider for Shadow menus and cards.
struct MenuDivider: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
    }
}

/// Replaces SwiftUI's Menu: opens a Shadow popup instead of a macOS menu.
struct Menu<MenuLabel: View, Content: View>: View {
    private let content: Content
    private let label: MenuLabel
    @Environment(\.overlay) private var overlay
    @Environment(\.inShadowMenu) private var nested
    @Environment(\.popupLevel) private var level
    @State private var frame: CGRect = .zero
    @State private var hover = false

    init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> MenuLabel) {
        self.content = content()
        self.label = label()
    }

    var body: some View {
        Group {
            if nested {
                HStack(spacing: 8) {
                    label.labelStyle(MenuLabelStyle())
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                .font(.sBodyS)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Theme.soft2 : .clear))
                .contentShape(Rectangle())
                .onHover { inside in
                    hover = inside
                    if inside { open(edge: .right) }
                }
                .onTapGesture { open(edge: .right) }
            } else {
                label
                    .contentShape(Rectangle())
                    .onTapGesture { open(edge: .below) }
            }
        }
        .overlayFrame($frame)
    }

    private func open(edge: PopupEdge) {
        let items = content
        overlay?.showPopup(anchor: frame, edge: edge, keepUpTo: nested ? level : nil) {
            MenuList { items }
        }
    }
}

extension Menu where MenuLabel == Text {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, label: { Text(title) })
    }
}

// MARK: - Toggle (switch)

struct ShadowSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? Theme.accent : Theme.soft2)
                .overlay(Capsule().stroke(isOn ? Color.clear : Theme.line2, lineWidth: 1))
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                .padding(2.5)
        }
        .frame(width: 34, height: 20)
        .contentShape(Capsule())
        .onTapGesture {
            guard enabled else { return }
            withAnimation(.snappy(duration: 0.18)) { isOn.toggle() }
        }
        .opacity(enabled ? 1 : 0.45)
    }
}

/// Replaces SwiftUI's Toggle with Shadow's switch.
struct Toggle<ToggleLabel: View>: View {
    @Binding var isOn: Bool
    private let label: ToggleLabel

    init(isOn: Binding<Bool>, @ViewBuilder label: () -> ToggleLabel) {
        self._isOn = isOn
        self.label = label()
    }

    var body: some View {
        HStack(spacing: 9) {
            ShadowSwitch(isOn: $isOn)
            label.font(.sBodyS).foregroundStyle(Theme.ink)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy(duration: 0.18)) { isOn.toggle() } }
        }
    }
}

extension Toggle where ToggleLabel == Text {
    init(_ title: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}

struct ShadowCheckbox: View {
    @Binding var isOn: Bool
    var label: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isOn ? Theme.ink : Theme.bg)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(isOn ? Color.clear : Theme.line2, lineWidth: 1.2))
                .overlay(Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.bg).opacity(isOn ? 1 : 0))
                .frame(width: 16, height: 16)
            if let label { Text(label).font(.sBodyS).foregroundStyle(Theme.ink) }
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

// MARK: - Progress

struct Spinner: View {
    var size: CGFloat = 14
    var color: Color = Theme.gray
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0.18, to: 1)
            .stroke(color, style: StrokeStyle(lineWidth: max(1.6, size / 8), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

/// Replaces SwiftUI's ProgressView: spinner, or a Shadow progress bar when a value is given.
struct ProgressView<PLabel: View>: View {
    private let value: Double?
    private let label: PLabel
    @Environment(\.controlSize) private var controlSize

    fileprivate init(value: Double?, label: PLabel) {
        self.value = value
        self.label = label
    }

    var body: some View {
        if let value {
            VStack(alignment: .leading, spacing: 6) {
                label.font(.sCaption).foregroundStyle(Theme.gray)
                ProgressBar(value: value)
            }
        } else {
            Spinner(size: controlSize == .mini ? 10 : (controlSize == .small ? 13 : 18))
        }
    }
}

extension ProgressView where PLabel == EmptyView {
    init() { self.init(value: nil, label: EmptyView()) }
    init(value: Double) { self.init(value: Optional(value), label: EmptyView()) }
}

extension ProgressView {
    init(value: Double, @ViewBuilder label: () -> PLabel) { self.init(value: Optional(value), label: label()) }
}

// MARK: - Dropdown

struct Dropdown<T: Hashable>: View {
    private let selection: Binding<T?>
    private let options: [T]
    private let title: (T) -> String
    private let icon: ((T) -> String?)?
    private let dot: ((T) -> Color?)?
    private let noneTitle: String?
    private let width: CGFloat?
    private let compact: Bool
    @Environment(\.overlay) private var overlay
    @State private var frame: CGRect = .zero
    @State private var hover = false

    init(selection: Binding<T>, options: [T], width: CGFloat? = nil, compact: Bool = false,
         icon: ((T) -> String?)? = nil, dot: ((T) -> Color?)? = nil, title: @escaping (T) -> String) {
        self.selection = Binding(get: { selection.wrappedValue }, set: { if let v = $0 { selection.wrappedValue = v } })
        self.options = options
        self.title = title
        self.icon = icon
        self.dot = dot
        self.noneTitle = nil
        self.width = width
        self.compact = compact
    }

    init(selection: Binding<T?>, options: [T], noneTitle: String, width: CGFloat? = nil, compact: Bool = false,
         icon: ((T) -> String?)? = nil, dot: ((T) -> Color?)? = nil, title: @escaping (T) -> String) {
        self.selection = selection
        self.options = options
        self.title = title
        self.icon = icon
        self.dot = dot
        self.noneTitle = noneTitle
        self.width = width
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: 8) {
            if let value = selection.wrappedValue {
                if let d = dot?(value) { Circle().fill(d).frame(width: 7, height: 7) }
                if let i = icon?(value) { Image(systemName: i).font(.system(size: 11)).foregroundStyle(Theme.gray) }
                Text(title(value)).foregroundStyle(Theme.ink)
            } else {
                Text(noneTitle ?? "Choose").foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
        }
        .font(compact ? .sCaption : .sBodyS)
        .lineLimit(1)
        .padding(.horizontal, compact ? 9 : 11)
        .frame(width: width, height: compact ? 28 : 34)
        .background(RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous).fill(hover ? Theme.soft : Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .overlayFrame($frame)
        .onTapGesture { open() }
    }

    private func open() {
        let sel = selection
        let opts = options
        let t = title, i = icon, d = dot, none = noneTitle
        overlay?.showPopup(anchor: frame, width: max(frame.width, 200)) {
            DropdownList(selection: sel, options: opts, noneTitle: none, title: t, icon: i, dot: d)
        }
    }
}

private struct DropdownList<T: Hashable>: View {
    let selection: Binding<T?>
    let options: [T]
    let noneTitle: String?
    let title: (T) -> String
    let icon: ((T) -> String?)?
    let dot: ((T) -> Color?)?
    @Environment(\.popupClose) private var close
    @State private var query = ""
    @FocusState private var focused: Bool

    private var filtered: [T] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? options : options.filter { title($0).localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if options.count > 8 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    TextField("Search", text: $query).textFieldStyle(.plain).font(.sBodyS).focused($focused)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
                .padding(.bottom, 4)
                .onAppear { focused = true }
            }
            if let noneTitle {
                row(label: noneTitle, iconName: nil, color: nil, selected: selection.wrappedValue == nil) {
                    selection.wrappedValue = nil
                }
            }
            ForEach(filtered, id: \.self) { option in
                row(label: title(option), iconName: icon?(option), color: dot?(option), selected: selection.wrappedValue == option) {
                    selection.wrappedValue = option
                }
            }
            if filtered.isEmpty && noneTitle == nil {
                Text("Nothing matches").font(.sCaption).foregroundStyle(Theme.muted).padding(10)
            }
        }
        .padding(5)
    }

    private func row(label: String, iconName: String?, color: Color?, selected: Bool, action: @escaping () -> Void) -> some View {
        HoverRow(selected: selected) {
            HStack(spacing: 9) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                if let iconName { Image(systemName: iconName).font(.system(size: 11)).foregroundStyle(Theme.gray).frame(width: 15) }
                Text(label).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 10)
                if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accentText) }
            }
        } action: {
            action()
            close()
        }
    }
}

/// Row with hover highlight used in lists inside popups.
struct HoverRow<Content: View>: View {
    var selected = false
    var height: CGFloat = 30
    @ViewBuilder var content: Content
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        content
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Theme.soft2 : (selected ? Theme.soft : .clear)))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture { action() }
    }
}

// MARK: - Dates

/// Replaces SwiftUI's DatePicker with a Shadow date button and calendar.
struct DatePicker: View {
    private let title: String
    @Binding private var selection: Date
    private let components: DatePickerComponents

    init(_ title: String, selection: Binding<Date>, displayedComponents: DatePickerComponents = [.date, .hourAndMinute]) {
        self.title = title
        self._selection = selection
        self.components = displayedComponents
    }

    var body: some View {
        HStack(spacing: 8) {
            if !title.isEmpty { Text(title).font(.sBodyS).foregroundStyle(Theme.gray) }
            DateField(date: Binding(get: { selection }, set: { if let d = $0 { selection = d } }),
                      showsTime: components.contains(.hourAndMinute), allowsClear: false)
        }
    }
}

struct DateField: View {
    @Binding var date: Date?
    var showsTime = false
    var allowsClear = true
    var placeholder = "No date"
    var compact = false
    @Environment(\.overlay) private var overlay
    @State private var frame: CGRect = .zero
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "calendar").font(.system(size: 11)).foregroundStyle(Theme.gray)
            Text(label).foregroundStyle(date == nil ? Theme.muted : Theme.ink)
            Spacer(minLength: 2)
        }
        .font(compact ? .sCaption : .sBodyS)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minWidth: 120)
        .frame(height: compact ? 28 : 34)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Theme.soft : Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .overlayFrame($frame)
        .onTapGesture {
            let binding = $date
            let time = showsTime, clear = allowsClear
            overlay?.showPopup(anchor: frame, width: 286) {
                CalendarPanel(selection: binding, showsTime: time, allowsClear: clear)
            }
        }
    }

    private var label: String {
        guard let date else { return placeholder }
        let cal = Calendar.current
        var day: String
        if cal.isDateInToday(date) { day = "Today" }
        else if cal.isDateInTomorrow(date) { day = "Tomorrow" }
        else if cal.isDateInYesterday(date) { day = "Yesterday" }
        else { day = date.formatted(.dateTime.day().month(.abbreviated).year(cal.isDate(date, equalTo: Date(), toGranularity: .year) ? .omitted : .defaultDigits)) }
        if showsTime { day += ", " + date.formatted(date: .omitted, time: .shortened) }
        return day
    }
}

struct CalendarPanel: View {
    @Binding var selection: Date?
    var showsTime: Bool
    var allowsClear: Bool
    @Environment(\.popupClose) private var close
    @State private var month: Date = Date()

    private var cal: Calendar { Calendar.current }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.sBodyStrong).foregroundStyle(Theme.ink)
                Spacer()
                navButton("chevron.left") { shiftMonth(-1) }
                navButton("chevron.right") { shiftMonth(1) }
            }
            let symbols = weekdaySymbols
            HStack(spacing: 0) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.sMicro).foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
                }
            }
            let days = gridDays
            VStack(spacing: 2) {
                ForEach(0..<6, id: \.self) { row in
                    HStack(spacing: 2) {
                        ForEach(0..<7, id: \.self) { col in
                            dayCell(days[row * 7 + col])
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                quick("Today", Date())
                quick("Tomorrow", cal.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                quick("Next week", nextMonday)
            }
            if showsTime {
                MenuDivider()
                HStack(spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(Theme.gray)
                    Text("Time").font(.sBodyS).foregroundStyle(Theme.gray)
                    Spacer()
                    TimeStepper(date: Binding(get: { selection ?? defaultTime(Date()) },
                                              set: { selection = $0 }))
                }
            }
            if allowsClear && selection != nil {
                Button {
                    selection = nil
                    close()
                } label: {
                    Text("Clear date").font(.sBodySStrong).foregroundStyle(Theme.redText).frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .frame(height: 28)
            }
        }
        .padding(14)
        .onAppear { month = selection ?? Date() }
    }

    private func navButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.gray)
                .frame(width: 26, height: 26).background(Circle().fill(Theme.soft))
        }
        .buttonStyle(.plain)
    }

    private func quick(_ title: String, _ day: Date) -> some View {
        Button {
            pick(day)
            if !showsTime { close() }
        } label: {
            Text(title).font(.sCaption).foregroundStyle(Theme.ink)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(Theme.soft))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func dayCell(_ day: Date) -> some View {
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isSelected = selection.map { cal.isDate($0, inSameDayAs: day) } ?? false
        let isToday = cal.isDateInToday(day)
        Text("\(cal.component(.day, from: day))")
            .font(isSelected ? .sBodySStrong : .sBodyS)
            .foregroundStyle(isSelected ? Theme.bg : (inMonth ? Theme.ink : Theme.muted.opacity(0.6)))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Theme.ink : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isToday && !isSelected ? Theme.accent : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                pick(day)
                if !showsTime { close() }
            }
    }

    private func pick(_ day: Date) {
        var comps = cal.dateComponents([.year, .month, .day], from: day)
        let source = selection ?? defaultTime(day)
        let t = cal.dateComponents([.hour, .minute], from: source)
        comps.hour = showsTime ? t.hour : 9
        comps.minute = showsTime ? t.minute : 0
        selection = cal.date(from: comps)
        month = day
    }

    private func defaultTime(_ day: Date) -> Date {
        cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }

    private func shiftMonth(_ delta: Int) {
        month = cal.date(byAdding: .month, value: delta, to: month) ?? month
    }

    private var nextMonday: Date {
        var d = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        while cal.component(.weekday, from: d) != 2 { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
        return d
    }

    private var weekdaySymbols: [String] {
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private var gridDays: [Date] {
        let start = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let weekday = cal.component(.weekday, from: start)
        let lead = (weekday - cal.firstWeekday + 7) % 7
        let gridStart = cal.date(byAdding: .day, value: -lead, to: start) ?? start
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: gridStart) ?? gridStart }
    }
}

/// Hour and minute stepper in Shadow style.
struct TimeStepper: View {
    @Binding var date: Date
    private var cal: Calendar { Calendar.current }

    var body: some View {
        HStack(spacing: 4) {
            unit(value: String(format: "%02d", cal.component(.hour, from: date)),
                 minus: { shift(.hour, -1) }, plus: { shift(.hour, 1) })
            Text(":").font(.sBodyStrong).foregroundStyle(Theme.muted)
            unit(value: String(format: "%02d", cal.component(.minute, from: date)),
                 minus: { shift(.minute, -15) }, plus: { shift(.minute, 15) })
        }
    }

    private func unit(value: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: minus) { Image(systemName: "minus").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 28) }
                .buttonStyle(.plain)
            Text(value).font(.sBodySStrong).monospacedDigit().frame(width: 24)
            Button(action: plus) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 28) }
                .buttonStyle(.plain)
        }
        .foregroundStyle(Theme.ink)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
    }

    private func shift(_ component: Calendar.Component, _ amount: Int) {
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        var total = h * 60 + m
        if component == .minute {
            if total % 15 != 0 {
                total = amount > 0 ? (total / 15 + 1) * 15 : (total / 15) * 15
            } else {
                total += amount
            }
        } else {
            total += amount * 60
        }
        total = min(max(0, total), 23 * 60 + 45)
        date = cal.date(bySettingHour: total / 60, minute: total % 60, second: 0, of: date) ?? date
    }
}

// MARK: - Settings rows and small layout helpers

struct SettingRow<Trailing: View>: View {
    var title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.sBodyStrong).foregroundStyle(Theme.ink)
                if let detail {
                    Text(detail).font(.sCaption).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            trailing
        }
        .padding(.vertical, 12)
    }
}

struct SettingSwitchRow: View {
    var title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) { ShadowSwitch(isOn: $isOn) }
    }
}

/// Small grey caption used above form fields.
struct FieldCaption: View {
    var text: String
    var body: some View {
        Text(text).font(.sCaptionStrong).foregroundStyle(Theme.gray)
    }
}

/// Icon-only round button used in toolbars.
struct RoundIconButton: View {
    var icon: String
    var help: String = ""
    var tint: Color = Theme.gray
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? Theme.soft2 : Theme.soft))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}
