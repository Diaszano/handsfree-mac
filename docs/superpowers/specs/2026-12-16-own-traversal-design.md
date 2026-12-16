# Leitura própria da árvore de acessibilidade (etapa 1 de 3)

Data: 2026-12-16. Estado: aguardando aprovação.

## Intenção

Deixar o handsfree-mac mais certeiro, mais rápido e menos intrusivo. Hoje a leitura da árvore vem do
MacosUseSDK (`traverseAccessibilityTree`), que:

- descarta a referência ao elemento (`AXUIElement`) e devolve só `role, text, x, y, w, h`. Por isso todas as
  ferramentas apontam por coordenada e o diff casa elementos por "mesmo papel a até 5 pt";
- não lê estado: o dump não diz se um checkbox está marcado, se um botão está desabilitado, qual campo tem
  foco. Valores numéricos (slider, checkbox) são descartados, porque só strings viram `text`;
- ativa o app alvo a cada leitura, inclusive em `refresh_traversal` e em cada tentativa do `waitFor`;
- faz cerca de 13 chamadas ao app por elemento, uma de cada vez (papel, descrição do papel, 5 atributos de
  texto, posição, tamanho, `AXWindows`, `AXMainWindow`, contagem de filhos, filhos).

Esta etapa troca só a leitura. As etapas seguintes (fora deste documento) usam o que ela guarda:

2. ferramentas aceitam `ref`, agem por AX primeiro e por evento sintético como fallback; o bloqueio de entrada
   só entra quando há evento sintético;
3. recursos de sistema: menu por caminho, janelas, área de transferência, diagnóstico de permissões, Electron.

## Objetivos

1. Cada elemento lido guarda sua `AXUIElement` e recebe um id (`e1`, `e2`, ...) estável entre leituras do mesmo
   app enquanto o app mantiver o mesmo elemento.
2. O dump mostra estado: `disabled`, `focused`, `selected`, `checked`/`unchecked`/`mixed`, `expanded`, e
   `value:N` para valores numéricos. Não existe `collapsed`: os apps respondem `AXExpanded = false` para quase
   todo elemento (755 de 857 numa janela do Safari), então fechado é o padrão e não se imprime.
3. Ler a árvore não ativa o app nem muda o app da frente.
4. Menos chamadas por elemento: atributos lidos em lote (`AXUIElementCopyMultipleAttributeValues`);
   `AXWindows` e `AXMainWindow` lidos só na raiz.
5. O diff casa por id primeiro e mostra mudança de estado como `~`, não só mudança de texto.

Como saber que deu certo:

- durante um `refresh_traversal` de um app em segundo plano, o app da frente não muda em nenhum momento. O
  teste atual (`scripts/test_mcp.py:399-406`) só compara antes e depois e já passa hoje, porque o handler
  restaura o app da frente; o teste novo observa o app da frente durante a chamada;
- a leitura fica mais rápida. Medir antes e depois, no mesmo app e na mesma tela, a mediana de 5 leituras em
  milissegundos (não pelo `processing_time_seconds`, que tem duas casas), em Finder, Safari e Ajustes do
  Sistema. Leitura que bate no limite de 5 s ou de 2000 elementos compara elementos por segundo. Meta: 2x em
  pelo menos um dos três; bloqueia a etapa só se algum ficar mais lento (decisão minha);
- marcar um checkbox aparece no diff como `~ ... | state: 'unchecked' -> 'checked'`;
- `make verify` e `scripts/test_contract.py` passam.

## Fora do escopo

- Qualquer mudança no schema das ferramentas. Nenhum parâmetro novo nesta etapa.
- Trocar os eventos de mouse e teclado: `performAction` do SDK continua fazendo abrir app, clique, digitação,
  tecla, rolagem e as três ações AX por ponto.
- Fazer fork do SDK ou mudar a revisão fixada no `Package.swift`.
- Tirar a leitura da thread principal (continua em `@MainActor`, como hoje).
- Limites da leitura: continuam 2000 elementos, 200 filhos por contêiner, profundidade 100, 5 s.
  Um app que não responde a nenhuma chamada dentro do limite devolve o erro
  "The application with PID N is not answering accessibility requests.", não um dump vazio.

## O que seria fracasso mesmo funcionando

