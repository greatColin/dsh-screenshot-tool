<p align="center"><img src="icon.svg" width="96" alt="dsh-screenshot-tool"></p>

<h1 align="center">dsh-screenshot-tool</h1>

<p align="center"><b>English</b> · <a href="README.zh-CN.md">中文</a></p>

<div align="center">

<a href="#compatibility"><img src="https://img.shields.io/badge/dsh-0.2.x-4b6bfb" alt="dsh"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-3da639" alt="license"></a>
<a href="#compatibility"><img src="https://img.shields.io/badge/platform-web%20GUI%20%C2%B7%20windows%20native-8b5cf6" alt="platform"></a>
<a href="https://github.com/topics/dsh-plugin"><img src="https://img.shields.io/badge/topic-dsh--plugin-orange" alt="topic"></a>

</div>

> Chat-app-style region screenshot for the DeepSeek Harness web composer — one click freezes every
> display, a native always-on-top window on each real screen takes the region at 1:1 and lets you
> annotate it, then pin it, copy it, or send it into the message draft.

Harness already accepts pasted and dropped images, but a screenshot still costs three steps: capture
with the OS, save a file, pick the file. This bundle collapses that into one button and keeps the
whole attachment flow inside the composer. The Host process grabs the pixels (no browser permission
prompt, per-monitor physical resolution, every display in one shot), the selection happens on the
screen itself — not in a scaled-down overlay inside the page — and the confirmed crop enters the
draft through the composer's own draft pipeline, so thumbnails, uploads, retries and sending stay
native.

## Features

- **Pick on the real screen** — on Windows every display gets its own borderless, always-on-top
  window showing that display's frozen capture at physical size, like WeChat / QQ / Snipping Tool.
  Other windows are dimmed; the region you drag is un-dimmed at native pixels, so a 1:1 selection on
  a 4K monitor is exactly 1:1.
- **One click, all displays** — every monitor is frozen and overlaid in one Host call, numbered left
  to right; the window on the monitor under the pointer is focused first.
- **Native pixels** — capture and overlay are per-monitor DPI aware, so 125% / 150% display scaling
  neither blurs nor shifts the crop.
- **Keyboard first** — Enter or double-click confirms, Esc or a right click cancels; the toolbar also
  carries Cancel / Done buttons.
- **Annotate in place** — before confirming, mark the region up with a rectangle, an ellipse, an
  arrow, text (five pixel sizes) or auto-numbered markers; `Ctrl+Z` removes the last mark and
  Reselect returns to the region step.
- **Pin, copy, or send** — the result row turns the finished crop into a floating pin on the desktop
  (drag to move, scroll to zoom; the window resizes with the image, so no invisible margin swallows
  clicks), a clipboard image, or a draft attachment.
- **Graceful fallback** — when the Host cannot put windows on the screens the user is looking at
  (macOS, Linux, or a browser on another machine), the page keeps its own fullscreen picker over the
  same captures, with a display pager (selection only, no annotation).
- **Draft-native insertion** — the crop is added through the composer's draft attachment API; the
  harness owns previews, upload progress, retry-on-failure and sending.
- **Local only** — pixels travel over localhost and both routes keep the harness connection fence;
  temporary files are removed right after use, and nothing is sent automatically.

<!-- TODO(demo): replace with a shot of the per-display overlay and the composer attachment rail -->
![Screenshot button in the composer tool row](docs/demo.png)

## Install

This is a **Harness bundle plugin** — installed from a directory, not published to npm. Clone the
repository, then install that directory as a bundle inside Harness:

```powershell
git clone https://github.com/greatColin/dsh-screenshot-tool.git
```

```text
plugin_manager install_bundle  target: <absolute path to this repository>
```

The screenshot button then appears in the composer tool row, right beside the `+` add button. The
package name `dsh-screenshot-tool` matches this repository; its Loader row id is `screenshot-tool`.

## Usage

1. Click the screenshot button in the composer tool row (the spinner means the capture is running,
   ~1–2 s). Every display dims behind a frozen copy of itself.
2. Drag a region on whichever screen holds what you want; the readout follows the drag.
3. Annotate if you need to: pick **rectangle**, **ellipse**, **arrow**, **text** (the size row offers
   14 / 18 / 22 / 28 / 36 px) or the **numbered marker**, then click or drag inside the region.
   Markers count up 1, 2, 3…; `Ctrl+Z` removes the last mark; **Reselect** starts the region over.
4. Pick where the result goes, to the right of the separator: **Pin** leaves the crop floating on the
   desktop (drag to move, scroll to zoom, right click / Esc / double click to close), **Copy** puts it
   on the clipboard, **Send** (or Enter / double click) inserts it into the draft.
   **Esc / right click / Cancel** discards. Each display has its own overlay and its own selection.
