# Schemas enxutos, latência e guia de clientes — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tirar o ruído fixo do summary e dos schemas, expor parâmetros que já funcionam, cortar travessias e esperas desnecessárias, deixar o pós-processamento do diff linear e documentar a configuração no Claude Code, no Codex e no Antigravity (agy).

**Architecture:** As definições das ferramentas saem de `setupAndStartServer` para um arquivo próprio, `Sources/MCPServer/Tools.swift`, como constantes top-level, para que os testes consigam inspecioná-las. Os ganhos de velocidade são mudanças locais no handler e em `buildToolResponse`, cada uma com um teste puro ou e2e.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk, MacosUseSDK (`a2d7866`).

**Spec:** revisão de 2026-12-03 (itens 4, 5, 6, 7, 9 e 10, mais a seção "Uso no Claude Code, Codex e agy"). **Depende de** `docs/superpowers/plans/2026-12-03-lean-agent-responses.md`: usa `withCommonProperties`, `commonToolProperties`, `diffTraversals` e `inlineContent` de lá.

## Global Constraints

- Começar depois do merge do plano 1 em `main`: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create refactor/lean-schemas-and-clients`, depois `cd .worktrees/refactor-lean-schemas-and-clients`.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift test 2>&1 | tail -20`. E2E: `python3 scripts/test_mcp.py`.
- Antes de cada commit: `make fmt && make verify`. Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`.
- Nomes de ferramentas, parâmetros existentes e o formato das linhas do `.txt` não mudam.
- O grace period de 200ms depois de cada ação (`MCPServer.swift:2174`) **fica**: é a janela em que o Esc do usuário ainda cancela. A espera de 100ms entre ações compostas também fica, porque o app precisa processar o clique antes da digitação.

## Review Focus

- `element` que precisou de auto-scroll: o before não pode ser a travessia da busca, senão o diff mostra o scroll como mudança (Task 4).
- App que nunca chega a ficar ativo (por exemplo, um agente sem janela): `activateApp` desiste no timeout e não trava (Task 5).
- Um diff que substitui a tela inteira de um app com 5.000 elementos termina em menos de 2s (Task 6).
- `HANDSFREE_OUTPUT_DIR` apontando para um symlink ou para uma pasta de outro usuário: recusado, como já acontece com a pasta padrão (Task 7).
- `onlyVisibleElements: true` com `element` que só existe fora da tela: erro claro de "no visible element", não um clique errado (Task 3).

---

### Task 1: Summary sem linhas fixas de ruído (item 4)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`: `buildCompactSummary`, linhas `file_size:` e `hint:`
- Test: `Tests/MCPServerTests/SummaryTests.swift`

**Interfaces:** `buildCompactSummary` mantém a assinatura. O parâmetro `fileSize` continua, mas deixa de ir para o texto.

Decisão: `file_size: N bytes (M elements)` vira `elements: M`. A linha `hint:` sai de vez, porque as instruções do servidor já explicam como buscar no arquivo.

