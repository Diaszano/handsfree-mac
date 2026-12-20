# Revisão de 2026-12-18, "Enxugamento" — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tirar o código que não precisa existir. A revisão estimou cerca de 100 linhas a menos e nenhuma dependência a remover: o MacosUseSDK já saiu no PR #30.

**Architecture:** Só remoções e trocas por algo que já existe no projeto ou na plataforma. Nenhum comportamento muda; a prova é a suíte (`make verify`, `scripts/test_mcp.py`, `scripts/test_contract.py`) passando igual antes e depois.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, Homebrew (tap `diaszano/tap`), Python 3.

**Spec:** linha "Enxugamento" da revisão de 2026-12-18 (conversa).

## Onde está cada parte das ~100 linhas

Duas remoções grandes já têm task em outros planos e **não** se repetem aqui:

| Remoção | Plano | Linhas, aprox. |
|---|---|---|
| Quatro cópias da leitura de frame | `2026-12-18-review-worth-fixing.md`, Task 3 | -30 |
| Busca recursiva `findAXElementAtPoint` | `2026-12-18-review-worth-fixing.md`, Task 2 | -25 |
| Logs de passo a passo | `2026-12-18-review-minor.md`, Task 3 | -40 |

Este plano cobre o restante e, no fim, mede o total.

## Global Constraints

- Base: `main` com os planos "vale corrigir" e "menores" mergeados. A Task 2 depende da Task 1 de "vale corrigir" (helper achado pelo executável real).
- Branch: `chore/review-lean`. Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create chore/review-lean`, depois `cd .worktrees/chore-review-lean`.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Antes de cada commit: `make fmt && make verify`.
- Antes de apagar qualquer símbolo, procurar o nome na árvore inteira (`Sources`, `Tests`, `scripts`, `README.md`, `llms.txt`, `CLAUDE.md`), inclusive em strings.
- Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`.

## Review Focus

- Task 2 muda o tap do Homebrew, outro repositório. Uma fórmula errada quebra a instalação de todo mundo. Testar com `brew install --build-from-source` antes de publicar.
- Nenhuma remoção pode tirar um teste que ainda cobre comportamento real. Um teste que só existia para o código apagado sai junto; um teste de comportamento migra.

---

### Task 1: Apagar o wrapper `findTextForElement`

**Contexto:** `findTextForElement` (`Sources/MCPServer/MCPServer.swift:858-860`) só repassa para `TextIndex(traversal).text(for:)` e só é chamado por um teste (`Tests/MCPServerTests/ResponseFilteringTests.swift:21-24`).

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`, `Tests/MCPServerTests/ResponseFilteringTests.swift`

- [ ] **Step 1:** O teste passa a chamar `TextIndex(response([row, child])).text(for: row)`, com a mesma expectativa `"Inbox"`.
- [ ] **Step 2:** Apagar `findTextForElement`. Build, `make verify`. Commit: `refactor: drop findTextForElement, a pass-through to TextIndex`.

### Task 2: Tirar o script intermediário da fórmula do Homebrew

**Contexto:** a fórmula põe os binários em `libexec` e grava um script em `bin` só para que o `argv[0]` seja absoluto (`scripts/generate-formula.sh:30-32`). Com a Task 1 de "vale corrigir", o servidor acha o helper pelo executável real e o script deixa de ser necessário.

**Files:**
- Modify: `scripts/generate-formula.sh`

- [ ] **Step 1:** Trocar `libexec.install` + `bin.write_exec_script` por `bin.install "handsfree-mac", "screenshot-helper"`, e o `assert_path_exists libexec/"screenshot-helper"` do bloco de teste por `bin/"screenshot-helper"`. Apagar o comentário da linha 30.
- [ ] **Step 2:** Gerar a fórmula localmente, como o workflow de release faz (`scripts/generate-formula.sh`, com os argumentos de lá), e instalar com `brew install --build-from-source ./handsfree-mac.rb`. Iniciar `handsfree-mac` pelo nome e abrir o TextEdit: o resumo tem a linha `screenshot:`.
- [ ] **Step 3:** Commit: `build: install both binaries in bin now that the helper is found by the real path`.

### Task 3: Restos do fork e o script do experimento

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift`
- Delete: `scripts/postpid_probe.swift` (não versionado)

- [ ] **Step 1:** Apagar o comentário `// --- NEW Helper to parse modifier flags ---` (linha 335) e, em `main`, as linhas comentadas de `LoggingSystem.bootstrap` e "Consider more specific exit codes". O comentário sobre o ReplayKit em `captureWindowScreenshot` fica: ele explica o porquê do subprocesso.
- [ ] **Step 2:** `scripts/postpid_probe.swift` está fora do git desde o PR #30. O resultado do experimento está documentado no corpo do PR. Confirmar com o usuário antes de apagar: é a única cópia do script.
- [ ] **Step 3:** Build, `make verify`. Commit: `chore: remove leftover fork comments`.

### Task 4: Medir

- [ ] **Step 1:** Contar as linhas de `Sources/` antes e depois de todos os planos da revisão:
  - `git diff --stat <commit da main antes do plano "corrigir primeiro"> -- Sources Tests`;
  - `wc -l Sources/MCPServer/*.swift`.
- [ ] **Step 2:** Registrar o número na descrição do PR, comparado com a estimativa de -100.
- [ ] **Step 3:** `python3 scripts/test_mcp.py` e `scripts/test_contract.py` passam.
- [ ] **Step 4:** Push e PR `chore: lean pass from the 2026-12-18 review`, corpo em pt-BR. `GH_TOKEN=$(gh auth token --user Diaszano) gh pr create ...`.
