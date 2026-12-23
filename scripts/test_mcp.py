#!/usr/bin/env python3
"""
MCP client test script for handsfree-mac.

Spawns the built server, communicates over stdio using JSON-RPC,
and exercises the tools without needing Claude Code or manual reconnect.

Usage (from project root):
    python3 scripts/test_mcp.py
    python3 scripts/test_mcp.py --test tools
    python3 scripts/test_mcp.py --test cap
    python3 scripts/test_mcp.py --test click --app Messages --search "Krishna"
"""

import json
import os
import subprocess
import sys
import threading
import time
import argparse
import base64
import queue
import re
import tempfile
from typing import Any, Optional

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER_BIN = os.path.join(PROJECT_ROOT, ".build", "debug", "handsfree-mac")


# ---------------------------------------------------------------------------
# Low-level MCP client (binary, newline-delimited JSON-RPC over stdio)
# ---------------------------------------------------------------------------

class MCPClient:
    def __init__(self, binary: str, timeout: float = 30.0, argv0: Optional[str] = None, cwd: Optional[str] = None):
        print(f"[client] Spawning server: {binary}", flush=True)
        if not os.path.exists(binary):
            raise FileNotFoundError(f"Server binary not found: {binary}")
        self.timeout = timeout
        self.proc = subprocess.Popen(
            [argv0 or binary],
            executable=binary,
            cwd=cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self._id = 0
        self._stderr_lines: list[str] = []
        threading.Thread(target=self._drain_stderr, daemon=True).start()
        print(f"[client] Server PID: {self.proc.pid}", flush=True)

    def _drain_stderr(self):
        assert self.proc.stderr is not None
        for line in self.proc.stderr:
            decoded = line.decode("utf-8", errors="replace").rstrip()
            self._stderr_lines.append(decoded)

    def _next_id(self) -> int:
        self._id += 1
        return self._id

    def send(self, method: str, params: Optional[dict] = None, notify: bool = False) -> Optional[dict]:
        msg: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if not notify:
            msg["id"] = self._next_id()
        if params is not None:
            msg["params"] = params

        data = (json.dumps(msg) + "\n").encode("utf-8")
        assert self.proc.stdin is not None
        self.proc.stdin.write(data)
        self.proc.stdin.flush()

        if notify:
            return None

        return self._read_response()

    def _read_response(self) -> dict:
        assert self.proc.stdout is not None
        result_q: queue.Queue = queue.Queue()

        def reader():
            try:
                while True:
                    line = self.proc.stdout.readline()
                    if not line:
                        result_q.put(RuntimeError("Server closed stdout"))
                        return
                    line = line.strip()
                    if line:
                        result_q.put(json.loads(line.decode("utf-8")))
                        return
            except Exception as e:
                result_q.put(e)

        t = threading.Thread(target=reader, daemon=True)
        t.start()
        try:
            result = result_q.get(timeout=self.timeout)
        except queue.Empty:
            raise TimeoutError(f"No response from server after {self.timeout}s")
        if isinstance(result, Exception):
            raise result
        return result

    def initialize(self) -> dict:
        print("[client] → initialize", flush=True)
        resp = self.send("initialize", {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "test-client", "version": "1.0"},
        })
        print("[client] ← initialize OK", flush=True)
        self.send("notifications/initialized", notify=True)
        return resp

    def list_tools(self) -> list:
        print("[client] → tools/list", flush=True)
        resp = self.send("tools/list", {})
        tools = resp.get("result", {}).get("tools", [])
        print(f"[client] ← tools/list: {len(tools)} tools", flush=True)
        return tools

    def call_tools_concurrently(self, calls: list, gap: float = 0) -> list:
        """Sends every tools/call, `gap` seconds apart, before reading any answer, so the server has them all at once."""
        assert self.proc.stdin is not None
        ids = []
        for name, arguments in calls:
            print(f"[client] → tools/call (together) {name} {arguments}", flush=True)
            ids.append(self._next_id())
            msg = {"jsonrpc": "2.0", "id": ids[-1], "method": "tools/call",
                   "params": {"name": name, "arguments": arguments}}
            self.proc.stdin.write((json.dumps(msg) + "\n").encode("utf-8"))
            self.proc.stdin.flush()
            time.sleep(gap)
        answers: dict = {}
        while len(answers) < len(ids):
            resp = self._read_response()
            if resp.get("id") in ids:
                content = resp.get("result", {}).get("content", [])
                answers[resp["id"]] = ToolResult(content[0].get("text", "") if content else "")
        self.answer_order = [ids.index(i) for i in answers]
        return [answers[i] for i in ids]

    def call_tool(self, name: str, arguments: dict) -> "ToolResult":
        print(f"[client] → tools/call {name} {arguments}", flush=True)
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        result = resp.get("result", {})
        content = result.get("content", [])
        text = content[0].get("text", "") if content else ""
        print(f"[client] ← tools/call {name} done", flush=True)
        parsed = ToolResult(text)
        parsed.images = [c for c in content if c.get("type") == "image"]
        return parsed

    def close(self):
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
            self.proc.wait(timeout=5)
        except Exception:
            self.proc.kill()

    def dump_stderr(self, n: int = 30):
        if self._stderr_lines:
            print(f"\n[server stderr (last {n} lines)]:")
            for line in self._stderr_lines[-n:]:
                print(f"  {line}")


# ---------------------------------------------------------------------------
# Tool result parser — handles the compact summary format
# ---------------------------------------------------------------------------

class ToolResult:
    """Parses the compact text summary returned by MCP tools."""
    def __init__(self, text: str):
        self.raw = text
        self.images: list = []  # the answer's image items, when it has any
        self._fields = {}
        for line in text.split("\n"):
            if ": " in line and not line.startswith("  "):
                key, _, val = line.partition(": ")
                self._fields[key.strip()] = val.strip()

    @property
    def status(self) -> str:
        return self._fields.get("status", "unknown")

    @property
    def pid(self) -> Optional[int]:
        v = self._fields.get("pid")
        return int(v) if v else None

    @property
    def app(self) -> Optional[str]:
        return self._fields.get("app")

    @property
    def file(self) -> Optional[str]:
        return self._fields.get("file")

    @property
    def summary(self) -> str:
        return self._fields.get("summary", "")

    @property
    def error(self) -> Optional[str]:
        return self._fields.get("error") or self._fields.get("traversal_error")

    def load_full_text(self) -> list:
        """Load the flat text response file and parse element lines into dicts.
        Returns a list of element dicts with keys: role, text, x, y, width, height, in_viewport, prefix.
        """
        if not self.file or not os.path.exists(self.file):
            return []
        import re
        elements = []
        with open(self.file, "r") as f:
            for line in f:
                line = line.rstrip("\n")
                if not line or line.startswith("#"):
                    continue
                # Detect prefix: "+ ", "- ", "~ ", or " " (plain element)
                prefix = ""
                content = line
                if line.startswith("+ ") or line.startswith("- ") or line.startswith("~ "):
                    prefix = line[0]
                    content = line[2:]
                elif line.startswith(" "):
                    content = line.lstrip(" ")

                # Parse: [Role] "text" x:N y:N w:N h:N visible
                m = re.match(r'\[([^\]]+)\](?:\s+"([^"]*)")?(.*)$', content)
                if not m:
                    continue
                role = m.group(1)
                text = m.group(2) or ""
                rest = m.group(3)

                el = {"role": role, "text": text, "prefix": prefix}
                for kv in re.finditer(r'(x|y|w|h):(-?\d+)', rest):
                    key = kv.group(1)
                    val = int(kv.group(2))
                    if key == "w":
                        el["width"] = val
                    elif key == "h":
                        el["height"] = val
                    else:
                        el[key] = val
                el["in_viewport"] = "visible" in rest
                ref = re.search(r'#(e\d+)', rest)
                el["ref"] = ref.group(1) if ref else None
                elements.append(el)
        return elements

    def load_full_json(self) -> dict:
        """Compatibility shim: load flat text and wrap in the old JSON structure."""
        elements = self.load_full_text()
        if not elements:
            return {}
        # Check if it's a diff (has prefixed elements) or full traversal
        has_diff = any(e.get("prefix") in ("+", "-", "~") for e in elements)
        if has_diff:
            added = [e for e in elements if e.get("prefix") == "+"]
            removed = [e for e in elements if e.get("prefix") == "-"]
            modified = [e for e in elements if e.get("prefix") == "~"]
            return {"diff": {"added": added, "removed": removed, "modified": modified}}
        else:
            # Strip prefix key for clean elements
            clean = [{k: v for k, v in e.items() if k != "prefix"} for e in elements]
            return {"traversal": {"elements": clean, "stats": {"truncated": len(clean) >= 2000}}}

    def __repr__(self):
        return f"ToolResult(status={self.status}, pid={self.pid}, app={self.app}, summary={self.summary!r})"


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def ok(msg: str):   print(f"  ✅ {msg}", flush=True)
def fail(msg: str): print(f"  ❌ {msg}", flush=True)
def info(msg: str): print(f"  ℹ️  {msg}", flush=True)

