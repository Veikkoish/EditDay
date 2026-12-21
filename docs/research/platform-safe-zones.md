# Platform UI and safe zones (checked 2026-12-16)

Data: `Sources/EditDayCore/Resources/platforms/*.json`. Check: `SafeZoneCheck`, printed by `eday eval`.

No platform publishes a safe zone for **organic** posts that we could find. The official or official-derived numbers are for ads, which reserve extra room for CTAs. We check against organic working zones.

## Zones used (margins in px on 1080x1920) — all estimated

| Platform | Top | Bottom | Left | Right | Basis |
|---|---:|---:|---:|---:|---|
| TikTok | 220 | 400 | 60 | 120 | sides from third-party guides; top/bottom widened to clear tabs and post text in a TikTok UI mockup |
| Reels | 240 | 420 | 65 | 120 | bottom from third-party guides; left = 6% from reported Meta ad guidance; top clears the camera button in an Instagram Reels UI mockup |
| Shorts | 240 | 480 | 60 | 144 | estimated; bottom = low end of reap.video's 25–35% |

## Published comparison values (not used for the check)

| Guide | Top | Bottom | Left | Right | Kind |
|---|---:|---:|---:|---:|---|
| Google universal vertical safe zone | 288 | 672 | 48 | 192 | official, ads |
| Meta Reels (14% / 35% / 6%) | ~270 | ~672 | ~65 | ~65 | ads, as reported by third parties; not verified on a Meta page |
| TikTok, common guide figure | 108 | 320 | 60 | 120 | organic, third party |
| reap.video, all three | ~288 | 480–672 | 108–162 | 108–162 | third party, "not official" |

## Sources
- https://services.google.com/fh/files/misc/universalsafezones-youtube.pdf (Google, read 2026-12-16)
- https://support.google.com/google-ads/answer/9128498 (Google)
- https://reap.video/blog/short-form-video-safe-zones (dated 2026-09-07)
- https://adaptlypost.com/blog/social-media-safe-zones-2026-complete-guide
- https://www.manypixels.co/blog/social-media-design/tiktok-ad-specs
- https://www.socialync.io/tools/safe-zones/instagram-reels
- https://www.ignitesocialmedia.com/content-creation/what-are-the-safe-zones-for-tiktoks-and-instagram-reels/

## Notes
- Overlay rects (screen space) are measured by eye from two platform UI mockups (not included in this repo); Shorts has no mockup and is fully estimated. Treat them as ±2%.
- TikTok/Reels/Shorts aspect-fill the video into the screen above the nav bar, which trims about 5% (~53 px) off each side of the canvas.
- The right action column in the mockups reaches further in (to about x = 0.79 of the canvas) than the 120 px guide margin, in the lower half only. A single safe rect cannot express that; a caption can pass the check and still sit close to the icons.
- Real post text grows with caption length and can rise above the measured `bottomText` rect.
