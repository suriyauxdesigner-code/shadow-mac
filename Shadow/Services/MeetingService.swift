import Foundation
import AppKit
import ApplicationServices
import CoreAudio
import SwiftData
import UserNotifications

/// Which other apps are using the microphone right now (CoreAudio process list, macOS 14+).
enum MicUsage {
    struct User: Hashable {
        var pid: pid_t
        var bundleID: String
        var name: String
    }

    /// - Parameter titles: look up window titles to name Meet/Zoom/Teams calls (Accessibility). Skipped while recording.
    static func currentUsers(titles: Bool = true) -> [User] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var users: [User] = []
        for id in ids {
            guard uint32(id, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            let pid = pid_t(Int32(bitPattern: uint32(id, kAudioProcessPropertyPID)))
            if pid == me || pid <= 0 { continue }
            let bundle = string(id, kAudioProcessPropertyBundleID) ?? ""
            // Browsers capture the mic in helper processes (Chrome "Helper", Safari's WebKit GPU process…).
            // Walk up to the app that owns the helper so Google Meet in Chrome/Safari/Arc/Edge is recognised.
            guard let owner = owningApp(pid: pid, bundle: bundle) else { continue }
            let bid = owner.bundleIdentifier ?? bundle
            if bid.hasPrefix("com.apple.") && !bid.contains("FaceTime") && bid != "com.apple.Safari" { continue }
            if owner.processIdentifier == me { continue }
            var name = owner.localizedName ?? bundle
            if titles, let title = windowTitle(owner.processIdentifier)?.lowercased() {
                if title.contains("meet") && (title.contains("google") || title.hasPrefix("meet")) { name = "Google Meet" }
                else if title.contains("zoom") { name = "Zoom" }
                else if title.contains("teams") { name = "Teams" }
            }
            if !users.contains(where: { $0.pid == owner.processIdentifier }) {
                users.append(User(pid: owner.processIdentifier, bundleID: bid, name: name))
            }
        }
        return users
    }

    /// The regular app behind a (helper) process.
    static func owningApp(pid: pid_t, bundle: String) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<6 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular { return app }
            let parent = parentPID(current)
            if parent <= 1 { break }
            current = parent
        }
        // Helpers launched by launchd: match by bundle prefix (com.google.Chrome.helper → com.google.Chrome).
        var base = bundle
        if let r = base.range(of: ".helper", options: .caseInsensitive) { base = String(base[..<r.lowerBound]) }
        if base.hasPrefix("com.apple.WebKit") { base = "com.apple.Safari" }
        if base.hasPrefix("org.mozilla") { base = "org.mozilla.firefox" }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: base).first { return app }
        // WebKit apps other than Safari (e.g. a web view in another app): use the frontmost regular app.
        if bundle.hasPrefix("com.apple.WebKit"), let front = NSWorkspace.shared.frontmostApplication { return front }
        return NSRunningApplication(processIdentifier: pid)
    }

    private static func parentPID(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    /// A meeting name from the call window, e.g. "Meet – Weekly sync – Google Chrome" → "Weekly sync".
    static func meetingTitle(_ pid: pid_t) -> String? {
        guard var t = windowTitle(pid) else { return nil }
        for junk in [" - Google Chrome", " – Google Chrome", " - Microsoft Edge", " — Arc", " - Brave", " – Brave", "Meet - ", "Meet – ", "Meet: "] {
            t = t.replacingOccurrences(of: junk, with: "")
        }
        t = t.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        if t.isEmpty || lower == "meet" || lower == "google meet" || lower.hasPrefix("zoom") || t.count > 80 { return nil }
        // Meet codes like abc-defg-hij aren't useful names.
        if t.range(of: "^[a-z]{3}-[a-z]{4}-[a-z]{3}$", options: .regularExpression) != nil { return nil }
        return t
    }

    /// Title of the app's front window (e.g. "Meet – Weekly sync"), via Accessibility when allowed.
    static func windowTitle(_ pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // A busy browser can take seconds to answer; never wait long for a title.
        AXUIElementSetMessagingTimeout(app, 0.4)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let win,
              CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static let knownCallApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.apple.FaceTime": "FaceTime",
        "com.cisco.webexmeetingsapp": "Webex",
        "Cisco-Systems.Spark": "Webex",
        "com.hnc.Discord": "Discord",
        "com.google.Chrome": "Google Meet (Chrome)",
        "com.google.Chrome.beta": "Google Meet (Chrome)",
        "com.google.Chrome.canary": "Google Meet (Chrome)",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera",
        "com.openai.chat": "ChatGPT",
        "com.apple.Safari": "Safari",
        "company.thebrowser.Browser": "Arc",
        "com.microsoft.edgemac": "Edge",
        "org.mozilla.firefox": "Firefox",
        "com.brave.Browser": "Brave",
        "net.whatsapp.WhatsApp": "WhatsApp",
    ]
}