def section(title: str):
    print(f"\n{'='*60}", flush=True)
    print(f"  {title}", flush=True)
    print(f"{'='*60}", flush=True)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

def test_tools_list(client: MCPClient) -> bool:
    section("Test: tools/list")
    tools = client.list_tools()
    expected = {
        "handsfree_open_application_and_traverse",
        "handsfree_list_apps",
        "handsfree_click_and_traverse",
        "handsfree_type_and_traverse",
        "handsfree_press_key_and_traverse",
        "handsfree_scroll_and_traverse",
        "handsfree_set_value_and_traverse",
        "handsfree_press_ax_and_traverse",
        "handsfree_set_selected_and_traverse",
        "handsfree_drag_and_traverse",
        "handsfree_hover_and_traverse",
        "handsfree_refresh_traversal",
        "handsfree_find",
    }
    found = {t["name"] for t in tools}
    missing = expected - found
    extra = found - expected
    if not missing:
        ok(f"All {len(expected)} expected tools present")
    else:
        fail(f"Missing tools: {missing}")
    if extra:
        info(f"Extra tools: {extra}")
    return len(missing) == 0


def test_open_app(client: MCPClient, app: str = "TextEdit") -> Optional[int]:
    section(f"Test: open {app}")
    result = client.call_tool("handsfree_open_application_and_traverse", {"identifier": app})

    if result.status == "error":
        fail(f"Error: {result.error}")
        return None

    ok(f"Opened {result.app!r} (PID: {result.pid})")
    info(f"Summary: {result.summary}")

    # Verify full JSON file was written
    data = result.load_full_json()
    if data:
        elements = data.get("traversal", {}).get("elements", [])
        stats = data.get("traversal", {}).get("stats", {})
        ok(f"Full JSON: {len(elements)} elements, truncated={stats.get('truncated', False)}")
    else:
        fail("Could not load full JSON response file")

    return result.pid


def test_click(client: MCPClient, pid: int, search: Optional[str] = None) -> bool:
    section(f"Test: click {'matching ' + repr(search) if search else 'first interactable'}")

    # Get current state
    result = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
    data = result.load_full_json()
    elements = data.get("traversal", {}).get("elements", [])

    if not elements:
        fail("No elements from refresh")
        return False

    candidate = None

    if search:
        needle = search.lower()
        for e in elements:
            text = (e.get("text") or "").lower()
            if needle in text and e.get("in_viewport"):
                candidate = e
                break
        if not candidate:
            fail(f"No in-viewport element matching {search!r}")
            return False
    else:
        for e in elements:
            role = e.get("role", "")
            if (e.get("in_viewport") and e.get("text", "").strip()
                    and e.get("width") and e.get("height")
                    and ("Button" in role or "StaticText" in role)):
                candidate = e
                break

    if not candidate:
        fail("No suitable clickable element found")
        return False

    x, y = candidate["x"], candidate["y"]
    w, h = candidate.get("width", 0), candidate.get("height", 0)
    text = (candidate.get("text") or "")[:60]
    info(f"Clicking: {candidate.get('role')} | {text!r} | ({x},{y}) {w}x{h}")

    result = client.call_tool("handsfree_click_and_traverse", {
        "pid": pid, "x": x, "y": y, "width": w, "height": h,
    })

    if result.status != "success":
        fail(f"Click failed: {result.error}")
        return False
    ok(f"Click succeeded: {result.summary}")

    if search:
        # Clicking by `element` already traverses to find it: that traversal must double as the diff's "before".
        # Count the server's tree reads: the search and the one after the action. A third is a redundant
        # "before" (stderr is drained by a thread, so wait a moment).
        marker = "log: traversal pid "
        before = sum(marker in line for line in client._stderr_lines)
        result = client.call_tool("handsfree_click_and_traverse", {"pid": pid, "element": search})
        time.sleep(0.5)
        extra = sum(marker in line for line in client._stderr_lines) - before - 2
        if result.status != "success":
            fail(f"Click by element failed: {result.error}")
            return False
        if extra > 0:
            fail(f"Click by element ran {extra} redundant pre-action traversal(s)")
            return False
        # The client prints its own requests elsewhere: these lines are the server's
        if any("click_and_traverse:" in line and search in line for line in client._stderr_lines):
            fail("The server logged the text it searched for")
            return False
        if "No diff" in result.summary:
            fail(f"Click by element lost its diff: {result.summary}")
            return False
        ok("Click by element reuses the search traversal")
    return True


def frontmost_app() -> str:
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    return subprocess.run(["lsappinfo", "info", "-only", "name", asn], capture_output=True, text=True).stdout.strip()


def watch_front(call):
    """Runs `call`; returns its result and every app seen frontmost meanwhile (sampled every 50 ms).
    Before and after alone would miss "activated, then restored"."""
    seen, done = set(), threading.Event()

    def watch():
        while not done.is_set():
            seen.add(frontmost_app())
            time.sleep(0.05)

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    result = call()
    done.set()
    watcher.join()
    seen.add(frontmost_app())
    return result, seen


def test_clipboard(client: MCPClient, pid: int) -> bool:
    """Write then read the clipboard as text; puts the user's own text back afterwards (text only)."""
    section("Test: clipboard")
    held = subprocess.run(["osascript", "-e", "clipboard info"], capture_output=True, text=True).stdout
    if any(kind in held for kind in ("picture", "furl", "PNG", "TIFF", "JPEG", "PDF", "alias")):
        info("Skipped: the clipboard holds an image or a file, which this test could not put back")
        return True
    saved = subprocess.run(["pbpaste"], capture_output=True).stdout
    try:
        text = f"handsfree-clipboard-{time.time()}\nsegunda linha"
        written = client.call_tool("handsfree_clipboard", {"action": "write", "text": text})
        pasted = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
        read = client.call_tool("handsfree_clipboard", {"action": "read"})
        bad = client.call_tool("handsfree_clipboard", {"action": "copy"})
        checks = [
            ("write replaces the clipboard", written.status == "success" and pasted == text),
            ("read returns the text", read.raw.endswith("text:\n" + text) and f"characters: {len(text)}" in read.raw),
            ("the response names no file", "file:" not in read.raw and "screenshot:" not in read.raw),
            ("an unknown action is an error", "'action' must be 'read' or 'write'." in bad.raw),
        ]
        for label, condition in checks:
            (ok if condition else fail)(label)
        return all(condition for _, condition in checks)
    finally:
        subprocess.run(["pbcopy"], input=saved)


