# Correções da auditoria de 2026-12-23 — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Corrigir os 14 achados da auditoria, mais o achado menor do `pid` em `handsfree_find` e um que apareceu ao escrever este plano.

**Architecture:** Primeiro os erros que agem no lugar errado ou derrubam o servidor, cada um com teste. Depois a limpeza, sem mudança de comportamento, já com esses testes no lugar. A rolagem automática sai de `MCPServer.swift` para um arquivo próprio, com um laço testável sem app real.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk 1.0.0, Python 3 para a suíte ao vivo.

**Spec:** a auditoria de 2026-12-23, resumida na tabela abaixo. Este plano carrega as decisões; não é preciso ler a conversa.

| # | Achado | Task |
|---|---|---|
| 1 | A rolagem clica em outro elemento com o mesmo texto | 2 |
| 2 | Alvo sem texto: clica no que estiver na coordenada antiga | 2 |
| 3 | Número enorme ou infinito derruba o servidor | 3 |
| 4 | Esc não interrompe a digitação | 4 |
| 5 | A fórmula aceita macOS 13, o binário exige 15 | 1 |
| 6 | Depois de 30 s a proteção cai e a ação continua | 4 |
| 7 | O clipboard roda fora da fila | 5 |
| 8 | O clipboard do usuário se perde ao fechar | 5 |
| 9 | A fórmula declara MIT, a licença é BUSL-1.1 | 1 |
| 10 | O handler tem 730 linhas | 8 |
| 11 | Funções auxiliares duplicadas | 6 |
| 12 | Três tipos quase iguais para um elemento | 7 |
| 13 | Restos do pacote npm | 9 |
| 14 | Comentários na função errada | 2, 4, 7 |
| 15 | `handsfree_find` diz que falta o `pid` quando ele está fora da faixa | 3 |
| 16 | Novo: a espera de 0,6 s ao minimizar ou restaurar nunca é usada (`Window.swift:223` recebe sempre 0,2) | 3 |

## Global Constraints

