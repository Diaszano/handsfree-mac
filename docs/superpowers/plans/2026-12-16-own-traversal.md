# Leitura própria da árvore de acessibilidade: plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Trocar a leitura da árvore do MacosUseSDK por uma do próprio servidor, que guarda a referência de cada elemento, lê estado, não ativa o app e faz menos chamadas por elemento.

**Architecture:** Um arquivo novo, `Sources/MCPServer/Traversal.swift`, declara os tipos de leitura (`ElementData`, `ResponseData`, `Statistics`) e `traverseApp`. Uma `ElementStore` guarda `id -> AXUIElement` da última leitura de cada PID. O handler passa a fazer as leituras de antes e depois; `performAction` do SDK fica só com abrir app e entrada.

**Tech Stack:** Swift 5.9, ApplicationServices (AXUIElement), swift-testing (`import Testing`), MacosUseSDK (só entrada), Python 3 para os testes ao vivo.

**Spec:** `docs/superpowers/specs/2026-12-16-own-traversal-design.md`. Leia antes de começar; este plano não repete os motivos.

## Global Constraints

- Toolchain: sempre `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift`. Depois de mexer em `Sources/`, rodar `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes de unidade: `make test`. Antes de cada commit: `make fmt` e `make verify`.
- Depois de recompilar, **não** chamar as ferramentas `mcp__handsfree*` da sessão: testar com `python3 scripts/test_mcp.py`.
- Nenhuma mudança no schema das ferramentas (`Sources/MCPServer/Tools.swift` não muda).
- Formato da linha do dump preservado: `[Role] "text" x:N y:N w:W h:H visible`. Tokens novos só depois de `visible`.
- Estado só é impresso quando foge do padrão. Ordem fixa dos tokens: `disabled focused selected checked|unchecked|mixed expanded value:N` (sem `collapsed`: ver a spec).
- Limites da leitura iguais aos de hoje: 2000 elementos, 200 filhos por contêiner, profundidade 100, 5 s.
- A leitura continua em `@MainActor`.
- `Package.swift` não muda.
- O id (`e42`) **não** é impresso no dump nem no resumo nesta etapa.
- Commits em inglês, Conventional Commits, sem trailer de atribuição a IA. Branch: `feat/own-traversal` (ajustar se o Lucas informar um card do Jira; nesse caso a chave entra na branch e em `Ref:` no corpo do commit).

## Review Focus

1. **App que recria os elementos a cada mudança (conteúdo web, SwiftUI):** ids diferentes para o mesmo botão no mesmo lugar. Esperado: o diff casa por papel e posição, como hoje, e não reporta removido mais adicionado. Teste na Task 4.
2. **PID que não existe ou app que fechou:** esperado erro `No running application found with PID N.`, sem travar nem derrubar o servidor. Teste na Task 2.
3. **Valor numérico estranho (NaN, infinito) num slider:** esperado nenhum token `value:`, sem crash. Teste na Task 2.
4. **Checkbox em estado misto (valor 2):** esperado `mixed`, não `checked`. Teste na Task 2.
5. **Muitos apps lidos na mesma sessão:** a `ElementStore` guarda só os 8 PIDs mais recentes; pedir um id de um PID despejado devolve `nil`. Teste na Task 2.

---

### Task 1: Medição de base

**Files:**
- Create: `scripts/bench_traversal.py`

**Interfaces:**
- Produces: `python3 scripts/bench_traversal.py --app <nome> [--runs 5]`, que imprime uma linha `app=<nome> runs=5 median_ms=<int> elements=<int> truncated=<true|false> elements_per_s=<int>`.

- [ ] **Step 1: Escrever `scripts/bench_traversal.py`**

Reusa `MCPClient` de `scripts/test_mcp.py` (import do módulo vizinho). Abre o app com `handsfree_open_application_and_traverse`, depois chama `handsfree_refresh_traversal` `--runs` vezes medindo o tempo de parede de cada chamada com `time.perf_counter()`. `elements` e `truncated` vêm das linhas `elements:` e `truncated:` do resumo da última chamada.

- [ ] **Step 2: Medir na `main`, antes de qualquer mudança**

Run: `make build && for a in Finder Safari "System Settings"; do python3 scripts/bench_traversal.py --app "$a"; done`
Expected: três linhas. Deixar cada app na mesma tela que será usada na Task 6 (Finder: pasta pessoal; Safari: `scripts/fixtures/long.html`; Ajustes: tela inicial). Colar as três linhas na tabela da Task 6 deste arquivo.

- [ ] **Step 3: Commit**

```bash
git add scripts/bench_traversal.py docs/superpowers/plans/2026-12-16-own-traversal.md
git commit -m "test: add traversal benchmark script"
```

---

### Task 2: Peças puras da leitura e guarda de referências

Nada aqui usa os nomes `ElementData`/`ResponseData`, então o servidor continua compilando com o SDK.

**Files:**
- Create: `Sources/MCPServer/Traversal.swift`
- Create: `Tests/MCPServerTests/TraversalTests.swift`

**Interfaces:**
- Produces:

```swift
enum TraversalError: Error, LocalizedError {
    case accessibilityDenied   // "Accessibility access is denied. Please grant permissions in System Settings > Privacy & Security > Accessibility."
    case appNotFound(pid: pid_t)   // "No running application found with PID \(pid)."
}

