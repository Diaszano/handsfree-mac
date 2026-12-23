import MCP

// Tool definitions. Behavior shared by every tool (how to read the dump, screenshots, chaining) lives in
// `serverInstructions`, so descriptions here only say what the tool does and when to prefer it.

/// Properties every tool accepts, appended to each tool's own schema.
let commonToolProperties: [String: Value] = [
    "includeScreenshot": property("boolean", "Save a PNG of the window (default: only on open and on errors)."),
    "inlineScreenshot": property(
        "boolean",
        "Also put the window's PNG in the answer, at most 1280 px wide, for clients that cannot open files. Costs tokens (default false)."
    ),
    "onlyVisibleElements": property(
        "boolean", "Only elements inside the app's windows, plus menus: smaller dump, same speed."),
    "delayAfterAction": property("number", "Seconds to wait after the action (default 0.2)."),
    "waitFor": property("string", "After the action, wait until an element containing this text appears."),
    "waitForGone": property(
        "string",
        "After the action, wait until no element contains this text (a spinner, 'Loading…'). Not with waitFor."),
    "waitTimeout": property("number", "Seconds to wait for waitFor or waitForGone (default 5, max 15)."),
]

/// `schema` plus `commonToolProperties`; a property the schema already defines wins.
func withCommonProperties(_ schema: Value) -> Value {
    guard var root = schema.objectValue else { return schema }
    var properties = root["properties"]?.objectValue ?? [:]
    for (key, value) in commonToolProperties where properties[key] == nil { properties[key] = value }
    root["properties"] = .object(properties)
    return .object(root)
}

private func property(_ type: String, _ description: String) -> Value {
    .object(["type": .string(type), "description": .string(description)])
}

private func schema(_ properties: [String: Value], required: [String]) -> Value {
    .object([
        "type": .string("object"), "properties": .object(properties), "required": .array(required.map { .string($0) }),
    ])
}

private let pidProperty = property("integer", "PID of the target app.")

private let refProperty = property(
    "string",
    "Optional. Element id from the dump (e.g. \"e42\", the #e42 at the end of a line). Preferred over x/y: it names the element itself, wherever it is now."
)

/// x/y/width/height; `verb` says what the tool does at the element center when width and height are given.
private func pointProperties(_ verb: String, xyNote: String = "Top-left of the element, from the dump.") -> [String:
    Value]
{
    [
        "x": property("number", xyNote),
        "y": property("number", xyNote),
        "width": property("number", "Optional. With height, \(verb) the center (x+width/2, y+height/2)."),
        "height": property("number", "Optional. With width, \(verb) the center (x+width/2, y+height/2)."),
    ]
}

private let xyUnlessRef = "Top-left of the element, from the dump. Required unless `ref` is given."

private func modifiersProperty(_ when: String) -> Value {
    .object([
        "type": .string("array"),
        "description": .string(
            "Optional. Modifiers held \(when). Valid: CapsLock, Shift, Control, Option, Command, Function, NumericPad, Help."
        ),
        "items": .object(["type": .string("string")]),
    ])
}

/// What a client may assume about a tool. Every tool works on the user's own machine, so none is open-world.
/// Reads change nothing; the others act on an app, and a few can lose data: closing a window, pressing a menu
/// item (it may be "Delete"), replacing the clipboard.
private let readsOnly = Tool.Annotations(readOnlyHint: true, openWorldHint: false)
private let actsOnApp = Tool.Annotations(readOnlyHint: false, destructiveHint: false, openWorldHint: false)
private let mayDestroy = Tool.Annotations(readOnlyHint: false, destructiveHint: true, openWorldHint: false)

let openAppTool = Tool(
    name: "handsfree_open_application_and_traverse",
    description: "Opens or activates an app, then traverses its accessibility tree.",
    inputSchema: withCommonProperties(
        schema(["identifier": property("string", "App name, path or bundle ID.")], required: ["identifier"])),
    annotations: actsOnApp
)

