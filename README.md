# Digicam

**A retro point-and-shoot with a pro's hands.**

Digicam is an iOS camera app that pairs a film-emulation rendering pipeline with
real manual camera controls — live, at capture time, WYSIWYG. The design synthesis
behind it (a reverse-engineering analysis of Blackmagic Camera, Chromagraph, and
Dazz Cam) lives in [`docs/REA.md`](docs/REA.md); the current UI spec is
[`docs/UI-V2.md`](docs/UI-V2.md).

## What it does

- **Live filtered viewfinder** — the look you pick is the image you see and the
  image you keep. Looks are committed at capture, like a real camera.
- **Eight looks as layered film recipes** (tone curve → color response → bloom →
  halation → grain → vignette), grouped by shooting condition:
  - *Daylight*: CLEAN, CCD03, CHR64, INSTNT
  - *Low light*: N400, MONO, NITE, VHS
- **Clean shooting surface** — looks live behind an FX button in a tool rail,
  not on the viewfinder. The only trace while shooting is a small look pill.
- **Pro monitoring (Blackmagic-style)** — luma histogram, zebra (95 IRE),
  focus peaking, horizon level, rule-of-thirds grid. Overlays are preview-only,
  never baked into captures.
- **Per-parameter manual control** — ISO, shutter, EV, white balance, and focus
  each have their own auto/manual state, set on detented dials that snap to
  photographic stops. Video shows FPS and shutter as an angle (180°-style).
- **Portrait and landscape** — the HUD rotates, not the world.
- **Video recording** with the look baked in and microphone audio.
- **Edit mode** — import any photo or video from the gallery, apply the same
  look recipes, press-to-compare before/after, export a copy (original untouched).
- **Classic date stamp**, amber 7-segment style, baked into photos.
- Tap-to-focus/expose, pinch-to-zoom, front/back cameras, saves to Photos.

## Architecture

```
Digicam/
  Core/
    Look.swift           # film-look recipes as data, with categories
    LookEngine.swift     # Core Image rendering stack (camera + edit share it)
    CameraManager.swift  # AVCaptureSession, manual controls, capture → Photos
    VideoRecorder.swift  # AVAssetWriter: filtered frames + audio → .mov
    VideoExporter.swift  # re-renders imported video through a look recipe
    Monitor.swift        # zebra, peaking, histogram, CoreMotion level
  UI/
    ViewfinderView.swift # MTKView live render of filtered frames
    ContentView.swift    # full-bleed adaptive layout (portrait + landscape)
    ToolRail.swift       # FX/grid/zebra/peak/level/histogram rail + overlays
    LooksDrawer.swift    # bottom-sheet look picker, DAYLIGHT / LOW LIGHT
    ParameterStrip.swift # value chips + ephemeral detented dials
    EditView.swift       # gallery import, look preview, export
    Theme.swift          # amber-on-black OSD visual system
```

Preview path: `AVCaptureVideoDataOutput` → `CIImage` → look recipe → recorder
tap (clean) → monitoring overlays → Metal. Capture path: full-res frame → same
recipe → JPEG → `PHPhotoLibrary`.

## Build & run

Requires Xcode 15+ and a physical iPhone (the Simulator has no camera).

```sh
brew install xcodegen   # once
xcodegen generate
open Digicam.xcodeproj
```

Select your device, set your signing team, and run.

### Tests

`DigicamUITests` is an XCUITest smoke suite that runs on the Simulator (no
camera there, so it covers the chrome, looks drawer, monitor toggles, dials,
landscape layout, tap-to-focus, and edit-mode import/export). Grant the
Simulator permissions first so the export step doesn't hit a denied prompt:

```sh
xcrun simctl boot "iPhone 17"
for s in photos-add camera microphone; do
  xcrun simctl privacy "iPhone 17" grant $s com.nadilla.digicam
done
xcodebuild test -project Digicam.xcodeproj -scheme Digicam \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

Capture, recording, rotation and exposure still need a physical iPhone.

## Design

UI mockups in Figma: https://www.figma.com/design/7NVl2Kv310u11H6xfhD4Hh
(v2 frames are the current design; the unprefixed frame is the superseded v1).
