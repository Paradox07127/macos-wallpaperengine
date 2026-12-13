# Feature Guide

**English** · [简体中文](../zh-Hans/features.md)

For setup steps, see [Quick Start](quick-start.md). For module ownership and
rendering data flow, see [Architecture](architecture.md). Edition availability
is defined by [ProductCapabilities.swift](../../Packages/LiveWallpaperCore/Sources/LiveWallpaperCore/Capabilities/ProductCapabilities.swift)
and the app target's build gates.

## App surfaces

- **Menu bar**: add a wallpaper, global on/off, per-display playback and volume,
  playlist navigation, CPU/GPU/RAM/thermal status, updates, settings and quit.
- **Management window**: Overview, Wallpaper Library, **Schemes** (saved display setups)
  and Workshop (Pro) tabs. The gear button at the top right opens Settings, which
  includes System Wallpaper (macOS 26+).
- **Display editor**: Wallpaper and Overlays tabs. Wallpaper shows the preview with
  a control bar and the floating **Wallpaper Properties** panel. Overlays uses one
  canvas, a **Layers** list and the **Add Overlay** widget library for widgets, clock
  and music; settings of a selected widget open in a panel beside it. Particles and
  weather response belong to **Effect Layer**, the last row in **Layers**. Widget interaction
  receives clicks only over visible widgets; empty desktop areas stay click-through.
- **Guidance**: a floating Welcome Tour and contextual page guides highlight real controls.
- **Languages**: English, Simplified Chinese, Traditional Chinese, Japanese and Spanish.

| Settings page | Edition | Contents |
|---|---|---|
| General | both | Language, wallpaper text translation switch (Pro only), login behavior, automatic update checks, Dock visibility, lock-screen frame capture, screen-capture visibility, opening animation, wallpaper transition |
| Appearance | both | Light/dark appearance, main window background, library tile size, shelf style and shelf options |
| Display Defaults | both | Display arrangement and renaming; playback, frame rate, fit, color and interaction defaults |
| Shortcuts | both | Master switch and eight bindable actions |
| Performance | both | Pause rules, app exceptions, video preload; Pro adds adaptive scene frame rate, render threads and, on supported hardware, MetalFX upscaling and HDR output |
| Integrations | both | Audio Response (Pro): system audio capture for scene and music visual effects; Weather: off, system location or manual location |
| Overlays | both | Widget tint, opacity and Liquid Glass (macOS 26+) for all widget panels; temperature unit |
| System Wallpaper | both, macOS 26+ | Status card and published wallpapers; playback mode; Pro defaults for followed scenes and video copies; storage and Remove All; extension registrations and service maintenance |
| Workshop | Pro | Steam setup, API key, engine assets, browse preferences, thumbnail badges; Diagnostics and Privacy & terms are folded by default |
| Storage | Pro | Total usage and a per-item list: downloaded projects, engine assets, System Wallpaper video copies and caches |
| Backup & Restore | both | Configuration export/import |
| Advanced | both | Diagnostic summary and export, bug report, log files, reset all settings |
| About | both | Version, updates, GitHub and Discussions links, bug report, welcome tour |

## Wallpaper types

### Video — both editions

- `mp4`, `m4v`, `mov` and `avi`, subject to the codecs available to AVFoundation.
- Fill, Fit and Stretch; playback speed, mute/volume and video effects.
- Auto, sRGB, Display P3, Rec. 2020 HDR and force-SDR color modes.
- Independent display playback or a video spanned across displays.
- Configurable per-display RAM preload budget.
- A frame-rate ceiling with integer input from 1 to the display's current refresh
  rate, plus **Max**; supported presets include 15/24/30/45/60/120. The control
  shows the configured ceiling, not measured FPS. Video is also bounded by its
  source rate. Saved settings from earlier frame-rate formats migrate on load.

### Web — both editions

URLs, HTML files, local folders and inline HTML run in WKWebView. Settings
include JavaScript and mouse interaction, tracker blocking, custom CSS,
mute/volume, refresh interval, scale/pan/rotation and physical-pixel layout.
Workshop web imports use ephemeral storage and network isolation. User-created
web sources can use the network according to their settings.

### Apple Aerials — both editions

Browse, search and apply aerial videos macOS has already downloaded. Aerials
use the video playback path; Loomscreen does not download the Apple catalog.

### Wallpaper Engine scenes — Pro

Local project folders and downloaded Workshop content are read in place.
The native Metal renderer supports layered scenes, particles, puppet-warp
animation, text, SceneScript, audio response and cursor effects. Scene GLSL
is translated to Metal; it is not a separate wallpaper type.

Compatibility varies by project and feature. Import/preflight and runtime
errors describe unsupported content or missing assets; this is an independent
implementation, not a guarantee that every Windows project renders identically.
Windows executable wallpapers are not supported.