def test_menu(client: MCPClient, pid: int) -> bool:
    """Menu by path on the app under test (TextEdit), found by shortcut so the system language does not matter."""
    section("Test: menu by path")
    passed = True

    def check(condition: bool, label: str):
        nonlocal passed
        (ok if condition else fail)(label)
        passed = passed and condition

    def menu(path):
        return client.call_tool("handsfree_menu_and_traverse", {"pid": pid, "path": path})

    def items(path) -> list:
        result = menu(path)
        return open(result.file).read().splitlines() if result.file and result.status == "success" else []

    def with_shortcut(shortcut: str):
        """(menu title, item title) of the item with this shortcut."""
        for top in items([]):
            top = top.removesuffix(" ▸")
            for line in items([top]):
                words = line.split(" ")
                if shortcut in words[1:]:
                    return top, " ".join(words[:words.index(shortcut, 1)])
        return None

    subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
    time.sleep(0.7)
    front = frontmost_app()
    result, seen = watch_front(lambda: menu([]))
    bar = open(result.file).read().splitlines() if result.file else []
    check(result.status == "success" and len(bar) >= 4 and "Menu bar (" in result.raw,
          f"an empty path lists the menu bar ({len(bar)} menus)")
    check(seen == {front}, f"listing leaves the front app alone (saw {sorted(seen)})")

    def press_wrap():
        """Presses TextEdit's Wrap to Page / Wrap to Window (⇧⌘W). A background app's menu is stale: the title
        listed may be the other one, which the failed call (it activates the app) refreshes."""
        for _ in range(2):
            found = with_shortcut("⇧⌘W")
            if not found:
                return None, None, None
            before = frontmost_app()
            result = menu(list(found))
            if "No menu item" not in result.raw:
                break
        return found, result, before

    # A document command: disabled while the app is in the background, so this press activates the app
    found, result, before = press_wrap()
    if not found:
        info("Skipped the press checks: no item with ⇧⌘W (not TextEdit?)")
    else:
        top, title = found
        check(result.status == "success" and f"Menu: {top} > {title}." in result.raw,
              f"pressing '{top} > {title}' succeeds ({result.raw.split('summary:')[-1][-220:].strip()!r})")
        check("the app was activated for this call" in result.raw and frontmost_app() == before,
              f"a command disabled in the background activates the app, then gives the front back ({frontmost_app()})")
        check(" added" in result.raw or " modified" in result.raw, "the item took effect: the window changed")
        press_wrap()  # put the document back as it was
        loose = menu([top.upper()])
        check(loose.status == "success" and f"Menu: {top} (" in loose.raw,
              "titles match ignoring case, and the summary spells them as the app does")

    # An app-level command stays enabled in the background: pressed without activating anything
    def checked_item():
        for top in items([]):
            top = top.removesuffix(" ▸")
            for line in items([top]):
                if line.endswith(" ✓"):
                    return [top, line.removesuffix(" ✓")]
        return None

    toggle = checked_item()  # TextEdit: View > Use Dark Background for Windows
    if toggle:
        # The presses above brought the app to the front; for 5 s after that the server does not trust its
        # background menu and would activate it again
        time.sleep(5.5)
        before = frontmost_app()
        result, seen = watch_front(lambda: menu(toggle))
        check(result.status == "success" and "activated" not in result.raw and seen == {before},
              f"'{' > '.join(toggle)}' is pressed with the app in the background (saw {sorted(seen)})")
        menu(toggle)  # toggle back
    else:
        info("Skipped the background press: no checked item")

    apple = menu(["Apple"])
    check(apple.status != "success" and not any(l.startswith("Apple") for l in bar),
          "the Apple menu (Shut Down, Restart, Log Out) is out of reach")
    missing = menu(["NoSuchMenu-zzz"])
    check("No menu item 'NoSuchMenu-zzz' in the menu bar. Available:" in missing.raw, "a wrong title lists the available ones")
    bad = client.call_tool("handsfree_menu_and_traverse", {"pid": pid, "path": "x"})
    check("'path' must be an array of strings." in bad.raw, "a path that is not a list is an error")
    return passed


