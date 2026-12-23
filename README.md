# handsfree-mac

Model Context Protocol (MCP) server in Swift that lets AI assistants control any macOS application through the native Accessibility APIs (`AXUIElement`, `CGEvent`).

Use it with Claude Desktop, Claude Code, Cursor or any other MCP client. The server talks MCP over standard input/output (`stdio`).

https://github.com/user-attachments/assets/cd203171-bac6-4124-9a58-59947a25be07

https://github.com/user-attachments/assets/f274560a-559f-4140-b133-c0b5c500a02d

> **Migrating from `mcp-server-macos-use`?** The project was renamed. The server, binary, Homebrew formula and tool names changed: tools lost the `macos-use_` prefix and are now `handsfree_*` (e.g. `handsfree_click_and_traverse`). Update your MCP client configuration accordingly.
>
> Remove the old `mcp-server-macos-use` / `macos-use` entry too: with both active the client loads 18 tools and the server instructions twice.

## Installation

### Homebrew

```bash
brew install diaszano/tap/handsfree-mac
```

Then point your MCP client at `handsfree-mac` (on `PATH`, or `$(brew --prefix)/bin/handsfree-mac`).

### mise

```bash
mise use -g github:Diaszano/handsfree-mac
```

[mise](https://mise.jdx.dev) downloads the universal binaries from the GitHub release (macOS 15+). Update with `mise upgrade github:Diaszano/handsfree-mac`.

An MCP client opened from the Dock, such as Claude Desktop, may not have mise on its `PATH`. Give it the full path instead: `~/.local/share/mise/shims/handsfree-mac`, with `~` written out as your home folder.

### From source

Requires macOS 15+ and Xcode.

```bash
git clone https://github.com/Diaszano/handsfree-mac.git
cd handsfree-mac
swift build -c release
./.build/release/handsfree-mac   # speaks MCP over stdin/stdout
```

### Accessibility permission

The host application (Claude Desktop, Terminal, iTerm, VS Code, etc.) needs permission in **System Settings > Privacy & Security > Accessibility**. When it is missing, the error names the app the server believes needs it.

Screenshots also need **Screen Recording** for the same app. Without it the summary says `screenshot: unavailable — …` instead of pointing to an empty image; the server never opens the permission dialog itself.

Electron apps (Slack, VS Code, Bruno) keep their accessibility tree nearly empty until asked: the server asks on the first read of each app and, when that read comes back nearly empty, waits up to 3 seconds for the tree, once.

## Client configuration

Example for Claude Desktop (the same format works for Claude Code and Cursor):

```json
{
    "mcpServers": {
        "handsfree-mac": {
            "command": "handsfree-mac"
        }
    }
}
```

Or with an explicit path to a local build:

```json
{
    "mcpServers": {
        "handsfree-mac": {
            "command": "/absolute/path/to/handsfree-mac/.build/release/handsfree-mac"
        }
    }
}
```

### Claude Code

```bash
claude mcp add --transport stdio handsfree -- handsfree-mac
```

To skip the approval prompt on every call, allow the server in `.claude/settings.json` with `"permissions": {"allow": ["mcp__handsfree"]}`.

Each call writes its dump and screenshot under `$TMPDIR/handsfree-mac/`, outside your project, so reading them can prompt for approval. Set `HANDSFREE_OUTPUT_DIR` to a git-ignored folder inside the project and allow reading that folder (see the [permissions docs](https://code.claude.com/docs/en/permissions)):

```bash
claude mcp add --transport stdio --env HANDSFREE_OUTPUT_DIR=./.handsfree handsfree -- handsfree-mac
```

### Codex CLI

```bash
codex mcp add handsfree -- handsfree-mac
```

or in `~/.codex/config.toml`:

```toml
[mcp_servers.handsfree]
command = "handsfree-mac"
```

Codex opens the screenshot with its own image tool, not `Read`. See the [Codex MCP docs](https://developers.openai.com/codex/mcp).

### Antigravity (agy)

Add the server to `~/.gemini/config/mcp_config.json` (or `.agents/mcp_config.json` in a workspace):

```json
{
    "mcpServers": {
        "handsfree": {
            "command": "handsfree-mac"
        }
    }
}
```

See the [Antigravity MCP docs](https://antigravity.google/docs/mcp). Hard-code environment values such as `HANDSFREE_OUTPUT_DIR` in the file; variables from your shell may not reach the server.

### Environment variables

- `HANDSFREE_OUTPUT_DIR`: where dumps and screenshots are written (default `$TMPDIR/handsfree-mac`). `~` is expanded. The folder is created owner-only (`0700`); a symlink or a folder owned by someone else is refused.

## Available tools

Every tool returns a compact summary with the path to a text dump of the accessibility tree and a PNG screenshot of the target window. Search the dump with `grep` instead of loading it whole.

| Tool | What it does |
|---|---|
| `handsfree_open_application_and_traverse` | Opens or activates an app (`identifier`: name as displayed, bundle ID or path) and traverses its accessibility tree. |
| `handsfree_list_apps` | Lists running apps with their PIDs and windows (title and frame), without activating anything. Takes no parameters. |
| `handsfree_click_and_traverse` | Clicks the element named by `ref` (id from the dump), found by `element` text (optional `role`), or at `x`/`y` (+ optional `width`/`height` to click the center). By `ref` or `element` it presses through accessibility when it can; `synthetic: true` forces the mouse. Can also `doubleClick`, `rightClick`, type `text` and press `pressKey` (+ `pressKeyModifiers`) in the same call. |
| `handsfree_type_and_traverse` | Types `text` into the focused field, optionally followed by `pressKey`. Text longer than 200 characters is pasted through the clipboard, which is restored about a second later; `paste: true`/`false` forces either way (typing takes at most 600 characters with the app in front). Typed text on one line, with no `pressKey`, goes to the app's process without bringing the app to the front (`method: pid-event`); `activate: true` types the old way, with the app in front. |
| `handsfree_press_key_and_traverse` | Presses `keyName` with optional `modifierFlags` (`Shift`, `Control`, `Option`, `Command`, `Function`, ...). With `background: true` the key is posted to the app's process without bringing it to the front (`method: pid-event`); few apps take it (Chrome does; TextEdit, Safari and System Settings ignore shortcuts, though plain keys arrive), so if nothing changed, repeat without it. |
| `handsfree_scroll_and_traverse` | Scrolls at `x`/`y` by `deltaY` (and optional `deltaX`) lines, or, with `ref`, scrolls that element into view through accessibility without bringing the app forward (`method: ax-scroll`). Only some apps offer it, Safari's page content among them; TextEdit and Finder do not, and answer with an error that says to use `x`, `y` and `deltaY`. The diff lists what came on screen, with its new coordinates. |
| `handsfree_set_value_and_traverse` | Writes `value` straight into the AX element named by `ref` or under `x`/`y` (`kAXValueAttribute`), bypassing the input event tap. For fields where typing fails. |
| `handsfree_press_ax_and_traverse` | Performs `kAXPressAction` on the element named by `ref` or under `x`/`y`, without activating the app. For buttons that drop synthetic clicks (Catalyst, sandboxed apps). |
| `handsfree_menu_and_traverse` | Presses a menu bar item by `path`, e.g. `["File", "Export As", "PDF…"]`, through accessibility, without opening the menu on screen. A path that stops at a menu or submenu (or `[]`) lists its items with shortcuts. The app is activated only when the item is disabled while it sits in the background. The Apple menu is out of reach. |
| `handsfree_window_and_traverse` | Acts on one window through accessibility with `action`: `raise`, `move` (`x`, `y`), `resize` (`width`, `height`), `minimize`, `restore` or `close`. The window is named by `ref` (any element inside it) or `title`; without either, the app's main window. Only `raise` brings the app to the front. |
| `handsfree_clipboard` | Reads the clipboard's text (`action: "read"`) or replaces it (`action: "write"`, `text`). Images and files are reported by type only; content marked as confidential by its source (password managers) is not read. Touches no app and writes no file. |
| `handsfree_set_selected_and_traverse` | Sets `kAXSelectedAttribute` on the element named by `ref` or under `x`/`y` (`selected`, default `true`). For table rows and sidebar entries. |
| `handsfree_drag_and_traverse` | Drags with the left button from `fromX`/`fromY` to `toX`/`toY` over `duration` seconds (default 0.5). |
| `handsfree_hover_and_traverse` | Moves the pointer over `x`/`y` without clicking, to reveal tooltips and hover menus. |
| `handsfree_refresh_traversal` | Only traverses the tree of the app identified by `pid`, with no action. |
| `handsfree_find` | Searches the app's elements by `text` (part of it, any case), `role` (from its start) or both, and answers the matching dump lines inline, `#id` included: for clients that cannot read the dump file. `onlyVisible` (default `true`), `limit` (default 30, max 200). Writes no file and takes no screenshot. |

All tools except `handsfree_open_application_and_traverse`, `handsfree_list_apps` and `handsfree_clipboard` take the target `pid`. Calls run one at a time (all but `handsfree_list_apps`), even when the client sends them together: a call with `waitFor` holds the next one until it ends.

For element-based clicks, `requireUniqueMatch: true` rejects multiple matches, including matches outside the visible area. The error lists candidates in ranking order with their roles and coordinates. Choose one from that list and retry with coordinates, for example `{"pid": 123, "x": 100, "y": 200, "width": 80, "height": 30}`. This option cannot be used with coordinate clicks. When omitted, the existing ranking chooses the first match.

If the action completed but saving the tree fails, the response has `isError: true` and a `file_error` describing the action result and write failure. It omits the unavailable file path, size and grep hint; do not repeat the action without checking its result.

**Common optional parameters** (accepted by every tool except `handsfree_list_apps`, `handsfree_clipboard` and `handsfree_find`):

- `includeScreenshot` (boolean): save a PNG of the target window. By default it is only saved by `handsfree_open_application_and_traverse` and when the call fails; pass `true` to always save one, `false` to never.
- `inlineScreenshot` (boolean): also put the window's PNG in the answer as a second item (an image, at most 1280 px wide; the saved file stays full size), for clients that cannot open files. It implies a capture, and an image costs tokens to read. Default `false`.
- `onlyVisibleElements` (boolean): keep only elements inside the app's windows, plus menus (smaller dump, same speed).
- `delayAfterAction` (number): delay in seconds after the action.
- `waitFor` (string): after the action, wait until an element containing this text appears. On timeout the call is an error and still returns the last dump.
- `waitForGone` (string): the opposite: wait until no element contains this text (a spinner, "Loading…"). Not together with `waitFor`. Same timeout and error on timeout.
- `waitTimeout` (number): seconds to wait for `waitFor` or `waitForGone` (default 5, max 15).

Responses are saved under `$TMPDIR/handsfree-mac/` (mode `0700`, files older than one day are pruned at startup and hourly). Each line is one element: `[AXButton (button)] "Open" x:680 y:520 w:80 h:30 visible #e42`. State tokens follow `visible`, only when not default: disabled, focused, selected, checked, unchecked, mixed, expanded, value:N. A state change shows in a diff as `~ [AXCheckBox] "Wi-Fi" | state: 'unchecked' -> 'checked'`.

Each line ends with the element's id, `#e42`: pass it as `ref` to click, press_ax, set_value and set_selected instead of coordinates. It names the element itself, wherever it has moved. A ref lasts while the element keeps appearing in the app's reads; a stale one is an error that asks for a new read. With `ref` or `element`, a click goes through the accessibility API when the element takes AXPress, without taking the user's focus or moving the pointer; the summary's `method:` line says `ax-press` or `synthetic-click`, and `synthetic: true` forces a mouse click. press_ax, set_value and set_selected never activate the app. When more than 10 elements only moved, a diff gives their count instead of listing them.

For the full, always up-to-date schemas see `llms.txt` or ask the server for its tool list.

## Development

Requires Xcode and [mise](https://mise.jdx.dev), which pins the other dev tools (SwiftLint, actionlint, ShellCheck) in `mise.toml`.

```bash
mise install   # install pinned dev tools
make hooks     # git hooks: pre-commit (branch name, swift-format, SwiftLint, actionlint), commit-msg, pre-push
make fmt       # format Sources and Tests with swift-format
make verify    # fmt-check + lint + lint-actions + test
mise run ci    # what CI runs: the checks above plus a release build
```

Use `python3 scripts/test_mcp.py` to exercise a freshly built server end to end.

### Conventions

- **Branches** follow [Conventional Branch](https://conventional-branch.github.io/): `feat/...`, `fix/...`, `chore/...` (see `scripts/verify-branch.sh`).
- **Commits and PR titles** follow [Conventional Commits](https://www.conventionalcommits.org/). Breaking changes use `!` or a `BREAKING CHANGE:` footer.

### CI

`.github/workflows/ci.yml` runs on every push to `main` and every pull request:

- `pr-checks` (pull requests only): branch name, PR title and commit messages.
- `quality`: swift-format, SwiftLint, actionlint, tests and a release build.

These job ids are the check names required by the `main` ruleset; do not rename them without updating it. Dependabot (`.github/dependabot.yml`) updates GitHub Actions and Swift dependencies weekly, and the `Mise tools` workflow opens a weekly PR bumping the tools pinned in `mise.toml`.

### Releases

Releases are automated with [semantic-release](https://semantic-release.gitbook.io/). Every push to `main` with a `feat`, `fix` or breaking commit bumps the version, commits the changelog as `chore(release): X [skip ci]`, tags it and creates the GitHub release; the workflow then uploads universal binaries to that release and updates the formula in [Diaszano/homebrew-tap](https://github.com/Diaszano/homebrew-tap). The workflows authenticate as a GitHub App, which needs the `RELEASE_APP_ID` repository variable and the `RELEASE_APP_PRIVATE_KEY` secret (plus `HOMEBREW_TAP_TOKEN` to publish the formula).

## Credits

Originally forked from [mediar-ai/mcp-server-macos-use](https://github.com/mediar-ai/mcp-server-macos-use). The input, app opening and point-based accessibility code is adapted from [`MacosUseSDK`](https://github.com/mediar-ai/MacosUseSDK) (MIT, see `LICENSES/MacosUseSDK.txt`).

## License

Business Source License 1.1. See [`LICENSE`](LICENSE).

## Support

Open an issue at https://github.com/Diaszano/handsfree-mac/issues.
