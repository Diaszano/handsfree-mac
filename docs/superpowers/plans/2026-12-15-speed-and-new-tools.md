# Otimizações e novas funcionalidades — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deixar o servidor mais rápido e mais capaz nos seis pontos que a varredura de 2026-12-15 apontou: colar textos longos, listar apps e janelas, esperar por um elemento, arrastar e passar o mouse, diff de rolagem útil e auto-scroll que alcança alvos distantes.

**Architecture:** Tudo no servidor; o MacosUseSDK não muda. As regras ficam em funções puras (decidir colar, montar o caminho do arrasto, calcular o passo de rolagem, filtrar o diff de rolagem, formatar a lista de apps) e o handler de `CallTool` só as conecta. Código novo que posta eventos ou mexe na área de transferência vai para `Sources/MCPServer/Pointer.swift` e `Sources/MCPServer/Paste.swift`; a ferramenta de listagem vai para `Sources/MCPServer/AppList.swift`. As ferramentas passam de 9 para 12.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk, MacosUseSDK (revisão `a2d7866`), AppKit (`NSPasteboard`, `NSWorkspace`), CoreGraphics (`CGEvent`).

**Spec:** varredura feita na conversa de 2026-12-15 (seção "Otimizações e funcionalidades que valem a pena"). Este plano carrega todas as decisões e medições; não é preciso ler a conversa.

## Global Constraints

- **Pré-requisito:** o plano `2026-12-15-audit-corrections.md` já está no `main`. Este plano usa `releaseModifiers()`, `pressedWithModifiers`, `resolveKeyName(_:)`, `withStderrSilenced(_:)`, `scrollIntoViewIfNeeded(pid:point:) -> CGPoint?` e a suíte `scripts/test_mcp.py` com `--test browser` e `scripts/fixtures/long.html`.
- Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create feat/speed-and-new-tools`, depois `cd .worktrees/feat-speed-and-new-tools`. Com card do Jira, o nome vira `feat/<chave>-speed-and-new-tools` e todo commit ganha `Ref: <CHAVE>`.
- Build depois de **toda** mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift test 2>&1 | tail -20`. Ponta a ponta: `python3 scripts/test_mcp.py`. Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- Antes de cada commit: `make fmt && make verify` (saída 0; as linhas `No solution found when resolving dependencies` são do mise, não do projeto).
- Commits em inglês, Conventional Commits, **sem** trailer `Co-Authored-By`.
- Nomes e parâmetros existentes não mudam. Entram: os parâmetros `paste`, `waitFor`, `waitTimeout` e as ferramentas `handsfree_list_apps`, `handsfree_drag_and_traverse`, `handsfree_hover_and_traverse`.
- Descrições de ferramenta seguem o padrão de `Tools.swift`: uma frase, sem repetir o que está em `serverInstructions`.
- Eventos sintéticos novos usam `CGEventSource(stateID: .hidSystemState)` e `post(tap: .cghidEventTap)`, como o SDK.
- Uma linha de rolagem vale cerca de 40 px (medido no Safari: `deltaY: 10` moveu 400 px).

## Review Focus

- Área de transferência com imagem ou arquivo antes de colar: depois da chamada o conteúdo original volta inteiro, inclusive quando a chamada é cancelada com Esc ou falha (Task 1).
- `waitFor` que nunca aparece: a chamada termina em `waitTimeout`, devolve erro e ainda entrega o dump do último estado (Task 3).
- Arrasto com origem igual ao destino: vira um clique, sem travar nem dividir por zero (Task 4).
- Rolagem que não move nada (fim da página): o diff diz `No changes.` em vez de listar a tela inteira (Task 5).
- Alvo acima da janela a milhares de pixels: o passo é calculado com a distância restante a cada iteração e nunca passa de meia janela, para não pular o alvo (Task 6).

---

### Task 1: Colar textos longos em vez de digitar

Digitar custa 30 ms por caractere (medido: 21 caracteres em 0,63 s); 1000 caracteres levam 30 s e estouram o watchdog de 30 s do bloqueador. Colar é uma tecla.

**Files:**
- Create: `Sources/MCPServer/Paste.swift`
- Modify: `Sources/MCPServer/MCPServer.swift` (ramos `typeTool` e `clickTool` + `restoreInput`), `Sources/MCPServer/Tools.swift` (`typeTool`, `clickTool`)
- Test: `Tests/MCPServerTests/PasteTests.swift` (novo)

