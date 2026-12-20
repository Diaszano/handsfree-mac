# Revisão de 2026-12-18, "Corrigir primeiro": uma chamada de entrada por vez — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Impedir que duas chamadas de ferramenta rodando ao mesmo tempo se atropelem: guard desligado no meio da outra chamada, foco devolvido ao app errado, teclas intercaladas.

**Architecture:** Uma fila assíncrona (`InputQueue`, um `actor` com uma lista de continuações) deixa passar uma chamada por vez. O handler de `CallTool` entra na fila logo depois dos retornos antecipados de `handsfree_list_apps` e `handsfree_clipboard` e sai dela no `defer` que já restaura a entrada. Um `actor` sozinho não basta: ele aceita outra chamada a cada `await`, por isso a fila guarda continuações.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk 0.12, Python 3 para a suíte ao vivo.

**Spec:** item 1 da revisão de 2026-12-18 (conversa). Este plano carrega as decisões; não é preciso ler a conversa.

## Contexto medido

- O SDK do MCP roda cada pedido numa `Task` própria (`.build/checkouts/swift-sdk/Sources/MCP/Server/Server.swift:235`), então dois `tools/call` chegam ao handler ao mesmo tempo.
- `InputGuard.engage` volta cedo quando o guard já está ligado (`Sources/MCPServer/InputGuard.swift:67-77`). Quem terminar primeiro chama `disengage` e solta o guard da outra chamada.
- `savedFrontmostApp` é lido por chamada (`Sources/MCPServer/MCPServer.swift:2198` e onde `isDisruptive` é calculado). Na segunda chamada ele pode ser o app que a primeira ativou.
- O handler tem pontos de espera longos (`Task.sleep`, `waitFor` até 15 s), e é neles que as chamadas se intercalam.

## Global Constraints

- Base: `main` com o PR #30 mergeado. Se ele ainda estiver aberto, criar a branch a partir de `feat/type-by-pid-and-own-input-code`.
- Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create fix/serialize-tool-calls`, depois `cd .worktrees/fix-serialize-tool-calls`. O repositório aceita branch sem chave de card.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Ponta a ponta: `python3 scripts/test_mcp.py` (sobe o binário novo). Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- Antes de cada commit: `make fmt && make verify`.
- Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`.
- Nenhum nome de ferramenta ou parâmetro muda.
- Os testes ao vivo abrem o TextEdit e tomam o teclado por alguns segundos: avisar antes e fechar só o que o teste abriu.

## Decisões

- **O que entra na fila:** toda chamada, exceto `handsfree_list_apps` e `handsfree_clipboard`, que não tocam em app nem em entrada. `refresh` e as ações só de acessibilidade também entram. São rápidas, e deixar uma leitura rodar no meio de uma ação devolveria um "antes" ou "depois" errado.
- **`waitFor` segura a fila.** Uma chamada esperando até 15 s atrasa a próxima. É o preço da ordem; fica documentado na descrição da ferramenta.
- **Fora do escopo:** dois processos do servidor (duas sessões do cliente) continuam sem fila entre si. Uma trava entre processos (arquivo com `flock`) fica para depois, se aparecer o caso.

## Review Focus

- Toda saída do handler (sucesso, `MCPError`, `InputGuardCancelled`, erro inesperado) libera a fila. Um `release` esquecido trava o servidor para sempre.
- Os retornos antecipados de `list_apps` e `clipboard` continuam antes da fila e sem chamar `release`.
- O `release` roda depois da restauração de foco e cursor. Senão a próxima chamada salva o "app da frente" antes de o anterior ser devolvido.

---

### Task 1: `InputQueue` com teste

**Files:**
- Create: `Sources/MCPServer/InputQueue.swift`
- Create: `Tests/MCPServerTests/InputQueueTests.swift`

**Interfaces:**
- Produces: `actor InputQueue { static let shared; func acquire() async; func release() }`