/// "AXButton (botão)" quando a descrição não é vazia e difere do papel sem o prefixo AX; senão o papel.
func displayRole(role: String, roleDescription: String?) -> String

/// Partes não vazias (após trim) unidas por espaço e aparadas; nil quando não sobra nada.
func combinedText(_ parts: [String?]) -> String?

/// Tokens na ordem fixa das Global Constraints. `value` é o AXValue quando numérico.
func stateTokens(role: String, enabled: Bool?, focused: Bool?, selected: Bool?, expanded: Bool?, value: Double?) -> [String]

@MainActor final class ElementStore {
    static let shared = ElementStore()
    init(maxPids: Int = 8)
    /// Ids paralelos a `elements`. Elemento CFEqual a um da leitura anterior do mesmo PID mantém o id.
    func assign(pid: pid_t, elements: [AXUIElement]) -> [String]
    func element(pid: pid_t, id: String) -> AXUIElement?
}
```

- [ ] **Step 1: Escrever os testes que falham em `TraversalTests.swift`**

`AXUIElementCreateApplication(n)` serve de elemento falso: dois criados com o mesmo `n` são `CFEqual`, e criar não exige permissão.

```swift
@Test func test_displayRole() {
    #expect(displayRole(role: "AXButton", roleDescription: "botão") == "AXButton (botão)")
    #expect(displayRole(role: "AXButton", roleDescription: "Button") == "AXButton")
    #expect(displayRole(role: "AXButton", roleDescription: nil) == "AXButton")
    #expect(displayRole(role: "AXButton", roleDescription: "") == "AXButton")
}

@Test func test_combinedText() {
    #expect(combinedText(["  ", nil, "Open", "file "]) == "Open file")
    #expect(combinedText([nil, " \n"]) == nil)
}

@Test func test_stateTokens_defaultsPrintNothing() {
    #expect(stateTokens(role: "AXButton", enabled: true, focused: false, selected: false, expanded: nil, value: nil).isEmpty)
    #expect(stateTokens(role: "AXButton", enabled: nil, focused: nil, selected: nil, expanded: nil, value: nil).isEmpty)
}

@Test func test_stateTokens_orderAndCheckbox() {
    #expect(stateTokens(role: "AXCheckBox", enabled: false, focused: true, selected: true, expanded: false, value: 1)
        == ["disabled", "focused", "selected", "checked", "collapsed"])
    #expect(stateTokens(role: "AXRadioButton", enabled: true, focused: nil, selected: nil, expanded: true, value: 0)
        == ["unchecked", "expanded"])
    #expect(stateTokens(role: "AXSwitch", enabled: nil, focused: nil, selected: nil, expanded: nil, value: 2) == ["mixed"])
}