**Interfaces:**
- Produces:
  - `let pasteThreshold = 200`
  - `func shouldPaste(text: String, requested: Bool?) -> Bool` — `requested ?? (text.count > pasteThreshold)`.
  - `typealias PasteboardSnapshot = [[NSPasteboard.PasteboardType: Data]]`
  - `func snapshotPasteboard(_ pasteboard: NSPasteboard = .general) -> PasteboardSnapshot` — um dicionário por item, com os dados de cada tipo.
  - `func restorePasteboard(_ snapshot: PasteboardSnapshot, to pasteboard: NSPasteboard = .general)` — `clearContents()` e regrava cada item.
  - `func textInputAction(_ text: String, requested: Bool?, pasteboard: NSPasteboard = .general) -> (action: InputAction, snapshot: PasteboardSnapshot?)` — quando `shouldPaste`: tira o snapshot, grava `text` como `.string` e devolve `.press(keyName: resolveKeyName("v"), flags: .maskCommand)`; senão `(.type(text: text), nil)`.
- Parâmetro novo `paste` (boolean) em `typeTool` e `clickTool`: `"Optional. true pastes the text through the clipboard, false always types. Default: paste above 200 characters."`
- No handler: `var pasteboardSnapshot: PasteboardSnapshot?`; quando preenchido, `pressedWithModifiers = true` e `restoreInput()` chama `restorePasteboard` (antes de `releaseModifiers`). O caminho colado conta como texto para `withStderrSilenced` só no log do servidor: não logar o texto.

- [ ] **Step 1: Write the failing tests**

```swift
import AppKit
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct PasteTests {
    @Test func test_shouldPaste_thresholdAndOverride() {
        #expect(!shouldPaste(text: String(repeating: "a", count: 200), requested: nil))
        #expect(shouldPaste(text: String(repeating: "a", count: 201), requested: nil))
        #expect(shouldPaste(text: "hi", requested: true))
        #expect(!shouldPaste(text: String(repeating: "a", count: 5000), requested: false))
    }

    @Test func test_pasteboard_snapshotRoundTrip() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original", forType: .string)
        let (action, snapshot) = textInputAction("novo texto", requested: true, pasteboard: board)
        #expect(board.string(forType: .string) == "novo texto")
        if case .press(_, let flags) = action { #expect(flags == .maskCommand) } else { Issue.record("expected a key press") }
        restorePasteboard(snapshot ?? [], to: board)
        #expect(board.string(forType: .string) == "original")
        board.releaseGlobally()
    }

    @Test func test_textInputAction_typesShortText() {
        let (action, snapshot) = textInputAction("oi", requested: nil)
        if case .type(let text) = action { #expect(text == "oi") } else { Issue.record("expected typing") }
        #expect(snapshot == nil)
    }
}
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter PasteTests`.
- [ ] **Step 3: Implementar** `Paste.swift`; no handler trocar `.type(text:)` por `textInputAction(…)` nos dois ramos (primário do `typeTool`, encadeado do `clickTool`) lendo `paste` com `getOptionalBool`; adicionar o parâmetro em `Tools.swift`.
- [ ] **Step 4: Rodar e ver passar**, depois `python3 scripts/test_mcp.py` → passa.
- [ ] **Step 5: Verificação ao vivo** — com `pbcopy` gravar `ORIGINAL`; `type_and_traverse` no TextEdit com 1000 caracteres; afirmar: chamada abaixo de 2 s, área de texto com os 1000 caracteres, `pbpaste` devolve `ORIGINAL`. Acrescentar isso como `test_paste` em `scripts/test_mcp.py`.
- [ ] **Step 6: Commit** — `feat: paste long text through the clipboard instead of typing it`.

---

### Task 2: `handsfree_list_apps`

Hoje só se obtém um PID abrindo o app, o que o traz para a frente.

**Files:**
- Create: `Sources/MCPServer/AppList.swift`
- Modify: `Sources/MCPServer/Tools.swift` (ferramenta + `allTools`), `Sources/MCPServer/MCPServer.swift` (retorno antecipado no handler, antes de salvar foco e cursor)
- Test: `Tests/MCPServerTests/AppListTests.swift` (novo), `Tests/MCPServerTests/ToolSchemaTests.swift`

