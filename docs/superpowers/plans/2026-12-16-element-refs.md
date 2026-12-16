# Referência a elemento e ação por acessibilidade — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** As ferramentas aceitam `ref` (id do elemento impresso no dump) e agem pela API de acessibilidade sem ativar o app; mouse e teclado sintéticos ficam como caminho de volta.

**Architecture:** O id já guardado na `ElementStore` passa a ser impresso e levado até os tipos de resposta. Um arquivo novo, `ElementActions.swift`, resolve `ref` para `AXUIElement`, escolhe o alvo e executa `AXPress`/`AXValue`/`AXSelected`. O handler decide por chamada se ativa o app e engata o bloqueio.

**Tech Stack:** Swift 6, ApplicationServices (AXUIElement), swift-testing, MacosUseSDK (só entrada sintética e as três funções AX por ponto), `scripts/test_mcp.py` para teste ao vivo.

**Spec:** `docs/superpowers/specs/2026-12-16-element-refs-design.md`

## Global Constraints

- Toolchain: sempre `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift`; reconstruir logo após mexer em `Sources/`.
- Antes de cada commit: `make fmt && make verify` com saída 0. Commit só depois disso.
- Testes ao vivo só por `python3 scripts/test_mcp.py` (nunca pelas ferramentas `mcp__handsfree*`).
- Commits em inglês, Conventional Commits, assunto com no máximo 72 caracteres, sem atribuição de IA. Sem card do Jira (decisão do usuário).
- Textos exatos do desenho (copiar sem alterar):
  - `ref e42 is not in the last read of PID N. Read the app again (handsfree_refresh_traversal) and use a ref from that read.`
  - `ref e42 has no position on screen and does not accept AXPress.`
  - `method: ax-press` / `method: synthetic-click`
  - `No change after AXPress. If the click had no effect, repeat with synthetic: true.`
  - `AXPress returned <erro>; it may have taken effect. Check the diff before retrying.`
- Alvo de uma `ref`: o próprio elemento ou o ancestral mais próximo que aceita a ação, até 2 níveis (5 para `set_selected`).
- Só caem para o clique sintético: elemento sem alvo com `AXPress`, ou erro `kAXErrorActionUnsupported`, `kAXErrorNotImplemented`, `kAXErrorAttributeUnsupported`.

## Review Focus

1. `AXPress` que devolve `kAXErrorCannotComplete` depois de agir (abrir menu, folha modal): esperado nenhum clique sintético em seguida, aviso no resumo.
2. `ref` de um app usada com o `pid` de outro: esperado erro de `ref` vencida, nenhuma ação.
3. `click` com `ref` e `text`: o `AXPress` acontece com o app em segundo plano e a digitação vem depois da ativação; esperado que o texto caia no app alvo, não no app do usuário.
4. Chamada sem bloqueio logo depois de uma chamada cancelada por Esc: esperado que não herde o cancelamento.
5. `ref` para um elemento sem quadro e sem `AXPress` (item de menu fechado): esperado o erro de "no position", nenhum clique em (0,0).

---

### Task 1: Ids globais e impressos

**Files:**
- Modify: `Sources/MCPServer/Traversal.swift` (`ElementStore`)
- Modify: `Sources/MCPServer/MCPServer.swift` (`EnrichedElementData`, `DiffElementData`, `VisibleElement`, `enrichResponseData`, onde `buildToolResponse` monta `DiffElementData`, `formatElementLine`, linha `~` de `buildFlatTextResponse`, `buildVisibleElementsSection`)
- Test: `Tests/MCPServerTests/TraversalTests.swift`, `SummaryTests.swift`, `DiffTests.swift`

**Interfaces:**
- Produces: `id: String?` (último campo, padrão `nil`) em `EnrichedElementData`, `DiffElementData` e no protocolo `VisibleElement`. `ElementStore.element(pid:id:)` inalterado.

- [ ] **Step 1: Testes que falham**

