# Correções da varredura de 2026-12-15 — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Entregar as nove correções já feitas na cópia de trabalho e corrigir os sete problemas que a varredura encontrou e deixou abertos: senhas no log, bloqueador de entrada na thread principal, `onlyVisibleElements` que não filtra, teclas presas ao layout US, apps fora de `/Applications`, rolagem fora da janela e a suíte ao vivo incompleta.

**Architecture:** Toda correção fica no servidor (`Sources/MCPServer/`); o MacosUseSDK continua fixo na revisão atual e sem fork. Cada regra nova vira função livre e pura, testável com `@testable import handsfree_mac`; o que depende de hardware (bloqueio de teclado, Esc) ganha um passo de verificação manual explícito. Arquivos novos por responsabilidade: `KeyboardLayout.swift` e `AppResolver.swift`.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing (`import Testing`, `@Test`, `#expect`), MCP swift-sdk, MacosUseSDK (revisão `a2d7866`), Carbon (`UCKeyTranslate`, `TISCopyCurrentKeyboardLayoutInputSource`).

**Spec:** varredura feita na conversa de 2026-12-15 (seção "Problemas que encontrei e não corrigi"). Este plano carrega todas as decisões e medições; não é preciso ler a conversa.

## Global Constraints

- Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create fix/audit-corrections`, depois `cd .worktrees/fix-audit-corrections`. O repositório aceita branch sem chave de card (`scripts/verify-branch.sh`); se houver card, o nome vira `fix/<chave>-audit-corrections` e todo commit ganha a linha final `Ref: <CHAVE>`.
- Build depois de **toda** mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Testes: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift test 2>&1 | tail -20`.
- Ponta a ponta: `python3 scripts/test_mcp.py` (sobe o binário novo). Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- Antes de cada commit: `make fmt && make verify`. As linhas `error: No solution found when resolving dependencies` vêm do mise (ferramenta global `serena-agent`), não do projeto; o que vale é o código de saída 0.
- Commits em inglês, Conventional Commits, **sem** trailer `Co-Authored-By`.
- Nomes de ferramentas e parâmetros existentes não mudam. Nenhum parâmetro novo neste plano.
- Nos testes, `ElementData`/`ResponseData` são criados com os helpers `element(_:)` e `response(_:)` de `Tests/MCPServerTests/ResponseFilteringTests.swift`.
- Os testes ao vivo abrem TextEdit e Safari e tomam o teclado por alguns segundos: avisar antes de rodar e fechar no fim só os apps que o teste abriu.

## Review Focus

- Usuário segurando Shift de verdade no momento em que a chamada termina: `releaseModifiers` só roda quando a própria chamada pressionou com modificador (Task 1, já coberto pela flag `pressedWithModifiers`; revisar que nenhuma task nova o chama incondicionalmente).
- Texto digitado contendo `"` ou quebra de linha não pode reaparecer no stderr por outro caminho de log (Task 2).
- Esc pressionado enquanto o SDK está dentro de `usleep` na thread principal: o cancelamento precisa ser registrado na hora (Task 3, verificação manual).
- App com janela em outro monitor e coordenadas negativas: `onlyVisibleElements` e a validação de rolagem usam os retângulos de todas as janelas, não só da principal (Tasks 4 e 7).
- `keyName` de um caractere que o layout atual não produz sem Shift (ex.: `?`): cai no mapa do SDK em vez de falhar (Task 5).

---

### Task 1: Levar para a branch as correções já feitas

As nove correções das duas rodadas estão sem commit na cópia principal (`Sources/MCPServer/InputGuard.swift`, `Sources/MCPServer/MCPServer.swift`, `Tests/MCPServerTests/ArgumentParsingTests.swift`) e os dois planos em `docs/superpowers/plans/`.

**Files:**
- Modify: os três arquivos acima (via patch) e os dois planos novos.

**Interfaces:**
- Produces (já existem no patch, usados pelas tasks seguintes): `func releaseModifiers()`, `func scrollIntoViewIfNeeded(pid: pid_t, point: CGPoint) async -> CGPoint?`, `func truncate(_ s: String, maxLen: Int) -> String` (achata quebras de linha), `func parseFlags(from value: Value?) throws -> CGEventFlags` (lança em modificador desconhecido), `var pressedWithModifiers` dentro do handler de `CallTool`.

