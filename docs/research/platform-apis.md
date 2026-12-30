# Platform and API facts (checked 2026-12-16)

These were checked by web search during planning. Re-verify anything marked *unconfirmed* before building on it.

## Transcription
- OpenAI word timestamps: `response_format=verbose_json` + `timestamp_granularities[]=word` (array form). **Only `whisper-1`**, which is deprecated and usable until **26 Feb 2027**. `gpt-4o-transcribe` has no word timestamps. ~$0.006/min. [docs](https://developers.openai.com/docs/guides/speech-to-text)
- Apple SpeechAnalyzer / SpeechTranscriber (macOS 26): on-device, per-run audio time ranges, contextual strings. Verify the word-level granularity in the Phase 2 spike.

## Publishing
- **YouTube** Data API `videos.insert`: default 10,000 units/day; the upload bucket allows 100 calls/day. Older docs said uploads from unverified projects were private-locked; current docs say not. **Do one test upload to confirm.** [ref](https://developers.google.com/youtube/v3/docs/videos/insert) · [audits](https://developers.google.com/youtube/data/guides/quota_and_compliance_audits)
- **Instagram**: Reels via the Content Publishing API (`media_type=REELS`, container → publish; resumable upload supported). Needs a professional (creator/business) account. Only Standard Access is needed for accounts you own, with no App Review. [docs](https://developers.facebook.com/docs/instagram-platform/content-publishing/)
- **Instagram Audio API** (since 2026-06-01): `GET /ig_audio` (trending by default, `audio_type=music|original_sound`), then attach `audio_id` via `audio_configuration` at publish. **Only with Facebook Login** (IG account linked to a FB Page). No start-point control, no preview. [docs](https://developers.facebook.com/docs/instagram-platform/content-publishing/audio-api/)
- **TikTok** Content Posting API: unaudited clients' **direct posts are private-only**, max 5 users/24 h, and the account itself must be private at posting time (error `unaudited_client_can_only_post_to_private_accounts`). So direct posting is unusable for a public creator account without an audit. [docs](https://developers.tiktok.com/doc/content-posting-api-reference-direct-post)
- **TikTok draft/inbox upload** (`video.upload` scope): the creator finishes in TikTok (add sound, set visibility, post). Whether unaudited apps can use this for public posts is **unconfirmed**; test first. [docs](https://developers.tiktok.com/docs/en/content-posting-api-get-started-upload-content)
- **Upload-Post**: real API, `POST /api/upload` with platforms incl. `tiktok`, `instagram`, `youtube`; Python/JS SDKs; free tier 10 uploads/mo, paid ~$16–24/mo (vendor-stated). [docs](https://docs.upload-post.com/api/upload-video)
- Other aggregators (vendor-stated pricing): Blotato $29/mo, Ayrshare $149/mo. Zernio and bundle.social document IG audio and TikTok music support.

## Media sources
- **Openverse** API: free, no key at low rate limits (OAuth for more). `/audio` and `/images` take `license=cc0` / `license_type=commercial`, `category=music`. Aggregates Jamendo, Freesound, Wikimedia. *Parameter names are from third-party docs; check the official OpenAPI spec.*
- **Pixabay** official API documents images and videos only, no music endpoint. Key application pending.
- **YouTube Audio Library**: no public API.
- **Sound effects** (checked 2026-12-30, ADR 0065):
  - **Lots of Sounds**: CC0, mostly taken from Freesound. The [sample endpoint](https://github.com/lotsofsounds/free-sound-effects-api) needs no key, at most 12 results per search; the full catalog API is in the [$15/mo plan](https://www.lotsofsounds.com/pricing). Used first.
  - **Openverse** `/audio`: 10 anonymous audio searches a day (response headers). With `category`/`length` it returned nothing for effects, without them 240 for "whoosh". Used when the first has nothing.
  - **Freesound**: API free for [non-commercial use only](https://freesound.org/docs/api/terms_of_use.html).
  - **ElevenLabs** sound effects: [$0.12/min](https://elevenlabs.io/pricing/api), no commercial use on the free plan. **Higgsfield** `/sfx` (Epidemic Sound): through its MCP; price and export licence unclear.
- **Pexels**: not issuing API keys currently (user report, 2026-12).
- **Brave Search API**: key present. Image search for product photos.
- **GIPHY**: key present.
