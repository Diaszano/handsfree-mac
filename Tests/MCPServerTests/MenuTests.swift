import Foundation
import MCP
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct MenuTests {
    @Test func test_match_exactWins() {
        #expect(matchMenuTitle("Buscar…", in: ["Buscar", "Buscar…"]) == .found(1))
    }

    @Test func test_match_loose() {
        #expect(matchMenuTitle("buscar...", in: ["Editar", "Buscar…"]) == .found(1))
        #expect(matchMenuTitle(" Buscar ", in: ["Buscar…"]) == .found(0))
    }

    @Test func test_match_neverBySubstring() {
        #expect(matchMenuTitle("Busca", in: ["Buscar…"]) == .missing)
    }

    @Test func test_match_ambiguous() {
        #expect(matchMenuTitle("notas.txt", in: ["notas.txt", "x", "notas.txt"]) == .ambiguous([0, 2]))
        #expect(matchMenuTitle("abrir", in: ["Abrir", "ABRIR…"]) == .ambiguous([0, 1]))
    }

    @Test func test_match_ignoresSeparators() {
        #expect(matchMenuTitle("", in: ["", "A"]) == .missing)
    }

    @Test func test_shortcut() {
        #expect(menuShortcut(char: "F", modifiers: 0) == "⌘F")
        #expect(menuShortcut(char: "F", modifiers: 2) == "⌥⌘F")
        #expect(menuShortcut(char: "S", modifiers: 1) == "⇧⌘S")
        #expect(menuShortcut(char: "Q", modifiers: 4) == "⌃⌘Q")
        #expect(menuShortcut(char: "X", modifiers: 8) == "X")  // 8 = no command
        #expect(menuShortcut(char: nil, modifiers: 0) == nil)
        #expect(menuShortcut(char: "", modifiers: 0) == nil)
    }

    @Test func test_listing() {
        let entries = [
            MenuEntry(title: "Buscar…", shortcut: "⌘F"), MenuEntry(title: ""),
            MenuEntry(title: "Usar Seleção", enabled: false, shortcut: "⌘E"),
            MenuEntry(title: "Fala", hasSubmenu: true), MenuEntry(title: "Ajustar", checked: true),
        ]
        #expect(menuListing(entries) == "Buscar… ⌘F\nUsar Seleção ⌘E disabled\nFala ▸\nAjustar ✓")
    }

    @Test func test_parseMenuPath() throws {
        #expect(try parseMenuPath(.array([])) == [])
        #expect(try parseMenuPath(.array([.string("A"), .string("B")])) == ["A", "B"])
        for bad: Value? in [nil, .string("A"), .array([.int(1)])] {
            #expect(throws: MCPError.self) { try parseMenuPath(bad) }
        }
    }

    // An inactive app has no key window, so AppKit disables its document commands and a press does nothing
    @Test func test_shouldActivateForMenu() {
        // Values first, then plain comparisons: CI's toolchain reported `!call(error: .disabled(…))` inside
        // #expect as "not evaluated" and failed it, though the call returns false
        let disabled = MenuError.disabled(path: ["A", "B"])
        let missing = MenuError.missing(wanted: "X", walked: [], available: [])
        let inBackground = shouldActivateForMenu(appIsActive: false, error: disabled)
        let inFront = shouldActivateForMenu(appIsActive: true, error: disabled)
        let noError = shouldActivateForMenu(appIsActive: false, error: nil)
        let wrongTitle = shouldActivateForMenu(appIsActive: false, error: missing)
        #expect(inBackground == true)
        #expect(inFront == false)
        #expect(noError == false)
        #expect(wrongTitle == false)
    }

    private struct Node {
        var title: String
        var enabled = true
        var items: [Node]?
    }

    private func walk(_ path: [String], _ top: [Node]) throws -> (MenuWalk<Node>, [String]) {
        try walkMenu(path, from: top, title: \.title, enabled: \.enabled, submenu: \.items)
    }

    private let bar = [
        Node(
            title: "Arquivo",
            items: [
                Node(title: "Salvar…"), Node(title: "Colar", enabled: false),
                Node(title: "Recentes", items: [Node(title: "a.txt"), Node(title: "a.txt")]),
                Node(title: "Exportar", enabled: false, items: [Node(title: "PDF…")]),
                Node(title: "Importar", items: []),
            ])
    ]

    @Test func test_walk_leafAndTitlesAsTheAppSpellsThem() throws {
        let (target, walked) = try walk(["arquivo", "salvar"], bar)
        guard case .item(let node) = target else {
            Issue.record("expected an item")
            return
        }
        #expect(node.title == "Salvar…" && walked == ["Arquivo", "Salvar…"])
    }

    @Test func test_walk_listsALevel() throws {
        guard case .list(let top) = try walk([], bar).0, case .list(let items) = try walk(["Arquivo"], bar).0
        else {
            Issue.record("expected lists")
            return
        }
        #expect(top.map(\.title) == ["Arquivo"] && items.count == 5)
        // a disabled submenu and an empty one can be listed
        guard case .list(let disabled) = try walk(["Arquivo", "Exportar"], bar).0,
            case .list(let empty) = try walk(["Arquivo", "Importar"], bar).0
        else {
            Issue.record("expected lists")
            return
        }
        #expect(disabled.count == 1 && empty.isEmpty)
    }

    @Test func test_walk_errorsBeforeAnyPress() {
        #expect(throws: MenuError.disabled(path: ["Arquivo", "Colar"])) { try walk(["Arquivo", "Colar"], bar) }
        // never through a disabled item
        #expect(throws: MenuError.disabled(path: ["Arquivo", "Exportar"])) {
            try walk(["Arquivo", "Exportar", "PDF…"], bar)
        }
        #expect(
            throws: MenuError.ambiguous(
                wanted: "a.txt", walked: ["Arquivo", "Recentes"], candidates: ["a.txt", "a.txt"])
        ) {
            try walk(["Arquivo", "Recentes", "a.txt"], bar)
        }
        #expect(throws: MenuError.noSubmenu(path: ["Arquivo", "Salvar…"], next: "X")) {
            try walk(["Arquivo", "Salvar…", "X"], bar)
        }
        #expect(throws: MenuError.emptySubmenu(path: ["Arquivo", "Importar"])) {
            try walk(["Arquivo", "Importar", "X"], bar)
        }
        #expect(throws: MenuError.missing(wanted: "X", walked: [], available: ["Arquivo"])) { try walk(["X"], bar) }
    }

    @Test func test_listingNote() {
        let some = [MenuEntry(title: "A"), MenuEntry(title: "B", enabled: false)]
        #expect(menuListingNote(entries: some, appIsActive: true) == nil)
        #expect(menuListingNote(entries: some, appIsActive: false)?.hasPrefix("The app is in the background") == true)
        #expect(menuListingNote(entries: [MenuEntry(title: "A")], appIsActive: false) == nil)
        #expect(
            menuListingNote(entries: [], appIsActive: true)
                == "This menu has no items: some apps build a menu only when it opens on screen.")
    }

    // Esc during the wait for the app to come forward: nothing may be pressed after it
    @MainActor @Test func test_runMenuRequest_stopsWhenCancelled() async {
        await #expect(throws: InputGuardCancelled.self) {
            _ = try await runMenuRequest(pid: 1, path: ["A"], options: ActionOptions(), isCancelled: { true })
        }
    }

    @Test func test_errorTexts() {
        #expect(
            MenuError.missing(wanted: "X", walked: [], available: ["A", "", "B"]).localizedDescription
                == "No menu item 'X' in the menu bar. Available: A, B")
        #expect(
            MenuError.missing(wanted: "X", walked: ["A", "B"], available: (1...42).map { "i\($0)" })
                .localizedDescription.hasSuffix("i40, … and 2 more"))
        #expect(
            MenuError.ambiguous(wanted: "X", walked: ["A"], candidates: ["X", "x…"]).localizedDescription
                == "'X' matches more than one item in 'A': X, x…. Use the exact title.")
        #expect(MenuError.disabled(path: ["A", "B"]).localizedDescription == "Menu item 'A > B' is disabled.")
        #expect(
            MenuError.emptySubmenu(path: ["A", "B"]).localizedDescription
                == "'A > B' has no items until the app opens it on screen.")
        #expect(
            MenuError.noSubmenu(path: ["A", "B"], next: "C").localizedDescription
                == "'A > B' has no submenu; the path continues with 'C'.")
        #expect(
            MenuError.notAccepted(path: ["A", "B"]).localizedDescription == "Menu item 'A > B' did not accept AXPress.")
        #expect(MenuError.noMenuBar(pid: 7).localizedDescription == "The application with PID 7 has no menu bar.")
        #expect(
            MenuError.notActivated(path: ["A", "B"]).localizedDescription
                == "Menu item 'A > B' is disabled while the app is in the background, and the app could not be brought to the front."
        )
    }

    // For a few seconds after an app leaves the front its menu is stale (measured in TextEdit: the old title
    // and an old "enabled" for 1 to 2 s), and a press on a stale "enabled" item does nothing and says success
    @Test func test_shouldActivate_whenTheAppJustLeftTheFront() {
        #expect(shouldActivateForMenu(appIsActive: false, error: nil, isPress: true, recentlyInFront: true))
        #expect(
            shouldActivateForMenu(
                appIsActive: false, error: .missing(wanted: "A", walked: [], available: []), isPress: false,
                recentlyInFront: true))
        // a listing is not worth the user's focus, and a settled background app is trusted
        #expect(!shouldActivateForMenu(appIsActive: false, error: nil, isPress: false, recentlyInFront: true))
        #expect(!shouldActivateForMenu(appIsActive: false, error: nil, isPress: true, recentlyInFront: false))
        #expect(!shouldActivateForMenu(appIsActive: true, error: nil, isPress: true, recentlyInFront: true))
    }

    @Test func test_frontLog_remembersForAFewSeconds() {
        let log = FrontLog()
        let start = Date()
        #expect(!log.wasRecentlyInFront(pid: 7, now: start))
        log.note(pid: 7, at: start)
        #expect(log.wasRecentlyInFront(pid: 7, now: start.addingTimeInterval(4)))
        #expect(!log.wasRecentlyInFront(pid: 7, now: start.addingTimeInterval(6)))
        #expect(!log.wasRecentlyInFront(pid: 8, now: start))
    }
}
