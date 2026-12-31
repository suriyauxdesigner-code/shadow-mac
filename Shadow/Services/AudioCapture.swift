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
            guard let file else { return }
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
                var sum: Float = 0
                let n = Int(out.frameLength)
                for i in 0..<n { sum += data[i] * data[i] }
                level = min(1, sqrt(sum / Float(max(n, 1))) * 6)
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

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone was found."
        case .noDisplay: return "No display was found to capture."
        case .screenPermission: return "Shadow needs Screen & System Audio Recording permission to hear the other people in a call. Turn it on in System Settings → Privacy & Security."
        }
    }
}

/// Captures other people's voices (system audio) and, optionally, the meeting window
/// with ScreenCaptureKit. Also saves "slides": a still each time the screen changes a lot.
final class SystemCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private var audioSink: AudioFileSink?
    private let queue = DispatchQueue(label: "shadow.capture")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var slidesFolder: URL?
    private var lastSlideCheck = Date.distantPast
    private var lastThumb: [Float] = []
    private let ciContext = CIContext()
    private(set) var slideFiles: [String] = []
    var onSlide: ((String) -> Void)?

    var level: Float { audioSink?.level ?? 0 }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// - Parameters:
    ///   - appBundleID: when given, only that app's windows are recorded (the call app).
    func start(audioURL: URL, videoURL: URL?, slidesFolder: URL?, appBundleID: String?) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.screenPermission
        }
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let me = Bundle.main.bundleIdentifier
        let filter: SCContentFilter
        if let appBundleID, let app = content.applications.first(where: { $0.bundleIdentifier == appBundleID }), videoURL != nil || slidesFolder != nil {
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            let excluded = content.applications.filter { $0.bundleIdentifier == me }
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        let wantsVideo = videoURL != nil || slidesFolder != nil
        if wantsVideo {
            let scale = min(1, 1600 / Double(max(display.width, 1)))
            config.width = Int(Double(display.width) * scale) / 2 * 2
            config.height = Int(Double(display.height) * scale) / 2 * 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        } else {
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        }
        config.queueDepth = 6
        config.showsCursor = false

        audioSink = try AudioFileSink(url: audioURL)
        self.slidesFolder = slidesFolder
        if let slidesFolder { try? FileManager.default.createDirectory(at: slidesFolder, withIntermediateDirectories: true) }

        if let videoURL {
            try? FileManager.default.removeItem(at: videoURL)
            let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: config.width,
                AVVideoHeightKey: config.height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_200_000],
            ])
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) { writer.add(input) }
            writer.startWriting()
            self.writer = writer
            self.videoInput = input
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        if wantsVideo { try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) }
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        audioSink?.close()
        if let writer, writer.status == .writing {
            videoInput?.markAsFinished()
            await writer.finishWriting()
        }
        writer = nil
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
              let status = SCFrameStatus(rawValue: raw), status == .complete else { return }

        if let writer, let input = videoInput {
            if !sessionStarted {
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                sessionStarted = true
            }
            if input.isReadyForMoreMediaData { input.append(sampleBuffer) }
        }

        guard let slidesFolder, Date().timeIntervalSince(lastSlideCheck) > 3,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastSlideCheck = Date()
        let image = CIImage(cvPixelBuffer: pixels)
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
                if let cg = ciContext.createCGImage(image, from: image.extent) {
                    let name = "slide-\(slideFiles.count + 1).png"
                    let url = slidesFolder.appendingPathComponent(name)
                    let rep = NSBitmapImageRep(cgImage: cg)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: url)
                        slideFiles.append(name)
                        onSlide?(name)
                    }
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
