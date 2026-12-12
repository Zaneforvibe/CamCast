import AppKit
@preconcurrency import AVFoundation
import CoreImage
import MetalKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

enum CameraDisplayMode: String, CaseIterable {
    case realCamera = "真人美颜"
    case avatar3D = "3D 虚拟形象"
}

/// Controls a floating, draggable, circular camera preview window with Metal/CoreImage beauty filtering and 3D avatar mode.
@MainActor
final class CameraPanelController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var mode: CameraDisplayMode = .realCamera {
        didSet { updateMode() }
    }
    @Published var customUSDZName: String?
    @Published var isMirrored: Bool = true
    @Published var isBeautyEnabled: Bool = true
    @Published var beautyIntensity: Double = 0.5
    @Published var diameter: CGFloat = 200 {
        didSet { updatePanelSize() }
    }
    @Published var errorMessage: String?

    private var panel: NSPanel?
    private var previewView: NSView?
    private var mtkView: MTKView?
    private var renderer: CameraBeautyRenderer?
    private var avatarController: AvatarSceneController?
    private let faceTracker = FaceTracker()
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.zane.FocusRecord.cameraSession")
    private let videoOutputQueue = DispatchQueue(label: "com.zane.FocusRecord.videoOutput")
    private var isConfigured = false

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        errorMessage = nil
        Task {
            let granted = await requestCameraAccess()
            guard granted else {
                self.errorMessage = "请在「系统设置 -> 隐私与安全性 -> 摄像头」中授权访问摄像头。"
                return
            }
            self.setupPanelIfNeeded()
            self.configureSessionIfNeeded()
            self.panel?.orderFrontRegardless()
            self.isVisible = true
        }
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    private func setupPanelIfNeeded() {
        guard panel == nil else {
            startSessionIfNeeded()
            return
        }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: screenFrame.maxX - diameter - 32,
            y: screenFrame.minY + 32
        )
        let rect = NSRect(origin: origin, size: NSSize(width: diameter, height: diameter))

        let newPanel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true

        let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        container.layer?.cornerRadius = diameter / 2
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 3
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        container.layer?.backgroundColor = NSColor.black.cgColor

        if let device = MTLCreateSystemDefaultDevice() {
            let metalView = MTKView(frame: container.bounds, device: device)
            metalView.autoresizingMask = [.width, .height]
            metalView.framebufferOnly = false
            metalView.enableSetNeedsDisplay = false
            metalView.isPaused = false
            metalView.preferredFramesPerSecond = 60

            let beautyRenderer = CameraBeautyRenderer(device: device, controller: self, faceTracker: faceTracker)
            metalView.delegate = beautyRenderer

            container.addSubview(metalView)
            self.mtkView = metalView
            self.renderer = beautyRenderer
        }

        let avatar = AvatarSceneController(frame: container.bounds, faceTracker: faceTracker)
        avatar.scnView.isHidden = (mode != .avatar3D)
        container.addSubview(avatar.scnView)
        self.avatarController = avatar
        self.mtkView?.isHidden = (mode == .avatar3D)

        newPanel.contentView = container
        self.panel = newPanel
        self.previewView = container
    }

    private func updateMode() {
        let is3D = (mode == .avatar3D)
        mtkView?.isHidden = is3D
        avatarController?.scnView.isHidden = !is3D
    }

    func selectUSDZModel() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [UTType(filenameExtension: "usdz") ?? .data, UTType(filenameExtension: "scn") ?? .data]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        if openPanel.runModal() == .OK, let url = openPanel.url {
            avatarController?.loadUSDZ(url: url)
            customUSDZName = url.lastPathComponent
        }
    }

    func resetUSDZModel() {
        avatarController?.resetToBuiltInMascot()
        customUSDZName = nil
    }

    private func updatePanelSize() {
        guard let panel, let previewView else { return }
        var frame = panel.frame
        let center = NSPoint(x: frame.midX, y: frame.midY)
        frame.size = NSSize(width: diameter, height: diameter)
        frame.origin = NSPoint(x: center.x - diameter / 2, y: center.y - diameter / 2)
        panel.setFrame(frame, display: true, animate: true)

        previewView.frame = NSRect(origin: .zero, size: frame.size)
        previewView.layer?.cornerRadius = diameter / 2
        mtkView?.frame = previewView.bounds
        avatarController?.scnView.frame = previewView.bounds
    }

    private func configureSessionIfNeeded() {
        let renderer = self.renderer
        let outputQueue = self.videoOutputQueue
        sessionQueue.async { [session, weak self] in
            let needsConfig = !(self?.isConfigured ?? true)
            if needsConfig {
                session.beginConfiguration()
                session.sessionPreset = .high

                let discovery = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .external],
                    mediaType: .video,
                    position: .unspecified
                )
                if let device = discovery.devices.first,
                   let input = try? AVCaptureDeviceInput(device: device),
                   session.canAddInput(input) {
                    session.addInput(input)
                }

                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                output.alwaysDiscardsLateVideoFrames = true
                if let renderer {
                    output.setSampleBufferDelegate(renderer, queue: outputQueue)
                }
                if session.canAddOutput(output) {
                    session.addOutput(output)
                }

                session.commitConfiguration()
                Task { @MainActor [weak self] in
                    self?.isConfigured = true
                }
            }
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    private func startSessionIfNeeded() {
        sessionQueue.async { [session] in
            if !session.isRunning {
                session.startRunning()
            }
        }
    }
}