- Quebrar o formato da linha do dump que os agentes já procuram com grep
  (`[Role] "text" x:N y:N w:W h:H visible`). Tokens novos entram só depois de `visible`.
- Dump maior em tokens sem informação nova: estado só é impresso quando foge do padrão (não se imprime
  `enabled`, nem `unselected`).
- Leitura mais lenta que a atual em qualquer um dos três apps de referência.

## Caminhos considerados

- **A. Leitura própria no servidor (escolhido pelo Lucas).** Um arquivo novo substitui as 424 linhas de leitura
  do SDK. Guarda referência, lê em lote, inclui estado, não ativa. Um repositório só.
- **B. Fork do SDK.** Mesmo ganho, mas dois repositórios para manter e publicar.
- **C. Remendar por cima do SDK.** Mais barato, mas não resolve velocidade nem o roubo de foco, e o id teria
  de ser recuperado por hit-test, que é o problema de hoje.

## Desenho

### Tipos próprios

`Sources/MCPServer/Traversal.swift` declara no módulo do servidor `ElementData`, `ResponseData` e `Statistics`
com os mesmos nomes e campos dos tipos do SDK. Dentro do módulo do servidor o tipo próprio tem precedência sobre
o importado, então `diffTraversals`, `TextIndex`, `enrichResponseData` e `Wait.swift` mudam pouco. Duas
consequências que entram no plano:

- o `ActionResult` do SDK carrega o `ResponseData` do SDK, e o servidor lê e escreve esses campos
  (`MCPServer.swift:853-899`, `1006-1009`, `2392`, `2414`). O servidor passa a ter um resultado próprio (leitura
  de antes, leitura de depois, erros, PID, resultado de abrir app); `buildToolResponse` e
  `mergeComposedResults` mudam de assinatura;
- nos testes que importam os dois módulos os nomes ficam ambíguos (`ResponseFilteringTests`, `DiffTests`,
  `TextIndexTests`, `WaitTests`, `BeforeStateTests`, `ComposedResultTests`). Eles deixam de importar
  `MacosUseSDK` para esses tipos e passam a montar elementos com o inicializador próprio.

`ElementData` ganha:

- `id: String?` (`e42`);
- `state: [String]` (tokens na ordem fixa: `disabled focused selected checked|unchecked|mixed expanded value:N`).

`Statistics` mantém só o que o servidor usa (`count`, `truncated`); o resto
dos contadores do SDK não é lido em lugar nenhum.

### Leitura

`traverseApp(pid:onlyVisibleElements:) throws -> ResponseData`, com o mesmo comportamento observável da leitura
do SDK, exceto pelos objetivos acima:

- BFS a partir do elemento do app, janelas primeiro; mesmos limites; mesmo filtro (papéis não interativos sem
  texto ficam fora; `onlyVisibleElements` exige posição e tamanho);
- mesmo `role` de exibição (`AXButton (botão)` quando a descrição difere do papel) e mesmo `text` (valor, título,
  descrição, `AXLabel`, `AXHelp` não vazios, unidos por espaço);
- mesma ordem de saída (y, depois x). O desempate passa a ser a ordem da BFS, que hoje é indefinida (vem de um
  `Set`);
- elementos com papel, texto e moldura idênticos continuam virando um só (fica o primeiro da BFS);
- erros iguais aos de hoje: PID inexistente e permissão de Acessibilidade negada, com as mesmas mensagens;
- por elemento: uma chamada em lote para papel, descrição do papel, os 5 textos, posição, tamanho, `AXEnabled`,
  `AXFocused`, `AXSelected`, `AXExpanded`, mais contagem e busca limitada de filhos;
- `AXUIElementSetMessagingTimeout` no elemento do app, para um app travado não segurar a leitura além do limite
  de 5 s;
- nenhuma chamada a `activate()`.

Estado: `checked`/`unchecked` só para `AXCheckBox`, `AXRadioButton` e `AXSwitch` (valor 1 ou 0). `value:N`
para qualquer outro `AXValue` numérico. `disabled` quando `AXEnabled` é falso. Os demais quando o atributo é
verdadeiro.

### Guarda de referências