let listAppsTool = Tool(
    name: "handsfree_list_apps",
    description: "Lists running apps with their PIDs and windows, without activating anything.",
    inputSchema: schema([:], required: []),
    annotations: readsOnly
)

let clickTool = Tool(
    name: "handsfree_click_and_traverse",
    description:
        "Clicks (by `ref`, by `element` text or by x/y), then optionally types `text` and presses `pressKey`, all in one call. With `ref` or `element` the click goes through the accessibility API when the element takes AXPress, without taking the user's focus; the summary's `method:` line says which way it went. Prefer one chained call over separate click, type and press calls.",
    inputSchema: withCommonProperties(
        schema(
            ["pid": pidProperty]
                .merging(
                    pointProperties(
                        "the click lands on",
                        xyNote: "Top-left from the dump. Required unless `ref` or `element` is given.")
                ) { a, _ in a }
                .merging([
                    "ref": refProperty,
                    "synthetic": property(
                        "boolean",
                        "Optional. With `ref` or `element`, always click with the mouse. Use when `method: ax-press` changed nothing."
                    ),
                    "element": property(
                        "string",
                        "Optional. Case-insensitive partial text of the element to click (e.g. \"Submit\"). Searches the on-screen accessibility tree; the first match is clicked. Alternative to x/y."
                    ),
                    "requireUniqueMatch": property(
                        "boolean",
                        "Optional. With `element`, fail instead of clicking when several elements match; the error lists the candidates."
                    ),
                    "role": property(
                        "string",
                        "Optional. Restrict the `element` search to a role, e.g. AXButton, AXLink, AXTextField."),
                    "doubleClick": property("boolean", "Optional. Double-click instead of a single click."),
                    "rightClick": property("boolean", "Optional. Right-click (context menu) instead of a left click."),
                    "text": property("string", "Optional. Text to type after the click."),
                    "paste": property(
                        "boolean",
                        "Optional. true pastes the text through the clipboard, false always types (at most 600 characters with the app in front). Default: paste above 200 characters."
                    ),
                    "pressKey": property(
                        "string", "Optional. Key to press after the click and `text`, e.g. Return, Tab, Escape."),
                    "pressKeyModifiers": modifiersProperty("while pressing `pressKey`"),
                ]) { a, _ in a },
            required: ["pid"])),
    annotations: actsOnApp
)

let typeTool = Tool(
    name: "handsfree_type_and_traverse",
    description:
        "Types text into the target app's focused field, optionally followed by `pressKey`. Short one-line text with no `pressKey` is typed without bringing the app to the front (`method: pid-event`).",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "text": property("string", "Text to type."),
                "paste": property(
                    "boolean",
                    "Optional. true pastes the text through the clipboard, false always types (at most 600 characters with the app in front). Default: paste above 200 characters."
                ),
                "activate": property(
                    "boolean",
                    "Optional. true brings the app to the front before typing. Use when `method: pid-event` changed nothing."
                ),
                "pressKey": property("string", "Optional. Key to press after typing, e.g. Return, Tab, Escape."),
                "pressKeyModifiers": modifiersProperty("while pressing `pressKey`"),
            ], required: ["pid", "text"])),
    annotations: actsOnApp
)

let pressKeyTool = Tool(
    name: "handsfree_press_key_and_traverse",
    description: "Presses a key (Return, Escape, Tab, arrows, PageUp, Delete, characters) with optional modifiers.",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "keyName": property(
                    "string",
                    "Key to press, e.g. Return, Escape, Tab, up, down, left, right, PageUp, PageDown, Home, End, Delete, a, B. Special keys are case-insensitive."
                ),
                "modifierFlags": modifiersProperty("during the key press"),
                "background": property(
                    "boolean",
                    "Optional. true posts the key to the app's process without bringing it to the front (`method: pid-event`). Few apps take it (Chrome does; TextEdit, Safari and System Settings ignore shortcuts): if nothing changed, repeat without it."
                ),
            ], required: ["pid", "keyName"])),
    annotations: actsOnApp
)