/// GPU-accelerated Core Image + Metal renderer for real-time skin smoothing and brightening.
private final class CameraBeautyRenderer: NSObject, MTKViewDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let commandQueue: MTLCommandQueue?
    private let ciContext: CIContext
    private let lock = NSLock()
    private var latestImage: CIImage?

    private weak var controller: CameraPanelController?
    private let faceTracker: FaceTracker
    private var cachedMirrored = true
    private var cachedBeautyEnabled = true
    private var cachedBeautyIntensity = 0.5
    private var cachedIs3D = false

    init(device: MTLDevice, controller: CameraPanelController, faceTracker: FaceTracker) {
        self.commandQueue = device.makeCommandQueue()
        self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        self.controller = controller
        self.faceTracker = faceTracker
        super.init()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if cachedIs3D {
            faceTracker.process(sampleBuffer: sampleBuffer)
        } else if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            lock.lock()
            latestImage = ciImage
            lock.unlock()
        }

        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller else { return }
            self.cachedMirrored = controller.isMirrored
            self.cachedBeautyEnabled = controller.isBeautyEnabled
            self.cachedBeautyIntensity = controller.beautyIntensity
            self.cachedIs3D = (controller.mode == .avatar3D)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        var image = latestImage
        lock.unlock()

        guard var ciImage = image,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue?.makeCommandBuffer() else {
            return
        }

        if cachedMirrored {
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
            ciImage = ciImage.transformed(by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y))
        }

        if cachedBeautyEnabled && cachedBeautyIntensity > 0.01 {
            ciImage = applyBeautyFilter(to: ciImage, intensity: cachedBeautyIntensity)
        }

        let drawableSize = view.drawableSize
        let scaleX = drawableSize.width / ciImage.extent.width
        let scaleY = drawableSize.height / ciImage.extent.height
        let scale = max(scaleX, scaleY)

        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offsetX = (drawableSize.width - scaled.extent.width) / 2 - scaled.extent.origin.x
        let offsetY = (drawableSize.height - scaled.extent.height) / 2 - scaled.extent.origin.y
        let centered = scaled.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let bounds = CGRect(origin: .zero, size: drawableSize)
        ciContext.render(
            centered,
            to: drawable.texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func applyBeautyFilter(to input: CIImage, intensity: Double) -> CIImage {
        let clamped = min(max(intensity, 0.0), 1.0)

        // 1. Soft skin smoothing via Gaussian blur blended with original
        let blurRadius = 2.0 + clamped * 6.0
        let blurred = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: blurRadius)
            .cropped(to: input.extent)

        let alpha = CGFloat(clamped * 0.45)
        let alphaVector = CIVector(x: 0, y: 0, z: 0, w: alpha)
        let semiTransparentBlur = blurred.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": alphaVector
        ])

        var result = semiTransparentBlur.composited(over: input)

        // 2. Subtle brightening & warm tone
        result = result.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: clamped * 0.06,
            kCIInputContrastKey: 1.0 + clamped * 0.04,
            kCIInputSaturationKey: 1.0 + clamped * 0.05
        ])

        return result
    }
}
