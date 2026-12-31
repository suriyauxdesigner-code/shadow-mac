import SwiftUI
import AppKit

/// Shadow draws its own menus, dropdowns, dialogs and toasts inside the window
/// (no macOS popovers, sheets or system menus). Every window root uses `.overlayHost()`.
let overlaySpace = "shadowOverlay"

enum PopupEdge {
    case below, belowTrailing, right, at
}

@MainActor
@Observable
final class OverlayCenter {
    struct Popup: Identifiable {
        let id = UUID()
        var anchor: CGRect
        var width: CGFloat?
        var edge: PopupEdge
        var content: AnyView
        var onClose: (() -> Void)?
    }

    struct Modal: Identifiable {
        let id: UUID
        var width: CGFloat?
        var dismissable: Bool
        var content: AnyView
        var onClose: (() -> Void)?
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var icon: String
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    var popups: [Popup] = []
    var modals: [Modal] = []
    var toast: Toast?

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var monitor: Any?

    // MARK: Popups

    @discardableResult
    func showPopup<V: View>(anchor: CGRect, width: CGFloat? = nil, edge: PopupEdge = .below,
                            keepUpTo level: Int? = nil, onClose: (() -> Void)? = nil,
                            @ViewBuilder content: () -> V) -> UUID {
        if let level {
            let keep = max(0, min(popups.count, level + 1))
            let removed = popups.suffix(from: keep)
            removed.forEach { $0.onClose?() }
            popups = Array(popups.prefix(keep))
        } else {
            closeAllPopups()
        }
        let popup = Popup(anchor: anchor, width: width, edge: edge, content: AnyView(content()), onClose: onClose)
        withAnimation(.easeOut(duration: 0.12)) { popups.append(popup) }
        return popup.id
    }

    func closePopup(_ id: UUID) {
        guard let index = popups.firstIndex(where: { $0.id == id }) else { return }
        let removed = popups.suffix(from: index)
        removed.forEach { $0.onClose?() }
        withAnimation(.easeOut(duration: 0.1)) { popups = Array(popups.prefix(index)) }
    }

    func closeTopPopup() {
        guard let last = popups.last else { return }
        closePopup(last.id)
    }

    func closeAllPopups() {
        guard !popups.isEmpty else { return }
        popups.forEach { $0.onClose?() }
        withAnimation(.easeOut(duration: 0.1)) { popups.removeAll() }
    }

    // MARK: Modals

    @discardableResult
    func present<V: View>(id: UUID = UUID(), width: CGFloat? = nil, dismissable: Bool = true,
                          onClose: (() -> Void)? = nil, @ViewBuilder content: () -> V) -> UUID {
        closeAllPopups()
        let modal = Modal(id: id, width: width, dismissable: dismissable, content: AnyView(content()), onClose: onClose)
        withAnimation(.spring(duration: 0.22)) { modals.append(modal) }
        return id
    }

    func dismissModal(_ id: UUID, notify: Bool = true) {
        guard let index = modals.firstIndex(where: { $0.id == id }) else { return }
        let modal = modals[index]
        closeAllPopups()
        withAnimation(.easeOut(duration: 0.15)) { _ = modals.remove(at: index) }
        if notify { modal.onClose?() }
    }

    func dismissTopModal() {
        guard let last = modals.last else { return }
        dismissModal(last.id)
    }

    // MARK: Toasts and confirmations

    func showToast(_ text: String, icon: String = "checkmark.circle.fill") {
        let toast = Toast(text: text, icon: icon)
        withAnimation(.spring(duration: 0.25)) { self.toast = toast }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self.toast?.id == toast.id {
                withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
            }
        }
    }

    /// One-line text question ("Name this view").
    func prompt(_ title: String, message: String, placeholder: String, initial: String = "", confirmTitle: String,
                action: @escaping (String) -> Void) {
        let id = UUID()
        present(id: id, width: 440) {
            PromptDialog(title: title, message: message, placeholder: placeholder, text: initial, confirmTitle: confirmTitle,
                         onCancel: { [weak self] in self?.dismissModal(id) },
                         onConfirm: { [weak self] value in self?.dismissModal(id); action(value) })
        }
    }

