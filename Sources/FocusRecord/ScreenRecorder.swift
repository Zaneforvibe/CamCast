import AVFoundation
import CoreImage
import Foundation
import Metal
@preconcurrency import ScreenCaptureKit

/// Records the main display (including floating camera overlay), system audio, and microphone to an MP4 file.
@MainActor
final class ScreenRecorder: ObservableObject {
    @Published var isRecording: Bool = false
    @Published var recordSystemAudio: Bool = true
    @Published var recordMicrophone: Bool = true
    @Published var autoZoomOnClick: Bool = true
    @Published var zoomScale: CGFloat = 1.8
    @Published var clickRippleEnabled: Bool = true
    @Published var keystrokeOverlayEnabled: Bool = true
    @Published var beautifyBackground: Bool = true
    @Published var elapsedSeconds: Int = 0
    @Published var lastSavedURL: URL?
    @Published var errorMessage: String?

    private var stream: SCStream?
    private var outputHandler: StreamOutputHandler?
    private let zoomController = ZoomController()
    private let keystrokeController = KeystrokeOverlayController()
    private var timer: Timer?

    var recordingsDirectory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first!
        return movies.appendingPathComponent("FocusRecord", isDirectory: true)
    }

    func startRecording() {
        guard !isRecording else { return }
        errorMessage = nil

        let captureSysAudio = recordSystemAudio
        let captureMic = recordMicrophone
        let enableZoom = autoZoomOnClick
        let maxZoom = zoomScale
        let enableRipple = clickRippleEnabled
        let enableKeystroke = keystrokeOverlayEnabled
        let enableBeautify = beautifyBackground

        Task {
            do {
                if captureMic {
                    let micGranted = await requestMicrophoneAccess()
                    if !micGranted {
                        self.errorMessage = "请在「系统设置 -> 隐私与安全性 -> 麦克风」中授权访问麦克风。"
                        return
                    }
                }

                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    self.errorMessage = "未找到可录制的显示器。"
                    return
                }

                try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd_HHmmss"
                let filename = "FocusRecord_\(formatter.string(from: Date())).mp4"
                let outputURL = recordingsDirectory.appendingPathComponent(filename)

                let width = display.width * 2
                let height = display.height * 2

                let config = SCStreamConfiguration()
                config.width = width
                config.height = height
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.capturesAudio = captureSysAudio
                config.sampleRate = 48000
                config.channelCount = 2
                if #available(macOS 15.0, *) {
                    config.captureMicrophone = captureMic
                }

                let filter = SCContentFilter(display: display, excludingWindows: [])
                let handler = try StreamOutputHandler(
                    outputURL: outputURL,
                    width: width,
                    height: height,
                    enableSystemAudio: captureSysAudio,
                    enableMicrophone: captureMic,
                    zoomController: self.zoomController,
                    enableRipple: enableRipple,
                    enableBeautifyBackground: enableBeautify
                )

                self.zoomController.start(enabled: enableZoom || enableRipple, maxZoom: maxZoom)
                if enableKeystroke {
                    self.keystrokeController.start()
                }

                let newStream = SCStream(filter: filter, configuration: config, delegate: nil)
                let videoQueue = DispatchQueue(label: "com.zane.FocusRecord.videoQueue")
                let audioQueue = DispatchQueue(label: "com.zane.FocusRecord.audioQueue")
                try newStream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: videoQueue)
                if captureSysAudio {
                    try newStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: audioQueue)
                }
                if #available(macOS 15.0, *), captureMic {
                    try newStream.addStreamOutput(handler, type: .microphone, sampleHandlerQueue: audioQueue)
                }

                try await newStream.startCapture()

                self.stream = newStream
                self.outputHandler = handler
                self.isRecording = true
                self.elapsedSeconds = 0
                self.startTimer()
            } catch {
                self.errorMessage = "启动录屏失败：\(error.localizedDescription)"
            }
        }
    }

    func stopRecording() {
        guard isRecording, let stream, let handler = outputHandler else { return }
        stopTimer()
        zoomController.stop()
        keystrokeController.stop()
        isRecording = false

        Task {
            do {
                try await stream.stopCapture()
                let savedURL = try await handler.finishWriting()
                self.lastSavedURL = savedURL
            } catch {
                self.errorMessage = "保存录屏失败：\(error.localizedDescription)"
            }
            self.stream = nil
            self.outputHandler = nil
        }
    }

    private func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

