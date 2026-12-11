# Digicam QA audit

Date: 2026-12-11. Build: 0.1.0 (1), commit `f583d8d` plus uncommitted rendering and rotation fixes.
Device: iPhone XR (A12, 3 GB RAM), iOS 18.7.12.

The audit covers the app as a user would use it: first launch, shooting photos,
recording video, the manual controls, the looks, the monitoring tools,
rotation, and edit mode. Every finding has an ID, a severity, and the evidence
behind it.

- **Severity.** *Critical*: data loss, crash, or a core promise broken.
  *High*: a main feature misbehaves in normal use. *Medium*: wrong or confusing
  but has a workaround. *Low*: polish.
- **Evidence.** *Code*: found by reading the source. *Device*: seen on the
  iPhone during the automated walk-through (screenshots in the test results).

**Device run.** After the code audit, the app ran on the iPhone XR through a
debug-only autopilot (`scripts/device-qa.sh`) that drives the real camera and
records frame rate, GPU time, screenshots, the captured photo and its
metadata. Section 11 lists what the device run found that code reading
missed, and the numbers that confirm the fixes.

## 1. First launch and permissions

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| P1 | Medium | The app asks for camera and microphone access back to back on first launch, even if the user only wants photos. Apple's guidance is to ask for the microphone when the user first switches to video. | Code |
| P2 | Critical | Photos access is never checked before saving. The first shot triggers the system prompt mid-capture. If the user declines, every photo and video after that is silently thrown away, and the app never says so. | Code |
| P3 | Medium | With camera access denied, the screen says "Enable it in Settings" but has no button to open Settings. The shutter, dials and rail stay visible over a black screen and do nothing. | Code |
| P4 | Medium | With microphone access denied, video records with no sound and the app gives no notice. | Code |
| P5 | High | The microphone is attached to the camera session the whole time the app is open. iOS shows the orange "microphone in use" dot even in photo mode, and opening the app stops any music the user is playing (Spotify, Apple Music). | Code |
| P6 | Low | The Photos permission text says "saves your photos", but the app also saves videos. | Code |
| P7 | High | On first launch the live preview stays black until the user answers the microphone prompt, because the camera only starts after that prompt is dismissed. | Code |

## 2. Viewfinder (live preview)

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| V1 | Critical | The preview is not what you get. The 4:3 camera frame is stretched to fill the whole tall screen, so in portrait about 38% of the width is cut off the preview but still lands in the photo. The status bar and bottom panel also cover the top and bottom of the preview. | Code |
| V2 | High | Video records at the preview's 4:3 size, not 16:9 HD, because the camera stays in photo mode. | Code |
| V3 | High | Every camera frame gets the full look recipe at full frame size, including wide blurs. On the XR, 1080p video with heavy looks dropped to 26–29 fps. | Device |
| V4 | Medium | Film grain is a fixed pattern, so in the live preview and in videos it does not move between frames. It looks like dirt on the lens, not grain. | Code |
| V5 | Medium | The date stamp shows on the preview in video mode, but it is never burned into videos. | Code |
| V6 | Medium | The preview date stamp sits at the corner of the screen, but the saved stamp sits at the corner of the full 4:3 photo. Because of V1 they are in different places. | Code |
| V7 | Medium | Zebra (overexposure stripes) measures the image after the look is applied. Looks that pull highlights down (N400 tops out at 94%, INSTNT at 90%) hide real clipping, so zebra never warns. | Code |
| V8 | Medium | Focus peaking runs on the grainy, sharpened image. On high-grain looks (MONO, NITE) the grain lights up red everywhere, so peaking becomes useless. | Code |
| V9 | Low | The histogram rescales to its tallest bar on every update, so it jumps around and you cannot compare frames. | Code |
| V10 | Low | With the phone lying flat, the level indicator spins at random instead of saying "flat". | Code |
| V11 | Low | The grid covers the whole screen, including under the controls, not the picture area. | Code |
| V12 | Low | The viewfinder redraws 30 times a second even when no new frame has arrived, which wastes battery. | Code |
| V13 | Low | The preview is drawn in the device color space while photos are saved in sRGB, so colors can differ slightly between preview and photo. | Code |

