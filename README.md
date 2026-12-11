# Digicam

**A retro point-and-shoot with a pro's hands.**

Digicam is an iOS camera app that pairs a film-emulation rendering pipeline with
real manual camera controls — live, at capture time, WYSIWYG. The design synthesis
behind it (a reverse-engineering analysis of Blackmagic Camera, Chromagraph, and
Dazz Cam) lives in [`docs/REA.md`](docs/REA.md); the UI spec is
[`docs/UI-V2.md`](docs/UI-V2.md); the QA audit, its fixes and the on-device
measurements are in [`docs/QA-AUDIT.md`](docs/QA-AUDIT.md).

## What it does

**Shooting**
- **What you see is what you get.** The viewfinder shows the whole frame that
  will be captured (4:3 for photos, 16:9 for video), never a crop, with the
  look applied live.
- **Eight looks as layered film recipes**, grouped by shooting condition:
  - *Daylight*: CLEAN, CCD03, CHR64, INSTNT
  - *Low light*: N400, MONO, NITE, VHS — these denoise before adding grain,
    lift shadows and add a small exposure boost
- **Looks behind an FX button**, in a drawer that shows each look on the
  current scene. The only trace while shooting is a small look pill.
- **Manual control, Blackmagic-style.** ISO, shutter, EV, white balance and
  focus each have their own auto/manual state on detented dials that open on
  the camera's live value. Video shows the frame rate and shutter angle.
- **Monitoring**: histogram, zebra and focus peaking (measured on the camera
  signal, not the look), level, grid, zoom readout. Preview-only.
- **Photo**: flash (off/on/auto), self-timer (3 s/10 s), volume buttons as a
  shutter, a seven-segment date stamp, camera metadata kept in the file.
- **Video**: 1080p at 30 fps with the look baked in, torch, microphone only in
  video mode, timecode from the recorded frames.
- **Portrait and landscape**; the orientation locks while recording.
- Settings are remembered between launches.

**Editing**
- Library grid (the system picker inline — no Photos permission needed).
- The same looks plus exposure, contrast, saturation, warmth, grain and crop.
- Before/after split view; imported videos play with the look applied.
- Export keeps the original's date, location and camera data; video export
  shows progress and can be cancelled; Share the result.

**Reliability**
- Every save reports its result; nothing is lost silently when Photos access
  is off.
- Handles interruptions (calls, other apps, media resets), backgrounding,
  heat, low storage, and keeps the screen awake while shooting.

## Architecture

```
Digicam/
  Core/
    Look.swift              # film-look recipes as data, with categories
    LookEngine.swift        # Core Image rendering stack shared by camera and editor
    EditRecipe.swift        # adjustments + crop + look, one recipe for every output
    CameraManager.swift     # AVCaptureSession, modes, manual controls, capture
    VideoRecorder.swift     # AVAssetWriter: rendered frames + audio → .mov
    VideoExporter.swift     # live/exported video through an EditRecipe
    EditSession.swift       # editor state: loading, preview, export, cleanup
    PhotoSaver.swift        # Photos access and saving with reported outcomes
    Monitor.swift           # zebra, peaking, histogram, CoreMotion level
    SevenSegment.swift      # date stamp digits, shared by photo and preview
    CameraPreferences.swift # remembered settings
    StorageInfo.swift       # free space checks
  UI/
    ContentView.swift       # camera screen, portrait and landscape layouts
    ViewfinderView.swift    # Metal viewfinder (draws only new frames)
    FrameGeometry.swift     # fitted frame rect and tap → sensor mapping
    ToolRail.swift          # FX / grid / zebra / peaking / level / histogram
    LooksDrawer.swift       # look picker with live thumbnails
    ParameterStrip.swift    # value chips and detented dials
    EditView.swift          # editor layout, compare canvas
    LastShotView.swift      # last-shot viewer
    CaptureButtonsView.swift# volume buttons as shutter
    NoticeView.swift        # saved / not saved / paused messages
    Theme.swift             # amber-on-black OSD visual system
  Debug/
    QAAutopilot.swift       # debug-only on-device walk-through
```

Preview path: camera frame → look recipe → rendered once on the GPU
(pipelined, one frame in flight) → recorder, viewfinder, histogram.
Photo path: full-resolution frame → same recipe → JPEG with metadata, on its
own queue → Photos.

## Build & run

Requires Xcode 15+ and an iPhone (the Simulator has no camera).

```sh
brew install xcodegen   # once
xcodegen generate
open Digicam.xcodeproj
```

The signing team is set in `project.yml`. On the phone, trust the developer
certificate once: Settings → General → VPN & Device Management.

## Tests

- **Unit tests** (`DigicamTests`): frame geometry and tap mapping, crop,
  look math, formatting, the date-stamp renderer, saved settings, and the
  editor's metadata handling.
- **UI smoke tests** (`DigicamUITests/SmokeTests`, Simulator): the camera
  screen, looks drawer, monitor toggles, dials, landscape, tap-to-focus, and
  edit-mode pick, adjust, crop, compare, export.

```sh
xcrun simctl boot "iPhone 17"
for s in photos-add camera microphone; do
  xcrun simctl privacy "iPhone 17" grant $s com.nadilla.digicam
done
xcodebuild test -project Digicam.xcodeproj -scheme Digicam \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

Each run saves an edited copy into the Simulator's photo library, and the
next run may pick that copy; `xcrun simctl erase "iPhone 17"` restores the
sample photos (give the photo service a minute to index after a reset).

- **On-device walk-through** (`scripts/device-qa.sh`): builds a debug app,
  runs the QA autopilot on the connected iPhone with the real camera, and
  copies its log, frames, screenshots and captured photo to `qa-out/`. It
  measures frame rate and GPU time per look, capture latency, dial start
  values, rotation, metadata and editor export.

```sh
scripts/device-qa.sh
cat qa-out/journey.txt
```

## Design

UI mockups in Figma: https://www.figma.com/design/7NVl2Kv310u11H6xfhD4Hh
(v2 frames are the current design; the unprefixed frame is the superseded v1).
