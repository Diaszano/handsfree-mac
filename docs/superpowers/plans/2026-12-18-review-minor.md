# Revisão de 2026-12-18, "Menores" — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Corrigir os itens 9 a 12 da revisão: aviso do guard em uma tela só, arquivos de resposta limpos só na partida, log de depuração em excesso, e nome e capacidade herdados do fork. Junto com o log, consertar um teste ao vivo que não consegue mais falhar.

**Architecture:** Mudanças pequenas e independentes, uma por commit, todas em `Sources/MCPServer/` e `scripts/test_mcp.py`. Nenhuma ferramenta ou parâmetro muda.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, AppKit (`NSScreen`, `NSWindow`), Python 3.

**Spec:** itens 9 a 12 da revisão de 2026-12-18 (conversa).

## Achado novo deste plano

O teste ao vivo do clique por `element` (`scripts/test_mcp.py:376-388`) conta no stderr a linha `Pre-action traversal complete`, que vinha do MacosUseSDK e não existe mais. Ele sempre conta zero e passa, mesmo que o servidor volte a ler a árvore duas vezes. A Task 3 dá ao servidor uma linha de log por leitura e faz o teste contar essa linha.

## Global Constraints

- Base: `main` com o PR #30 mergeado. Este plano não depende dos outros, mas a Task 3 apaga logs em linhas que a Task 5 de `2026-12-18-review-worth-fixing.md` também move. Quem entrar depois resolve o conflito, que é só de remoção.
- Branch: `fix/review-minor`. Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create fix/review-minor`, depois `cd .worktrees/fix-review-minor`.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Antes de cada commit: `make fmt && make verify`. Ponta a ponta: `python3 scripts/test_mcp.py`.
- Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`.

## Review Focus

- Task 1: cada janela de aviso a mais precisa sumir no `disengage`, inclusive pelo watchdog e pelo Esc. Uma janela esquecida deixa um véu escuro na tela.
- Task 2: a limpeza nunca apaga o arquivo da chamada em andamento. Ela só apaga arquivos com mais de um dia.
- Task 3: nenhum log removido pode ser o único sinal de um erro. `error:` e `warning:` ficam todos.

---

### Task 1: Aviso do guard em todas as telas (item 9)

**Contexto:** `buildAndShowOverlay` usa só `NSScreen.main` (`Sources/MCPServer/InputGuard.swift:236`). Com três monitores, o aviso aparece em um; o bloqueio da entrada vale para todos.

**Files:**
- Modify: `Sources/MCPServer/InputGuard.swift`

- [ ] **Step 1:** `overlayWindow: NSWindow?` vira `overlayWindows: [NSWindow]`.
- [ ] **Step 2:** `buildAndShowOverlay` cria uma janela por item de `NSScreen.screens`, cada uma com o frame da sua tela e a mesma pílula centralizada. O código que monta a pílula vira uma função local chamada uma vez por tela.
- [ ] **Step 3:** `hideOverlay` chama `orderOut` em todas e esvazia o array.
- [ ] **Step 4:** Build, `make verify`.
- [ ] **Step 5:** Verificação manual com os três monitores: rodar `python3 scripts/test_mcp.py --test click`; o aviso aparece nas três telas e some nas três no fim. Pressionar Esc durante `--test drag`: o aviso some nas três.
- [ ] **Step 6:** Commit: `fix: show the input guard banner on every screen`.

### Task 2: Limpar os arquivos de resposta enquanto o servidor roda (item 10)

**Contexto:** `pruneResponseFiles` só roda em `main` (`Sources/MCPServer/MCPServer.swift:3033-3035`). Um servidor aberto por dias nunca limpa a pasta.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`
- Modify: `Tests/MCPServerTests/OutputDirectoryTests.swift`

**Interfaces:**
- Produces: `func shouldPrune(lastPrune: Date, now: Date, every interval: TimeInterval = 3600) -> Bool`, que diz se já passou uma hora desde a última limpeza.

- [ ] **Step 1:** Teste: 59 min → `false`; 61 min → `true`.
- [ ] **Step 2:** Guardar a data da última limpeza numa variável protegida por `NSLock`, ao lado de `responseOutputDir`. Depois de gravar o arquivo de resposta, chamar `pruneResponseFiles(in:olderThan: 86_400)` quando `shouldPrune` disser que sim.
- [ ] **Step 3:** Build, `make verify`. Commit: `fix: prune old response files while the server runs, not only at startup`.

### Task 3: Menos log, e um teste que volta a poder falhar (item 11 + achado novo)

**Contexto:** 45 linhas `log:` em `MCPServer.swift` e 9 em `InputGuard.swift`. Boa parte é passo a passo ("entering function", "registered handler", cada conversão de número em `getOptionalDouble`/`getOptionalInt`).

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`, `Sources/MCPServer/InputGuard.swift`, `Sources/MCPServer/Traversal.swift`
- Modify: `scripts/test_mcp.py`

- [ ] **Step 1:** Em `readAppTree`, uma linha por leitura: `log: traversal pid <pid>: <n> elements in <s>s`. Ela serve de marcador para o teste.
- [ ] **Step 2:** Em `scripts/test_mcp.py:378`, trocar o marcador por `"log: traversal pid "`. Rodar `python3 scripts/test_mcp.py --test click --search Format` e ver passar.
- [ ] **Step 3:** Provar que o teste agora pega o problema: num commit temporário, fazer o clique por `element` descartar `searchTraversal` (`searchTraversal = nil` antes da execução), rodar o teste e ver falhar com "redundant pre-action traversal". Depois reverter.
- [ ] **Step 4:** Apagar os logs de passo a passo:
  - todos os `log:` de `setupAndStartServer` e de `main` que só anunciam etapas;
  - os de conversão em `getOptionalDouble`/`getOptionalInt`;
  - os de `InputGuard` que repetem o estado: `throwIfCancelled`, `overlay shown`, `overlay hidden`, `CGEventTap created`, `CGEventTap destroyed`.
- [ ] **Step 5:** Manter: uma linha por chamada (`received request for tool` e as chaves dos argumentos), a linha de leitura do Step 1, todo `error:` e `warning:`, Esc, watchdog e `AXManualAccessibility`.
- [ ] **Step 6:** Build, `make verify`, `python3 scripts/test_mcp.py`. Commit: `chore: drop step-by-step logs and count traversals by the server's own log line`.

### Task 4: Nome e capacidade do servidor (item 12)

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift:2159-2166`

- [ ] **Step 1:** `name: "SwiftMacOSServerDirect"` → `name: "handsfree-mac"`. Antes, procurar em `scripts/` e `Tests/` algo que compare com o nome antigo. Hoje nada compara, mas a busca vale para confirmar.
- [ ] **Step 2:** `tools: .init(listChanged: true)` → `listChanged: false`. A lista de ferramentas nunca muda.
- [ ] **Step 3:** Build, `make verify`, `scripts/test_contract.py`. Commit: `fix: announce the server as handsfree-mac with a fixed tool list`.

### Task 5: PR

- [ ] **Step 1:** `python3 scripts/test_mcp.py` passa na branch inteira.
- [ ] **Step 2:** Push e PR `fix: minor review fixes for the guard banner, response files and logs`, corpo em pt-BR, citando o achado do teste que não falhava. `GH_TOKEN=$(gh auth token --user Diaszano) gh pr create ...`.