- [ ] **Step 1: Teste que falha** — `test_summary_hasElementCountWithoutHintOrSize`: um diff com 3 elementos e texto do arquivo com mais de 20 linhas (para não entrar inline). O summary contém `elements: 3` e não contém `hint:` nem `file_size:`.
- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter SummaryTests`.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4: Rodar e ver passar** — `swift test` → PASS.
- [ ] **Step 5: Commit** — `perf: drop fixed hint and size lines from the summary`

---

### Task 2: Ferramentas num arquivo próprio e schemas sem repetição (item 5)

**Files:**
- Create: `Sources/MCPServer/Tools.swift`
- Modify: `Sources/MCPServer/MCPServer.swift:1463-1792` (sai daqui) e o handler (passa a usar as constantes globais)
- Test: `Tests/MCPServerTests/ToolSchemaTests.swift` (novo)

**Interfaces:**
- Produces, top-level em `Tools.swift`: `let openAppTool, clickTool, typeTool, pressKeyTool, scrollTool, setValueTool, pressAXTool, setSelectedTool, refreshTool: Tool` e `let allTools: [Tool]`, na mesma ordem de hoje. O handler continua com `case clickTool.name:` etc., agora apontando para as globais.
- Helpers privados de `Tools.swift`, que eliminam as cópias:
  - `pidProperty: Value`, com descrição `"PID of the target app."`;
  - `func pointProperties(_ verb: String) -> [String: Value]`, que devolve `x`, `y`, `width`, `height`. A descrição de `x`/`y` é `"Top-left from the dump."` e a de `width`/`height` é `"Optional. With width and height the tool \(verb) the center."`;
  - `func modifiersProperty(_ name: String) -> [String: Value]`, para `pressKeyModifiers` e `modifierFlags`, com a lista de valores válidos uma vez só.
- Descrições das ferramentas: tirar a frase "Returns a summary with file path. Use Grep/Read on the file to find specific elements." das 9 (as instruções do servidor já dizem isso). Tirar também "REQUIRED."/"OPTIONAL." das descrições, porque o `required` do schema já informa.

- [ ] **Step 1: Medir antes** — `python3 scripts/test_mcp.py --test tools` e anotar o tamanho em bytes do JSON de `tools/list` (acrescente um print de `len(json.dumps(result))` em `test_tools_list` se ainda não houver).
- [ ] **Step 2: Testes que falham** (não compilam enquanto `allTools` não for global):

```swift
@Test func test_tools_nineInOrder() {
    #expect(allTools.map(\.name) == ["handsfree_open_application_and_traverse", "handsfree_click_and_traverse",
        "handsfree_type_and_traverse", "handsfree_press_key_and_traverse", "handsfree_scroll_and_traverse",
        "handsfree_set_value_and_traverse", "handsfree_press_ax_and_traverse", "handsfree_set_selected_and_traverse",
        "handsfree_refresh_traversal"])
}
@Test func test_tools_noRepeatedBoilerplate()  // nenhuma description contém "Grep/Read" nem "REQUIRED."
@Test func test_tools_requiredUnchanged()      // required de click == ["pid"], de scroll == ["pid","x","y","deltaY"], de setValue == ["pid","x","y","value"]
```

- [ ] **Step 3: Rodar e ver falhar** — `swift test --filter ToolSchemaTests`.
- [ ] **Step 4: Mover e enxugar** as definições para `Tools.swift`.
- [ ] **Step 5: Rodar** — `swift test` → PASS. Depois `--test tools` de novo: o JSON precisa estar menor que a medida do Step 1. Anotar os dois números no commit.
- [ ] **Step 6: Commit** — `refactor: move tool definitions to Tools.swift and trim schema text`

---

### Task 3: Expor `onlyVisibleElements` e `delayAfterAction` (item 6)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`: `commonToolProperties` (do plano 1) e a travessia da busca por `element` (hoje `traverseAccessibilityTree(pid: reqPid)`)
- Test: `Tests/MCPServerTests/ScreenshotPolicyTests.swift` (já tem o teste de `withCommonProperties`)

Decisão: só esses dois entram no schema. `traverseBefore`, `traverseAfter` e `showDiff` são sobrescritos pelo handler, e `showAnimation`/`animationDuration` não servem para agente, então continuam aceitos mas sem aparecer.

Descrições:
- `onlyVisibleElements` (boolean): `"Optional. Traverse only on-screen elements: faster and smaller dump, but off-screen items are missing."`
- `delayAfterAction` (number): `"Optional. Seconds to wait after the action before traversing (default 0.2). Raise for slow UIs."`

- [ ] **Step 1: Teste que falha** — `test_commonProperties_exposeVisibilityAndDelay`: `withCommonProperties` de um schema vazio tem as chaves `screenshot`, `onlyVisibleElements` e `delayAfterAction`.
- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar.** Adicionar as duas chaves e passar `onlyVisibleElements: options.onlyVisibleElements` na travessia da busca por `element`.
- [ ] **Step 4: Rodar** — `swift test` → PASS.
- [ ] **Step 5: Commit** — `feat: expose onlyVisibleElements and delayAfterAction in tool schemas`

---

### Task 4: `click` por `element` reaproveita a travessia da busca (item 7)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`, handler: case `clickTool.name`, os dois caminhos de `performAction`, e `actionResult` passa de `let` a `var`
- Modify: `scripts/test_mcp.py` (`test_click`)

**Interfaces:** sem tipos novos. Uma `var searchTraversal: ResponseData?` local ao handler.