@Test func test_stateTokens_numericValue() {
    #expect(stateTokens(role: "AXSlider", enabled: nil, focused: nil, selected: nil, expanded: nil, value: 0.5) == ["value:0.5"])
    #expect(stateTokens(role: "AXSlider", enabled: nil, focused: nil, selected: nil, expanded: nil, value: 40) == ["value:40"])
    #expect(stateTokens(role: "AXSlider", enabled: nil, focused: nil, selected: nil, expanded: nil, value: .nan).isEmpty)
    #expect(stateTokens(role: "AXSlider", enabled: nil, focused: nil, selected: nil, expanded: nil, value: .infinity).isEmpty)
}

@MainActor @Test func test_store_idsStableAcrossReads() {
    let store = ElementStore()
    let a = AXUIElementCreateApplication(101), b = AXUIElementCreateApplication(102), c = AXUIElementCreateApplication(103)
    #expect(store.assign(pid: 1, elements: [a, b]) == ["e1", "e2"])
    #expect(store.assign(pid: 1, elements: [AXUIElementCreateApplication(102), c]) == ["e2", "e3"])
    #expect(store.element(pid: 1, id: "e1") == nil)          // só a última leitura fica guardada
    #expect(store.assign(pid: 1, elements: [a]) == ["e4"])   // sumiu e voltou: id novo, nunca reaproveitado
    #expect(store.assign(pid: 2, elements: [a]) == ["e1"])   // contagem por PID
}

@MainActor @Test func test_store_evictsOldestPid() {
    let store = ElementStore(maxPids: 8)
    for pid in 1...9 { _ = store.assign(pid: pid_t(pid), elements: [AXUIElementCreateApplication(200)]) }
    #expect(store.element(pid: 1, id: "e1") == nil)
    #expect(store.element(pid: 9, id: "e1") != nil)
}
```

- [ ] **Step 2: Rodar e ver falhar**

Run: `make test 2>&1 | tail -20`
Expected: erro de compilação, `cannot find 'displayRole' in scope`.

- [ ] **Step 3: Implementar em `Traversal.swift`**

`value:N` usa `String(format: "%g", value)`. `checked`/`unchecked`/`mixed` só para os papéis `AXCheckBox`, `AXRadioButton`, `AXSwitch` (valores 1, 0, 2; outro valor não imprime nada); nesses papéis não se imprime `value:`. "Mais recente" na `ElementStore` é o último `assign`.

- [ ] **Step 4: Rodar e ver passar**

Run: `make test 2>&1 | tail -20`
Expected: todos os testes passam.

- [ ] **Step 5: Commit**

```bash
make fmt && make verify
git add Sources/MCPServer/Traversal.swift Tests/MCPServerTests/TraversalTests.swift
git commit -m "feat: add state tokens and element reference store"
```

---

### Task 3: Tipos próprios, `traverseApp` e leituras no handler

É a troca em si. Ela é atômica: no momento em que o módulo declara `ResponseData`, tudo que lê `ActionResult.traversalBefore/After` do SDK para de compilar. Os testes existentes são a rede de segurança.

**Files:**
- Modify: `Sources/MCPServer/Traversal.swift`
- Modify: `Sources/MCPServer/MCPServer.swift` (`runAction` :174-180, `buildToolResponse` :849-980, `mergeComposedResults` :1006-1012, handler :1894-2530)
- Modify: `Sources/MCPServer/Wait.swift` (remover `import MacosUseSDK`)
- Modify: `Tests/MCPServerTests/{ResponseFilteringTests,DiffTests,TextIndexTests,WaitTests,BeforeStateTests,ComposedResultTests}.swift`
- Test: `Tests/MCPServerTests/TraversalTests.swift`

**Interfaces:**
- Consumes: tudo da Task 2.
- Produces:

```swift
struct ElementData: Codable, Hashable, Sendable {
    var role: String
    var text: String?
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var id: String? = nil
    var state: [String] = []
}
struct Statistics: Codable, Sendable { var count = 0; var truncated = false }
struct ResponseData: Codable, Sendable {
    let app_name: String
    var elements: [ElementData]
    var stats: Statistics
    let processing_time_seconds: String
}

@MainActor func traverseApp(pid: pid_t, onlyVisibleElements: Bool = false) throws -> ResponseData

