# Janelas e clipboard — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agir sobre janelas pela API de acessibilidade e ler/escrever texto no clipboard, cada um com uma ferramenta.

**Architecture:** O clipboard sai cedo no handler, ao lado de `list_apps`, com a lógica em `Clipboard.swift` sobre um `NSPasteboard` injetável. A janela segue o molde do menu: funções puras (escolha da janela, validação, textos) em `Window.swift`, uma função `@MainActor` que age e lê antes/depois, e um ramo próprio no handler marcado como chamada só de acessibilidade.

**Tech Stack:** Swift 6, AppKit (`NSPasteboard`), ApplicationServices (AX), swift-testing, `scripts/test_mcp.py`.

**Spec:** `docs/superpowers/specs/2026-12-16-window-clipboard-design.md`

## Global Constraints

- Toolchain `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift`; rebuild após mexer em `Sources/`.
- Antes de cada commit: `make fmt && make verify`; commit só com `python3 scripts/test_mcp.py` e `python3 scripts/test_contract.py` passando.
- Commits em inglês, Conventional Commits, assunto ≤ 72 caracteres, sem atribuição de IA, sem chave do Jira.
- O texto do clipboard nunca vai para log, arquivo ou outra resposta que não a da leitura.
- Só `raise` toma o foco; nenhuma ação de janela liga o `InputGuard`.
- Textos exatos: os da spec (seções "Erros", "Resumo" e clipboard), copiados nos testes abaixo.

## Review Focus

1. Clipboard com texto de 100 001 caracteres: corta em 100 000 e diz o total.
2. Leitura logo após uma colagem interna do servidor: devolve o conteúdo do usuário, não "confidencial".
3. `title` que casa duas janelas, e app com duas janelas sem principal e sem alvo: erro com os títulos, nada alterado.
4. `move`/`resize` que o app não obedece por inteiro: o resumo traz o frame real e a nota.
5. `ref` de um elemento que não está numa janela (item da barra de menus): erro, nada alterado.

---

### Task 1: clipboard

**Files:**
- Create: `Sources/MCPServer/Clipboard.swift`
- Modify: `Sources/MCPServer/Tools.swift`, `Sources/MCPServer/MCPServer.swift`, `Sources/MCPServer/Paste.swift`
- Test: `Tests/MCPServerTests/ClipboardTests.swift`, `Tests/MCPServerTests/ToolSchemaTests.swift`, `scripts/test_mcp.py`

**Interfaces:**
- Produces:
  - `let clipboardReadLimit = 100_000`
  - `func isConfidential(types: [NSPasteboard.PasteboardType]) -> Bool`
  - `func clipboardReadResponse(text: String?, types: [String], confidential: Bool) -> (text: String, isError: Bool)`
  - `@MainActor func runClipboard(arguments: [String: Value]?, pasteboard: NSPasteboard = .general) async -> (text: String, isError: Bool)`
  - `@MainActor func hasPendingPaste(_ pasteboard: NSPasteboard) -> Bool` em `Paste.swift`
  - `let clipboardTool: Tool` (`handsfree_clipboard`, exige `["action"]`, sem opções comuns)

- [ ] **Step 1: testes que falham** (`ClipboardTests.swift`, com `NSPasteboard(name: .init("handsfree-test-\(UUID())"))`)
  - `isConfidential`: verdadeiro com `ConcealedType` ou `TransientType`, falso com `[.string]`.
  - `clipboardReadResponse(text: "olá", …)` == `"status: success\ncharacters: 3\ntext:\nolá"`.
  - texto de 100 001 `a` → contém `truncated: showing the first 100000 of 100001 characters` e termina com exatamente 100 000 `a`.
  - sem texto, tipos `["public.png"]` → `"status: success\ntext: none\ntypes: public.png"`.
  - confidencial → `isError` e a frase exata `The clipboard holds content its source marked as confidential (a password manager does this); it was not read.`
  - `runClipboard(["action": "write", "text": "abc"])` → `Clipboard set (3 characters). The previous content was replaced.` e o pasteboard contém `abc`; depois `read` devolve `abc`.
  - `write` com `""` esvazia; `write` sem `text` → `'write' needs 'text'.`; ação inválida → `'action' must be 'read' or 'write'.` (ambos `isError`).
  - pasteboard com texto + marcador `ConcealedType` → `read` não devolve o texto.
  - schema: `clipboardTool` exige `["action"]` e não tem `includeScreenshot`.
- [ ] **Step 2:** `make test` → falha de compilação.
- [ ] **Step 3:** implementar. `read` espera até 1,5 s (passos de 0,1 s) enquanto `hasPendingPaste(pasteboard)`. O handler chama `runClipboard` logo após o ramo de `list_apps`; nenhum `fputs` com o texto.
- [ ] **Step 4:** `make test` → passa; rebuild; ajustar `test_tools_inOrder` e o contrato (`handsfree_clipboard` sem `includeScreenshot`).
- [ ] **Step 5: ao vivo** (`test_clipboard`, na suíte padrão): guarda o clipboard do usuário com `pbpaste`, `write` de um texto único, confere com `pbpaste`, `read` devolve o mesmo, restaura com `pbcopy` em `finally`.
- [ ] **Step 6:** commit `feat: read and write the clipboard as text`.

### Task 2: janelas

**Files:**
- Create: `Sources/MCPServer/Window.swift`
- Modify: `Sources/MCPServer/Tools.swift`, `Sources/MCPServer/MCPServer.swift`
- Test: `Tests/MCPServerTests/WindowTests.swift`, `Tests/MCPServerTests/ToolSchemaTests.swift`, `Tests/MCPServerTests/SummaryTests.swift`, `scripts/test_mcp.py`