let scrollTool = Tool(
    name: "handsfree_scroll_and_traverse",
    description:
        "Scrolls with the mouse wheel at x/y, or, with `ref`, scrolls that element into view through the accessibility API without bringing the app forward (the summary says `method: ax-scroll`). Only some apps offer it, Safari's page content among them; elsewhere use x, y and deltaY.",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "ref": property(
                    "string", "Element id from the dump to scroll into view; x, y and deltaY are then not needed."),
                "x": property("number", "X of the scroll location. Required without ref."),
                "y": property("number", "Y of the scroll location. Required without ref."),
                "deltaY": property(
                    "integer",
                    "Vertical lines. Negative scrolls up (reveals content above), positive scrolls down. Required without ref."
                ),
                "deltaX": property("integer", "Optional. Horizontal lines. Negative scrolls left. Default 0."),
            ], required: ["pid"])),
    annotations: actsOnApp
)

let setValueTool = Tool(
    name: "handsfree_set_value_and_traverse",
    description:
        "Writes a string into the AX element named by `ref` (or under x/y) via kAXValueAttribute, without activating the app, bypassing the input event tap. Use when typing fails (Catalyst right-pane fields, secure-input contexts).",
    inputSchema: withCommonProperties(
        schema(
            ["pid": pidProperty, "ref": refProperty, "value": property("string", "String to write into the element.")]
                .merging(pointProperties("the hit-test uses", xyNote: xyUnlessRef)) { a, _ in a },
            required: ["pid", "value"])),
    annotations: actsOnApp
)

let pressAXTool = Tool(
    name: "handsfree_press_ax_and_traverse",
    description:
        "Performs kAXPressAction on the AX element named by `ref` (or under x/y), without activating the app. Use when a synthetic click is dropped (Catalyst right-pane buttons, sandboxed apps); often the only way to actuate buttons there.",
    inputSchema: withCommonProperties(
        schema(
            ["pid": pidProperty, "ref": refProperty]
                .merging(pointProperties("the hit-test uses", xyNote: xyUnlessRef)) { a, _ in a },
            required: ["pid"])),
    annotations: actsOnApp
)

let setSelectedTool = Tool(
    name: "handsfree_set_selected_and_traverse",
    description:
        "Sets kAXSelectedAttribute on the AX element named by `ref` (or under x/y), without activating the app. For table rows, sidebar and outline entries that expose AXSelected but no AXPress action (where a click is dropped and press_ax fails with kAXErrorActionUnsupported).",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty, "ref": refProperty,
                "selected": property("boolean", "Optional. true (default) selects, false deselects."),
            ]
            .merging(pointProperties("the hit-test uses", xyNote: xyUnlessRef)) { a, _ in a },
            required: ["pid"])),
    annotations: actsOnApp
)

let clipboardTool = Tool(
    name: "handsfree_clipboard",
    description:
        "Reads or replaces the clipboard's text. `read` returns the text (at most 100000 characters); images and files are reported by type only, and content its source marked as confidential (password managers do) is not read. `write` replaces the clipboard with `text`: the previous content is gone. Touches no app and writes no file.",
    inputSchema: schema(
        [
            "action": .object([
                "type": .string("string"), "enum": .array([.string("read"), .string("write")]),
                "description": .string("read or write."),
            ]),
            "text": property("string", "The text to put on the clipboard. Required for write; \"\" empties it."),
        ],
        required: ["action"]),
    annotations: mayDestroy
)