**Interfaces:**
- Produces:
  - `struct AppWindowInfo { let title: String; let frame: CGRect }`
  - `struct AppInfo { let pid: pid_t; let name: String; let bundleID: String?; let frontmost: Bool; let windows: [AppWindowInfo] }`
  - `func formatAppList(_ apps: [AppInfo]) -> String` — uma linha por app, `pid:<pid> "<nome>" <bundleID ou -> [frontmost]`, seguida de uma linha por janela com dois espaços de recuo: `window "<título>" x:<x> y:<y> w:<w> h:<h>`. Apps na ordem recebida; lista vazia devolve `No regular apps running.`
  - `func collectApps() -> [AppInfo]` — `NSWorkspace.shared.runningApplications` com `activationPolicy == .regular`, ordenados por nome; janelas via `AXWindows` + `AXTitle` + `getAXElementFrame`, com `AXUIElementSetMessagingTimeout` de 1 s por app.
  - `let listAppsTool` — nome `handsfree_list_apps`, descrição `"Lists running apps with their PIDs and windows, without activating anything."`, sem propriedades e sem `withCommonProperties`. Entra em `allTools` logo depois de `openAppTool`.
- No handler: `if params.name == listAppsTool.name { return .init(content: [.text(text: formatAppList(collectApps()), …)], isError: false) }` — sem bloqueador, sem arquivo, sem screenshot.

- [ ] **Step 1: Write the failing tests**

```swift
import CoreGraphics
import Testing

@testable import handsfree_mac

struct AppListTests {
    @Test func test_formatAppList_oneLinePerAppAndWindow() {
        let apps = [
            AppInfo(
                pid: 501, name: "Safari", bundleID: "com.apple.Safari", frontmost: true,
                windows: [AppWindowInfo(title: "Início", frame: CGRect(x: 0, y: 30, width: 1080, height: 960))]),
            AppInfo(pid: 77, name: "Kiri", bundleID: nil, frontmost: false, windows: []),
        ]
        #expect(
            formatAppList(apps) == """
                pid:501 "Safari" com.apple.Safari [frontmost]
                  window "Início" x:0 y:30 w:1080 h:960
                pid:77 "Kiri" -
                """)
    }

    @Test func test_formatAppList_empty() {
        #expect(formatAppList([]) == "No regular apps running.")
    }
}
```

Em `ToolSchemaTests`, renomear `test_tools_nineInOrder` para `test_tools_inOrder` e inserir `"handsfree_list_apps"` na segunda posição.

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** os quatro itens e o retorno antecipado.
- [ ] **Step 4: Rodar e ver passar**; em `scripts/test_mcp.py` acrescentar o nome a `expected` e um `test_list_apps` que exige uma linha `pid:` contendo `[frontmost]` e que o app em primeiro plano continue o mesmo depois da chamada (`osascript` antes e depois).
- [ ] **Step 5: Commit** — `feat: add handsfree_list_apps`.

---

### Task 3: Esperar por um elemento (`waitFor`)

Hoje a única espera é `delayAfterAction` fixo: ou sobra tempo, ou a página ainda não carregou.

**Files:**
- Modify: `Sources/MCPServer/Tools.swift` (`commonToolProperties`), `Sources/MCPServer/MCPServer.swift` (handler, `buildCompactSummary`, `serverInstructions`)
- Test: `Tests/MCPServerTests/WaitTests.swift` (novo)

**Interfaces:**
- Produces:
  - `func containsElement(_ response: ResponseData, text: String) -> Bool` — algum elemento cujo `text` contém `text`, sem diferenciar maiúsculas.
  - `func clampedWaitTimeout(_ requested: Double?) -> Double` — padrão `5`, limitado a `0.5...15`.
  - `func waitForElement(text: String, timeout: Double, pollNanoseconds: UInt64 = 250_000_000, traverse: () async -> ResponseData?) async -> (found: Bool, last: ResponseData?)` — chama `traverse` até `containsElement` ou o prazo; devolve sempre a última varredura.