`ElementStore` (um por processo do servidor) guarda, por PID, a última leitura: `id -> AXUIElement`. Ao ler de
novo o mesmo PID, um elemento igual (`CFEqual`) a um da leitura anterior mantém o id; elemento novo recebe o
próximo número. Ids não são reaproveitados dentro do mesmo PID. Só a última leitura de cada PID fica guardada,
e qualquer leitura conta (inclusive as do `waitFor` e da busca por `element`). Consequência aceita (decisão
minha): um elemento que some de uma leitura e volta na seguinte recebe id novo. Na etapa 2 isso vira "ref
vencida, leia de novo", que é o comportamento certo.

Nesta etapa a guarda é usada pelo diff (abaixo) e fica pronta para a etapa 2.

### Diff

`diffTraversals` casa primeiro por id. O que sobrar (apps que recriam elementos a cada mudança, como conteúdo
web) casa pelo algoritmo atual de papel e posição, sem mudança. Um par casado vira `modified` quando o texto
**ou o estado** mudou; a linha `~` ganha `state: 'antes' -> 'depois'` ao lado de `text:`. Um par casado por id que se moveu
mais de 5 pt também vira `modified`, com `frame: 'x:.. y:.. w:.. h:..' -> '...'`: sem isso o agente ficaria com
coordenadas velhas depois de um clique que desloca o layout (na `main` isso aparecia como `-` mais `+`). Mover
até 5 pt continua não sendo mudança. O diff de rolagem (`newlyVisible`) não muda.

### Ligação no servidor

- As quatro chamadas diretas a `traverseAccessibilityTree` (`MCPServer.swift:2030`, `2316`, `2411`, `2459`)
  passam a chamar `traverseApp`.
- As leituras que hoje acontecem dentro de `performAction` também saem de lá: a leitura final do modo composto
  (`:2384`) e as de antes e depois de toda ação, refresh e drag (`:2337`). `performAction` passa a ser chamado
  sempre com `traverseBefore` e `traverseAfter` falsos, só para abrir app e para a entrada; o handler faz as
  leituras com `traverseApp`, respeitando o `delayAfterAction` antes da leitura de depois. Erros de leitura
  continuam indo para `traversal_error` no resumo.
- O servidor já ativa o app antes de toda ação disruptiva (`activateApp`); isso não muda. `refresh_traversal`
  deixa de ativar o app e deixa de guardar e restaurar o app da frente; o `waitFor` deixa de reativar o app a
  cada 250 ms.
- O resumo também mostra estado: as linhas de `visible_elements` ganham os mesmos tokens, e `text_changes`
  lista mudanças de estado junto das de texto, dentro do limite atual de 3 (decisão minha: é o resumo que o
  agente lê, e os tokens só aparecem quando fogem do padrão).
- `findSheetBounds` sai: a moldura do `AXSheet` vem da própria leitura.
- Os parâmetros fora do schema que o handler aceita hoje (`traverseBefore`, `traverseAfter`, `showDiff`,
  `showAnimation`, `animationDuration`) saem: com a leitura no servidor eles deixam de ter efeito.
- `formatElementLine` imprime os tokens de estado depois de `visible`.
- `serverInstructions`, `README.md`, `llms.txt` e `CLAUDE.md` ganham uma linha sobre os tokens de estado.

### Decisão minha, para o Lucas conferir

O id (`e42`) **não é impresso no dump nesta etapa**; só é guardado. Motivo: nenhuma ferramenta aceita `ref`
antes da etapa 2, e um token que o agente lê e não pode usar custa tokens e convida a erro. Ele passa a ser
impresso na etapa 2, junto com o parâmetro. Isso difere do que eu disse na conversa ("dump com id e estado").

## Fica com quem implementar

- Nome e organização interna das funções de `Traversal.swift`.
- Valor do tempo limite de mensagem AX (ponto de partida: 1 s) e se ele precisa ser posto em cada elemento ou
  só no elemento do app.
- Se a busca de filhos entra no lote ou continua como contagem mais busca limitada, conforme a medição.
- Quantos PIDs a `ElementStore` mantém (ponto de partida: os 8 mais recentes).
- Testes: unidade para tokens de estado, estabilidade de id entre duas leituras, diff por id e diff de estado;
  ao vivo para "refresh não muda o app da frente".