let menuTool = Tool(
    name: "handsfree_menu_and_traverse",
    description:
        "Presses a menu bar item by its path of titles, e.g. [\"File\", \"Export As\", \"PDF…\"], through accessibility: the menu never opens on screen, and the app is activated only when the item is disabled while the app sits in the background (the summary's note says so). A path that stops at a menu or submenu (or an empty path, for the menu bar) lists its items instead, with shortcut, ▸ submenu, ✓ checked and disabled. Titles must match (case and a trailing … are ignored); a wrong title is an error that lists the available ones.",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "path": .object([
                    "type": .string("array"), "items": .object(["type": .string("string")]),
                    "description": .string(
                        "Menu titles from the menu bar down, in the app's language. [] lists the menu bar."),
                ]),
            ],
            required: ["pid", "path"])),
    annotations: mayDestroy
)

let windowTool = Tool(
    name: "handsfree_window_and_traverse",
    description:
        "Acts on one window through accessibility: raise, move, resize, minimize, restore or close. Target it with `ref` (any element of the window) or `title`; without either, the app's main window. Only raise brings the app to the front; the others leave the user's focus alone. move takes x, y (top-left corner, in the dump's coordinates); resize takes width, height. The summary gives the position or size the app actually applied. close presses the window's close button: a \"save changes?\" sheet shows up in the diff.",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "action": .object([
                    "type": .string("string"),
                    "enum": .array(WindowAction.allCases.map { .string($0.rawValue) }),
                    "description": .string("What to do with the window."),
                ]),
                "ref": property("string", "Id of the window's line in the dump (#e12), or of any element inside it."),
                "title": property("string", "The window's title, as the app writes it. Never matched by substring."),
                "x": property("number", "For move: the new left edge."),
                "y": property("number", "For move: the new top edge."),
                "width": property("number", "For resize: the new width."),
                "height": property("number", "For resize: the new height."),
            ],
            required: ["pid", "action"])),
    annotations: mayDestroy
)

let dragTool = Tool(
    name: "handsfree_drag_and_traverse",
    description: "Drags with the left button from one point to another: reorder, resize, move sliders, drop files.",
    inputSchema: withCommonProperties(
        schema(
            [
                "pid": pidProperty,
                "fromX": property("number", "X of the drag start, from the dump."),
                "fromY": property("number", "Y of the drag start, from the dump."),
                "toX": property("number", "X of the drag end, from the dump."),
                "toY": property("number", "Y of the drag end, from the dump."),
                "duration": property("number", "Seconds the drag takes (default 0.5)."),
            ], required: ["pid", "fromX", "fromY", "toX", "toY"])),
    annotations: actsOnApp
)

let hoverTool = Tool(
    name: "handsfree_hover_and_traverse",
    description:
        "Moves the pointer over x/y without clicking, to reveal tooltips and hover menus. Raise delayAfterAction for slow tooltips.",
    inputSchema: withCommonProperties(
        schema(
            ["pid": pidProperty].merging(pointProperties("the pointer rests on")) { a, _ in a },
            required: ["pid", "x", "y"])),
    annotations: actsOnApp
)

let refreshTool = Tool(
    name: "handsfree_refresh_traversal",
    description: "Traverses the app's accessibility tree without acting.",
    inputSchema: withCommonProperties(schema(["pid": pidProperty], required: ["pid"])),
    annotations: readsOnly
)

let findTool = Tool(
    name: "handsfree_find",
    description:
        "Searches the app's elements and answers the matching dump lines inline, with their #ids: for clients that cannot open the dump file. Give text, role or both.",
    inputSchema: schema(
        [
            "pid": pidProperty,
            "text": property("string", "Part of the element's text, any case."),
            "role": property("string", "Role to match from its start, e.g. AXButton."),
            "onlyVisible": property("boolean", "Only elements inside the app's windows (default true)."),
            "limit": property("integer", "Most lines to return (default 30, max 200)."),
        ], required: ["pid"]),
    annotations: readsOnly
)

let allTools = [
    openAppTool, listAppsTool, clipboardTool, clickTool, typeTool, pressKeyTool, scrollTool, setValueTool, pressAXTool,
    setSelectedTool,
    menuTool, windowTool, dragTool, hoverTool, refreshTool, findTool,
]
