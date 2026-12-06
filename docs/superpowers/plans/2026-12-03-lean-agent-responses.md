# Respostas enxutas para agentes — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cortar os tokens e a latência de cada chamada MCP: o agente para de abrir screenshot por padrão, o modo combinado volta a devolver diff, respostas curtas vêm inline e o screenshot só é capturado quando faz sentido. Também corrige o roubo de foco do `refresh_traversal` e o `package.json` desatualizado.

**Architecture:** Toda lógica nova vira função livre e pura em `Sources/MCPServer/MCPServer.swift` (testável com `@testable import handsfree_mac`). O diff passa a ser calculado no servidor (`diffTraversals`), e não mais pelo `performAction` do SDK: assim o modo combinado ganha diff e o O(n²) do SDK sai do caminho. Os tipos de diff do SDK não têm `init` público, por isso o diff usa um tipo próprio.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing (`import Testing`, `@Test`, `#expect`), MCP swift-sdk, MacosUseSDK (revisão `a2d7866`).

**Spec:** revisão do projeto feita na conversa de 2026-12-03: itens 1, 2, 3 e 8, os dois bugs e a redação neutra das instruções. Este plano carrega todas as decisões; não é preciso ler a conversa.

## Global Constraints

- Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create feat/lean-agent-responses`, depois `cd .worktrees/feat-lean-agent-responses`. `.worktrees/` já está no `.gitignore`.
- Build depois de **toda** mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift test 2>&1 | tail -20`.
- Ponta a ponta: `python3 scripts/test_mcp.py` (sobe o binário novo). Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- Antes de cada commit: `make fmt && make verify`.
- Commits em inglês, Conventional Commits, **sem** trailer `Co-Authored-By` (regra do CLAUDE.md global do usuário).
- Os nomes das ferramentas e os parâmetros existentes não mudam. Só entra um parâmetro novo: `screenshot`.
- Nos testes, `ElementData`/`ResponseData`/`TraversalDiff` são criados via JSON. Use os helpers `element(_:)` e `response(_:)` de `Tests/MCPServerTests/ResponseFilteringTests.swift`.

## Review Focus

- Modo combinado em que a digitação muda o texto de um campo: o `~` precisa aparecer com o texto antigo → novo (Task 2).
- Dois elementos com o mesmo papel a menos de 5pt um do outro: cada um casa com o mais próximo, sem casar duas vezes (Task 2).
- Resposta com exatamente 20 linhas vem inline; com 21, não vem (Task 3).
- Uma ferramenta que falha sem pedir screenshot ainda captura a imagem, porque é aí que o agente precisa dela (Task 4).
- `refresh_traversal` chamado com o terminal em primeiro plano: o terminal continua na frente depois (Task 5).

---

### Task 1: Instruções do servidor neutras e sem screenshot obrigatório

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift:1794-1820` (texto do `instructions:`)
- Test: `Tests/MCPServerTests/InstructionsTests.swift` (novo)

**Interfaces:**
- Produces: `let serverInstructions: String` (top-level, em `MCPServer.swift`), passado a `Server(... instructions: serverInstructions ...)`.

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import handsfree_mac

struct InstructionsTests {
    @Test func test_instructions_areClientNeutralAndScreenshotOptional() {
        #expect(!serverInstructions.contains("Read tool"))
        #expect(!serverInstructions.contains("Grep/Read"))
        #expect(!serverInstructions.contains("Always check the screenshot"))
        #expect(serverInstructions.contains("screenshot: true"))
        #expect(serverInstructions.contains("content:"))
    }
}
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter InstructionsTests` → erro de compilação `cannot find 'serverInstructions'`.

- [ ] **Step 3: Criar `serverInstructions` com este texto exato e usá-lo no `Server(...)`**