Regra: guardar a travessia da busca em `searchTraversal`. Se o `scrollIntoViewIfNeeded` mudou o ponto (`adjustedPoint != rawPoint`), descartar (`searchTraversal = nil`). Quando `searchTraversal != nil`:
- no caminho simples, `options.traverseBefore = false`;
- no caminho composto, `primaryOpts.traverseBefore = false`;
- depois da ação, `actionResult.traversalBefore = searchTraversal`.

- [ ] **Step 1: E2E que falha** — em `test_click`, quando `search` estiver definido, contar em `client._stderr_lines` as linhas com `Pre-action traversal complete` geradas durante a chamada e falhar se a contagem for maior que 0.
- [ ] **Step 2: Rodar e ver falhar** — `python3 scripts/test_mcp.py --test click --app TextEdit --search "Format"`.
- [ ] **Step 3: Implementar a regra acima.**
- [ ] **Step 4: Rodar** — o mesmo comando → PASS, com o summary ainda mostrando o diff. `swift test` → PASS.
- [ ] **Step 5: Commit** — `perf: reuse the element-search traversal as the before state`

---

### Task 5: `activateApp` sem espera fixa (item 9)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift:112-116`
- Test: `Tests/MCPServerTests/ActivationTests.swift` (novo)

**Interfaces:**
- Produces: `func waitUntil(timeout: TimeInterval, pollNanoseconds: UInt64 = 20_000_000, _ condition: () -> Bool) async -> Bool`. Retorna `true` assim que a condição vale (checa antes da primeira espera) e `false` quando o `timeout` estoura.
- `activateApp(pid:)`: sai sem esperar se `runningApp.isActive`. Senão, chama `activate` e depois `await waitUntil(timeout: 0.5) { runningApp.isActive }`.

- [ ] **Step 1: Testes que falham**

```swift
@Test func test_waitUntil_returnsImmediatelyWhenTrue() async {
    let start = Date()
    #expect(await waitUntil(timeout: 1) { true })
    #expect(Date().timeIntervalSince(start) < 0.05)
}
@Test func test_waitUntil_timesOut() async   // condição sempre false, timeout 0.1 → false, levou entre 0.1 e 0.3s
@Test func test_waitUntil_seesLateTrue() async // condição vira true na 3ª chamada → true
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter ActivationTests`.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4: Rodar** — `swift test` → PASS. Depois `python3 scripts/test_mcp.py --test click --app TextEdit`, ainda funcionando.
- [ ] **Step 5: Commit** — `perf: poll app activation instead of a fixed 200ms sleep`

---

### Task 6: Recuperação de texto do diff em tempo linear (item 10)

O `diffTraversals` do plano 1 já indexa por papel. O que ainda é O(d·n) é o `findTextForElement`, chamado para cada elemento do diff.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`: `findTextForElement` (`:571`) e as chamadas dele em `buildToolResponse`
- Test: `Tests/MCPServerTests/ResponseFilteringTests.swift`

**Interfaces:**
- Produces: `struct TextIndex { init(_ traversal: ResponseData?); func text(for element: ElementData) -> String? }`, montado uma vez por travessia em `buildToolResponse` (um para o before e um para o after).
- `findTextForElement(_:in:)` continua existindo como `TextIndex(traversal).text(for: element)`, para os testes atuais seguirem valendo.

O comportamento tem de ser idêntico ao atual:
- Estratégia 1 (contenção): devolve o texto do **primeiro elemento na ordem da travessia** cujo ponto `(x,y)` está dentro do frame. Índice: os elementos com texto ordenados por `y`. Faz busca binária pela faixa `minY...maxY` e, nela, fica com o menor índice original cujo `x` está dentro do frame.
- Estratégia 2 (proximidade na lista): dicionário de `"\(role)|\(Int(x.rounded()))|\(Int(y.rounded()))"` para o primeiro índice. Na busca, testa as 9 chaves vizinhas (±1 em x e y) e confirma `abs(dx) < 2 && abs(dy) < 2`. Depois segue a regra atual das próximas 5 entradas.

- [ ] **Step 1: Testes que falham**
  - `test_textIndex_matchesLegacyOnFixtures`: para cada elemento de uma fixture de ~30 elementos (linhas, células, textos, um elemento fora da tela sem filhos com coordenada), `TextIndex(t).text(for: e)` é igual ao resultado da implementação atual. Copie a implementação atual para o teste como `legacyFindText` antes de mudar.
  - `test_buildToolResponse_largeDiffUnderTwoSeconds`: before com 5.000 `AXRow` sem texto e after com 5.000 `AXRow` em outras posições, cada um com um filho `AXStaticText`. `buildToolResponse(hasDiff: true)` precisa terminar em menos de 2s.
- [ ] **Step 2: Rodar e ver falhar** — o teste de desempenho estoura com a implementação quadrática.
- [ ] **Step 3: Implementar `TextIndex` e usar em `buildToolResponse`.**
- [ ] **Step 4: Rodar** — `swift test` → PASS.
- [ ] **Step 5: Commit** — `perf: index traversal text lookups for diff enrichment`

---

### Task 7: `HANDSFREE_OUTPUT_DIR`

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift:1148`
- Test: `Tests/MCPServerTests/OutputDirectoryTests.swift`

