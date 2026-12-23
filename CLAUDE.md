# Project: handsfree-mac

## Build Rules (overrides global CLAUDE.md)

After making any changes to `Sources/`, **always rebuild immediately**:

```
xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5
```

Do NOT wait for the user to build. Rebuild, check for errors, fix if needed.

Before committing, run `make fmt` and `make verify` (swift-format check, SwiftLint, tests — the same checks CI runs). Enable the git hooks once with `make hooks`.

## Testing MCP Changes

**IMPORTANT: After rebuilding, do NOT call MCP tools (e.g. `mcp__handsfree-mac__*`) directly.** Claude Code's MCP connection still points at the old server process. You must either:

1. **Use the test script** (preferred) — it spawns a fresh server binary each time:
   ```
   python3 scripts/test_mcp.py
   ```
2. **Ask the user to reconnect MCP** (`/mcp` in Claude Code) so the live MCP tools pick up the new binary.

Calling MCP tools directly after a rebuild without reconnecting will test the OLD code, not your changes.

## Toolchain Note

Always use `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift` for both building and running Swift scripts. The system Swift is mismatched (SDK 6.2 vs compiler 6.1).

## MCP Response Files

MCP tool responses are saved as flat text files to a private per-user directory, `$TMPDIR/handsfree-mac/` (mode 0700, files older than 1 day are pruned at startup and hourly), to reduce context bloat. Always take the exact path from the `file:` line of the summary. Each tool call returns a compact summary + file path instead of the full traversal data.

**Reading responses:**
- The summary includes status, PID, app name, file path, screenshot path, and a brief description of what happened
- A PNG screenshot of the target window is saved alongside each text file (same name, `.png` extension)
- Screenshot path appears as `screenshot: $TMPDIR/handsfree-mac/<timestamp>_<tool>.png` in the summary
- To find specific elements: `grep -n "AXButton" <file from summary>`
- To get coordinates for an element: `grep "search text" <file from summary>`
- Each line is one element: `[AXButton (button)] "Open" x:680 y:520 w:80 h:30 visible #e42`
- State tokens follow `visible`, only when not default: disabled, focused, selected, checked, unchecked, mixed, expanded, value:N. A state change shows in a diff as `~ [AXCheckBox] "Wi-Fi" | state: 'unchecked' -> 'checked'`
- Each line ends with the element's id, `#e42`: pass it as `ref` to click, press_ax, set_value and set_selected instead of coordinates. It names the element itself, wherever it has moved. A ref lasts while the element keeps appearing in the app's reads; a stale one is an error that asks for a new read.
- With `ref` or `element`, a click goes through the accessibility API when the element takes AXPress, without taking the user's focus or moving the pointer; the summary's `method:` line says `ax-press` or `synthetic-click`, and `synthetic: true` forces a mouse click. press_ax, set_value and set_selected never activate the app.
- `handsfree_type_and_traverse` with `text` alone (typed, one line, no `pressKey`) posts the keys to the app's process: the app stays in the background and the `method:` line says `pid-event`. Pasted text, a chained `pressKey` or `activate: true` go the old way, with the app in front. A minimized window takes no text by pid.
- `handsfree_scroll_and_traverse` with `ref` calls `AXScrollToVisible` on the element or its nearest ancestor that offers it (`method: ax-scroll`), with no wheel and no activation. A click by `ref` outside the window tries it before the wheel heuristic. Safari's page content offers the action; TextEdit and Finder do not, and the scroll is then an error.
- `handsfree_menu_and_traverse` presses a menu bar item by `path` (`["File", "Export As", "PDF…"]`) without opening the menu; a path that stops at a menu (or `[]`) lists its items. An app in the background disables its document commands: pressing one activates the app for that call.
- `handsfree_window_and_traverse` raises, moves, resizes, minimizes, restores or closes a window (`action`), named by `ref` or `title` (default: the main window). Only `raise` takes the focus.
- `handsfree_find` searches the app's elements by `text` and/or `role` and answers the matching dump lines (with `#id`) inline, with no file and no screenshot: for clients that cannot grep the dump.
- `handsfree_clipboard` reads (`action: "read"`) or replaces (`action: "write"`, `text`) the clipboard's text. It returns the text inline, with no file; content marked confidential by its source is not read.
- On the first read of an Electron app the server asks for its full tree; when that read comes back nearly empty it waits up to 3 s, once.
- `inlineScreenshot: true` (any tool but `list_apps`, `clipboard` and `find`) adds the window's PNG to the answer as an image item, at most 1280 px wide (the helper's `--max-width` writes `<name>.small.png`); the file on disk stays full size.
- Diff lines use prefixes: `+` added, `-` removed, `~` modified. When more than 10 elements only moved, a diff gives their count instead of listing them.
- Don't read entire files into context — use targeted grep searches
- For diffs, the summary includes counts of added/removed/modified elements and up to 3 notable text changes

## Coordinate System

- 3 screens: Screen 0 built-in (0,0 top-left), Screen 1 left external (x≈-3840), Screen 2 right external (x≈3456)
- backingScaleFactor=1.0 on all screens — 1pt == 1px, no Retina scaling needed
- AX coordinates and CGEvent coordinates are in the same logical point space
- click_and_traverse receives (x, y, width, height) of the element's top-left+size from traversal; it centers automatically