**Scene presets** store named values for a base wallpaper. Scene defaults,
a preset and per-display edits are separate layers. The Preset row offers
selection, save, rename and delete; Workshop detail pages list community
presets for the base wallpaper with a Steam Web API key, and link to them on
Steam without one.

Presets can also carry Wallpaper Engine color correction and volume. Color
correction runs as a full-frame pass when enabled and non-neutral; its curves
follow Loomscreen's video controls rather than claiming exact WPE parity.
Preset volume multiplies the display's volume. These engine settings are kept
separate from identically named project properties.

**Span All Displays** also works for scenes and stretches one scene across
displays. When a display joins or leaves, the scene is laid out again over the
displays that remain. Switching one of those displays to video or web takes it
out of the span. Applying a scheme never adds a display to a span. Fit, mute
and volume changes also reach span displays that are disconnected.

## Wallpaper transitions — both editions

**Settings → General → Wallpaper** holds two settings.

- **Wallpaper transition** plays when a display switches wallpapers. Choices
  are None, Crossfade, Meteor, Ink Bloom, Light Leak, Aurora Curtain, Light
  Weave, Ripple, Bokeh transition, Crystal, Blinds, Stardust and Random. The
  default is Crossfade.
- Ripple, Bokeh transition, Crystal, Blinds and Stardust distort a frame of the
  old wallpaper into a frame of the new one. Video and scenes can supply that
  frame. Web wallpapers and scenes spanned across displays cannot, so those
  switches use a crossfade instead.
- Automation switches use the same transition, played more slowly.
- **Opening animation** plays once on each display when launch restores your
  wallpapers. Choices are Off, Loom Line, Frame Unfold, Daybreak and Random.
  The default is Loom Line.
- When one action switches several displays, their transitions and openings
  start together.
- With Reduce Motion or Low Power Mode on, transitions become a short crossfade
  and the opening becomes a short fade-in.
- **Show wallpaper in screen captures** also applies to transition windows.
  When it is off, transitions stay out of screenshots, recordings and sharing.

## Bookmarks, schemes and automation

- **Bookmarks**: mark wallpapers you use often with the yellow bookmark, then
  turn on **Bookmarks** under **Filters** in the Wallpaper Library to list only those.
- **Likes** (Pro): the pink heart on a Workshop item keeps it to download
  later; the heart button in the Workshop toolbar shows everything you liked.
- **Schemes**: a full display setup, including wallpaper, overlays,
  playback, effects, playlist and schedule. Applying a scheme replaces that
  display's setup after confirmation. Positions adapt to the target display.
  The particle and weather layer is not part of a scheme; applying one leaves
  it unchanged.
- **Wallpaper Automation**: a full page opened from the display's top bar, with
  four modes — Single, List, Schedule and Shuffle. Changes apply at once;
  **Revert** restores the automation from when you opened the page.
  The in-page wallpaper picker shares the library's search and filters.
- **Playlists**: videos, web pages and (Pro) scenes, drag-reordering, shuffle,
  **Auto-Advance** and **Loop**, and rotation every 1, 5, 15, 30, 60 or 120
  minutes (15 by default). Existing manual playlists keep auto-advance off.
- **Schedules**: time slots, conflict checks and fallback to the primary
  wallpaper. Automation pauses during lock/sleep and reconciles once on wake.
  Slots sit on a **24-hour schedule** dial. Drag the ends of a slot's arc to
  change times in 30-minute steps, including across midnight; enter exact
  minutes in the slot editor. Double-click empty space to add a slot. **Unscheduled
  Hours** sets the wallpaper for hours no slot covers.
- **Shuffle**: picks a random wallpaper from the whole library at the
  chosen interval. New imports join automatically. The same wallpaper never
  plays twice in a row. Per-display exclusions, previous-wallpaper history and
  reshuffling are available from the deck. History is kept in memory only.
- **Single**: keeps the current wallpaper without automatic switching.
- **Skipped wallpapers**: a wallpaper that fails to load is retried once, then
  skipped. The automation page lists each one with its reason — missing file, failed
  load or load timeout — and **Enable Again** brings it back.
- The rotation countdown starts over when you pick a wallpaper yourself, apply
  a scheme or apply a Workshop item (Pro). While you are away (lock or display
  sleep), playlist and shuffle countdowns freeze and later continue from what
  was left.
- A wallpaper on an unmounted volume is passed over for that turn. It is not
  marked skipped.
- **Shortcuts**: play/pause, next, previous, mute, mouse interaction, global
  wallpaper visibility, reload and settings — eight configurable actions.