- Base: `main`. As linhas citadas são do commit `32e8528`; depois da Task 2 elas mudam, então procurar pelo nome da função.
- Worktree por branch, com `wt`, dentro de `.worktrees/`. O repositório aceita branch sem chave de card.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes unitários: `make test`. O `Makefile` define `DEVELOPER_DIR`; sem ele o módulo `Testing` não é encontrado. Para uma suíte: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift test --filter <Suite>`.
- Antes de cada commit: `make fmt && make verify`.
- Ponta a ponta: `python3 scripts/test_mcp.py`. Nunca chamar `mcp__handsfree__*` depois de um rebuild.
- Os testes ao vivo tomam o teclado e abrem TextEdit ou Safari: avisar o usuário antes e fechar só o que o teste abriu.
- Commits em inglês, Conventional Commits, sem `Co-Authored-By`. Corpo de PR em pt-BR, sem atribuição de IA.
- Nenhuma ferramenta ou parâmetro muda de nome. Nenhuma dependência nova.
- Comentários de código em inglês.

## Branches e PRs

| PR | Branch | Tasks | Base |
|---|---|---|---|
| A | `fix/homebrew-formula` | 1 | `main` |
| B | `fix/auto-scroll-target` | 2 | `main` |
| C | `fix/reject-bad-numbers` | 3 | B |
| D | `fix/stop-on-esc-and-timeout` | 4 | C |
| E | `fix/clipboard-races` | 5 | D |
| F | `refactor/shared-ax-helpers` | 6, 7 | E |
| G | `refactor/split-call-handler` | 8 | F |
| H | `chore/remove-npm-leftovers` | 9 | `main` |

B a G mexem nos mesmos arquivos: criar com `gh-stack` e seguir a skill dele. Perguntar ao usuário antes de qualquer comando que reescreva ou force branches já publicadas. A conta `gh` ativa pode não ser colaboradora; usar `GH_TOKEN=$(gh auth token --user Diaszano)`.

## Decisões

- **Na dúvida, erro em vez de clique.** Se a rolagem perder o alvo e o texto não for único, a chamada falha com a mensagem "Could not scroll" que já existe. Algumas chamadas que hoje "funcionam" passam a dar erro; antes podiam clicar no item errado.
- **Medidas inválidas vindas de apps são descartadas**, como se o elemento não tivesse posição. Limitar o valor criaria um centro falso.
- **Digitar com a proteção ligada tem limite de 800 caracteres** (cerca de 24 s, dentro dos 30 s). Só afeta `paste: false` com o app na frente. Recusar antes é melhor do que parar no meio.
- **Passar dos 30 s vira erro**, avisando que a ação pode ter sido feita em parte.
- **Fora do escopo:** fila entre dois processos do servidor, e restaurar o clipboard quando o processo é morto por sinal.

## Review Focus

- Alvo mais alto que a janela (um grupo da página inteira): o clique vai no ponto pedido, não no centro do grupo. Teste na Task 2.
- Esc durante a rolagem automática: para de rolar e responde "Cancelled", não "Could not scroll". Teste na Task 2.
- Esc entre o pressionar e o soltar de uma tecla: a tecla não pode ficar presa. Teste na Task 4.
- Temporizador antigo disparando quando outra chamada já começou: não pode cancelar a chamada nova. Teste na Task 4.
- Cliente que fecha logo depois de colar: o app ainda recebe o texto colado e o clipboard volta. Teste na Task 5.

---

### Task 1: Fórmula do Homebrew

**Files:**
- Modify: `scripts/generate-formula.sh:20,27`

- [ ] **Step 1:** Rodar `scripts/generate-formula.sh 1.0.0 abc | grep -E 'license|depends_on'` e ver `"MIT"` e `:ventura`.
- [ ] **Step 2:** Trocar para `license "BUSL-1.1"` e `depends_on macos: :sequoia`.
- [ ] **Step 3:** Rodar de novo o comando do Step 1 e ver os valores novos. Rodar `scripts/generate-formula.sh 1.0.0 abc | ruby -c`; esperado: `Syntax OK`.
- [ ] **Step 4:** Commit: `fix: require macOS 15 and declare BUSL-1.1 in the Homebrew formula`. O tipo precisa ser `fix`: só uma versão nova publica a fórmula corrigida. Republicar a tag `v1.4.1` não serve, porque o workflow usa o script daquela tag.
- [ ] **Step 5:** Depois do merge e do release, conferir em `Diaszano/homebrew-tap` que a fórmula tem os dois valores.

### Task 2: Rolagem que só clica no alvo certo

**Files:**
- Create: `Sources/MCPServer/AutoScroll.swift`
- Create: `Tests/MCPServerTests/AutoScrollTests.swift`
- Create: `scripts/fixtures/duplicates.html`
- Modify: `Sources/MCPServer/MCPServer.swift:1774-2147` (sai daqui) e `2604-2635` (chamada)
- Modify: `scripts/test_mcp.py`

**Interfaces:**
- Consumes: `InputGuard.shared.throwIfCancelled()`, `resolveRef`, `currentFrame`, `nearestAccepting`
- Produces:

```swift
/// Where the scroll target is, as far as the app tells.
enum TargetSight: Equatable {
    case at(CGPoint)
    /// Its element is gone, but its text was unique: keep scrolling, it may show up again.
    case notSeen
    /// Nothing tells it apart from other elements: clicking would be a guess.
    case lost
}
func trackedPoint(_ point: CGPoint, start: CGRect, now: CGRect) -> CGPoint
func sightTarget(
    held: CGPoint?, heldText: String?, wantedText: String?, textIsUnique: Bool, search: () -> CGPoint?
) -> TargetSight
func scrollToTarget(
    from point: CGPoint, window: CGRect, maxSteps: Int = 30, look: () -> TargetSight,
    isCovered: (CGPoint) -> Bool, wheel: (Int32) async throws -> Void
) async throws -> CGPoint?
func scrollIntoViewIfNeeded(pid: pid_t, point: CGPoint, ref: String?) async throws -> CGPoint?
```

- [ ] **Step 1: Mover sem mudar nada.** Levar para `AutoScroll.swift` tudo entre "Direct AX Element Interaction" e `serverInstructions`: `WalkBudget`, `findAXElementAtPoint`, `getAXElementText`, `findElementByText`, `hittableRole`, `scrollStepLines`, `hitIsTarget`, `isUncovered`, `isOnADisplay`, `activeDisplayBounds`, `scrollIntoViewIfNeeded`. Pôr cada comentário `///` na sua função: o texto "Walk the AX tree…" é de `findAXElementAtPoint` e "If the target point is outside…" é de `scrollIntoViewIfNeeded`. `make test` passa. Commit: `refactor: move auto-scroll to its own file`.
- [ ] **Step 2: Testes que falham**, em `AutoScrollTests`:

```swift
// trackedPoint: the requested point moves with the element, whatever the element's size
#expect(trackedPoint(CGPoint(x: 50, y: 2000), start: CGRect(x: 0, y: 0, width: 100, height: 9000),
    now: CGRect(x: 0, y: -1500, width: 100, height: 9000)) == CGPoint(x: 50, y: 500))

// sightTarget
let here = CGPoint(x: 1, y: 2), other = CGPoint(x: 9, y: 9)
#expect(sightTarget(held: here, heldText: "Excluir", wantedText: "Excluir", textIsUnique: false, search: { other }) == .at(here))
#expect(sightTarget(held: here, heldText: nil, wantedText: nil, textIsUnique: false, search: { other }) == .at(here))
#expect(sightTarget(held: nil, heldText: nil, wantedText: "Excluir", textIsUnique: false, search: { other }) == .lost)
#expect(sightTarget(held: here, heldText: "Outro", wantedText: "Excluir", textIsUnique: false, search: { other }) == .lost)
#expect(sightTarget(held: nil, heldText: nil, wantedText: "Único", textIsUnique: true, search: { other }) == .at(other))
#expect(sightTarget(held: nil, heldText: nil, wantedText: "Único", textIsUnique: true, search: { nil }) == .notSeen)
#expect(sightTarget(held: nil, heldText: nil, wantedText: nil, textIsUnique: false, search: { other }) == .lost)
```

  Para `scrollToTarget`, simular uma lista: janela `CGRect(x: 0, y: 0, width: 400, height: 600)`, alvo começando em `y`, e `wheel` somando `CGFloat(lines) * 40` ao `y`. Testes:
  - `test_reachesATargetBelow`: `y = 2400` devolve um ponto com `15 < y < 585`.
  - `test_reachesATargetAbove`: `y = -3000`, idem.
  - `test_lostTargetStopsWithoutScrollingFurther`: `look` devolve `.lost` depois da 2ª rolagem; resultado `nil` e exatamente 2 rolagens.
  - `test_unreachableTargetGivesNil`: `wheel` não move nada; resultado `nil` depois de 30 rolagens.
  - `test_coveredTargetScrollsOnButOnlyFromAbove`: `isCovered` sempre `true`. Vindo de cima, 6 rolagens a mais e devolve o ponto; vindo de baixo, `isCovered` nunca é chamado.
  - `test_cancelStopsTheScroll`: `wheel` lança `InputGuardCancelled` na 3ª rolagem; o erro sai da função.
- [ ] **Step 3:** Rodar a suíte `AutoScrollTests`; esperado: não compila, as funções não existem.
- [ ] **Step 4: Implementar as funções puras.** `trackedPoint` soma a `point` o deslocamento da origem. `sightTarget`: com `held` e `heldText == wantedText`, `.at(held)`; senão, com texto único, o resultado de `search`; senão `.lost`. O laço:

```swift
{
    let fromAbove = point.y < window.minY
    var below = !fromAbove
    var remaining = fromAbove ? window.minY - point.y : point.y - window.maxY
    var coveredSteps = 0
    for _ in 0..<maxSteps {
        let lines = scrollStepLines(distance: max(remaining, 0), viewportHeight: window.height)
        try await wheel(below ? -lines : lines)  // negative reveals what is below
        switch look() {
        case .lost: return nil
        case .notSeen: remaining -= CGFloat(lines) * 40
        case .at(let now):
            if window.insetBy(dx: 0, dy: 15).contains(now) {
                // Only content coming down from above passes under a toolbar, which is a few lines tall
                guard fromAbove, coveredSteps < 6, isCovered(now) else { return now }
                coveredSteps += 1
            }
            if now.y > window.maxY {
                (below, remaining) = (true, now.y - window.maxY)
            } else if now.y < window.minY {
                (below, remaining) = (false, window.minY - now.y)
            } else {
                remaining = 0
            }
        }
    }
    return nil
}
```

