# codesaver

A code screen saver — it page-flips through a folder of your source files with
syntax highlighting. Reads well on a 13" laptop and a 50" wall alike (font size
scales with the viewport). Installed by the [`mac`](../mac) bootstrap, which
builds the screen saver and symlinks the `codesaver` command onto your `PATH`.

## Screen saver

```bash
codesaver install            # build + install Codesaver.saver (mac does this for you)
codesaver folder ~/wedops    # what it shows — default ~/code
codesaver folder             # print the current folder
codesaver uninstall          # remove it
```

Then turn it on: **System Settings → Screen Saver → Codesaver** (under *Other*).
From then on it starts by itself whenever the Mac idles — no server, no login
item, nothing to launch. Each start picks a random theme.

macOS doesn't let screen savers read `~/Documents`, `~/Desktop`, `~/Downloads`
or iCloud Drive, so `codesaver folder` refuses those.

## In a browser

```bash
codesaver ~/wedops          # any folder; defaults to the current directory
codesaver ~/yourbrand/admin --port 9000
```

It opens your browser to the page and starts paging. Fullscreen with
`Cmd+Ctrl+F` (or F11). `Ctrl+C` in the terminal stops it.

- **`T`** — cycle syntax themes (remembered across sessions)
- **any other key / click** — skip to the next page

## How it works

One page (`index.html`) does the paging; it fetches the file list and files one
screenful at a time. Which files count — code extensions, skipped folders like
`node_modules` and build output, minified and oversized files — lives in
`filters.json`. Syntax highlighting is [highlight.js](https://highlightjs.org),
vendored offline via `@highlightjs/cdn-assets` (`npm install` — the only
dependency). Nothing leaves the machine.

- **Screen saver** — `saver/CodesaverView.m` is a native `ScreenSaverView` that
  shows the page in a web view and answers its requests in-process through a
  `codesaver://` URL scheme (page, highlight.js, file list, file contents), so
  there's no server. `saver/build.sh` compiles it with the Command Line Tools
  into `~/Library/Screen Savers/Codesaver.saver` (ad-hoc signed, built per
  machine — no binary to download). The folder comes from
  `~/.config/codesaver/folder`.
- **Browser** — a tiny Python server (`server.py`) on `127.0.0.1` serves the same
  page and API.