- [ ] **Step 1:** Na cópia principal: `git diff > /tmp/audit.patch` e `git status --short` para listar os arquivos não rastreados (os dois planos).
- [ ] **Step 2:** Criar o worktree (comando em Global Constraints), `git apply /tmp/audit.patch` dentro dele e copiar os dois planos.
- [ ] **Step 3:** `make fmt && make verify` → saída 0, `67 tests` passando.
- [ ] **Step 4:** Três commits, nesta ordem, com `git add -p` por assunto:
  - `fix: scroll direction and auto-scroll blocked by the input guard` (sinal de `deltaY`/`deltaX`, passagem por PID no `InputGuard`, sem rolagem para pontos já clicáveis, erro quando o alvo não entra na tela).
  - `fix: release modifiers after a modified key press and reject unknown ones` (`releaseModifiers`, `parseFlags`).
  - `fix: keep multi-line text on one dump line and report truncation` (`truncate`, linha `truncated:`, `deltaY` no resumo) + os testes.
- [ ] **Step 5:** `docs: add audit correction and feature plans` com os dois planos.
- [ ] **Step 6:** Na cópia principal, depois de confirmar com o usuário: `git checkout -- Sources Tests` (descarta a cópia sem commit, que agora vive na branch).

---

### Task 2: Texto digitado fora do log

O SDK escreve no stderr `log: simulating text writing: "<texto>"` e `log: AX set value at (...) for pid N: "<valor>"`. Clientes MCP gravam o stderr do servidor em disco, então senhas digitadas ficam em arquivo.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (helper novo perto de `waitUntil`; uso nos três pontos em que o handler chama `performAction`)
- Test: `Tests/MCPServerTests/LogRedactionTests.swift` (novo)

