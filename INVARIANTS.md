# PolaClip Architecture & Hub Invariants (`INVARIANTS.md`)

> **Purpose**: Single source of truth for all hard invariants, latency budgets, formal proofs/counterexamples, and historical bug regressions across PolaClip (macOS / Windows / Android / LAN Hub / Relay).
>
> **For Future Agents**: Before refactoring or adding features to the Hub, Drawer, Clipboard, Cache, or Sync layers, read this ledger and run `swift test --filter HubInvariantsPropertyTests` + full `swift test`. Every optimization MUST preserve these invariants; every newly fixed bug MUST add a new `INV-*` entry and property test.

---

## 1. Performance & Latency Budgets (Hot Paths)

| Hot Path | Budget | Enforcement Mechanism | Primary Files |
|---|---|---|---|
| **Shutter / Screenshot Ingest** | ≤ 110ms close window; **0ms** gray box on card appear; **< 2ms** MainActor work | Background `720px` thumbnail pre-decode (`Thumbnails.decodeThumbnail` + `storeCached`) before `addImage`; header-only `imageDimensions(data:)` (`CGImageSourceCopyPropertiesAtIndex`); off-thread `syncScreenshots` PNG encode (`Task.detached`) | `TopTray.swift`, `ClipStore.swift`, `AppDelegate.swift`, `ClipboardWatcher.swift` |
| **Drawer Scroll (120fps)** | **0** `TopTrayView` body re-renders per scroll frame; **0** offscreen `.shadow(...)` raster passes | Isolated `StripEdgeButtonsState` + `StripEdgeArrowsOverlay`; hardware vector path shadow (`shadowPath`); `NSCache` thumbnails (`countLimit=180`, keyed `path|maxPixel`) + async decode | `TopTray.swift`, `CardViews.swift`, `DrawerView.swift`, `Thumbnails.swift` |
| **Hover Preview** | 140ms initial reveal, 20ms inter-card glide, 220ms exit grace; 0ms progressive `720px → 1400px` | Instant `Thumbnails.prewarm(..., maxPixel: 1400)` on hover enter; non-`@Published` `DrawerModel.hoveredID` | `EdgeDrawer.swift`, `CardViews.swift` |
| **Card Drag & Sticky Drop Dock** | **0** `NSWindow.setFrame(..., display: true)` animations during `NSDraggingSession`; **0** main-thread disk I/O | GPU-composited `StickyDropDockController` (`CAShapeLayer`/`CATextLayer` + `shadowPath`), prewarmed on drawer open; flat `DragCardThumbnailPreview`; `poll()` early return during active drag; `StickyNotePanel` `hasShadow=false` + `display:false` drag | `FloatingStickyNotes.swift`, `CardViews.swift`, `EdgeDrawer.swift` |
| **Device Port Send / Drop** | **< 1ms** MainActor work | `Data(contentsOf:)` + `ClipboardWatcher.pngData` executed on `Task.detached(priority: .userInitiated)` | `EdgeDrawer.swift` |
| **Settings Mutation** | **0** unnecessary `EdgeHandlePanel` / `TopHandlePanel` rebuilds | `EdgeRebuildSignature` diffs only the 9 edge-geometry fields before calling `edge.rebuild()` | `AppDelegate.swift`, `EdgeHandlePanel.swift` |
| **Idle Edge Poll** | **0** `NSPasteboard(name: .drag)` XPC calls & **0** zone loops when idle & pointer stationary | `dragPasteboard` skipped when `!pressed && !buttonsWereDown`; idle pointer deduplicated via `lastIdlePollPoint` | `EdgeHandlePanel.swift` |
| **LAN Sync Hub (`LocalSyncHub`)** | **O(N)** chunk accumulation; **0** per-request `DateFormatter`/`ISO8601DateFormatter` allocations | `BodyBuffer` in-place accumulation with `reserveCapacity`; queue-confined `isoFormatter` & lock-guarded `sharedHTTPDateFormatter`; single `nowDate` per auth check | `LocalSyncHub.swift` |

---

