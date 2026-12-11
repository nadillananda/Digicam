# Chromagraph research: what people engage with, and what the look is

Date: 2026-12-11. Purpose: find which Chromagraph "filters" get the most
engagement on social media, as the reference for rebuilding Digicam's looks.

## 1. The headline finding: Chromagraph has no filter list

Chromagraph Camera (Chromatic Applications LLC, by cinematographer Steve
Yedlin ASC, director Rian Johnson and color scientist Eric Cameron, released
October 2026) has **one look**. It does not offer film stocks or presets.
CineD: "The app does not offer a choice of film stock emulations or a library
of presets. There is one core look, and the user adjusts it." Yedlin calls it
"opinionated: the nuanced and idiosyncratic rendering of tonality and
chromaticity (as well as grain and halation) that Rian, Eric, and I
personally like."

So there is no ranking of Chromagraph filters to find. **The thing with the
engagement is the single default look**, plus the users' own adjustments to
it (Tone, Color, Texture: grain amplitude and size, halation; Crop).

## 2. Engagement

| Signal | Number | Source |
|---|---|---|
| Rian Johnson's launch post on X (Oct 28) | 56.8K likes, 813 replies; about 6 million views in a day | GSMArena, Yahoo Tech |
| App Store ranking | No. 1 paid in Photo & Video (US) within days | 9to5Mac, MacRumors, CineD |
| Year-end ranking | Among the most downloaded iPhone apps of 2026 (US) | MacRumors |
| Ratings | 4.3 / 5 (UK, 48 ratings) | App Store |
| Content people share | "Shot on Chromagraph" samples: city streets in low sun, bars and wood interiors, signage, harbors and water, skies | Reviews, Yedlin's own samples, social posts quoted by press |

What is shared is overwhelmingly **daylight and golden-hour scenes with warm
materials (wood, brick, skin) and deep blues (sky, water)**. That is where
reviewers say the look shines.

## 3. What the look actually is (from reviews and sample photos)

Studied from Yedlin's published samples (Newsshooter) and PopSci, GSMArena
and Wired hands-on photos:

| Attribute | What the samples show | Reviewer wording |
|---|---|---|
| Overall exposure | Darker than an iPhone photo; midtones sit low | "typically darker and warmer overall" (PopSci) |
| Shadows | Deep and dense, close to black but not clipped flat | "shadows get deeper" (PopSci); "very dark" (App Store review) |
| Highlights | Bright but soft, rolled off, skies keep detail | "better highlights", "bright areas get brighter" |
| Color temperature | Warm golden cast in midtones and highlights | "lush, warm hue", "lovely golden undertone" |
| Warm colors | Reds, browns, oranges rich and dense (wood, brick, rust) | "Reds, browns, and oranges work really well" |
| Blues | Deep, saturated, leaning teal/cyan, never purple | Visible in sky, harbor and sea samples |
| Greens | Muted, toward olive | Visible in foliage samples |
| Saturation | Rich but controlled; bright colors get *denser* (darker), not neon | "better saturation balance", "rich colors" |
| Sharpness | Soft, natural edges; no iPhone over-sharpening | "softer edges", "more natural looking details" |
| Halation | Soft warm glow around bright areas | "soft halation across the highlights", "slight glow around brighter areas" |
| Grain | Fine and subtle | "Grain is also an important part of the style" |
| Noise | Low | "Low Noise, Better Highlights" (App Store screenshot) |

This matches Yedlin's long-standing approach (his *Display Prep Demo* and
*On Color Science* essay): the film look comes from how the image is
prepared for display, meaning a film-print-like tone curve and per-hue color
rendering, not from overlays.

## 4. What users complain about (the gaps Digicam can fill)

From App Store reviews:
- "Indoors or when it's overcast it's overly warm, turning any cool tones in
  an image a muddy grey-brown."
- "Looks pretty ugly in dim artificial lighting and makes human subjects ...
  look quite ghoulish."
- Bright misty landscapes come out "very dark ... no information in either
  the shadows or highlights."
- Repeated requests: "save a couple different grading presets", "options to
  toggle between settings for different lighting situations", "reduce the
  colour-shift effects."

So the most-requested missing feature is **the same look, tuned for
different light**, plus a strength control. Digicam already has the
intensity control and a daylight/low-light split.

## 5. Why Digicam's current looks don't read as Chromagraph

- They are Instagram-style stacks (grain, bloom, vignette, sharpening) applied
  to the whole image, not a film-print rendering of tone and color.
- Tone curves are applied in linear light, so the curve points don't land
  where they look like they should; contrast and darkness come out wrong.
- No per-hue color rendering: blues don't go teal, greens don't go olive,
  saturated colors don't get denser.
- CCD03, NITE and VHS add oversharpening and heavy grain, the opposite of
  Chromagraph's soft, low-noise rendering.

## 6. Direction for the rebuild

1. A **film-print pipeline** as Digicam's signature: per-channel filmic tone
   curve in display space (deep toe, soft shoulder, lower midtones), golden
   warmth in highlights, teal-leaning deep blues, olive greens, density on
   saturated colors, soft halation, fine grain, no sharpening. Built as a 3D
   color table (one GPU pass, faster than today's stack).
2. **Variants of that one look for different light**, which is exactly what
   Chromagraph users ask for: golden hour, overcast (less warm, keeps
   blues), indoor/tungsten (cooler, protects skin), night, and black-and-white
   print.
3. Check each variant side by side with Chromagraph's published samples.

## Sources

- [App Store: Chromagraph Camera](https://apps.apple.com/gb/app/chromagraph-camera/id6803329435) (description, ratings, reviews)
- [CineD: Steve Yedlin and Rian Johnson release Chromagraph Camera](https://www.cined.com/steve-yedlin-and-rian-johnson-release-chromagraph-camera-film-color-pipeline-for-iphone-stills-grain-halation-and-a-raw-gallery/)
- [GSMArena: We checked out Chromagraph](https://www.gsmarena.com/we_check_out_chromagraph_rian_johnsons_viral_iphone_camera_app-news-75357.php)
- [Newsshooter: Chromagraph Camera iOS app by Steve Yedlin ASC](https://www.newsshooter.com/2026/10/28/chromagraph-camera-ios-app-by-steve-yedlin-asc/) (Yedlin's sample photos and quotes)
- [Popular Science: How to make your photos look like high-contrast cinema](https://www.popsci.com/diy/rian-johnson-chromagraph-camera-ios-27-photo-apps-tech-tips/)
- [Wired via DNYUZ: The Hollywood color nerd who shot Knives Out explains his viral iPhone camera app](https://dnyuz.com/2026/11/01/the-hollywood-color-nerd-who-shot-knives-out-explains-his-viral-iphone-camera-app/)
- [9to5Mac: launch coverage](https://9to5mac.com/2026/10/30/knives-out-director-launches-iphone-camera-app-that-shoots-like-his-movies/) and [hands-on](https://9to5mac.com/2026/11/07/chromagraph-camera-is-exactly-the-camera-app-ive-been-looking-for-on-iphone/)
- [PetaPixel: The director of Knives Out has just released a $13 camera app](https://petapixel.com/2026/11/12/the-director-of-knives-out-has-just-released-a-13-camera-app/)
- [MacRumors: Rian Johnson's iPhone camera app goes viral](https://www.macrumors.com/2026/10/30/rian-johnson-iphone-camera-app/) and [most downloaded apps of 2026](https://www.macrumors.com/2026/12/09/most-downloaded-iphone-apps-2026/)
- [Steve Yedlin: On Color Science](http://www.yedlin.net/NerdyFilmTechStuff/OnColorScience/index.html)
