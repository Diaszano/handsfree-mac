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
        #expect(shouldActivateForMenu(appIsActive: false, error: .disabled(path: ["A", "B"])))
        #expect(!shouldActivateForMenu(appIsActive: true, error: .disabled(path: ["A", "B"])))
        #expect(!shouldActivateForMenu(appIsActive: false, error: nil))
        #expect(!shouldActivateForMenu(appIsActive: false, error: .missing(wanted: "X", walked: [], available: [])))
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
    }
}