```swift
// TraversalTests
@MainActor @Test func test_store_idsNeverRepeatAcrossAppsOrEviction() {
    let store = ElementStore(maxPids: 1)
    let a = store.assign(pid: 1, elements: [AXUIElementCreateApplication(201)])
    let b = store.assign(pid: 2, elements: [AXUIElementCreateApplication(202)])  // evicts pid 1
    let c = store.assign(pid: 1, elements: [AXUIElementCreateApplication(203)])
    #expect(Set(a + b + c).count == 3)
    #expect(store.element(pid: 1, id: a[0]) == nil)
}
// SummaryTests
@Test func test_formatElementLine_idIsLast() {
    let e = EnrichedElementData(role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4,
        in_viewport: true, state: ["checked"], id: "e7")
    #expect(formatElementLine(e) == #" [AXCheckBox] "Wi-Fi" x:1 y:2 w:3 h:4 visible checked #e7"#)
}
```

Mais: em `SummaryTests`, a linha de `visible_elements` de um elemento com `id: "e7"` termina em ` #e7`; em `DiffTests`, `buildFlatTextResponse` de uma mudança de estado em elemento com id `e1` contém `~ [AXCheckBox] "Wi-Fi" #e1 | state: 'unchecked' -> 'checked'`, e uma linha `+` de elemento novo termina em ` #<id>`.

Ajustar `test_store_evictsLeastRecentlyReadPid` e demais testes da store que assumem `"e1"` por app: guardar o id devolvido por `assign` em vez do literal.

- [ ] **Step 2: Rodar e ver falhar**

Run: `make test`
Expected: os testes novos falham (campo `id` inexistente = erro de compilação conta como falha; depois de criar o campo, falham nas expectativas).

- [ ] **Step 3: Implementar**

`ElementStore`: um único `nextNumber` da instância, fora de `AppElements`. Os três tipos ganham `id`; `enrichResponseData` e a montagem dos `DiffElementData` (added, removed, before/after de modified) copiam o id do `ElementData`. `formatElementLine` e `buildVisibleElementsSection` acrescentam `#id` como último item quando há id; a linha `~` põe ` #id` entre o texto e ` | `.

- [ ] **Step 4: Rodar e ver passar**

Run: `make test`
Expected: PASS, nenhum teste antigo quebrado (elementos sem id não imprimem nada).

- [ ] **Step 5: Ao vivo e commit**

