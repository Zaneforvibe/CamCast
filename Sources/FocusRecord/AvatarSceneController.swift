import AppKit
import SceneKit
import SceneKit.ModelIO

/// Renders a 3D virtual character (built-in mascot or custom .usdz) driven by FaceTracker.
final class AvatarSceneController: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    let scnView: SCNView
    private let scene = SCNScene()
    private let headNode = SCNNode()
    private var mouthNode: SCNNode?
    private var customModelNode: SCNNode?
    private let faceTracker: FaceTracker
    private var lastRenderTime: TimeInterval = 0
    private var dispYaw: CGFloat = 0
    private var dispPitch: CGFloat = 0
    private var dispRoll: CGFloat = 0
    private var dispMouth: CGFloat = 0

    init(frame: NSRect, faceTracker: FaceTracker) {
        self.faceTracker = faceTracker
        self.scnView = SCNView(frame: frame)
        super.init()

        scnView.autoresizingMask = [.width, .height]
        scnView.scene = scene
        scnView.delegate = self
        scnView.isPlaying = true
        scnView.preferredFramesPerSecond = 60
        scnView.antialiasingMode = .multisampling2X
        scnView.backgroundColor = NSColor(red: 0.10, green: 0.12, blue: 0.24, alpha: 1.0)

        setupCameraAndLights()
        setupBuiltInMascot()
    }

    private func setupCameraAndLights() {
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 38
        cameraNode.position = SCNVector3(0, 0.1, 3.4)
        scene.rootNode.addChildNode(cameraNode)

        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 1000
        keyLight.position = SCNVector3(2, 3, 4)
        keyLight.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(keyLight)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 450
        ambient.light?.color = NSColor(white: 0.9, alpha: 1.0)
        scene.rootNode.addChildNode(ambient)

        scene.rootNode.addChildNode(headNode)
    }

    private func setupBuiltInMascot() {
        headNode.childNodes.forEach { $0.removeFromParentNode() }
        customModelNode = nil

        // Main chubby head
        let headGeo = SCNSphere(radius: 0.85)
        headGeo.segmentCount = 48
        let skinMat = SCNMaterial()
        skinMat.diffuse.contents = NSColor(red: 0.40, green: 0.72, blue: 0.98, alpha: 1.0) // Sky-blue mascot
        skinMat.roughness.contents = 0.45
        headGeo.materials = [skinMat]
        let headMesh = SCNNode(geometry: headGeo)
        headNode.addChildNode(headMesh)

        // Cute ears
        let earGeo = SCNCone(topRadius: 0.06, bottomRadius: 0.24, height: 0.42)
        earGeo.materials = [skinMat]
        for xSign: CGFloat in [-1, 1] {
            let ear = SCNNode(geometry: earGeo)
            ear.position = SCNVector3(xSign * 0.56, 0.72, -0.05)
            ear.eulerAngles = SCNVector3(0, 0, -xSign * 0.35)
            headNode.addChildNode(ear)
        }

        // Big expressive eyes
        let eyeGeo = SCNSphere(radius: 0.14)
        let eyeMat = SCNMaterial()
        eyeMat.diffuse.contents = NSColor(red: 0.08, green: 0.08, blue: 0.12, alpha: 1.0)
        eyeMat.specular.contents = NSColor.white
        eyeGeo.materials = [eyeMat]

        let highlightGeo = SCNSphere(radius: 0.045)
        let highlightMat = SCNMaterial()
        highlightMat.diffuse.contents = NSColor.white
        highlightMat.emission.contents = NSColor.white
        highlightGeo.materials = [highlightMat]

        for xSign: CGFloat in [-1, 1] {
            let eye = SCNNode(geometry: eyeGeo)
            eye.position = SCNVector3(xSign * 0.30, 0.14, 0.74)
            let highlight = SCNNode(geometry: highlightGeo)
            highlight.position = SCNVector3(0.04, 0.05, 0.11)
            eye.addChildNode(highlight)
            headNode.addChildNode(eye)
        }

        // Rosy cheeks
        let cheekGeo = SCNSphere(radius: 0.11)
        let cheekMat = SCNMaterial()
        cheekMat.diffuse.contents = NSColor(red: 1.0, green: 0.55, blue: 0.65, alpha: 0.85)
        cheekGeo.materials = [cheekMat]
        for xSign: CGFloat in [-1, 1] {
            let cheek = SCNNode(geometry: cheekGeo)
            cheek.scale = SCNVector3(1.2, 0.7, 0.4)
            cheek.position = SCNVector3(xSign * 0.46, -0.08, 0.68)
            headNode.addChildNode(cheek)
        }

        // Animated mouth
        let mouthGeo = SCNCapsule(capRadius: 0.09, height: 0.24)
        let mouthMat = SCNMaterial()
        mouthMat.diffuse.contents = NSColor(red: 0.85, green: 0.25, blue: 0.35, alpha: 1.0)
        mouthGeo.materials = [mouthMat]
        let mouth = SCNNode(geometry: mouthGeo)
        mouth.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
        mouth.position = SCNVector3(0, -0.24, 0.78)
        mouth.scale = SCNVector3(0.4, 1.0, 0.6)
        headNode.addChildNode(mouth)
        self.mouthNode = mouth
    }

    func loadUSDZ(url: URL) {
        guard let loadedScene = try? SCNScene(url: url, options: nil) else { return }
        headNode.childNodes.forEach { $0.removeFromParentNode() }
        mouthNode = nil

        let container = SCNNode()
        for child in loadedScene.rootNode.childNodes {
            container.addChildNode(child)
        }

        let (minVec, maxVec) = container.boundingBox
        let sizeX = maxVec.x - minVec.x
        let sizeY = maxVec.y - minVec.y
        let sizeZ = maxVec.z - minVec.z
        let maxDim = max(sizeX, max(sizeY, sizeZ))
        if maxDim > 0 {
            let scale = 1.6 / maxDim
            container.scale = SCNVector3(scale, scale, scale)
            let centerX = (minVec.x + maxVec.x) * 0.5 * scale
            let centerY = (minVec.y + maxVec.y) * 0.5 * scale
            let centerZ = (minVec.z + maxVec.z) * 0.5 * scale
            container.position = SCNVector3(-centerX, -centerY, -centerZ)
        }

        headNode.addChildNode(container)
        customModelNode = container
    }

    func resetToBuiltInMascot() {
        setupBuiltInMascot()
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = lastRenderTime > 0 ? min(max(time - lastRenderTime, 0.001), 0.05) : (1.0 / 60.0)
        lastRenderTime = time

        let state = faceTracker.currentState()
        let alpha = 1.0 - exp(-14.0 * CGFloat(dt))

        dispYaw += (CGFloat(state.yaw) - dispYaw) * alpha
        dispPitch += (CGFloat(state.pitch) - dispPitch) * alpha
        dispRoll += (CGFloat(state.roll) - dispRoll) * alpha
        dispMouth += (CGFloat(state.mouthOpen) - dispMouth) * (1.0 - exp(-18.0 * CGFloat(dt)))

        headNode.eulerAngles = SCNVector3(-dispPitch * 0.6, dispYaw * 0.8, -dispRoll * 0.5)

        if let mouthNode {
            let openScale = 0.35 + dispMouth * 1.4
            mouthNode.scale = SCNVector3(openScale, 1.0, 0.6)
        }
    }
}
