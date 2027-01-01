import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreImage
import AppKit

/// Writes any incoming audio to a 16 kHz mono WAV file (what the speech model wants), thread safe.
final class AudioFileSink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "shadow.audio.sink")
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private(set) var level: Float = 0
    private(set) var framesWritten: AVAudioFramePosition = 0
    /// Paused: buffers are dropped (both sides pause together, so they stay in sync).
    var paused = false
    /// Muted: silence is written instead, so this side keeps its timing.
    var muted = false
    /// When on, a copy of the 16 kHz samples is kept for the live transcript.
    var keepLive = false
    private var live: [Float] = []
    private var smooth: Float = 0

    /// Samples captured since the last call (for live transcription).
    func takeLive() -> [Float] {
        queue.sync {
            let out = live
            live.removeAll(keepingCapacity: true)
            return out
        }
    }

    /// Maps loudness to 0…1 the way ears hear it (decibels), so normal speech moves the meter clearly.
    static func meter(rms: Float) -> Float {
        let db = 20 * log10(max(rms, 0.000_01))
        let floor: Float = -58, ceiling: Float = -12
        return min(1, max(0, (db - floor) / (ceiling - floor)))
    }

    init(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.async { [self] in
            guard let file, !paused else { return }
            if converterInput != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: outFormat)
                converterInput = buffer.format
            }
            guard let converter else { return }
            let ratio = outFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0 else { return }
            if let data = out.floatChannelData?[0] {
                let n = Int(out.frameLength)
                if muted {
                    for i in 0..<n { data[i] = 0 }
                }
                var sum: Float = 0
                for i in 0..<n { sum += data[i] * data[i] }
                let target = Self.meter(rms: sqrt(sum / Float(max(n, 1))))
                // Fast attack, slower release: lively but readable.
                smooth = target > smooth ? target * 0.7 + smooth * 0.3 : target * 0.25 + smooth * 0.75
                level = smooth
                if keepLive {
                    live.append(contentsOf: UnsafeBufferPointer(start: data, count: n))
                    if live.count > 16000 * 40 { live.removeFirst(live.count - 16000 * 40) }
                }
            }
            try? file.write(from: out)
            framesWritten += AVAudioFramePosition(out.frameLength)
        }
    }

    func close() {
        queue.sync { file = nil }
    }
}

/// Records the microphone with AVAudioEngine.
final class MicRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var sink: AudioFileSink?
    private(set) var isRecording = false

    var level: Float { sink?.level ?? 0 }
    var seconds: Double { Double(sink?.framesWritten ?? 0) / 16000 }
    var fileSink: AudioFileSink? { sink }

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(to url: URL) throws {
        let sink = try AudioFileSink(url: url)
        self.sink = sink
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noMicrophone }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            sink.append(buffer)
        }
        engine.prepare()
        try engine.start()
        isRecording = true
    }

    func stop() {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        sink?.close()
        isRecording = false
    }
}

enum CaptureError: LocalizedError {
    case noMicrophone
    case noDisplay
    case screenPermission
    case videoFailed(String)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone was found."
        case .noDisplay: return "No display was found to capture."
        case .screenPermission: return "Shadow needs Screen & System Audio Recording permission to hear the other people in a call. Turn it on in System Settings → Privacy & Security."
        case .videoFailed(let m): return "Video couldn’t start: \(m)"
        }
    }
}

