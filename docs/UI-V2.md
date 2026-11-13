# Digicam UI v2 — Redesign spec

Mockups: https://www.figma.com/design/7NVl2Kv310u11H6xfhD4Hh (frames prefixed `v2 /`).
This spec supersedes the v1 layout (look carousel on the main screen).

## 1. Clean viewfinder: looks move behind an FX button

The look carousel is removed from the shooting screen. A vertical **tool rail**
sits on the right edge of the viewfinder (left edge in landscape):

| Rail button | Action |
|---|---|
| FX | Opens the Looks drawer (bottom sheet) |
| Grid | Rule-of-thirds overlay on/off |
| Zebra | Overexposure stripes on/off (95 IRE) |
| Peak | Focus peaking on/off |
| Level | Horizon level indicator on/off |

Active tools get an amber ring. The only on-viewfinder trace of the look system
is a small pill at the top: current look name + intensity (e.g. `CCD03 · 100%`).
Tapping the pill also opens the drawer.

## 2. Looks drawer, split by shooting condition

Bottom sheet with two sections and a single intensity slider:

- **DAYLIGHT** — looks that need light: CLEAN, CCD03, CHR64, INSTNT
- **LOW LIGHT** — looks tuned for high ISO: N400 (pushed negative), MONO
  (pushed to 1600), **NITE** (new: night CCD — heavy grain, strong bloom,
  cool cast), VHS

Rationale: film stocks and sensors behave differently in the dark; grouping by
condition answers the user's actual question ("what works right now?") instead
of making them scrub a flat list.

## 3. Orientation support (Blackmagic-style)

The app supports portrait and landscape. The HUD rotates, not the world:

- Status bar stays on the long top edge: wordmark, timecode + REC dot (video),
  format/fps, free storage, battery.
- Tool rail moves to the left thumb; record cluster (flip / record / gallery)
  to the right thumb.
- Parameter chips stay on the bottom edge.

## 4. Blackmagic features adopted

- **Luma histogram** — small scope, bottom-left of the viewfinder.
- **Zebra** (95 IRE) and **focus peaking** toggles in the rail.
- **Level indicator** — center horizon line, amber when level.
- **Status readouts** — format/megapixels, free storage, battery; timecode
  while recording.
- **Shutter angle for video** — the SHTR chip shows degrees in video mode
  (180° at 30fps = 1/60) and fractions in photo mode.
- **FPS chip** in video mode.

## 5. Edit mode (Chromagraph / Dazz synthesis)

New flow, entered from the gallery thumb (labeled EDIT) or a tab bar:

1. **Library** — grid of the user's photo-library items plus an IMPORT cell
   (PhotosPicker). Photos and videos both supported.
2. **Editor** — the imported item with: before/after compare divider,
   DAYLIGHT/LOW LIGHT segmented control, look chips, intensity slider,
   date-stamp toggle, EXPORT (saves a copy; original untouched).

The editor reuses the exact same `LookEngine` recipes as the camera, so a look
chosen in the edit room matches the same look shot live.

## Implementation order (once Xcode is available)

1. Rail + drawer refactor of ContentView (removes carousel)
2. Orientation-adaptive layout (portrait/landscape)
3. NITE look + look categories in `Look.swift`
4. Histogram (vImage or Metal reduction), zebra + peaking (Core Image), level (CoreMotion)
5. Edit mode: PhotosPicker import, editor view, export pipeline
6. Video chips: fps + shutter-angle display