def test_window(client: MCPClient, pid: int) -> bool:
    """Moves, resizes, minimizes and restores the window with another app in front, then raises it."""
    section("Test: window actions")

    def window() -> dict:
        return _first(_elements(client, pid), "AXWindow")

    def act(action: str, **extra):
        return client.call_tool("handsfree_window_and_traverse", {"pid": pid, "action": action, **extra})

    subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
    time.sleep(0.8)
    start = window()
    front = _frontmost()
    moved = act("move", x=start["x"] + 40, y=start["y"] + 30)
    after_move = window()
    resized = act("resize", width=start["width"] - 50, height=start["height"] - 40,
                  ref=_first(_elements(client, pid), "AXTextArea")["ref"])
    after_resize = window()
    tiny = act("resize", width=10, height=10)
    minimized = act("minimize")
    restored = act("restore")
    act("resize", width=start["width"], height=start["height"])
    act("move", x=start["x"], y=start["y"])
    back = window()
    wrong = act("move", x=0, y=0, title="No Such Window zzz")
    bad = act("zoom")
    menu_bar = next(e for e in _elements(client, pid) if e["role"].startswith("AXMenuBarItem") and "ref" in e)
    outside = act("minimize", ref=menu_bar["ref"])
    still_front = _frontmost()
    # close, on a second, empty document: also the one case here with two windows to tell apart by title.
    # Windows are counted through System Events: TextEdit's own AppleScript list keeps a closed window while
    # the app is in the background (measured: System Events and the window server drop it at once).
    def names() -> list:
        out = subprocess.run(["osascript", "-e", 'tell application "TextEdit" to get name of windows'],
                             capture_output=True, text=True).stdout.strip()
        return [n for n in out.split(", ") if n]

    def count() -> str:
        script = 'tell application "System Events" to get count of windows of process "TextEdit"'
        return subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()

    before_count, before_names = count(), names()
    subprocess.run(["osascript", "-e", 'tell application "TextEdit" to make new document'], check=True)
    time.sleep(0.8)
    new_names = [n for n in names() if n not in before_names]
    closed = act("close", title=new_names[0]) if len(new_names) == 1 else None
    after_close = count()
    removed = closed.load_full_text() if closed is not None else []
    front_after_close = _frontmost()
    raised = act("raise")
    front_after_raise = _frontmost()
    # Later tests, and the next run's refresh test, need the app in the background again
    subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
    checks = [
        ("move puts the window where asked", "moved to (" in moved.raw
         and (after_move["x"], after_move["y"]) == (start["x"] + 40, start["y"] + 30)),
        ("resize by the ref of an element inside the window", "resized to " in resized.raw
         and (after_resize["width"], after_resize["height"]) == (start["width"] - 50, start["height"] - 40)),
        ("a size the app refuses is reported", "note: Asked for 10×10; the app kept " in tiny.raw),
        ("minimize and restore", ": minimized." in minimized.raw and ": restored." in restored.raw),
        ("the frame is back where it started",
         all(back[k] == start[k] for k in ("x", "y", "width", "height"))),
        ("an unknown title is an error that lists the windows", "No window titled" in wrong.raw and "Windows:" in wrong.raw),
        ("an unknown action is an error", "'action' must be one of" in bad.raw),
        ("a ref outside every window is an error", "is not inside a window." in outside.raw),
        (f"none of that changed the front app ({front!r} -> {still_front!r})", front == still_front and front != ""),
        (f"close by title closes that window only ({new_names}; windows {before_count} -> {after_close})",
         closed is not None and ": closed." in closed.raw and after_close == before_count
         and front_after_close == front),
        ("the diff shows the window going away",
         any(e["prefix"] == "-" and e["role"].startswith("AXWindow") for e in removed)),
        (f"raise brings the app to the front (front is {front_after_raise!r})",
         ": raised." in raised.raw and front_after_raise != front),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_electron(client: MCPClient) -> bool:
    """The first read of an Electron app already has its window's content. Opens Bruno, when installed and not
    already running (a running one may have been read before: nothing to prove), and quits it afterwards."""
    section("Test: first read of an Electron app (Bruno)")
    running = subprocess.run(["pgrep", "-x", "Bruno"], capture_output=True).returncode == 0
    if not os.path.isdir("/Applications/Bruno.app") or running:
        info("Skipped: needs Bruno installed and not running")
        return True
    subprocess.run(["open", "-g", "-a", "Bruno"], check=True)
    try:
        time.sleep(8)
        pid = int(subprocess.run(["pgrep", "-x", "Bruno"], capture_output=True, text=True).stdout.split()[0])

        def read():
            start = time.time()
            result = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
            framed = [l for l in open(result.file).read().splitlines() if " x:" in l] if result.file else []
            return len(framed), time.time() - start

        first, first_time = read()
        second, second_time = read()
        checks = [
            (f"the first read has the window's content ({first} positioned elements in {first_time:.1f}s)",
             first >= 50 and first_time < 3.5),
            (f"the second read does not wait again ({second} elements in {second_time:.1f}s)",
             second >= 50 and second_time < 2),
        ]
        for label, condition in checks:
            (ok if condition else fail)(label)
        return all(condition for _, condition in checks)
    finally:
        subprocess.run(["osascript", "-e", 'tell application "Bruno" to quit'])


def test_refresh(client: MCPClient, pid: int) -> bool:
    section("Test: refresh_traversal")
    front_before = frontmost_app()
    target = subprocess.run(["lsappinfo", "info", "-only", "name", "-pid", str(pid)],
                            capture_output=True, text=True).stdout.strip()
    if target == front_before:
        fail(f"Refresh target is already frontmost ({front_before}): the test cannot see a focus change")
        return False
    result, seen = watch_front(lambda: client.call_tool("handsfree_refresh_traversal", {"pid": pid}))
    if seen != {front_before}:
        fail(f"Refresh touched focus: front app was {sorted(seen)} during the call, expected only {front_before}")
        return False

    if result.status != "success":
        fail(f"Refresh failed: {result.error}")
        return False

    data = result.load_full_json()
    elements = data.get("traversal", {}).get("elements", [])
    stats = data.get("traversal", {}).get("stats", {})

    ok(f"Refresh: {len(elements)} elements, {stats.get('visible_elements_count', '?')} visible")
    return True


def test_type(client: MCPClient, pid: int) -> bool:
    section("Test: type_and_traverse")
    result = client.call_tool("handsfree_type_and_traverse", {
        "pid": pid, "text": "hello test",
    })
    if result.status == "success":
        ok(f"Type succeeded: {result.summary}")
        return True
    else:
        fail(f"Type failed: {result.error}")
        return False


def test_press_key(client: MCPClient, pid: int) -> bool:
    section("Test: press_key_and_traverse")
    # Press Escape — safe, doesn't destructively change state
    result = client.call_tool("handsfree_press_key_and_traverse", {
        "pid": pid, "keyName": "Escape",
    })
    if result.status == "success":
        ok(f"Press key succeeded: {result.summary}")
        return True
    else:
        fail(f"Press key failed: {result.error}")
        return False


def _elements(client: MCPClient, pid: int) -> list:
    return client.call_tool("handsfree_refresh_traversal", {"pid": pid}).load_full_text()


def _first(elements: list, role: str, text: str = "") -> Optional[dict]:
    """First element with a frame whose role starts with `role` and whose text contains `text`."""
    return next((e for e in elements if e["role"].startswith(role) and text in e["text"] and "width" in e), None)


def _box(e: dict) -> dict:
    return {"x": e["x"], "y": e["y"], "width": e["width"], "height": e["height"]}


def test_modifiers(client: MCPClient, pid: int) -> bool:
    """Typing after a modified key press must type, not fire shortcuts (the modifier used to stay held)."""
    section("Test: typing after Command+A")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": "base"})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    client.call_tool("handsfree_press_key_and_traverse", {"pid": pid, "keyName": "a", "modifierFlags": ["Command"]})
    client.call_tool("handsfree_type_and_traverse", {"pid": pid, "text": "zq7x"})  # not a word: autocorrect leaves it alone
    text = (_first(_elements(client, pid), "AXTextArea") or {}).get("text", "")
    if text.lower() == "zq7x":
        ok("Command+A then typing replaced the text")
        return True
    fail(f"Expected the field to hold 'zq7x', got {text!r}")
    return False


def test_ax_tools(client: MCPClient, pid: int) -> bool:
    section("Test: set_value / press_ax")
    elements = _elements(client, pid)
    area = _first(elements, "AXTextArea")
    toggle = _first([e for e in elements if e["in_viewport"]], "AXCheckBox")
    if not area or not toggle:
        info("Skipped: needs a text area and a checkbox (TextEdit)")
        return True
    passed = True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": "l1\nl2"})
    text = (_first(_elements(client, pid), "AXTextArea") or {}).get("text", "")
    if text == "l1\\nl2":
        ok("set_value wrote two lines; the dump keeps them on one element line")
    else:
        fail(f"Expected the dump to show 'l1\\nl2' on one line, got {text!r}")
        passed = False
    for _ in range(2):  # twice: leave the toggle as it was
        result = client.call_tool("handsfree_press_ax_and_traverse", {"pid": pid, **_box(toggle)})
        if result.status != "success":
            fail(f"press_ax failed: {result.raw[:200]}")
            passed = False
    if passed:
        ok("press_ax succeeded")

    # By ref, and without taking the user's focus
    def check(condition: bool, label: str):
        nonlocal passed
        (ok if condition else fail)(label)
        passed = passed and condition

    front = frontmost_app()
    elements = _elements(client, pid)
    area = _first(elements, "AXTextArea")
    toggle = _first([e for e in elements if e["in_viewport"]], "AXCheckBox")
    check(bool(area["ref"] and toggle["ref"]), f"dump lines carry ids ({area['ref']}, {toggle['ref']})")
    result, seen = watch_front(lambda: client.call_tool(
        "handsfree_set_value_and_traverse", {"pid": pid, "ref": area["ref"], "value": "by ref"}))
    text = (_first(_elements(client, pid), "AXTextArea") or {}).get("text", "")
    check(result.status == "success" and text == "by ref", f"set_value by ref wrote the text (got {text!r})")
    check(seen == {front}, f"set_value by ref left the front app alone (saw {sorted(seen)})")
    check(f"on #{area['ref']}" in (result.summary or ""), f"summary names the ref ({result.summary!r})")
    for _ in range(2):
        result, seen = watch_front(lambda: client.call_tool(
            "handsfree_press_ax_and_traverse", {"pid": pid, "ref": "#" + toggle["ref"]}))
        check(result.status == "success" and seen == {front},
              f"press_ax by ref worked and left the front app alone (saw {sorted(seen)})")
    result, seen = watch_front(lambda: client.call_tool(
        "handsfree_press_ax_and_traverse", {"pid": pid, **_box(toggle)}))
    check(seen == {front}, f"press_ax by coordinate left the front app alone (saw {sorted(seen)})")
    client.call_tool("handsfree_press_ax_and_traverse", {"pid": pid, **_box(toggle)})  # put the toggle back
    result = client.call_tool("handsfree_press_ax_and_traverse", {"pid": pid, "ref": "e999999"})
    check("ref e999999 is not in the last read" in result.raw, "a stale ref is an error naming the ref")
    result = client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, "value": "x"})
    check("Either 'ref' or both 'x' and 'y' must be provided" in result.raw, "no ref and no x/y is an error")

    # click by ref: accessibility when the element takes AXPress, the mouse otherwise
    def refs():
        now = _elements(client, pid)
        return _first(now, "AXTextArea")["ref"], _first([e for e in now if e["in_viewport"]], "AXCheckBox")["ref"]

    area_ref, toggle_ref = refs()
    for _ in range(2):  # twice: leave the toggle as it was
        result, seen = watch_front(lambda: client.call_tool(
            "handsfree_click_and_traverse", {"pid": pid, "ref": toggle_ref}))
        check("method: ax-press" in result.raw and seen == {front},
              f"click by ref on a checkbox presses it without taking focus (saw {sorted(seen)})")
    result = client.call_tool("handsfree_click_and_traverse", {"pid": pid, "ref": area_ref})
    check("method: synthetic-click" in result.raw, "click by ref on a text area (no AXPress) uses the mouse")
    # A bad argument must fail the call before anything is pressed: the retry would press twice
    def toggle_state() -> str:
        now = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
        return next((l for l in open(now.file).read().splitlines() if l.rstrip().endswith("#" + toggle_ref)), "")

    area_ref, toggle_ref = refs()
    state = toggle_state()
    result = client.call_tool("handsfree_click_and_traverse", {
        "pid": pid, "ref": toggle_ref, "pressKey": "a", "pressKeyModifiers": ["Bogus"]})
    check("Bogus" in result.raw and toggle_state() == state, "a bad modifier fails the click before it presses")
    result = client.call_tool("handsfree_click_and_traverse", {"pid": pid, "ref": toggle_ref, "doubleClick": True})
    check("method: synthetic-click" in result.raw, "a double click by ref uses the mouse")
    return passed


def test_invalid_modifier(client: MCPClient, pid: int) -> bool:
    section("Test: unknown modifier is rejected")
    result = client.call_tool("handsfree_press_key_and_traverse", {
        "pid": pid, "keyName": "a", "modifierFlags": ["Meta"],
    })
    if "Unknown modifier 'Meta'" in result.raw:
        ok("Unknown modifier rejected")
        return True
    fail(f"Expected an 'Unknown modifier' error, got: {result.raw[:200]}")
    return False


