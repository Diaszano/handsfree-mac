# Revisão de 2026-12-18, "Vale corrigir" — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Corrigir os itens 2 a 8 da revisão: helper de screenshot achado pelo `argv[0]`, buscas sem limite no auto-scroll, quatro cópias da leitura de frame, handler de 865 linhas, argumentos lidos de dois jeitos, `llms.txt` desatualizado e `AppOpener` sem teste.

**Architecture:** Tudo fica em `Sources/MCPServer/`. Regras novas viram funções livres e puras, testáveis com `@testable import handsfree_mac`. O que depende de um app real é verificado com `scripts/test_mcp.py`. O item 5 (dividir o handler) é refatoração grande e vai numa branch e num PR próprios, depois dos outros.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk 0.12, ApplicationServices (AX), Python 3.

**Spec:** itens 2 a 8 da revisão de 2026-12-18 (conversa). Este plano carrega as medições; não é preciso ler a conversa.

## Global Constraints

- Base: `main` com o PR #30 e o plano `2026-12-18-review-fix-first.md` mergeados. A Task 5 mexe nas mesmas linhas do handler que o plano "corrigir primeiro".
- Duas branches:
  - `fix/review-worth-fixing`: Tasks 1, 2, 3, 4, 6 e 7.
  - `refactor/split-tool-handler`: Task 5, criada depois que a primeira for mergeada.
- Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create <branch>`, depois `cd .worktrees/<branch sanitizada>`.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Ponta a ponta: `python3 scripts/test_mcp.py`; a Task 2 também usa `--test browser` (abre o Safari). Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- Antes de cada commit: `make fmt && make verify`.
- Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`.
- Nenhum nome de ferramenta ou parâmetro muda.
- Avisar antes de rodar testes ao vivo e fechar só os apps que o teste abriu.

## Review Focus

- Task 1: o executável pode estar atrás de um link simbólico (Homebrew em `bin/`) ou ser chamado só pelo nome via PATH. Os dois casos precisam achar o helper.
- Task 2: trocar a busca recursiva pela limitada muda qual elemento é escolhido quando vários contêm o ponto. Antes era o primeiro achado em profundidade; agora é o de menor área. Conferir no Safari.
- Task 3: `currentFrame` recusa largura ou altura zero; `getAXElementFrame` aceitava. Os chamadores de janela não podem perder janelas por isso.
- Task 5: `textInputAction` escreve no clipboard. Esse efeito não pode ir para a fase de leitura de argumentos, senão um erro de argumento posterior deixa o clipboard trocado.

---

### Task 1: Achar o `screenshot-helper` pelo executável real (item 2)

**Contexto:** `captureWindowScreenshot` monta o caminho a partir de `CommandLine.arguments[0]` (`Sources/MCPServer/MCPServer.swift:663-666`). Iniciado só como `handsfree-mac`, via PATH, o log diz `screenshot-helper not found at screenshot-helper` (reproduzido em 2026-12-18). O Homebrew contorna com um script intermediário (`scripts/generate-formula.sh:30-32`).

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`captureWindowScreenshot`)
- Create: `Tests/MCPServerTests/HelperPathTests.swift`
- Modify: `scripts/test_mcp.py`

**Interfaces:**
- Produces: `func helperPath(executable: URL?) -> String?`, que devolve `<pasta do executável real>/screenshot-helper`, com links simbólicos resolvidos.

- [ ] **Step 1:** Teste: numa pasta temporária, criar `real/handsfree-mac` e `real/screenshot-helper` (arquivos vazios) e `bin/handsfree-mac` como link simbólico para `real/handsfree-mac`. Esperado: `helperPath(executable: bin/handsfree-mac)` aponta para `real/screenshot-helper`. Um segundo teste com `nil` devolve `nil`.
- [ ] **Step 2:** Implementar com `executable?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("screenshot-helper").path`, e chamar com `Bundle.main.executableURL`.
- [ ] **Step 3:** Em `scripts/test_mcp.py`, teste `bare_argv0` (fora do `all`, porque sobe um segundo servidor): `subprocess.Popen(["handsfree-mac"], executable=SERVER_BIN, cwd=<pasta temporária>)`, abrir o TextEdit e conferir que o resumo tem a linha `screenshot:`.
- [ ] **Step 4:** Build, `make verify`, `python3 scripts/test_mcp.py --test bare_argv0`. Commit: `fix: find screenshot-helper next to the real executable, not argv[0]`.
- [ ] **Step 5:** O script intermediário da fórmula deixa de ser necessário. A remoção fica no plano de enxugamento (Task 2 de `2026-12-18-review-lean.md`), porque mexe no tap do Homebrew.

### Task 2: Limitar as buscas do auto-scroll (item 3)

