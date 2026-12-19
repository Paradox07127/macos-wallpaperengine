# Changelog

All notable changes to **Loomscreen**, including Lite and Pro, are
tracked here. Format follows
[Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html).

Releases before `1.0.0` were on the unstable `0.x` line, where any
`0.y` → `0.(y+1)` bump could introduce breaking changes to the configuration
schema, UI layout, or feature gating.

Entries identify Pro-only features where applicable. Versioned entries describe
what shipped at that time; current behavior is documented in `docs/`.

## [1.1.3] — 2026-12-19

### Added

- Scenes follow Wallpaper Engine 2.9: quality presets, shadows, reflections,
  volumetric light, ambient occlusion, light cookies, spatial sound, puppet
  state machines, IK, model morphs, particle collisions, paths and the
  automatic canvas (Pro).
- Scenes use all 16 Wallpaper Engine 2.9 blend modes and the new SceneScript
  animation, camera and path APIs (Pro).
- Scene and web settings show the Wallpaper Engine 2.9 layout properties, and
  web settings group their properties like scene settings (Pro).
- A Wallpaper Control overlay widget shows the current wallpaper on the
  desktop and plays, pauses, steps and opens that display's settings.
- Shortcuts actions pause, resume or step wallpapers, change the playback
  order, toggle mute and interaction, and show or hide all wallpapers. They
  report whether the command worked and number displays from left to right.
- Appearance settings can turn Liquid Glass off across the app (macOS 26 and
  later).

### Changed

- The menu bar window uses separate round buttons and a narrower layout with
  fixed-width hardware readings.
- In its large size, the wallpaper properties panel lists scene groups in a
  sidebar, keeps a fixed height and puts the search field in its title row.
- The wallpaper preview uses the display's own aspect ratio.
- Loading galleries fill the visible grid with shimmering placeholders.
- Wallpapers pause when macOS 27 asks apps to save resources.
- Deleting several Workshop projects counts the space of every project whose
  size is known and reports all failures in one message (Pro).
- Changing scene quality reloads only scene wallpapers (Pro).

### Fixed

- Wallpaper Engine assets older than 2.9 show a prompt to update Wallpaper
  Engine in Steam (Pro).
- Particle rope trails and child systems are capped, so a malformed Workshop
  particle cannot exhaust memory (Pro).
- Text layers release fonts and glyph atlases they no longer use (Pro).
- Steam calls release their handlers when they finish (Pro).
- The rotation countdown follows the current playlist settings, and the
  wallpaper switches at the moment it shows.
- A video restored at launch stays when you change mute or the playback order
  while it loads.
- System wallpaper recordings that fail in HEVC are made again in H.264.
- Touch works on every display a spanned wallpaper covers, and a press on the
  stage ends when the display changes.
- Workshop Applications and results of an outdated check no longer show an
  update badge (Pro).
- Failed Wallpaper Engine asset updates show in the banner (Pro).
- Cursor-following particles keep following the cursor past the picture's edge
  (Pro).

## [1.1.2] — 2026-12-15

### Changed

- The scheme and automation pickers keep their type chips behind the Filters
  button.
- A display with no wallpaper shows the same empty state as the rest of the
  app.
- The automation picker hides its type filter when the library holds one kind
  of wallpaper.
- A batch that only takes Workshop projects out of the library is labeled
  Remove (Pro).

### Fixed

- Updating Wallpaper Engine assets after a new Wallpaper Engine release no
  longer fails with an unrecognized response (Pro).
- Turning off all wallpapers, or moving a display from video to another kind
  of wallpaper, puts the original desktop picture back.
- A failed Workshop update check is retried after an hour instead of a day
  (Pro).
- The batch delete confirmation names only the Workshop projects whose files
  are deleted from this Mac (Pro).
- Lowering the frame-rate limit with the keyboard steps down from the shown
  value instead of jumping to Max.
- Adding a video to or removing it from System Wallpaper in the library shows
  an error when it fails.
- A failed delete in a batch stays visible when later items succeed (Pro).
- Workshop projects that Steam no longer serves stop showing an update badge
  (Pro).
- Cleanup before an engine assets update stops instead of deleting when the
  Steam folder cannot be read (Pro).

## [1.1.1] — 2026-12-13

### Added

- Multiple selection in the wallpaper library to bookmark, add to a playlist
  or delete wallpapers together.
- A setting for the page that opens at launch.
- Color, monochrome or hidden icons on setting rows.
- A shortcut that pauses the display under the pointer.
- Previous and Next for library shuffle in the menu bar.
- Apply to and Show in Library for finished Workshop downloads (Pro).

### Changed

- Library and Workshop filters narrow only by the chips that are lit.
- The shelf follows the library order; Overlays moved under Display Defaults.
- The single automation wallpaper is picked from the library inside the
  automation page.
- Storage locations scan in parallel with a progress bar each.
- The status capsule shows CPU load.
- Scene anti-aliasing is back; the covered-window pause uses a chosen
  coverage (Pro).
- Reset All Settings clears every app preference.

### Fixed

- The user's desktop picture is restored on every path that stops lock-frame
  capture.
- A manual wallpaper apply ends crash recovery.
- Workshop downloads from paste and subscription sync skip items whose Steam
  metadata marks them as applications (Pro).
- Steam Doctor verdicts stay tied to their own cause (Pro).

## [1.1.0] — 2026-12-13

### Added

- Wallpaper options float over the preview as a collapsible, draggable glass
  panel.
- A pull-up widget library with live previews; widget settings open beside the
  widget.
- The effect layer is a row in the Layers list; a hide-overlays toggle on the
  overlay page and in each menu bar display row keeps its state across
  relaunches.
- Combinable library filters in a collapsible row.
- Wallpaper automation saves edits as they happen, with Revert and one undo
  step per visit.
- A file-missing wallpaper error that offers to choose a new source.

### Changed

- System Wallpaper moved into Settings; Settings open from a gear beside the
  page guide.
- Storage, Workshop, Performance, Advanced and About settings are grouped form
  sections with fewer rows.
- The page guides were rewritten for the new interface.
- The Workshop time frame is part of the sort menu and is remembered.
- Displays that share a name are numbered.
- Interface wording in all nine languages follows Apple's terms.

### Fixed

- Unreadable settings, bookmark and scheme archives are never overwritten;
  exports and imports report the sections they skipped.
- Detail swipes no longer capture scrolling in the options panel.
- A settings-only playlist save no longer cancels an in-flight wallpaper pick.
- Wallpaper transitions, the Steam connector and gate scripts handle cancelled
  and degenerate input.
- Scenes that draw nothing start from opaque black (Pro).

## [1.0.4] — 2026-12-03

### Added

- `loomscreen://pause`, `resume`, `next` and `set?id=…` URL commands, with an
  optional `display=` number or name, for Shortcuts and scripts.
- Playlists have an Align to Clock option that rotates on wall-clock multiples
  of the interval.
- App rules have a Mute when frontmost option.
- The user's own desktop picture comes back when the app quits and when lock
  screen capture is turned off.
- Importing a video warns when the Mac has no hardware decoder for its codec.
- Scene scripts support `setParent` attachments and dynamic animation layers;
  scenes use their authored clear color (Pro).

### Changed

- The display controls are a header strip above the preview.
- Scene lock screen videos are recorded as HEVC Main10 where the Mac encodes
  and decodes it in hardware (Pro).
- A failed lock screen video decode retries with backoff; poster decode size is
  capped.
- Repair detects a switched-off or translocated wallpaper extension and
  re-enables it.
- One app's windows that together fill a display count as full screen.
- Isolated web wallpapers block network loads with a content rule list and open
  links only on a real press.
- Wallpaper Engine package, texture, model, shader, particle and script inputs
  are bounded by Windows Wallpaper Engine's limits (Pro).
- Workshop Application items are marked unsupported and are not downloaded or
  applied (Pro).
- Steam connector failures surface as errors instead of empty results (Pro).

### Fixed

- A quit during a display power change can no longer leave the display dark.
- After three launches in a row that never became stable, wallpapers are not
  restored on the next launch.
- Text objects whose particle field is "None" render as text (Pro).
- Sprite sheets keep explicit zero-second frames and step one frame per engine
  tick (Pro).
- System wallpaper selections follow a display by its UUID as well as its ID.
- Quitting works while the keep-or-revert display alert is up.

## [1.0.3] — 2026-11-17

### Added

- Each display's detail page has a Display section with power, resolution,
  refresh rate, rotation and HDR controls.
- A display can be turned off without unplugging it (Apple Silicon). It stays
  on the wallpaper shelf as a gray display; clicking it turns the display back
  on. Displays turned off this way come back on when the app quits or the next
  time it starts.
- A resolution, refresh rate or rotation change reverts after 15 seconds unless
  it is kept.
- The home page background ripples faintly under the pointer and where empty
  space is clicked. Settings › Appearance turns it off.

## [1.0.2] — 2026-11-16

### Changed

- The Steam connector and the system wallpaper helper accept the app by its
  signing team and identifier instead of re-checking the whole app bundle on
  every connection.
- Read-only Steam connector calls retry once after the connector quits (Pro).
- Diagnostics re-run checks that failed only because the connector was
  unavailable when you reopen the page (Pro).

### Fixed

- A file added to the app bundle, such as a `._` file left by copying the app
  through an external drive, no longer makes every Steam connector and system
  wallpaper maintenance call fail.
- Steam connector errors name the cause, such as a timeout, a quit connector
  or a refused connection, instead of saying only that the connector did not
  respond (Pro).
- The app log, the diagnostics export and the bug report record each failed
  connector call and the connector's recent crash reports (Pro).
- Finding SteamCMD automatically reports why binding it failed (Pro).

## [1.0.1] — 2026-10-30

### Changed

- Preview toggles such as Pointer and Interaction show a filled background
  while they are on, the same as the selected fit mode beside them.
- The daily Workshop update check asks Steam about 50 installed items per
  request instead of one at a time (Pro).

### Fixed

- Scene packages that list the same file twice load, keeping the first copy,
  instead of failing with a duplicate-entry error (Pro).