## 3. Focus and zoom

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| F1 | High | Tap-to-focus converts the tap position without accounting for the cropped preview (V1). Tapping a subject near the side focuses on a different spot. | Code |
| F2 | Low | When you tap twice quickly, the first tap's timer hides the second tap's focus square early. | Code |
| F3 | Medium | Pinch-to-zoom has no zoom readout and no way back to 1×. | Code |
| F4 | Medium | After flipping cameras the zoom resets to 1×, but the next pinch jumps back to the old zoom level. | Code |

## 4. Photo capture

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| C1 | High | There is no "saved" confirmation. The thumbnail only updates after the full 12-megapixel render finishes, about 1.2 s on the XR. Meanwhile the shutter silently ignores presses. | Device |
| C2 | Medium | The look, intensity and date stamp are read when processing finishes, not when the shutter is pressed. Changing the look right after shooting changes the photo you just took. | Code |
| C3 | High | Saved photos have no camera metadata: no date taken, ISO, shutter speed, lens, or location. | Code |
| C4 | Medium | If the shutter is pressed when no camera is connected (for example, the front camera failed to start), AVFoundation throws an exception and the app crashes. | Code |
| C5 | Medium | If capture fails before the photo is delivered, the shutter stays amber ("busy") forever. | Code |
| C6 | High | Tapping the thumbnail opens the editor with CCD03 at 100% applied on top of a photo that already has its look baked in, so the user sees a double-filtered image. | Code (confirm on device) |
| C7 | Medium | There is no way to just view the last photo. The thumbnail always opens the editor. | Code |
| C8 | Medium | No flash or torch, even though there is a whole low-light category. A flash is central to the point-and-shoot look. | Code |
| C9 | Low | No self-timer. | Code |
| C10 | Medium | The volume buttons do not take a photo, unlike the system camera. | Code |
| C11 | Low | The date stamp claims a 7-segment style but uses the Menlo font. | Code |

## 5. Video recording

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| R1 | Critical | Saving a video never reports success or failure. If Photos access is off, the clip is deleted and the user is never told. | Code |
| R2 | High | Recording keeps going when the app goes to the background or a call comes in. The file gets a gap or freezes, and the on-screen timer keeps counting. | Code |
| R3 | High | The frame rate is never set. The FPS chip always says 30 and shutter angles are calculated from 30, even when the camera drops frames in low light. A manual shutter slower than 1/30 silently drops the frame rate. | Code |
| R4 | Medium | In video mode the SHTR chip shows an angle (180°), but its dial shows fractions (1/60). | Code |
| R5 | Medium | Rotating the phone while recording switches the controls to the landscape layout, but the picture stays locked in the old orientation, so the preview looks sideways. | Code |
| R6 | Medium | The recording timer is a separate one-second clock, not the clip's real length. | Code |
| R7 | Medium | Video and preview share a small pool of four frame buffers. While the encoder holds frames, new frames can fail to allocate, and both preview and recording stutter. | Code (confirm on device) |
| R8 | Low | Free storage is read once at launch and never refreshed, and nothing checks for space before recording. | Code |
| R9 | Low | The FPS chip looks tappable but does nothing. | Code |

## 6. Manual controls

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| M1 | High | Opening a dial shows the last manual value (ISO 100, 1/60, 5600K, focus 0.50), not the live value on the chip. On the phone the camera was at ISO 2304 while the dial opened at ISO 100, a 4.5-stop jump. | Device |
| M2 | Medium | The EV dial does nothing while ISO or shutter is manual, but it still looks active. | Code |
| M3 | Low | EV has no reset button. You have to drag back to exactly 0. | Code |
| M4 | Low | In auto white balance the chip says AUTO instead of showing the current Kelvin value. | Code |
| M5 | Low | Manual focus shows a raw 0.00–1.00 lens number, which means nothing to users. | Code |
| M6 | Medium | Flipping cameras keeps the EV chip value (for example +1.0) but the new camera runs at 0. | Code |
| M7 | Medium | No setting is remembered between launches: look, intensity, monitoring tools, date stamp, and photo or video mode all reset every time. | Code |
| M8 | Low | In landscape, six chips share 62% of the width and the values shrink to small text. | Code (confirm on device) |