**Contexto:** `findAXElementAtPoint` e `findElementByText` (`Sources/MCPServer/MCPServer.swift:1741-1845`) descem até a profundidade 25 sem teto de elementos nem de tempo. `getAXElementText` desce pelos filhos sem limite de profundidade e sem lembrar o que já visitou. Numa árvore com ciclo, a recursão não termina e o servidor cai. A leitura principal (`readAppTree`) tem 2000 elementos, 5 s e um conjunto de visitados por esse motivo.

**Files:**
- Modify: `Sources/MCPServer/PointActions.swift` (busca por ponto passa a aceitar a raiz)
- Modify: `Sources/MCPServer/MCPServer.swift` (as três funções acima e `scrollIntoViewIfNeeded`)

**Interfaces:**
- Produces: `func smallestElement(under root: AXUIElement, at point: CGPoint, roles: Set<String> = [], maxNodes: Int = 4000) -> AXUIElement?`, a busca em largura já existente em `PointActions.swift`, generalizada.
- Produces: `func findElementByText(root:text:viewport:maxNodes:)` em largura, com conjunto de visitados.
- Changes: `getAXElementText(_:maxDepth: Int = 4)`, profundidade suficiente para `AXRow → AXCell → AXStaticText`.

- [ ] **Step 1:** Em `PointActions.swift`, extrair de `element(pid:at:roles:)` a função `smallestElement(under:at:roles:maxNodes:)`, que recebe a raiz em vez do pid. `element(pid:...)` passa a chamá-la com `AXUIElementCreateApplication(pid)`.
- [ ] **Step 2:** Apagar `findAXElementAtPoint` e trocar seus três usos em `scrollIntoViewIfNeeded` por `smallestElement(under: windowElement, at:)`.
- [ ] **Step 3:** Reescrever `findElementByText` em largura, com `Set<AXUIElement>` de visitados e `maxNodes` 4000, mantendo a margem do viewport.
- [ ] **Step 4:** `getAXElementText` ganha `maxDepth` e para em zero.
- [ ] **Step 5:** Build, `make verify`, `python3 scripts/test_mcp.py` e `python3 scripts/test_mcp.py --test browser` (auto-scroll no Safari com `scripts/fixtures/long.html`). Os dois devem passar como antes.
- [ ] **Step 6:** Commit: `fix: bound the tree walks of click auto-scroll`.

### Task 3: Uma leitura de frame só (item 4)

**Contexto:** quatro cópias: `currentFrame` (`Sources/MCPServer/ElementActions.swift:129`, confere o tipo), `getAXElementFrame` (`Sources/MCPServer/MCPServer.swift:1802`, `as!` sem conferir), `frame(of:)` (`Sources/MCPServer/PointActions.swift:10`, confere) e uma cópia embutida em `findAXElementAtPoint` (apagada na Task 2).

**Files:**
- Modify: `Sources/MCPServer/ElementActions.swift`, `Sources/MCPServer/MCPServer.swift`, `Sources/MCPServer/PointActions.swift`, `Sources/MCPServer/AppList.swift`

- [ ] **Step 1:** `currentFrame` ganha o parâmetro `allowEmpty: Bool = false`. As buscas por ponto usam `true`, onde um frame vazio só não contém o ponto, como antes.
- [ ] **Step 2:** Trocar todos os usos de `getAXElementFrame` (`AppList.swift:42`, `MCPServer.swift:524`, `:552`, `:564` e os de `scrollIntoViewIfNeeded`) por `currentFrame`. Apagar `getAXElementFrame` e `frame(of:)`.
- [ ] **Step 3:** Build, `make verify`, `python3 scripts/test_mcp.py` (inclui `window` e `apps`, que leem frames de janela). Commit: `refactor: read element frames in one place`.

### Task 4: Argumentos sempre pelos helpers (item 6)