def _frontmost() -> str:
    script = 'tell application "System Events" to get name of first process whose frontmost is true'
    return subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()


def test_inline_screenshot(client: MCPClient, pid: int) -> bool:
    section("Test: inlineScreenshot")
    plain = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
    inline = client.call_tool("handsfree_refresh_traversal", {"pid": pid, "inlineScreenshot": True})
    image = inline.images[0] if inline.images else {}
    png = base64.b64decode(image.get("data", ""))
    width = int.from_bytes(png[16:20], "big") if png[:8] == b"\x89PNG\r\n\x1a\n" else 0
    checks = [
        ("without the flag the answer has no image", not plain.images),
        ("with it the answer has one image item", len(inline.images) == 1),
        ("the image is a PNG", image.get("mimeType") == "image/png" and width > 0),
        (f"the image is at most 1280 px wide ({width})", 0 < width <= 1280),
        ("the saved screenshot is still listed", "screenshot:" in inline.raw),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_wait_for_gone(client: MCPClient, pid: int) -> bool:
    section("Test: waitForGone")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    marker = "gonemark7"
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": marker})
    gone = client.call_tool("handsfree_set_value_and_traverse",
                            {"pid": pid, **_box(area), "value": "other", "waitForGone": marker})
    stays = client.call_tool("handsfree_refresh_traversal", {"pid": pid, "waitForGone": "other", "waitTimeout": 1})
    both = client.call_tool("handsfree_refresh_traversal", {"pid": pid, "waitFor": "a", "waitForGone": "b"})
    checks = [
        ("waitForGone returns once the text is gone", f"wait: '{marker}' disappeared" in gone.raw),
        ("text that stays times out as an error", "to disappear" in stays.raw and stays.status == "error"),
        ("waitFor with waitForGone is an error", "not both" in both.raw),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_background_key(client: MCPClient, pid: int) -> bool:
    section("Test: press_key background")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    before = _frontmost()
    # Shortcuts are ignored by most background apps (only Chrome took them): a plain key is what this app takes
    result = client.call_tool("handsfree_press_key_and_traverse", {"pid": pid, "keyName": "z", "background": True})
    after = _frontmost()
    text = (_first(_elements(client, pid), "AXTextArea") or {}).get("text", "")
    checks = [
        ("the summary says method: pid-event", "method: pid-event" in result.raw),
        ("the key reached the app", text.lower() == "z"),
        (f"frontmost app unchanged ({before!r})", before == after and before != ""),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_find(client: MCPClient, pid: int) -> bool:
    section("Test: find")
    before = _frontmost()
    result = client.call_tool("handsfree_find", {"pid": pid, "role": "AXMenuBarItem", "onlyVisible": False})
    after = _frontmost()
    nothing = client.call_tool("handsfree_find", {"pid": pid, "text": "no-such-text-zzz"})
    lines = result.raw.splitlines()
    checks = [
        ("answers 'found: n of total' inline", bool(lines) and lines[0].startswith("found: ")),
        ("a result line ends with a #e ref", any(l.rsplit(" ", 1)[-1].startswith("#e") for l in lines[1:])),
        ("no dump file written", "file:" not in result.raw),
        ("no match gives the hint", "nothing matches" in nothing.raw),
        (f"frontmost app unchanged ({before!r})", before == after and before != ""),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_list_apps(client: MCPClient, pid: int) -> bool:
    section("Test: list_apps")
    before = _frontmost()
    result = client.call_tool("handsfree_list_apps", {})
    after = _frontmost()
    lines = result.raw.splitlines()
    checks = [
        ("one app is marked [frontmost]", sum(l.startswith("pid:") and "[frontmost]" in l for l in lines) == 1),
        (f"the target app (pid {pid}) is listed with a window",
         any(l.startswith(f"pid:{pid} ") for l in lines) and any(l.startswith("  window ") for l in lines)),
        (f"frontmost app unchanged ({before!r})", before == after and before != ""),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_drag(client: MCPClient, pid: int) -> bool:
    """Drags the window by its title bar 120 px to the right and back."""
    section("Test: drag")

    def window() -> dict:
        return _first(_elements(client, pid), "AXWindow")

    start = window()
    grip = {"x": start["x"] + start["width"] // 2, "y": start["y"] + 14}
    result = client.call_tool("handsfree_drag_and_traverse", {
        "pid": pid, "fromX": grip["x"], "fromY": grip["y"], "toX": grip["x"] + 120, "toY": grip["y"],
    })
    moved = window()
    client.call_tool("handsfree_drag_and_traverse", {
        "pid": pid, "fromX": grip["x"] + 120, "fromY": grip["y"], "toX": grip["x"], "toY": grip["y"],
    })
    back = window()
    checks = [
        ("drag call succeeded", result.status == "success" and "Dragged (" in result.raw),
        (f"window moved right by {moved['x'] - start['x']} px (expected 100-140)", 100 <= moved["x"] - start["x"] <= 140),
        (f"dragging back returned it (off by {back['x'] - start['x']} px)", abs(back["x"] - start["x"]) <= 20),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_hover(client: MCPClient, pid: int) -> bool:
    section("Test: hover")
    target = _first([e for e in _elements(client, pid) if e["in_viewport"]], "AXCheckBox")
    if not target:
        info("Skipped: needs a checkbox (TextEdit)")
        return True
    result = client.call_tool("handsfree_hover_and_traverse", {"pid": pid, **_box(target), "delayAfterAction": 1.5})
    if result.status == "success" and "Hovered at" in result.raw:
        ok("hover succeeded")
        return True
    fail(f"hover failed: {result.raw[:200]}")
    return False


def test_paste(client: MCPClient, pid: int) -> bool:
    """Long text goes through the clipboard: fast, complete, and the user's clipboard comes back."""
    section("Test: long text is pasted, clipboard restored")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    subprocess.run(["pbcopy"], input="ORIGINAL", text=True, check=True)
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    start = time.time()
    result = client.call_tool("handsfree_type_and_traverse", {"pid": pid, "text": "x" * 1000})
    elapsed = time.time() - start
    script = 'tell application "TextEdit" to get count of characters of text of front document'
    typed = subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()
    time.sleep(1.5)  # the clipboard comes back a second after the call, once the app has pasted
    clipboard = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
    checks = [
        (f"call succeeded in {elapsed:.1f}s (typing would take 30s)", result.status == "success" and elapsed < 5),
        (f"field holds 1000 characters (got {typed})", typed == "1000"),
        (f"clipboard restored (got {clipboard[:20]!r})", clipboard == "ORIGINAL"),
    ]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_concurrent(client: MCPClient, pid: int) -> bool:
    """Two calls sent together run one after the other: the second must not take the app the first brought
    forward for the user's own, and give the focus back to it."""
    section("Test: simultaneous calls do not interleave")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    front = lambda: subprocess.run("lsappinfo info -only pid $(lsappinfo front)", shell=True,
                                   capture_output=True, text=True).stdout.strip()
    before = front()
    engaged = lambda: sum("InputGuard: engaging" in line for line in client._stderr_lines)
    engaged_before = engaged()
    # activate: true takes the path with the input guard and focus changes, where overlapping calls collide
    results = client.call_tools_concurrently([
        ("handsfree_type_and_traverse", {"pid": pid, "text": "a" * 10, "activate": True}),
        ("handsfree_type_and_traverse", {"pid": pid, "text": "b" * 10, "activate": True}),
    ])
    script = 'tell application "TextEdit" to get text of front document'
    text = subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()
    time.sleep(0.5)  # the focus is given back as the calls end; stderr is drained by a thread
    after = front()
    guards = engaged() - engaged_before
    pieces = ("a" * 10 + "b" * 10, "b" * 10 + "a" * 10)
    checks = [
        ("both calls succeeded", all(r.status == "success" for r in results)),
        # lower(): TextEdit capitalizes the first letter of a document
        (f"text typed in one piece per call (got {text!r})", text.lower() in pieces),
        (f"the user's front app is back ({before} -> {after})", after == before),
        # Overlapping calls share one guard: the first to end releases it while the other still types
        (f"each call engaged its own input guard (got {guards} for 2 calls)", guards == 2),
    ]
    # A clipboard write in the middle of a paste would be what the app pastes. Too rare to hit on purpose, so
    # check what rules it out: a write sent while another call holds the queue waits for it. The gap matters:
    # calls sent together may enter the queue in any order
    client.call_tools_concurrently([
        ("handsfree_refresh_traversal", {"pid": pid, "waitFor": "JAMAIS", "waitTimeout": 2}),
        ("handsfree_clipboard", {"action": "write", "text": "OUTRO"}),
    ], gap=0.5)
    checks.append(("a clipboard call waits for the one that holds the queue", client.answer_order == [0, 1]))
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tools_concurrently([
        ("handsfree_type_and_traverse", {"pid": pid, "text": "COLADO", "paste": True, "activate": True}),
        ("handsfree_clipboard", {"action": "write", "text": "OUTRO"}),
    ])
    time.sleep(1.5)
    text = subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()
    clipboard = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
    checks.append((f"the paste is not replaced by a clipboard write (got {text!r})", text == "COLADO"))
    checks.append((f"the write is what stays on the clipboard (got {clipboard!r})", clipboard == "OUTRO"))
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_bare_argv0() -> bool:
    """A server started by bare name (as through PATH) from another folder still finds screenshot-helper."""
    section("Test: screenshot works when the server is started by bare name")
    with tempfile.TemporaryDirectory() as elsewhere:
        client = MCPClient(SERVER_BIN, argv0="handsfree-mac", cwd=elsewhere)
        try:
            client.initialize()
            result = client.call_tool("handsfree_open_application_and_traverse", {"identifier": "TextEdit"})
        finally:
            client.close()
    passed = "screenshot:" in result.raw
    (ok if passed else fail)("the summary carries a screenshot path" if passed else f"no screenshot line: {result.raw[:300]}")
    return passed


def test_paste_then_close(client: MCPClient, pid: int) -> bool:
    """A client that closes right after a paste: the app still gets the text, the user the clipboard."""
    section("Test: the clipboard comes back when the server closes after a paste")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    subprocess.run(["pbcopy"], input="ORIGINAL", text=True, check=True)
    second = MCPClient(SERVER_BIN)
    try:
        second.initialize()
        second.call_tool("handsfree_type_and_traverse",
                         {"pid": pid, "text": "COLADO", "paste": True, "activate": True})
    finally:
        second.close()
    script = 'tell application "TextEdit" to get text of front document'
    text = subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()
    clipboard = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout

    # A call still in the queue when the client leaves must not act
    third = MCPClient(SERVER_BIN)
    third.initialize()
    started = time.time()
    for number, (name, arguments) in enumerate((
        ("handsfree_refresh_traversal", {"pid": pid, "waitFor": "JAMAIS", "waitTimeout": 8}),
        ("handsfree_clipboard", {"action": "write", "text": "TARDE"}),
    )):
        third.proc.stdin.write((json.dumps({
            "jsonrpc": "2.0", "id": 900 + number, "method": "tools/call",
            "params": {"name": name, "arguments": arguments}}) + "\n").encode())
        third.proc.stdin.flush()
        time.sleep(0.5)
    third.close()
    left = time.time() - started
    queued = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
    checks = [(f"a queued call does nothing once the client left (got {queued!r})", queued == "ORIGINAL"),
              (f"the server does not sit out the wait ({left:.1f} s)", left < 4),
              (f"the app got the text (got {text!r})", text == "COLADO"),
              (f"the clipboard is back (got {clipboard!r})", clipboard == "ORIGINAL")]
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_browser(client: MCPClient) -> bool:
    """Scroll direction and click auto-scroll against scripts/fixtures/long.html in Safari. Opens Safari."""
    section("Test: scrolling in a browser (Safari)")
    fixture = os.path.join(PROJECT_ROOT, "scripts", "fixtures", "long.html")
    subprocess.run(["open", "-a", "Safari", fixture], check=True)
    time.sleep(2)
    # Navigate again: a tab left over from an earlier run keeps its scroll position and loaded content
    reload = f'tell application "Safari" to set URL of front document to "file://{fixture}"'
    subprocess.run(["osascript", "-e", reload], check=True)
    time.sleep(2)
    pid = client.call_tool("handsfree_open_application_and_traverse", {"identifier": "Safari"}).pid

    def line(label: str, role: str = "AXButton") -> Optional[dict]:
        for _ in range(5):  # the web content is briefly missing from the tree right after a page update
            found = _first(_elements(client, pid), role, label)
            if found:
                return found
            time.sleep(0.4)
        return None

    def title() -> str:
        script = 'tell application "Safari" to get name of front document'
        return subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()

    window = _first(_elements(client, pid), "AXWindow")
    center = {"pid": pid, "x": window["x"] + window["width"] // 2, "y": window["y"] + window["height"] // 2}
    checks = []

    box = line("ESTADO", "AXCheckBox")
    toggled = client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(box)}) if box else None
    diff = open(toggled.file).read() if toggled and toggled.file else ""
    checks.append(("ticking a checkbox shows as a state change in the diff",
                   any(l.startswith("~") and "state: 'unchecked' -> 'checked'" in l for l in diff.splitlines())))
    checks.append(("the summary lists the state change",
                   bool(toggled and re.search(r"state: '(\w+ )*unchecked' -> '(\w+ )*checked'", toggled.raw))))

    loader = line("CARREGAR")
    result = client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(loader), "waitFor": "CARREGADO"})
    checks.append(("waitFor returns once late content appears", "wait: 'CARREGADO' appeared" in result.raw))
    result = client.call_tool("handsfree_refresh_traversal", {"pid": pid, "waitFor": "JAMAIS", "waitTimeout": 1})
    checks.append(("waitFor times out as an error", "timed out" in result.raw and result.status == "error"))

    client.call_tool("handsfree_scroll_and_traverse", {**center, "deltaY": -500})
    time.sleep(1)
    top = line("LINHA-005")
    scrolled = client.call_tool("handsfree_scroll_and_traverse", {**center, "deltaY": 10})
    time.sleep(1)
    down = line("LINHA-005")
    diff_lines = len(open(scrolled.file).read().splitlines())
    checks.append((f"scroll diff lists only what came on screen ({diff_lines} lines)",
                   "now on screen" in scrolled.raw and diff_lines < 60))
    checks.append(("positive deltaY scrolls down", bool(top and down and down["y"] < top["y"])))
    client.call_tool("handsfree_scroll_and_traverse", {**center, "deltaY": -10})
    time.sleep(1)
    back = line("LINHA-005")
    checks.append(("negative deltaY scrolls back up", bool(top and back and back["y"] == top["y"])))

    target = line("LINHA-060")
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(target)})
    time.sleep(0.5)
    checks.append(("click scrolls an off-screen element into view", title() == "CLICOU-060"))

    before = line("LINHA-060")
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, "x": 150, "y": 10, "pressKey": "Escape"})
    after = line("LINHA-060")
    checks.append(("clicking the menu bar does not scroll the page", bool(after and after["y"] == before["y"])))

    last = [e for e in _elements(client, pid) if e["text"].startswith("LINHA-") and "width" in e][-1]
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(last)})
    time.sleep(0.5)
    checks.append((f"click reaches {last['text']}, thousands of pixels below", title() == "CLICOU-" + last["text"][-3:]))

    first = line("LINHA-001")
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(first)})
    time.sleep(0.5)
    checks.append((f"click reaches LINHA-001, {-first['y']} px above", first["y"] < -3000 and title() == "CLICOU-001"))

    far = {"pid": pid, "x": center["x"], "y": center["y"] + 200000}
    result = client.call_tool("handsfree_click_and_traverse", far)
    checks.append(("an unreachable target is an error, not a blind click", "Could not scroll" in result.raw))

    # By ref: pressed through accessibility, with Safari in the background
    def click(args: dict):
        return client.call_tool("handsfree_click_and_traverse", {"pid": pid, **args})

    def went(result, old: str, new: str) -> bool:
        """The diff has the checkbox going from `old` to `new`, whatever other tokens (focused) ride along.
        Read from the file: the summary keeps three changes, and activating Safari alone can fill them."""
        diff = open(result.file).read() if result.file else result.raw
        return bool(re.search(rf"ESTADO.*state: '(\w+ )*{old}' -> '(\w+ )*{new}'", diff))

    def to_background() -> str:
        subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
        time.sleep(0.7)
        return frontmost_app()

    reload_page = subprocess.run(["osascript", "-e", reload], check=True)
    time.sleep(2)
    click({**_box(line("ESTADO", "AXCheckBox"))})  # tick it with the mouse, as at the start of the test
    front = to_background()
    box = line("ESTADO", "AXCheckBox")
    pressed, seen = watch_front(lambda: click({"ref": box["ref"]}))
    checks.append((f"click by ref presses through accessibility ({pressed.summary!r})",
                   "method: ax-press" in pressed.raw and went(pressed, "checked", "unchecked")))
    checks.append((f"click by ref leaves the front app alone (saw {sorted(seen)})", seen == {front}))
    checks.append(("the summary names the clicked element", f"Clicked #{box['ref']} [AXCheckBox" in pressed.raw))
    forced = click({"ref": line("ESTADO", "AXCheckBox")["ref"], "synthetic": True})
    checks.append(("synthetic: true clicks with the mouse",
                   "method: synthetic-click" in forced.raw and went(forced, "unchecked", "checked")))
    front = to_background()
    by_text, seen = watch_front(lambda: click({"element": "ESTADO", "role": "AXCheckBox"}))
    checks.append((f"click by element text presses through accessibility too ({by_text.summary!r})",
                   "method: ax-press" in by_text.raw and went(by_text, "checked", "unchecked")
                   and seen == {front}))
    click({"ref": line("ESTADO", "AXCheckBox")["ref"]})  # leave it ticked, as the checks above found it
    # Click a field by ref and type in the same call: the text must land in the field, in Safari
    front = to_background()
    field = line("CAMPO", "AXTextField")  # by label: the first text field of Safari is its address bar
    typed = click({"ref": field["ref"], "text": "abc123"}) if field else None
    value = (line("CAMPO", "AXTextField") or {}).get("text", "")
    checks.append((f"click by ref then text types into the page's field ({typed.raw.split('summary:')[-1][:90] if typed else 'no field'!r}, field now {value!r})",
                   "abc123" in value))
    checks.append((f"the user's app is in front again afterwards (now {frontmost_app()})", frontmost_app() == front))
    # Scroll an element into view by ref: the page moves with no wheel, and Safari stays in the background
    far_text = [e for e in _elements(client, pid) if e["text"].startswith("LINHA-") and "width" in e][-1]["text"]
    far_line = line(far_text)
    front = to_background()
    scrolled, seen = watch_front(
        lambda: client.call_tool("handsfree_scroll_and_traverse", {"pid": pid, "ref": far_line["ref"]}))
    time.sleep(0.5)
    near_line = line(far_text)
    checks.append((f"{far_text} starts off screen", bool(far_line and not far_line["in_viewport"])))
    checks.append((f"scroll by ref brings {far_text} on screen ({scrolled.summary!r})",
                   "method: ax-scroll" in scrolled.raw and bool(near_line and near_line["in_viewport"])))
    checks.append((f"scroll by ref leaves the front app alone (saw {sorted(seen)})", seen == {front}))
    stale = click({"ref": "e999999"})
    checks.append(("a stale ref is an error, nothing is clicked", "ref e999999 is not in the last read" in stale.raw))


    result = client.call_tool("handsfree_scroll_and_traverse", {"pid": pid, "x": center["x"], "y": -5000, "deltaY": 3})
    checks.append(("scrolling outside every window is an error", "outside every window" in result.raw))

    client.call_tool("handsfree_scroll_and_traverse", {**center, "deltaY": 100000})
    time.sleep(1)
    result = client.call_tool("handsfree_scroll_and_traverse", {**center, "deltaY": 100000})
    checks.append(("scrolling at the end of the page brings nothing new", "Nothing new on screen." in result.raw))

    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_esc(client: MCPClient, pid: int) -> bool:
    """Esc stops the typing at once, not only the answer. The key comes from another process, which the input
    guard treats as the user's."""
    section("Test: Esc stops the typing")
    area = _first(_elements(client, pid), "AXTextArea")
    if not area:
        info("Skipped: no text area in this app")
        return True
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(area)})
    # Posted at the HID level, as the keyboard does: System Events posts past the guard's tap
    script = ("import CoreGraphics\nfor down in [true, false] {\n"
              "CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }\nusleep(100000)")
    esc = threading.Timer(4, lambda: subprocess.run(
        ["xcrun", "--toolchain", "com.apple.dt.toolchain.XcodeDefault", "swift", "-e", script]))
    esc.start()
    started = time.time()
    result = client.call_tool("handsfree_type_and_traverse",
                              {"pid": pid, "text": "a" * 600, "paste": False, "activate": True})
    took = time.time() - started
    esc.join()

    def typed() -> int:
        script = 'tell application "TextEdit" to get text of front document'
        return len(subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip())

    count = typed()
    time.sleep(1)
    checks = [
        ("the answer says it was cancelled", "Cancelled: user pressed Esc" in result.raw),
        (f"it came right after Esc, not after 600 characters ({took:.1f} s)", took < 12),
        (f"part of the text was typed ({count})", 0 < count < 600),
        ("nothing more arrives afterwards", typed() == count),
    ]
    client.call_tool("handsfree_set_value_and_traverse", {"pid": pid, **_box(area), "value": ""})
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_bad_numbers(client: MCPClient, pid: int) -> bool:
    """Numbers no screen or process can have are errors: converting them used to end the server."""
    section("Test: out-of-range numbers do not end the server")
    checks = []
    for name, args in (
        ("handsfree_press_ax_and_traverse", {"pid": pid, "x": 1e300, "y": 1}),
        ("handsfree_hover_and_traverse", {"pid": pid, "x": "inf", "y": 1}),
    ):
        checks.append((f"{name} answers an error", "out of range" in client.call_tool(name, args).raw))
    client.send("tools/call", {"name": "handsfree_find", "arguments": {"pid": 5_000_000_000, "text": "x"}})
    after = client.call_tool("handsfree_refresh_traversal", {"pid": pid, "delayAfterAction": 0})
    checks.append(("the server still answers", after.status == "success"))
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_autoscroll(client: MCPClient) -> bool:
    """A click that has to scroll lands on the target, not on a twin with the same text nor on a neighbour of an
    icon without text. By coordinates, which go through the mouse wheel. Opens Safari."""
    section("Test: auto-scroll clicks the right one of many (Safari)")
    fixture = os.path.join(PROJECT_ROOT, "scripts", "fixtures", "duplicates.html")
    subprocess.run(["open", "-a", "Safari", fixture], check=True)
    time.sleep(2)
    pid = client.call_tool("handsfree_open_application_and_traverse", {"identifier": "Safari"}).pid

    def osa(script: str) -> str:
        return subprocess.run(["osascript", "-e", f'tell application "Safari" to {script}'],
                              capture_output=True, text=True).stdout.strip()

    checks = []

    def click_row(kind: str, number: int, expected: str):
        """Clicks the button `kind` of row `number`, counted from the top of the page."""
        found = []
        for _ in range(5):  # the web content is briefly missing from the tree right after a page update
            found = [e for e in _elements(client, pid)
                     if e["role"].startswith("AXButton") and e["text"].startswith(kind) and "width" in e]
            if len(found) == 60:
                break
            time.sleep(0.4)
        found.sort(key=lambda e: e["y"])
        if len(found) != 60:
            checks.append((f"{kind} {number}: 60 buttons in the tree (got {len(found)})", False))
            return
        client.call_tool("handsfree_click_and_traverse", {"pid": pid, **_box(found[number - 1])})
        time.sleep(0.5)
        title = osa("get name of front document")
        checks.append((f"click on {kind} of row {number} (title {title!r})", title == expected))

    def reload():
        osa(f'set URL of front document to "file://{fixture}"')
        time.sleep(2)

    reload()
    click_row("EXCLUIR", 40, "EXCLUIU-040")
    reload()
    click_row("ICONE-", 40, "ICONE-040")
    click_row("EXCLUIR", 2, "EXCLUIU-002")
    for name, passed in checks:
        (ok if passed else fail)(name)
    return all(passed for _, passed in checks)