5. A sent crop appears in the draft attachment rail, focus returns to the composer, and nothing is sent.

## Compatibility

- Targets **DeepSeek Harness 0.2.x desktop / web GUI**. Unofficial plugin; not affiliated with DeepSeek.
- The native per-display overlay is **Windows-only** (`overlay.ps1`: PowerShell + WinForms + GDI).
  macOS and Linux capture one display (`screencapture` / `gnome-screenshot`) and pick in the page;
  a browser that reaches this Host from another machine also falls back to the page picker.
- The client half uses harness-internal slot and draft APIs (`conversation.input.left`,
  `createDrafts()` / `addAttachments()`). They are not a public contract and may need adaptation after
  a harness upgrade.
- Editing `client.js` takes effect on a page reload; editing `index.js` or `overlay.ps1` needs a
  **restart** of the DSH application (Host modules are not hot-reloaded).

## Known limitations

- **One selection per display** — a selection cannot span two monitors; each screen's overlay owns
  its own rectangle. Desktop chat apps behave the same way.
- **Annotation is native-only** — the page fallback (macOS, Linux, another machine) selects a region
  without the drawing tools; only the Windows overlay can annotate.
- **Pins are their own windows** — a pinned copy is a detached always-on-top window: it stays after
  the picker closes and is dismissed with a right click, Esc or a double click.
- **Windowed apps keep their chrome** — the capture is a screen grab, so the Harness window itself is
  frozen into it; the overlay does not hide the app the way a dedicated snipper would.
- **Latency** — one PowerShell start freezes and overlays every display, ~1–2 s, surfaced by the
  button spinner.
- **Secure desktops** — a locked session or a UAC secure desktop cannot be captured; the click
  reports the failure in the composer.

## Protocol

`POST /screenshot-tool/pick` — the native path used by this client.

- `200 image/png` — send: the confirmed region, cropped at physical pixels.
- `200 application/json` with `{"action":"copy"}` or `{"action":"pin"}` — the Host already copied the
  crop to the clipboard, or pinned it on the desktop.
- `204` — the user cancelled.
- `409` — this Host has no native picker (non-Windows, or a caller that is not on this machine); the
  page then runs its own picker.
- `405` for `GET`; `401` / `403` from the harness connection fence.

`POST /screenshot-tool/capture` — the page-side path and the pre-overlay protocol.

- `Accept: application/json` → `200` JSON with every display: geometry plus a `data:image/png;base64,…`
  image per display.
- Any other `Accept` (older pages) → `200 image/png` for the display under the pointer.
- `GET` → `405`; unauthenticated or cross-site → `401` / `403`.

## Project layout

| Path | Role |
|---|---|
| `index.js` | Host half: connection fence, native pick route, capture route, multi-display capture. |
| `overlay.ps1` | Host half on Windows: per-display always-on-top picker windows, annotation tools, crop and result contract. |
| `client.js` | Client half: composer button, native-first pick, page picker fallback, crop, draft insertion. |
| `locale/{en,zh}.json` | Plugin manager title and description. |
| `icon.svg` | Original plugin icon. |
| `cordis.patch.yml` | Loader patch that inserts the bundle row. |
| `test/capture-check.mjs` | Host self-check: real capture, both protocols, PNG and fence assertions. |
| `test/overlay-check.mjs` | Native picker self-check: compiles the overlay and takes a real demo selection. |

## Development

```powershell
node --check index.js
node --check client.js
node test/capture-check.mjs   # captures once for real; checks multi-display JSON, legacy PNG, fences
node test/overlay-check.mjs   # opens the real overlay briefly (demo mode), then checks the crop
```

Update a locally installed copy (a directory link; restart the app so the Host half reloads):

```text
plugin_manager install_bundle  target: <absolute path to this repository>
```

---

## License
MIT — see [LICENSE](LICENSE).

---

## More dsh plugins

Other plugins by the same author — install any of them the same way:

| Plugin | What it does |
|---|---|
| [dsh-inline-html](https://github.com/greatColin/dsh-inline-html) | Render html fences as sandboxed, interactive pages inline in the chat. |
| [dsh-prompt-manager](https://github.com/greatColin/dsh-prompt-manager) | Edit the instruction files and skills that reach the model context. |
| [dsh-quota-panel](https://github.com/greatColin/dsh-quota-panel) | Floating card with each saved key's plan allowance. |
| [dsh-token-usage](https://github.com/greatColin/dsh-token-usage) | Hourly token usage per session and workspace. |
