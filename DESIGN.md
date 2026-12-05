---
name: "PolaClip"
brand_locked_colors: ["#F9F6F0", "#FF5A36", "#576966", "#18181B"]
colors:
  paper_warm: "#F9F6F0"
  paper_darkroom: "#161618"
  shutter_vermilion: "#FF5A36"
  lens_celadon_graphite: "#576966"
  canvas_light: "#F5F5F7"
  canvas_dark: "#161618"
  sidebar_light: "#F1F1F4"
  sidebar_dark: "#1B1B1D"
  surface_light: "#FFFFFF"
  surface_dark: "#232427"
  subtle_surface_light: "#F8F8FA"
  subtle_surface_dark: "rgba(255, 255, 255, 0.05)"
  ink_light: "#18181B"
  ink_dark: "#F5F5F7"
  ink_muted_light: "#71717A"
  ink_muted_dark: "#9E9EA8"
  border_light: "rgba(0, 0, 0, 0.055)"
  border_dark: "rgba(255, 255, 255, 0.08)"
  tag_fill_light: "#F3F3F5"
  tag_fill_dark: "rgba(255, 255, 255, 0.08)"
typography:
  display: "SF Pro Display, -apple-system, BlinkMacSystemFont, sans-serif"
  body: "SF Pro Text, -apple-system, BlinkMacSystemFont, sans-serif"
  mono: "SF Mono, ui-monospace, Menlo, monospace"
  numeric_variant: "tabular-nums"
  swiftui_numeric_modifier: ".monospacedDigit()"
spacing:
  base_unit: "4pt"
  settings_page_gutter: "32pt"
  island_padding: "14pt"
  island_compact_padding: "12pt"
  permissions_sheet_inset: "12pt"
  visual_choice_padding: "8pt"
  top_bar_height: "44pt"
  tray_strip_padding_top: "16pt"
  tray_strip_padding_bottom: "18pt"
radii:
  curve_style: "continuous"
  concentric_rule: "outer = inner + padding"
  permissions_outer: "26pt"
  permissions_island: "14pt"
  permissions_close_button: "24pt circle (r=12pt + 14pt inset = 26pt)"
  tray_outer: "22pt"
  tray_drop_hint: "17pt (22pt - 5pt inset)"
  island_outer: "22pt"
  island_compact_outer: "20pt"
  visual_choice_card: "14pt"
  inner_control: "8pt"
  scene_tag: "6pt"
  visual_choice_preview: "6pt"
  polaroid_card_ratio: "1:1.22 (148x176pt base, 7pt side/top matte + 32pt chin)"
motion:
  control_spring: "spring(response: 0.24, dampingFraction: 0.86)"
  press_spring: "spring(response: 0.18, dampingFraction: 0.82)"
  press_scale: "0.97"
  popover: "220ms ease-out"
  film_develop: "1.2s sepia-to-color non-blocking"
  notch_intake: "1.1s desensitized blank print into notch"
  card_tilt_rest: "+/-1.6deg"
  card_hover_lift: "0deg + 5pt lift"
  reduced_motion: "required (PolaSettings.reduceAllMotion || OS Reduce Motion)"
strokes_and_shadows:
  glass_rim_width: "0.75pt"
  island_hairline: "0.75pt"
  top_bar_icon_size: "13pt (12.5pt for dense grid glyph)"
  top_bar_icon_weight: "medium"
  top_bar_icon_hitbox: "22x22pt"
  scroll_card_shadow: "hardware shadowPath only (zero offscreen .shadow passes)"
---

# PolaClip Visual Soul & Craft Rationale

> Canonical product interaction spec remains [`DESIGN_SPEC.md`](DESIGN_SPEC.md). This zero-dependency anchor captures PolaClip's non-negotiable visual tokens, concentric geometry, and Anti-AI craft floor across macOS, iOS, Android, and Windows.

## 1. Brand Soul (Never Flatten Into Generic Neutral UI)

- **Physical Polaroid Camera & Darkroom Metaphor**: Warm tactile instant-film paper (`#F9F6F0`) paired with darkroom charcoal (`#161618`), signature vermilion shutter accent (`#FF5A36`), top-floating frosted glass tray (`22pt` continuous corners + `0.75pt` luminous top-weighted `GlassRim`), celadon-graphite (`#576966`) etched 6-blade optical lens & Fresnel flash silhouette, device-colored film sprocket holes, `±1.6°` organic resting card tilt, non-blocking `1.2s` sepia-to-color film development, and crisp mechanical shutter sound.
- **Vermilion Accent Discipline**: Reserve `#FF5A36` (or active user accent theme) strictly for shutter focal controls, active shelf/status emphasis, copy stamps (`✓ COPIED`), unread alerts, and destructive warnings. Dropdown menus (`PolaSelectMenu`), shortcut presets, and routine utility controls remain calm and neutral.