private final class StreamOutputHandler: NSObject, SCStreamOutput, @unchecked Sendable {
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let systemAudioInput: AVAssetWriterInput?
    private let micAudioInput: AVAssetWriterInput?
    private let zoomController: ZoomController
    private let enableRipple: Bool
    private let enableBeautifyBackground: Bool
    private let ciContext: CIContext
    private let videoWidth: Int
    private let videoHeight: Int
    private var cachedBackgroundWithShadow: CIImage?
    private var cachedRoundedMask: CIImage?
    private let writeQueue = DispatchQueue(label: "com.zane.FocusRecord.assetWriterQueue")
    private var sessionStarted = false
    private var isFinishing = false
    private var sessionStartPTS: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastSystemAudioPTS: CMTime = .invalid
    private var lastMicAudioPTS: CMTime = .invalid
    private let outputURL: URL

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        enableSystemAudio: Bool,
        enableMicrophone: Bool,
        zoomController: ZoomController,
        enableRipple: Bool,
        enableBeautifyBackground: Bool
    ) throws {
        self.outputURL = outputURL
        self.videoWidth = width
        self.videoHeight = height
        self.zoomController = zoomController
        self.enableRipple = enableRipple
        self.enableBeautifyBackground = enableBeautifyBackground
        if let mtlDevice = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: mtlDevice, options: [.workingColorSpace: NSNull()])
        } else {
            self.ciContext = CIContext(options: [.workingColorSpace: NSNull()])
        }
        self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        self.videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        self.videoInput.expectsMediaDataInRealTime = true

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        self.pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: self.videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )
        if assetWriter.canAdd(videoInput) {
            assetWriter.add(videoInput)
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]

        if enableMicrophone {
            let micAudioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000
            ]
            let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: micAudioSettings)
            micInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(micInput) {
                assetWriter.add(micInput)
                self.micAudioInput = micInput
            } else {
                self.micAudioInput = nil
            }
        } else {
            self.micAudioInput = nil
        }

        if enableSystemAudio {
            let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            sysInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(sysInput) {
                assetWriter.add(sysInput)
                self.systemAudioInput = sysInput
            } else {
                self.systemAudioInput = nil
            }
        } else {
            self.systemAudioInput = nil
        }

        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        writeQueue.async { [weak self] in
            guard let self, !self.isFinishing else { return }
            if self.assetWriter.status == .unknown {
                self.assetWriter.startWriting()
            }
            guard self.assetWriter.status == .writing else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { return }

            if !self.sessionStarted {
                guard type == .screen else { return }
                self.assetWriter.startSession(atSourceTime: pts)
                self.sessionStartPTS = pts
                self.sessionStarted = true
            }

            guard pts >= self.sessionStartPTS else { return }

            switch type {
            case .screen:
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                if let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                   let attachments = attachmentsArray.first,
                   let statusRawValue = attachments[SCStreamFrameInfo.status] as? Int,
                   let status = SCFrameStatus(rawValue: statusRawValue),
                   status != .complete {
                    return
                }
                if self.lastVideoPTS.isValid && pts <= self.lastVideoPTS { return }
                guard self.videoInput.isReadyForMoreMediaData else { return }

                let (zoom, focus) = self.zoomController.currentTransform()
                let ripples = self.enableRipple ? self.zoomController.activeRipples() : []
                if zoom <= 1.005 && ripples.isEmpty && !self.enableBeautifyBackground {
                    if self.videoInput.append(sampleBuffer) {
                        self.lastVideoPTS = pts
                    }
                } else if let processed = self.renderProcessedBuffer(pixelBuffer: pixelBuffer, zoom: zoom, focus: focus, ripples: ripples) {
                    if self.pixelBufferAdaptor.append(processed, withPresentationTime: pts) {
                        self.lastVideoPTS = pts
                    }
                } else if self.videoInput.append(sampleBuffer) {
                    self.lastVideoPTS = pts
                }
            case .audio:
                if self.lastSystemAudioPTS.isValid && pts <= self.lastSystemAudioPTS { return }
                if let systemAudioInput = self.systemAudioInput, systemAudioInput.isReadyForMoreMediaData {
                    if systemAudioInput.append(sampleBuffer) {
                        self.lastSystemAudioPTS = pts
                    }
                }
            case .microphone:
                if self.lastMicAudioPTS.isValid && pts <= self.lastMicAudioPTS { return }
                if let micAudioInput = self.micAudioInput, micAudioInput.isReadyForMoreMediaData {
                    if micAudioInput.append(sampleBuffer) {
                        self.lastMicAudioPTS = pts
                    }
                }
            @unknown default:
                break
            }
        }
    }

    private func renderProcessedBuffer(
        pixelBuffer: CVPixelBuffer,
        zoom: CGFloat,
        focus: CGPoint,
        ripples: [(point: CGPoint, progress: CGFloat)]
    ) -> CVPixelBuffer? {
        guard let pool = pixelBufferAdaptor.pixelBufferPool else { return nil }
        var outputBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputBuffer)
        guard status == kCVReturnSuccess, let dstBuffer = outputBuffer else { return nil }

        let w = CGFloat(videoWidth)
        let h = CGFloat(videoHeight)
        var image = CIImage(cvPixelBuffer: pixelBuffer)

        // 1. Overlay click ripples in screen space before zoom
        for ripple in ripples {
            let cx = ripple.point.x * w
            let cy = ripple.point.y * h
            let p = ripple.progress
            let radius = 16.0 + p * 70.0
            let alpha = (1.0 - p) * 0.75

            let ring = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: cx, y: cy),
                "inputRadius0": max(radius - 6.0, 1.0),
                "inputRadius1": radius,
                "inputColor0": CIColor(red: 1.0, green: 0.35, blue: 0.25, alpha: alpha),
                "inputColor1": CIColor(red: 1.0, green: 0.35, blue: 0.25, alpha: 0.0)
            ])?.outputImage?.cropped(to: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))

            if let ring {
                image = ring.composited(over: image)
            }
        }

        // 2. Apply smooth zoom & pan
        if zoom > 1.005 {
            let cropW = w / zoom
            let cropH = h / zoom
            let centerX = focus.x * w
            let centerY = focus.y * h
            let originX = min(max(centerX - cropW / 2, 0), w - cropW)
            let originY = min(max(centerY - cropH / 2, 0), h - cropH)

            image = image
                .cropped(to: CGRect(x: originX, y: originY, width: cropW, height: cropH))
                .transformed(by: CGAffineTransform(translationX: -originX, y: -originY))
                .transformed(by: CGAffineTransform(scaleX: zoom, y: zoom))
        }

        // 3. Apply beautified gradient background, rounded corners & drop shadow
        if enableBeautifyBackground {
            let (bgWithShadow, mask) = ensureBeautifyAssets(width: w, height: h)
            let scale: CGFloat = 0.90
            let insetX = w * (1.0 - scale) / 2.0
            let insetY = h * (1.0 - scale) / 2.0

            let scaledScreen = image
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: insetX, y: insetY))

            let clearBg = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let roundedScreen = scaledScreen.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: clearBg,
                kCIInputMaskImageKey: mask
            ])
            image = roundedScreen.composited(over: bgWithShadow)
        }

        ciContext.render(
            image,
            to: dstBuffer,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return dstBuffer
    }

    private func ensureBeautifyAssets(width w: CGFloat, height h: CGFloat) -> (CIImage, CIImage) {
        if let bg = cachedBackgroundWithShadow, let mask = cachedRoundedMask {
            return (bg, mask)
        }

        let canvasRect = CGRect(x: 0, y: 0, width: w, height: h)
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: h),
            "inputColor0": CIColor(red: 0.14, green: 0.16, blue: 0.34, alpha: 1.0),
            "inputPoint1": CIVector(x: w, y: 0),
            "inputColor1": CIColor(red: 0.32, green: 0.18, blue: 0.44, alpha: 1.0)
        ])?.outputImage?.cropped(to: canvasRect) ?? CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.32, alpha: 1.0)).cropped(to: canvasRect)

        let scale: CGFloat = 0.90
        let insetX = w * (1.0 - scale) / 2.0
        let insetY = h * (1.0 - scale) / 2.0
        let innerRect = CGRect(x: insetX, y: insetY, width: w * scale, height: h * scale)
        let cornerRadius = min(w, h) * 0.025

        let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: innerRect),
            "inputRadius": cornerRadius,
            "inputColor": CIColor.white
        ])?.outputImage?.cropped(to: canvasRect) ?? CIImage(color: .white).cropped(to: canvasRect)

        let shadowRect = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: innerRect.offsetBy(dx: 0, dy: -10)),
            "inputRadius": cornerRadius,
            "inputColor": CIColor(red: 0, green: 0, blue: 0, alpha: 0.55)
        ])?.outputImage?.applyingGaussianBlur(sigma: 28).cropped(to: canvasRect)

        let bgWithShadow = shadowRect?.composited(over: gradient) ?? gradient
        cachedBackgroundWithShadow = bgWithShadow
        cachedRoundedMask = mask
        return (bgWithShadow, mask)
    }

    func finishWriting() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: NSError(domain: "FocusRecord", code: -1))
                    return
                }
                self.isFinishing = true

                guard self.sessionStarted, self.assetWriter.status == .writing else {
                    let err = self.assetWriter.error ?? NSError(
                        domain: "FocusRecord",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "未捕获到有效视频帧或写入状态异常"]
                    )
                    self.assetWriter.cancelWriting()
                    continuation.resume(throwing: err)
                    return
                }

                self.videoInput.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()
                self.assetWriter.finishWriting {
                    if let error = self.assetWriter.error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: self.outputURL)
                    }
                }
            }
        }
    }
}