    func confirm(_ title: String, message: String, confirmTitle: String, destructive: Bool = false,
                 action: @escaping () -> Void) {
        let id = UUID()
        present(id: id, width: 420) {
            ConfirmDialog(title: title, message: message, confirmTitle: confirmTitle, destructive: destructive,
                          onCancel: { [weak self] in self?.dismissModal(id) },
                          onConfirm: { [weak self] in self?.dismissModal(id); action() })
        }
    }

    // MARK: Keyboard (Esc closes the top layer)

    func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let eventWindow = event.window
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if let window = self.window, let eventWindow, window !== eventWindow { return false }
                if !self.popups.isEmpty { self.closeTopPopup(); return true }
                if let top = self.modals.last, top.dismissable { self.dismissModal(top.id); return true }
                return false
            }
            return consumed ? nil : event
        }
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: - Environment

struct CloseAction {
    var action: () -> Void = {}
    func callAsFunction() { action() }
}

private struct OverlayKey: EnvironmentKey { static let defaultValue: OverlayCenter? = nil }
private struct CloseModalKey: EnvironmentKey { static let defaultValue = CloseAction() }
private struct PopupCloseKey: EnvironmentKey { static let defaultValue = CloseAction() }
private struct PopupLevelKey: EnvironmentKey { static let defaultValue: Int? = nil }
private struct InMenuKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var overlay: OverlayCenter? {
        get { self[OverlayKey.self] }
        set { self[OverlayKey.self] = newValue }
    }
    /// Closes the Shadow dialog this view is shown in (replaces `dismiss` for Shadow dialogs).
    var closeModal: CloseAction {
        get { self[CloseModalKey.self] }
        set { self[CloseModalKey.self] = newValue }
    }
    /// Closes every open Shadow popup (menus, dropdowns).
    var popupClose: CloseAction {
        get { self[PopupCloseKey.self] }
        set { self[PopupCloseKey.self] = newValue }
    }
    var popupLevel: Int? {
        get { self[PopupLevelKey.self] }
        set { self[PopupLevelKey.self] = newValue }
    }
    var inShadowMenu: Bool {
        get { self[InMenuKey.self] }
        set { self[InMenuKey.self] = newValue }
    }
}

// MARK: - Host

struct OverlayHost: ViewModifier {
    @State private var center = OverlayCenter()

    func body(content: Content) -> some View {
        content
            .environment(\.overlay, center)
            .overlay { OverlayLayers(center: center).environment(\.overlay, center) }
            .coordinateSpace(.named(overlaySpace))
            .background(WindowReader { window in center.window = window })
            .onAppear { center.installMonitor() }
            .onDisappear { center.removeMonitor() }
    }
}

extension View {
    func overlayHost() -> some View { modifier(OverlayHost()) }

    /// Reports this view's frame in the overlay coordinate space.
    func overlayFrame(_ frame: Binding<CGRect>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(overlaySpace)) } action: { frame.wrappedValue = $0 }
    }
}

struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in onWindow(view?.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in onWindow(view?.window) }
    }
}

private struct OverlayLayers: View {
    var center: OverlayCenter

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(overlaySpace)).origin
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                ForEach(center.modals) { modal in
                    ModalLayer(modal: modal, center: center, container: size)
                        .transition(.opacity)
                }
                if !center.popups.isEmpty {
                    Color.black.opacity(0.001)
                        .frame(width: size.width, height: size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { center.closeAllPopups() }
                }
                ForEach(Array(center.popups.enumerated()), id: \.element.id) { index, popup in
                    PopupLayer(popup: popup, origin: origin, container: size)
                        .environment(\.popupLevel, index)
                        .environment(\.popupClose, CloseAction { center.closeAllPopups() })
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
                if let toast = center.toast {
                    ToastView(toast: toast)
                        .frame(width: size.width, height: size.height, alignment: .bottom)
                        .padding(.bottom, 26)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .allowsHitTesting(!center.modals.isEmpty || !center.popups.isEmpty)
    }
}

private struct ModalLayer: View {
    let modal: OverlayCenter.Modal
    let center: OverlayCenter
    let container: CGSize

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture { if modal.dismissable { center.dismissModal(modal.id) } }
            modal.content
                .environment(\.closeModal, CloseAction { center.dismissModal(modal.id) })
                .frame(width: modal.width)
                .frame(maxHeight: max(200, container.height - 60))
                // Hug the content: short dialogs stay short, long sheets stop at the window height and scroll.
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 30, y: 14)
        }
        .frame(width: container.width, height: container.height)
    }
}

