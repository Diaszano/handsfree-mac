# Etapa 3B — janelas e clipboard

Data: 2026-12-16. Branch: `feat/window-clipboard`, empilhada sobre `feat/menu-path` (PR #25).

## Intenção

Fechar a etapa 3: o agente passa a agir sobre janelas (trazer para a frente, mover, redimensionar,
minimizar, restaurar, fechar) e a ler e escrever o clipboard, sem simular mouse e teclado para isso.

## Objetivos, não objetivos, anti-objetivos

- **Objetivos:** uma chamada por ação de janela, pela API de acessibilidade; ler e escrever texto no
  clipboard só quando o agente pede.
- **Não objetivos:** tela cheia, zoom, Mission Control, mover entre Spaces ou monitores por nome, organizar
  várias janelas de uma vez; imagens e arquivos no clipboard; histórico de clipboard.
- **Anti-objetivos:** o conteúdo do clipboard aparecer em qualquer resposta que não seja a da leitura
  pedida, em log ou em arquivo; ler conteúdo que a origem marcou como confidencial; tomar o foco do usuário
  para mover, redimensionar, minimizar, restaurar ou fechar uma janela.

## Fatos verificados nesta máquina

Com o TextEdit em segundo plano, sobre a janela dele: gravar `AXPosition` e `AXSize` move e redimensiona;
gravar `AXMinimized` minimiza e restaura; nada disso muda o app da frente. `AXRaise` devolve sucesso mas
não traz o app para a frente: só reordena a janela dentro do app. A janela tem `AXCloseButton`.

Não verificado: apps que recusam `AXPosition`/`AXSize` (janelas de tamanho fixo), e o que cada app faz ao
fechar um documento com alterações (o TextEdit abre uma folha de "salvar?").

## Abordagens consideradas

Janelas — escolhida pelo usuário: **uma ferramenta com `action`**. Descartadas: uma ferramenta por ação
(seis entradas a mais para o mesmo resultado) e nenhuma ferramenta (`press_ax` nos botões da janela fecha e
minimiza, mas não move, não redimensiona nem traz uma janela específica para a frente).

Clipboard — escolhida pelo usuário: **uma ferramenta com `action: read | write`**. Descartada: embutir o
clipboard nas respostas das outras ferramentas (entregaria senhas copiadas sem ninguém pedir).

## Desenho

### 1. `handsfree_window_and_traverse`

Parâmetros: `pid` (obrigatório), `action` (obrigatório: `raise`, `move`, `resize`, `minimize`, `restore`,
`close`), o alvo (`ref` ou `title`, ambos opcionais), `x` e `y` (para `move`), `width` e `height` (para
`resize`) e as opções comuns das ferramentas só de acessibilidade (como em `press_ax`).

Alvo:

- `ref`: o id de qualquer linha do dump. Se o elemento não é uma janela, vale a janela que o contém
  (atributo `AXWindow` do elemento). `ref` vencida é o erro de sempre.
- `title`: título da janela, com o casamento do menu (`matchMenuTitle`: idêntico; depois sem diferenciar
  maiúsculas, espaços nas pontas e `…` final), nunca por trecho; mais de um candidato é erro que lista os
  títulos. Janela sem título aparece nas listas como `(untitled)` e só é alcançável por `ref` ou como
  janela principal.
- Nenhum dos dois: a janela principal do app (`AXMainWindow`); sem ela, a única janela; com várias e
  nenhuma principal, erro que lista os títulos.

Ações:

- `move`: grava `AXPosition` com `x`, `y` (canto superior esquerdo, no espaço de coordenadas do dump).
- `resize`: grava `AXSize` com `width`, `height`.
- `minimize` / `restore`: grava `AXMinimized` verdadeiro / falso.
- `close`: `AXPress` no `AXCloseButton` da janela. O app pode responder com uma folha de "salvar?"; ela
  aparece no diff e fica para o agente.
- `raise`: restaura se estiver minimizada, `AXRaise`, grava `AXMain` verdadeiro e ativa o app
  (`activateApp`). É a única ação que toma o foco, e o foco fica no app alvo (é o pedido): não passa pelo
  caminho "disruptivo" do handler, que devolveria a frente ao app anterior. Como não posta mouse nem
  teclado, também não liga o bloqueio nem detecta troca de app.

Todas, menos `raise`: não ativam o app, não ligam o bloqueio de mouse e teclado, não detectam troca de
app. Todas leem a árvore antes e depois e devolvem o diff.

Depois de `move` e `resize` o servidor relê o frame da janela; o resumo traz o frame real, e uma nota
quando o app não obedeceu por inteiro (tamanho mínimo, borda da tela).

Resumo (o título vem como o app o escreve):

- `Window "Sem Título": moved to (349,133).`
- `Window "Sem Título": resized to 560×482.` + `note: Asked for 200×100; the app kept 560×482.`
- `Window "Sem Título": minimized.` / `restored.` / `closed.` / `raised.`

seguido das contagens do diff.

Erros (a mensagem contém exatamente):

- `'action' must be one of: raise, move, resize, minimize, restore, close.`
- `'move' needs 'x' and 'y'.` / `'resize' needs 'width' and 'height'.`
- `No window titled 'X'. Windows: A, B` / `'X' matches more than one window: A, B. Use ref.`
- `The application with PID N has no windows.`
- `The application with PID N has N windows and no main one: A, B. Pass ref or title.`
- `Window "T" did not accept <what>: AXError N.` (`<what>`: `a new position`, `a new size`,
  `being minimized`, `being restored`, `being raised`)
- `Window "T" has no close button.` / `Window "T" did not accept being closed.` (resposta ambígua do app ao
  pressionar o botão conta como fechado, com a nota de sempre, como no menu)
- `ref eN is not inside a window.`

Falhas de ação são lançadas como erro de parâmetro (forma do menu), sem diff.

### 2. `handsfree_clipboard`

Parâmetros: `action` (obrigatório: `read` ou `write`) e `text` (obrigatório em `write`; texto vazio é
aceito e esvazia o clipboard). Sem `pid`: não toca em app nenhum.

Sai cedo no handler, ao lado de `handsfree_list_apps`: não ativa nada, não liga bloqueio, não grava arquivo
de resposta, não tira screenshot, não aceita as opções comuns. A resposta são as linhas abaixo.

- **`read`:** devolve `status: success`, `characters: N` (total, em caracteres Swift) e o texto depois de
  uma linha `text:`. Acima de
  100 000 caracteres corta e diz `truncated: showing the first 100000 of N characters`.
  - Sem texto no clipboard: `status: success`, `text: none` e `types:` com os tipos presentes (por exemplo
    `public.png`, `public.file-url`), sem o conteúdo deles.
  - Conteúdo marcado como confidencial pela origem: exatamente os dois marcadores de nspasteboard.org que
    o servidor já conhece em `Paste.swift` (`org.nspasteboard.ConcealedType` e
    `org.nspasteboard.TransientType`): não lê. Resposta: `status: error` e
    `The clipboard holds content its source marked as confidential (a password manager does this); it was not read.`
- **`write`:** substitui o clipboard pelo texto. Resposta: `status: success` e
  `Clipboard set (N characters). The previous content was replaced.` Não há restauração.
- O texto lido ou escrito nunca vai para o log do servidor (só o número de caracteres).
- Erros de parâmetro (`isError` verdadeiro): `'action' must be 'read' or 'write'.` e `'write' needs 'text'.`
- A colagem interna do servidor marca o clipboard com os dois marcadores por cerca de 1 s, até restaurar o
  conteúdo do usuário. Uma leitura nesse intervalo espera a restauração (até 1,5 s) antes de ler, para não
  responder "confidencial" sobre o texto que o próprio servidor colou.
- Uma colagem interna pendente de restauração (`Paste.swift`) já cede a vez a um conteúdo mais novo, então
  um `write` logo depois de uma colagem prevalece.

## Decisões minhas (não vieram do usuário)

- `ref` de um elemento qualquer vale a janela que o contém; sem alvo, vale a janela principal.
- `raise` deixa o foco no app alvo; as outras ações não tocam no foco.
- `close` pressiona o botão de fechar e não trata o diálogo de salvar.
- O resumo informa o frame real e avisa quando o app não obedeceu.
- A leitura recusa conteúdo marcado como confidencial, sem opção de forçar.
- Limite de 100 000 caracteres na leitura.
- Clipboard sem arquivo de resposta, para o texto não ficar em disco.

## O que fica para quem implementa

- Onde o código mora (um arquivo para janelas, o clipboard junto de `Paste.swift`) e os nomes.
- Funções puras testáveis: escolha da janela pelos títulos, validação dos parâmetros, textos do resumo e
  dos erros, decisão de confidencial a partir da lista de tipos.
- Testes ao vivo: janela do TextEdit em segundo plano (mover, redimensionar, minimizar, restaurar,
  confirmando que o app da frente não muda; `raise` traz o TextEdit para a frente); clipboard com um
  `NSPasteboard` guardado e restaurado pelo teste, para não perder o que o usuário tinha copiado.
- Documentação: `serverInstructions`, `README.md`, `llms.txt`, `CLAUDE.md`, testes de contrato e de schema.

## Achados da implementação

- **Fechar a última janela pode encerrar o app** (Calculadora): a leitura depois do `close` não tem o que
  ler. Isso é sucesso, com a nota `The app quit when its window closed.`
- **Menu de um app que acabou de sair da frente** (defeito da etapa 3A, achado pelos testes desta): o menu de
  um app em segundo plano guarda o título e o "habilitado" de quando ele esteve na frente. Logo depois de o
  servidor ativar o app e devolver a frente, um item de documento ainda lia "habilitado", e pressioná-lo não
  fazia nada e respondia sucesso. Agora o servidor lembra por 5 s quais apps ele trouxe para a frente e, nesse
  intervalo, ativa o app para pressionar. Limite: um app que o usuário deixou por conta própria não é
  conhecido do servidor. O título defasado de um app há muito em segundo plano continua virando erro que
  lista os títulos verdadeiros.
- O AppleScript do TextEdit lista uma janela já fechada enquanto o app está em segundo plano; os testes
  contam janelas pelo System Events.