/// Records meetings (no bot joins the call): your mic + the call's audio, optional window recording and slides.
/// Detects calls by watching which apps use the mic, asks first, and stops by itself when the call ends.
@MainActor
@Observable
final class MeetingRecorder {
    static let shared = MeetingRecorder()

    private(set) var current: Meeting?
    private(set) var startedAt: Date?
    private(set) var level: Float = 0
    private(set) var othersLevel: Float = 0
    private(set) var detectedApp: MicUsage.User?
    var lastError: String?

    private(set) var isPaused = false
    private(set) var isMuted = false
    private(set) var videoOn = false
    private(set) var liveLines: [TranscriptLine] = []
    private(set) var liveNote = ""
    var videoProblem: String?

    private var mic: MicRecorder?
    private var system: SystemCapture?
    private var timer: Timer?
    private var liveTimer: Timer?
    private var meterTimer: Timer?
    private var liveBuffers: [String: [Float]] = [:]
    private var liveConsumed: [String: Int] = [:]
    private var liveBusy = false
    private var quietSince: Date?
    private var dismissedPIDs: Set<pid_t> = []
    private var promptOpen = false
    private var autoStopEnabledForCurrent = false
    var container: ModelContainer?

    var isRecording: Bool { current != nil }

    static var detectEnabled: Bool {
        guard UserDefaults.standard.object(forKey: "meetingDetect") as? Bool ?? true else { return false }
        // Menu bar → Pause detection (1 hour or until tomorrow).
        let until = UserDefaults.standard.double(forKey: "detectionPausedUntil")
        return until == 0 || Date().timeIntervalSince1970 > until
    }

    static func pauseDetection(until date: Date?) {
        UserDefaults.standard.set(date?.timeIntervalSince1970 ?? 0, forKey: "detectionPausedUntil")
    }

    static var detectionPausedUntil: Date? {
        let t = UserDefaults.standard.double(forKey: "detectionPausedUntil")
        return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    static var autoStart: Bool { UserDefaults.standard.bool(forKey: "meetingAutoStart") }
    static var autoStop: Bool { UserDefaults.standard.object(forKey: "meetingAutoStop") as? Bool ?? true }
    static var recordScreen: Bool { UserDefaults.standard.bool(forKey: "meetingRecordScreen") }
    static var wholeScreen: Bool { UserDefaults.standard.string(forKey: "meetingVideoScope") == "screen" }
    static var liveTranscript: Bool { UserDefaults.standard.object(forKey: "meetingLiveTranscript") as? Bool ?? true }
    static var captureSlides: Bool { UserDefaults.standard.object(forKey: "meetingSlides") as? Bool ?? true }
    static var anyApp: Bool { UserDefaults.standard.bool(forKey: "meetingAnyApp") }

    func startMonitoring(container: ModelContainer) {
        self.container = container
        // Accessibility calls wait up to 6 s by default when an app is busy; Shadow never needs more than 1 s.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        FloatingPanels.shared.followActiveScreen()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { MeetingRecorder.shared.tick() }
        }
        recoverInterrupted()
    }