## 2. Formal Invariant Ledger & Proven Counterexamples

| ID | Invariant Statement | Proof / Counterexamples Found & Fixed | Executable Property Test | Owner Symbols |
|---|---|---|---|---|
| **INV-01** | **Silent Remote Sync & Echo Immunity**: Remote arrivals (PolaClip E2EE, Apple Universal Clipboard/Handoff, iCloud Desktop sync) NEVER play local capture/shutter feedback, NEVER re-upload outbound, and OTP/ephemeral clips NEVER enter `ClipStore`. | **Fixed (Build 38)**: 4-layer defense — Universal Clipboard UTI markers + `com.polaclip.RemoteSyncWrite`, 30s `RemoteArrivalSuppression` hash TTL, `isCloudSyncedFromAnotherDevice`, `EdgeDrawer.screenshotEnteredStore` `!item.isRemote` guard. | `HubInvariantsPropertyTests.testProperty_RemoteSilentSyncAndEchoSuppression` + `RemoteSilentSyncTests` | `ClipboardWatcher`, `ScreenshotWatcher`, `IncomingRouter`, `EdgeDrawer`, `AppDelegate` |
| **INV-02** | **Universal Image Capture (Feishu/WeChat/Web)**: Any valid copied image (`≥8×8`) via PNG/TIFF/JPEG/WebP/GIF/HEIC/BMP, extension-less file URL, HTML `data:image/...;base64,...` / `file://`, or `NSImage` is captured into the darkroom; `<8×8` tracking pixels are rejected; copying text resets `lastImageHash`. | **Fixed (Build 39)**: Added missing UTIs, `CGImageSource` header sniffing for extension-less files, HTML `<img>` base64/`file://` extraction, and `lastImageHash = nil` on text capture. | `HubInvariantsPropertyTests.testProperty_ClipboardImageSniffAndHTMLParsing` + `FeishuClipboardImageTests` | `ClipboardWatcher` |
| **INV-03** | **`ClipStore` Capacity, Dedup & Pin Preservation**: `items.count <= limit` always holds; `contentHash` is strictly unique across `items`; pinned items (`isPinned == true`) are NEVER evicted by unpinned copy bursts or `pruneExpired`; secrets are always masked in `displayText` while `isEffectiveSecret`. | **Counterexample Found & Fixed (Build 41)**: `ClipStore.insert(_:)` previously called `items.removeLast()` blindly, which evicted pinned cards at the tail and deleted their owned image files. Fixed to evict `items.lastIndex(where: { !$0.isPinned })` first. | `HubInvariantsPropertyTests.testProperty_ClipStorePinPreservationAndDedup` | `ClipStore`, `ClipItem` |
| **INV-04** | **Cache Health Strict Whitelist & Hard Ceiling**: Automatic cleanup & one-click clear ONLY touch ephemeral cache/updater directories (`Caches` + `polaclip-updates`), enforce desktop hard cap (`≤ 80 MB`) & retention (`1/3/7/14/30d`, invalid normalizes to `7d`), and NEVER touch Pinboard vaults, E2EE keys, settings, or Android `ocr_models/`. | **Verified**: Proven across 25 randomized file trees with mixed fresh/active/orphan/expired files and sibling vault files. | `HubInvariantsPropertyTests.testProperty_CacheHealthWhitelistAndByteCeiling` | `CacheHealthManager`, `CacheRetentionOption` |
| **INV-05** | **LAN Sync Hub (`LocalSyncHub`) Protocol, Security & Presence**: Host header rejects DNS-rebinding domains; `Content-Length` rejects smuggling/overflow; every `V3.Envelope.marshal()` ends in `}` and round-trips through `parseEnvelopeStrict`; dropping unauthorized peers in `update(context:)` ALWAYS broadcasts updated device roster and prunes revoked `nonces`. | **Counterexample Found & Fixed (Build 41)**: `LocalSyncHub.update(context:)` removed unauthorized `subs` before `s.conn.cancel()`, causing `.cancelled` handler to skip `broadcastDevices` (ghost online device bug) and leaked `nonces` map entries for departed devices. Also fixed O(N²) CoW copy in `receiveMore` and per-request formatter churn. | `HubInvariantsPropertyTests.testProperty_LocalSyncHubSecurityAndEnvelopeFormat` + `V3HubTests` | `LocalSyncHub`, `V3.Envelope` |
| **INV-06** | **E2EE Confidentiality & Authenticity (`V3Crypto`)**: AES-GCM `seal`/`open` round-trips identically for all plaintexts; any wrong key, 1-bit ciphertext flip, or 1-bit AAD flip (room/epoch/sender splicing) MUST fail decryption. | **Verified**: Randomized 80-trial bit-flip fuzzing over keys, plaintexts, and AADs. | `HubInvariantsPropertyTests.testProperty_V3CryptoRoundTripAndTamperRejection` + `V3VectorsTests` | `V3Crypto` |
| **INV-07** | **Drawer Stability & Minimal Edge Rebuilds**: Pinned or `settingsPreview` drawers NEVER auto-dismiss; changing unrelated `PolaSettings` fields NEVER triggers `edge.rebuild()`. | **Counterexample Found & Fixed (Build 41)**: `AppDelegate` previously subscribed `settings.objectWillChange -> edge.rebuild()`, rebuilding all overlay windows and cancelling live edge gestures on unrelated settings changes. Narrowed via `EdgeRebuildSignature`. | `HubInvariantsPropertyTests.testProperty_DrawerDismissAndEdgeRebuildSignature` + `Wave52TriggerTests` | `DrawerDismissPolicy`, `EdgeRebuildSignature`, `CustomTriggers` |
| **INV-08** | **Paper Burn Geometry & Release Manifest Backward-Compat**: `PaperBurnMath.frontY` is always finite, intact at `t=0` (`y >= h`), consumed at `t=1` (`y <= 0`), and monotonically advancing upward; `ReleaseNoteEntry` decodes legacy `notes`-only, categorized (`features`/`improvements`/`fixes`), and mixed `updates.json` payloads. | **Verified**: Randomized 80-trial aspect-ratio/phase proof + JSON backward-compat tests. | `HubInvariantsPropertyTests.testProperty_PaperBurnMathAndReleaseNoteDecoding` + `PaperBurnTests` | `PaperBurnMath`, `ReleaseNoteEntry`, `AppUpdater` |

