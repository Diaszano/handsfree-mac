# Etapa 3A — menu por caminho, apps Electron e diagnóstico de permissões

Data: 2026-12-16. Branch: `feat/menu-path`, empilhada sobre `feat/element-refs` (PR #23).

## Intenção

Dar ao servidor acesso direto a três coisas do sistema que hoje custam várias chamadas ou falham em
silêncio, para o agente errar menos:

1. Acionar um item de menu pelo caminho, sem clicar na barra de menus.
2. Ler apps Electron, que entregam a árvore de acessibilidade quase vazia até serem avisados.
3. Dizer com clareza qual permissão falta e para qual app.

Janelas e clipboard ficam para a etapa 3B (outro PR).

## Objetivos, não objetivos, anti-objetivos

- **Objetivos:** uma chamada para acionar um menu; a primeira leitura de um app Electron já traz o
  conteúdo; um erro de permissão que diz o que fazer.
- **Não objetivos:** menus de contexto (botão direito), menus de status de outros apps na barra do sistema,
  o menu Apple do sistema além do que o app expõe, abrir um menu na tela, janelas, clipboard, uma
  ferramenta de diagnóstico.
- **Anti-objetivos:** ativar o app ou tomar mouse e teclado para acionar um menu; pressionar um item
  parecido com o pedido quando o nome não bate; disparar diálogos de permissão do sistema que hoje não
  aparecem; deixar mais lenta a leitura de apps que não são Electron.

## Fatos verificados nesta máquina (macOS 26, pt-BR)

- Com o TextEdit em segundo plano, `AXMenuBar` → itens → `AXMenu` → `AXMenuItem` é legível até os
  submenus (`Editar > Buscar > Buscar…`), sem abrir nada na tela. Separadores têm título vazio.
- Um submenu pode vir vazio (`Import From Device`): o app só o monta ao abrir.
- Bruno (Electron): `AXManualAccessibility` é gravável; a janela foi de 12 para 189 elementos entre 0,7 s
  e 1,0 s depois de gravar `true`. O Finder recusa o atributo (`kAXErrorAttributeUnsupported`), sem efeito.
- Não verificado: Chrome e Edge (não estavam abertos); se `AXPress` num item de menu de app em segundo
  plano tem efeito em todos os apps (o plano testa ao vivo no TextEdit).

## Abordagens consideradas

Para o menu:

1. **Ferramenta nova com `path`** — escolhida pelo usuário. Uma chamada, erro que lista as opções.
   Custo: mais uma ferramenta na lista.
2. **`press_ax` com a `ref` do item, sem ferramenta nova** — o dump corta em 2000 elementos, submenus
   preguiçosos não aparecem e títulos se repetem entre menus; o agente segue lendo e procurando.
3. **Parâmetro `menu` no `click`** — o `click` já tem cinco formas de apontar o alvo; viraria uma
   ferramenta com dois propósitos.

Electron e permissões têm um caminho sensato cada (abaixo); `AXEnhancedUserInterface` foi descartado
para o Electron porque muda o comportamento de janelas do app.

## Desenho

### 1. `handsfree_menu_and_traverse`

Parâmetros: `pid` (obrigatório), `path` (obrigatório, lista de textos, pode ser vazia) e as opções comuns
das ferramentas de ação que não posicionam nada (`onlyVisibleElements`, `includeScreenshot`, `waitFor`,
`waitTimeout`, `delayAfterAction`, como em `press_ax`).

Comportamento:

- Lê `AXMenuBar` do app e desce um nível por item de `path`. Um item de barra ou de menu com filhos tem
  um `AXMenu` filho, cujos filhos são os itens.
- **Casamento de nomes:** primeiro título idêntico; se não houver, compara sem diferenciar maiúsculas,
  sem espaços nas pontas e tratando `…` e `...` finais como iguais ou ausentes. Mais de um candidato
  em qualquer dos dois passos (dois itens com o mesmo título, como em "Abrir Recente") é erro de
  ambiguidade, sem pressionar; o item segue alcançável por `press_ax` com a `ref` dele. Nunca casa por
  trecho.
- **Caminho termina num item sem submenu:** se `AXEnabled` é falso, erro, sem pressionar. Senão,
  `AXPress` com `axPress`/`classifyPress` da etapa 2, tratado como o `click` trata (`clickAfterPress`),
  não como o `press_ax`: sucesso → leitura depois e diff; resposta ambígua (`cannotComplete` e afins) →
  sucesso com a nota já existente (`AXPress returned … it may have taken effect. Check the diff before
  retrying.`), porque o diff mostra se aconteceu; não suportado ou elemento destruído → erro
  `Menu item 'A > B' did not accept AXPress.`
- **Caminho termina num item com submenu, ou é vazio:** não pressiona nada; devolve a lista dos itens
  daquele nível (vazio = os menus da barra). É a forma de descobrir o que existe. Nesse modo não há
  leitura da árvore nem diff, e `waitFor` é ignorado; a lista é o conteúdo do arquivo de resposta (o
  resumo a traz embutida quando é curta, pela regra de sempre: até 20 linhas e 2000 bytes).
- O servidor precisa de uma marca própria de "chamada só de acessibilidade" para o menu: hoje ela vem de
  `axRequest != nil` em `takesOverInput`, e o menu não é um `AXRequest`.
- Como as outras chamadas só de acessibilidade da etapa 2: não ativa o app, não liga o bloqueio de mouse
  e teclado, não checa cancelamento, não detecta troca de app.

Texto da lista (uma linha por item, na ordem do menu, separadores omitidos):

```
Buscar… ⌘F
Buscar e Substituir… ⌥⌘F
Usar Seleção para Buscar ⌘E disabled
Fala ▸
Ajustar à Janela ✓
```

`▸` = tem submenu; `✓` = marcado (`AXMenuItemMarkChar` não vazio); `disabled` quando `AXEnabled` é
falso; o atalho vem de `AXMenuItemCmdChar` + `AXMenuItemCmdModifiers`, omitido quando não há ou quando
usa tecla sem caractere (setas, F-keys). Ordem dos sinais: título, atalho, `▸`, `✓`, `disabled`.

Resumo:

- Pressionou: `Menu: Arquivo > Exportar como > PDF…. 3 added, 1 modified.` e as linhas normais de diff.
- Listou: `Menu: Editar > Buscar (7 items)` seguido da lista; sem diff.

Erros (a mensagem contém exatamente este texto, em inglês como os demais; o prefixo que o servidor já põe
nos erros anteriores à ação, `Error processing parameters for tool …`, pode ficar):

- `No menu item 'X' in <caminho até ali ou "the menu bar">. Available: A, B, C` (até 40 títulos, depois
  `… and N more`).
- `'X' matches more than one item in <caminho>: A, B. Use the exact title.`
- `Menu item 'A > B' is disabled.`
- `'A > B' has no items until the app opens it on screen.` (submenu vazio com caminho ainda por percorrer)
- `'A > B' has no submenu; the path continues with 'C'.`
- `The application with PID N has no menu bar.`
- `'path' must be an array of strings.`

#### Achados da implementação (mudam o desenho acima)

- **Um app em segundo plano desabilita os comandos de documento.** Sem janela-chave, o AppKit desabilita
  27 dos 46 itens do TextEdit; `AXPress` neles devolve sucesso e não faz nada. Por isso, como no `click`
  da etapa 2: a ferramenta tenta sem ativar e, só quando o caminho falha por item desabilitado com o app
  fora da frente, ativa o app (com o bloqueio de mouse e teclado, como as outras chamadas que ativam),
  espera até 2 s os comandos voltarem, pressiona e devolve a frente ao app do usuário. O resumo traz a
  nota `The item is disabled while the app is in the background, so the app was activated for this call.`
- **O menu de um app em segundo plano pode estar defasado:** `disabled` e títulos que mudam (Mostrar/
  Ocultar) só são atualizados quando o app vem para a frente. Uma lista feita em segundo plano com itens
  desabilitados leva uma nota dizendo isso.
- **O menu Apple fica fora do alcance** (não é listado nem casado): ele é do sistema e traz Desligar,
  Reiniciar e Finalizar Sessão, pressionáveis em segundo plano.

- **Electron: a espera só acontece quando a primeira leitura vem quase vazia** (até 20 elementos
  posicionados). No Bruno a primeira leitura do servidor já vem inteira (110 elementos posicionados, com ou
  sem o atributo), então esperar sempre custava 3 s por nada. O atributo continua sendo ligado.

### 2. Apps Electron

- Na primeira leitura de cada pid enquanto o servidor roda, lê `AXManualAccessibility` do elemento do
  app. Se o app não tem o atributo (todo app que não é Chromium/Electron: o Finder devolve "não
  suportado"), nada mais acontece e não há espera. Se já está `true`, idem.
- Se existe e não está ligado, grava `true` e espera a árvore: relê a cada 0,25 s até a contagem de
  elementos crescer e depois repetir o mesmo valor em duas leituras seguidas, com prazo total de 3 s de
  relógio (o tempo das próprias leituras conta). Fica a última leitura. No Bruno a árvore apareceu
  entre 0,7 s e 1,0 s; "parar quando não cresce" sozinho pararia antes disso.
- Custo, uma vez por app Electron: até 3 s a mais na primeira leitura, qualquer que seja a chamada que a
  faça. Se for uma chamada que bloqueia mouse e teclado, o bloqueio dura esses segundos a mais (o limite
  de segurança do bloqueio é 30 s).
- O conjunto de pids já tratados fica em memória, com o mesmo limite de 8 apps do `ElementStore`; regravar
  o atributo num pid esquecido é inofensivo.
- Vale para qualquer app que tenha o atributo (Chrome e Edge provavelmente; não verificado).

### 3. Permissões

- **Acessibilidade:** a mensagem passa a nomear o app que precisa da permissão:
  `Accessibility access is denied for "<App>". Grant it in System Settings > Privacy & Security >
  Accessibility, then restart <App>.` (`TraversalError.accessibilityDenied` passa a levar o nome.) O app é o primeiro ancestral do processo do servidor que é um app
  comum (`NSRunningApplication` com política `regular`); sem nenhum, o nome do processo pai direto.
- **Gravação de Tela:** antes de capturar, `CGPreflightScreenCaptureAccess()`. Se falso, não captura e o
  resumo traz, no lugar do caminho:
  `screenshot: unavailable — Screen Recording is not granted to "<App>" (System Settings > Privacy &
  Security > Screen Recording; restart "<App>" afterwards)`. Só nas chamadas que produziriam screenshot
  (`shouldCaptureScreenshot`: pedido, erro ou abertura de app). O resumo hoje só imprime `screenshot:`
  com um caminho; precisa de uma entrada nova para esse texto. Nunca chama
  `CGRequestScreenCaptureAccess` (abriria um diálogo).
- A captura roda num subprocesso para o ReplayKit não ficar preso no servidor. Não se sabe se
  `CGPreflightScreenCaptureAccess()` no processo do servidor traz o mesmo problema: quem implementa mede
  a CPU do servidor depois da chamada e, se subir, faz a checagem dentro do subprocesso.
- O pedido de Acessibilidade que já existe (`AXIsProcessTrustedWithOptions` com prompt) não muda.

## Decisões minhas (não vieram do usuário)

- Caminho vazio ou terminado em submenu lista os itens em vez de dar erro.
- A lista traz atalhos, marca de seleção e `disabled`.
- Casamento em dois passos, sem casar por trecho.
- Espera de até 3 s na primeira leitura de app que tem `AXManualAccessibility` desligado, mesmo quando
  essa leitura acontece com mouse e teclado bloqueados.
- Dois itens com o mesmo título no mesmo menu são erro, não "pressiona o primeiro".
- Resposta ambígua do app ao pressionar o item conta como sucesso com aviso, como no `click`.
- O app nomeado nas mensagens de permissão é deduzido pela cadeia de processos pais; pode errar quando o
  sistema atribui a permissão a outro processo.

## O que fica para quem implementa

- Onde o código mora (arquivo novo para o menu, como `ElementActions.swift`) e os nomes das funções.
- A forma de testar o casamento de nomes e a montagem da lista sem um app (funções puras sobre títulos).
- O teste ao vivo: TextEdit, localizando os itens pelo atalho na lista (`⌘A`), não pelo título, para não
  depender do idioma; Electron só quando o Bruno estiver instalado.
- Documentação: `serverInstructions`, `README.md`, `llms.txt`, `CLAUDE.md`, teste de contrato e de schema.
