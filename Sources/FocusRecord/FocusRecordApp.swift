import AppKit
import SwiftUI

@main
struct FocusRecordApp: App {
    @StateObject private var cameraController = CameraPanelController()
    @StateObject private var recorder = ScreenRecorder()

    var body: some Scene {
        WindowGroup("FocusRecord") {
            ControlPanelView(cameraController: cameraController, recorder: recorder)
                .frame(width: 340)
        }
        .windowResizability(.contentSize)

        MenuBarExtra("FocusRecord", systemImage: recorder.isRecording ? "record.circle.fill" : "video.circle") {
            if recorder.isRecording {
                Button("停止录制 (\(recorder.elapsedSeconds)s)") {
                    recorder.stopRecording()
                }
            } else {
                Button("开始录制") {
                    recorder.startRecording()
                }
            }
            Divider()
            Button(cameraController.isVisible ? "隐藏摄像头圆窗" : "显示摄像头圆窗") {
                cameraController.toggle()
            }
            Button("打开录制文件夹") {
                NSWorkspace.shared.open(recorder.recordingsDirectory)
            }
            Divider()
            Button("退出 FocusRecord") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

struct ControlPanelView: View {
    @ObservedObject var cameraController: CameraPanelController
    @ObservedObject var recorder: ScreenRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "record.circle.fill")
                    .font(.title2)
                    .foregroundStyle(recorder.isRecording ? .red : .accentColor)
                Text("FocusRecord MVP")
                    .font(.headline)
                Spacer()
                if recorder.isRecording {
                    Text(formatDuration(recorder.elapsedSeconds))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Toggle("前置摄像头悬浮圆窗", isOn: Binding(
                    get: { cameraController.isVisible },
                    set: { newValue in
                        if newValue {
                            cameraController.show()
                        } else {
                            cameraController.hide()
                        }
                    }
                ))

                if cameraController.isVisible {
                    Picker("圆窗模式", selection: $cameraController.mode) {
                        ForEach(CameraDisplayMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if cameraController.mode == .realCamera {
                        Toggle("镜像画面", isOn: $cameraController.isMirrored)
                        Toggle("美颜（磨皮提亮）", isOn: $cameraController.isBeautyEnabled)
                        if cameraController.isBeautyEnabled {
                            HStack {
                                Text("美颜强度")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Slider(value: $cameraController.beautyIntensity, in: 0...1)
                            }
                        }
                    } else {
                        HStack {
                            Button("导入 .usdz 模型") {
                                cameraController.selectUSDZModel()
                            }
                            if cameraController.customUSDZName != nil {
                                Button("恢复默认") {
                                    cameraController.resetUSDZModel()
                                }
                            }
                        }
                        if let name = cameraController.customUSDZName {
                            Text("当前模型：\(name)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    HStack {
                        Text("圆窗大小")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $cameraController.diameter) {
                            Text("小").tag(CGFloat(150))
                            Text("中").tag(CGFloat(200))
                            Text("大").tag(CGFloat(260))
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("录制系统声音", isOn: $recorder.recordSystemAudio)
                Toggle("录制麦克风", isOn: $recorder.recordMicrophone)
                Toggle("点击自动放大", isOn: $recorder.autoZoomOnClick)
                if recorder.autoZoomOnClick {
                    HStack {
                        Text("放大倍数")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $recorder.zoomScale) {
                            Text("1.5x").tag(CGFloat(1.5))
                            Text("1.8x").tag(CGFloat(1.8))
                            Text("2.2x").tag(CGFloat(2.2))
                        }
                        .pickerStyle(.segmented)
                    }
                }
                Toggle("点击波纹特效", isOn: $recorder.clickRippleEnabled)
                Toggle("按键提示浮层", isOn: $recorder.keystrokeOverlayEnabled)
                Toggle("美化背景与圆角", isOn: $recorder.beautifyBackground)
            }
            .disabled(recorder.isRecording)

            Divider()

            HStack(spacing: 12) {
                Button {
                    if recorder.isRecording {
                        recorder.stopRecording()
                    } else {
                        recorder.startRecording()
                    }
                } label: {
                    Label(
                        recorder.isRecording ? "停止录制" : "开始录制",
                        systemImage: recorder.isRecording ? "stop.fill" : "video.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(recorder.isRecording ? .red : .accentColor)
                .controlSize(.large)

                Button {
                    NSWorkspace.shared.open(recorder.recordingsDirectory)
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.large)
                .help("打开录制文件夹 (~/Movies/FocusRecord)")
            }

            if let error = cameraController.errorMessage ?? recorder.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let savedURL = recorder.lastSavedURL {
                Text("已保存：\(savedURL.lastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(20)
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
