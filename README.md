# Digicam

**A retro point-and-shoot with a pro's hands.**

Digicam is an iOS camera app that pairs a film-emulation rendering pipeline with
real manual camera controls — live, at capture time, WYSIWYG. The design synthesis
behind it (a reverse-engineering analysis of Blackmagic Camera, Chromagraph, and
Dazz Cam) lives in [`docs/REA.md`](docs/REA.md).

## What it does

- **Live filtered viewfinder** — the look you pick is the image you see and the
  image you keep. Looks are committed at capture, like a real camera.
- **Six looks**, built as layered film-emulation recipes (tone curve → color
  response → bloom → grain → vignette): CLEAN, CCD03, N400, CHR64, MONO, INSTNT, VHS.
- **Per-parameter manual control** (Blackmagic-style): ISO, shutter, EV, white
  balance, and focus each have their own auto/manual state, set on detented dials
  that snap to photographic stops.
- **Classic date stamp**, amber 7-segment style, baked into the photo.
- **Video recording** with the look baked in — the file matches the viewfinder,
  with microphone audio, saved to Photos.
- **Halation** — the warm glow film produces around bright lights, rendered as a
  real highlight-extract → blur → warm-tint → screen-blend pass.
- Tap-to-focus/expose, pinch-to-zoom, rule-of-thirds grid, front/back cameras,
  saves to Photos.

## Architecture

```
Digicam/
  Core/
    Look.swift           # film-look recipes as data
    LookEngine.swift     # Core Image rendering stack (shared by preview & capture)
    CameraManager.swift  # AVCaptureSession, manual controls, capture → Photos
    VideoRecorder.swift  # AVAssetWriter: filtered frames + audio → .mov
  UI/
    ViewfinderView.swift # MTKView live render of filtered frames
    ContentView.swift    # single-surface layout
    ParameterStrip.swift # value chips + ephemeral detented dials
    LookCarousel.swift   # look selection + intensity dial
    Theme.swift          # amber-on-black OSD visual system
```

Preview path: `AVCaptureVideoDataOutput` → `CIImage` → look recipe → Metal.
Capture path: `AVCapturePhotoOutput` full-res frame → same recipe → JPEG → `PHPhotoLibrary`.

## Build & run

Requires Xcode 15+ and a physical iPhone (the Simulator has no camera).

```sh
brew install xcodegen   # once
xcodegen generate
open Digicam.xcodeproj
```

Select your device, set your signing team, and run.

## Design

UI mockup in Figma: https://www.figma.com/design/7NVl2Kv310u11H6xfhD4Hh
The analysis of the reference apps that shaped the design is in [docs/REA.md](docs/REA.md).