private struct PopupLayer: View {
    let popup: OverlayCenter.Popup
    let origin: CGPoint
    let container: CGSize
    @State private var size: CGSize = .zero

    var body: some View {
        let a = popup.anchor.offsetBy(dx: -origin.x, dy: -origin.y)
        let pos = position(anchor: a)
        PopupCard(maxHeight: max(160, min(460, container.height - 24))) { popup.content }
            .frame(width: popup.width)
            .fixedSize(horizontal: popup.width == nil, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: pos.x, y: pos.y)
            .opacity(size == .zero ? 0 : 1)
    }

    private func position(anchor a: CGRect) -> CGPoint {
        let w = size.width, h = size.height
        var x: CGFloat
        var y: CGFloat
        switch popup.edge {
        case .below:
            x = a.minX; y = a.maxY + 6
            if y + h > container.height - 8 { y = a.minY - 6 - h }
        case .belowTrailing:
            x = a.maxX - w; y = a.maxY + 6
            if y + h > container.height - 8 { y = a.minY - 6 - h }
        case .right:
            x = a.maxX + 4; y = a.minY - 5
            if x + w > container.width - 8 { x = a.minX - w - 4 }
            if y + h > container.height - 8 { y = container.height - 8 - h }
        case .at:
            x = a.minX; y = a.minY
            if x + w > container.width - 8 { x = a.minX - w }
            if y + h > container.height - 8 { y = a.minY - h }
        }
        x = min(max(8, x), max(8, container.width - w - 8))
        y = min(max(8, y), max(8, container.height - h - 8))
        return CGPoint(x: x, y: y)
    }
}

/// The card every popup sits on, with scrolling only when the content is taller than the window allows.
private struct PopupCard<C: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: C
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollIndicators(contentHeight > maxHeight ? .automatic : .never)
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
    }
}

private struct ToastView: View {
    let toast: OverlayCenter.Toast
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.icon).font(.system(size: 13)).foregroundStyle(Theme.accent)
            Text(toast.text).font(.sBodySStrong).foregroundStyle(Theme.invFg)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Capsule().fill(Theme.inv))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
    }
}

struct ConfirmDialog: View {
    var title: String
    var message: String
    var confirmTitle: String
    var destructive: Bool
    var onCancel: () -> Void
    var onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: destructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(destructive ? Theme.redText : Theme.accentText)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(destructive ? Theme.redSoft : Theme.accentSoft))
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.sTitleM).foregroundStyle(Theme.ink)
                    Text(message).font(.sBodyS).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.shadowSecondary)
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(ShadowButtonStyle(kind: destructive ? .danger : .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }
}

struct PromptDialog: View {
    var title: String
    var message: String
    var placeholder: String
    @State var text: String
    var confirmTitle: String
    var onCancel: () -> Void
    var onConfirm: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.sTitleM).foregroundStyle(Theme.ink)
                Text(message).font(.sBodyS).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
            }
            TextField(placeholder, text: $text).textFieldStyle(.shadow)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.shadowSecondary)
                Button(confirmTitle) { submit() }
                    .buttonStyle(.shadowPrimary)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
    }

    private func submit() {
        let v = text.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { onConfirm(v) }
    }
}

// MARK: - Dialog building blocks

/// Standard Shadow dialog layout: title row with close button, content, optional footer.
struct DialogFrame<Content: View, Footer: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    @Environment(\.closeModal) private var close

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.sTitleL).foregroundStyle(Theme.ink)
                    if let subtitle { Text(subtitle).font(.sBodyS).foregroundStyle(Theme.gray) }
                }
                Spacer()
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.gray)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.soft))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
            content
            footer
        }
    }
}