Run: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -1 && python3 scripts/test_mcp.py && python3 scripts/test_contract.py`
Expected: 16/16 e contrato com saída 0 (se o contrato fixar o JSON dos elementos, incluir `id`).

```bash
make fmt && make verify && git add Sources Tests scripts && git commit -m "feat: print element ids and never reuse them"
```

### Task 2: Resolver `ref` e agir no elemento

**Files:**
- Create: `Sources/MCPServer/ElementActions.swift`
- Test: `Tests/MCPServerTests/ElementActionsTests.swift`

**Interfaces:**
- Consumes: `ElementStore.shared.element(pid:id:)`.
- Produces:

```swift
enum RefError: Error, LocalizedError { case stale(ref: String, pid: pid_t); case noPosition(ref: String) }
func normalizeRef(_ raw: String) -> String                      // "#e42" e " e42 " -> "e42"
@MainActor func resolveRef(pid: pid_t, ref: String) throws -> AXUIElement   // lança .stale
/// `start` ou o ancestral mais próximo, até `maxLevels` acima, para o qual `accepts` vale.
func nearestAccepting<T>(_ start: T, maxLevels: Int, parent: (T) -> T?, accepts: (T) -> Bool) -> T?
enum PressOutcome: Equatable { case pressed, unsupported, stale, ambiguous(String) }
func classifyPress(_ error: AXError) -> PressOutcome
func axParent(_ element: AXUIElement) -> AXUIElement?
func acceptsPress(_ element: AXUIElement) -> Bool               // AXPress entre as ações
func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool
func currentFrame(_ element: AXUIElement) -> CGRect?            // posição e tamanho lidos agora
func axPress(_ element: AXUIElement) -> PressOutcome
func axSetValue(_ element: AXUIElement, _ value: String) -> AXError
func axSetSelected(_ element: AXUIElement, _ selected: Bool) -> AXError
```

`classifyPress`: `.success` → `.pressed`; `.actionUnsupported`, `.notImplemented`, `.attributeUnsupported` → `.unsupported`; `.invalidUIElement` → `.stale`; qualquer outro → `.ambiguous("AXError <rawValue>")`.

- [ ] **Step 1: Testes que falham**

```swift
@Test func test_normalizeRef() {
    #expect(normalizeRef("#e42") == "e42" && normalizeRef(" e42 ") == "e42")
}
@MainActor @Test func test_resolveRef_unknownIsStale() {
    do { _ = try resolveRef(pid: 2_000_000_001, ref: "e42"); Issue.record("no throw") } catch {
        #expect(error.localizedDescription == "ref e42 is not in the last read of PID 2000000001. Read the app again (handsfree_refresh_traversal) and use a ref from that read.")
    }
}
@Test func test_noPositionMessage() {
    #expect(RefError.noPosition(ref: "e42").localizedDescription == "ref e42 has no position on screen and does not accept AXPress.")
}
@Test func test_nearestAccepting() {
    let parents = [1: 2, 2: 3, 3: 4]            // 1 -> 2 -> 3 -> 4
    func find(_ ok: Int, _ levels: Int) -> Int? { nearestAccepting(1, maxLevels: levels, parent: { parents[$0] }) { $0 == ok } }
    #expect(find(1, 2) == 1 && find(3, 2) == 3 && find(4, 2) == nil && find(4, 5) == 4)
}
@Test func test_classifyPress() {
    #expect(classifyPress(.success) == .pressed)
    for e: AXError in [.actionUnsupported, .notImplemented, .attributeUnsupported] { #expect(classifyPress(e) == .unsupported) }
    #expect(classifyPress(.invalidUIElement) == .stale)
    #expect(classifyPress(.cannotComplete) == .ambiguous("AXError -25204"))
}
```

- [ ] **Step 2: Rodar e ver falhar** — `make test`, Expected: erro de compilação (símbolos inexistentes).
- [ ] **Step 3: Implementar `ElementActions.swift`** conforme as assinaturas. As funções que tocam `AXUIElement` são finas (uma chamada AX cada).
- [ ] **Step 4: Rodar e ver passar** — `make test`, Expected: PASS.
- [ ] **Step 5: Commit**

```bash
make fmt && make verify && git add Sources Tests && git commit -m "feat: resolve element refs and act on them through accessibility"
```

### Task 3: Ferramentas AX com `ref` e sem ativar o app

**Files:**
- Modify: `Sources/MCPServer/Tools.swift` (`setValueTool`, `pressAXTool`, `setSelectedTool`: propriedade `ref`, `required` sem `x`/`y`)
- Modify: `Sources/MCPServer/MCPServer.swift` (`runStep`, os três `case` do handler, `isDisruptive`, detecção de `app_switch`, linhas de resumo das três)
- Modify: `scripts/test_mcp.py` (`test_ax_tools`; extrair de `test_refresh` um `watch_front(fn)` que devolve `(resultado, apps vistos na frente)`)
- Test: `Tests/MCPServerTests/ToolSchemaTests.swift`, `SummaryTests.swift`

**Interfaces:**
- Consumes: tudo de Task 2.
- Produces: `@MainActor func runStep(options: ActionOptions, before: Bool, after: Bool, perform: @MainActor () async -> String?) async -> ActionOutcome` — lê antes, chama `perform` (devolve a mensagem de erro ou `nil`), espera `clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)`, lê depois. `refProperty` em `Tools.swift` (descrição: `Optional. Element id from the dump (e.g. "e42", the #e42 at the end of a line). Preferred over x/y.`).

- [ ] **Step 1: Testes que falham**

Unidade: `ToolSchemaTests` — as três ferramentas têm `ref` e `required == ["pid"]` (`set_value`: `["pid", "value"]`). `SummaryTests` — com `ref: "e42"` nos argumentos, as frases são `AX pressed #e42.`, `AX set value '…' on #e42.`, `AX set selected=true on #e42.` (seguidas do resumo do diff).

Ao vivo, em `test_ax_tools` (TextEdit aberto, depois Finder ativado para deixá-lo em segundo plano):
- `set_value` com a `ref` da área de texto escreve o valor (aparece na leitura seguinte), e `watch_front` vê só o Finder na frente;
- `press_ax` por coordenada num botão da janela do TextEdit: `watch_front` vê só o Finder;
- `press_ax` com `ref: "e999999"`: erro com o texto de `ref` vencida;
- `set_value` sem `ref` e sem `x`/`y`: erro `Either 'ref' or both 'x' and 'y' must be provided`.

- [ ] **Step 2: Rodar e ver falhar** — `make test` e `python3 scripts/test_mcp.py --test ax`; Expected: esquema/resumo falham; ao vivo, o app da frente muda e `ref` é ignorada.
- [ ] **Step 3: Implementar**

Nos três `case`: com `ref`, `resolveRef` (antes de qualquer leitura), alvo por `nearestAccepting` (2 níveis; 5 para `set_selected`; aceita = `acceptsPress` / `isSettable(kAXValueAttribute)` / `isSettable(kAXSelectedAttribute)`), e `perform` chama `axPress`/`axSetValue`/`axSetSelected` no alvo; sem alvo, erro `ref eN does not accept <AXPress|AXValue|AXSelected>.`; `.stale` vira a mensagem de `ref` vencida. Sem `ref`, `perform` chama direto `pressAccessibilityElement` / `setAccessibilityValue` / `setAccessibilitySelected` do SDK (o texto de `set_value` continua fora do log: usar `withStderrSilenced`). As três marcam a chamada como não disruptiva: `isDisruptive` falso, sem `activateApp`, sem bloqueio, sem restauração, sem checagem de cancelamento, e a detecção de `app_switch` passa a exigir `isDisruptive`.

- [ ] **Step 4: Rodar e ver passar** — `make test`; rebuild; `python3 scripts/test_mcp.py`; Expected: PASS, 16/16. Se uma ação AX falhar só com o app em segundo plano, registrar o app e o erro e reativar a ativação apenas nessa ferramenta (o desenho prevê).
- [ ] **Step 5: Commit**

```bash
make fmt && make verify && git add Sources Tests scripts && git commit -m "feat: AX tools take a ref and no longer activate the app"
```

### Task 4: `click` pela API primeiro

**Files:**
- Modify: `Sources/MCPServer/Tools.swift` (`clickTool`: `ref`, `synthetic`)
- Modify: `Sources/MCPServer/MCPServer.swift` (`case clickTool.name`, `ToolResponse`, `buildCompactSummary`)
- Modify: `scripts/test_mcp.py` (`test_browser`, `test_click`), `scripts/fixtures/long.html` se faltar um alvo
- Test: `Tests/MCPServerTests/SummaryTests.swift`, `ToolSchemaTests.swift`

**Interfaces:**
- Consumes: Task 2; `runStep(options:before:after:perform:)` de Task 3; `id` em `EnrichedElementData` de Task 1.
- Produces: `ToolResponse.method: String?` e `ToolResponse.actionNote: String?`.

- [ ] **Step 1: Testes que falham**

Unidade (`SummaryTests`): resposta com `method = "ax-press"` e diff vazio → o resumo contém `method: ax-press` e `No change after AXPress. If the click had no effect, repeat with synthetic: true.`; com diff não vazio, não contém a frase; com `actionNote`, contém a nota; com `ref: "e42"` e a leitura "antes" contendo esse id, a frase é `Clicked #e42 [AXButton] "Abrir".`; clique por coordenada não tem linha `method:`.

Ao vivo:
- `test_browser` (Safari em segundo plano, outro app na frente): clique com a `ref` do checkbox "ESTADO" → `state: 'unchecked' -> 'checked'`, `method: ax-press`, e `watch_front` não vê o Safari na frente;
- o mesmo com `synthetic: true` → `method: synthetic-click` e o estado volta a `unchecked`;
- clique por `element: "ESTADO"` com `role: "AXCheckBox"` → `method: ax-press`;
- `test_click` (TextEdit): clique com a `ref` da área de texto (não tem `AXPress`) → `method: synthetic-click`; `doubleClick: true` com `ref` → `method: synthetic-click`;
- clique com `ref: "e999999"` → erro de `ref` vencida;
- clique com `ref` do checkbox e `text: "x"` não deve ser testado no Safari (digitaria na página); usar um botão do TextEdit que não mude o foco, ou deixar para o Review Focus 3.

- [ ] **Step 2: Rodar e ver falhar** — `make test`; `python3 scripts/test_mcp.py --test browser`; Expected: falhas nas expectativas novas.
- [ ] **Step 3: Implementar**

No `case clickTool.name`: o elemento alvo vem da `ref` (`resolveRef`, antes de qualquer leitura) ou do id do resultado da busca por `element` (resolvido na store logo após a leitura da busca). Se há elemento e não há `doubleClick`/`rightClick`/`synthetic: true`:

1. `nearestAccepting(…, maxLevels: 2, accepts: acceptsPress)`. Sem alvo → passo 3.
2. Leitura "antes" (a da busca, se houver), `axPress`. `.pressed` ou `.ambiguous(e)` → `method = "ax-press"` (com `actionNote` no caso ambíguo); a ação principal está feita. Sem `text`/`pressKey`: chamada não disruptiva, só a espera e a leitura "depois". Com eles: segue o caminho composto de hoje com a ação principal vazia (ativa, bloqueia, digita, lê). `.stale` → erro de `ref` vencida. `.unsupported` → passo 3.
3. Sintético: ponto = centro de `currentFrame` do elemento da `ref` (sem quadro → `RefError.noPosition`); `method = "synthetic-click"`; daí em diante o caminho de coordenada de hoje, sem mudança.

Clique por coordenada pura: sem `method`.

- [ ] **Step 4: Rodar e ver passar** — `make test`; rebuild; `python3 scripts/test_mcp.py`; `python3 scripts/test_mcp.py --test browser`; `python3 scripts/test_contract.py`; Expected: tudo passa.
- [ ] **Step 5: Commit**

```bash
make fmt && make verify && git add Sources Tests scripts && git commit -m "feat: click presses through accessibility before falling back"
```

### Task 5: Documentação

**Files:**
- Modify: `serverInstructions` em `Sources/MCPServer/MCPServer.swift`, `README.md`, `llms.txt`, `CLAUDE.md`
- Test: `Tests/MCPServerTests/InstructionsTests.swift`

- [ ] **Step 1: Teste que falha** — `serverInstructions` contém `#e42`, `ref`, `synthetic: true` e `method:`.
- [ ] **Step 2: Rodar e ver falhar** — `make test`.
- [ ] **Step 3: Escrever** — formato da linha com `#eN` no fim; preferir `ref` a coordenadas em `click`, `press_ax`, `set_value`, `set_selected`; uma `ref` vale enquanto o elemento aparecer nas leituras, e o erro de `ref` vencida pede nova leitura; `click` com `ref` ou `element` pressiona pela API sem tirar o foco do usuário e informa `method:`; `synthetic: true` força o clique de mouse.
- [ ] **Step 4: Verificação final**

Run: `make fmt && make verify && python3 scripts/test_mcp.py && python3 scripts/test_mcp.py --test browser && python3 scripts/test_contract.py`
Expected: tudo passa.

- [ ] **Step 5: Commit**

```bash
git add Sources Tests README.md llms.txt CLAUDE.md && git commit -m "docs: document element refs and the accessibility-first click"
```
