# CamCast

A lightweight, native macOS screen recorder built with Swift, ScreenCaptureKit, Metal, Core Image, Apple Vision, and SceneKit — designed for product demos, tutorials, and talking-head recordings with zero post-production wait.

## Features

- **60fps Screen Recording**: Powered by `ScreenCaptureKit` and `AVAssetWriter`, capturing main display, system audio, and microphone simultaneously.
- **Floating Circular Camera**: Draggable, resizable (`S / M / L`) always-on-top circular webcam overlay with default mirroring.
- **Real-time Beauty Filter**: GPU-accelerated `Metal + Core Image` skin smoothing and brightening.
- **3D Virtual Avatar Mode**: Real-time face tracking via Apple `Vision` (`yaw`, `pitch`, `roll`, mouth openness) driving a built-in 3D mascot or custom `.usdz` / `.scn` models in `SceneKit`.
- **Auto-Zoom on Click**: Smoothly zooms in and pans to clicked areas, then eases back out.
- **Click Ripple & Keystroke HUD**: Visual ripple rings on mouse clicks and a floating shortcut pill overlay.
- **Beautified Frame**: Optional gradient background, rounded corners, and drop shadow rendered in real time.

## Requirements

- macOS 14.0+ (macOS 15.0+ recommended for built-in microphone capture via `ScreenCaptureKit`)
- Swift 6.0+

## Build & Run

```bash
swift build -c release
swift run
```

Or package as a standalone `.app` bundle and grant **Screen Recording**, **Camera**, **Microphone**, and **Accessibility** (optional, for global keystroke overlay) permissions in **System Settings -> Privacy & Security**.