def test_element_cap(client: MCPClient) -> bool:
    """Test that the 5000 element cap works by opening Finder (which has many elements)."""
    section("Test: element cap (5000 limit)")

    # Open Finder which typically has lots of elements
    result = client.call_tool("handsfree_open_application_and_traverse", {
        "identifier": "com.apple.finder",
    })

    if result.status != "success":
        fail(f"Could not open Finder: {result.error}")
        return False

    pid = result.pid
    data = result.load_full_json()
    elements = data.get("traversal", {}).get("elements", [])
    stats = data.get("traversal", {}).get("stats", {})
    count = len(elements)
    truncated = stats.get("truncated", False)

    info(f"Finder: {count} elements, truncated={truncated}")

    if count <= 5000:
        ok(f"Element count ({count}) is within cap of 5000")
    else:
        fail(f"Element count ({count}) exceeds cap of 5000!")
        return False

    # Also verify the truncated field is present in stats
    if "truncated" in stats:
        ok(f"'truncated' field present in stats (value: {truncated})")
    else:
        fail("'truncated' field missing from stats")
        return False

    # For a real stress test, open Downloads in Finder and traverse again
    # But just verifying the field exists and count <= 5000 is sufficient
    info("To stress-test: open a folder with 1000s of files and call refresh_traversal")

    return True