```text
Each call returns a short text summary:
- file: full accessibility dump (.txt), one element per line: [Role] "text" x:N y:N w:W h:H visible. Diff lines start with + added, - removed, ~ modified. Search it (e.g. grep) instead of opening it whole.
- content: the file inline, when it is short. Then there is no need to open the file.
- visible_elements: on-screen elements with coordinates.
- screenshot: PNG of the target window. Captured on open_application, on errors, or when you pass screenshot: true. View it only when the summary is ambiguous or an action seemed to have no effect.

Chain actions to save calls: click_and_traverse takes `text` and `pressKey` (click, type and press in one call); type_and_traverse takes `pressKey`.

Clicking: pass x, y, w, h from the dump unchanged (the tool clicks the center), or use `element` to match by text. Never derive coordinates from the screenshot: its pixels are not screen coordinates.
```

- [ ] **Step 4: Rodar e ver passar** — `swift test --filter InstructionsTests` → PASS.

- [ ] **Step 5: Commit** — `feat: make server instructions client-neutral and screenshot optional`

---

### Task 2: Diff calculado no servidor (inclusive no modo combinado)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` — novo `diffTraversals` perto de `buildToolResponse` (`:633`); `buildToolResponse` (`:670-747`); handler: troca `options.showDiff = true` por `options.traverseBefore = true` nos 7 cases (`:1963, 1982, 2000, 2016, 2029, 2041, 2054`); apagar `hasDiff = false` no modo combinado (`:2165`).
- Test: `Tests/MCPServerTests/DiffTests.swift` (novo), `Tests/MCPServerTests/ComposedResultTests.swift`

**Interfaces:**
- Produces:
  - `struct ElementChange { let before: ElementData; let after: ElementData }`
  - `struct TraversalChanges { var added: [ElementData]; var removed: [ElementData]; var modified: [ElementChange] }`
  - `func diffTraversals(before: ResponseData, after: ResponseData) -> TraversalChanges`
- `buildToolResponse(_:hasDiff:)` mantém a assinatura. Com `hasDiff == true` e os dois `traversalBefore`/`traversalAfter` presentes, ele usa `diffTraversals` e ignora `result.traversalDiff`.

Regras do casamento (as mesmas do SDK, menos as mudanças só de coordenada, que o servidor já descartava):
- Só casa elemento com o mesmo `role`.
- Os dois têm `x,y`: casa com o `after` ainda livre mais próximo, se a distância for ≤ 5pt.
- Os dois sem `x,y`: casa se `text` for igual e não nulo.
- Par casado com `text` diferente → `modified`. `before` sem par → `removed`. `after` sem par → `added`, na ordem da travessia.
- Indexar os `after` num `[String: [Int]]` por papel, para não comparar com todos (isso já resolve a parte do SDK no item 10).
- Em `buildToolResponse`, cada `ElementChange` vira `DiffModifiedElement` com uma única `DiffAttributeChange(attributeName: "text", addedText: nil, removedText: nil, oldValue: before.text, newValue: after.text)`. O filtro de scroll bar e o `findTextForElement` continuam como estão.

- [ ] **Step 1: Write the failing tests** em `DiffTests.swift`

```swift
@Test func test_diff_textChangeIsModified() {
    let b = element(#"{"role":"AXTextField","text":"","x":0,"y":0,"width":100,"height":20}"#)
    let a = element(#"{"role":"AXTextField","text":"hello","x":0,"y":0,"width":100,"height":20}"#)
    let d = diffTraversals(before: response([b]), after: response([a]))
    #expect(d.modified.map(\.after.text) == ["hello"])
    #expect(d.added.isEmpty && d.removed.isEmpty)
}
@Test func test_diff_smallMoveSameTextIsNoChange()   // x 0 → 3: tudo vazio
@Test func test_diff_bigMoveIsRemovedPlusAdded()     // x 0 → 10: 1 removed, 1 added
@Test func test_diff_nearestWinsAndNoDoubleMatch()   // before [A@0], after [A@4, A@1]: casa com A@1, A@4 vira added
@Test func test_diff_positionlessMatchByText()       // os dois sem x/y e text "OK": tudo vazio
@Test func test_buildToolResponse_diffsWithoutSDKDiff() {
    // ActionResult(traversalBefore: [campo ""], traversalAfter: [campo "hi", botão "Sent"], traversalDiff: nil)
    // hasDiff: true → diff.added.map(\.text) == ["Sent"], diff.modified.first?.changes.first?.newValue == "hi"
}
```