    @ObservationIgnored private var scanning = false

    /// Every 3 s: looks for apps using the mic. The scan runs off the main thread so a slow browser
    /// can never freeze Shadow.
    private func tick() {
        level = mic?.level ?? 0
        othersLevel = system?.level ?? 0
        guard !scanning else { return }
        scanning = true
        let wantTitles = !isRecording
        Task.detached(priority: .utility) {
            let users = MicUsage.currentUsers(titles: wantTitles)
            await MainActor.run {
                MeetingRecorder.shared.scanning = false
                MeetingRecorder.shared.handle(users)
            }
        }
    }

    private func handle(_ users: [MicUsage.User]) {

        if isRecording {
            // Auto-stop once no other app has used the mic for 20 seconds.
            guard autoStopEnabledForCurrent else { return }
            if users.isEmpty {
                if quietSince == nil { quietSince = Date() }
                if let q = quietSince, Date().timeIntervalSince(q) > 20 {
                    Task { await stop(reason: "The call ended, so Shadow stopped recording.") }
                }
            } else {
                quietSince = nil
            }
            return
        }

        guard Self.detectEnabled else { return }
        let candidates = users.filter { Self.anyApp || $0.name == "Google Meet" || MicUsage.knownCallApps[$0.bundleID] != nil }
        dismissedPIDs = dismissedPIDs.intersection(Set(users.map(\.pid)))
        guard let user = candidates.first(where: { !dismissedPIDs.contains($0.pid) }) else {
            if detectedApp != nil { detectedApp = nil; FloatingPanels.shared.hideMeetingPrompt() }
            return
        }
        if detectedApp?.pid == user.pid { return }
        // Settings → Recording etiquette → Never record.
        let words = (UserDefaults.standard.string(forKey: "neverRecord") ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        detectedApp = user
        if !words.isEmpty {
            let pid = user.pid
            Task {
                let title = await Task.detached(priority: .utility) { MicUsage.meetingTitle(pid) }.value?.lowercased() ?? ""
                if words.contains(where: title.contains), MeetingRecorder.shared.detectedApp?.pid == pid {
                    MeetingRecorder.shared.dismissedPIDs.insert(pid)
                    MeetingRecorder.shared.detectedApp = nil
                    FloatingPanels.shared.hideMeetingPrompt()
                }
            }
        }
        if Self.autoStart {
            Task { await start(appName: user.name, bundleID: user.bundleID, auto: true) }
        } else {
            FloatingPanels.shared.showMeetingPrompt(appName: user.name == "Google Meet" ? "Google Meet" : (MicUsage.knownCallApps[user.bundleID] ?? user.name))
            Notifier.post(title: "\(user.name) is using your mic", body: "Want Shadow to take notes? Open the prompt at the top of your screen.")
        }
    }

    func dismissDetection() {
        if let d = detectedApp { dismissedPIDs.insert(d.pid) }
        detectedApp = nil
        FloatingPanels.shared.hideMeetingPrompt()
    }

    func acceptDetection(video: Bool? = nil) {
        guard let d = detectedApp else { return }
        FloatingPanels.shared.hideMeetingPrompt()
        let pid = d.pid
        Task {
            let title = await Task.detached(priority: .userInitiated) { MicUsage.meetingTitle(pid) }.value
            await start(appName: d.name, bundleID: d.bundleID, auto: true, title: title, video: video, pid: pid)
        }
    }

    // MARK: Controls while recording

    func togglePause() {
        isPaused.toggle()
        mic?.fileSink?.paused = isPaused
        system?.setPaused(isPaused)
        if let m = current, let c = container {
            Audit.log(c.mainContext, kind: "meeting", detail: isPaused ? "Paused recording" : "Resumed recording", space: m.space)
        }
    }

    func toggleMute() {
        isMuted.toggle()
        mic?.fileSink?.muted = isMuted
    }

    func setVideo(_ on: Bool) {
        guard let m = current, let system else {
            videoProblem = "Video needs Screen & System Audio Recording permission."
            return
        }
        videoOn = on
        system.setVideo(on, url: m.videoURL)
        m.hasVideo = m.hasVideo || on
    }

    /// Marks this moment in the meeting ("Mark" in the floating controls).
    func addBookmark(_ label: String = "Marked moment") {
        guard let m = current else { return }
        let t = mic?.seconds ?? Date().timeIntervalSince(startedAt ?? Date())
        m.bookmarks = m.bookmarks + [MeetingBookmark(time: t, label: label)]
        try? container?.mainContext.save()
    }

    var elapsed: Double { mic?.seconds ?? 0 }

    // MARK: Live transcript

    private func startLive() {
        liveLines = []
        liveBuffers = ["You": [], "Others": []]
        liveConsumed = ["You": 0, "Others": 0]
        liveNote = ""
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
            MainActor.assumeIsolated {
                let r = MeetingRecorder.shared
                r.level = r.mic?.level ?? 0
                r.othersLevel = r.system?.level ?? 0
            }
        }
        guard Self.liveTranscript else { return }
        mic?.fileSink?.keepLive = true
        system?.audioSink?.keepLive = true
        Task { await SpeechEngine.shared.prepare() }
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            MainActor.assumeIsolated { MeetingRecorder.shared.liveTick() }
        }
    }

    private func stopLive() {
        meterTimer?.invalidate()
        meterTimer = nil
        level = 0
        othersLevel = 0
        liveTimer?.invalidate()
        liveTimer = nil
        liveBuffers = [:]
    }

    private func liveTick() {
        guard current != nil else { return }
        liveBuffers["You", default: []].append(contentsOf: mic?.fileSink?.takeLive() ?? [])
        liveBuffers["Others", default: []].append(contentsOf: system?.audioSink?.takeLive() ?? [])
        let speech = SpeechEngine.shared
        guard speech.isReady else {
            liveNote = speech.statusText
            return
        }
        liveNote = ""
        guard !liveBusy, !isPaused else { return }
        for side in ["Others", "You"] {
            let buf = liveBuffers[side] ?? []
            let secs = Double(buf.count) / 16000
            guard secs >= 2.5 else { continue }
            if secs >= 14 || Self.endsInPause(buf) {
                let start = Double(liveConsumed[side] ?? 0) / 16000
                liveConsumed[side, default: 0] += buf.count
                liveBuffers[side] = []
                guard Self.rms(buf) > 0.004 else { continue }
                transcribeLive(buf, side: side, offset: start)
                break
            }
        }
    }

    private func transcribeLive(_ samples: [Float], side: String, offset: Double) {
        liveBusy = true
        let you = (current?.speakerNames.first?.isEmpty == false) ? current!.speakerNames[0] : "You"
        Task {
            defer { liveBusy = false }
            guard let segs = try? await SpeechEngine.shared.transcribe(samples: samples) else { return }
            for seg in segs {
                let line = TranscriptLine(speaker: side == "You" ? you : "Others", start: offset + seg.start, end: offset + seg.end, text: seg.text)
                if side == "You", liveLines.contains(where: { $0.speaker == "Others" && abs($0.start - line.start) < 5 && MeetingProcessor.similarity($0.text, line.text) > 0.6 }) {
                    continue
                }
                liveLines.append(line)
            }
            liveLines.sort { $0.start < $1.start }
        }
    }

    private static func rms(_ s: [Float]) -> Float {
        guard !s.isEmpty else { return 0 }
        var sum: Float = 0
        for v in s { sum += v * v }
        return sqrt(sum / Float(s.count))
    }

    private static func endsInPause(_ s: [Float]) -> Bool {
        let n = 8000
        guard s.count > n else { return false }
        return rms(Array(s.suffix(n))) < 0.006
    }

    /// Starts recording. `auto` = started for a detected call, so it stops by itself when the call ends.
    func start(appName: String = "", bundleID: String? = nil, auto: Bool = false, title: String? = nil, space: Space? = nil, video: Bool? = nil,
               pid: pid_t? = nil) async {
        guard current == nil, let container else { return }
        lastError = nil
        guard await MicRecorder.requestAccess() else {
            lastError = "Shadow needs microphone access. Turn it on in System Settings → Privacy & Security → Microphone."
            return
        }
        let context = container.mainContext
        let spaceValue = space ?? Space(rawValue: UserDefaults.standard.string(forKey: "currentSpace") ?? "work") ?? .work
        // A calendar event in progress names the meeting best (only when the optional Calendar link is on).
        let name = CalendarLink.shared.current()?.title ?? title ?? defaultTitle(appName: appName)
        let meeting = Meeting(title: name, space: spaceValue, appName: appName)
        context.insert(meeting)

        let mic = MicRecorder()
        do {
            try mic.start(to: meeting.micURL)
        } catch {
            context.delete(meeting)
            lastError = error.localizedDescription
            return
        }
        self.mic = mic

        let capture = SystemCapture()
        let wantsVideo = video ?? Self.recordScreen
        let videoURL = wantsVideo ? meeting.videoURL : nil
        let slides = Self.captureSlides ? meeting.folder.appendingPathComponent("slides", isDirectory: true) : nil
        videoProblem = nil
        do {
            // Screen capture can stall (permission dialogs, a busy WindowServer). Give it 8 seconds, then
            // carry on with the mic only instead of leaving Shadow stuck.
            let screenHint = pid.flatMap { ActiveScreen.screen(ofApp: $0) } ?? ActiveScreen.current
            let displayID = (screenHint.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let systemURL = meeting.systemURL
            let whole = Self.wholeScreen || bundleID == nil
            let started = await Self.withTimeout(8) {
                try await capture.start(audioURL: systemURL, videoURL: videoURL, slidesFolder: slides, appBundleID: bundleID,
                                        wholeScreen: whole, preferredDisplay: displayID)
            }
            if let failure = started {
                if case CaptureTimeout.timedOut = failure { Task.detached { await capture.stop() } }
                throw failure
            }
            meeting.hasSystemAudio = true
            meeting.hasVideo = wantsVideo
            videoOn = wantsVideo
            system = capture
        } catch {
            // Mic only. Ask for screen permission once so next time both sides are captured.
            if !SystemCapture.hasPermission { SystemCapture.requestPermission() }
            lastError = "Recording your mic only. " + error.localizedDescription
        }

        current = meeting
        startedAt = Date()
        isPaused = false
        isMuted = false
        quietSince = nil
        startLive()
        autoStopEnabledForCurrent = auto && Self.autoStop
        Audit.log(context, kind: "meeting", detail: "Started recording “\(name)”", space: spaceValue)
        try? context.save()
        FloatingPanels.shared.showRecordingPill()
    }

    func stop(reason: String? = nil) async {
        guard let meeting = current, let container else { return }
        let context = container.mainContext
        stopLive()
        mic?.stop()
        if let system {
            await system.stop()
            meeting.slideFiles = system.slideFiles
            meeting.videoOffset = system.videoOffset
            let size = (try? FileManager.default.attributesOfItem(atPath: meeting.videoURL.path)[.size] as? Int) ?? 0
            meeting.hasVideo = size > 10_000
            if let e = system.videoError { meeting.statusDetail = "Video: \(e)" }
        }
        meeting.liveData = try? JSONEncoder().encode(liveLines)
        mic = nil
        system = nil
        isPaused = false
        isMuted = false
        videoOn = false
        meeting.endedAt = Date()
        meeting.status = "transcribing"
        current = nil
        startedAt = nil
        detectedApp = nil
        FloatingPanels.shared.hideRecordingPill()
        Audit.log(context, kind: "meeting", detail: "Stopped recording “\(meeting.title)” (\(formatDuration(meeting.duration)))", space: meeting.space)
        try? context.save()
        if let reason { Notifier.post(title: "Meeting saved", body: reason) }
        // One playable file (screen + everyone's voices) for Finder, sharing and downloads.
        let folder = meeting.folder, hasVideo = meeting.hasVideo, offset = meeting.videoOffset
        Task.detached(priority: .utility) {
            _ = try? await MeetingExport.makeCombined(folder: folder, hasVideo: hasVideo, videoOffset: offset)
        }
        Task { await MeetingProcessor.process(meeting, context: context) }
    }

    func discard() {
        guard let meeting = current, let container else { return }
        stopLive()
        mic?.stop()
        let sys = system
        Task { await sys?.stop() }
        mic = nil
        system = nil
        current = nil
        startedAt = nil
        FloatingPanels.shared.hideRecordingPill()
        try? FileManager.default.removeItem(at: meeting.folder)
        container.mainContext.delete(meeting)
        try? container.mainContext.save()
    }

    enum CaptureTimeout: Error, LocalizedError {
        case timedOut
        var errorDescription: String? { "Screen & system audio didn’t start in time, so only your mic is recorded." }
    }

    /// Runs `work`; returns nil on success, the error on failure, or `.timedOut` after `seconds`.
    /// Doesn't wait for `work` to notice the timeout, so a stuck system call can't hold the caller.
    nonisolated static func withTimeout(_ seconds: Double, _ work: @escaping @Sendable () async throws -> Void) async -> Error? {
        await withCheckedContinuation { (cont: CheckedContinuation<Error?, Never>) in
            let once = ResumeOnce(cont)
            Task {
                do { try await work(); once.resume(nil) } catch { once.resume(error) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.resume(CaptureTimeout.timedOut)
            }
        }
    }

    private func defaultTitle(appName: String) -> String {
        let time = Date().formatted(date: .abbreviated, time: .shortened)
        let app = MicUsage.knownCallApps.first(where: { $0.value == appName })?.value ?? appName
        return app.isEmpty ? "Meeting · \(time)" : "\(app) call · \(time)"
    }

    /// Meetings left "recording" after a crash or quit get processed with whatever audio exists.
    private func recoverInterrupted() {
        guard let container else { return }
        let context = container.mainContext
        let stuck = (try? context.fetch(FetchDescriptor<Meeting>()))?.filter { $0.isBusy } ?? []
        for m in stuck {
            if m.endedAt == nil { m.endedAt = Date() }
            m.status = "transcribing"
            Task { await MeetingProcessor.process(m, context: context) }
        }
    }
}

/// Resumes a continuation exactly once, whichever side finishes first.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Error?, Never>?
    init(_ c: CheckedContinuation<Error?, Never>) { cont = c }
    func resume(_ value: Error?) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// After a meeting: transcribe both sides, merge, then write grounded notes.
@MainActor
enum MeetingProcessor {
    private struct RawItem: Decodable { var text: String?; var quote: String? }
    private struct RawAction: Decodable { var title: String?; var owner: String?; var due: String?; var quote: String? }
    private struct RawNotes: Decodable {
        var summary: String?
        var points: [RawItem]?
        var decisions: [RawItem]?
        var actions: [RawAction]?
        var questions: [RawItem]?
    }

    static func process(_ meeting: Meeting, context: ModelContext) async {
        do {
            meeting.status = "transcribing"
            meeting.statusDetail = "Turning speech into text on this Mac…"
            let vocab = ((try? context.fetch(FetchDescriptor<VocabWord>())) ?? []).map(\.word)
            var lines: [TranscriptLine] = []
            let you = (meeting.speakerNames.first?.isEmpty == false) ? meeting.speakerNames[0] : "You"
            if FileManager.default.fileExists(atPath: meeting.micURL.path) {
                let segs = try await SpeechEngine.shared.transcribe(meeting.micURL, vocabulary: vocab)
                lines += segs.map { TranscriptLine(speaker: you, start: $0.start, end: $0.end, text: $0.text) }
            }
            if meeting.hasSystemAudio, FileManager.default.fileExists(atPath: meeting.systemURL.path) {
                let segs = try await SpeechEngine.shared.transcribe(meeting.systemURL, vocabulary: vocab)
                let others = lines
                var theirs = segs.map { TranscriptLine(speaker: "Others", start: $0.start, end: $0.end, text: $0.text) }
                if SpeakerSeparation.enabled {
                    meeting.statusDetail = "Working out who said what…"
                    if let turns = try? await SpeakerSeparation.turns(for: meeting.systemURL) {
                        theirs = SpeakerSeparation.label(theirs, turns: turns)
                    }
                    await SpeakerSeparation.unload()
                    meeting.statusDetail = "Turning speech into text on this Mac…"
                }
                // Drop your-mic lines that are just the speaker echo of the other side.
                lines = others.filter { mine in
                    !theirs.contains { abs($0.start - mine.start) < 3 && similarity($0.text, mine.text) > 0.7 }
                } + theirs
            }
            lines.sort { $0.start < $1.start }
            meeting.transcript = lines

            // Slide text (OCR) so notes and Ask can use what was shown.
            if !meeting.slideFiles.isEmpty {
                var texts: [String] = []
                for name in meeting.slideFiles {
                    let url = meeting.folder.appendingPathComponent("slides").appendingPathComponent(name)
                    if let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                       let text = try? TextExtractor.ocr(image) {
                        texts.append(text)
                    } else {
                        texts.append("")
                    }
                }
                meeting.slideText = texts
            }
            try? context.save()

            guard !lines.isEmpty else {
                meeting.status = "ready"
                meeting.statusDetail = "No speech was found in this recording."
                try? context.save()
                return
            }
            meeting.status = "writing"
            meeting.statusDetail = "Writing notes from the transcript…"
            try? context.save()
            meeting.notes = try await writeNotes(meeting)
            meeting.status = "ready"
            meeting.statusDetail = ""
            Audit.log(context, kind: "meeting", detail: "Notes ready for “\(meeting.title)”", space: meeting.space)
            try? context.save()
            Notifier.post(title: "Meeting notes ready", body: meeting.title)
            await DecisionCapture.capture(from: meeting, context: context)
            Task { await Indexer.shared.indexMeeting(meeting, context: context) }
        } catch {
            meeting.status = "failed"
            meeting.statusDetail = error.localizedDescription
            try? context.save()
        }
    }

    static func rewriteNotes(_ meeting: Meeting, context: ModelContext) async {
        meeting.status = "writing"
        meeting.statusDetail = "Writing notes from the transcript…"
        do {
            meeting.notes = try await writeNotes(meeting)
            meeting.status = "ready"
            meeting.statusDetail = ""
        } catch {
            meeting.status = "failed"
            meeting.statusDetail = error.localizedDescription
        }
        try? context.save()
    }

    static func writeNotes(_ meeting: Meeting) async throws -> MeetingNotes {
        let lines = meeting.transcript
        let normalizedLines = lines.map { Grounding.normalize($0.text) }
        let chunks = chunk(lines, maxChars: 9000)
        var summaries: [String] = []
        var points: [MeetingItem] = []
        var decisions: [MeetingItem] = []
        var actions: [MeetingAction] = []
        var questions: [MeetingItem] = []

        func ground(_ quote: String?) -> (Bool, Double?) {
            guard let quote, let index = Grounding.locateLine(quote, in: normalizedLines) else { return (false, nil) }
            return (true, lines[index].start)
        }
        func clean(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (t.isEmpty || t.lowercased() == "null") ? nil : t
        }

        for (index, part) in chunks.enumerated() {
            let user = Prompts.meetingUser(title: meeting.title, part: index + 1, of: chunks.count, transcript: part,
                                           userNotes: index == 0 ? meeting.userNotes : "")
            let raw = try await AISettings.client.json(RawNotes.self, system: Prompts.meetingSystem, user: user, numCtx: 16384)
            if let s = clean(raw.summary) { summaries.append(s) }
            for p in raw.points ?? [] { if let t = clean(p.text) { let g = ground(p.quote); points.append(MeetingItem(text: t, quote: clean(p.quote), time: g.1, verified: g.0)) } }
            for p in raw.decisions ?? [] { if let t = clean(p.text) { let g = ground(p.quote); decisions.append(MeetingItem(text: t, quote: clean(p.quote), time: g.1, verified: g.0)) } }
            for p in raw.questions ?? [] { if let t = clean(p.text) { let g = ground(p.quote); questions.append(MeetingItem(text: t, quote: clean(p.quote), time: g.1, verified: g.0)) } }
            for a in raw.actions ?? [] {
                if let t = clean(a.title) {
                    let g = ground(a.quote)
                    actions.append(MeetingAction(title: t, owner: clean(a.owner), due: clean(a.due), quote: clean(a.quote), time: g.1, verified: g.0))
                }
            }
        }

        var summary = summaries.first ?? ""
        if summaries.count > 1 {
            let facts = summaries.map { "- \($0)" }.joined(separator: "\n")
            summary = try await AISettings.client.chat(system: Prompts.overviewSystem, user: facts, json: false, numCtx: 6144)
        }
        let showUnverified = UserDefaults.standard.object(forKey: "showUnverified") as? Bool ?? true
        func keep<T>(_ items: [T], _ verified: (T) -> Bool) -> [T] { showUnverified ? items : items.filter(verified) }
        return MeetingNotes(
            summary: summary,
            points: keep(DocumentPipeline.dedupe(points) { $0.text.lowercased() }) { $0.verified },
            decisions: keep(DocumentPipeline.dedupe(decisions) { $0.text.lowercased() }) { $0.verified },
            actions: keep(DocumentPipeline.dedupe(actions) { $0.title.lowercased() }) { $0.verified },
            questions: keep(DocumentPipeline.dedupe(questions) { $0.text.lowercased() }) { $0.verified },
            model: AISettings.model,
            createdAt: Date()
        )
    }

    static func chunk(_ lines: [TranscriptLine], maxChars: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in lines {
            let text = "[\(formatClock(line.start))] \(line.speaker): \(line.text)\n"
            if current.count + text.count > maxChars, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += text
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Set(Grounding.normalize(a).split(separator: " "))
        let y = Set(Grounding.normalize(b).split(separator: " "))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    /// Adds meeting actions to Tasks (only the ones the user confirms).
    static func addAction(_ action: MeetingAction, from meeting: Meeting, context: ModelContext) -> TaskItem {
        let task = TaskItem(title: action.title, space: meeting.space, origin: "meeting")
        var details: [String] = []
        if let owner = action.owner { details.append("Owner: \(owner)") }
        if let due = action.due { details.append("Due: \(due)") }
        task.details = details.joined(separator: "\n")
        task.sourceTitle = meeting.title
        task.sourceQuote = action.quote
        task.verified = action.verified
        task.sourceUnit = "Meeting"
        task.project = meeting.project
        task.due = action.due
        context.insert(task)
        Audit.log(context, kind: "task", detail: "Added task “\(action.title)” from meeting “\(meeting.title)”", space: meeting.space)
        return task
    }
}

enum Notifier {
    static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
