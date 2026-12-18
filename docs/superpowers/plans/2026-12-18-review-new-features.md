# Revisão de 2026-12-18, "Features novas" — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Entregar as seis features da revisão, por ordem de valor sobre esforço:
1. anotações nas ferramentas;
2. rolar até um elemento por `ref`;
3. `handsfree_find`;
4. screenshot dentro da resposta;
5. `waitForGone`;
6. tecla por processo opcional.

**Architecture:** Cada feature é uma branch e um PR, nesta ordem. Parâmetros e ferramentas novos seguem o padrão existente: o schema em `Sources/MCPServer/Tools.swift`, a leitura de argumentos em função própria (ou no `parse<Ferramenta>` se o plano `2026-12-18-review-worth-fixing.md`, Task 5, já tiver entrado), o resumo em `buildCompactSummary`, e a documentação em `README.md`, `llms.txt`, `CLAUDE.md` e `serverInstructions`.

**Tech Stack:** Swift 5.9, SwiftPM, swift-testing, MCP swift-sdk 0.12 (`Tool.Annotations`, `Tool.Content.image`), ApplicationServices (AX), Python 3.

**Spec:** seção "Features novas" da revisão de 2026-12-18 (conversa).

## Global Constraints

- Base: `main` com os planos "corrigir primeiro" e "vale corrigir" mergeados. A Feature 2 usa a busca limitada da Task 2 de "vale corrigir"; a Feature 3 fica mais simples com o handler dividido.
- Uma branch por feature, com os nomes de cada seção. Worktree: `WORKTRUNK_WORKTREE_PATH='{{ repo_path }}/.worktrees/{{ branch | sanitize }}' wt switch --create <branch>`.
- Build depois de toda mudança em `Sources/`: `xcrun --toolchain com.apple.dt.toolchain.XcodeDefault swift build 2>&1 | tail -5`.
- Antes de cada commit: `make fmt && make verify`. Ponta a ponta: `python3 scripts/test_mcp.py`. Nunca chamar `mcp__handsfree__*` direto depois de um rebuild.
- `Tests/MCPServerTests/ToolSchemaTests.swift` lista os nomes de todas as ferramentas: atualizar quando uma ferramenta nova entrar.
- Commits em inglês, Conventional Commits, sem trailer `Co-Authored-By`. PRs com `GH_TOKEN=$(gh auth token --user Diaszano) gh pr create ...`.
- Avisar antes de rodar testes ao vivo e fechar só os apps que o teste abriu.

## Review Focus

- Nenhum parâmetro novo muda o comportamento de quem não o passa.
- Toda feature que lê texto de app respeita a regra de não logar texto do usuário (`carriesText`).
- Feature 4: imagens grandes na resposta custam muitos tokens. O padrão é desligado, e a imagem é reduzida antes de entrar na resposta.

---

### Feature 1: Anotações nas ferramentas — branch `feat/tool-annotations`

**Por quê:** nenhuma ferramenta tem anotação. Com `readOnlyHint`, o cliente pode aprovar leituras sem perguntar e rodá-las em paralelo; com `destructiveHint`, pode pedir confirmação antes de fechar uma janela.

**Files:**
- Modify: `Sources/MCPServer/Tools.swift`
- Modify: `Tests/MCPServerTests/ToolSchemaTests.swift`

| Ferramenta | Anotação |
|---|---|
| `handsfree_list_apps`, `handsfree_refresh_traversal` | `readOnlyHint: true` |
| `handsfree_clipboard` | sem `readOnlyHint` (a escrita troca o clipboard), `destructiveHint: true` |
| `handsfree_window_and_traverse` | `destructiveHint: true` (`close`) |
| `handsfree_menu_and_traverse` | `destructiveHint: true` (pode apertar "Apagar") |
| as demais | `readOnlyHint: false`, `destructiveHint: false`, `openWorldHint: false` |

- [ ] **Step 1:** Conferir em `.build/checkouts/swift-sdk/Sources/MCP/Server/Tools.swift` o nome exato do tipo e dos campos (`Tool.Annotations`) na versão 0.12.
- [ ] **Step 2:** Teste em `ToolSchemaTests`: `listAppsTool` e `refreshTool` têm `readOnlyHint == true`; `windowTool` tem `destructiveHint == true`; nenhuma outra ferramenta tem `readOnlyHint == true`.
- [ ] **Step 3:** Preencher as anotações conforme a tabela. Build, `make verify`, `scripts/test_contract.py` (o contrato confere o JSON de `tools/list`).
- [ ] **Step 4:** Commit `feat: annotate tools as read-only or destructive` e PR.

### Feature 2: Rolar até um elemento por `ref` — branch `feat/scroll-to-ref`

**Por quê:** a rolagem hoje é por roda do mouse, com uma heurística de 212 linhas (`scrollIntoViewIfNeeded`) que ativa o app. A ação de acessibilidade `AXScrollToVisible` rola exatamente até o elemento, sem ativar o app, nos apps que a suportam.