## 7. Looks

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| L1 | High | The "low light" looks do not help in low light. They only add grain and glow. Nothing brightens the picture or removes noise, which is what the low-light category promised. | Code |
| L2 | High | Low-light looks add heavy grain on top of already noisy high-ISO frames, which makes night shots muddier. | Code |
| L3 | Medium | The looks drawer shows text chips only, with no sample thumbnails, unlike Dazz Cam and Chromagraph. | Code |
| L4 | Medium | In landscape the drawer covers about three quarters of the viewfinder, so you can barely see the look you are choosing. | Code (confirm on device) |
| L5 | Low | The drawer has a grab handle but cannot be swiped down. | Code |

## 8. Tool rail and accessibility

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| A1 | Medium | The shutter, flip, and rail buttons have no VoiceOver labels. VoiceOver reads "Button" or abbreviations such as "ZBRA". | Code |
| A2 | Medium | Many labels are 7–9 points, too small to read, and text does not scale with the system text size. | Code |
| A3 | Low | Rail buttons are 38 points, smaller than Apple's 44-point minimum touch target. | Code |

## 9. Edit mode

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| E1 | High | Export renders the full-size photo on the main thread, so the screen freezes for several seconds. | Code (confirm on device) |
| E2 | High | Exported photos lose the original's date taken, location and camera data. The copy is dated "now" and lands at the end of the camera roll. | Code |
| E3 | Medium | The edit date stamp uses today's date, not the date the photo was taken. Dazz Cam uses the photo's date. | Code |
| E4 | Medium | If an import fails (iCloud photo not downloaded, unsupported file), nothing happens and no message explains why. | Code |
| E5 | Medium | Imported videos show only a still first frame. You cannot play the clip to preview the look. | Code |
| E6 | Medium | Video export shows a spinner with no progress and no cancel. | Code |
| E7 | Medium | Imported videos are copied to temporary storage and never deleted. | Code |
| E8 | Medium | The before/after compare (press and hold the picture) has no hint, so users will not find it. The design had a split divider. | Code |
| E9 | Medium | The library grid from the design is not built. Edit opens straight to a single "IMPORT" button. | Code |
| E10 | Medium | There are no basic adjustments (exposure, contrast, saturation, grain, crop), which Dazz Cam and Chromagraph both offer. | Code |
| E11 | Medium | Edit mode does not adapt to landscape. The controls take most of the height and the picture becomes tiny. | Code (confirm on device) |
| E12 | Low | Picking a second photo while the first is still loading can show the wrong one. | Code |
| E13 | Low | The "Saved" message never goes away. | Code |
| E14 | Low | Export only saves to Photos. There is no share option. | Code |

## 10. Reliability and project setup

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| S1 | High | Camera interruptions are not handled: a phone call, Siri, another app taking the camera, or a media-services reset. The preview freezes with no message and does not recover. | Code |
| S2 | Critical | Background queues wait synchronously on the main thread. AVFoundation delivered the photo on the main thread, so the photo handler waited on itself: the build before this audit crashed on every shutter press. | Device (crash report) |
| S3 | Medium | Device heat is never checked. Long sessions with heavy looks can overheat the phone, and the app never lowers its workload. | Code |
| S4 | Medium | The signing team is not saved in the project file. Every regeneration of the Xcode project drops it, and you have to set it again by hand before running on your phone. | Code |
| S5 | Low | The battery percentage is read once and does not update. | Code |
| S6 | Low | Only screen-level smoke tests exist. There are no unit tests for the look math or the formatting. | Code |

## 11. Found on the device

These came from running the app on the iPhone, not from reading the code.

