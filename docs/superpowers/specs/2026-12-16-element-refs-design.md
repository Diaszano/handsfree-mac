# Referência a elemento e ação por acessibilidade (etapa 2)

Data: 2026-12-16. Continua `2026-12-16-own-traversal-design.md` (etapa 1, PR #22). Branch `feat/element-refs`,
empilhada sobre `feat/own-traversal`.

## Intenção

Hoje toda ação acha o alvo por coordenada e quase toda ação ativa o app, move o ponteiro e bloqueia mouse e
teclado do usuário. A etapa 1 passou a guardar cada elemento lido com um id. Esta etapa usa esse id: o agente
aponta o elemento (`ref: "e42"`) e o servidor age nele direto pela API de acessibilidade quando o elemento
aceita, sem roubar foco. Mouse e teclado sintéticos ficam como caminho de volta.

Por quê: agir sem interromper o usuário, e não errar o alvo quando o layout se moveu entre a leitura e a ação.

## Objetivos

1. O dump imprime o id de cada elemento.
2. `click`, `press_ax`, `set_value` e `set_selected` aceitam `ref` no lugar de `x`/`y`.
3. `click` com `ref` pressiona pela API de acessibilidade primeiro e só cai para o clique sintético quando a
   API devolve erro ou o elemento não declara a ação de pressionar.
4. Uma chamada que só usa a API de acessibilidade não ativa o app, não move o ponteiro e não engata o bloqueio
   de entrada.
5. O resumo diz qual caminho foi usado.

## Fora do escopo

- `ref` em `type`, `scroll`, `hover` e `drag`. Continuam por coordenada (ou, no `type`, no foco atual).
- Duplo clique e clique direito pela API: continuam sintéticos, com ou sem `ref`.
- Menu por caminho, janelas, clipboard, diagnóstico de permissão (etapa 3).
- Corrigir elementos de abas em segundo plano que aparecem como `visible` (achado da etapa 1). Com `ref` o
  agente ainda pode apontar um desses; ver "Riscos".

## O que seria fracasso

- Um clique que funcionava hoje e passa a não fazer nada sem o agente perceber.
- Uma ação executada duas vezes (pressionar pela API e depois clicar de novo).
- Uma `ref` antiga agir em outro elemento.

## Abordagens consideradas para o `click` com `ref`

1. **API primeiro, volta só em erro (escolhida pelo usuário).** Sem risco de ação dupla. Custo: apps que
   respondem "ok" sem fazer nada deixam o diff vazio; o agente repete com `synthetic: true`.
2. API primeiro, volta também quando nada muda. Cobre o "ok" falso sozinho, mas clica duas vezes quando a
   primeira ação funcionou sem mudança visível.
3. Clique sempre sintético, `ref` só acha a coordenada. Seguro, mas continua roubando foco.

## Desenho

### Id no dump

Cada linha de elemento ganha o id como último item, com `#`:

```
 [AXButton (botão)] "Abrir" x:680 y:520 w:80 h:30 visible #e42
 [AXCheckBox (caixa)] "Wi-Fi" x:10 y:20 w:30 h:14 visible checked #e7
```

Vale para o dump completo e para as linhas `+`/`-` do diff (nas `-`, o id que o elemento tinha). Nos formatos
que não são o da linha do dump:

- linha `~`: o id vem antes das mudanças, `~ [AXCheckBox] "Wi-Fi" #e7 | state: 'unchecked' -> 'checked'`;
- `visible_elements` no resumo: o id é o último item da linha.

Elemento sem id (não acontece numa leitura real) não imprime nada, então os testes que montam elementos sem id
não mudam. Hoje o id se perde no caminho: `EnrichedElementData`, `DiffElementData` e `VisibleElement` não têm
o campo, e `enrichResponseData` o descarta. Os três ganham `id`.

**Ids nunca se repetem enquanto o servidor roda.** Hoje a numeração é por app e recomeça em 1 quando o app sai
da guarda (ou quando o sistema reaproveita o PID), o que deixaria uma `ref` antiga apontar para outro elemento.
A numeração passa a ser uma só, global.

**Quanto dura uma `ref`.** Um elemento mantém o id enquanto aparecer em toda leitura do app. Ele perde o id
(e a `ref` vence) se ficar de fora de uma leitura: leitura truncada, leitura com `onlyVisibleElements` em que
ele não estava visível, ou app que recria os elementos. Nesses casos o agente recebe o erro de `ref` vencida e
lê de novo, ou usa `element`/coordenadas. Aceito.

### Parâmetro `ref`

`click`, `press_ax`, `set_value` e `set_selected` aceitam `ref` (string, ex.: `"e42"`, com ou sem `#`).
`x`/`y` deixam de ser obrigatórios no esquema das três ferramentas AX (no `click` já não eram): exige-se `ref`
ou `x` e `y`, validado no handler. Com os dois, `ref` vence. `width`/`height` são ignorados quando há `ref`.

**Alvo de uma `ref`** (decisão minha): o próprio elemento, se ele aceita a ação; senão o ancestral mais próximo
que aceita, até 2 níveis acima (um texto dentro de um botão ou de um link). Para `set_selected`, até 5 níveis
(uma célula dentro de uma linha). Isso substitui, só no caminho por `ref`, as regras de escolha por ponto do
SDK. "Aceita" = declara `AXPress` (clique, `press_ax`), tem `AXValue` gravável (`set_value`) ou `AXSelected`
gravável (`set_selected`).

A `ref` é resolvida na `ElementStore` do `pid`. Erros, todos sem agir:

- id que não está na última leitura do app: `ref e42 is not in the last read of PID N. Read the app again
  (handsfree_refresh_traversal) and use a ref from that read.`
- o app responde que o elemento não existe mais (`kAXErrorInvalidUIElement`): a mesma mensagem.

A leitura "antes" da própria chamada conta como leitura e pode trocar o conjunto guardado. Por isso a `ref` é
resolvida para o elemento **antes** de qualquer leitura da chamada.

### `click` com `ref`

Sem `doubleClick`, sem `rightClick` e sem `synthetic: true`:

1. Acha o alvo (regra acima). Se há alvo com `AXPress`: leitura "antes", depois `AXPress`.
2. Sucesso: fim. Caminho `ax-press`.
3. Sem alvo com `AXPress`, ou a API respondeu que não suporta a ação (`kAXErrorActionUnsupported`,
   `kAXErrorNotImplemented`, `kAXErrorAttributeUnsupported`): clique sintético. O ponto é o centro do quadro
   **atual** do elemento da `ref` (lido na hora, não o do dump), e daí em diante é o caminho de hoje de um
   clique por coordenada: ativar, rolar até o alvo, leitura "antes", clicar. Caminho `synthetic-click`. Sem
   quadro: erro `ref e42 has no position on screen and does not accept AXPress.`
4. Qualquer outro erro da API (em especial `kAXErrorCannotComplete`, que alguns apps devolvem depois de a ação
   já ter acontecido, como ao abrir um menu ou uma folha modal): **não** cai para o sintético. O caminho fica
   `ax-press` e o resumo avisa: `AXPress returned <erro>; it may have taken effect. Check the diff before
   retrying.` `kAXErrorInvalidUIElement` é `ref` vencida.

Com `doubleClick`, `rightClick` ou `synthetic: true`: direto para o passo 3.

`synthetic` é um parâmetro novo do `click` (boolean, opcional): força o clique sintético.

O clique por texto (`element: "Enviar"`) segue o mesmo caminho: com o id levado até o resultado da busca, o
elemento achado é tratado como se o agente tivesse passado aquela `ref`. **Decisão minha**, não discutida: muda o comportamento
de chamadas que existem hoje (passam a não roubar foco quando o elemento aceita `AXPress`). Se isso for
indesejado, a alternativa é manter `element` sempre sintético.

### `press_ax`, `set_value`, `set_selected` com `ref`

Agem no alvo da `ref` (regra acima), sem hit-test. Sem volta sintética: erro da API vira erro da chamada,
como hoje.

Por coordenada, as três mantêm a escolha de alvo do SDK, mas o servidor passa a chamar direto as funções
públicas dele (`pressAccessibilityElement`, `setAccessibilityValue`, `setAccessibilitySelected`) em vez de
`performAction`, porque `performAction` ativa o app antes de toda ação de entrada.

### Quando ativar o app e bloquear a entrada

Hoje toda ferramenta menos `refresh` ativa o app, salva e restaura foco e ponteiro, e engata o bloqueio.
Passa a ser por chamada:

| Chamada | Ativa, bloqueia, restaura |
|---|---|
| `press_ax`, `set_value`, `set_selected` (por `ref` ou coordenada) | não |
| `click` que terminou em `ax-press`, sem `text` nem `pressKey` | não |
| `click` que terminou em `ax-press`, com `text` ou `pressKey` | sim, depois do `AXPress`, antes de digitar |
| `click` que foi para `synthetic-click` | sim, como hoje |
| demais ferramentas | como hoje |

Rolar até o alvo antes do clique (`scrollIntoViewIfNeeded`) só acontece no caminho sintético.

Numa chamada que não ativou o app:

- a detecção de troca de app (`app_switch`) não roda: o app da frente é o do usuário, e hoje ela despejaria a
  árvore dele na resposta;
- as checagens de cancelamento por Esc e a espera de 200 ms ligadas ao bloqueio não rodam.

**Decisão minha:** as três ferramentas AX por coordenada também deixam de ativar o app. Elas nunca enviaram
mouse ou teclado; ativar era efeito colateral. Risco: algum app só responder a AX quando está ativo. O teste ao
vivo cobre TextEdit e Ajustes do Sistema; se falhar, volta-se a ativar só nelas.

### Resumo

O resumo de `click` ganha uma linha `method: ax-press` ou `method: synthetic-click` quando a chamada usou `ref`
ou `element` (clique por coordenada não muda). Com `ref`, a frase do resumo cita o elemento
(`Clicked #e42 [AXButton] "Abrir".`) em vez de coordenadas. Quando o caminho foi
`ax-press` e o diff veio vazio, o resumo acrescenta: `No change after AXPress. If the click had no effect,
repeat with synthetic: true.`

### Documentação

`serverInstructions`, `README.md`, `llms.txt` e `CLAUDE.md`: formato da linha com `#eN`, o parâmetro `ref`
(preferir `ref` a coordenadas), `synthetic`, a linha `method:`, e o erro de `ref` vencida.

## Riscos

- **"ok" falso**: aceito pela escolha da abordagem 1; a linha de aviso no resumo é a mitigação.
- **Elemento de aba em segundo plano**: `AXPress` nele age na aba escondida. O agente vê isso no dump como hoje
  (as cópias aparecem). Não tratado nesta etapa.
- **Ações AX sem ativar** podem não funcionar em algum app; ver acima.

## Fica com quem implementar

- Onde mora o código novo (sugestão: `Sources/MCPServer/ElementActions.swift`).
- Como o handler reordena leitura "antes", `AXPress` e decisão de bloquear, desde que a tabela acima valha.
- Normalização de `ref` (`"#e42"` e `"e42"`).
- Testes que fixam texto e esquema e precisam acompanhar: `ToolSchemaTests` (`required` de `set_value`),
  `InstructionsTests` (formato da linha), `SummaryTests`.
- Testes ao vivo: quais elementos de TextEdit, Ajustes e da página de teste do Safari usar.