- **Backup**: `.lwconfig` carries configurations, global settings, bookmarks
  and schemes, plus Workshop likes in Pro. It does not package media files, Steam credentials or API keys.
  File grants are machine-specific; files may need to be selected again after
  moving a backup. Lite keeps the scene displays of a Pro backup but cannot
  play them; the import summary counts them.

## Overlays

Overlays have per-display configuration and can accompany video, web or scenes.
Particles and the monitor/music layers can also run over the macOS desktop
without an active Loomscreen wallpaper session. The particle and weather layer
belongs to the display: it stays when you clear the wallpaper. The display's **Overlays** editor
shows widgets, clock and music together on one canvas, with shared placement,
selection and object controls; particles and weather response use **Effect Layer**,
the last row in **Layers**.
See [Workspace](workspace.md#arrange-overlays).

- **12 particle effects**: Snow, Rain, Bokeh, Fireflies, Dust, Stars, Leaves,
  Sakura, Mist, Embers, Bubbles and Meteors. Includes wind-aware effects,
  Reduce Motion handling and screen-capture visibility control.
- **Weather response**: Open-Meteo conditions drive particle selection and
  video adjustments, using system or manual location.
- **Monitor board**: eleven widget types — System Overview, CPU, Memory, GPU, Network, Disk, Power,
  Processes, Agent Session, ANE Memory and Weather. Widgets have supported
  small/medium/large sizes, drag arrangement, display scaling, options and
  layout import/export. The board can sit at the desktop or above windows.
  Unavailable readings are distinguished from zero; histories retain sampling
  gaps. Network/disk totals are monitoring-session estimates.
- **System Overview**: one medium or large instrument panel for CPU, memory,
  GPU, network throughput, disk I/O and power. Large adds history curves and
  optional temperature/fan readings. Uses the existing shared sampling pipeline.
- **Clock**: an independent clock with **Nixie** and **Split-Flap** styles.
  Drag to place and freely resize it; choose 12/24-hour time, hour
  leading zero, opacity and separator blinking. It has its own display switch
  and layer, and pauses while hidden without starting metric samplers.
- **Weather widget**: a sky scene with condition/place caption, day/night
  appearance, clouds, precipitation and wind. It is separate from the
  display-wide weather-response controls.
- **Agent Session**: reads local Claude Code and Codex session records for
  status. ANE Memory reports memory, not neural-engine utilization.
- **Music / Now Playing**: independent Poster, Vinyl and Aurora layouts,
  cover-derived accents, drag placement and optional lyrics. Pro adds system
  audio-driven visual effects, including Wave, when Audio Response is enabled
  and the layer's **Respond to Audio** is on.

Pro follows the system Now Playing session, showing the metadata, artwork and
progress its player supplies. Play/pause, previous and next appear when supported;
system-source seeking is not available. Availability depends on the player and
macOS. Lite uses Spotify/Apple Music notifications; Pro keeps them as a fallback.
AppleScript controls and supplementary playhead queries for Spotify/Music use
Automation permission. Without a usable playhead or timed lyrics, the display
falls back rather than inventing timing.

Cover art and optional LRCLIB lyrics use HTTPS host allowlists, response-size
limits and caches. Lyrics are off by default. Preview artwork uses cached
content; it does not independently fetch a second copy.

## Performance and display lifecycle

The playback state machine keeps user play/pause intent separate from system
policy. Lock/sleep, critical memory pressure and critical thermal state are
safety suspends. Full-screen, window occlusion, battery, Low Power Mode and
per-app rules are configurable policies; **never pause** app rules only veto
the discretionary policies. Menu-bar and display status explain pause reasons.

The separate **Pause when an app window is visible** option pauses only displays
with an ordinary visible app window, regardless of its size. Other displays keep
playing. It resumes when the last window is minimized, closed, or moved away.
It is off by default and requires no additional privacy permissions.

Moderate thermal pressure reduces scene/web frame rates and can suspend video.
A manual pause retains a still frame and enters deeper resource hibernation
after the dwell period. Pro adds adaptive scene frame rates and per-display
render actors. Display configuration persists.

A manual pause, from a display or the global toggle, persists. It holds through
property edits, automatic rotation, unplugging and reconnecting the display,
and relaunch. Pressing play, or picking a wallpaper for that display, clears
it. Configuration backups do not carry the pause.

Video and local web wallpapers, and in Pro scenes from a Steam library, can live
on an external drive. When that volume is unmounted, the display keeps its
configuration. When the volume mounts again, the affected displays reload on
their own.

## Workshop — Pro

- Browse with paging, cache, maturity/type/resolution/genre/Miscellaneous
  filters and translated tags. Maturity starts at Everyone, matching what the
  signed-out Workshop page shows; the Questionable and Mature chips turn those
  ratings back on. Sort names, time windows and the search-field
  menu (Title & Description / Title Only / Description Only) use Steam's own
  wording; the default sort is Most Popular over one week and can be changed
  in Workshop settings.
- Public browsing works without a key and reads the page's own result data,
  so keyless cards carry author names and page counts. A stored key that Steam
  rejects switches browsing to the public path with a dismissible notice.
- Creator names load after initial results, and existing cards remain visible
  while filters refresh. Genre choices match any selected genre; Miscellaneous
  choices must all be present; tag/creator scopes retain the other filters.
- Detail pages show posted/updated dates, rating and comment counts, required
  items and grouped tags. The title row opens the item on Steam or copies its
  link; when an installed item has a newer version, the status line offers
  **Update**.
- **Show presets as wallpapers** is off by default. Presets remain available
  through their base wallpaper's detail page.
- Steam setup supports managed SteamCMD installation, automatic detection and
  manual selection. The XPC connector verifies the tool and runs SteamCMD.
- In-app sign-in supports Steam Guard and cached accounts. Sessions are kept
  per account; downloads go to the authorized Steam library. Subscription sync
  makes subscribed items available in the app.
- **Downloads** on the Workshop page lists each download with its progress,
  speed and stall state. You can cancel a download. A failed download stays
  in the list after a restart, so you can retry it.
- Downloads are revalidated inside the authorized library before import;
  app-managed deletion and download mutations share repository coordination.
- Shared Wallpaper Engine assets can be linked or installed, with update checks.
- The library keeps one entry per Workshop item. If a scene imported from a
  local folder is also present as a Steam download, the Steam item takes its
  place at launch and after the download. Displays, bookmarks and schemes that
  used the local copy switch to the Steam item. The local folder stays on disk.
- Downloading such an item yourself first asks **Replace the copy in your
  library?**
- Importing a folder whose Workshop item is already in the library from another
  folder is refused. Folder imports report how many items they skipped for
  this reason.

## System Wallpaper — both editions, macOS 26+

The library in **Settings → System Wallpaper** accepts videos, recorded web wallpapers, and
live scenes in Pro. Scenes can also be recorded as video copies. Select
**Loomscreen — Selected Wallpaper** once in macOS Wallpaper settings. The tile
then follows wallpaper selections inside Loomscreen, independently per display.
Videos are copied automatically and Pro scenes are prepared for live rendering.
Web wallpapers need an explicitly prepared video copy; selection never starts
screen recording automatically. The tile remains available before a copy is ready.
The provider can keep playing when Loomscreen is closed. On the lock screen,
live scenes exclude identified clock/date/calendar layers and their children,
using authored visibility bindings, widget names, or date/time text scripts.
Unlocking restores the authored desktop appearance. Scene video exports exclude
these layers too. Web exports disable recognized clock/calendar controls and
hide identifiable DOM widgets, including widgets added later. Clocks baked into
video/image pixels or a shared canvas remain intact. Existing video copies must
be prepared again to include this filtering. Live web playback and app overlay
windows are not included. Web recording opens a preview and requires screen
capture consent.
Use **Update Wallpaper Copy** to republish changed sources or saved properties;
the existing copy is retained if preparation fails. The page
reports provider compatibility and can pause publishing on an unsupported
macOS build. See [Architecture](architecture.md#system-wallpaper-provider).

The page opens with a status card and one row per followed display: playing,
generating, waiting, needs a recorded video copy, or failed with **Retry**.
The same page holds the follow defaults. In Pro these are live
or video copy for scenes, the resolution limit, the frame rate, the lock-screen
clock and calendar filter (on by default), and the loop length of video copies.
**Manage Extension Registrations** inspects the registered app copies, removes
stale ones after confirmation, and restarts the wallpaper service.

The **Keep a video frame as the desktop picture** option saves persistent PNGs.
While the Mac stays unlocked, it refreshes enabled video displays once a minute;
it also refreshes them when the session becomes active. Each refresh uses a fresh file URL to avoid cached
images. A failed install keeps the previous image intact; successful refreshes
retain the current and previous PNG per display. These desktop pictures remain
after unlock. This desktop-picture API does not independently select a
lock-screen wallpaper or screen saver.

## Updates and privacy

Both editions use Sparkle with separate HTTPS appcasts and signed update
payloads. Scheduled checks can show Sparkle's update dialog; the menu-bar
Update button and About page also expose the update flow. Sparkle handles
download and installation, including relaunch. Automatic checking is controlled
in General settings. This is not a GitHub-API notification-only checker.

No Loomscreen account or usage telemetry is required. Optional online features
contact Steam, weather, artwork/lyrics or update services; remote web wallpapers
can contact their own sites. New Steam API keys are saved in the login Keychain;
legacy owner-only files are migrated after a verified Keychain write and can
remain when migration is refused. See [Security](../SECURITY.md) and
[permissions](install.md#system-permission-prompts).