| **INV-09** | **Static image identity**: PNG, TIFF and other supported single-frame raster inputs with the same oriented, premultiplied sRGB pixels and dimensions share one card. Decode and hash off-main, with an 8192 px edge limit and 25 MP area limit. GIF, multi-frame, oversized and undecodable content retains byte identity. V3 wire SHA remains byte-based. | Clipboard, screenshots and remote image ingest pass a prepared identity to `ClipStore`. | `RemoteSilentSyncTests.testPixelIdentityAcrossEncodings` | `ImageIdentity`, `ClipStore` |
| **INV-10** | **Clipboard image echo immunity**: One clipboard generation submits at most one capture per image. Self-writes and tagged remote writes never capture or upload. Recent untagged rewrites of the same prepared identity stay silent and cross-encoding duplicates merge into one card. A replayed V3 envelope never delivers twice. | Final self-write count, markers, recent image identity and `V3ReplayGuard`. | `RemoteSilentSyncTests.testImageClipboardGenerationsAndEcho`, `AuditRegressionTests.testImageEnvelopeReplay` | `ClipboardWatcher`, `CrossSync` |

---

## 3. Historical Bug → Invariant Traceability Matrix

| Build / Wave | Historical Bug | Root Cause | Invariant | Regression Test |
|---|---|---|---|---|
| Build 37 / Wave 5.2 | System Hot Corner conflict / Dock-overlapping bottom edge | Unfiltered `com.apple.dock` hot corners & bottom Dock rect | `INV-07` | `Wave52TriggerTests` |
| Build 38 | Remote clipboard / iCloud screenshot triggering local shutter sound & re-upload loop | Missing Universal Clipboard UTI markers, iCloud upload check, and 30s remote hash TTL | `INV-01` | `RemoteSilentSyncTests`, `HubInvariantsPropertyTests` |
| Build 39 | Drawer scroll & hover lag (0.5s delay, choppy scroll) | `@State strip` mutation per scroll pixel via `StripFrameKey`, double `.shadow(...)`, sync thumbnails, `@Published hoveredID`, 400ms hover delay | Latency Budget §1 | `CraftPolishTests` |
| Build 39 | Sticky Drop Dock freeze during drag | `p.animator().setFrame(..., display: true)` fighting `NSDraggingSession` + synchronous drop I/O | Latency Budget §1 | `CraftPolishTests` |
| Build 39 | Feishu/WeChat copied images missing from darkroom | Missing JPEG/WebP/GIF/HEIC UTIs, extension-less file URLs, HTML `<img src="data:...">` | `INV-02` | `FeishuClipboardImageTests`, `HubInvariantsPropertyTests` |
| Build 40 | Drag thumbnail stutter + sticky note move stutter | Heavy `PolaroidCardView` drag preview, `hasShadow=true` + `invalidateShadow()` during drag, active `poll()` | Latency Budget §1 | `CraftPolishTests` |
| Build 40 | Shutter button ~0.40s delay before card appeared | Stacked `0.08 + 0.14 + 0.18s` delays + main-thread `NSImage(data:)` size decode + synchronous pasteboard XPC before sync | Latency Budget §1 | `PaperBurnTests`, `CraftPolishTests` |
| Build 41 | `ClipStore` evicting pinned cards on copy burst | `items.removeLast()` ignored `isPinned` | `INV-03` | `HubInvariantsPropertyTests` |
| Build 41 | `LocalSyncHub` ghost online peer + nonce map leak + O(N²) CoW chunk copy + per-request `DateFormatter` | `subs.removeValue` before `cancel()` suppressed `broadcastDevices`; `var buf = buffer` CoW; uncached formatters | `INV-05` + §1 | `HubInvariantsPropertyTests`, `V3HubTests` |
| Build 41 | Unrelated `PolaSettings` change rebuilding all Edge NSWindows + main-thread disk I/O on screenshot/device send | Broad `settings.objectWillChange -> edge.rebuild()`; sync `Data(contentsOf:)` on MainActor | `INV-07` + §1 | `HubInvariantsPropertyTests` |

