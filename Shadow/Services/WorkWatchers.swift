import Foundation
import AppKit
import AVFoundation
import SwiftData
import UserNotifications
import ServiceManagement

// MARK: - Figma helper

/// Notices which Figma file is open (window title via Accessibility) and keeps time per file.
/// Suggestions only: nothing is logged until you add it.
@MainActor
@Observable
final class FigmaHelper {
    static let shared = FigmaHelper()
    static let bundleIDs: Set<String> = ["com.figma.Desktop", "com.figma.agent"]

    private(set) var currentFile: String?
    private var timer: Timer?
    private var active: WorkSession?
    var container: ModelContainer?

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "figmaHelper") }
    static var workKeywords: [String] {
        (UserDefaults.standard.string(forKey: "figmaWorkKeywords") ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }
    static var ignoreKeywords: [String] {
        (UserDefaults.standard.string(forKey: "figmaIgnoreKeywords") ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    func start(container: ModelContainer) {
        self.container = container
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { FigmaHelper.shared.tick() }
        }
    }

    private func tick() {
        guard Self.enabled, let container else { currentFile = nil; return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bid = app.bundleIdentifier, Self.bundleIDs.contains(bid),
              let title = Self.windowTitle(pid: app.processIdentifier) else {
            currentFile = nil
            return
        }
        var file = title
        for suffix in [" – Figma", " - Figma", " — Figma"] where file.hasSuffix(suffix) { file = String(file.dropLast(suffix.count)) }
        file = file.trimmingCharacters(in: .whitespaces)
        guard !file.isEmpty, file != "Figma", file != "Home", file != "Recents", file != "Drafts" else { currentFile = nil; return }
        let lower = file.lowercased()
        if Self.ignoreKeywords.contains(where: { lower.contains($0) }) { currentFile = nil; return }
        currentFile = file

        let context = container.mainContext
        let now = Date()
        if let s = active, s.fileName == file, now.timeIntervalSince(s.end) < 120 {
            s.end = now
        } else {
            let keywords = Self.workKeywords
            let space: Space = keywords.isEmpty || keywords.contains(where: { lower.contains($0) }) ? .work : .personal
            let s = WorkSession(fileName: file, space: space)
            s.start = now.addingTimeInterval(-15)
            s.end = now
            context.insert(s)
            active = s
        }
        try? context.save()
    }

    static func windowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    struct FileTime: Identifiable {
        var file: String
        var seconds: Double
        var ids: [UUID]
        var logged: Bool
        var id: String { file }
    }

    /// Today's time per file in a space.
    static func summary(sessions: [WorkSession], day: Date, space: Space) -> [FileTime] {
        let cal = Calendar.current
        var map: [String: FileTime] = [:]
        for s in sessions where s.spaceRaw == space.rawValue && cal.isDate(s.start, inSameDayAs: day) {
            var e = map[s.fileName] ?? FileTime(file: s.fileName, seconds: 0, ids: [], logged: true)
            e.seconds += s.seconds
            e.ids.append(s.id)
            e.logged = e.logged && s.logged
            map[s.fileName] = e
        }
        return map.values.filter { $0.seconds >= 120 }.sorted { $0.seconds > $1.seconds }
    }
}

// MARK: - Screenshot inbox

/// Watches the screenshots folder and collects new screenshots (with OCR text) into an inbox.
@MainActor
@Observable
final class ScreenshotInbox {
    static let shared = ScreenshotInbox()
    private var timer: Timer?
    private var seen: Set<String> = []
    var container: ModelContainer?
    private(set) var watching: URL?

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "screenshotInbox") }

    nonisolated static var storeFolder: URL {
        let dir = FileStore.appSupport.appendingPathComponent("Screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var sourceFolder: URL {
        if let custom = UserDefaults.standard.string(forKey: "screenshotFolder"), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            return URL(fileURLWithPath: (loc as NSString).expandingTildeInPath)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    func start(container: ModelContainer) {
        self.container = container
        timer?.invalidate()
        guard Self.enabled else { watching = nil; return }
        let folder = Self.sourceFolder
        watching = folder
        // Only screenshots taken from now on (and the last hour) are collected.
        let since = UserDefaults.standard.object(forKey: "screenshotSince") as? Date ?? Date().addingTimeInterval(-3600)
        UserDefaults.standard.set(since, forKey: "screenshotSince")
        let existing = (try? container.mainContext.fetch(FetchDescriptor<ScreenshotItem>())) ?? []
        seen = Set(existing.map(\.originalPath))
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { ScreenshotInbox.shared.scan() }
        }
        scan()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        watching = nil
    }

    private func scan() {
        guard let container, let folder = watching else { return }
        let since = UserDefaults.standard.object(forKey: "screenshotSince") as? Date ?? Date()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) else { return }
        for url in items {
            let name = url.lastPathComponent
            let lower = name.lowercased()
            guard ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased()),
                  lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("cleanshot") || lower.hasPrefix("capture"),
                  !seen.contains(url.path) else { continue }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            guard created >= since else { seen.insert(url.path); continue }
            seen.insert(url.path)
            add(url, created: created, container: container)
        }
    }

    private func add(_ url: URL, created: Date, container: ModelContainer) {
        let context = container.mainContext
        let stored = UUID().uuidString + "." + url.pathExtension.lowercased()
        let dest = Self.storeFolder.appendingPathComponent(stored)
        guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { return }
        let space = Space(rawValue: UserDefaults.standard.string(forKey: "currentSpace") ?? "work") ?? .work
        let item = ScreenshotItem(fileName: stored, originalPath: url.path, space: space)
        item.takenAt = created
        context.insert(item)
        try? context.save()
        Task.detached {
            let text: String
            if let image = NSImage(contentsOf: dest)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                text = (try? TextExtractor.ocr(image)) ?? ""
            } else {
                text = ""
            }
            await MainActor.run {
                item.ocrText = text
                try? context.save()
            }
        }
    }
}

