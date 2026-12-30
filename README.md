# Claude Tray

<img src="docs/icon.png" alt="Ícone do Claude Tray: um medidor em arco com a estrela do Claude" width="128" align="right">

![macOS 27.3+](https://img.shields.io/badge/macOS-27.3%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![Testes](https://img.shields.io/badge/testes-Swift%20Testing-blue)
![Licença MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-green)

App de **barra de menus para macOS** que mostra quanto o **Claude Code** está custando e limpa os arquivos que ele acumula no disco.

O ícone ✦ fica na barra de menus com o custo de hoje ao lado. Um clique abre um popover nativo com duas abas: **Uso** e **Limpeza**.

> **In English:** Claude Tray is a native macOS menu bar app that tracks how much Claude Code costs you (at API prices): today, per 5-hour plan block, per model, per project and per session, with spending goals and alerts. It also frees disk space by cleaning the transcripts, caches and worktrees Claude Code piles up in `~/.claude`, manually or on a schedule. Everything runs locally: it only reads Claude Code's own log files. Built with SwiftUI, Swift Charts and Swift Testing. The UI is in Brazilian Portuguese.

| Uso | Detalhe de um projeto | Limpeza |
|---|---|---|
| <img src="docs/uso.png" alt="Aba Uso: metas, custo de hoje, bloco de 5 h, 7 e 30 dias e gráfico diário" width="280"> | <img src="docs/detalhe.png" alt="Detalhe de um projeto: gráfico, modelos e sessões mais caras" width="280"> | <img src="docs/limpeza.png" alt="Aba Limpeza: espaço ocupado por categoria com botões para limpar" width="280"> |

<sub>Imagens geradas com dados fictícios (`ClaudeTray/PreviewData.swift`).</sub>

## Recursos

- **Custo em tempo real** do Claude Code, ao lado do ícone na barra de menus, a preço de API.
- **Bloco de 5 h** do plano Pro/Max: quando renova, quanto já gastou e o ritmo por hora.
- **Hoje, 7 e 30 dias**, com comparação ao período anterior e gráfico diário.
- **Por modelo e por projeto**, com detalhe de cada um e as **sessões mais caras** (com o comando para retomá-las).
- **Metas diária e mensal**, com cor na barra de menus, projeção do mês e notificações.
- **Limpeza** de transcrições, caches, checkpoints e worktrees, manual ou **automática**.
- **Conversas do assistente do Xcode** também entram na conta.
- **100% local**: nada sai do seu Mac. O app só lê os logs que o Claude Code já grava.

> Os valores são calculados a **preço de API**. No plano Pro/Max você não paga por token: o número serve para ver quanto do plano está sendo consumido.

## Uso

| O que mostra | Detalhe |
|---|---|
| Hoje, 7 dias, 30 dias | Custo, tokens e respostas, com a variação contra o período anterior equivalente (hoje é comparado com ontem até a mesma hora). |
| Bloco atual | O bloco de 5 h do plano Pro/Max: custo, horário em que renova, tempo restante, ritmo (US$/h) e projeção até o fim do bloco. |
| Custo por dia | Gráfico dos últimos 14 dias; passe o mouse para ver o valor do dia. |
| Modelos e projetos | Custo e participação de cada um hoje, em 7 dias ou em 30 dias (seletor acima das listas). Passe o mouse num projeto para ver os caminhos somados nele. |
| Detalhe | Clique num projeto ou modelo para ver o gráfico só dele, a divisão por modelo (ou por projeto) e as 10 sessões mais caras do período. Cada sessão tem um botão que copia `cd <pasta> && claude --resume <id>` e outro que abre a pasta no Finder. Esc volta. |

### Como os projetos são agrupados

O projeto de cada resposta é a pasta onde a sessão foi aberta. Para não espalhar o mesmo projeto em várias linhas:

- **Worktrees** (`<repo>/.claude/worktrees/*`) somam no repositório de origem.
- **Subpastas** somam no projeto pai quando o pai também tem sessões. Exemplo: `app/backend` e `app/frontend` entram em `app`. A home e as pastas logo abaixo dela (`~/Projetos`, `~/Desktop`) nunca absorvem outros projetos.
- **Symlinks** contam como a pasta real, com o nome dela. Exemplo: `~/Projetos/atalho → projeto` aparece como `projeto`.
- **Projetos "Untitled" do Xcode** (`~/Library/Developer/Xcode/UntitledProjects/*`) somam no projeto real quando uma sessão que começou neles continuou numa pasta de verdade (o projeto foi salvo com outro nome).
- **Clones do mesmo repositório** (pastas que são raiz de um repo git com o mesmo `origin`) viram uma linha só.

### Metas

Em **⋯ → Ajustes… (⌘,)** dá para definir uma meta diária e uma meta do mês do calendário, em US$ a preço de API (US$ 0,00 desliga):

- O valor ao lado do ✦ fica **laranja** a partir de 80% da meta diária e **vermelho** ao passar dela. O tooltip mostra "US$ X de US$ Y hoje".
- A aba Uso ganha um quadro **Metas** com o progresso de cada uma e a projeção do mês no ritmo atual.
- O macOS avisa **uma vez** ao chegar em 80% e outra ao chegar em 100% de cada meta, por dia ou por mês. A permissão de notificação só é pedida quando a primeira meta é salva.

### Bloco de 5 h

O limite do plano Pro/Max é contado em blocos de 5 h. Um bloco começa na **hora cheia** da primeira mensagem (uma mensagem às 10:37 abre o bloco das 10:00 às 15:00), e a primeira mensagem depois do fim abre o próximo. O app reconstrói os blocos a partir das últimas 48 h de uso. O ritmo é o custo dividido pelo tempo desde a primeira mensagem do bloco (no mínimo 10 min), e a projeção supõe que esse ritmo se mantém.

### De onde vêm os números

O app lê as transcrições em `~/.claude/projects/**/*.jsonl` (também `~/.config/claude/projects` e `$CLAUDE_CONFIG_DIR`) e as conversas do assistente de código do Xcode, em `~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/projects`. A limpeza nunca mexe na pasta do Xcode. Cada resposta do modelo traz o `usage` da API: tokens de entrada, saída, escrita de cache (5 min e 1 h) e leitura de cache.

- O app guarda o ID da sessão de cada resposta. Na primeira abertura depois dessa mudança, ele relê os logs que ainda existem para preencher as sessões antigas; respostas de logs já apagados aparecem no detalhe como "sessões antigas".
- A leitura é **incremental**: na primeira vez lê tudo (cerca de 12 s para 4,5 GB de logs); depois, só o que foi acrescentado, a cada 30 s.
- O resumo fica em `~/Library/Application Support/ClaudeNotch/ledger.plist` (plist binário, gravado a cada 5 min e ao sair). Por isso **o histórico de custo sobrevive à limpeza**: o app contabiliza os logs antes de apagá-los.
- A tabela de preços está em [`ClaudeTray/Pricing.swift`](ClaudeTray/Pricing.swift). Modelos que ainda não estão nela usam o preço do mais recente da mesma família.

## Limpeza

O Claude Code guarda muita coisa em `~/.claude`. Na prática, o que mais ocupa são as **transcrições de subagents e workflows**: uma única sessão pode passar de 1 GB.

| Categoria | Onde fica | Efeito de apagar |
|---|---|---|
| Transcrições de subagents | `projects/*/<sessão>/subagents` | Nenhum no uso normal. |
| Resultados de ferramentas | `projects/*/<sessão>/tool-results` e `workflows` | Nenhum no uso normal. |
| Histórico de sessões | `projects/*/<sessão>.jsonl` | A sessão some do `/resume`. O custo continua no app. |
| Checkpoints de arquivos | `file-history` | Perde os pontos de restauração do `/rewind`. |
| Caches e snapshots | `cache`, `paste-cache`, `shell-snapshots`, `debug`, `~/Library/Caches/claude-cli-nodejs` | Nenhum. |
| Worktrees | `<repo>/.claude/worktrees/*` | Removidos com `git worktree remove --force` e `git worktree prune`. O branch continua no repositório. |

### Limpeza automática

Em **Ajustes → Limpeza automática** dá para ligar uma limpeza **diária ou semanal** de arquivos com mais de **7 ou 30 dias**. Por padrão ela apaga transcrições de subagents, resultados de ferramentas e caches; histórico de sessões e checkpoints só entram se forem marcados. **Worktrees nunca são removidos automaticamente.** Antes de apagar, o app contabiliza os logs no histórico de custo, e o macOS avisa quanto foi liberado. A aba Limpeza mostra quando foi a última execução.

Regras de segurança:

- Só entram arquivos mais antigos que o filtro escolhido (1 hora, 1 dia, 7 dias ou 30 dias). **Nada modificado na última hora é tocado**, para não atrapalhar sessões abertas.
- Toda exclusão pede confirmação. Worktrees com alterações não commitadas aparecem com aviso, repetido no diálogo.
- Os arquivos são apagados de vez, **sem passar pelo Lixo**, porque senão o espaço não volta.
- "Limpar tudo, menos sessões" deixa de fora o histórico de sessões.

## Instalar

Requer **macOS 27.3 ou posterior** e um Mac com **Apple Silicon**.

```bash
xcodebuild -scheme ClaudeTray -configuration Release -derivedDataPath /tmp/claudetray-build build
ditto /tmp/claudetray-build/Build/Products/Release/ClaudeTray.app ~/Applications/"Claude Tray.app"
open ~/Applications/"Claude Tray.app"
```

Para abrir junto com o Mac: no popover, menu ⋯ → **Abrir ao iniciar sessão**.

O macOS decide a posição do ícone na barra de menus. Para mudar, segure ⌘ e arraste o ícone; o app lembra a posição.

> O build é assinado só localmente (sem Developer ID nem notarização). Em outro Mac, o macOS bloqueia na primeira abertura: clique com o botão direito no app → **Abrir**.

## Por dentro

| Arquivo | Papel |
|---|---|
| `ClaudeTray/ClaudeTrayApp.swift` | Ponto de entrada; o app não tem janela nem ícone no Dock (`LSUIElement`). |
| `ClaudeTray/TrayController.swift` | `NSStatusItem` + `NSPopover`; mantém o custo de hoje ao lado do ícone. |
| `ClaudeTray/TrayView.swift` | Interface do popover em SwiftUI, só com componentes do sistema. |
| `ClaudeTray/BreakdownDetailView.swift` | Detalhe de um projeto ou modelo, com as sessões mais caras. |
| `ClaudeTray/SettingsView.swift` | Janela de Ajustes: metas e limpeza automática. |
| `ClaudeTray/NotchStore.swift` | Estado observável, atualização periódica, metas, alertas e formatação em pt-BR. |
| `ClaudeTray/UsageLedger.swift` | Leitura incremental dos `.jsonl`, deduplicação por mensagem, agregação e agrupamento de projetos. |
| `ClaudeTray/UsageBlocks.swift` | Cálculo do bloco de 5 h do plano. |
| `ClaudeTray/Budget.swift` | Níveis de meta, projeção do mês e chaves dos avisos. |
| `ClaudeTray/AutoCleanup.swift` | Regras da limpeza automática. |
| `ClaudeTray/CleanupScanner.swift` | Varredura, exclusão e remoção de worktrees. |
| `ClaudeTray/Pricing.swift` | Preços por modelo e cálculo de custo. |
| `ClaudeTray/PreviewData.swift` | Dados fictícios para os previews e as imagens deste README (só em Debug). |
| `ClaudeTray/AppIcon.icon` | Ícone no formato do Icon Composer (Liquid Glass). |
| `ClaudeTrayTests/` | Testes com Swift Testing: preços, agrupamento, períodos, bloco, metas, detalhe e migração do ledger. |

Para rodar os testes: `xcodebuild test -scheme ClaudeTray -destination 'platform=macOS'`, ou ⌘U no Xcode.

O App Sandbox está **desligado**: o app precisa ler `~/.claude` e as pastas dos seus repositórios.

> A pasta de dados se chama `ClaudeNotch` porque o app começou como um painel no notch e depois virou app de barra de menus.

## Licença

[MIT](LICENSE). Claude Tray é um projeto independente, sem vínculo com a Anthropic.