- [ ] **Step 5: Reescrever o fim de `scrollIntoViewIfNeeded`.** Os retornos antecipados (sem janela, ponto dentro da janela, `hittableRole`) ficam iguais. Depois deles:
  - Elemento: o de `ref` quando houver (via `resolveRef`, no `MainActor`), senão `findAXElementAtPoint`. Sem elemento ou sem frame, devolver `nil`. O "CASE 2" inteiro e a sondagem da borda são apagados.
  - `wantedText`: `getAXElementText(element)`. `textIsUnique`: contar na janela, uma vez antes de rolar, os elementos cujo texto próprio (`searchChildren: false`) é igual, sem descer dentro de um que casou, com `WalkBudget` e parando em 2.
  - `findElementByText` passa a comparar o texto próprio (`searchChildren: false`): hoje uma tabela responde com o texto da primeira célula e o centro dela seria clicado.
  - `wheel`: `try InputGuard.shared.throwIfCancelled()`, postar o evento em `(point.x, windowBounds.midY)` e esperar 100 ms.
  - `isCovered`: `!isUncovered(...)`; com `wantedText` nulo, passar `""` e deixar a ancestralidade decidir.
  - Achado o ponto, esperar 100 ms antes de devolver, como hoje.
  - O log registra posição e passos, não o texto do elemento.
- [ ] **Step 6:** No handler, chamar `try await scrollIntoViewIfNeeded(pid: pid, point: point, ref: clickRef)`. A mensagem "Could not scroll…" continua igual. `AutoScrollTests` e `make test` passam.
- [ ] **Step 7: Teste ao vivo.** `duplicates.html`: 60 linhas, cada uma com um `<button>EXCLUIR</button>` e um botão só com um SVG e `aria-label="ICONE-NNN"`. Clicar muda o título para `EXCLUIU-NNN` ou `ICONE-NNN`. Em `test_mcp.py`, `test_autoscroll(client)`, opção `autoscroll`, fora do `all` como `browser`. A partir do topo, por coordenadas (`_box`), que passam pela roda do mouse:
  - 40º `EXCLUIR` da árvore, título `EXCLUIU-040`;
  - `ICONE-040`, título `ICONE-040`;
  - com a página no fim, 2º `EXCLUIR`, título `EXCLUIU-002`.
- [ ] **Step 8:** Rodar `--test autoscroll` com o código do Step 1 e registrar no PR o que falha; depois com o código novo, tudo passa. `--test browser` continua passando.
- [ ] **Step 9:** Commit: `fix: never click another element after scrolling to an off-screen target`.

### Task 3: Números que derrubam ou travam o servidor

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`getOptionalDouble`, `runAction`, `runAXRequest`, handler)
- Modify: `Sources/MCPServer/ElementActions.swift` (`currentFrame`), `Traversal.swift` (`ElementAttributes`), `Types.swift`, `Wait.swift`, `Window.swift:190,223`, `Menu.swift:308`, `Find.swift`
- Test: `ArgumentParsingTests.swift`, `TraversalTests.swift`, `PointerTests.swift`, `FindTests.swift`; `scripts/test_mcp.py`

**Interfaces:**
- Produces:
  - `func isUsableNumber(_ value: Double) -> Bool` em `Wait.swift`: finito e `abs(value) <= 1e9`
  - `ActionOptions.delayAfterAction: Double?` (padrão `nil`)
  - `func settleSeconds(_ options: ActionOptions, default seconds: Double = 0.2) -> Double` e `func settle(_ options: ActionOptions, default seconds: Double = 0.2) async`, em `Wait.swift`
  - `func getPid(from args: [String: Value]?) throws -> pid_t?` em `MCPServer.swift`

- [ ] **Step 1: Testes que falham:**

```swift
for bad: Value in ["inf", "-inf", "nan", "1e300", .double(1e300), .double(2e9)] {
    #expect(throws: MCPError.self) { try getOptionalDouble(from: ["x": bad], key: "x") }
}
#expect(try getOptionalDouble(from: ["x": .double(-3840)], key: "x") == -3840)
#expect(optionalPoint(from: ["x": .double(1e300), "y": 5]) == (x: 0, y: 5))
#expect(throws: MCPError.self) { try getPid(from: ["pid": .int(5_000_000_000)]) }
#expect(try getPid(from: [:]) == nil)
#expect(settleSeconds(ActionOptions(), default: 0.6) == 0.6)
#expect(settleSeconds(ActionOptions(delayAfterAction: 100_000)) == 10)
```

  Em `TraversalTests`: `ElementAttributes(values:)` com posição `(.infinity, 0)` tem `position == nil`, e com largura `1.7e308` tem `size == nil`. Em `FindTests`: `runFind` com `pid` 5000000000 lança erro com "out of range" e não "Missing".
