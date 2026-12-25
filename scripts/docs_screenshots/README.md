# English README screenshots

The product tour uses native SwiftUI/AppKit views with synthetic tasks and English
documentation copy. These previews do not imply that the whole app is localized.
The renderer copies source files to a temporary directory, substitutes the text
in `english.json`, builds that copy, and runs the existing preview entry points.
It does not read real agent logs, change the installed app, or alter user settings.

From the repository root on macOS:

```sh
python3 scripts/render_readme_screenshots.py --work-dir /tmp/tokcat-readme-preview
swift scripts/docs_screenshots/verify_english.swift docs/assets/screenshots/readme-*.png
```

Use a work directory outside the repository. Reusing it keeps Swift build caches.
The output contains nine light/dark pairs: task dashboard, menu bar, dropdown,
task monitor, token trends, cost trends, companion interaction, character choices,
and agent support. The READMEs select the theme with `<picture>`.

Usage previews seed a temporary SQLite database and use an isolated settings
domain and task monitor. The app is never started against real data. Reused work
directories retain build caches but replace all source/resource folders, so removed
pet systems cannot survive in a documentation build.

Before publishing, inspect every image for clipped or wrapped labels, check the
OCR results, and verify the README image links. Keep real conversations and usage
screenshots out of these documentation assets.


## Wheel and list preview

```sh
python3 scripts/record_wheel_list_demo.py
```

Both READMEs open with a 5.6 second loop rendered from the macOS launcher.
The script requires macOS, Xcode, ffmpeg and WebP's `img2webp`. Use
`--output /tmp/tokcat-wheel-preview` to inspect the assets before replacing them.

The script runs the native `--motion-frames` preview in a temporary build,
first in Chinese and then with English documentation labels. The last character
of each query triggers automatic expansion. The first and last frames must
match the native wheel and list. The compositor adds a stationary backdrop
and a simulated pointer. It replays the same frames in reverse as the query
shortens. No desktop or user input is recorded.

The 864 × 460 animated WebP links to a 60 fps MP4. Check both languages at
desktop and phone widths, especially the text field and bottom row.

## Cyber Wheel and menu-bar status demo

```sh
python3 scripts/record_launcher_demo.py
```

Requires macOS, Xcode, ffmpeg, and Google Chrome in `/Applications` for its icon.
The renderer draws a simulated pointer offscreen without opening Chrome,
capturing the desktop, or moving the system pointer. Set `--work-dir` to change
the temporary directory from `/tmp/tokcat-launcher-demo`. Use `--output` to
preview assets outside the repository.

The setup section links to an 800 × 500 GIF of Cyber Wheel. The 17-second
tour starts with the same launcher demonstration and fades into the macOS
menu bar. The native menu-bar renderer shows `tok/s`, weekly quota remaining, and
synthetic tasks running, waiting for input or approval, completing, and failing.

The isolated build uses the app's light appearance and samples the wheel at
30 fps. With no desktop behind the wheel, the preview draws its ring shapes
in white with soft shadows. Both chapters share the same white backdrop.
The launcher uses a fixed app catalog, isolated settings, and a sample history
entry. Use `--reuse-launcher` to reuse rendered launcher frames.

The opening 3.2 seconds show the wheel following a simulated mouse across a
fixed grid. The view zooms in for typing. Holding Command locks the wheel in
place as the ray tracks the tip of the moving pointer. Review these transitions,
history recall, and the switch to monitoring. Check `typing-states.json` for
pointer and center coordinates, matches, and the final selection. See
`menubar-frames/states.json` for task status timings.
