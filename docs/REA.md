# Digicam — Reverse Engineering Analysis (REA)

Reference apps: **Blackmagic Camera**, **Chromagraph**, **Dazz Cam**
Goal: extract the interaction architecture, camera-control model, and image-processing
character of each, then synthesize an original product — not a clone.

---

## 1. Blackmagic Camera (pro control model)

### Interface architecture
- **Single-surface design.** Everything lives on one screen; no nested settings safari
  for shooting decisions. The viewfinder is never covered more than ~25%.
- **Bottom parameter strip.** A horizontal row of live-value "chips" — FPS, shutter
  (angle/speed), ISO, WB, tint, lens — each showing its *current value at all times*.
  Tapping a chip expands an ephemeral dial/slider directly above the strip; tapping
  elsewhere dismisses it. This is the app's core invention: state visibility + one-tap
  reach, with zero modal navigation.
- **Top status bar.** Codec/resolution, timecode, storage, battery — read-only status,
  separated from controls. Status up top, verbs at the bottom (thumb zone).
- **HUD toggle.** A single swipe/tap hides all chrome for a clean framing view.

### Interaction patterns
- Dials are **horizontal drag surfaces** with detents at standard photographic values
  (ISO 100/200/400…, shutter 1/50, 1/60, 1/125…), not free-floating sliders —
  values snap to what a camera operator expects.
- **A↔M toggles per-parameter**, not a global "pro mode." ISO can be manual while WB
  stays auto. This granularity is the key differentiator from stock camera apps.
- Tap-to-focus/expose on the viewfinder with visual confirmation reticle.

### What we take
The parameter-chip strip, per-parameter auto/manual, detented dials, status-top /
controls-bottom split. **What we leave:** the cinema-oriented depth (timecode, codecs,
multi-cam sync) — wrong altitude for a stills-first retro camera.

---

## 2. Chromagraph (film-look rendering model)

### Processing characteristics
- Its looks are built like **film emulation stacks**, not Instagram filters: a tone
  curve with lifted blacks and rolled highlights → per-channel color response (e.g.
  muted greens for color-negative stock) → grain that is *luminance-weighted*
  (stronger in mid-tones, like real silver halide) → subtle halation on highlights.
- **Grain is resolution-independent** — scaled to output size so photos don't look
  like a noise overlay was pasted on.
- Looks are **named like film stocks** and parameterized: one look is a recipe, and
  intensity scales the whole recipe coherently rather than cross-fading to the
  original image.

### UX
- Restrained, typographic UI; the look name and a single intensity control are the
  only creative decisions at shoot time. Decision cost is kept near zero.

### What we take
The layered recipe model (curve → color → grain → halation → vignette), luminance-
weighted grain, coherent intensity scaling. **What we leave:** its editing-oriented
workflow; Digicam commits to the look at capture, like a real camera.

---

## 3. Dazz Cam (playfulness & capture ritual model)

### Interface architecture
- **Camera-as-object metaphor.** You pick a *camera*, not a filter — each has a name,
  an era, and a personality. Switching cameras changes the whole rendering character.
- **Horizontal camera carousel** at the bottom; swipe to change, the viewfinder
  updates live. The live preview *is* the filter preview — WYSIWYG capture.
- **Date stamp** in the classic orange 7-segment style, baked into the photo — the
  single highest-nostalgia-per-pixel feature in the genre.

### Processing characteristics
- Early-digicam look: CCD bloom on highlights, cool-shifted whites, punchy
  saturation, slight oversharpening — the "2003 point-and-shoot" signature.
- Imperfection as a feature: light leaks, vignette, mild chromatic fringing.

### What we take
Commit-at-capture philosophy, the camera/look carousel with live WYSIWYG preview,
the date stamp, the CCD-era rendering signature. **What we leave:** skeuomorphic
camera-body chrome and the paywall-per-camera model; Digicam keeps one coherent UI.

---

## 4. Synthesis → Digicam product thesis

> **A retro point-and-shoot with a pro's hands.**
> Dazz Cam's soul (committed, characterful capture), Chromagraph's rendering rigor
> (real film-emulation stacks), Blackmagic's control grammar (visible-state chips,
> per-parameter A/M, detented dials).

The gap in the market: retro-cam apps hide exposure control; pro-cam apps have no
character. Nobody offers *manual ISO/shutter/WB feeding a film-emulation pipeline
live*. That's Digicam.

### Information architecture (single surface, Blackmagic-style)
```
┌──────────────────────────────────┐
│ status: fmt · grid · flash · ⚙   │  read-only / toggles
│                                  │
│          VIEWFINDER              │  filtered live (WYSIWYG)
│       tap-to-focus/expose        │  date stamp preview overlay
│                                  │
│   ‹ CCD03 · N400 · CHR64 … ›     │  look carousel (Dazz)
│   [gallery]   ( ◉ )   [flip]     │  capture row
│  ISO 400 | 1/60 | WB A | EV 0.0  │  parameter chips (Blackmagic)
│        ── detented dial ──       │  ephemeral, per-chip
└──────────────────────────────────┘
```

### The six launch looks (recipes, Chromagraph-style stacks)
| Look | Era ref | Curve | Color | Texture |
|------|---------|-------|-------|---------|
| **CCD03** | 2003 digicam | punchy, clipped highs | cool whites, sat +15% | highlight bloom, oversharpen |
| **N400** | color negative | lifted blacks, soft rolloff | muted greens, warm skin | mid-weighted grain |
| **CHR64** | slide film | high contrast S-curve | warm, deep blues | fine grain, slight halation |
| **MONO** | B&W 400 | strong S-curve | desaturated, red-filter sky | coarse grain, vignette |
| **INSTNT** | instant film | lifted blacks, cream highs | cyan shadows, magenta mids | heavy vignette, soft focus |
| **VHS** | camcorder | crushed, low contrast | blue-green shift, desat | bloom, strong vignette |

### Non-goals (v1)
Video recording, LUT import, scopes (histogram/zebra), look editing, Android.

### Engineering mapping
- `AVCaptureSession` + `AVCaptureVideoDataOutput` → `CIImage` → look recipe
  (`CIToneCurve`, `CIColorMatrix`, `CIBloom`, grain via `CIRandomGenerator`,
  `CIVignette`) → `MTKView` live render. Same recipe applied to the full-res
  `AVCapturePhotoOutput` frame at capture, then saved via `PHPhotoLibrary`.
- Manual controls: `setExposureModeCustom(duration:iso:)`,
  `setWhiteBalanceModeLocked(with:)` from temperature/tint,
  `setFocusModeLocked(lensPosition:)` — each with an A/M chip state.