- Parâmetros comuns novos: `waitFor` (string, `"After the action, wait until an element containing this text appears."`) e `waitTimeout` (number, `"Seconds to wait for waitFor (default 5, max 15)."`).
- No handler, depois de montar `actionResult` e antes de desligar o bloqueador: se `waitFor` veio, rodar `waitForElement` com `traverseAccessibilityTree(pid:onlyVisibleElements:)` na `MainActor`; a última varredura substitui `actionResult.traversalAfter`. Sem achar: `isError = true` e `buildCompactSummary` ganha o parâmetro `waitNote: String? = nil`, impresso como `wait: timed out after <n>s waiting for '<texto>'`; achando: `wait: '<texto>' appeared`. Para `open` sem PID ainda conhecido, usar `actionResult.traversalPid`.

- [ ] **Step 1: Write the failing tests**

```swift
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct WaitTests {
    private let empty = response([])
    private let loaded = response([element(#"{"role":"AXButton","text":"Finalizar compra"}"#)])

    @Test func test_containsElement_isCaseInsensitiveSubstring() {
        #expect(containsElement(loaded, text: "finalizar"))
        #expect(!containsElement(loaded, text: "Cancelar"))
    }

    @Test func test_clampedWaitTimeout() {
        #expect(clampedWaitTimeout(nil) == 5)
        #expect(clampedWaitTimeout(60) == 15)
        #expect(clampedWaitTimeout(0) == 0.5)
    }

    @Test func test_waitForElement_returnsWhenItAppears() async {
        var calls = 0
        let result = await waitForElement(text: "Finalizar", timeout: 2, pollNanoseconds: 1_000_000) {
            calls += 1
            return calls < 3 ? empty : loaded
        }
        #expect(result.found)
        #expect(calls == 3)
    }

    @Test func test_waitForElement_timesOutWithLastTraversal() async {
        let result = await waitForElement(text: "Nunca", timeout: 0.05, pollNanoseconds: 1_000_000) { loaded }
        #expect(!result.found)
        #expect(result.last?.elements.count == 1)
    }
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** as três funções, os dois parâmetros e a ligação no handler. Em `serverInstructions`, uma linha: `Pass waitFor to any tool to wait for content that loads after the action instead of guessing a delay.`
- [ ] **Step 4: Rodar e ver passar**; atualizar `ToolSchemaTests`/`InstructionsTests` se dependerem das listas alteradas.
- [ ] **Step 5: Verificação ao vivo** — acrescentar a `scripts/fixtures/long.html` um botão `CARREGAR` que, após 1500 ms, insere `<p>CARREGADO</p>`; em `test_browser`, clicar nele com `waitFor: "CARREGADO"` e exigir `wait: 'CARREGADO' appeared`; repetir com `waitFor: "JAMAIS", waitTimeout: 1` e exigir `timed out`.
- [ ] **Step 6: Commit** — `feat: wait for an element after any action`.

---

### Task 4: Arrastar e passar o mouse

O SDK tem `.move(point:)` mas o servidor não o expõe, e não há arrasto.

**Files:**
- Create: `Sources/MCPServer/Pointer.swift`
- Modify: `Sources/MCPServer/Tools.swift`, `Sources/MCPServer/MCPServer.swift` (dois ramos novos, texto do overlay, `buildCompactSummary`)
- Test: `Tests/MCPServerTests/PointerTests.swift` (novo), `Tests/MCPServerTests/ToolSchemaTests.swift`

**Interfaces:**
- Produces:
  - `func dragPath(from: CGPoint, to: CGPoint, steps: Int = 20) -> [CGPoint]` — `max(steps, 1)` pontos interpolados linearmente, o último igual a `to`; o ponto de origem não entra.
  - `func dragMouse(from: CGPoint, to: CGPoint, duration: Double) async throws` — `leftMouseDown` em `from`, espera 100 ms, um `leftMouseDragged` por ponto de `dragPath` espaçados por `duration / steps`, `leftMouseUp` em `to`. Lança `MCPError.internalError` se um evento não puder ser criado.
  - `let dragTool` — `handsfree_drag_and_traverse`; obrigatórios `pid`, `fromX`, `fromY`, `toX`, `toY` (number, `"… of the drag start/end, from the dump."`); opcional `duration` (number, `"Seconds the drag takes (default 0.5)."`, limitado a `0.1...5`). Descrição: `"Drags with the left button from one point to another: reorder, resize, move sliders, drop files."`
  - `let hoverTool` — `handsfree_hover_and_traverse`; `pid` + `pointProperties("the pointer rests on")`, obrigatórios `pid`, `x`, `y`. Descrição: `"Moves the pointer over x/y without clicking, to reveal tooltips and hover menus. Raise delayAfterAction for slow tooltips."`
  - Ambas entram no fim de `allTools`, antes de `refreshTool`.
- No handler:
  - `hoverTool`: `primaryAction = .input(action: .move(point: try hitPoint(from: params.arguments)))`, `options.traverseBefore = true`, `hasDiff = true`. O `restoreInput` devolve o cursor depois da varredura, então o dump ainda mostra o que o hover revelou.
  - `dragTool`: guardar `dragRequest = (from, to, duration)`; `primaryAction = .traverseOnly`; `hasDiff = true`. No bloco pós-ativação (onde hoje roda o auto-scroll), tirar a varredura "antes" e guardá-la em `searchTraversal` (já é reaproveitada como estado anterior do diff), depois `try await dragMouse(…)`.
  - Overlay: `"Dragging in app…"` e `"Hovering in app…"`. Resumo: `Dragged (x1,y1) -> (x2,y2). <diff>` e `Hovered at (x,y). <diff>`.

- [ ] **Step 1: Write the failing tests**

```swift
import CoreGraphics
import Testing