**Interfaces:**
- Consumes: `matchMenuTitle`, `resolveRef`, `axPress`, `clickAfterPress`, `currentFrame`, `activateApp`, `traverseApp`, `takesOverInput`.
- Produces:
  - `enum WindowAction: String, CaseIterable, Sendable { case raise, move, resize, minimize, restore, close }`
  - `struct WindowRequest: Sendable { let pid: pid_t; let action: WindowAction; let ref: String?; let title: String?; let point: CGPoint?; let size: CGSize? }`
  - `func parseWindowRequest(from args: [String: Value]?, pid: pid_t) throws -> WindowRequest`
  - `enum WindowError: Error, LocalizedError, Equatable` — `.noWindows(pid:)`, `.noMain(pid:titles:)`, `.missing(title:titles:)`, `.ambiguous(title:titles:)`, `.refOutside(ref:)`, `.refused(title:what:code:)`, `.noCloseButton(title:)`, `.notClosed(title:)`
  - `func chooseWindow(title: String?, titles: [String], mainIndex: Int?, pid: pid_t) throws -> Int`
  - `struct WindowOutcome: Sendable { let title: String; let action: WindowAction; let frame: CGRect?; let note: String? }`
  - `func windowSummary(_ outcome: WindowOutcome) -> String` e `func windowFrameNote(action: WindowAction, asked: WindowRequest, got: CGRect?) -> String?`
  - `@MainActor func runWindowRequest(_ request: WindowRequest, options: ActionOptions) async throws -> (ActionOutcome, WindowOutcome)`
  - `let windowTool: Tool` (`handsfree_window_and_traverse`, exige `["pid", "action"]`); `ToolResponse.windowSummary: String?`

- [ ] **Step 1: testes que falham** (`WindowTests.swift`)
  - `parseWindowRequest`: ação inválida → `'action' must be one of: raise, move, resize, minimize, restore, close.`; `move` sem `y` → `'move' needs 'x' and 'y'.`; `resize` sem `height` → `'resize' needs 'width' and 'height'.`; `move` com `x`,`y` guarda o ponto.
  - `chooseWindow`: título idêntico; frouxo (`"sem título"` casa `"Sem Título"`); ausente → `No window titled 'X'. Windows: A, (untitled)`; dois iguais → `'A' matches more than one window: A, A. Use ref.`; sem título e `mainIndex` → o principal; sem principal e uma janela → ela; sem principal e duas → `The application with PID 7 has 2 windows and no main one: A, B. Pass ref or title.`; lista vazia → `The application with PID 7 has no windows.`
  - `WindowError` restantes: `ref e9 is not inside a window.`, `Window "T" did not accept a new position: AXError -25200.`, `Window "T" has no close button.`, `Window "T" did not accept being closed.`
  - `windowSummary`: `Window "T": moved to (349,133).`, `resized to 560×482.`, `minimized.`, `restored.`, `closed.`, `raised.`; título vazio → `Window (untitled): …`.
  - `windowFrameNote`: pediu 200×100 e ficou 560×482 → `Asked for 200×100; the app kept 560×482.`; pediu (10,10) e ficou (10,25) → `Asked for (10,10); the app put it at (10,25).`; obedecido → `nil`.
  - schema: exige `["pid","action"]`, `action` com `enum` dos seis valores, tem `includeScreenshot`.
  - resumo: `ToolResponse` com `windowSummary` → `summary: Window "T": minimized. No changes.`
- [ ] **Step 2:** `make test` → falha.
- [ ] **Step 3:** implementar. Alvo por `ref`: `resolveRef` antes de qualquer leitura; se o papel não é `AXWindow`, o atributo `AXWindow` do elemento; sem ele → `.refOutside`. Por título ou padrão: `AXWindows` + `AXMainWindow` (índice por `CFEqual`) e `chooseWindow`. Ações conforme a spec; `close`: `clickAfterPress(axPress(botão))`, `nil` → `.notClosed`. `raise`: `AXMinimized=false` se preciso, `AXRaise`, `AXMain=true`, `await activateApp`. Leitura antes, ação, espera `delayAfterAction` (padrão 0,2 s; 0,6 s em `minimize`/`restore`, que animam), leitura depois. Handler: ramo `windowTool.name` como o do menu, `accessibilityOnly` verdadeiro, `WindowError`/`RefError` → `MCPError.invalidParams`.
- [ ] **Step 4:** `make test` → passa; rebuild.
- [ ] **Step 5: ao vivo** (`test_window`, na suíte padrão, TextEdit em segundo plano com o Finder na frente): guarda o frame; `move` +40/+30 e confere o frame no `list_apps`/dump e que o app da frente não mudou; `resize`; `minimize` → `restore`; restaura o frame original; `title` inexistente → erro com `Windows:`; `raise` → o TextEdit fica na frente. Não testa `close` (fecharia o documento do teste).
- [ ] **Step 6:** commit `feat: move, resize, minimize, restore, close and raise windows`.

### Task 3: documentação

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`serverInstructions`), `README.md`, `llms.txt`, `CLAUDE.md`
- Test: `Tests/MCPServerTests/InstructionsTests.swift`

- [ ] **Step 1:** teste que falha: `serverInstructions` contém `handsfree_window_and_traverse`, `handsfree_clipboard` e `confidential`.
- [ ] **Step 2:** `make test` → falha.
- [ ] **Step 3:** parágrafos em `serverInstructions`; linhas das duas ferramentas em `README.md` e `llms.txt` (e "fifteen tools"); bullets em `CLAUDE.md`.
- [ ] **Step 4:** `make fmt && make verify && python3 scripts/test_mcp.py && python3 scripts/test_mcp.py --test browser && python3 scripts/test_contract.py` → tudo passa.
- [ ] **Step 5:** commit `docs: document the window and clipboard tools`.