- Turning Interaction off during a drag releases the scene's held button, and
  the next desktop click is no longer swallowed (Pro).
- Monitor boards keep updating after their options change while the board is
  being rebuilt.
- A paused static scene no longer draws an extra frame whenever an unrelated
  preference changes (Pro).
- Now Playing no longer restarts its system poll when an unrelated app quits,
  and its artwork caches no longer keep a copy of each cover image. Each cover
  is hashed once, off the main thread.
- Now Playing no longer shows a track from a player that quit or stopped while
  the app was asking it at launch.
- Trusting or revoking a web wallpaper's site reloads every display that shows
  it, including ones still loading, without clearing a manual pause or
  resetting rotation on other displays. Revoking trust stops the page's
  scripts at once.
- Turning Interaction off releases a held right button too (Pro).
- Remove All in the overlay editor during a drag no longer brings the removed
  cards back.
- On macOS 27, tapping outside a text field ends editing in windows whose
  content is replaced after they become active, and starting a scroll with a
  finger no longer ends editing.
- Scene shaders whose array length overflows are rejected instead of compiled
  with a wrong length (Pro).

## [1.0.0] — 2026-10-29

### Added

- The app is available in German, French, Korean and Brazilian Portuguese, for
  nine languages in total.
- On macOS 27, touch input can drag library and stage cards, drag in scenes
  (Pro), finish editing with a tap outside, and use display and Now Playing
  controls.

### Changed

- Releases are signed with Developer ID and notarized, so new downloads open
  without the quarantine workaround.
- Configuration backups import across editions. Lite exports `.lwconfig` files
  and still reads `.loomscreen` backups.
- Lite no longer shows Steam, music or sensor leftovers, its settings search
  skips Pro-only terms, and its copy describes only the features Lite ships.
- Switch rows show their icon grey when off and in color when on.

### Fixed

- Leaving Wallpaper Automation while a wallpaper is previewed restores the
  display's own wallpaper instead of keeping the preview.
- A wallpaper selection or clear is kept when a later cleanup step fails, and
  the cleanup error is reported.
- Display drags start only from saved setups and cancel when a display
  disconnects; particle input stays centered when cursor following is off.
- A video playback failure reported off the main thread no longer risks a crash.
- Pro: Workshop titles, descriptions, tags and author names show exactly as
  written. Browsing keeps pagination and the sort fallback, and pending
  searches and retries are clearer.
- Pro: a wallpaper with an oversized shader array or a self-referencing shader
  macro fails to load instead of crashing or hanging the app.
- Pro: Now Playing retries explicit permission, keeps partial and rate-aware
  timelines, refreshes changed artwork, and keeps artwork and titles stable
  when the source changes.

## [0.9.3] — 2026-10-28

### Added

- Pro: the music layer can follow the system Now Playing source, including compatible
  players beyond Spotify and Apple Music.
- Drag one display onto another in Overview to copy its wallpaper setup.

### Changed

- Library, Workshop, Schemes and System Wallpaper content scroll beneath their
  filter and count bars. Filters, empty results and context menus are clearer.
- Rename displays from the arrangement or Settings; apply schemes and Workshop
  items to a named display from their menus.
- Simplify music visuals and process-widget sizing, and show wallpaper update
  actions in the detail header.

### Fixed

- Cancelling a display drag keeps it cancelled until the mouse button is released.
- Cover captures retry safely after transient failures, and overlay modals keep
  covered display controls from handling input.
- Persistence and export cleanup preserve file-operation ordering and report
  failures; Pro handles excess variable-font coordinates safely.
- Keep system media commands ordered and stop polling when a music source closes.
- Verify update archives against the app's existing Sparkle public key before
  publishing their appcast entries.

## [0.9.2] — 2026-10-25

### Added

- Wallpaper Automation is a full page inside display detail, with a record
  crate for playlists, a day ring for schedules and a deck for library shuffle.
  **Single Wallpaper** keeps the current wallpaper without automatic switching.
- Playlists gain **Auto-Advance** and **Loop** controls, with a default interval
  of 15 minutes. Existing manual playlists keep automatic switching off.
- Daily schedules support minute-level times and dragging across midnight,
  with 30-minute snapping on the dial.
- Library shuffle gains per-display exclusions, previous-wallpaper history and
  reshuffling. Wallpaper selection uses the in-page library with search and filters.
- The clock overlay gains a **Split-Flap** style.

### Changed

- Display detail, library filters, menus and action buttons are clearer and
  more consistent, with improved contrast, hit targets and localized labels.
- Preset selection and preset actions have separate menus. Workshop paste and
  System Wallpaper removal ask before discarding pending work or changing a video.

### Fixed

- Scene preset updates stay ordered, scene teardown stays off the main thread,
  and clearing a wallpaper preserves the display's scene settings.
- Queued preset edits yield to later wallpaper choices. Shuffle history skips
  removed library items and refreshes their presets before playback.
- System Wallpaper clearing reaches disk before the visible state changes and
  shows black for a cleared display.
- Automatic switching rechecks time zone changes; display-detail transitions
  handle returning, switching and closing without stale hand-offs.
- File writes respect the read-size limit and deletes are durable. Shortcut
  key labels, network counters, weather updates and Steam metadata lookups are
  more reliable.
- Invalid saved schedule times are rejected instead of overflowing during
  migration or reaching the schedule dial.
- Information overlays disable covered controls for keyboard and accessibility
  interaction. Schedule colors use the shared safe color-registration path.
- Saved Steam sessions can be removed even when the Steam app has no local accounts.
- Schedule dragging preserves all-day intervals, short gaps stay editable and
  minute-sized sections stay inside their ranges. Repeated shuffle wallpapers
  keep distinct cards, and the deck count matches the available next picks.
- Pro: invalid scene object IDs, script slots and particle numbers are rejected
  before they can crash or corrupt rendering state.

## [0.9.1] — 2026-10-23

### Changed

- Pro: scenes with dynamic text and scripts use less CPU per frame.
- Pro: a cancelled scene load stops before it builds the renderer.
- The video texture cache stays under its 2 GiB cap during long sessions,
  not only at launch.
- Each display's name row shows the panel's native resolution, not the scaled
  "looks like" size.
- The Shortcuts page shows a global shortcut that macOS refused, and names keys
  by the active keyboard layout. Restoring a default that another action
  already uses is refused.
- The library import toast lists each item that failed and why. A later success
  toast no longer pushes an open failure off screen.

### Fixed

- Pro: out-of-range sizes, ids, particle counts and script numbers in a scene
  make it fail to load instead of crashing the app.
- Pro: a scene that fails while it plays keeps showing its error, and a slow
  scene teardown no longer delays the next scene.
- macOS 26 and later: a scene that waits its turn to load in System Settings ›
  Wallpaper is no longer stopped as stalled.
- A display cleared on the System Wallpaper page stays empty after a restart
  instead of falling back to a library item.
- Playlists and schedules check their next pick again after queue edits and
  time zone changes.
- Settings reset and saves that fail to reach the disk now show as failed.
- Monitor CPU and network readings no longer jump when a counter wraps.

## [0.9.0] — 2026-10-23

### Added

- Pro: Wallpaper Engine scenes use the new renderer everywhere, including scene
  recording and live macOS wallpapers.
- Pro: scripted layers, model data, puppet animation, text and particles play
  in more scenes.
- The System Wallpaper page shows the state of each display and marks old
  copies, which you can remove in one step.
- The hovered display on the home page has a **Clear Wallpaper** button.

### Changed

- Pro: scene shaders compile in a separate helper; repeated loads share shader
  and planning work. The Metal shader converter is 4.0.3.
- Pro: scene-load and GPU errors are clearer; a failed switch keeps the current
  wallpaper.
- Pro: SteamCMD first-launch setup and diagnostics are improved.
- Page switches, detail views, filters and toasts animate, and follow Reduce
  Motion.
- Workshop previews start from the cached poster.
- The System Wallpaper page no longer imports videos straight from Finder.

### Removed

- Pro: the old scene renderer and its particle loading path.

### Fixed

- 0.8.9 and earlier no longer open because their signing certificate was
  revoked; this version is signed with a valid certificate.
- Pro: bad shader or texture cache data, oversized text and oversized render
  targets are rejected before they can crash.
- Pro: video textures that a script turns on later now play.
- The macOS wallpaper tile honours Low Power Mode and retries scenes that timed
  out while loading.
- A video that resumes soon after a pause keeps its decoder.

## [0.8.9] — 2026-10-18

### Added

- Settings › General and Settings › About gain an **Update channel** picker:
  Stable, or Beta for test builds. Beta builds use `X.Y.ZbN` versions and a
  separate Sparkle channel.