**Interfaces:**
- Produces: `func resolveOutputDir(environment: [String: String]) -> String`: `HANDSFREE_OUTPUT_DIR` quando definido e não vazio (expandindo `~`), senão `NSTemporaryDirectory()/handsfree-mac`.
- `let responseOutputDir = resolveOutputDir(environment: ProcessInfo.processInfo.environment)`. O `prepareOutputDirectory` (0700, dono, sem symlink) continua valendo para qualquer caminho.

- [ ] **Step 1: Testes que falham** — `test_resolveOutputDir_usesEnv` (`["HANDSFREE_OUTPUT_DIR": "/x/y"]` → `"/x/y"`), `test_resolveOutputDir_emptyFallsBack` (`""` → termina com `/handsfree-mac`), `test_resolveOutputDir_expandsTilde`.
- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar.**
- [ ] **Step 4: Rodar** — `swift test` → PASS.
- [ ] **Step 5: Commit** — `feat: allow overriding the response directory with HANDSFREE_OUTPUT_DIR`

---

### Task 8: Guia de clientes no README e no `llms.txt`

**Files:**
- Modify: `README.md`, seção "Client configuration" e a nota de migração
- Modify: `llms.txt`, parâmetros comuns

Conteúdo a escrever (confira cada comando e caminho na documentação atual de cada cliente antes de commitar; não invente opções):

- **Claude Code:** `claude mcp add handsfree -- handsfree-mac`. Permissões em `.claude/settings.json`: `"allow": ["mcp__handsfree", "Read(//private/var/folders/**/handsfree-mac/**)"]`. O `$TMPDIR` do macOS resolve para `/private/var/folders/...`. Como alternativa, `HANDSFREE_OUTPUT_DIR` apontando para uma pasta dentro do projeto que esteja no `.gitignore`.
- **Codex CLI:** `codex mcp add handsfree -- handsfree-mac`, ou no `~/.codex/config.toml`:
  ```toml
  [mcp_servers.handsfree]
  command = "handsfree-mac"
  ```
  O Codex abre o PNG com a ferramenta de imagem dele (`view_image`), não com `Read`.
- **Antigravity (agy):** entrada `mcpServers.handsfree.command = "handsfree-mac"` no `mcp_config.json` do Antigravity (o caminho exato vem da documentação).
- **Variáveis de ambiente:** `HANDSFREE_OUTPUT_DIR` (Task 7).
- **Nota de migração:** acrescentar "remova a entrada antiga `mcp-server-macos-use` / `macos-use`: com as duas ativas, o cliente carrega 18 ferramentas e as instruções duas vezes".
- **Parâmetros comuns:** `screenshot`, `onlyVisibleElements` e `delayAfterAction`. Tirar `traverseBefore`, `showDiff` e `showAnimation` da lista de parâmetros recomendados.

- [ ] **Step 1: Escrever.**
- [ ] **Step 2: Verificar** — cada comando do README conferido na documentação oficial do cliente. `make verify` → verde.
- [ ] **Step 3: Commit** — `docs: add Claude Code, Codex and Antigravity setup and new parameters`

---

## Fechamento

- [ ] `make fmt && make verify` → verde. `python3 scripts/test_mcp.py` → todos passam.
- [ ] No PR, anotar o tamanho do `tools/list` antes e depois (Task 2) e o tempo de um `click` por `element` antes e depois (Tasks 4 e 5), medido pelos timestamps do `test_mcp.py`.