- [ ] **Step 2:** Rodar as suítes; esperado: não compilam ou falham.
- [ ] **Step 3: Entrada.** `getOptionalDouble` recusa o que `isUsableNumber` recusar, para int, double e string: `"Number argument '\(key)' is out of range"`. `getPid` reúne a conversão que hoje está no handler (com a mensagem `"PID value … is out of range."`); o handler e `runFind` usam ela, e `runFind` perde o parâmetro `pid`.
- [ ] **Step 4: Medidas dos apps.** `currentFrame` e a geometria de `ElementAttributes` devolvem `nil` quando um dos números falha em `isUsableNumber`. Com isso os `Int(...)` do dump, da lista de apps e das janelas ficam seguros sem mudar cada um.
- [ ] **Step 5: Espera.** `settle` dorme `settleSeconds`, que usa `clampedSeconds(options.delayAfterAction, default: seconds, in: 0...10)`. Trocar por ele os oito lugares que calculam a espera à mão, incluindo `runAction`, que hoje não limita nada. Em `Window.swift`, `settle(options, default: 0.6)` passa a valer para minimizar e restaurar.
- [ ] **Step 6: Ao vivo.** `test_bad_numbers(client, pid)`, opção `badnum`, dentro do `all`: `press_ax` com `x: 1e300`, `hover` com `x: "inf"` e `find` com `pid: 5000000000` respondem erro, e um `refresh` em seguida responde `status: success`.
- [ ] **Step 7:** `make verify` e `python3 scripts/test_mcp.py`. Commit: `fix: reject out-of-range numbers instead of crashing`.

### Task 4: Esc e o limite de 30 s interrompem de verdade

**Files:**
- Modify: `Sources/MCPServer/InputGuard.swift`, `Input.swift`, `ToolRequests.swift` (`planType`, `parseClick`), `MCPServer.swift` (os `catch` do handler), `Tools.swift` (descrição de `paste`), `README.md`, `llms.txt`
- Test: `InputGuardTests.swift`, `InputTests.swift`, `ToolRequestsTests.swift`; `scripts/test_mcp.py`

**Interfaces:**
- Produces:
  - `enum CancelReason { case escPressed, timedOut }`
  - `InputGuard.cancelReason: CancelReason?`; `wasCancelled` passa a ser `cancelReason != nil`
  - `static func reasonAfter(_ current: CancelReason?, new: CancelReason, engaged: Bool, generation: Int, startedFor: Int) -> CancelReason?`
  - `func cancelMessage(tool: String, reason: CancelReason) -> String`
  - `func postKeys(_ events: [CGEvent], shouldStop: () -> Bool, post: (CGEvent) throws -> Void) throws` em `Input.swift`
  - `let maxTypedCharacters = 800` em `Paste.swift`

- [ ] **Step 1: Testes que falham:**

```swift
// postKeys: events come in down/up pairs; a stop never splits a pair
let events = typingEvents(for: "abc", source: nil)
var posted = 0
#expect(throws: InputGuardCancelled.self) {
    try postKeys(events, shouldStop: { posted >= 1 }, post: { _ in posted += 1 })
}
#expect(posted == 2)

// reasonAfter
#expect(InputGuard.reasonAfter(nil, new: .timedOut, engaged: true, generation: 2, startedFor: 2) == .timedOut)
#expect(InputGuard.reasonAfter(nil, new: .timedOut, engaged: true, generation: 3, startedFor: 2) == nil)
#expect(InputGuard.reasonAfter(nil, new: .timedOut, engaged: false, generation: 2, startedFor: 2) == nil)
#expect(InputGuard.reasonAfter(.escPressed, new: .timedOut, engaged: true, generation: 2, startedFor: 2) == .escPressed)

#expect(cancelMessage(tool: "t", reason: .escPressed) == "Cancelled: user pressed Esc to abort 't'.")
#expect(cancelMessage(tool: "t", reason: .timedOut)
    == "Stopped: 't' ran past the 30 s input limit. Part of the action may have been done: read the app before retrying.")
```

  Em `ToolRequestsTests`: `planType` com 801 caracteres, `paste: false` e `activate: true` lança `MCPError`; com 800 passa; com 801, `paste: false` e sem `activate` passa (vai pelo processo, sem proteção); com 801 e sem `paste` passa (cola). `parseClick` com 801 e `paste: false` lança.