@testable import handsfree_mac

struct PointerTests {
    @Test func test_dragPath_endsOnTargetAndSkipsOrigin() {
        let path = dragPath(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 50), steps: 4)
        #expect(path == [CGPoint(x: 25, y: 12.5), CGPoint(x: 50, y: 25), CGPoint(x: 75, y: 37.5), CGPoint(x: 100, y: 50)])
    }

    @Test func test_dragPath_samePointAndBadSteps() {
        let point = CGPoint(x: 7, y: 7)
        #expect(dragPath(from: point, to: point, steps: 3) == [point, point, point])
        #expect(dragPath(from: .zero, to: point, steps: 0) == [point])
    }
}
```

Em `ToolSchemaTests`: acrescentar os dois nomes à lista em ordem e `#expect(required(dragTool) == ["pid", "fromX", "fromY", "toX", "toY"])`.

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** `Pointer.swift`, as duas ferramentas e os dois ramos.
- [ ] **Step 4: Rodar e ver passar**; acrescentar os nomes a `expected` em `scripts/test_mcp.py`.
- [ ] **Step 5: Verificação ao vivo** — em `test_mcp.py`, `test_drag`: no TextEdit, ler o `x` da janela, arrastar a barra de título 120 px para a direita, reler e exigir que o `x` da `AXWindow` aumentou entre 100 e 140; arrastar de volta. `test_hover`: passar o mouse sobre o botão de negrito com `delayAfterAction: 1.5` e exigir `status: success`.
- [ ] **Step 6: Commit** — `feat: add drag and hover tools`.

---

### Task 5: Diff de rolagem que mostra o que entrou na tela

O diff casa elementos por posição; rolar 10 linhas numa página gerou `201 added, 202 removed`. Para rolagem, o que o agente precisa é a lista do que agora está visível, com as coordenadas novas.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`buildToolResponse`, `buildCompactSummary`, handler)
- Test: `Tests/MCPServerTests/DiffTests.swift`

**Interfaces:**
- Produces: `func newlyVisible(before: [EnrichedElementData], after: [EnrichedElementData]) -> [EnrichedElementData]` — elementos de `after` com `in_viewport == true` que não casam com nenhum de `before` com `in_viewport == true`. Casamento por chave `role|text|Int(width)|Int(height)`, como multiconjunto (dois iguais antes e três depois → um novo). Elementos sem texto ficam de fora.
- `buildToolResponse(_:hasDiff:onlyVisible:)` ganha `scrollDiff: Bool = false`; quando `true`, o diff é `added = newlyVisible(...)` (convertido para `DiffElementData`, com coordenadas), `removed = []`, `modified = []`. O handler passa `params.name == scrollTool.name`.
- Resumo da rolagem: `Scrolled deltaY=<n> at (x,y). <k> now on screen.` ou `… No changes.` quando `k == 0`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func test_newlyVisible_ignoresElementsThatOnlyMoved() {
    func el(_ text: String, y: Double, visible: Bool) -> EnrichedElementData {
        EnrichedElementData(role: "AXButton", text: text, x: 10, y: y, width: 75, height: 19, in_viewport: visible)
    }
    let before = [el("LINHA-001", y: 100, visible: true), el("LINHA-002", y: 140, visible: true), el("LINHA-030", y: 1260, visible: false)]
    let after = [el("LINHA-001", y: -300, visible: false), el("LINHA-002", y: -260, visible: false), el("LINHA-030", y: 860, visible: true)]
    #expect(newlyVisible(before: before, after: after).compactMap(\.text) == ["LINHA-030"])
}