| ID | Sev | Finding | Evidence | Status |
|---|---|---|---|---|
| D1 | High | The full-resolution photo render ran on the main thread (AVFoundation delivers the photo there), freezing the screen for about a second after every shot. | Crash report stack | Fixed: own processing queue |
| D2 | High | The preview rotated one turn late: landscape showed portrait frames, and portrait then showed landscape frames. | Frame sizes logged after each rotation | Fixed: waits for the scene orientation to match the layout |
| D3 | High | Heavy looks dropped 1080p video to 26 fps (VHS) and 27–29 fps (N400, NITE, CCD03). Each frame waited for setup plus GPU time, one after the other. | Frame rate and GPU time per look | Fixed: half-resolution glow and pipelined rendering; every look holds 30 fps |
| D4 | High | Auto-Lock ends the session after a minute without touches, which stops a tripod shot, a long recording or a video export. | Runs stopped about 60 s in | Fixed: screen stays awake while the camera runs and during export |
| D5 | Medium | The status bar wrapped onto two lines while recording ("DIGIC / AM", "00:00 / :04"). | Screenshot | Fixed |
| D6 | Medium | In landscape the parameter chips covered the date stamp and histogram, and the status bar covered the top of the picture. | Screenshot | Fixed: controls in side bars, picture fully visible |
| D7 | Low | The histogram sat half outside the picture. | Screenshot | Fixed |
| D8 | Info | In very dark scenes iOS chooses a 1/4 s exposure for the still and processes it, as the system Camera does. The preview's exposure limits don't apply to it. | Photo EXIF | Not a Digicam bug; left to iOS |

### Found by the Simulator test runs

| ID | Sev | Finding | Status |
|---|---|---|---|
| T1 | High | Text buttons were tappable only on their 12 pt text: the padding and background were outside the button. Affected PHOTO/VIDEO, the editor's tabs and categories, adjustment and crop chips, EXPORT, RESET, AUTO, COMPARE. | Fixed: one button style puts the padding inside and guarantees 44 pt targets |
| T2 | High | Film grain showed faint straight lines across pictures: the grain texture was a repeated tile and its edges were visible. | Fixed: grain comes from endless noise, never tiled |
| T3 | Low | In the editor's compare view, BEFORE printed on top of the look name. | Fixed: BEFORE moved to the bottom corner |
| T4 | Low | The look name over the editor picture was hard to read on bright photos. | Fixed: dark backing |
| T5 | Critical | Regression from the speed fix for D3: CCD03, INSTNT, NITE and VHS rendered dark scenes pure black. The half-resolution bloom was composited with a filter that also summed opacity (alpha 2), and the grain blend after it went negative. Speed checks and bright test photos didn't show it; a fixed dark-gradient check on the iPhone did. | Fixed: opacity-preserving blend; a unit test now renders every look on dark and bright gradients, and the device walk-through logs the same check |

Simulator results: 29 unit tests and 6 UI smoke tests pass (the device
walk-through test skips itself there).

### Measurements after the fixes (iPhone XR)

| What | Result |
|---|---|
| 1080p video, every look | 29.6–30.2 fps; the camera queue is blocked 9–10 ms per frame (was 26–36 ms) |
| Photo thumbnail after the shutter | 0.21 s; full render about 1.0 s, off the main thread |
| Dial start values | Equal to the live values (ISO, shutter, white balance, focus) |
| Rotation | Frames match the screen in both directions |
| Captured photo | 3024×4032 with date taken, ISO and exposure |
| Editor export | 0.4 s, longest main-thread stall 23 ms, metadata and crop kept |
| Look thumbnails | 8 of 8 in 0.46 s |

## Implementation plan

The fixes are grouped into five phases. Each phase ends with a type-check, the
Simulator smoke tests, and the device walk-through, then a commit. Order is
by user impact: first stop losing photos and showing a false preview, then
make the core camera behave, then fill the feature gaps.

### Phase 1: Trust (nothing lost, preview tells the truth)

Fixes P2, R1, V1, F1, C6, P5, P7, P1, P4, C4, C5, S2.

1. Add a `PhotoSaver` service. It checks add-only Photos access before the
   first capture, saves photos and videos, and reports the result. A small
   toast says "Saved" or "Not saved: Photos access is off" with an Open
   Settings button.
2. Show the true frame. The viewfinder fits the 4:3 (photo) or 16:9 (video)
   frame between the status bar and the controls, with black bars, instead of
   cropping it. The grid, date stamp and focus mapping use the same frame
   rectangle.
3. Fix tap-to-focus mapping with the real frame rectangle and the current
   rotation.
4. Opening the last shot in the editor starts on CLEAN, so the baked look is
   not applied twice.
5. Attach the microphone only in video mode. Set the audio session to mix with
   other audio, so music keeps playing. Ask for microphone access when the user
   first switches to video, without holding up the camera (P7), and say so
   when recording without sound.
6. Guard the shutter: no capture without an active connection, and reset the
   busy state if capture fails.
7. Remove the synchronous main-thread waits: snapshot the capture settings when
   the shutter is pressed and pass them along.