**Contexto:** 21 leituras cruas de `params.arguments?["..."]?.stringValue` (ou `boolValue`) em `MCPServer.swift`. Um `pressKey` ou um `text` enviado como número é ignorado sem erro.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`
- Modify: `Tests/MCPServerTests/ArgumentParsingTests.swift`

**Interfaces:**
- Produces: `func getOptionalString(from args: [String: Value]?, key: String) throws -> String?`: `nil` quando ausente ou `null`, erro `invalidParams` quando não é string.

- [ ] **Step 1:** Testes: ausente → `nil`; `null` → `nil`; `"x"` → `"x"`; `.int(13)` → lança.
- [ ] **Step 2:** Implementar no molde de `getOptionalBool`.
- [ ] **Step 3:** Trocar as leituras cruas **dentro do handler** de `CallTool` (linhas 2181 a 3005), achadas com `grep -n 'params.arguments?\["' Sources/MCPServer/MCPServer.swift`. As leituras de `buildCompactSummary` ficam como estão: só montam texto, e os argumentos já foram validados antes.
- [ ] **Step 4:** Build, `make verify`, `python3 scripts/test_mcp.py`. Commit: `fix: reject wrongly typed string arguments instead of ignoring them`.

### Task 5: Dividir o handler de ferramentas (item 5), na branch `refactor/split-tool-handler`

**Contexto:** `setupAndStartServer` tem 865 linhas (`Sources/MCPServer/MCPServer.swift:2154-3018`). Janela e menu já leem os argumentos em funções próprias (`parseWindowRequest`, `parseMenuPath`); as outras onze ferramentas fazem isso no meio do fluxo.

**Files:**
- Create: `Sources/MCPServer/ToolRequests.swift`
- Create: `Tests/MCPServerTests/ToolRequestsTests.swift`
- Modify: `Sources/MCPServer/MCPServer.swift`

**Interfaces:**
- Produces: uma struct `CallPlan` com o que o fluxo comum precisa (`primaryAction`, `options`, `additionalActions`, `clickPoint`, `clickDouble`, `clickRight`, `pidText`, `dragRequest`, `axRequest`, `menuPath`, `windowRequest`, `hasDiff`), e uma função `parse<Ferramenta>(arguments:pid:) throws -> CallPlan` por ferramenta: open, click, type, pressKey, scroll, hover, drag, setValue/pressAX/setSelected e refresh.
- O clique por `ref` faz o AXPress na fase de planejamento (`pressOrLocate`). Esse passo continua no handler, depois do parse, para que o parse continue sem efeitos.

- [ ] **Step 1:** Criar `CallPlan` e mover uma ferramenta por commit, começando pelas simples (refresh, pressKey, scroll, hover, drag, type) e deixando o clique por último. Em cada commit:
  - [ ] Teste de unidade do parse: argumentos válidos → `CallPlan` esperado; argumento obrigatório faltando → erro `invalidParams` com a mesma mensagem de antes.
  - [ ] O `case` do `switch` no handler vira `plan = try parseX(arguments: params.arguments, pid: pidForOptions)`.
  - [ ] Build, `make verify`, `python3 scripts/test_mcp.py`. Commit `refactor: parse <tool> arguments in its own function`.
- [ ] **Step 2:** `textInputAction` (que escreve no clipboard) sai do parse. O parse devolve só o texto e o `paste` pedido, e o handler chama `textInputAction` depois de todos os argumentos validados.
- [ ] **Step 3:** No fim, conferir que `setupAndStartServer` ficou com o registro dos handlers e o fluxo comum, e que nenhuma mensagem de erro mudou: `scripts/test_contract.py` e `python3 scripts/test_mcp.py --test badmod` passam.
- [ ] **Step 4:** PR próprio: `refactor: split the tool handler into one parser per tool`.

### Task 6: Atualizar o `llms.txt` (item 7)

**Files:**
- Modify: `llms.txt`

- [ ] **Step 1:** Linha 7: "thirteen tools" → "fifteen tools" (a contagem de `allTools` em `Sources/MCPServer/Tools.swift:296`).
- [ ] **Step 2:** Na seção de `handsfree_type_and_traverse`: digitação em segundo plano (`method: pid-event`), quando ela é usada (texto digitado, uma linha, sem `pressKey`), o parâmetro `activate` e o limite da janela minimizada. Mesmo texto do `README.md:128`.
- [ ] **Step 3:** Commit: `docs: update llms.txt for typing in the background`.

### Task 7: Testes do `AppOpener` (item 8)

**Contexto:** `Sources/MCPServer/AppOpener.swift` resolve caminho `.app`, bundle ID ou nome e abre o app. Hoje o único teste é o de app inexistente (`Tests/MCPServerTests/BeforeStateTests.swift`).

**Files:**
- Modify: `Sources/MCPServer/AppOpener.swift`
- Create: `Tests/MCPServerTests/AppOpenerTests.swift`

**Interfaces:**
- Produces: `func appLocation(for identifier: String) -> (url: URL, bundleID: String?)?`, a parte de `openApplication` que só resolve, sem abrir nada.

- [ ] **Step 1:** Testes:
  - `com.apple.TextEdit` → URL termina em `TextEdit.app`, `bundleID == "com.apple.TextEdit"`;
  - `/System/Applications/TextEdit.app` → mesma URL;
  - `TextEdit` → mesma URL;
  - `NoSuchApp-zzz` → `nil`;
  - `"   "` → `nil`.
- [ ] **Step 2:** Extrair `appLocation(for:)` de `openApplication` e fazer `openApplication` chamá-la.
- [ ] **Step 3:** Build, `make verify`. Commit: `test: cover how apps are found by path, bundle ID and name`.

### Task 8: PR da primeira branch

- [ ] **Step 1:** `python3 scripts/test_mcp.py` e `scripts/test_contract.py` passam na branch inteira.
- [ ] **Step 2:** Push e PR `fix: review fixes for screenshots, auto-scroll and arguments`, corpo em pt-BR. Usar `GH_TOKEN=$(gh auth token --user Diaszano) gh pr create ...`, porque a conta ativa do `gh` não é colaboradora.