def test_visible_elements(client: MCPClient, pid: int) -> bool:
    """Test that compact summaries include the elements count and visible_elements."""
    section("Test: visible_elements in compact summary")
    passed = True

    # 1. Full traversal case (refresh) — should have visible_elements from traversal
    result = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
    raw = result.raw

    # Check file_size line
    if "elements:" in raw:
        ok("Refresh summary has elements line")
    else:
        fail("Refresh summary missing elements line")
        passed = False

    # Check visible_elements section
    if "visible_elements:" in raw:
        # Count indented element lines
        vis_lines = [l for l in raw.split("\n") if l.startswith("  [AX")]
        ok(f"Refresh summary has visible_elements ({len(vis_lines)} elements)")
        # Verify format: [AXRole] "text" (x,y w×h)
        if vis_lines:
            sample = vis_lines[0]
            if "] \"" in sample:
                ok(f"Element format looks correct: {sample[:80]}")
            else:
                fail(f"Unexpected element format: {sample[:80]}")
                passed = False
    else:
        # It's possible (but unlikely) there are zero visible interactive elements
        info("No visible_elements section — may be OK if no interactive elements visible")

    # 2. Diff case (click) — should have visible_elements from added elements
    data = result.load_full_json()
    elements = data.get("traversal", {}).get("elements", [])
    candidate = None
    for e in elements:
        if (e.get("in_viewport") and e.get("text", "").strip()
                and e.get("width") and e.get("height")
                and ("Button" in e.get("role", "") or "StaticText" in e.get("role", ""))):
            candidate = e
            break

    if candidate:
        click_result = client.call_tool("handsfree_click_and_traverse", {
            "pid": pid, "x": candidate["x"], "y": candidate["y"],
            "width": candidate.get("width", 0), "height": candidate.get("height", 0),
        })
        click_raw = click_result.raw
        if "elements:" in click_raw:
            ok("Click summary has elements line")
        else:
            fail("Click summary missing elements line")
            passed = False
        # visible_elements may or may not be present depending on diff.added
        if "visible_elements:" in click_raw:
            vis_lines = [l for l in click_raw.split("\n") if l.startswith("  [AX")]
            ok(f"Click summary has visible_elements ({len(vis_lines)} elements)")
        else:
            info("Click summary has no visible_elements (no visible added elements in diff)")
    else:
        info("Skipped click sub-test — no suitable element to click")

    return passed