- [ ] **Step 2:** Rodar as suítes; esperado: não compilam.
- [ ] **Step 3: `postKeys`** verifica `shouldStop` antes de cada par, em índice par. `runInput(.type)` usa ele com `InputGuard.shared.wasCancelled` e o `post` atual.
- [ ] **Step 4: Temporizador.** Quando dispara, numa única seção com o `lock`, calcula `reasonAfter`. Se o motivo passou a ser `.timedOut`, guarda e chama `disengage()`; se o engajamento já é outro, não faz nada. `handleEscPressed` grava `.escPressed`. `engage` zera.
- [ ] **Step 5: Handler.** O `catch is InputGuardCancelled` responde `cancelMessage(tool:reason:)` com `InputGuard.shared.cancelReason ?? .escPressed`.
- [ ] **Step 6: Limite.** `planType` (só no ramo com `textEntry`) e `parseClick` recusam mais de `maxTypedCharacters` quando `paste == false`: `"Typing N characters would run past the input limit (max 800 with paste: false). Omit paste, or split the text."` Pôr o limite na descrição de `paste` em `Tools.swift`, `README.md` e `llms.txt`.
- [ ] **Step 7:** Mover o comentário "The tap is served by its own thread…" de `tapStillWanted` para `createEventTap`.
- [ ] **Step 8: Conferência manual do Esc.** Um evento sintético é bloqueado como o de outro processo, mas o Esc do teste precisa vir do teclado: pedir ao usuário para apertar Esc durante um `type` de 700 caracteres com `activate: true, paste: false`. Esperado: o texto para na hora, nada mais chega ao TextEdit e a resposta é "Cancelled".
- [ ] **Step 9:** `make verify` e `python3 scripts/test_mcp.py`. Commit: `fix: stop typing on Esc and when the input guard times out`.

### Task 5: Clipboard na fila e devolvido ao fechar

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (handler e `main`), `Paste.swift`, `README.md:142`, `llms.txt:176`
- Test: `PasteTests.swift`; `scripts/test_mcp.py`

**Interfaces:**
- Produces: `@MainActor func restorePendingPaste(_ pasteboard: NSPasteboard = .general)` em `Paste.swift`

- [ ] **Step 1: Teste que falha.** Num pasteboard com nome próprio: escrever `"do usuário"`, chamar `textInputAction("da IA", requested: true, pasteboard:)`, depois `restorePendingPaste`. Esperado: `"do usuário"`. Segundo teste: escrever `"mais novo"` depois da colagem; `restorePendingPaste` mantém `"mais novo"`. Terceiro: sem colagem pendente, nada muda.
- [ ] **Step 2:** Implementar com `pendingPastes` e `restorePasteboard`, removendo a entrada. `PasteTests` passa.
- [ ] **Step 3: Fechamento.** Em `main`, depois de `waitUntilFinished` e antes de `exit(0)`: se `hasPendingPaste()`, dormir `pasteRestoreDelay` (o app ainda pode estar lendo a colagem) e chamar `restorePendingPaste()`.
- [ ] **Step 4: Fila.** Mover o bloco de `clipboardTool` para logo depois do `defer` que chama `release`. Só `handsfree_list_apps` fica fora. Atualizar o comentário do bloco e as frases sobre concorrência no `README.md` e no `llms.txt`.
- [ ] **Step 5: Ao vivo.**
  - `test_concurrent`: mandar juntos `type` (`text: "COLADO"`, `paste: true`, `activate: true`) e `clipboard` `write` `"OUTRO"`. O documento tem `COLADO` e o clipboard termina com `OUTRO`.
  - `test_paste_then_close()`, opção `paste_close`, fora do `all`: num segundo servidor, pôr `"ORIGINAL"` com `pbcopy`, colar no TextEdit e chamar `close()` logo em seguida. `pbpaste` devolve `ORIGINAL` e o documento tem o texto colado.
- [ ] **Step 6:** `make verify` e a suíte ao vivo. Commits: `fix: queue clipboard calls with the other tools` e `fix: give the clipboard back when the server closes after a paste`.