- macOS 26 and later: System Settings › Wallpaper shows one "Selected
  Wallpaper" tile that follows the wallpaper each display runs in Loomscreen
  ([#149](https://github.com/Paradox07127/macos-wallpaperengine/pull/149), thanks @Aleem2Z).
- Pro: on macOS 26 and later, that tile plays Wallpaper Engine scenes live
  ([#149](https://github.com/Paradox07127/macos-wallpaperengine/pull/149), thanks @Aleem2Z).
- Performance & Battery gains **Pause when an app window is visible**, which
  pauses only the display that has an app window on it ([#147](https://github.com/Paradox07127/macos-wallpaperengine/pull/147), thanks @Aleem2Z).

### Changed

- The video frame kept as the macOS wallpaper refreshes every minute while the
  Mac is unlocked and the wallpaper plays, so the lock screen shows a recent
  frame ([#148](https://github.com/Paradox07127/macos-wallpaperengine/pull/148), thanks @Aleem2Z).
- Changing the volume or muting no longer re-captures the display thumbnail.

### Fixed

- The menu bar volume reads 0% for a muted wallpaper and for web pages from
  untrusted sites, which always play muted.
- Removing a display's wallpaper clears its thumbnail at the top of the display
  page at once.

## [0.8.8] — 2026-10-12

### Added

- Pro: scenes that declare Wallpaper Engine user shortcuts get one row per
  shortcut in their settings. A row binds a website, an Apple Shortcut with
  optional input text, a file, a folder, or an app with optional launch
  arguments. **Test** runs the binding.
- Pro: clicks on the desktop, desktop icons included, reach the scene while the
  wallpaper stays click-through, so a scene's buttons can run their shortcuts.
- Pro: shortcut icon slots in a scene show the icon of the bound item.
- Pro: SceneScript gains `thisScene.getLayerByID`, `getEffect` with effect
  visibility and material properties, and more `IAnimation` properties.
  Keyframed layer scale and angles animate.

### Changed

- Pro: scene Interaction is on by default, and existing setups turn it on once.
  Only a scene's clickable objects take clicks; the rest of the desktop works as
  usual, so turning Interaction on no longer asks for confirmation.
- Pro: with Interaction off, desktop clicks no longer reach the scene.
- Pro: the Workshop downloads sheet says what blocks downloads and offers
  **Connect Steam**. A subscription check that lacks Steam library access
  offers **Choose folder**.

### Fixed

- Pro: scenes whose image shaders use the layer color no longer render black.
- Pro: object brightness, particle tint blending, particle alpha above 1 and
  color change without a color initializer match Wallpaper Engine.
- Pro: image layers no longer treat their normal map as an alpha mask, and
  emissive overbright only applies with lighting or reflection.
- Pro: outline effects and shaders that test undefined combos compile again.

## [0.8.7] — 2026-10-11

### Added

- Settings › Advanced adds **Share anonymous hardware info**, off by default.

### Fixed

- Paused video wallpapers keep their color adjustments and wide-gamut colors
  after they hibernate in the background.
- Choosing a Workshop scene or applying a scheme to a paused display starts it
  playing, the same as picking from the library.
- Wallpaper setups saved for disconnected displays are kept when one of them
  points to a missing file.
- Local web wallpapers whose file names contain `%` escapes load the right file.
- Pro: importing a package that contains a named pipe or other special file no
  longer hangs.

## [0.8.6] — 2026-10-10

### Changed

- Pro: static scenes stop drawing frames while nothing changes. Hidden
  particles, failed scripts and unused click capture no longer keep the render
  loop running.
- Pro: scenes that span several displays present each frame once, and
  diagnostics poll less and keep a bounded event log.
- The Edit Desk home page releases its memory when the window closes and no
  longer redraws on every gesture frame.
- The Monitor log cursor store keeps at most 512 entries and saves every
  30 seconds instead of on every change.
- Library shuffle opens a Workshop scene only when its turn comes.

### Fixed

- Deleting the scene a display is showing moves to the display's playlist, or
  clears the display when the playlist has nothing else. Edits to a spanned
  scene are kept in the schedule.
- Pro: scenes stored on an external drive reload when the drive mounts.
- Pro: a static scene redraws when a texture finishes loading, instead of
  keeping the placeholder.
- Pro: scene scripts with only timers tick, event handlers keep `frametime`,
  and static init runs with `Vec3`. A script that fails in its update no longer
  blocks click, media and property handlers.
- Pro: scene scripts get the right parent from `getParent` and include their own
  layer when composing `getTransformMatrix`.
- Preset, volume and color-space changes apply right away; resetting a video
  restores the default color space.
- Web wallpapers retry after their content process crashes, and thumbnails of
  network-isolated web wallpapers stay offline.
- Pro: Workshop downloads report when Steam has no connection.

## [0.8.5] — 2026-10-08

### Added

- Pro: a Downloads sheet tracks Workshop downloads with progress, speed and
  stalls. Downloads can be cancelled, and failed downloads stay listed after a
  restart so they can be retried
  ([#145](https://github.com/Paradox07127/macos-wallpaperengine/pull/145), thanks @Aleem2Z).
- The weather layer works on a display without a wallpaper and stays when the
  wallpaper is cleared. Weather settings now live with the display's overlays,
  so schemes no longer change them; older settings and backups move over once.
- Lite: importing a Pro backup keeps its scene displays, and the summary counts
  the displays Lite cannot run.
- The System Wallpaper panel flags an extension copy that is out of date, and
  bug reports list the extension processes.

### Changed

- Playback actions use one set of short names (Pause, Play, Previous, Next) in
  the menu bar, the display page and VoiceOver.
- The display inspector gets narrower in narrow windows.
- Pro: Workshop tags and resolution labels use Wallpaper Engine's Chinese
  wording, and multi-display and portrait resolution tags are translated.
- Pro: Download and apply shows one notice instead of two.
- Pro: the Workshop page rescans downloads less often and reuses bookmarks it
  created, which puts less load on the macOS bookmark service.
- Automation queue rows use friendly titles, show the folder of local videos,
  and keep the previewed row selected.

### Fixed

- Pro: perspective and X/Y-tilted composition layers render in place instead of
  covering the screen.
- Pro: shader inputs, cursor ripples, flipped layers and text, and puppet layers
  render correctly
  ([#146](https://github.com/Paradox07127/macos-wallpaperengine/pull/146), thanks @Aleem2Z).
- Pro: scene scripts get `canvasSize` as a vector, get copies from transform
  getters, and handle missing layers in `createLayer` and `getLayer`.
- Pro: applying an installed Workshop item straight to a display cancels the
  apply that its update download queued for another display.
- Pro: a waiting apply keeps its status, refreshed approvals retry, and
  download failure reasons are translated.
- Transitions across several displays use the displays' current positions.
- The music visualizer stops capturing audio when Reduce Motion is on.
- The CPU gauge legend fits its column in every language, and the ring height
  follows the board's type scale.

## [0.8.4] — 2026-10-06

### Added

- Pro: Chinese wallpaper names, descriptions, controls and Workshop preset
  names can be machine-translated into the app language. Settings has a
  Translate wallpaper text switch and a language pack download row
  ([#141](https://github.com/Paradox07127/macos-wallpaperengine/pull/141), thanks @Aleem2Z).
- Pro: a Workshop item that is downloading shows how many bytes have arrived.
- Pro: subscription downloads can be selected and cancelled, and batch
  downloads run one at a time.
- A wallpaper that fails to load lists the missing files and runs a self-check
  that names the likely cause.
- Settings has an Appearance page for the window and library appearance rows.
- Pressing a display that already shows the wallpaper in the detail sheet
  opens that display's page.

### Changed

- The Storage page shows both rings with a full-name legend, lists every
  location with its path and actions, and can clear preview, shader, audio and
  web caches.
- Pro: library entries whose Workshop items Steam deleted are removed after
  each SteamCMD run.
- Pro: scene diagnostic reports keep earlier scenes after a switch and have a
  Copy All Scenes button. Exported reports hide IDs, paths and credentials
  ([#144](https://github.com/Paradox07127/macos-wallpaperengine/pull/144), thanks @Aleem2Z).

### Fixed

- Pro: scene scripts receive cursor input again, and parallax, cursor regions
  and audio-driven particle rates work again ([#142](https://github.com/Paradox07127/macos-wallpaperengine/pull/142), thanks @Aleem2Z).
- Pro: clock highlights no longer turn white, and transparent layers no longer
  get darker from double alpha.
- Pro: 3D models keep their own material per mesh, translucent parts stay
  blended, and padded textures no longer show seams.
- Pro: lights under text and top-level particles, sprite UVs and text effects
  render closer to Windows ([#143](https://github.com/Paradox07127/macos-wallpaperengine/pull/143), thanks @Aleem2Z).
- Pro: textures with conditional variants load and show their base image
  ([#143](https://github.com/Paradox07127/macos-wallpaperengine/pull/143), thanks @Aleem2Z).
- Pro: Sync subscribed wallpapers no longer reports every subscription as
  missing.
- Pro: removing Steam-deleted items no longer touches items that are
  downloading, moved, or in a renamed Steam library.
- A wallpaper applied while displays connect or disconnect is no longer lost.
- A paused video keeps its seek position.
- Clearing caches skips files that are still in use.
- The title-bar double-click setting is honored.

## [0.8.3] — 2026-10-04

### Added

- The Wallpaper Automation sheet has an Explain This Page guide.

### Changed

- Pro: Sync subscribed wallpapers reads the subscription list Steam keeps for
  the account, so subscription changes made on Steam reach the library.
- Pro: scenes with many particles use less CPU.

### Fixed

- Pro: Workshop items whose file names contain ".." download and import, and a
  failed import shows the real reason.
- Pro: a Steam library that lost its access grant is reported instead of
  showing an empty Workshop, and the library is scanned at launch and right
  after it is chosen again.
- Pro: a scene script that never finishes no longer freezes the app when
  Multithreaded rendering is off.
- Pro: linked scene timelines move together, and animations that start paused
  stay paused until a script plays them.
- Pro: origin animations on some axes only play, and transform scripts can
  show, hide or fade other layers.
- Pro: god-ray effects no longer show a small copy of the scene through
  transparent areas.
- Pro: puppet characters whose intro animation plays once settle into their
  normal pose instead of keeping part of the intro.

## [0.8.2] — 2026-10-03

### Added

- Wallpaper transitions: Ripple, Bokeh, Crystal, Blinds and Stardust distort
  the old wallpaper into the new one when a display switches, and a Loom Line,
  Frame Unfold or Daybreak opening plays when launch restores each display.
  Web wallpapers fall back to a crossfade.
- Displays switched by one action start their transitions together.
- The Wallpaper Automation sheet replaces Playlist & Schedule, with Playlist,
  Daily Schedule on a 24-hour dial, and Library Shuffle. Skipped wallpapers
  show why they were skipped.
- A manual pause holds through property edits, rotation, replugging the
  display and relaunch. Backups do not carry it.
- Pro: a Workshop item is kept once in the library. At launch the Steam copy
  supersedes a local copy, a manual download asks before replacing one, and
  importing the same Workshop id from another folder is refused.

### Changed

- Video and web wallpapers on an external drive keep their setup while the
  drive is ejected and reload when it mounts. Automation skips them meanwhile.
- Rotation countdowns freeze while you are away, and restart when you pick a
  wallpaper, apply a scheme or apply a Workshop item by hand.
- Web wallpapers pause on serious thermal pressure, like video.
- Pro: spanned scenes relayout when a display joins or leaves, and span
  settings reach displays that are disconnected.
- Pro: authored vertex shaders, camera intro timelines, WPE text layout,
  `general.clearcolor`, per-submesh model textures and the effect swap command
  now run as they do on Windows.

### Fixed

- Picking a new wallpaper for a paused display no longer resumes the old one
  if the new one fails to load.
- Switching a spanned display to video or web takes it out of the span, and a
  scheme no longer joins a live span when applied.
- Schedule dial edges can no longer collapse or wrap a slot, every slot is
  reachable with VoiceOver, and the dial clock keeps moving.
- Turning off "visible in screen capture" also hides transitions in progress.
- Pro: hover and click hits follow the scene camera, and scripts on particles
  and text target the right layer when names collide.
- Pro: scripts that set only loop or rate on a video now play it.
- Pro: album covers in media scenes are no longer too dark.
- Pro: scripts that create and destroy layers repeatedly no longer fail the
  scene, and paused event emitters keep their children.
- Pro: malformed shaders, textures, particle values and script numbers no
  longer crash or hang the app.
- The keypad Enter key has its own label in Shortcuts.

## [0.8.1] — 2026-09-30

### Added

- Wallpaper Library entries can be marked with a yellow bookmark, and the
  Bookmarks filter lists only the marked ones.
- Pro: a pink heart likes a Workshop item to download later, and the Liked
  toggle in the Workshop filter bar lists only your likes.

### Changed

- The welcome tour is a set of dismissible spotlight guides with one step
  counter, covering display setup, overlays, basic settings and Steam setup.
- The Saved page is now Schemes and lists saved display setups only; its
  Bookmarks tab is replaced by the Wallpaper Library's Bookmarks filter.
- Pro: the Steam account menu on the Workshop page is a glass capsule.

### Fixed

- Pro: unliking a Workshop item (formerly removing its bookmark) no longer
  deletes its saved scenes from the Wallpaper Library.
- Pro: scene layers attached to another layer keep their offset through
  scripted transforms and child layers, and Gaussian blurs and multiply
  blending over transparent areas render correctly again.
- Pro: effect histories no longer leak between layers, and scenes that
  declare the same history buffer twice load.
- Redacting private details from very long log lines no longer slows down
  bug reports.
- Pro: scene layers without an authored parallax depth move with the pointer
  as they do on Windows, a group moves by its outermost parent's depth, and
  parallax follows parents that scripts move.
- Pro: cursor-following iris and depth-parallax effects line up with their
  layer again.
- Pro: shaders that build a matrix from one of another size compile, and
  vertical Gaussian blurs no longer blur sideways.
- Pro: layers attached to a puppet bone inside a group follow the bone.
- A welcome tour finished in 0.8.0 stays finished after the update.
- Opening a page guide or Steam setup closes an item detail left open
  underneath, so shortcuts no longer act on the hidden item.
- The bookmark popover's name field follows the display's current wallpaper.
- Clearing the System Wallpaper library during a multi-file add stops the
  remaining files from being added.
- Unreadable saved bookmarks are reported, with a Reset that discards only
  that file.

## [0.8.0] — 2026-09-28

### Added

- Redesigned management window. Overview, Wallpaper Library, Saved, System
  Wallpaper, Workshop and Settings share one layout on a frosted window
  background, with Liquid Glass controls and capsules.
- Overview shows your wallpapers on a 3D shelf (facing-in by default; fan and
  focus-row styles; half-open or hidden). Cards fly into the library grid,
  Finder files dropped on the shelf join the library, and a library card can
  be dragged straight onto a display.
- Hovering a shelf, grid or Workshop card plays its GIF preview; a
  now-playing capsule marks what each display is running.
- Library and Workshop items open in one shared detail modal that shows the
  preview at its source size, flags low-resolution previews and lists the
  wallpaper's facts, including a web page's source and sharing.
- Wallpaper transitions: crossfade (default), Meteor, Ink Bloom, Light Leak,
  Aurora Curtain, Light Weave, random or none, under Settings → General.
  With Reduce Motion on, animated transitions become a short crossfade.
- Overlay editor: a top strip with Layers and Effect Layer panels and a
  preview mode, an Add Widget drawer, drag-to-place tiles, per-widget hiding,
  a corner remove button, and swiping between displays.
- Saved shows Bookmarks and Schemes side by side. Pro: Workshop items can be
  bookmarked before downloading, and Workshop bookmarks travel in `.lwconfig`
  ([#138](https://github.com/Paradox07127/macos-wallpaperengine/pull/138), thanks @wscn04).
- Daily Schedule gets preset slots and an editable timeline; the library can
  filter by unsupported items and storage kind, and search by Workshop ID and
  type name.
- The playlist queue shows thumbnails, video details and the playing row.
- The status capsule shows memory, RAM scope and battery, says what raised
  the load, and warns on real memory pressure instead of occupancy.
- Settings search lands on the matched row; Edit → Undo and Redo act on the
  window's own undo stack; Option-click applies a library card.
- Pro: Workshop browsing keeps its search, filters and results across
  navigation ([#139](https://github.com/Paradox07127/macos-wallpaperengine/pull/139), thanks @wscn04).

### Changed

- The pre-redesign settings window, its pages and the old onboarding flow are
  gone; the redesigned window is the only interface.
- Audio capture runs only while something uses it; after a failure it waits
  for an explicit retry.
- Weather needs explicit location consent, which the status badge can grant
  directly, and stops with the global render switch.
- Web wallpapers are denied camera, microphone and geolocation access.
- Desktop images are read without the Screen Recording permission.
- Simplified Chinese, Traditional Chinese, Japanese and Spanish terms and
  punctuation are unified across the app.

### Fixed

- Clicks on empty areas of an interactive overlay widget pass through to the
  desktop.
- Retry reapplies the wallpaper that failed, and the menu bar play key
  follows what you asked for.
- Cancelling a download no longer interrupts a running apply.
- Scene edits made just before a display's identity changed are rejected
  instead of landing on the wrong display; resetting a scene records its undo
  only after the reset is saved.
- Two scheme confirmations always showed English; counts use proper singular
  forms in English and Spanish.
- Settings search no longer shows the system's autocompletion.
- Pro: Workshop size backfill and delete markers target the item's own Steam
  folder; items imported from Steam's folder keep their ID and are recognised
  as in use.
- Pro: a busy or silent Steam connector reports "didn't respond" instead of
  blaming SteamCMD.

### Removed

- The ineffective wallpaper type badge controls and the system wallpaper
  background from empty display setup.

## [0.7.1] — 2026-09-18

### Added

- Settings → System Wallpaper (macOS 26): playback scope, the loaded
  extension's status and path, registration inspection and repair, Restart
  Wallpaper Service, and optional automatic recovery of a stalled extension
  connection. Both SKUs embed a small unsandboxed helper,
  `WallpaperMaintenance.xpc`, that runs `lsregister` and restarts
  WallpaperAgent for the current user only; it accepts connections from its
  own host app alone.
- Settings → Overlays: widget tint, opacity, Liquid Glass and the temperature
  unit, shared by every overlay panel; the per-display parts of a board stay
  in its inspector.
- The Settings sidebar is grouped into Setup, Playback, Content, Data and
  Support; Audio Response and Weather merge into Integrations, and every
  section header is a search anchor.
- Pro: `.mdl` section versions are decoded from a feature table (MDLV0004–0023,
  MDLS0001–0004 and MDLA0001–0006 sampled) instead of allowlists, and MDMP
  morph records are walked; the parse audit reports any byte the ladder
  cannot explain.

### Changed

- The System Wallpaper library uses the shared search, grid and status
  components; only its toolbar keeps the native wallpaper settings entry, and
  the maintenance notices, playback scope and bulk removal moved to Settings.
- The system wallpaper extension reports a video that failed to play (no
  video track, decoder failure, or no frame within 5 s) in its heartbeat; the
  app shows it as a failure and the extension retries the choice on the next
  system update.
- The app watches the shared heartbeat directory and polls it every 30 s, so
  the extension's status updates live and a stopped extension process is
  detected; a different installed copy providing the wallpaper is reported as
  information, not as a failure.
- A system wallpaper extension whose bundle was replaced no longer exits on
  its own while serving; stale copies are cleaned up from Settings → System
  Wallpaper instead.
- Failure details, diagnostic logs and the Workshop privacy notice open as
  in-window overlays instead of sheets.
- Loomscreen's own windows count toward the full-screen and occlusion pause
  like any other app's.
- Pro: a puppet is no longer refused by its MDLV generation; the assembly
  path is chosen from the model's data.

### Fixed

- Pro: text layers and their opaque backgrounds applied the authored sRGB
  colour straight to a linear target, so text rendered far lighter than an
  image layer with the same colour, and the glyph pass squared its alpha into
  the intermediate target, which washed out thin glyphs.
- Pro: the pointer, clicks and script pointer events were not mapped from the
  drawable into the scene's own space when the display's aspect ratio
  differed from the scene's, so follow-cursor effects were offset on non-16:9
  displays; a pointer on a letterbox margin now counts as outside the scene.
- Pro: MDLV0013 puppets were refused and their MDLA0001 animations dropped.

### Removed

- The multica review tooling and the UI probe tools under `tools/` left the
  repository.

## [0.7.0] — 2026-09-17

### Added

- Custom frame rate: any target from 1 FPS up to the display's refresh rate,
  per display and as a display default, set with a slider or a number field.
  A target above a display's refresh rate is kept for the displays that can
  reach it.
- Saved wallpapers and schemes carry a real cover: the frame that was on
  screen when they were saved.
- A scene's detail page reopens on its last live frame instead of the static
  poster, and can recapture it on demand.
- Pro: HDR output for Wallpaper Engine scenes on EDR displays, off by default
  under Settings → Performance.

### Changed

- Pro: consecutive solid scene layers share one render encoder, redundant
  first-frame clears and full-frame passthrough copies are elided, and
  derived uniforms are packed directly into SIMD slots.
- Pro: scene scripts, animated textures and background decodes are bounded
  per scene and reclaimed when the scene is retired.
- Library pages lay out in fixed-width columns packed from the leading edge,
  so a card keeps its place while the window widens.
- The Workshop detail header fits the inspector's width, and the scene preset
  bar is a single row with a pull-down menu.
- Web wallpapers receive their Wallpaper Engine properties once the page is
  ready, and the audio visualizer is bridged to the system loopback.
- Quitting signals a SteamCMD child that is still running, including one
  started by a probe or a login, instead of leaving it to launchd.
- A full-screen window that stops at the notch's safe area counts as full
  screen rather than as an ordinary occluding window.

### Fixed

- A bookmark saved while a Workshop scene was playing inherited that scene's
  origin, so removing the scene deleted the bookmark too.
- Web: a page answering 4xx was offered Retry after its error document
  finished loading, and a local project with no index page was classified
  as a generic load failure.
- Pro: perspective sprite particles in 3D scenes were drawn as orthographic
  quads once the CPU depth scale was moved to the GPU path.
- Pro: rain simulation and pulse rendering are aligned with Wallpaper Engine.
- Gallery tiles flashed when they scrolled back into view.
- A low target frame rate simulated particles at a fraction of real time.
- The frame-rate control on a 60 Hz display highlighted and rewrote a 120 FPS
  target saved for a faster display.

## [0.6.7] — 2026-09-08

### Added

- Nixie clock overlay: a per-display tube clock that sits on the desktop or
  above windows, moved and resized by dragging it on the preview. 24- or
  12-hour, an optional leading zero, blinking separators, and opacity.
- System Overview tile for the Monitor board: CPU, memory, network and disk
  rates and the power source in one widget.
- A wallpaper that fails to load now says so on the display's page — what
  failed, at which stage, and why — with Retry, the failure details, Open in
  Workshop and a prefilled problem report. The desktop keeps the wallpaper it
  had, and the card names it.
- Workshop detail sheet lists the items a wallpaper requires, each loaded and
  openable on its own, with Mature covers hidden until revealed.
- Settings → Workshop: a default sort and time frame for Browse, blurring
  Mature covers until they are clicked, and hiding items already in the
  library.

### Changed

- Browsing the Workshop without an API key reads Steam's own browse page
  instead of paging the search API: one request per page, with creator names
  and a real page count. Keyed queries gained tag groups and search-field
  targeting, and fall back to the keyless path by themselves when Valve
  rejects the key.
- Maturity defaults to Everyone, the way the signed-out Steam page browses.
- Workshop requests retry transport failures and 429/5xx up to three times
  behind a per-host cooldown; a rate limit that would outlast 15 seconds is
  reported with the remaining wait instead of being slept through, and 401/403
  come straight back, because retrying those does not help.
- Process and agent-session tiles show each process's app icon, and the agent
  tile lays out its large size for the extra room.

### Fixed

- Board edit chrome was unreadable in the inspector preview: the board lays out
  at the display's point size and is then drawn down, so a 36pt control bar
  landed about 7 points tall. Chrome now undoes that shrink; widget tiles still
  shrink with the board.
- The log sheet kept its first colourised text when the log grew while the
  sheet was open, and the HTML preview's expanded badge announced itself as a
  button to VoiceOver without being activatable.
- Pro: trail particles stretched along world velocity rather than the object's
  own, so rotated or scaled emitters — rain among them — pointed their trails
  the wrong way.
- Pro: an object's `instanceoverride.alpha` script never reached its particles,
  and animated textures were loaded in the wrong colour space.

## [0.6.6] — 2026-09-06

### Added

- Weather tile for the Monitor board: the local sky as a picture — a gradient
  for the condition and the hour, clouds, rain or snow leaning with the real
  wind, fog, stars, the odd lightning strike — with one caption naming the
  condition and the place.
- Steam Workshop subscriptions sync: signing in pulls the account's subscribed
  items so they can be downloaded from Loomscreen without opening Steam.
- Settings → Workshop: "Show presets as wallpapers", off by default. Presets
  restyle another wallpaper rather than being one; Browse now leaves them out
  unless this is on, using the `Preset` category tag Steam already carries.
- Wave audio effect for the Now Playing layer, which is placed by dragging on
  the preview canvas and lands where it was dropped — clamped into the safe
  area exactly as the desktop draws it.

### Changed

- Particles no longer need a wallpaper session: a display set to draw rain or
  snow does so over the macOS wallpaper too. They honour Reduce Motion, and so
  does the Monitor board — live, not only when it was built.
- The frame-rate cap is stored as a target rate rather than a divisor of the
  display's refresh rate. On a 240 Hz panel the old divisors were 240/120/80/60,
  so 30 was unreachable and the cheapest option still cost 60. Saved settings
  migrate; the same rate on a 60 Hz panel no longer rewrites "match display"
  into a fixed 60.
- Workshop browse filters: a genre selection means "any of these" — a wallpaper
  tagged Anime and Landscape stays when you pick Anime — and tag- or
  creator-scoped browsing keeps the maturity, type and resolution filters you
  set. The first page arrives before creator names are looked up, the grid
  stays up while filters change, and a browse without an API key is cached
  like one with it.
- SteamCMD gets a private Steam session per account and downloads straight
  into the library; deleting an item takes the same lock a download holds, and
  a download is imported only after its folder is re-checked to lie inside the
  authorised library.
- Monitor readings that are unavailable — the first tick after a tile is
  placed, a failed sample — show "—" instead of a confident zero, in the peaks
  and in the current rates alike. Chart windows are cut by wall clock, so a
  pause leaves a gap rather than compressing the curve.

### Fixed

- The particle layer ignored "Show wallpaper in screen capture" and stayed on
  the display it belonged to after that display was unplugged — macOS moved
  its window onto a remaining screen.
- Meteors suspended mid-flight were never removed once the flight ended: the
  removal ran on the wall clock while the flight ran on the layer's, which
  pauses. Removal now rides the animation itself.
- A Weather tile placed after startup drew no sky: the board it landed on had
  been built before the weather service existed.
- The web wallpaper's address bar accepted any text as a page — "foo" and
  Return set the desktop to a page reading "foo".
- Audio-reactive Workshop effects whose audio uniforms live only in the vertex
  shader (`effects/shake`, scene 2370927443) did nothing: the fragment-only
  transpiler never saw the declarations and the response collapsed to zero.
  Those declarations are now supplied, and the fallback leaves a diagnostic
  marker in the generated shader (#133).
- An `.mdl` index past its vertex table went to the GPU as written and read
  beyond the buffer; zero or NaN normals produced NaN lighting. Both are
  rejected or replaced at parse time. An audio `RESOLUTION` the spectrum
  arrays do not come in no longer reads past them.
- The Workshop connector's profile cleanups re-resolved a path they had just
  checked for symlinks; they now unlink relative to a pinned directory
  descriptor and treat only "already gone" as success. A sign-in whose `+quit`
  took more than three seconds to flush its session was reported as failed.
- The Monitor board and the Now Playing layer localised their titles in the
  system language while the labels beside them followed the app language.

## [0.6.5] — 2026-09-04

### Added

- Spanish. Loomscreen ships in five languages now, and the language menu lists
  each one in its own script instead of translating the names — picking 简体中文
  no longer rewrites "English" into 英语.
- Steam Workshop tag names are shown in the interface language: genre, type,
  maturity and feature tags, on cards, filter chips and both inspectors. Steam
  does not translate them and matches on the English form, so the English tag
  still goes on the wire and results are unchanged.
- Download is on a browse card's context menu. Until now the only way to start
  one was to open the detail panel first.
- Each wallpaper library opens on a first-run page of its own — one tint per
  library, and a short account of what that library holds.

### Changed

- A browse card's menu carries only browse actions. Copy link and Copy ID moved
  to the detail panel beside Download, where two of the three already were.
- Grid cards stop building the glass badge container when both badge preferences
  are off. The `if`s used to sit inside it, so every card still built the
  container, its stack and the padding around an empty stack — 10.4% of a card's
  construct-and-layout cost, paid on every scroll-in for nothing on screen.
- Turning a display's overlay off now also stops the hourly weather fetch. Only
  the weather toggle used to, so a display drawing no weather kept polling.
- The System Wallpaper toolbar lets macOS space its two buttons rather than
  holding them in a stack of its own, and the System Settings link no longer
  wears the gear this window already uses for Loomscreen's preferences.

### Fixed

- Global hot keys registered without reporting an error and then never fired.
  They were installed on the application event target, which an accessory app
  never sees; delivery goes through the dispatcher target and a file-level C
  handler now.
- Opening Settings from the menu bar on a multi-display Mac landed on "no
  display selected" — the fallback only ran when exactly one display was
  attached. It now falls back to the primary display, and recovers the same way
  when the remembered display is unplugged.
- A System Wallpaper extension left behind by an earlier install could report
  the installed one as incompatible and pause the whole page. A heartbeat is
  now believed only when it carries the stamp of the extension this build
  ships.
- Video textures and inspector previews no longer offer themselves as an
  AirPlay route. Muting a player and disabling its tracks does not rule the
  route out — it is a property of the player, not of what it outputs.

## [0.6.4] — 2026-09-03

### Added

- Settings ▸ Advanced gains **Reset All Settings**. Clearing the store is only
  half a reset, so it also drops the display caches and rebuilds every running
  wallpaper session.
- The scene inspector says so when a scene publishes no properties, instead of
  showing a blank column that looks like it is still loading.

### Changed

- The frame-rate cap is expressed as a divisor of the display's refresh rate —
  full, half, third or quarter — because the display link only wakes on a vsync
  multiple: on a 60 Hz panel a "24 FPS" request actually ran at 30 and saved
  nothing, and a 144 Hz panel had nothing between 60 and uncapped. Video divides
  the lower of the panel and the source, so a 30 fps file no longer gets four
  steps that all sit above it. Existing settings migrate on load.
- Failures name their cause wherever one was already known: a blocked network
  read no longer reports "unrecognized response", a wallpaper that stopped no
  longer shows the bare word "Error", and a rejected API key no longer claims it
  was stored.
- The browse placeholder is one square with the title over its bottom edge, the
  same shape as a real result, so arriving results no longer reflow the grid.
  The recent-projects actions moved up into the display header.
- Every silent wallpaper rejection now records why it was dropped — the
  still-current checks, both prepare/commit discard paths, and span grouping.

### Fixed

- A display whose overlay board could not be read came back wearing a default
  layout the user never chose. The corrupt entry is dropped instead. Schemes
  keep their own tolerance so one bad record cannot take the whole archive down.
- Cursor events for a scene are delivered as one batch, so a cursor-up no longer
  swallowed the click that went with it.
- A timer-only layer script returned a hardcoded "visible" instead of its real
  output, and video commands written from a timer callback did not survive the
  tick.
- A cancelled lyrics lookup was recorded as a miss in both cache layers.
- Test runs left one preferences file per suite behind in the container — 5597
  of them at the last count — because the suites were named by UUID.

## [0.6.3] — 2026-09-02

### Added

- Schemes: a display's whole setup — wallpaper, both overlay layers and every
  setting — is saved with its identity stripped and applied to any display.
  Bookmarks go back to being a favourite wallpaper; applying one no longer
  touches the target's settings.
- Web wallpapers can be placed by hand on the preview: with Transform switched
  on, drag, pinch and rotate move the page's scale, offset and rotation.
- A wallpaper change crossfades over the incoming window instead of cutting,
  and the monitor overlay animates when shown or hidden. Fades are skipped
  where the window is going away with its display.
- An eighth global shortcut opens the settings window, default ⌃⇧,.

### Changed

- The detail page is rebuilt around the preview: name, playback, scale and
  frame-rate controls sit on its edges, and the inspector keeps only what the
  preview cannot show (span-all-displays, the scene's authored properties).
- Library pages drop their in-page header: identity goes to the toolbar and
  search sits in the flow under it. Bookmarks and Schemes share one page
  behind a capsule; tile size is a global setting.
- Scene pages show only the badges that differ between scenes, and the preset
  block has a permanent save button.
- GLSL preprocessing is memoized per shader instead of per pass, so a scene no
  longer re-derives the same shader dozens of times while loading. The
  "unlimited" frame rate is pinned to the display's own refresh ceiling.
- Same-role controls converge on one component each (circular icon buttons,
  search fields, cards), enforced by lint rules rather than review.

### Fixed

- "Remind Me Later" in the update dialog reported the app as up to date and
  dropped the menu bar Update button; availability now comes from the updater,
  not from the dialog closing.
- After an in-place update the previous version's system-wallpaper extension
  kept running and was reported as "in use". The extension retires itself when
  its bundle is gone, and the app ignores keep-alive beats that do not carry
  the shipped build's stamp — including unstamped beats from a pre-0.6.3 copy.
- A display change during a crossfade dropped the fading session without
  closing it, leaving the outgoing wallpaper window in AppKit's window list.

## [0.6.2] — 2026-08-31

### Added

- Web wallpapers imported from the Workshop now run with the network cut off.
  They render as before, but cannot reach out: no fetch, no WebSocket, and the
  peer-connection constructors are removed, because a CSP has no say over
  WebRTC — a page under the isolation policy alone still gathered an ICE
  candidate from a public STUN server. It does not depend on finding a setting.
- Scene wallpapers respond to the cursor. Layers receive enter, leave, move and
  click, so a scene can put a song list or a button on the desktop.
- Settings search is indexed in the rendered language, not only in the English
  keys behind it, so the four supported languages all find a row by the words
  on screen.
- The inspector's resize handle takes arrow keys and exposes an adjustable
  action to VoiceOver.

### Changed

- Measuring the Steam library moved off the main thread, with each pass
  superseding the one before it, so Settings stays responsive while it counts.
- Floating cards honor Reduce Transparency with an opaque fallback and gain a
  border under Increase Contrast.
- A `.lwconfig` exported from either edition imports into the other; Lite still
  refuses to render what it cannot.
- The system-wallpaper extension keeps file paths out of its logs.
- HTML diagnostics are localized instead of English-only.
- `boxrandom` particle emitters interpolate between the authored bounds and
  apply `directions`, matching the reference engine. An emitter type the
  simulator does not implement now stays idle with a diagnostic rather than
  falling back to a sphere, which is what the reference does with it.
- Light objects keep their authored type instead of being flattened to point.
- Scene capability flags derive from typed parser output rather than matching
  words in diagnostic prose.

### Fixed

- An interrupted write could destroy the last good copy of the settings file:
  after recovering from the backup the damaged primary was rotated into the
  backup slot on the next write. The good generation is kept instead.
- A scene script that initialized its state in `applyUserProperties` computed
  its first frame from `undefined`, and the JS `Vec3` constructor laundered the
  resulting NaN into a real zero — the shipped symptom was text at zero scale.
- Hover hit-testing compared an authored Y-up origin against a Y-down pointer,
  so the top of a list highlighted the bottom entry.
- A click is attributed to the layer under the cursor when the button went
  down. Button edges were dispatched before the frame refreshed hover state, so
  moving onto a layer and clicking within one frame landed on the previous one.
- Album art reaches builtin image passes, which had kept the authored
  placeholder.
- Storage could report an empty wallpaper library: both trees shared one walk
  budget, so a large engine-assets folder starved the count beside it.

## [0.6.1] — 2026-08-30

### Added

- Weather effects read live conditions more faithfully: rain is rebuilt as
  streaks that lean with the wind, a Mist effect gives fog something to draw,
  and precipitation intensity now scales density. Each behavior has its own
  toggle on the display's weather card.
- Desktop overlays got liquid-glass cards, an Apple Music playhead with seek,
  and shared board history across displays.
- Onboarding was rebuilt around the real setup order, with appearance and
  widget styling steps.

### Changed

- "Apply to All Displays" for a weather overlay now copies the wind and
  intensity toggles too, matching what the confirmation promises.
- Switching the app language now reaches AppKit surfaces (file pickers, window
  titles) without a restart.
- Comment-heavy internals were compressed and dead code removed — about two
  thousand lines lighter with no behavior change.

### Fixed

- A malformed number, a junk array element, or a null animation track in a
  downloaded scene could crash the wallpaper agent at load, silently drop the
  valid parts around it, or drive one axis with another axis's animation. All
  parsing now saturates, keeps valid siblings, and holds track positions.
- The overlay master switch stops the Monitor and Now Playing panels again,
  and particles stay below app windows.
- A Now Playing overlay opened mid-song could draw transport controls that
  ignored clicks; a track ending under the pointer could leave the whole
  desktop swallowing clicks. The window's interactivity now follows the music.
- Skipping onboarding while a dropped folder was still importing no longer
  reopens the app on the display page after the import lands.
- Bug reports scrub wallpaper names before prefilling a GitHub issue: a local
  file's full path or a token in a Workshop title never leaves the machine.
- The system-wallpaper extension keeps a republish from dropping the old
  thumbnail and no longer reports success it didn't have.

## [0.6.0] — 2026-08-24

### Changed

- Updates are handled by Sparkle. The in-app dialog is gone; a scheduled check
  lights the menu bar button instead of interrupting a full-screen wallpaper,
  and the button opens Sparkle's own flow.
- Web wallpapers follow the frame-rate limit. It reached scene and video
  wallpapers only, so choosing 30 fps left `requestAnimationFrame` running at
  the display's rate.
- Less CPU per frame across scene wallpapers: uniforms, object matrices and
  render targets are now recomputed only when something actually changed.

### Fixed

- Critical memory pressure released scene resources alone. A video wallpaper
  held on to its player and decode pool, and a web wallpaper to its document,
  for the whole emergency.
- Turning off "Check for updates at launch" in 0.5.7 or earlier no longer comes
  back on. Sparkle keeps that choice under its own key and defaults to on, so
  the old setting is carried over once on first launch.
- The time-of-day tint kept the old hour's warmth after a time zone change.

## [0.5.7] — 2026-08-23

### Added

- "Show wallpaper in screenshots", in Settings → General. Off by default; turn
  it on to let screenshots, screen recording and screen sharing capture the
  wallpaper.
- The HTML security inspector now says why scripts are off, and names a loopback
  address as a local development server rather than an untrusted remote host.

### Changed

- Static frames no longer rebuild the render tree. Every layer and pass struct
  used to be copied each frame even when nothing was animating.

### Fixed

- An origin like `010.0.0.1` was judged private by its decimal spelling, but the
  resolver reads the leading zero as octal and dials the public 8.0.0.1. Private
  and loopback addresses are now decided the same way the connection is.
- An IPv6 origin lost its brackets when saved, so trusting one never persisted.
- A script that changed a layer's opacity froze that layer's color animation on
  its first frame.
- A pre-release left in the update cache could be offered to a stable install.

## [0.5.6] — 2026-08-22

### Added

- MetalFX upscaling, in Settings → General → Performance. A scene renders at
  0.75× or 0.5× of the display and MetalFX rebuilds the full image; heavy scenes
  measured 23–44% less GPU power. Off by default — on a light wallpaper it costs
  more than it saves.

### Changed

- Scenes start faster after a restart: the Metal shader translated from a scene's
  GLSL is now kept on disk instead of being retranslated every cold start.
- Video layers inside a scene decode at the display's pixel size instead of the
  file's, and how many decode at once is bounded by the Mac's memory.
- Less CPU per frame: render-target aliasing and uniform resolution are planned
  once at load rather than recomputed every frame.
- The Workshop grid no longer rebuilds every tile once a second, and previews
  decode off the main thread at tile size.
- Inspector sliders no longer write to disk, filters and the render session on
  every sample of a drag.
- Thumbnails in the Library, Workshop, history and system-wallpaper lists share
  one title band, so the same card looks the same everywhere.
- A row's title and subtitle no longer scroll on hover; long text truncates with
  the full string in the tooltip.
- The SteamCMD setup check remembers a passing result and re-probes only when the
  binary it approved has changed.

### Fixed

- Scrolling a scene's settings could stutter badly. A property authored in steps
  of 0.001 over a 0–300 range asked SwiftUI for 300,000 slider stops; the count is
  now capped where the cost stops growing.
- Turning MetalFX upscaling off mid-session left resources sized for the old
  resolution behind.
- A scene that failed to load left its partially built state in place.
- GIF previews kept decoding inside a collapsed inspector, and a dropped animated
  texture left its prefetch running.
- Log messages below the current level still built their strings.

## [0.5.5] — 2026-08-20

### Added

- A Now Playing layer for the desktop overlay: borderless artwork-and-type
  rendering of the current Spotify or Apple Music track in three styles
  (Poster, Vinyl, Aurora), with cover-derived accent colors, a progress line
  when the player reports one, and audio-reactive visuals when Audio Response
  is enabled. It listens to the players' own broadcasts and disappears entirely
  while nothing is playing.
- Music is its own overlay page, switched on and layered independently of the
  Monitor board, positioned by nine-point anchors or by dragging it in the
  preview, and customizable throughout: accent source and opacity, typography
  and alignment, which fields appear, artwork shape and size, and five
  audio-reactive effects (pulse, chromatic split, shake, particles, beat
  ripples) driven by real beat detection.
- Transport controls and a draggable progress bar on the Now Playing layer,
  appearing on hover. Controlling a player asks for macOS Automation access the
  first time; declining just leaves the buttons inert.
- Optional synced lyrics on the Now Playing layer, fetched from the public
  LRCLIB service. Spotify reports a playback position, so its lyrics follow the
  song line by line; Apple Music broadcasts no position, so its lyrics are shown
  from the top without a moving highlight.
- Every wallpaper type previews on one stage: video, web and scene now share the
  same centered, correctly proportioned card and the same control placement.
- Searching the Workshop keeps the sort you picked instead of forcing Relevance,
  and clearing the search returns to the sort you were on.
- Remove All in the System Wallpaper library, for taking every published copy
  back in one step.
- An opt-out for the launch-time update check, in Settings → General. It was
  always on before; the About page's manual check is unaffected.

### Fixed

- On a Mac with one display permanently asleep — a closed lid, a switched-off
  external panel — the away-detection safety net never engaged, so a dropped
  wake or unlock notification could still leave wallpapers suspended. Presence
  now clears as soon as any display is awake.
- Waking a scene twice in quick succession could cancel the load still in
  flight and strand the scene on its still frame until the next manual play.
- A manually paused video or web wallpaper released its resources about
  20 seconds later than a paused scene did. All three now release at the same
  five-minute mark.
- Scene videos stuttered at the loop point on the legacy playback path, and a
  silent audio track in a cached video delayed every loop.
- Republishing a system wallpaper that then failed left the old video replaced
  and the library inconsistent with the error it reported; the previous copy is
  now restored. A library index that exists but cannot be read is refused
  instead of being rewritten from scratch, and clearing the library no longer
  reports success when a file could not be deleted.
- With two displays on two system wallpapers, the second one could be treated as
  idle and offered for deletion while it was still on screen.
- Audio-strip scratch files left behind by a force-quit were invisible to the
  video cache's size accounting and never reclaimed.

## [0.5.4] — 2026-08-19

Videos no longer need Loomscreen running: a system wallpaper extension hands
them to macOS itself, so they keep playing with the app closed and the lock
screen changes with them. The rest of the release is playback and policy
correctness — most of it found by reviewing everything that landed since
0.5.3 rather than by reports.

### Added

- **System Wallpaper.** Hand a video to macOS as a native wallpaper source.
  It plays with Loomscreen closed, on the desktop and on the lock screen,
  and appears in System Settings alongside Apple's own wallpapers. Videos
  come from a file, a library bookmark, or a Workshop package. A switch
  chooses between playing continuously and easing to a still once you are
  back at the desktop, the way Apple's own video wallpapers behave. Needs
  macOS 26 or later; on earlier versions Loomscreen plays wallpapers itself,
  which requires the app to be running.

### Fixed

- The play button could strand a suspended wallpaper instead of resuming it.
- Video playback did not resume after a buffer underrun.
- Videos on volumes Foundation will not memory-map — external drives, network
  shares — failed to play. They are streamed now instead of being read whole.
- Opening the settings window reflowed every component in it. The saved
  window size was restored only after the view hierarchy had already been
  laid out at the default size, so everything was placed twice.
- A buffering video was reported as "paused by the system", which also
  reversed what the play button did while the stall lasted.
- Serious thermal pressure and memory warnings stopped affecting video
  wallpapers. The throttle tier introduced for scenes has no consumer for
  video, which has no frame-rate control to shed load with, so video
  suspends under that pressure again.
- A dropped display-wake or unlock notification could leave every wallpaper
  suspended for the rest of the session, unreachable by the play button.

### Changed

- User play intent is held in one state machine per screen instead of a copy
  inside each wallpaper runtime.
- Chip-sized controls — status chips, type badges, filter chips — render a
  flat fill instead of Liquid Glass. The material is now reserved for
  surfaces that genuinely float above content, such as badges layered over a
  thumbnail.

## [0.5.3] — 2026-08-17

Follow-up to the hibernation work in 0.5.2. Each of the three wallpaper
runtimes had grown its own copy of the absence countdown and the
cover-then-release sequence, and the copies had drifted apart; this release
collapses them onto one implementation and fixes three cases where a display
could stop hibernating for the rest of the session. As in the previous window
a large share of the work was Pro-only (Wallpaper Engine scenes), which this
file does not cover.

### Fixed

- A display could stop hibernating for the rest of the session. Two of the
  three runtimes treated a transient blocker — a rebuild still in flight, so
  there is nothing to release yet — as "no longer applicable" and dropped the
  countdown. Eligibility is pushed on policy changes rather than polled, so a
  dropped countdown was never re-armed and the wallpaper stayed fully resident.
- A suspend arriving while a wallpaper was still rebuilding left it in a phase
  that no eligibility check would arm from, with the same result: that display
  never hibernated again.
- Scene render states compared unequal to themselves. The hand-written equality
  predated one of the states and never learned it, so a refresh that diffs the
  previous state against the next one saw a change that had not happened.

### Changed

- Video, HTML, and scene wallpapers now share one absence countdown and one
  cover-then-release phase machine instead of three drifting copies. Ordering
  is the point of that machine: the cover has to be on screen before the live
  document or player is released, or the desktop flashes blank.

## [0.5.2] — 2026-08-17

A memory and power pass over the wallpaper runtimes, plus one long-standing
bug that made inline HTML wallpapers render as a blank page. As in the previous
window a large share of the work was Pro-only (Wallpaper Engine scenes and the
system-audio spectrum), which this file does not cover.

### Fixed

- Inline HTML sources rendered as an empty document. `loadHTMLString` reaches
  the navigation policy as an `about:blank` navigation, which the policy
  cancelled; the resulting cancellation was then swallowed as a routine
  "navigation cancelled" error, so the page stayed blank with nothing logged.
- The monitor board drew fabricated history for a widget added to a board that
  was already running. Metric groups no placed widget reads are not sampled at
  all, and the unsampled slot was recorded as a literal zero — indistinguishable
  from a real idle reading once it was in the series. Adding a CPU widget to a
  board that had been showing only network could therefore draw several minutes
  of "CPU at 0%" that never happened.
- A memory-pressure notification that cleared could be overtaken by the
  critical one that preceded it, re-arming an emergency release cycle after the
  emergency was over.

### Changed

- A video wallpaper that has been out of sight for twenty seconds is replaced by
  a still frame while its player, decode pool, and in-memory mapping are
  released. It is rebuilt on the way back; the still frame is held until the
  rebuilt player actually has a picture, and dropped on a deadline if it never
  does. (Playback itself still decodes through `AVPlayerLayer` unchanged — the
  saving is the release, not the pixel format.)
- HTML wallpapers suspend more of what they are actually running. The lifecycle
  hooks now reach subframes (embedded players and ad frames own timers and
  canvases the main frame cannot touch), `Worker` instances are managed without
  the page having to opt in, and a wallpaper that has been out of sight for
  twenty seconds has its document dropped behind a snapshot of its last frame.
- WebGL contexts no longer have multisampling forced on when the page explicitly
  asked for `antialias: false`. The default stays on for pages that do not
  specify it.

## [0.5.1] — 2026-08-14

Promotes `0.5.1-beta`. Everything below landed after that pre-release; the
entry for it is kept underneath rather than rewritten. Most of the work in
this window was again Pro-only (Wallpaper Engine scenes and the Steam Workshop
setup), which this file does not cover.

### Changed

- The monitor board's refresh interval now reaches every stage behind it.
  Samples were already taken at the chosen rate, but delivery stayed pinned at
  once per second, so sub-second settings spent power on readings nothing drew.
  The GPU's own sampling period was also computed against a fixed two-second
  tick, which meant a board asking for a six-second GPU sample got one every
  three seconds — and every 1.5 seconds at the fastest setting.
- The CPU widget's trend is now windowed by wall clock instead of by sample
  count, so a 60-second sparkline covers 60 seconds at any refresh rate. At the
  five-second setting it had been showing five minutes.
- Expensive sampling now follows each widget's section toggles rather than only
  its kind. Switching off a sensor row or a process list stops the SMC reads and
  the process-table walk instead of just hiding the result.

### Removed

- `gridColumns` is gone from the board configuration schema. Boards have laid
  out free-form against the display's cell pitch for some time, and existing
  configurations decode unchanged without it.

## [0.5.1-beta] — 2026-08-14

`0.4.x` and `0.5.0` shipped without their own entries here. This one covers
what changed in the Lite build between `0.3.0` and `0.5.1-beta` rather than
reconstructing per-version notes after the fact. Most of the work in that window
landed in the Pro-only Wallpaper Engine and Steam Workshop stacks, which this
file does not cover.

### Changed

- The release DMG now opens as a laid-out window — background image, positioned
  app icon, and `/Applications` alias — instead of a bare volume listing.
- Documentation moved to `docs/en/` with a Simplified Chinese counterpart under
  `docs/zh-Hans/`, and gained contributing and security pages.

### Removed

- Dead string-catalog entries and a large amount of unreferenced code, with no
  intended change in behavior.

## [0.3.0] — 2026-07-25

### Changed
- Wallpaper replacement is now transactional. A new wallpaper is prepared
  off-screen and only swaps in once it has produced a real first frame, so
  switching no longer shows a gap where the old wallpaper is already gone. If
  preparation fails or times out, the visible wallpaper and its stored
  configuration are left untouched instead of being torn down.
- Display geometry now comes from a single process-wide observer. Each video
  player previously registered its own screen observer plus a 30-second poll;
  both are gone, and every player receives identical geometry updates.
- Automation no longer keeps a timer alive when nothing is scheduled. Display
  sleep, screen lock, and system sleep stop automation entirely; waking starts a
  fresh playlist deadline and reconciles the active schedule exactly once.
- HTML wallpapers now suspend media playback, timers, and animation while they
  are hidden or suspended, instead of continuing to run in the background.
  Pages that cannot be suspended cooperatively are handled explicitly.
- Offscreen HTML thumbnails now go through the same trust policy and typed
  configuration as the live runtime and use ephemeral storage, so generating a
  preview no longer leaves persistent website data behind.
- Workshop preview assets are now held in bounded caches with cost and count
  eviction rather than growing for the lifetime of the process.
- Particle effects on a video wallpaper now freeze while the session is
  suspended by policy or offscreen, and resume without losing state. Manually
  pausing a video keeps its previous particle behavior.
- Weather location requests now coalesce: concurrent resolves share one Core
  Location request and a single system permission prompt. Only a genuinely
  denied or restricted authorization is reported as a permission failure.

### Fixed
- A frame-rate throttle change made while an HTML wallpaper was suspended is now
  applied when it resumes, instead of being lost.
- Display-link rebuild and terminal stop are now ordered, so a late rebuild
  after teardown can no longer leave a live link behind during display
  reconfiguration. *(Pro renderer; no runtime effect in the Lite SKU.)*
- Additional WPE scene-rendering fixes landed in the shared codebase — frame
  admission and GPU resource lifetime, per-frame autorelease behavior on the
  render thread, and particle sprite aspect handling for sheet-backed textures.
  These remain Pro-only at runtime in the Lite SKU.
- System audio capture now runs only when it is enabled *and* at least one live
  wallpaper actually needs spectrum data. *(Pro renderer; no runtime effect in
  the Lite SKU.)*

## [0.2.4] — 2026-07-07

### Changed
- Content-Security-Policy enforcement for folder and WPE web wallpapers is now
  governed entirely by its opt-in toggle. With the toggle off (the default),
  scheme responses no longer attach the enforced CSP header, so wallpapers that
  legitimately need iframes or external frames render correctly; the WebKit
  sandbox and custom-scheme isolation still apply. Enable the toggle to restore
  the strict header.
- Diagnostic bug reports now redact a broader set of identifiers — Steam IDs,
  IPv4/IPv6 addresses (including compressed forms), local hostnames, and Steam
  account/persona names — before they leave the app.

### Fixed
- Internal settings and typography refactors (the General settings screen was
  split into per-section files; assorted inline fonts moved onto the design
  tokens) with no intended visual change.
- Additional WPE scene-rendering fixes landed in the shared codebase — off-frame
  script evaluation, typed shader dispatch, and attachment/geometry handling —
  which remain Pro-only at runtime in the Lite SKU.

## [0.2.3] — 2026-07-04

### Changed
- Settings and shortcut surfaces were tightened for clearer navigation,
  action labels, and destructive-action presentation.
- Localization catalogs were refreshed and coverage checks were updated for
  the current UI strings.
- Release documentation now calls out the manual DMG publishing path and the
  current updater boundary: public builds still use GitHub Releases checks and
  manual download/replace updates.

### Fixed
- Additional WPE scene-rendering, puppet-model, particle, and render-graph
  stability fixes landed for the shared codebase. These remain Pro-only at
  runtime in the Lite SKU.
- Workshop and engine-assets maintenance paths were hardened, including
  SteamCMD diagnostics and installed-item presentation.

## [0.2.2] — 2026-07-01

### Added
- Scene diagnostics are now included in release bug reports to improve triage for
  scene rendering issues.
- Release documentation structure was expanded (`docs/README.md`,
  `docs/screenshots.md`, `docs/quick-start.md`, `docs/troubleshooting.md`) for
  easier onboarding and publishing prep.

### Changed
- Scene and settings detail surfaces were refined for smoother workflow and clearer
  status feedback.
- Runtime session and resource handling were improved in scene/playlist paths to
  reduce stale-state issues.

### Fixed
- Multiple WPE scene-path performance and stability fixes, including rendering
  pipeline and cache behavior.
- Better diagnostics around scene project metadata parsing, custom shader paths, and
  multi-root resource resolution.
- Additional edge-case hardening for HTML playlist/session handling.

## [0.2.1] — 2026-06-29

Maintenance release. Most of this cycle's work is in the Pro-only Metal scene
renderer (large performance and GPU-memory wins) and is not listed here; the
Lite-facing changes are below.

### Added
- HTML wallpapers now transcode Ogg audio to AAC so tracks WebKit can't play
  natively still play.

### Changed
- Onboarding, scene, and settings refinements; assorted UI polish.

### Fixed
- Security-scoped bookmark resolution now routes through a single resolver that
  always observes the staleness flag, reducing "re-grant access after restart"
  cases for imported folders and authorized directories.
- Cleared remaining compiler warnings; the in-app updater resolves the Lite DMG
  on a unified release; full ja / zh-Hans / zh-Hant coverage maintained.

## [0.2.0] — 2026-06-27

App-wide UI overhaul plus a batch of stability and localization fixes. The
WPE Metal scene renderer is Pro-only (`#if !LITE_BUILD`), so its work is not
listed here.

### Added
- Design-token foundation for the app UI: a Typography scale plus semantic
  Color / Status tokens, documented in a `DESIGN.md`, with app and shared-
  package text migrated onto the tokens.
- Native Xcode-style detail inspector (`.inspector()` / AppKit split bridge)
  with a toolbar toggle that compresses the detail instead of growing the
  window.
- Scene tab as a lightweight quick-apply surface with a "Browse all"
  Workshop entry; type glyphs on installed / scene cards.
- Clearer General and Workshop settings copy with info tooltips.

### Changed
- App-wide UI unification: slimmer sidebar with status-colored row icons, a
  compact inspector, one unified glass gallery card, circular/larger header
  icon buttons, and `SettingRow` adopted across settings panels.
- Workshop online browse: debounced auto-search (Search button removed),
  full-height resizable detail panel, and the tab switcher / panel toggle
  moved into the window toolbar.
- Freeing disk space now deletes downloaded Workshop files outright instead
  of moving them to the Trash.

### Fixed
- Inspector expand/collapse animation and layout glitches (panel stays
  mounted, window no longer jumps, sidebar width pinned).
- Scene detail now scrolls at small window heights.
- Destructive buttons drop the red plate behind red text; bookmark action
  only shows when there is a project to bookmark.
- String-catalog sync: every entry translated, stale entries dropped, and
  the localization coverage suite is fully green again.

## [0.1.0] — 2026-05-25

First public release. Open-source Lite edition of the LiveWallpaper
codebase, distributed via GitHub Releases.

### Added
- Loomscreen identity for the Lite target: dedicated `Info.plist`, bundle id
  `com.loomscreen`, UTI `com.loomscreen.config` (`.loomscreen` files), and a
  Loomscreen-only display name so it coexists with the Pro app on the same
  Mac without LaunchServices collisions.
- In-app update checker: single launch-time GitHub Releases lookup throttled
  to 12 h, manual "Check Now" button from the About panel, "Skip this
  version" persistence, hostile-response defenses (URL allow-list, response
  size cap, content-type guard, generic error surface).
- ad-hoc release packaging script (`scripts/release-loomscreen.sh`) and the
  matching GitHub Actions workflow that publishes a DMG + SHA-256 on every
  `loomscreen-v*.*.*` tag push.
- MIT `LICENSE`, this `CHANGELOG`, and the Loomscreen sections of the
  `README` (download / first-launch quarantine command / Pro-vs-Lite
  feature matrix / troubleshooting).

### Changed
- `ConfigurationBundle.contentType` now resolves the host SKU's UTI from
  `Bundle.main.bundleIdentifier`, with SKU-prefix-guarded historical
  fallbacks so a Pro test runner never accidentally resolves a Lite UTI when
  both apps are registered, and vice versa.
- `MenuBarContent` `OSSignposter` subsystem and the menubar / About hero
  product label are now bundle-derived (`BundleIdentity.productDisplayName`),
  so Loomscreen renders "Loomscreen" in every locale instead of inheriting
  the Pro brand label via the shared `InfoPlist.xcstrings`.

### Fixed
- `InfoPlist.xcstrings` no longer localizes `CFBundleDisplayName` /
  `CFBundleName` to "LiveWallpaper" for every locale, which used to
  override Loomscreen's hard-coded display name at runtime.

[1.1.3]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.1.2...loomscreen-v1.1.3
[1.1.2]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.1.1...loomscreen-v1.1.2
[1.1.1]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.1.0...loomscreen-v1.1.1
[1.1.0]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.0.4...loomscreen-v1.1.0
[1.0.4]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.0.3...loomscreen-v1.0.4
[1.0.3]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.0.2...loomscreen-v1.0.3
[1.0.2]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.0.1...loomscreen-v1.0.2
[1.0.1]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v1.0.0...loomscreen-v1.0.1
[1.0.0]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.9.3...loomscreen-v1.0.0
[0.9.3]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.9.2...loomscreen-v0.9.3
[0.9.2]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.9.1...loomscreen-v0.9.2
[0.9.1]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.9.0...loomscreen-v0.9.1
[0.9.0]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.9...loomscreen-v0.9.0
[0.8.9]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.8...loomscreen-v0.8.9
[0.8.8]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.7...loomscreen-v0.8.8
[0.8.7]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.6...loomscreen-v0.8.7
[0.8.6]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.5...loomscreen-v0.8.6
[0.8.5]: https://github.com/Paradox07127/macos-wallpaperengine/compare/loomscreen-v0.8.4...loomscreen-v0.8.5