def test_scroll(client: MCPClient, pid: int) -> bool:
    section("Test: scroll_and_traverse")
    # Get an element position to scroll at
    result = client.call_tool("handsfree_refresh_traversal", {"pid": pid})
    data = result.load_full_json()
    elements = data.get("traversal", {}).get("elements", [])

    # Find a scrollable area
    target = None
    for e in elements:
        if e.get("in_viewport") and e.get("x") is not None and e.get("y") is not None:
            target = e
            break

    if not target:
        fail("No element to scroll at")
        return False

    x, y = target["x"], target["y"]
    result = client.call_tool("handsfree_scroll_and_traverse", {
        "pid": pid, "x": x, "y": y, "deltaY": 3,
    })
    if result.status == "success":
        ok(f"Scroll succeeded: {result.summary}")
        return True
    else:
        fail(f"Scroll failed: {result.error}")
        return False


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="MCP server test client")
    parser.add_argument("--test", choices=[
        "all", "tools", "open", "click", "refresh", "type", "press", "scroll", "cap", "visible",
        "modifiers", "ax", "badmod", "badnum", "esc", "paste", "paste_close", "concurrent", "bare_argv0", "apps", "find", "inline", "gone", "bgkey", "menu", "clipboard", "window", "drag", "hover", "browser", "autoscroll", "electron",
    ], default="all", help="'browser' and 'autoscroll' (open Safari) and 'bare_argv0' (starts a second server) are not part of 'all'")
    parser.add_argument("--app", default="TextEdit",
                        help="App to open for tests (default: TextEdit)")
    parser.add_argument("--search", default=None,
                        help="Text to search for in click test")
    parser.add_argument("--timeout", type=float, default=30.0,
                        help="Seconds to wait for each server response")
    args = parser.parse_args()

    client = MCPClient(SERVER_BIN, timeout=args.timeout)
    results = []

    try:
        init_resp = client.initialize()
        server_info = init_resp.get("result", {}).get("serverInfo", {})
        ok(f"Server initialized: {server_info}")

        pid = None

        if args.test in ("all", "tools"):
            results.append(("tools/list", test_tools_list(client)))

        if args.test in ("all", "cap"):
            results.append(("element_cap", test_element_cap(client)))

        if args.test in ("all", "open"):
            pid = test_open_app(client, args.app)
            results.append(("open_app", pid is not None))

        if args.test in ("all", "refresh"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("refresh", test_refresh(client, pid)))

        if args.test in ("all", "visible"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("visible_elements", test_visible_elements(client, pid)))

        if args.test in ("all", "click"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("click", test_click(client, pid, search=args.search)))
            else:
                fail("Skipping click test — no PID")

        if args.test in ("all", "scroll"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("scroll", test_scroll(client, pid)))

        if args.test in ("all", "press"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("press_key", test_press_key(client, pid)))

        if args.test in ("all", "type"):
            if pid is None:
                pid = test_open_app(client, args.app)
            if pid:
                results.append(("type", test_type(client, pid)))

        for name, test in (
            ("modifiers", test_modifiers), ("ax", test_ax_tools), ("badmod", test_invalid_modifier), ("badnum", test_bad_numbers), ("esc", test_esc),
            ("paste", test_paste), ("paste_close", test_paste_then_close), ("apps", test_list_apps), ("find", test_find), ("inline", test_inline_screenshot), ("gone", test_wait_for_gone), ("bgkey", test_background_key), ("menu", test_menu), ("clipboard", test_clipboard),
            ("window", test_window),
            ("drag", test_drag), ("hover", test_hover), ("concurrent", test_concurrent),
        ):
            if args.test in ("all", name):
                if pid is None:
                    pid = test_open_app(client, args.app)
                if pid:
                    results.append((name, test(client, pid)))

        if args.test == "electron":
            results.append(("electron", test_electron(client)))

        if args.test == "browser":
            results.append(("browser", test_browser(client)))

        if args.test == "autoscroll":
            results.append(("autoscroll", test_autoscroll(client)))

        if args.test == "bare_argv0":
            results.append(("bare_argv0", test_bare_argv0()))

        # Summary
        section("Summary")
        passed = sum(1 for _, r in results if r)
        total = len(results)
        for name, r in results:
            symbol = "✅" if r else "❌"
            print(f"  {symbol} {name}", flush=True)
        print(flush=True)
        symbol = "✅" if passed == total else "❌"
        print(f"  {symbol} {passed}/{total} tests passed", flush=True)

        if passed < total:
            print("\n[server stderr (last 30 lines)]:")
            client.dump_stderr()
            sys.exit(1)

    except TimeoutError as e:
        print(f"\n⚠️  TIMEOUT: {e}", flush=True)
        client.dump_stderr()
        sys.exit(1)
    except Exception as e:
        import traceback
        print(f"\n⚠️  ERROR: {e}", flush=True)
        traceback.print_exc()
        client.dump_stderr()
        sys.exit(1)
    finally:
        client.close()


if __name__ == "__main__":
    main()