/// O que uma chamada de ferramenta produziu; substitui o ActionResult do SDK no servidor.
struct ActionOutcome {
    var openResult: AppOpenerResult?
    var traversalPid: pid_t?
    var traversalBefore: ResponseData?
    var traversalAfter: ResponseData?
    var primaryActionError: String?
    var traversalBeforeError: String?
    var traversalAfterError: String?
}

/// Lê antes (se pedido), executa a ação pelo SDK sem leitura, lê depois (se pedido).
@MainActor func runStep(_ action: PrimaryAction, options: ActionOptions, before: Bool, after: Bool) async -> ActionOutcome
```

`buildToolResponse` e `mergeComposedResults` passam a receber e devolver `ActionOutcome` no lugar de `ActionResult`.

- [ ] **Step 1: Escrever os testes que falham**

Em `TraversalTests.swift`:

```swift
@MainActor @Test func test_traverseApp_unknownPidThrowsAppNotFound() {
    #expect(throws: TraversalError.self) { try traverseApp(pid: 2_000_000_000) }
    do { _ = try traverseApp(pid: 2_000_000_000) } catch {
        #expect(error.localizedDescription == "No running application found with PID 2000000000.")
    }
}

@Test func test_elementData_initDefaults() {
    let e = ElementData(role: "AXButton", text: "Open", x: 1, y: 2, width: 3, height: 4)
    #expect(e.id == nil && e.state.isEmpty)
}
```

- [ ] **Step 2: Rodar e ver falhar**

Run: `make test 2>&1 | tail -20`
Expected: erro de compilação, `cannot find 'traverseApp' in scope`.

- [ ] **Step 3: Implementar os tipos e `traverseApp` em `Traversal.swift`**

Comportamento a reproduzir de `.build/checkouts/MacosUseSDK/Sources/MacosUseSDK/AccessibilityTraversal.swift` (ler o arquivo; são 424 linhas):

- ordem das checagens: PID (`appNotFound`), depois `AXIsProcessTrustedWithOptions` com prompt (`accessibilityDenied`);
- BFS; da raiz (elemento do app) enfileirar `AXWindows`, `AXMainWindow` e filhos; dos demais, só filhos (contagem mais `AXUIElementCopyAttributeValues` limitado a 200);
- filtro: fica fora o elemento de papel não interativo sem texto (a lista `nonInteractableRoles` do SDK, copiada tal qual); com `onlyVisibleElements`, fica fora quem não tem posição e tamanho completos;
- geometria: `x`/`y` só quando há posição e tamanho com largura ou altura maior que zero; `width`/`height` nulos quando zero;
- `stats.truncated = true` ao bater em qualquer limite.

Diferenças em relação ao SDK:

- por elemento, uma chamada `AXUIElementCopyMultipleAttributeValues` para `AXRole`, `AXRoleDescription`, `AXValue`, `AXTitle`, `AXDescription`, `AXLabel`, `AXHelp`, `AXPosition`, `AXSize`, `AXEnabled`, `AXFocused`, `AXSelected`, `AXExpanded`. Atributo ausente vem como um `AXValue` de erro na posição correspondente: tratar como ausente;
- `AXUIElementSetMessagingTimeout(appElement, 1.0)` antes da BFS;
- nenhuma chamada a `activate()`;
- elementos com mesmo papel de exibição, texto e moldura viram um só; fica o primeiro da BFS;
- saída ordenada por `y`, depois `x` (ausentes por último), com a ordem da BFS como desempate;
- `state` vem de `stateTokens`; `id` vem de `ElementStore.shared.assign(pid:elements:)`, chamado uma vez com os elementos já ordenados.

- [ ] **Step 4: Implementar `ActionOutcome` e `runStep` em `MCPServer.swift`**

`runStep` chama `runAction` com `traverseBefore`, `traverseAfter` e `showDiff` falsos (assim `performAction` do SDK só abre o app ou executa a entrada e aplica `delayAfterAction`). O PID das leituras é `options.pidForTraversal ?? openResult?.pid`. Erro de `traverseApp` vai para `traversalBeforeError`/`traversalAfterError` como `localizedDescription`. Sem PID e com leitura pedida: `"PID unavailable"`, como hoje.

- [ ] **Step 5: Religar o handler**

- :2029-2032, :2315-2317, :2410-2412, :2458-2460: `traverseAccessibilityTree` vira `traverseApp`.
- :2335-2338 (ação simples, refresh, drag): `runStep(primaryAction, options:, before: options.traverseBefore, after: options.traverseAfter)`.
- :2351-2353 (primária do modo composto): `runStep(..., before: options.traverseBefore, after: false)`.
- :2370-2372 (passos encadeados): `runStep(..., before: false, after: false)`.
- :2383-2385 (leitura final do modo composto): `runStep(.traverseOnly, options: finalOpts, before: false, after: true)`.
- `actionResult` passa a ser `ActionOutcome`.
- `composedStepOptions`/`composedFinalOptions` continuam como estão.

- [ ] **Step 6: Migrar os seis arquivos de teste**

Remover `import MacosUseSDK` onde ele só servia a `ElementData`/`ResponseData`. Os ajudantes `element(json)`/`response(...)` de `ResponseFilteringTests.swift:12-20` passam a montar os tipos com o inicializador. Onde um teste monta `ActionResult` (`ResponseFilteringTests.swift:47`, `BeforeStateTests`, `ComposedResultTests`), montar `ActionOutcome`. As asserções não mudam.

- [ ] **Step 7: Rodar unidade e ao vivo**

Run: `make test 2>&1 | tail -20`
Expected: todos passam.
Run: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5 && python3 scripts/test_mcp.py && python3 scripts/test_contract.py`
Expected: as duas suítes passam, com a mesma contagem de testes de antes.