Em `ComposedResultTests.swift`: `test_merge_keepsBeforeTraversalFromPrimary`, em que `primary` tem `traversalBefore` com um elemento e o resultado mantém esse elemento.

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter "DiffTests|ComposedResultTests"` → `cannot find 'diffTraversals'`.

- [ ] **Step 3: Implementar `diffTraversals` e trocar `buildToolResponse` para usá-lo.**

- [ ] **Step 4: Ajustar o handler.** Nos 7 cases de input, `options.traverseBefore = true` no lugar de `options.showDiff = true`. Com isso o SDK não calcula mais o diff dele (`validated()` só liga as travessias quando `showDiff` está ligado). Apagar `hasDiff = false` no ramo composto. O `primaryOpts` já herda `traverseBefore = true`, e `mergeComposedResults` já mantém o `traversalBefore` do primário.

- [ ] **Step 5: Rodar tudo** — `swift test` → PASS, inclusive o `test_buildToolResponse_dropsScrollBarAndCoordinateOnlyChanges` existente.

- [ ] **Step 6: Ponta a ponta** — `python3 scripts/test_mcp.py --test click --app TextEdit`. O summary do click não pode dizer `No diff.`.

- [ ] **Step 7: Commit** — `perf: compute traversal diff in the server and keep it in composed mode`

---

### Task 3: Conteúdo curto inline no summary

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` — `buildCompactSummary` (`:794`) e a chamada no handler (`:2280`)
- Test: `Tests/MCPServerTests/SummaryTests.swift` (novo)

**Interfaces:**
- Produces: `func inlineContent(_ fileText: String, maxLines: Int = 20) -> [String]`, que retorna `["content:"] + cada linha com prefixo "  "`, ou `[]` quando o texto está vazio ou tem mais de `maxLines` linhas.
- `buildCompactSummary(..., fileText: String = "")`: novo parâmetro no fim. O handler passa `resultTextString`.

Quando `inlineContent` não vem vazio: entra no lugar da linha `hint:`, e a seção `visible_elements` (diff ou travessia) é omitida, porque repetiria o que já está inline. `file:` continua.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func test_inline_twentyLinesInlined() {
    let text = (1...20).map { "+ [AXButton] \"b\($0)\"" }.joined(separator: "\n")
    #expect(inlineContent(text).count == 21)
    #expect(inlineContent(text)[0] == "content:")
}
@Test func test_inline_twentyOneLinesNot()   // 21 linhas → []
@Test func test_inline_emptyNot()            // "" → []
@Test func test_summary_inlineReplacesHintAndVisibleElements()
    // ToolResponse com diff de 1 added visível; summary contém "content:", não contém "hint:" nem "visible_elements:"
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter SummaryTests`.
- [ ] **Step 3: Implementar `inlineContent` e ligar em `buildCompactSummary`.**
- [ ] **Step 4: Rodar e ver passar** — `swift test` → PASS.
- [ ] **Step 5: Commit** — `feat: inline short responses in the tool summary`

---

### Task 4: Screenshot só quando pedido, no open ou em erro

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` — schemas (`:1465-1785`), lista `allTools` (`:1788`), bloco de captura no handler (`:2268-2278`)
- Modify: `README.md` (parâmetros comuns), `llms.txt`
- Test: `Tests/MCPServerTests/ScreenshotPolicyTests.swift` (novo)

**Interfaces:**
- Produces:
  - `func shouldCaptureScreenshot(toolName: String, requested: Bool?, isError: Bool) -> Bool`: `requested ?? (isError || toolName == "handsfree_open_application_and_traverse")`. Com `requested == false` não captura nem em erro.
  - `let commonToolProperties: [String: Value]`, que por enquanto só tem `"screenshot": {"type":"boolean","description":"Optional. Save a PNG of the target window. Default: only on open_application and on errors."}`.
  - `func withCommonProperties(_ schema: Value) -> Value`: junta `commonToolProperties` dentro de `properties` sem sobrescrever chave existente e preserva `required`. O plano 2 adiciona mais propriedades aqui.