extension DialogFrame where Footer == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
        self.footer = EmptyView()
    }
}

// MARK: - Sheet / popover replacements

private struct ShadowSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var width: CGFloat?
    var sheet: () -> SheetContent
    @Environment(\.overlay) private var overlay
    @State private var modalID: UUID?

    func body(content: Content) -> some View {
        content.onChange(of: isPresented, initial: true) { _, show in
            if show, modalID == nil {
                let binding = $isPresented
                modalID = overlay?.present(width: width, onClose: { binding.wrappedValue = false }) { sheet() }
            } else if !show, let id = modalID {
                modalID = nil
                overlay?.dismissModal(id, notify: false)
            }
            if !show { modalID = nil }
        }
    }
}

private struct ShadowSheetItemModifier<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    var width: CGFloat?
    var sheet: (Item) -> SheetContent
    @Environment(\.overlay) private var overlay
    @State private var modalID: UUID?

    func body(content: Content) -> some View {
        content.onChange(of: item.map { AnyHashable($0.id) }, initial: true) { _, _ in
            if let id = modalID {
                modalID = nil
                overlay?.dismissModal(id, notify: false)
            }
            if let value = item {
                let binding = $item
                modalID = overlay?.present(width: width, onClose: { binding.wrappedValue = nil }) { sheet(value) }
            }
        }
    }
}

private struct ShadowPopoverModifier<PopContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var width: CGFloat?
    var popover: () -> PopContent
    @Environment(\.overlay) private var overlay
    @State private var frame: CGRect = .zero
    @State private var popupID: UUID?

    func body(content: Content) -> some View {
        content
            .overlayFrame($frame)
            .onChange(of: isPresented) { _, show in
                if show {
                    let binding = $isPresented
                    popupID = overlay?.showPopup(anchor: frame, width: width, edge: .belowTrailing,
                                                 onClose: { binding.wrappedValue = false }) { popover() }
                } else if let id = popupID {
                    popupID = nil
                    overlay?.closePopup(id)
                }
            }
    }
}

private struct ShadowContextMenuModifier<Items: View>: ViewModifier {
    var items: () -> Items
    @Environment(\.overlay) private var overlay
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .overlayFrame($frame)
            .overlay(RightClickCatcher { point in
                let anchor = CGRect(x: frame.minX + point.x, y: frame.minY + point.y, width: 1, height: 1)
                overlay?.showPopup(anchor: anchor, width: 230, edge: .at) { MenuList { items() } }
            })
    }
}

extension View {
    func shadowSheet<C: View>(isPresented: Binding<Bool>, width: CGFloat? = nil, @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(ShadowSheetModifier(isPresented: isPresented, width: width, sheet: content))
    }

    func shadowSheet<Item: Identifiable, C: View>(item: Binding<Item?>, width: CGFloat? = nil, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        modifier(ShadowSheetItemModifier(item: item, width: width, sheet: content))
    }

    func shadowPopover<C: View>(isPresented: Binding<Bool>, width: CGFloat? = nil, @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(ShadowPopoverModifier(isPresented: isPresented, width: width, popover: content))
    }

    /// Right-click (or control-click) menu drawn in Shadow's own style.
    func shadowContextMenu<C: View>(@ViewBuilder _ items: @escaping () -> C) -> some View {
        modifier(ShadowContextMenuModifier(items: items))
    }
}

/// Catches right-clicks without blocking normal clicks and scrolling.
struct RightClickCatcher: NSViewRepresentable {
    var onRightClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onRightClick = onRightClick
    }

    final class CatcherView: NSView {
        var onRightClick: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            switch event.type {
            case .rightMouseDown, .rightMouseUp:
                return super.hitTest(point)
            case .leftMouseDown where event.modifierFlags.contains(.control):
                return super.hitTest(point)
            default:
                return nil
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            onRightClick?(convert(event.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                onRightClick?(convert(event.locationInWindow, from: nil))
            }
        }
    }
}