- [ ] **Step 8: Commit**

```bash
make fmt && make verify
git add Sources/MCPServer Tests/MCPServerTests
git commit -m "feat: read the accessibility tree in the server instead of the SDK"
```

---

### Task 4: Estado no dump, no resumo e no diff; diff por id

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`EnrichedElementData` :238, `DiffElementData` :264, `enrichResponseData` :624, `diffTraversals` :768, `buildToolResponse` :849, `buildCompactSummary` :1199-1220, `VisibleElement` :1280, `buildVisibleElementsSection` :1311, `formatElementLine` :1352)
- Test: `Tests/MCPServerTests/DiffTests.swift`, `Tests/MCPServerTests/SummaryTests.swift`

**Interfaces:**
- Consumes: `ElementData.id`, `ElementData.state`.
- Produces: `EnrichedElementData` e `DiffElementData` ganham `var state: [String] = []` (último campo, para os inicializadores existentes seguirem valendo); `VisibleElement` ganha `var state: [String] { get }`.

- [ ] **Step 1: Escrever os testes que falham**

Em `DiffTests.swift` (ajudante novo `el(_ id: String?, _ text: String, x: Double = 0, state: [String] = [])`, que devolve um `AXCheckBox` de 100×20 em `y: 0`):

```swift
@Test func test_diff_stateChangeIsModified() {
    let d = diffTraversals(
        before: response([el("e1", "Wi-Fi", state: ["unchecked"])]),
        after: response([el("e1", "Wi-Fi", state: ["checked"])]))
    #expect(d.modified.count == 1 && d.added.isEmpty && d.removed.isEmpty)
}

@Test func test_diff_sameIdBigMoveIsNoChange() {
    let d = diffTraversals(before: response([el("e1", "a", x: 0)]), after: response([el("e1", "a", x: 300)]))
    #expect(d.added.isEmpty && d.removed.isEmpty && d.modified.isEmpty)
}

@Test func test_diff_recreatedElementFallsBackToPosition() {
    // Review Focus 1: o app recriou o elemento (id novo) no mesmo lugar
    let d = diffTraversals(before: response([el("e1", "a")]), after: response([el("e7", "b")]))
    #expect(d.modified.count == 1 && d.added.isEmpty && d.removed.isEmpty)
}

@Test func test_diff_idMatchWinsOverNearerNeighbour() {
    let d = diffTraversals(
        before: response([el("e1", "a", x: 0)]),
        after: response([el("e2", "a", x: 1), el("e1", "a2", x: 200)]))
    #expect(d.modified.map(\.after.text) == ["a2"])
    #expect(d.added.map(\.id) == ["e2"])
}
```