**Files:**
- Modify: `Sources/MCPServer/ElementActions.swift` (nova função)
- Modify: `Sources/MCPServer/Tools.swift` (`scrollTool` ganha `ref`)
- Modify: `Sources/MCPServer/MCPServer.swift` (handler do scroll e, no clique por coordenada, tentar antes da heurística)
- Modify: `scripts/test_mcp.py`, `README.md`, `llms.txt`, `CLAUDE.md`, `serverInstructions`

**Interfaces:**
- Produces: `func axScrollToVisible(_ element: AXUIElement) -> AXError`.
- Produces: o parâmetro `ref` em `handsfree_scroll_and_traverse`. Com ele, `x`, `y` e `deltaY` deixam de ser obrigatórios. O resumo diz `method: ax-scroll` ou, quando o app não suporta a ação, `method: wheel` (cai na rolagem atual).

- [ ] **Step 1:** Experimento antes de codar: com `scripts/ax_inspect.swift` ou um script descartável, listar `AXUIElementCopyActionNames` de um elemento fora da tela no TextEdit, no Safari (`scripts/fixtures/long.html`), no Finder e no Chrome. Registrar na descrição do PR quais apps oferecem `AXScrollToVisible`. Se nenhum dos quatro oferecer, parar aqui e anotar no plano.
- [ ] **Step 2:** Teste de unidade do parse: `ref` sem `x`/`y` é aceito; sem `ref` e sem `x`/`y` é erro com a mesma mensagem de hoje.
- [ ] **Step 3:** Implementar no scroll: com `ref`, resolver pelo `ElementStore` e chamar `axScrollToVisible`. Com `.success`, nada de roda nem de ativar o app (entra em `accessibilityOnly` de `takesOverInput`). Com `.actionUnsupported`, cair na rolagem por roda até o centro do elemento.
- [ ] **Step 4:** No clique com `ref` que cai em clique sintético fora da tela, tentar `axScrollToVisible` antes de `scrollIntoViewIfNeeded`.
- [ ] **Step 5:** Teste ao vivo em `--test browser`: rolar por `ref` até o último item de `long.html` e conferir que ele ficou visível na diff.
- [ ] **Step 6:** Docs, `make verify`, commit `feat: scroll an element into view by ref through accessibility` e PR.

### Feature 3: `handsfree_find` — branch `feat/find-tool`

**Por quê:** clientes sem acesso a arquivos (Claude Desktop, clientes web) não conseguem fazer grep no arquivo de resposta. Hoje só recebem o conteúdo inline quando o arquivo é curto (`inlineContent`).

**Files:**
- Create: `Sources/MCPServer/Find.swift`
- Create: `Tests/MCPServerTests/FindTests.swift`
- Modify: `Sources/MCPServer/Tools.swift`, `Sources/MCPServer/MCPServer.swift`, `Tests/MCPServerTests/ToolSchemaTests.swift`, docs

**Interfaces:**
- Produces: ferramenta `handsfree_find` com os parâmetros `pid` (obrigatório), `text` (opcional, parte do texto, sem diferenciar maiúsculas), `role` (opcional), `onlyVisible` (opcional, padrão `true`) e `limit` (opcional, padrão 30, máximo 200).
- Produces: `func findLines(in response: ResponseData, text: String?, role: String?, limit: Int) -> (lines: [String], total: Int)`. Cada linha usa o mesmo formato do arquivo de resposta (`formatElementLine`), com `#id`.
- Comportamento: faz uma leitura nova da árvore (como o `refresh`), sem screenshot e sem arquivo, e responde inline como `handsfree_list_apps`. Não liga o guard nem ativa o app. Anotação `readOnlyHint: true`.

- [ ] **Step 1:** Testes de `findLines`:
  - filtro só por texto;
  - filtro só por papel (`AXButton` casa com `AXButton (botão)`);
  - texto e papel juntos;
  - limite cortando a lista e devolvendo `total` maior;
  - nenhum filtro dá erro;
  - texto vazio é tratado como ausente.
- [ ] **Step 2:** Implementar `findLines` reaproveitando `rankElementMatches` para a ordem e `formatElementLine` para o formato.
- [ ] **Step 3:** Ferramenta no handler, com retorno antecipado junto de `list_apps`, mas depois do `acquire` da fila (plano "corrigir primeiro"): ela lê a árvore.
- [ ] **Step 4:** Resposta: `found: <n> of <total>`, depois as linhas. Sem nenhum resultado, uma dica: "nothing matches; try without role or with onlyVisible: false".
- [ ] **Step 5:** Teste ao vivo: TextEdit aberto, `handsfree_find` com `text: "Format"`, a resposta contém uma linha com `#e`.
- [ ] **Step 6:** Docs, `make verify`, commit `feat: add handsfree_find to search an app's elements inline` e PR.

### Feature 4: Screenshot dentro da resposta — branch `feat/inline-screenshot`

**Por quê:** os mesmos clientes sem acesso a arquivos não abrem o PNG salvo.