- [ ] **Step 1:** Escrever o teste primeiro. Duas tarefas chamam `acquire`, registram "início"/"fim" num array protegido (um `actor Log`) com um `Task.sleep` de 50 ms no meio, e chamam `release`. Esperado: `["a-start", "a-end", "b-start", "b-end"]` ou a ordem inversa, nunca intercalado. Um segundo teste: dez `acquire`/`release` seguidos não travam (com timeout de 1 s).
- [ ] **Step 2:** Rodar `swift test --filter InputQueueTests` e ver falhar (tipo não existe).
- [ ] **Step 3:** Implementar:

```swift
/// Lets one tool call at a time act on apps: overlapping calls would release each other's input guard and
/// give the focus back to each other's app. An actor alone does not do it, it admits another call at every await.
actor InputQueue {
    static let shared = InputQueue()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
```

- [ ] **Step 4:** `swift test --filter InputQueueTests` passa. Commit: `feat: add a queue that lets one tool call act at a time`.

### Task 2: Ligar a fila ao handler

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (handler de `CallTool`, a partir da linha 2181)
- Modify: `Sources/MCPServer/MCPServer.swift` (`serverInstructions`) e `README.md`: uma frase dizendo que as chamadas rodam uma por vez

**Interfaces:**
- Consumes: `InputQueue.shared`

- [ ] **Step 1:** Logo depois do retorno antecipado de `clipboardTool`, antes de declarar `savedFrontmostApp`, colocar `await InputQueue.shared.acquire()`.
- [ ] **Step 2:** O `defer { restoreInput() }` atual vira um `defer` que chama `restoreInput()` e, por último, `Task { await InputQueue.shared.release() }`. O `release` precisa vir depois da restauração (ver Review Focus). Como `defer` não pode usar `await`, a `Task` é aceitável: a próxima chamada só segue quando o `release` rodar, então a ordem se mantém.
- [ ] **Step 3:** Conferir que nenhum `return` fica entre o `acquire` e o `defer`. O `defer` precisa ser a instrução logo depois do `acquire`.
- [ ] **Step 4:** Build, `make verify`. Commit: `fix: run tool calls one at a time so they cannot release each other's input guard`.

### Task 3: Teste ao vivo de chamadas simultâneas

**Files:**
- Modify: `scripts/test_mcp.py`

**Interfaces:**
- Produces: `MCPClient.call_tools_concurrently(calls: list[tuple[str, dict]]) -> list[ToolResult]` e o teste `concurrent` (entra no `all`).

- [ ] **Step 1:** Em `MCPClient`, um método que escreve todos os pedidos `tools/call` de uma vez (ids distintos) e depois lê as respostas casando pelo `id`. Hoje `send` escreve e já espera a resposta, por isso precisa de um método novo.
- [ ] **Step 2:** Teste `test_concurrent(client, pid)`: abrir um documento novo no TextEdit, mandar juntas duas chamadas `handsfree_type_and_traverse` com `activate: true` (força o caminho com guard e foco), uma com `"aaaaaaaaaa"` e outra com `"bbbbbbbbbb"`. Ler o valor do campo com `refresh`. Esperado: contém `aaaaaaaaaabbbbbbbbbb` ou `bbbbbbbbbbaaaaaaaaaa`. Letras intercaladas indicam falha.
- [ ] **Step 3:** Rodar o teste com a Task 2 revertida (`git stash`) e ver falhar. Isso prova que o teste pega o problema. Depois reaplicar e ver passar.
- [ ] **Step 4:** `python3 scripts/test_mcp.py` inteiro passa. Commit: `test: check that simultaneous tool calls do not interleave`.

### Task 4: PR

- [ ] **Step 1:** `git push -u origin fix/serialize-tool-calls`.
- [ ] **Step 2:** PR com título `fix: run tool calls one at a time` e corpo em pt-BR (o que muda, testes, limite: dois processos do servidor não são serializados entre si). A conta `gh` ativa (`DiaszanoWayCarbon`) não é colaboradora: usar `GH_TOKEN=$(gh auth token --user Diaszano) gh pr create ...`.