## 2. Focal Hero & Layout Hierarchy

- **Top Floating Darkroom Tray**: One unmistakable focal stage — horizontal instant-film strip over the subtle etched camera chassis, flanked by the camera control grip (vertical shelves + permanent vermilion shutter with tabular `00/60` frame counter).
- **Copy & Chrome Budget**: Avoid unnecessary secondary labels and descriptions; let the layout, iconography, and segmented controls do the explaining.
  - Omit page subtitles that merely repeat the segmented tabs immediately below (`General`, `Appearance & Trigger`).
  - Keep collapsed Capabilities cards scannable (`Title + live status pill + crisp description + Show Details + toggle`); house static scenario tags inside the expanded detail view instead of carpeting the screen with grey pill walls.
  - **Dual Protection Lock**: Always preserve accessibility labels/hints, keyboard focus rings, permission drag instructions, destructive-action confirmation copy, and full Simplified Chinese / English `L10n` parity.

## 3. Concentric Geometry, Tabular Numerals & Tactile Physics

- **Concentric Corner Ladder (`outer = inner + padding`, always `.continuous`)**:
  - Permissions Center floating sheet: `26pt` outer = `14pt` inner list island + `12pt` horizontal inset; `24pt` circular close button (`r = 12pt`) inset `14pt` (`12 + 14 = 26pt`).
  - Top Tray glass chassis: `22pt` continuous (`TrayLayout.cornerRadius`); drop-target dashed border inset `5pt` uses `17pt` continuous.
  - Settings islands: `22pt` outer = `8pt` inner controls/banners + `14pt` padding (compact islands `20pt = 8pt + 12pt`); nested visual choice cards `14pt = 6pt` preview + `8pt` padding.
- **Zero-Jitter Numeric Readouts**: Apply `.monospacedDigit()` (`tabular-nums`) to every live counter, progress percentage, countdown timer, cache byte readout, tray dimension label, and unread pill (`● N 条新内容`, `Ready 1 / 3`, `02/60`, `已选 N 项`).
- **Tactile Press & Interruptible Springs**:
  - Primary, secondary, permission, and top-bar tool buttons use `PolaTactileButtonStyle` (`scaleEffect(0.97)` on active press via `spring(response: 0.18, dampingFraction: 0.82)`).
  - Control state switches use interruptible `spring(response: 0.24, dampingFraction: 0.86)` instead of fixed linear/easeInOut durations.
  - Both automatically degrade to instant non-scaling feedback when `PolaSettings.reduceAllMotion` or OS Reduce Motion is enabled.
- **200% Optical Alignment & Breathing Room**:
  - Top-bar right-hand 6 monochrome SF Symbol tool buttons share uniform `.medium` weight, `13pt` optical size (`12.5pt` for dense 2×2 grid), and `22×22pt` hit targets.
  - Recessed film ejection slit (`PolaroidOptics.slotCenter.y = h - 19`) maintains `>= 2.5pt` clear air above the bottom interaction hint.

## 4. Cross-Platform Parity & Hard Guardrails

- **Four-Platform Cohesion (macOS / iOS / Android / Windows)**: Share the `#F9F6F0` / `#161618` / `#FF5A36` palette, `tabular-nums` on dynamic counters, concentric nested corner rhythm, and calm neutral chrome while honoring each OS's native ergonomics and safe areas.
- **Non-Negotiable macOS Guardrails**:
  - Never toggle `NSApp.setActivationPolicy` when presenting/dismissing Settings, Updater, Onboarding, or Permissions Center.
  - Notch / Dynamic Island screenshot intake stays fixed with the vermilion shutter dot on the left and the desensitized blank print on the right (clear of physical webcam).
  - Deep history scrolling (`offset >= 60pt`) never yanks the viewport back to Slot #1 on new arrivals; top-bar `● N new` pill appears only when unseen items arrive while scrolled away.
  - Maintain 120fps scroll budget (`INVARIANTS.md`): zero `TopTrayView` body re-renders per scroll frame, zero offscreen `.shadow(...)` raster passes on scrolling cards.