### Phase 2: Camera engine (smooth, correct video)

Fixes V2, V3, R3, R4, R5, R6, R7, R2, S1, S3, V4, C1, C2, C3.

1. Use two camera setups: photo (full sensor, 4:3) and video (1080p, 16:9,
   locked to 30 fps). Switching modes reconfigures the session.
2. Render the live look at preview size (about 1280 px on the long side),
   not full sensor size. Photos still render at full resolution.
3. Clamp the manual shutter to 1/fps in video mode. Show shutter angle in both
   the chip and the dial.
4. Lock the screen orientation while recording. Derive the timecode from the
   recorded frame times.
5. Grow the frame pool and stop dropping preview frames while recording.
6. Handle interruptions, runtime errors, and backgrounding: stop and save a
   recording cleanly, show "Camera paused", and recover.
7. Watch device heat: under serious heat, turn off peaking and zebra and
   lower the preview size.
8. Animate grain per frame in preview and video.
9. Show the photo thumbnail immediately from the preview frame, then replace it
   with the final render.
10. Write metadata into saved photos: date taken, ISO, shutter, lens,
    orientation.

### Phase 3: Controls and looks (behave like Blackmagic, deliver low light)

Fixes M1–M8, F2–F4, V7–V11, L1, L2, L4, L5, R9.

1. Dials open on the live value; going manual starts from what the camera is
   doing now.
2. Disable EV while exposure is manual, with a short hint. Add EV reset.
   Show the live Kelvin value in auto white balance. Show focus as a percentage.
3. Zoom readout with tap-to-reset to 1×. Keep pinch zoom in sync after
   flipping cameras.
4. Zebra and peaking measure the camera image before the look.
5. Low-light looks get real help: noise reduction before grain, shadow lift,
   and an exposure boost while selected.
6. Landscape drawer becomes a side panel. Add swipe-down to close.
7. Remember settings between launches (look, intensity, tools, stamp, mode).
8. Make the FPS chip read-only in appearance. Fix histogram scaling and the
   flat-phone level.

### Phase 4: Edit mode (match the design, no freezes)

Fixes E1–E14.

1. Render exports off the main thread with a progress indicator.
2. Keep the original metadata on export, and use the photo's own date for the
   date stamp.
3. Show a library grid of recent photos and videos (the Figma "Edit — Library"
   screen), with IMPORT for the full picker.
4. Before/after split divider with a hint. Play imported videos with the look
   applied live. Export progress with cancel.
5. Add adjustments: exposure, contrast, saturation, warmth, grain, crop.
6. Landscape layout for the editor. Show load errors. Clean up temp files.
   Add Share next to Export.

### Phase 5: Polish and safety net

Fixes C7–C11, A1–A3, L3, S4–S6, V12, V13, R8, P3, P6.

1. Last-shot viewer, flash/torch, self-timer, volume-button shutter.
2. VoiceOver labels, 44-point targets, larger minimum text.
3. Look thumbnails in the drawer.
4. Save the signing team in `project.yml`. Unit tests for the look math and
   formatting. Keep the device walk-through as the release check.

## Progress

| Phase | Status | Findings fixed |
|---|---|---|
| 1. Trust | Done; full Debug and Release device builds pass | P1–P7, V1, V5, V6, V11, F1, F2, F4, C2, C4, C5, C6, R1, S2 |
| 2. Camera engine | Done; full Debug and Release device builds pass | V2, V3, V4, R2, R3, R4, R5, R6, R7, S1, S3, C1, C3 |
| 3. Controls and looks | Done; full Debug and Release device builds pass | M1–M7, F3, V7–V10, L1, L2, L4, L5, R9 (M8 needs a device check) |
| 4. Edit mode | Done; full Debug and Release device builds pass | E1–E14 |
| 5. Polish and safety net | Done; app and unit-test bundle build for the device | C7–C11, A1–A3, L3, S4–S6, V12, V13, R8, P3, P6 |
| Device fixes | Done; verified on the iPhone XR with `scripts/device-qa.sh` | D1–D7 (D8 is iOS behavior) |
| Simulator test fixes | Done; all unit and UI tests pass | T1–T4 |
| Bloom regression | Fixed and verified on the iPhone | T5 |