---

## 4. Dead-Code & Bloat Cleanup Log (Completed in Build 41)

With explicit user sign-off, the following verified zero-reference legacy Swift types and stale build scratch artifacts were removed in Build 41 (~253 lines of dead UI code + 5 stale `build/` scratch leftovers, 0 behavioral changes):

### A. Removed Unreferenced Swift Types
1. `Sources/PolaClip/CardViews.swift`: `SecretBackFace`, `TicketNotchShape`
2. `Sources/PolaClip/SettingsWindow.swift`: `SetupCard`
3. `Sources/PolaClip/TopTray.swift`: `StripFrameKey`, `PolaroidShutterButton`, `CompactShutterButton`

### B. Cleaned Stale Build Scratch Artifacts in `build/`
- Removed `build/.build28.h70l8d`, `build/.stapled_app_1796009222`, `build/build9-candidate.cVvDmq`, `build/notary33_remote.log`, `build/notary33_remote.rc`

### C. Release Workflow Contract (Scheme A + GitHub Releases CDN)
- Release tags follow **`v1.0.0.<build>`** with 7-char short commit SHA in the GitHub Release title (`PolaClip v1.0.0.<build> (<sha7>)`).
- Publish via `scripts/publish-github-release.sh`, which automatically carries over unchanged platform installers (`PolaClip-Windows.zip`, `PolaClip.apk`, `PolaClip-1.0.0.dmg`) so `releases/latest/download/*` never 404s.
- Production `updates.json` points installer URLs to GitHub Releases CDN (`https://github.com/CtriXin/polaclip/releases/download/v1.0.0.<build>/...`) while VPS hosts only the lightweight `updates.json` manifest.