Em `SummaryTests.swift`:

```swift
@Test func test_formatElementLine_stateAfterVisible() {
    let e = EnrichedElementData(
        role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4, in_viewport: true, state: ["disabled", "checked"])
    #expect(formatElementLine(e) == #" [AXCheckBox] "Wi-Fi" x:1 y:2 w:3 h:4 visible disabled checked"#)
}

@Test func test_formatElementLine_noStateIsUnchanged() {
    let e = EnrichedElementData(role: "AXButton", text: "Open", x: 1, y: 2, width: 3, height: 4, in_viewport: true)
    #expect(formatElementLine(e) == #" [AXButton] "Open" x:1 y:2 w:3 h:4 visible"#)
}
```

E um teste de `buildFlatTextResponse` com um `DiffModifiedElement` cujo `changes` tem `attributeName: "state"`, `oldValue: "unchecked"`, `newValue: "checked"`, esperando a linha `~ [AXCheckBox] "Wi-Fi" | state: 'unchecked' -> 'checked'`; e um de `buildCompactSummary` esperando `text_changes:` com `  'unchecked' -> 'checked'`.

- [ ] **Step 2: Rodar e ver falhar**

Run: `make test 2>&1 | tail -20`
Expected: erro de compilação (`extra argument 'state'`).

- [ ] **Step 3: Implementar**

- `diffTraversals`: primeira passada casa por `id` (ignora `nil`); o que sobrar dos dois lados entra no algoritmo atual, sem mudança. Par casado vira `modified` quando `text` **ou** `state` difere.
- `buildToolResponse`: para cada `modified`, um `DiffAttributeChange` `"text"` se o texto mudou e um `"state"` (valores unidos por espaço) se o estado mudou.
- `enrichResponseData` e os `DiffElementData` de `added`/`removed` copiam `state`.
- `formatElementLine`: tokens de estado depois de `visible`.
- `buildVisibleElementsSection`: tokens de estado ao fim da linha, depois da posição.
- `buildCompactSummary` :1205: `"state"` entra junto de `"text"` e `"AXValue"`.

- [ ] **Step 4: Rodar e ver passar**

Run: `make test 2>&1 | tail -20`
Expected: todos passam.

- [ ] **Step 5: Verificar ao vivo o critério do checkbox**

Adicionar a `scripts/test_mcp.py` um teste `test_state_diff(client)`: abre Ajustes do Sistema (ou outro app com checkbox que a suíte já use), clica num checkbox e exige uma linha do arquivo de diff que comece com `~` e contenha `state: 'unchecked' -> 'checked'` ou o inverso; clica de novo para desfazer. Registrar o teste na lista do `main()`.