**Interfaces:**
- Produces:
  - `func carriesText(_ action: PrimaryAction) -> Bool` — `true` para `.input(.type)` e `.input(.axSetValue)`.
  - `func withStderrSilenced<T>(_ body: () async -> T) async -> T` — `fflush(stderr)`, `dup(STDERR_FILENO)`, `dup2` de `/dev/null` sobre o stderr, executa `body`, `fflush`, restaura com `dup2` e fecha os descritores. Se `dup` ou `open` falhar, executa `body` sem silenciar.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct LogRedactionTests {
    @Test func test_carriesText_onlyForTypeAndSetValue() {
        #expect(carriesText(.input(action: .type(text: "s3cret"))))
        #expect(carriesText(.input(action: .axSetValue(point: .zero, value: "s3cret", pid: 1))))
        #expect(!carriesText(.input(action: .press(keyName: "Return", flags: []))))
        #expect(!carriesText(.traverseOnly))
    }

    @Test func test_withStderrSilenced_dropsWritesAndRestores() async throws {
        let path = NSTemporaryDirectory() + "stderr-\(UUID().uuidString).log"
        FileManager.default.createFile(atPath: path, contents: nil)
        let saved = dup(STDERR_FILENO)
        let file = open(path, O_WRONLY)
        dup2(file, STDERR_FILENO)
        let result = await withStderrSilenced { () -> Int in
            fputs("s3cret\n", stderr)
            return 7
        }
        fputs("visible\n", stderr)
        fflush(stderr)
        dup2(saved, STDERR_FILENO)
        close(saved)
        close(file)
        let written = try String(contentsOfFile: path, encoding: .utf8)
        #expect(result == 7)
        #expect(!written.contains("s3cret"))
        #expect(written.contains("visible"))
    }
}
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter LogRedactionTests` → `cannot find 'carriesText'`.
- [ ] **Step 3: Implementar** os dois helpers e envolver cada chamada de `performAction` do handler (caminho simples, ação primária do modo combinado e ações encadeadas) com `carriesText(action) ? await withStderrSilenced { … } : await …`. Antes da chamada silenciada, logar só `log: handler(CallTool): typing \(text.count) characters (content not logged)`.
- [ ] **Step 4: Rodar e ver passar** — `swift test --filter LogRedactionTests` → PASS.
- [ ] **Step 5: Verificação ao vivo** — num script com `MCPClient` de `scripts/test_mcp.py`, chamar `handsfree_type_and_traverse` com `text: "s3cret-PLANO"` no TextEdit e afirmar que nenhuma linha de `client._stderr_lines` contém `s3cret-PLANO`. Repetir com `handsfree_set_value_and_traverse`.
- [ ] **Step 6: Commit** — `fix: keep typed text and AX values out of the server log`.

---

### Task 3: Bloqueador de entrada em thread própria e passagem só por PID

Hoje o tap é atendido pelo run loop principal, que fica preso em `usleep` enquanto o SDK posta eventos: o Esc só é visto quando a ação termina e o sistema desativa o tap (`re-enabled CGEventTap after system disabled it` apareceu nos testes). Além disso a regra "evento com `stateID != 0` passa" nunca foi validada contra hardware; medido: eventos nossos, com qualquer fonte, trazem `eventSourceUnixProcessID == getpid()`.

**Files:**
- Modify: `Sources/MCPServer/InputGuard.swift`
- Test: `Tests/MCPServerTests/InputGuardTests.swift`

**Interfaces:**
- Produces:
  - `static func isOwnEvent(sourcePID: Int64, ownPID: Int32) -> Bool` em `InputGuard` — `sourcePID == Int64(ownPID)`. O callback passa adiante só eventos em que isso é `true`; a checagem de `eventSourceStateID` sai.
  - `private var tapRunLoop: CFRunLoop?` e `private var tapThread: Thread?` no lugar do uso de `CFRunLoopGetMain()`.

- [ ] **Step 1: Write the failing test**

```swift
@Test func test_isOwnEvent_matchesOnlyThisProcess() {
    #expect(InputGuard.isOwnEvent(sourcePID: 4242, ownPID: 4242))
    #expect(!InputGuard.isOwnEvent(sourcePID: 0, ownPID: 4242))  // hardware
    #expect(!InputGuard.isOwnEvent(sourcePID: 77, ownPID: 4242))  // another process
}
```

- [ ] **Step 2: Rodar e ver falhar** — `swift test --filter InputGuardTests`.
- [ ] **Step 3: Implementar.** `createEventTap()` cria uma `Thread` chamada `handsfree.input-guard` que: cria o tap, adiciona a fonte a `CFRunLoopGetCurrent()` em `.commonModes`, guarda o run loop em `tapRunLoop`, sinaliza um `DispatchSemaphore` e chama `CFRunLoopRun()`. `engage()` espera o semáforo (limite de 1 s) antes de montar a mensagem do overlay, para que `tapActive` continue correto. `destroyEventTap()` desativa e invalida o tap e chama `CFRunLoopStop(tapRunLoop)`; pode ser chamado de dentro do callback (caminho do Esc) sem esperar a thread terminar. O overlay continua sendo criado e removido na thread principal.
- [ ] **Step 4: Rodar e ver passar** — `swift test --filter InputGuardTests`, depois `python3 scripts/test_mcp.py` → `9/9`, e conferir no stderr do servidor que `re-enabled CGEventTap` não aparece mais durante um `type_and_traverse` de 200 caracteres.
- [ ] **Step 5: Verificação manual (precisa de pessoa no teclado).** Pedir ao usuário para rodar `python3 scripts/test_mcp.py --test type` três vezes: (a) mexendo o mouse e digitando durante a chamada → nada chega ao app; (b) apertando Esc no meio → resposta `Cancelled: user pressed Esc`; (c) sem tocar em nada → passa. Se (a) falhar, parar e relatar: a regra por PID não bloqueou hardware e o desenho precisa ser revisto.
- [ ] **Step 6: Commit** — `fix: serve the input guard tap from its own thread and pass only own events`.

---

### Task 4: `onlyVisibleElements` passa a filtrar o que está na tela

No SDK, "visível" significa "tem posição e tamanho". Medido no TextEdit: 310 → 53 linhas, mesmo tempo (0,20 s); numa página web os elementos fora da tela continuam no dump.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (`buildToolResponse`, ramo da varredura completa e lista `added` do diff), `Sources/MCPServer/Tools.swift` (descrição em `commonToolProperties`), `serverInstructions`
- Test: `Tests/MCPServerTests/ResponseFilteringTests.swift`

**Interfaces:**
- Produces: `func onScreenOnly<T: VisibleElement>(_ elements: [T]) -> [T]` — mantém `in_viewport == true` e todo elemento cujo `role` começa com `AXMenu` (barra de menus e menus abertos ficam fora de qualquer janela, mas são clicáveis).
- `buildToolResponse(_:hasDiff:)` ganha o parâmetro `onlyVisible: Bool = false`; o handler passa `options.onlyVisibleElements`.

- [ ] **Step 1: Write the failing test**

```swift
@Test func test_onScreenOnly_keepsWindowContentAndMenus() {
    let elements = [
        EnrichedElementData(role: "AXButton", text: "in", x: 10, y: 10, width: 5, height: 5, in_viewport: true),
        EnrichedElementData(role: "AXButton", text: "below", x: 10, y: 5000, width: 5, height: 5, in_viewport: false),
        EnrichedElementData(role: "AXMenuBarItem", text: "File", x: 40, y: 0, width: 30, height: 24, in_viewport: false),
        EnrichedElementData(role: "AXStaticText", text: "no frame", in_viewport: nil),
    ]
    #expect(onScreenOnly(elements).compactMap(\.text) == ["in", "File"])
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** `onScreenOnly`, aplicar em `buildToolResponse` quando `onlyVisible` for `true`, e trocar a descrição para: `"Only elements inside the app's windows, plus menus: smaller dump, same speed."`. Acrescentar a `serverInstructions` a linha: `A container lists at most 200 children and a dump at most 2000 elements: scroll to reach the rest.`
- [ ] **Step 4: Rodar e ver passar**, e atualizar `InstructionsTests` se algum `#expect` depender do texto alterado.
- [ ] **Step 5: Commit** — `fix: make onlyVisibleElements drop off-screen elements`.

---

### Task 5: Teclas pelo layout de teclado atual

O SDK mapeia `keyName` para o código físico do layout US: em ABNT2, `/` e `;` saem trocados. O SDK aceita código numérico como `keyName`, então o servidor traduz antes.

**Files:**
- Create: `Sources/MCPServer/KeyboardLayout.swift`
- Modify: `Sources/MCPServer/MCPServer.swift` (os três pontos que criam `.press(keyName:flags:)`)
- Test: `Tests/MCPServerTests/KeyboardLayoutTests.swift` (novo)

**Interfaces:**
- Produces:
  - `func keyCodeForCharacter(_ character: Character) -> CGKeyCode?` — percorre os códigos 0…127 com `UCKeyTranslate` no layout de `TISCopyCurrentKeyboardLayoutInputSource()`, sem modificadores, e devolve o primeiro que produz o caractere (comparação sem diferenciar maiúsculas). `nil` quando o layout não tem dados Unicode ou não produz o caractere sem Shift.
  - `func resolveKeyName(_ keyName: String, lookup: (Character) -> CGKeyCode? = keyCodeForCharacter) -> String` — para `keyName` de exatamente um caractere devolve `String(código)` quando `lookup` acha; em qualquer outro caso devolve `keyName` intacto.

- [ ] **Step 1: Write the failing tests**

```swift
import CoreGraphics
import Testing

@testable import handsfree_mac

struct KeyboardLayoutTests {
    @Test func test_resolveKeyName_translatesSingleCharacters() {
        #expect(resolveKeyName("/", lookup: { $0 == "/" ? 81 : nil }) == "81")
        #expect(resolveKeyName("?", lookup: { _ in nil }) == "?")
    }

    @Test func test_resolveKeyName_leavesNamedKeysAlone() {
        #expect(resolveKeyName("Return", lookup: { _ in 1 }) == "Return")
        #expect(resolveKeyName("f5", lookup: { _ in 1 }) == "f5")
    }

    @Test func test_keyCodeForCharacter_findsALetterOnTheCurrentLayout() {
        #expect(keyCodeForCharacter("a") != nil)
    }
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** os dois e trocar `.press(keyName: keyName, …)` por `.press(keyName: resolveKeyName(keyName), …)` nos três pontos. O resumo (`Pressed …`) continua mostrando o nome que o cliente mandou.
- [ ] **Step 4: Rodar e ver passar**, depois `python3 scripts/test_mcp.py --test press` → passa.
- [ ] **Step 5: Verificação ao vivo** — no TextEdit, `press_key` com `keyName: "/"` e depois com `";"`; reler a árvore e afirmar que a área de texto contém `/;`.
- [ ] **Step 6: Commit** — `fix: resolve single-character keys through the current keyboard layout`.

---

### Task 6: Abrir app pelo nome mostrado e fora de `/Applications`

O SDK só acha por nome em `/Applications`, `/System/Applications` e `/System/Applications/Utilities`. "Editor de Texto" (nome localizado) e apps em `~/Applications` falham.

**Files:**
- Create: `Sources/MCPServer/AppResolver.swift`
- Modify: `Sources/MCPServer/MCPServer.swift` (ramo `openAppTool` do handler)
- Test: `Tests/MCPServerTests/AppResolverTests.swift` (novo)

**Interfaces:**
- Produces:
  - `struct RunningAppName { let name: String; let bundleID: String }`
  - `func resolveAppIdentifier(_ identifier: String, running: [RunningAppName], searchDirs: [String], exists: (String) -> Bool) -> String` — ordem: (1) contém `/` ou termina em `.app` → intacto; (2) algum app em execução com `name` igual sem diferenciar maiúsculas → o `bundleID` dele; (3) primeiro `searchDirs[i] + "/" + identifier + ".app"` que `exists` → esse caminho; (4) intacto.
  - `let extraAppSearchDirs: [String]` = `~/Applications` expandido, `/Applications/Utilities`, `/System/Library/CoreServices`.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing

@testable import handsfree_mac

struct AppResolverTests {
    private let running = [RunningAppName(name: "Editor de Texto", bundleID: "com.apple.TextEdit")]

    @Test func test_resolve_matchesRunningAppByDisplayedName() {
        let id = resolveAppIdentifier("editor de texto", running: running, searchDirs: [], exists: { _ in false })
        #expect(id == "com.apple.TextEdit")
    }

    @Test func test_resolve_findsAppInExtraDirs() {
        let id = resolveAppIdentifier(
            "Kiri", running: [], searchDirs: ["/Users/x/Applications"], exists: { $0 == "/Users/x/Applications/Kiri.app" })
        #expect(id == "/Users/x/Applications/Kiri.app")
    }

    @Test func test_resolve_leavesPathsAndUnknownNamesAlone() {
        #expect(resolveAppIdentifier("/A/B.app", running: running, searchDirs: [], exists: { _ in true }) == "/A/B.app")
        #expect(resolveAppIdentifier("Nope", running: running, searchDirs: ["/d"], exists: { _ in false }) == "Nope")
    }
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** e, no handler, montar `running` a partir de `NSWorkspace.shared.runningApplications` (só os que têm `localizedName` e `bundleIdentifier`) e passar o resultado a `.open(identifier:)`. O resumo (`Opened …`) continua mostrando o identificador que o cliente mandou.
- [ ] **Step 4: Rodar e ver passar**, depois `python3 scripts/test_mcp.py --test open` → passa.
- [ ] **Step 5: Commit** — `fix: open apps by displayed name and from user application folders`.

---

### Task 7: Rolagem fora da janela vira erro

`scroll_and_traverse` num ponto fora de todas as janelas do app devolve `success` sem rolar nada.

**Files:**
- Modify: `Sources/MCPServer/MCPServer.swift` (ramo `scrollTool` do handler)
- Test: `Tests/MCPServerTests/ArgumentParsingTests.swift`

**Interfaces:**
- Consumes: `getAllWindowBoundsFromAPI(pid:)`, `isPointInAnyWindow(_:windows:)`.
- Produces: `func scrollPointError(_ point: CGPoint, windows: [CGRect]) -> String?` — `nil` quando `windows` está vazio (app sem janela AX: não dá para julgar) ou o ponto está em alguma; senão `"Scroll point (X,Y) is outside every window of the app. Windows: (x,y w×h), …"` com inteiros.

- [ ] **Step 1: Write the failing test**

```swift
@Test func test_scrollPointError_onlyWhenOutsideEveryWindow() {
    let windows = [CGRect(x: 0, y: 30, width: 1080, height: 960)]
    #expect(scrollPointError(CGPoint(x: 540, y: 500), windows: windows) == nil)
    #expect(scrollPointError(CGPoint(x: 540, y: 500), windows: []) == nil)
    #expect(
        scrollPointError(CGPoint(x: 549, y: -58), windows: windows)
            == "Scroll point (549,-58) is outside every window of the app. Windows: (0,30 1080×960)")
}
```

- [ ] **Step 2: Rodar e ver falhar.**
- [ ] **Step 3: Implementar** e, no ramo `scrollTool`, lançar `MCPError.invalidParams(mensagem)` quando a função devolver texto.
- [ ] **Step 4: Rodar e ver passar**, depois `python3 scripts/test_mcp.py --test scroll` → passa.
- [ ] **Step 5: Commit** — `fix: reject scroll points outside the app windows`.

---

### Task 8: Suíte ao vivo cobre as nove ferramentas e as regressões desta varredura

`scripts/test_mcp.py` confere 6 das 9 ferramentas, não toca nas três de acessibilidade e só olha `status: success` na rolagem (por isso nunca pegou o sinal invertido).

**Files:**
- Modify: `scripts/test_mcp.py`
- Create: `scripts/fixtures/long.html` (300 parágrafos, cada um com `<button onclick="document.title='CLICOU-NNN'">LINHA-NNN</button>`, `NNN` de `001` a `300`)

**Interfaces:**
- Produces (funções novas, registradas em `--test` e incluídas em `all`, exceto `browser`):
  - `test_modifiers(client, pid)` — no TextEdit: `set_value` com `"base"` na área de texto, `press_key` `a` + `["Command"]`, `type_and_traverse` `"novo"`, reler; passa se a área contém exatamente `novo`.
  - `test_ax_tools(client, pid)` — `set_value` com `"l1\nl2"` e afirma que a linha da área de texto no dump contém `"l1\nl2"` (literal, na mesma linha que `x:`); `press_ax` no botão de negrito da barra do TextEdit e afirma `status: success`.
  - `test_invalid_modifier(client, pid)` — `press_key` com `modifierFlags: ["Meta"]`; passa se a resposta contém `Unknown modifier 'Meta'`.
  - `test_browser(client)` — só com `--test browser` (abre o Safari): abre a fixture, rola `deltaY: 10` no centro da janela e exige que `LINHA-005` suba (y menor); `deltaY: -10` volta ao y original; clica em `LINHA-060` pelas coordenadas do dump (fora da tela) e exige título `CLICOU-060`; clica em `(150, 10)` e exige que `LINHA-060` não se mova; clica na última `LINHA` do dump e exige erro contendo `Could not scroll`.
- O conjunto `expected` de `test_tools_list` passa a ter os nove nomes de `allTools`.

- [ ] **Step 1:** Criar a fixture e escrever as quatro funções e o registro em `main()`.
- [ ] **Step 2:** `python3 scripts/test_mcp.py` → todos passam (`12/12` com os três testes novos).
- [ ] **Step 3:** `python3 scripts/test_mcp.py --test browser` → passa; fechar o Safari se o teste o abriu.
- [ ] **Step 4:** Reverter temporariamente o sinal em `.scroll(point:deltaY: -dy, …)` para `dy`, rodar `--test browser`, confirmar que **falha**, e desfazer a reversão. Isso prova que o teste pega a regressão.
- [ ] **Step 5: Commit** — `test: cover all nine tools and the scroll, modifier and dump regressions end to end`.

---

### Task 9: Fechamento

- [ ] **Step 1:** `make fmt && make verify` → saída 0. `python3 scripts/test_mcp.py` e `--test browser` → passam.
- [ ] **Step 2:** Atualizar `llms.txt` e `README.md` onde descrevem `onlyVisibleElements`, modificadores inválidos (agora erro) e abertura de apps por nome.
- [ ] **Step 3:** Commit `docs: describe the corrected tool behaviors` e abrir o PR `fix: audit corrections for input, logging and app targeting` com corpo em pt-BR listando as tasks e o resultado do passo manual da Task 3.