- Todos os 9 `Tool(... inputSchema: withCommonProperties(xSchema))`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func test_policy_openCapturesByDefault() { #expect(shouldCaptureScreenshot(toolName: "handsfree_open_application_and_traverse", requested: nil, isError: false)) }
@Test func test_policy_clickSkipsByDefault()   // click, nil, false → false
@Test func test_policy_errorCaptures()         // click, nil, true → true
@Test func test_policy_explicitFalseWins()     // open, false, true → false
@Test func test_withCommonProperties_addsScreenshotKeepsRequired()
    // schema com properties {pid} e required [pid] → properties tem pid e screenshot; required == [pid]
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter ScreenshotPolicyTests`.
- [ ] **Step 3: Implementar.** No handler, só chamar `captureWindowScreenshot` quando `shouldCaptureScreenshot(toolName: params.name, requested: try getOptionalBool(from: params.arguments, key: "screenshot"), isError: isError)` for verdadeiro.
- [ ] **Step 4: Rodar** — `swift test` → PASS. Depois `python3 scripts/test_mcp.py --test tools`: cada ferramenta lista `screenshot`.
- [ ] **Step 5: Documentar** `screenshot` em "Common optional parameters" do `README.md` e no `llms.txt`.
- [ ] **Step 6: Commit** — `perf: capture screenshots only on open, on error, or on request`

---

### Task 5: `refresh_traversal` devolve o foco

O SDK ativa o app alvo dentro de `traverseAccessibilityTree` (`AccessibilityTraversal.swift:153`), mas o handler só salva e restaura o app da frente quando `isDisruptive` (`:2072`), e o refresh fica de fora.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift:2071-2110, 2196-2205`
- Modify: `scripts/test_mcp.py` (`test_refresh`, `:369`)

- [ ] **Step 1: Teste e2e que falha.** Em `test_refresh`, ler o app da frente antes e depois com `subprocess.run(["lsappinfo", "info", "-only", "name", subprocess.run(["lsappinfo","front"],capture_output=True,text=True).stdout.strip()], ...)` e falhar se mudar.
- [ ] **Step 2: Rodar e ver falhar** — `python3 scripts/test_mcp.py --test refresh` a partir do terminal, com outro app como alvo.
- [ ] **Step 3: Corrigir.** Salvar `savedFrontmostApp` e `savedCursorPos` em **todas** as ferramentas. O `InputGuard.shared.engage` continua só para `isDisruptive`. A restauração do foco perde a condição `isDisruptive`.
- [ ] **Step 4: Rodar e ver passar** — o mesmo comando → PASS. `swift test` → PASS.
- [ ] **Step 5: Commit** — `fix: restore frontmost app after refresh_traversal`

---

### Task 6: `package.json` e wrapper com metadados e toolchain certos

**Files:**
- Modify: `package.json`: `"license": "BUSL-1.1"`, `"author": "Diaszano"`; `postinstall` e `build` passam a `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build -c release`.
- Modify: `bin/handsfree-mac:18`: o mesmo `xcrun --toolchain ...` no build automático.

- [ ] **Step 1: Editar os dois arquivos.**
- [ ] **Step 2: Verificar** — `node -e "JSON.parse(require('fs').readFileSync('package.json'))" && bash -n bin/handsfree-mac` → sem saída.
- [ ] **Step 3: Commit** — `fix: correct package.json license, author and build toolchain`

---

## Fechamento

- [ ] `make fmt && make verify` → tudo verde.
- [ ] `python3 scripts/test_mcp.py` → todos os testes passam.
- [ ] Comparar o tamanho do summary de um `click` com `text` + `pressKey` antes e depois, usando o mesmo app e a mesma ação, e anotar no PR.