### Task 6: Uma cópia de cada função auxiliar

Sem mudança de comportamento, exceto que uma resposta estranha de um app deixa de derrubar o servidor.

**Files:**
- Modify: `ElementActions.swift`, `Traversal.swift`, `Menu.swift`, `Window.swift`, `PointActions.swift`, `AppList.swift`, `AutoScroll.swift`, `MCPServer.swift`

**Interfaces:**
- Produces:
  - `func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef?` em `ElementActions.swift`
  - `func axElement(_ element: AXUIElement, _ name: String) -> AXUIElement?`, que confere `CFGetTypeID`
  - `func accepts(_ element: AXUIElement, action: String) -> Bool`
  - `@MainActor func readTree(pid: pid_t, options: ActionOptions) -> (ResponseData?, String?)` em `Traversal.swift`

- [ ] **Step 1:** Criar as quatro funções. Trocar por elas `menuAttribute`, `windowAttribute`, `attribute` (em `PointActions` e `Traversal`) e as leituras soltas de atributo. `menuLevel` e `resolveRef` ficam: precisam do código do erro.
- [ ] **Step 2:** `axElement` substitui `axParent`, `AXMainWindow` em `getWindowContainingPoint`, `getWindowBoundsFromAPI` e `readAppTree`, e o botão de fechar em `Window.swift`. `getWindowBoundsFromAPI` vira a janela principal mais `currentFrame(_, allowEmpty: true)`.
- [ ] **Step 3:** `acceptsPress` e `acceptsScrollToVisible` viram uma linha sobre `accepts(_:action:)`.
- [ ] **Step 4:** `readTree` substitui as funções `read()` locais de `runAXRequest`, `runMenuRequest` e `runWindowRequest`. Em `runStep`, a local só trata o `pid` ausente e chama `readTree`.
- [ ] **Step 5:** Conferir: `git grep -nE "as! AXUIElement" Sources` mostra só `axElement` e o `AXMenuBar` de `resolveMenu`, que já confere o tipo.
- [ ] **Step 6:** `make verify` e a suíte ao vivo. Commit: `refactor: keep one copy of each accessibility helper`.

### Task 7: Um tipo só para um elemento

**Files:**
- Modify: `Traversal.swift` (`ElementData`, `ResponseData`), `Types.swift`, `AppOpener.swift`, `MCPServer.swift`, `Find.swift`, e os testes que constroem os tipos apagados

**Interfaces:**
- Produces: `ElementData` com `var in_viewport: Bool?` como último campo; `ResponseData` com `var elements`. Somem `EnrichedElementData`, `EnrichedResponseData`, `DiffElementData` e `VisibleElement`.

- [ ] **Step 1:** Acrescentar `in_viewport` a `ElementData`. `enrichResponseData` devolve `ResponseData` só com esse campo preenchido. `readAppTree` nunca preenche, então a deduplicação por `Set<ElementData>` não muda.
- [ ] **Step 2:** Trocar os tipos apagados. O lado `before` de `DiffModifiedElement` continua só com papel, texto e `in_viewport`. O `map` que copiava campo a campo na rolagem some.
- [ ] **Step 3:** Apagar o que não tem uso: `Codable` desses tipos, `addedText` e `removedText` de `DiffAttributeChange`, `processingTimeSeconds` de `AppOpenerResult`, `Statistics.count`, e os comentários "JSON wire format". Antes de cada um, `git grep` em `Sources`, `Tests` e `scripts`.
- [ ] **Step 4:** Mover o comentário "Build a ToolResponse from an ActionResult…" de `onScreenOnly` para `buildToolResponse`.
- [ ] **Step 5:** Nos testes, mudar só a construção dos tipos. Nenhuma expectativa de texto do dump ou do resumo pode mudar: se mudar, é regressão.
- [ ] **Step 6:** `make verify` e a suíte ao vivo. Commit: `refactor: use one element type for reads, diffs and summaries`.

### Task 8: Dividir o handler

**Files:**
- Create: `Sources/MCPServer/ClickAction.swift`, `Sources/MCPServer/CallResponse.swift`
- Modify: `Sources/MCPServer/MCPServer.swift`, `InputGuard.swift`
- Create: `Tests/MCPServerTests/CallResponseTests.swift`; modify: `InputGuardTests.swift`

**Interfaces:**
- Produces:

```swift
/// What a click call turned out to be, once its target was found and, when it could be, pressed.
struct ResolvedClick {
    var pressed = false
    var point: CGPoint?
    var ref: String?
    var method: String?
    var target: String?
    var note: String?
    var before: ResponseData?
    var frontBeforePress: NSRunningApplication?
}
func resolveClick(_ click: ClickArguments, pid: pid_t, options: ActionOptions) async throws -> ResolvedClick

/// Reads the tree, acts, lets the app settle. Returns the read from before the action.
func actAfterReading(pid: pid_t, options: ActionOptions, _ act: () async throws -> Void) async throws -> ResponseData

func guardMessage(tool: String, arguments: [String: Value]?) -> String

struct CallReport {
    var response: ToolResponse
    var outcome: ActionOutcome
    var options: ActionOptions
    var waitNote: String?
    var clickPoint: CGPoint?
    var includeScreenshot: Bool?
    var inlineScreenshot = false
}
func isErrorReport(_ report: CallReport) -> Bool
func writeReport(_ report: CallReport, params: CallTool.Parameters, outputDir: String) -> CallTool.Result
```

- [ ] **Step 1: Testes.** `guardMessage`: `"Opening Safari…"`, `"Pressing Return…"`, `"Clicking in app…"`, `"Automating…"` para nome desconhecido. `isErrorReport`: verdadeiro com erro da ação, com erro na leitura pedida e com `waitNote` começando por "timed out"; falso sem nada disso. `writeReport` numa pasta temporária, com `includeScreenshot: false`: grava um `.txt`, e o texto traz `file:`. Com uma pasta impossível (`/dev/null/x`): `isError == true` e o texto traz `file_error`.
- [ ] **Step 2:** Extrair `guardMessage`, `isErrorReport` e `writeReport`, movendo o código atual sem reescrever. Commit: `refactor: move the response writing out of the call handler`.
- [ ] **Step 3:** Extrair `actAfterReading` e usar em arrastar, digitar pelo processo e tecla pelo processo. A verificação de Esc do arrastar, entre a leitura e o primeiro evento, vai dentro do `act`. Commit: `refactor: share the read-act-settle steps`.
- [ ] **Step 4:** Extrair `resolveClick`. **O texto encadeado (`enterText`) fica no handler, depois de `resolveClick` voltar:** se a busca falhar, o clipboard do usuário nem é tocado. Manter `frontBeforePress` lido antes do press. Commit: `refactor: move click resolution out of the call handler`.
- [ ] **Step 5:** Conferir que o handler ficou com no máximo cerca de 400 linhas e que `defer { restoreInput() }` ainda vem antes de tudo que pode lançar.
- [ ] **Step 6:** `make verify`, a suíte ao vivo inteira, mais `--test browser`, `--test autoscroll` e `--test paste_close`.

### Task 9: Limpeza do npm e do texto

**Files:**
- Delete: `bin/handsfree-mac`, `.npmignore`
- Modify: `package.json`, `README.md:158`, `CLAUDE.md` (seção "MCP Response Files")

- [ ] **Step 1:** Perguntar ao usuário se alguém instala com `npm install github:Diaszano/handsfree-mac`. Se sim, pular os Steps 2 e 3.
- [ ] **Step 2:** Apagar os dois arquivos e os campos `bin`, `files`, `scripts` e `engines` do `package.json`. O arquivo fica: `.releaserc.json` grava a versão nele.
- [ ] **Step 3:** `python3 -m json.tool package.json` passa; `git grep -n "bin/handsfree-mac"` mostra só a linha do Homebrew no `README.md`.
- [ ] **Step 4:** Trocar "pruned at startup" por "pruned at startup and hourly" no `README.md` e no `CLAUDE.md`.
- [ ] **Step 5:** Commit: `chore: remove the unused npm packaging`.

## Verificação final

- [ ] `make verify` no topo da pilha.
- [ ] `python3 scripts/test_mcp.py`, mais `browser`, `autoscroll`, `bare_argv0` e `paste_close`.
- [ ] Repetir a chamada que derrubou o servidor na auditoria (`press_ax`, `pid: 999999`, `x: 1e300`): responde erro e o processo continua vivo.
- [ ] Depois do release, `brew info diaszano/tap/handsfree-mac` mostra macOS 15 e BUSL-1.1.