/// Captures other people's voices (system audio) and the screen with ScreenCaptureKit.
/// Video is optional and can be switched on or off mid-meeting; "slides" are stills saved
/// each time the screen changes a lot.
final class SystemCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private(set) var audioSink: AudioFileSink?
    private let queue = DispatchQueue(label: "shadow.capture")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var videoURL: URL?
    private var videoStart: CMTime?
    private var lastVideoTime: CMTime = .zero
    private var lastPixelBuffer: CVPixelBuffer?
    private var pausedAt: CMTime?
    private var pausedTotal: CMTime = .zero
    private var frameSize = CGSize(width: 1280, height: 720)
    private var slidesFolder: URL?
    private var lastSlideCheck = Date.distantPast
    private var lastThumb: [Float] = []
    private let ciContext = CIContext()
    private(set) var slideFiles: [String] = []
    private(set) var videoError: String?
    /// Seconds after the meeting started when the video file begins.
    private(set) var videoOffset: Double = 0
    private var startedHost: CMTime = .zero
    var onSlide: ((String) -> Void)?

    var level: Float { audioSink?.level ?? 0 }
    var isRecordingVideo: Bool { queue.sync { writer != nil && !videoPaused } }
    private var videoPaused = false

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// - Parameters:
    ///   - appBundleID: when given and `wholeScreen` is false, only the call app's windows are recorded.
    ///   - preferredDisplay: the display you're using (CGDirectDisplayID); used when the call window can't be found.
    func start(audioURL: URL, videoURL: URL?, slidesFolder: URL?, appBundleID: String?, wholeScreen: Bool = false,
               preferredDisplay: UInt32? = nil) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.screenPermission
        }
        if cancelled { throw CancellationError() }
        // Record the display the call window is on (two-monitor setups), else the one you're using.
        let callWindow = appBundleID.flatMap { id in
            content.windows
                .filter { $0.owningApplication?.bundleIdentifier == id && $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width > 200 }
                .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        }
        let byWindow = callWindow.flatMap { w in content.displays.first { $0.frame.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) } }
        let byPreference = preferredDisplay.flatMap { id in content.displays.first { $0.displayID == id } }
        guard let display = byWindow ?? byPreference ?? content.displays.first else { throw CaptureError.noDisplay }
        let me = Bundle.main.bundleIdentifier
        let filter: SCContentFilter
        if !wholeScreen, let appBundleID, let app = content.applications.first(where: { $0.bundleIdentifier == appBundleID }) {
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            let excluded = content.applications.filter { $0.bundleIdentifier == me }
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }

        let quality = UserDefaults.standard.string(forKey: "meetingVideoQuality") ?? "standard"
        let maxWidth: Double = quality == "high" ? 1920 : (quality == "low" ? 1024 : 1440)
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        let scale = min(1, maxWidth / Double(max(display.width, 1)))
        config.width = Int(Double(display.width) * scale) / 2 * 2
        config.height = Int(Double(display.height) * scale) / 2 * 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: quality == "high" ? 15 : 10)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 6
        config.showsCursor = true
        frameSize = CGSize(width: config.width, height: config.height)

        audioSink = try AudioFileSink(url: audioURL)
        self.slidesFolder = slidesFolder
        if let slidesFolder { try? FileManager.default.createDirectory(at: slidesFolder, withIntermediateDirectories: true) }
        startedHost = CMClockGetTime(CMClockGetHostTimeClock())
        if let videoURL { try startVideo(url: videoURL) }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
        // Gave up on us while starting (timeout): shut straight down.
        if cancelled { await stop(); throw CancellationError() }
    }

    /// Set by stop(); a start that is still running checks it and shuts down.
    private var cancelled = false

    /// Turns video on (creates the file the first time) or resumes it.
    func setVideo(_ on: Bool, url: URL) {
        queue.async { [self] in
            if on {
                if writer == nil { try? startVideoLocked(url: url) }
                videoPaused = false
            } else {
                videoPaused = true
            }
        }
    }

    /// Pauses audio and video together; the files skip the paused time.
    func setPaused(_ paused: Bool) {
        audioSink?.paused = paused
        queue.async { [self] in
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if paused {
                if pausedAt == nil { pausedAt = now }
            } else if let p = pausedAt {
                pausedTotal = CMTimeAdd(pausedTotal, CMTimeSubtract(now, p))
                pausedAt = nil
            }
        }
    }

    private func startVideo(url: URL) throws {
        try queue.sync { try startVideoLocked(url: url) }
    }

    private func startVideoLocked(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let bitrate = Int(frameSize.width * frameSize.height * 1.6)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(frameSize.width),
            AVVideoHeightKey: Int(frameSize.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(frameSize.width),
            kCVPixelBufferHeightKey as String: Int(frameSize.height),
        ])
        guard writer.canAdd(input) else { throw CaptureError.videoFailed("The video writer refused the input.") }
        writer.add(input)
        guard writer.startWriting() else { throw CaptureError.videoFailed(writer.error?.localizedDescription ?? "Couldn’t start the video file.") }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.videoInput = input
        self.adaptor = adaptor
        self.videoURL = url
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        videoStart = CMTimeSubtract(now, pausedTotal)
        videoOffset = max(0, CMTimeSubtract(now, startedHost).seconds - pausedTotal.seconds)
        lastVideoTime = .zero
        videoError = nil
    }

    func stop() async {
        cancelled = true
        if let stream { try? await stream.stopCapture() }
        stream = nil
        audioSink?.close()
        let state = queue.sync { (self.writer, self.videoInput, self.lastPixelBuffer, self.lastVideoTime, self.videoStart, self.adaptor, self.pausedTotal) }
        let w = state.0
        let input = state.1
        if let w, w.status == .writing {
            // Hold the last frame until the end so the video is as long as the audio.
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if let last = state.2, let start = state.4, let ad = state.5 {
                let t = CMTimeSubtract(CMTimeSubtract(now, start), state.6)
                if t > state.3, input?.isReadyForMoreMediaData == true { ad.append(last, withPresentationTime: t) }
            }
            input?.markAsFinished()
            await w.finishWriting()
            if w.status == .failed { videoError = w.error?.localizedDescription }
        }
        queue.sync {
            writer = nil
            videoInput = nil
            adaptor = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .audio:
            if let pcm = Self.pcmBuffer(from: sampleBuffer) { audioSink?.append(pcm) }
        case .screen:
            handleFrame(sampleBuffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        audioSink?.close()
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let pixels: CVPixelBuffer?
        if status == .complete, let fresh = CMSampleBufferGetImageBuffer(sampleBuffer) {
            pixels = fresh
            lastPixelBuffer = fresh
        } else if status == .idle {
            // Screen didn't change: repeat the last frame about once a second so the video keeps time.
            pixels = CMTimeSubtract(now, CMTimeAdd(videoStart ?? now, lastVideoTime)).seconds > 1 ? lastPixelBuffer : nil
        } else {
            pixels = nil
        }

        if pausedAt == nil, !videoPaused, let writer, writer.status == .writing, let adaptor, let input = videoInput,
           let pixels, let start = videoStart {
            let t = CMTimeSubtract(CMTimeSubtract(now, start), pausedTotal)
            if t > lastVideoTime, input.isReadyForMoreMediaData {
                if adaptor.append(pixels, withPresentationTime: t) {
                    lastVideoTime = t
                } else if writer.status == .failed {
                    videoError = writer.error?.localizedDescription ?? "Video recording stopped."
                }
            }
        }

        guard status == .complete, pausedAt == nil, let slidesFolder, Date().timeIntervalSince(lastSlideCheck) > 3,
              let fresh = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastSlideCheck = Date()
        let image = CIImage(cvPixelBuffer: fresh)
        let thumb = thumbnail(image)
        if !thumb.isEmpty {
            var diff: Float = 1
            if lastThumb.count == thumb.count {
                var total: Float = 0
                for i in 0..<thumb.count { total += Swift.abs(thumb[i] - lastThumb[i]) }
                diff = total / Float(thumb.count)
            }
            if diff > 0.06 {
                lastThumb = thumb
                // Encoding a full-size PNG is slow; do it off the capture queue so frames and audio keep flowing.
                let name = "slide-\(slideFiles.count + 1).png"
                let url = slidesFolder.appendingPathComponent(name)
                slideFiles.append(name)
                let context = ciContext
                let callback = onSlide
                DispatchQueue.global(qos: .utility).async {
                    guard let cg = context.createCGImage(image, from: image.extent),
                          let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
                    try? data.write(to: url)
                    callback?(name)
                }
            }
        }
    }

    /// 32×18 greyscale fingerprint of the frame.
    private func thumbnail(_ image: CIImage) -> [Float] {
        let w = 32, h = 18
        let sx = CGFloat(w) / image.extent.width
        let sy = CGFloat(h) / image.extent.height
        let small = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        ciContext.render(small, toBitmap: &bytes, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                         format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        var out: [Float] = []
        out.reserveCapacity(w * h)
        for i in 0..<(w * h) {
            let r = Float(bytes[i * 4]), g = Float(bytes[i * 4 + 1]), b = Float(bytes[i * 4 + 2])
            out.append((0.299 * r + 0.587 * g + 0.114 * b) / 255)
        }
        return out
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        var asbd = asbdPointer.pointee
        guard let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