// MARK: - Permissions

enum Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case microphone, screen, accessibility, notifications
        var id: String { rawValue }
        var title: String {
            switch self {
            case .microphone: return "Microphone"
            case .screen: return "Screen & System Audio Recording"
            case .accessibility: return "Accessibility"
            case .notifications: return "Notifications"
            }
        }
        var why: String {
            switch self {
            case .microphone: return "Meeting notes and dictation hear your voice. Audio stays on this Mac."
            case .screen: return "Hears the other people in a call, saves slides and optional window recordings."
            case .accessibility: return "Types dictation into other apps, rewrites selected text, reads the open Figma file name."
            case .notifications: return "Task reminders, “meeting notes ready” and call detection."
            }
        }
        var icon: String {
            switch self {
            case .microphone: return "mic"
            case .screen: return "rectangle.dashed.badge.record"
            case .accessibility: return "accessibility"
            case .notifications: return "bell.badge"
            }
        }
        var settingsURL: URL {
            let anchor: String
            switch self {
            case .microphone: anchor = "Privacy_Microphone"
            case .screen: anchor = "Privacy_ScreenCapture"
            case .accessibility: anchor = "Privacy_Accessibility"
            case .notifications: return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    static func isGranted(_ kind: Kind) async -> Bool {
        switch kind {
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .screen: return CGPreflightScreenCaptureAccess()
        case .accessibility: return AXIsProcessTrusted()
        case .notifications:
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }
    }

    static func request(_ kind: Kind) async {
        switch kind {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                NSWorkspace.shared.open(kind.settingsURL)
            }
        case .screen:
            if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(kind.settingsURL) }
        case .accessibility:
            TextInserter.requestTrust()
            NSWorkspace.shared.open(kind.settingsURL)
        case .notifications:
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if !granted { NSWorkspace.shared.open(kind.settingsURL) }
        }
    }
}

enum LaunchAtLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {}
    }
}

// MARK: - Planner scheduling

@MainActor
enum PlannerService {
    static var dayStartHour: Int { UserDefaults.standard.object(forKey: "plannerStart") as? Int ?? 9 }
    static var dayEndHour: Int { UserDefaults.standard.object(forKey: "plannerEnd") as? Int ?? 18 }

    /// Fills free time this week with open tasks: overdue and urgent first, then by due date.
    static func autoPlan(week: [Date], tasks: [TaskItem], blocks: [PlanBlock], space: Space, context: ModelContext) -> Int {
        let cal = Calendar.current
        let planned = Set(blocks.compactMap(\.taskID))
        let candidates = tasks.filter { !$0.isDone && $0.spaceRaw == space.rawValue && !planned.contains($0.id) }
            .sorted { a, b in
                if a.isOverdue != b.isOverdue { return a.isOverdue }
                if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
                return (a.dueDate ?? .distantFuture) < (b.dueDate ?? .distantFuture)
            }
        var added = 0
        var busy: [Date: [(Date, Date)]] = [:]
        for b in blocks { busy[cal.startOfDay(for: b.start), default: []].append((b.start, b.end)) }
        let now = Date()
        for task in candidates {
            let minutes = task.estimateMinutes > 0 ? min(task.estimateMinutes, 240) : 60
            var placed = false
            for day in week where !placed {
                if cal.startOfDay(for: day) < cal.startOfDay(for: now) { continue }
                if let due = task.dueDate, cal.startOfDay(for: day) > cal.startOfDay(for: due), !task.isOverdue { break }
                guard let open = cal.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: day),
                      let close = cal.date(bySettingHour: dayEndHour, minute: 0, second: 0, of: day) else { continue }
                var slot = max(open, cal.isDateInToday(day) ? roundUp(now) : open)
                let taken = (busy[cal.startOfDay(for: day)] ?? []).sorted { $0.0 < $1.0 }
                for (s, e) in taken where slot.addingTimeInterval(Double(minutes) * 60) > s && slot < e { slot = max(slot, e) }
                // Second pass in case moving past one block collides with a later one.
                for (s, e) in taken where slot.addingTimeInterval(Double(minutes) * 60) > s && slot < e { slot = max(slot, e) }
                let end = slot.addingTimeInterval(Double(minutes) * 60)
                if end <= close {
                    let block = PlanBlock(title: task.title, start: slot, minutes: minutes, space: space, taskID: task.id)
                    context.insert(block)
                    busy[cal.startOfDay(for: day), default: []].append((slot, end))
                    if cal.isDateInToday(day) { task.plannedFor = day }
                    placed = true
                    added += 1
                }
            }
        }
        try? context.save()
        return added
    }

    static func roundUp(_ date: Date) -> Date {
        let cal = Calendar.current
        let m = cal.component(.minute, from: date)
        let add = (15 - m % 15) % 15
        let d = cal.date(byAdding: .minute, value: add, to: date) ?? date
        return cal.date(bySetting: .second, value: 0, of: d) ?? d
    }
}
