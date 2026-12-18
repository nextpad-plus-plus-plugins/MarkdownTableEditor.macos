# Markdown Table Editor for Nextpad++ (macOS)

Edit Markdown pipe tables as aligned text. macOS port of
[krotname/NppMarkdownTableEditor](https://github.com/krotname/NppMarkdownTableEditor)
11.2.2 (GPL-3.0-or-later, pinned `16ab7cf`).

Paste a messy table from someone else or from an AI tool, run **Align table**,
and the columns line up with the Markdown alignment markers (`---`, `:---`,
`---:`, `:---:`) and escaped pipes (`\|`) preserved. UTF-8 and CJK characters
count their display width.

## Commands (Plugins > Markdown Table Editor)

| Command | Shortcut |
| --- | --- |
| Align table (no width change) | `Ctrl+Alt+Shift+1` |
| Light Auto align after edit (no width change) | `Ctrl+Alt+Shift+A` |
| Fit table width to window | `Ctrl+Alt+Shift+W` |
| Power Auto fit table width to window | `Ctrl+Alt+Shift+F` |
| Next cell / Previous cell | `Ctrl+Alt+Shift+2` / `3` |
| Insert row below / Delete row | `Ctrl+Alt+Shift+4` / `5` |
| Insert column right / Delete column | `Ctrl+Alt+Shift+6` / `7` |
| Narrow / Widen column | `Ctrl+Alt+Shift+,` / `.` |
| Move row up / down | `Ctrl+Alt+Shift+8` / `9` |
| Move column left / right | `Ctrl+Alt+Shift+[` / `]` |
| Sort rows ascending / descending | `Ctrl+Alt+Shift+=` / `-` |
| Convert CSV/TSV to table | `Ctrl+Alt+Shift+0` |
| Insert table... | `Ctrl+Alt+Shift+\` |

The two **Auto** modes are remembered across sessions (menu checkmarks show
their state). *Power Auto fit* reflows long cells into continuation rows so
the table stays inside the visible editor width, and refits when the window
is resized; enabling it with the editor's word wrap on shows a one-time
explanation. CSV/TSV conversion takes the selection or the delimited block
around the caret, quote-aware. The plugin UI follows the Nextpad++ interface
language for the ~20 languages bundled upstream.

**Plugins > Markdown Table Editor > Toolbar buttons...** chooses which of the
twenty commands get toolbar buttons (a macOS port addition, modelled on
ComparePlus). The default is the four the Windows build registers: align,
fit, and the two auto toggles. All twenty icons ship, drawn from the
upstream pixel art (light and dark variants); newly enabled buttons appear
immediately, removing one takes effect after a restart.

## Layout

- `src/MarkdownTableCore.*`, `src/AutoFormatCoordinator.*`,
  `src/PluginCommands.h`, `src/PluginLocalization.*` — upstream code,
  byte-identical.
- `src/PluginLogic.*` — the platform-independent half of the upstream
  `PluginDefinition.cpp`, extracted verbatim (EOL/replacement building, the
  cell-caret preservation machinery, policies, limits).
- `src/PluginSettings.cpp` — the upstream interface over a portable INI
  reader/writer (same file name and keys as Windows).
- `src/IconArt.h` — the upstream toolbar pixel art, verbatim;
  `tools/make_toolbar_icons.mm` runs it to generate `resources/icons/`.
- `src/MarkdownTableEditor.mm` — the macOS platform layer (dialogs as native
  panels, resize observation, width measurement, toolbar hints, host
  language lookup).
- `tests/` — the upstream scenario, golden-fixture, smoke, coordinator and
  performance suites, unmodified (plus a `main()` for the coordinator one).

## Differences from the Windows build

- SCN_ZOOM / NPPN_GLOBALMODIFIED are not forwarded by this host; zoom and
  width changes are picked up by a width poll, text changes by SCN_MODIFIED.
- Menu items are not greyed while an auto mode owns a command (no host API);
  the commands gate themselves exactly like the Windows policy functions.
- The punctuation shortcuts use the same physical keys via ASCII codes
  rather than VK_OEM scancodes.
- The plugin reads the host's language preference directly (the host does
  not implement NPPM_GETNATIVELANGFILENAME).

## Build and test

```
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build
ctest --test-dir build             # scenario + golden fixtures + smoke + coordinator
./build/mdte_perf_tests            # the upstream CI performance guards
./build/mdte_icons resources/icons # regenerate the toolbar PNGs (committed)
cmake --install build              # ~/Library/Application Support/Nextpad++/plugins/MarkdownTableEditor
```

## Licence

GPL-3.0-or-later (see LICENSE and NOTICE.md), © 2026 krotname.