@Test func test_newlyVisible_emptyWhenNothingMoved() {
    let same = [EnrichedElementData(role: "AXButton", text: "fim", x: 1, y: 1, width: 5, height: 5, in_viewport: true)]
    #expect(newlyVisible(before: same, after: same).isEmpty)
}

@Test func test_newlyVisible_countsDuplicatesAsMultiset() {
    let one = EnrichedElementData(role: "AXButton", text: "Comprar", x: 1, y: 1, width: 5, height: 5, in_viewport: true)
    #expect(newlyVisible(before: [one], after: [one, one, one]).count == 2)
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** a função, o parâmetro e o texto do resumo.
- [ ] **Step 4: Rodar e ver passar**; em `test_browser`, exigir que o resumo de `deltaY: 10` contenha `now on screen`, que o arquivo de diff tenha menos de 60 linhas e que uma rolagem no fim da página (`deltaY: 100000` duas vezes; a segunda) diga `No changes.`
- [ ] **Step 5: Commit** — `feat: report what scrolled into view instead of a positional diff`.

---

### Task 6: Auto-scroll proporcional à distância

`scrollIntoViewIfNeeded` anda no máximo 3 linhas por passo, 30 passos: cerca de 3600 px. Além disso o clique falha com `Could not scroll the target … into view`.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`scrollIntoViewIfNeeded`)
- Test: `Tests/MCPServerTests/BeforeStateTests.swift`

**Interfaces:**
- Produces: `func scrollStepLines(distance: CGFloat, viewportHeight: CGFloat, lineHeight: CGFloat = 40) -> Int32` — `max(1, min(distance, viewportHeight / 2) / lineHeight)` arredondado para baixo: nunca menos de 1 linha, nunca mais de meia janela.
- `scrollIntoViewIfNeeded` deixa de calcular `linesPerStep` uma vez só: a cada passo recalcula a distância com o quadro atual do elemento seguro (`getAXElementFrame(targetElement)`, que acompanha a rolagem; medido: y foi de 2203 para 963) e chama `scrollStepLines`. Se o quadro não estiver disponível, usa a distância inicial menos o que já foi rolado (`linhas × 40`). O sinal continua: negativo revela o que está abaixo. `maxSteps` continua 30.

- [ ] **Step 1: Write the failing test**

```swift
@Test func test_scrollStepLines_scalesAndStaysWithinHalfAViewport() {
    #expect(scrollStepLines(distance: 30, viewportHeight: 960) == 1)
    #expect(scrollStepLines(distance: 200, viewportHeight: 960) == 5)
    #expect(scrollStepLines(distance: 5000, viewportHeight: 960) == 12)
    #expect(scrollStepLines(distance: 5000, viewportHeight: 40) == 1)
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** a função e o recálculo por passo nos dois laços (com texto e sem texto).
- [ ] **Step 4: Rodar e ver passar**; em `test_browser`, trocar a expectativa do último caso: clicar na última `LINHA` do dump (≈ 5900 px abaixo) agora deve dar título `CLICOU-<NNN>` em vez de erro. Manter o caso de erro apontando para um ponto 200000 px abaixo.
- [ ] **Step 5: Commit** — `feat: scale auto-scroll steps to the remaining distance`.

---

### Task 7: Documentação e fechamento

- [ ] **Step 1:** `README.md` (tabela de ferramentas: três linhas novas; parâmetros `paste`, `waitFor`, `waitTimeout`), `llms.txt` ("nine tools" → "twelve tools", seções das ferramentas novas, descrição do diff de rolagem).
- [ ] **Step 2:** `make fmt && make verify` → saída 0. `python3 scripts/test_mcp.py` e `--test browser` → passam.
- [ ] **Step 3:** Commit `docs: document paste, waitFor and the new tools` e abrir o PR `feat: faster typing, waits, and list, drag and hover tools` com corpo em pt-BR listando as tasks e os tempos medidos antes e depois na Task 1.
