import AVFoundation
import Foundation
import Vision

/// Extracts smoothed head pose (pitch, yaw, roll) and mouth openness from camera frames using Apple Vision.
final class FaceTracker: @unchecked Sendable {
    struct FaceState: Sendable {
        var yaw: Float = 0       // left/right
        var pitch: Float = 0     // up/down
        var roll: Float = 0      // tilt
        var mouthOpen: Float = 0 // 0...1
        var hasFace: Bool = false
    }

    private let lock = NSLock()
    private var state = FaceState()
    private var isProcessing = false
    private var lastProcessTime: CFTimeInterval = 0
    private let minProcessInterval: CFTimeInterval = 1.0 / 24.0
    private let visionQueue = DispatchQueue(label: "com.zane.FocusRecord.visionQueue", qos: .userInteractive)

    func currentState() -> FaceState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func process(sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        if isProcessing || (now - lastProcessTime) < minProcessInterval {
            lock.unlock()
            return
        }
        isProcessing = true
        lastProcessTime = now
        lock.unlock()

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            lock.lock()
            isProcessing = false
            lock.unlock()
            return
        }

        visionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.isProcessing = false
                self.lock.unlock()
            }

            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            do {
                try handler.perform([request])
                guard let face = request.results?.first else {
                    self.lock.lock()
                    self.state.hasFace = false
                    self.lock.unlock()
                    return
                }

                let yaw = face.yaw?.floatValue ?? 0
                let roll = face.roll?.floatValue ?? 0
                var pitch: Float = 0
                var mouthOpen: Float = 0

                if let landmarks = face.landmarks {
                    if let nose = landmarks.nose?.normalizedPoints,
                       let leftEye = landmarks.leftEye?.normalizedPoints,
                       let rightEye = landmarks.rightEye?.normalizedPoints,
                       let noseTip = nose.last,
                       let le = leftEye.first,
                       let re = rightEye.first {
                        let eyeMidY = Float((le.y + re.y) * 0.5)
                        let diff = Float(noseTip.y) - eyeMidY
                        pitch = (diff + 0.18) * 2.2
                    }

                    if let innerLips = landmarks.innerLips?.normalizedPoints, innerLips.count >= 4 {
                        let ys = innerLips.map { Float($0.y) }
                        if let minY = ys.min(), let maxY = ys.max() {
                            let openness = (maxY - minY) * 9.0
                            mouthOpen = min(max(openness, 0.0), 1.0)
                        }
                    }
                }

                self.lock.lock()
                // Exponential smoothing
                let alpha: Float = 0.35
                self.state.yaw += (yaw - self.state.yaw) * alpha
                self.state.pitch += (pitch - self.state.pitch) * alpha
                self.state.roll += (roll - self.state.roll) * alpha
                self.state.mouthOpen += (mouthOpen - self.state.mouthOpen) * 0.45
                self.state.hasFace = true
                self.lock.unlock()
            } catch {
                // Ignore transient Vision errors
            }
        }
    }
}