**Files:**
- Modify: `Sources/MCPServer/Tools.swift` (parâmetro comum em `withCommonProperties`)
- Modify: `Sources/MCPServer/MCPServer.swift` (montagem da resposta)
- Modify: `Sources/ScreenshotHelper/main.swift` (opção de largura máxima)

**Interfaces:**
- Produces: o parâmetro comum `inlineScreenshot: boolean` (padrão `false`). Quando `true`, implica `includeScreenshot: true` e a resposta ganha um segundo item de conteúdo, `.image(data: <base64 PNG>, mimeType: "image/png")`.
- Produces: `screenshot-helper ... --max-width <px>`. Para a resposta, a imagem é reduzida a no máximo 1280 px de largura; o PNG salvo em disco continua em tamanho cheio.

- [ ] **Step 1:** Conferir o nome exato do caso de imagem em `Tool.Content` no swift-sdk 0.12.
- [ ] **Step 2:** No helper, `--max-width` gera um segundo arquivo `<nome>.small.png`. Testar manualmente com uma janela de 3000 px: o arquivo pequeno tem 1280 px de largura.
- [ ] **Step 3:** Teste de unidade da regra: `inlineScreenshot: true` com `includeScreenshot: false` ainda captura (`shouldCaptureScreenshot`).
- [ ] **Step 4:** Teste ao vivo: abrir o TextEdit com `inlineScreenshot: true`; a resposta tem dois itens, o segundo do tipo `image`.
- [ ] **Step 5:** Docs (dizer o custo em tokens), `make verify`, commit `feat: return the screenshot inline on request` e PR.

### Feature 5: `waitForGone` — branch `feat/wait-for-gone`

**Por quê:** hoje só dá para esperar algo aparecer (`waitFor`). Esperar um spinner, um "Carregando…" ou um diálogo de progresso sumir obriga o agente a fazer várias leituras.

**Files:**
- Modify: `Sources/MCPServer/Wait.swift`, `Sources/MCPServer/Tools.swift` (parâmetro comum), `Sources/MCPServer/MCPServer.swift`
- Modify: `Tests/MCPServerTests/WaitTests.swift`, docs

**Interfaces:**
- Produces: o parâmetro comum `waitForGone: string`. Usa o mesmo `waitTimeout` e o mesmo orçamento do watchdog (`waitBudget`). Não pode vir junto com `waitFor` (erro `invalidParams`).
- Changes: `waitForElement(text:..., appear: Bool = true, ...)`. Com `appear: false`, termina quando nenhum elemento contém o texto.
- O resumo diz `'<texto>' disappeared` ou `timed out after Ns waiting for '<texto>' to disappear`.

- [ ] **Step 1:** Testes em `WaitTests`:
  - texto some na terceira leitura → `found` na terceira;
  - nunca some → timeout com a última leitura;
  - `waitFor` e `waitForGone` juntos → erro.
- [ ] **Step 2:** Implementar o parâmetro `appear` e ligar o argumento no handler, no mesmo ponto do `waitFor`.
- [ ] **Step 3:** Teste ao vivo: no TextEdit, abrir o painel Formatar › Fonte › Mostrar Fontes pelo menu e fechar com `waitForGone: "Fontes"`.
- [ ] **Step 4:** Docs, `make verify`, commit `feat: wait for text to disappear with waitForGone` e PR.

### Feature 6: Tecla por processo opcional — branch `feat/press-key-by-pid`

**Por quê e limite:** no experimento de 2026-12-18, atalhos postados no processo só funcionaram no Chrome (TextEdit, Ajustes e Safari ignoraram). O ganho é pequeno; por isso fica por último e só como opção explícita.

**Files:**
- Modify: `Sources/MCPServer/PidTyping.swift` (eventos de tecla com modificador)
- Modify: `Sources/MCPServer/Tools.swift` (`pressKeyTool` ganha `background`)
- Modify: `Sources/MCPServer/MCPServer.swift`, `Tests/MCPServerTests/PidTypingTests.swift`, docs

**Interfaces:**
- Produces: o parâmetro `background: boolean` (padrão `false`) em `handsfree_press_key_and_traverse`. Com `true`, a tecla vai para o processo, sem ativar o app (`method: pid-event`). Sem mudança na árvore, o resumo sugere repetir sem `background`.
- Produces: `func keyEvents(code: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) -> [CGEvent]`, com um par de eventos e as flags nos dois.

- [ ] **Step 1:** Teste de `keyEvents`: dois eventos, `keyDown` e `keyUp`, os dois com a flag de Command.
- [ ] **Step 2:** Implementar no molde de `typeText(_:toPid:)` e ligar no handler, no mesmo molde de `pidText`.
- [ ] **Step 3:** Teste ao vivo opcional, só quando o Chrome estiver instalado (o teste pula sem ele): página de teste com um campo, `Cmd+A` com `background: true` seleciona o texto.
- [ ] **Step 4:** Docs (dizer que poucos apps aceitam), `make verify`, commit `feat: press a key in a background app on request` e PR.
