# Workspace Guide

**English** · [简体中文](../zh-Hans/workspace.md)

Loomscreen brings display setup and wallpaper browsing into one management
window. Open **Manage** from the menu bar. Close the window when you're done;
wallpapers keep running until you pause them or quit the app.

## Start with a display

**Overview** shows your displays in their desktop arrangement, with wallpaper
covers and playback status. Click a display to open its editor. Drag a supported
video, web folder or Pro scene project onto a display to assign content there.

The overview, wallpaper shelf and expanded library are connected views of the
same collection. Use the shelf for a quick choice or **Wallpaper Library** for
search, **Filters**, sorting and a larger grid. Open a wallpaper's detail to inspect it,
apply it by display name, or drag its preview onto a display.

Covers are previews, not a second live wallpaper renderer. Judge playback on
the desktop and by the display's status; a selected cover does not establish
that a new source loaded successfully.

## Find the right page

| Page | Use it for |
|---|---|
| Overview | See display arrangement, playback state and assigned wallpapers |
| Wallpaper Library | Browse imported/saved content, Apple Aerials and installed Workshop content supported by your edition |
| Schemes | Save and restore a whole setup for one display |
| Workshop — Pro | Browse online items, like them for later, download and inspect community presets |
| Settings (gear button at the top right) | Change app-wide defaults, performance rules, integrations and maintenance settings |
| Settings › System Wallpaper — macOS 26+ | Publish videos, recorded scene/web copies and Pro live scenes for selection in macOS Wallpaper settings |

**Settings › System Wallpaper** has its own provider. Its publishing status is
separate from a wallpaper running inside Loomscreen and from the wallpaper
currently selected by macOS.

## Edit wallpaper playback

In the display editor, **Wallpaper** holds the preview, a control bar at its
bottom and the floating **Wallpaper Properties** panel at its top right. The
panel holds the source's own options; you can fold it, widen it to half the
preview or drag it by its title. Fit, mute/volume and the frame-rate ceiling belong to that display;
the menu-bar global switch controls all wallpapers.

Video adds speed and color controls. Web adds source, JavaScript, network and
layout options. Pro scenes add author-defined properties and scene presets.
The frame-rate control configures a ceiling; it is not an achieved-FPS meter.

Ordinary property edits save as you interact. **Wallpaper Automation** opens
a page for List, Schedule and Shuffle. Each change applies at once; **Revert**
restores the automation from when you opened the page.
See [Quick Start](quick-start.md#4-playlists-and-rotation).

## Arrange overlays

Switch the display editor to **Overlays**. The canvas brings widgets, clock
and music together. Use the **Layers** list to select objects; the settings of
the selected object open in a panel beside it. **Add Overlay** at the bottom
opens the widget library: choose a type on the left, then click a size to add
it or drag it onto the canvas. The library includes eleven widget types plus
independent music and clock layers. The red cross on a selected widget removes
it.

Move and size objects in the preview. Snapping is always on; hold Command while
you drag to place an object without snapping. The eye button hides or shows all
overlays. **Sample data** in the preview menu helps check layout without
claiming to show current readings. **Effect Layer**, the last row in **Layers**,
holds particles and weather response; its switch turns it on or off. Runtime windows remain independently owned even though
they share this editor.

With widget interaction enabled, only visible widget areas receive desktop
clicks; empty areas remain click-through. Clock and music controls keep their
own interaction behavior.

## Bookmarks, likes, presets and schemes

| Item | What it saves |
|---|---|
| Yellow bookmark | A mark on an existing library entry; turn on **Bookmarks** under **Filters** to find it |
| Pink Workshop like — Pro | An online item to download later; liking does not download, subscribe or apply |
| Scene preset — Pro | Named parameter values for one base scene |
| Display scheme | A whole setup for one display, including wallpaper, overlays and automation |

Removing a bookmark or like removes its mark, not the wallpaper media.
Schemes and `.lwconfig` backups reference local files; they do not bundle media,
credentials or portable file-access grants.

## Settings and guidance

Settings has a grouped sidebar: Setup, Playback, Content, Data and Support.
**Search Settings** at the top can take you to a matching setting, and links
in a setting's row open the settings it depends on. Per-display wallpaper edits belong
in the display editor; **Display Defaults** defines defaults for display setup.

The floating **Welcome Tour** highlights real controls. Close it with the close
button or Esc to use the page. **Settings → About → Welcome Tour** reopens it;
**Explain This Page** offers contextual guidance. For permissions and recovery,
see [Install](install.md) and [Troubleshooting](troubleshooting.md).