Run: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5 && python3 scripts/test_mcp.py`
Expected: a suíte passa, incluindo o teste novo.

- [ ] **Step 6: Commit**

```bash
make fmt && make verify
git add Sources/MCPServer Tests/MCPServerTests scripts/test_mcp.py
git commit -m "feat: show element state in dumps and diffs, match diffs by element identity"
```

---

### Task 5: Refresh sem tocar no foco; limpeza

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`findSheetBounds` :316-361, `buildToolResponse` :871-878, handler :1969-1982 e :2241-2242)
- Modify: `scripts/test_mcp.py` (`test_refresh` :399)
- Test: `Tests/MCPServerTests/ResponseFilteringTests.swift`

**Interfaces:**
- Produces: `func sheetBounds(in response: ResponseData?) -> CGRect?` (moldura do primeiro elemento cujo papel começa com `AXSheet` e tem moldura completa).

- [ ] **Step 1: Escrever os testes que falham**

Unidade, em `ResponseFilteringTests.swift`:

```swift
@Test func test_sheetBounds_fromTraversal() {
    let sheet = ElementData(role: "AXSheet (sheet)", text: nil, x: 10, y: 20, width: 300, height: 200)
    let button = ElementData(role: "AXButton", text: "OK", x: 15, y: 25, width: 50, height: 20)
    #expect(sheetBounds(in: response([button, sheet])) == CGRect(x: 10, y: 20, width: 300, height: 200))
    #expect(sheetBounds(in: response([button])) == nil)
    #expect(sheetBounds(in: nil) == nil)
}
```

Ao vivo, em `test_refresh`: uma thread amostra `frontmost_app()` a cada 50 ms enquanto a chamada de refresh roda; o teste falha se qualquer amostra diferir de `front_before`. Antes da chamada, garantir que o app alvo não é o da frente (falhar com mensagem clara se for).

- [ ] **Step 2: Rodar e ver falhar**

Run: `make test 2>&1 | tail -20`
Expected: `cannot find 'sheetBounds' in scope`.

- [ ] **Step 3: Implementar**

- `sheetBounds(in:)`; `buildToolResponse` usa `sheetBounds(in: result.traversalAfter)` e `findSheetBounds` é apagada.
- Handler :2242: `savedFrontmostApp` só é guardado quando `isDisruptive`.
- Handler :1969-1982: saem as leituras de `traverseBefore`, `traverseAfter`, `showDiff`, `showAnimation` e `animationDuration` dos argumentos. Ficam `onlyVisibleElements` e `delayAfterAction`. Rodar `grep -rn "traverseBefore\|showDiff\|showAnimation\|animationDuration" Tests scripts README.md llms.txt` e ajustar o que depender desses argumentos.

- [ ] **Step 4: Rodar unidade e ao vivo**

Run: `make test 2>&1 | tail -20 && xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5 && python3 scripts/test_mcp.py && python3 scripts/test_contract.py`
Expected: tudo passa; `Refresh` não reporta mudança de foco em nenhuma amostra.

- [ ] **Step 5: Commit**

```bash
make fmt && make verify
git add Sources/MCPServer Tests/MCPServerTests scripts/test_mcp.py
git commit -m "fix: refresh no longer activates the target app or touches focus"
```

---

### Task 6: Medição final e documentação

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`serverInstructions` :1845)
- Modify: `README.md`, `llms.txt`, `CLAUDE.md`
- Modify: `Tests/MCPServerTests/InstructionsTests.swift` (se fixar o texto das instruções)
- Modify: este arquivo (tabela abaixo)

- [ ] **Step 1: Medir de novo, nas mesmas telas da Task 1**

Run: `make build && for a in Finder Safari "System Settings"; do python3 scripts/bench_traversal.py --app "$a"; done`

| App | Antes (median_ms / elements / elements_per_s) | Depois | Razão |
|---|---|---|---|
| Finder | 499 / 568 / 1139 | 158 / 566 / 3589 | 3,2x |
| Safari | 355 / 632 / 1781 | 136 / 631 / 4648 | 2,6x |
| System Settings | 387 / 313 / 810 | 142 / 305 / 2148 | 2,7x |

Leitura truncada antes ou depois compara por `elements_per_s`; as demais por `median_ms`.
Expected: nenhum app mais lento; pelo menos um com razão de 2x ou mais. Se algum ficou mais lento, **parar e reportar** com os números: a etapa não fecha assim (ver "Como saber que deu certo" na spec).

- [ ] **Step 2: Documentar os tokens de estado**

Na linha `- file:` de `serverInstructions`, o formato passa a ser `[Role] "text" x:N y:N w:W h:H visible [state]`, seguido de uma frase: `State tokens appear only when not default: disabled, focused, selected, checked, unchecked, mixed, expanded, value:N.` A mesma informação entra em `README.md`, `llms.txt` (seção "Key Implementation Details"; aproveitar e corrigir "exposes nine tools" para doze) e `CLAUDE.md` (seção "MCP Response Files"). Em `llms.txt`, a frase sobre o SDK passa a dizer que ele faz só a entrada e a abertura de apps.

- [ ] **Step 3: Verificação final**

Run: `make fmt && make verify && python3 scripts/test_mcp.py && python3 scripts/test_contract.py`
Expected: tudo passa.

- [ ] **Step 4: Commit**

```bash
git add Sources/MCPServer Tests/MCPServerTests README.md llms.txt CLAUDE.md docs/superpowers/plans/2026-12-16-own-traversal.md
git commit -m "docs: document element state tokens and the server-side traversal"
```
