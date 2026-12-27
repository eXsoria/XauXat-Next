# Matriz de comparação de interface · XauXat original ↔ XauXat Next

O XauXat original é a fonte de verdade do produto. O Next é uma reimplementação técnica: a experiência do utilizador tem de ser indistinguível, e nenhuma funcionalidade que o original não mostre pode ser introduzida sem aprovação explícita. Esta matriz prevalece sobre [PARIDADE.md](PARIDADE.md), o [inventário](inventario.csv) e os percursos das builds 368 e 370 sempre que houver conflito.

- **Referência:** `eXsoria/XauXat`, ramo `xauxat/main`, commit `67d15d13a` (24/12/2026). A interface real é `apps/ios/Shared/Views/XauXatHomeView.swift`; as árvores `ChatListView`, `UserPicker` e `SettingsView` herdadas do SimpleX não são apresentadas.
- **Next comparado:** `main`, commit `8192259`.
- **Método:** leitura estática do código das duas aplicações, mais capturas lado a lado em simulador para as linhas marcadas com ligação. A coluna «Evidência» só passa a «validado» com capturas no mesmo simulador ou iPhone, versão de iOS, tema, tamanho de texto e estado.
- **Capturas de 25/12/2026:** dois simuladores iPhone 17 com iOS 26.3, tema claro, pt-PT, tamanho de texto predefinido, perfil de teste vazio. Original: build de simulador da CI do commit `67d15d13a`. Next: `main` (`8192259`) para «antes» e `main` com #419, #420 e #421 aplicados localmente para «depois». Em cada imagem o original está à esquerda. Ficheiros em [evidencia/2026-12-25](evidencia/2026-12-25). Ainda sem dispositivo físico, tema escuro ou conversa com mensagens. As capturas «depois» são dos primeiros commits de #419, #420 e #421 (25/12). Em #419 e #420 os commits de 26/12 acrescentaram e depois reverteram uma interface de recuperação, por isso esses ecrãs voltam a ser os das capturas; não foram tirados de novo. Em #421 os commits de 26/12 mudam balões que as capturas não mostram.
- **Imagens de 26/12/2026:** renders só do Next, gerados por testes temporários no simulador (iPhone 17, iOS 26.3), sem o original ao lado. Ficheiros em [evidencia/2026-12-26](evidencia/2026-12-26). Não são prova de paridade.

Estados: `aberto` (sem PR), `em revisão` (PR aberto), `integrado` (PR integrado, sem prova visual), `validado` (prova visual anexada), `decisão` (precisa de decisão de produto), `decidido` (decisão de produto tomada, com quem e quando), `igual` (as duas aplicações já coincidem; nada a fazer).

## 1. Funcionalidades que o original não tem

| Ecrã ou funcionalidade | Original | Next | Alteração necessária | PR | Evidência |
|---|---|---|---|---|---|
| Transferir de/para outro iPhone | Não existe na interface | Botão no primeiro ecrã e linha em Definições | Retirar os pontos de entrada, manter retoma de restauro interrompido | #419 | em revisão · simulador: [boas-vindas antes](evidencia/2026-12-25/01-boas-vindas-original-vs-next-antes.png), [depois](evidencia/2026-12-25/01-boas-vindas-original-vs-next-depois.png), [definições antes](evidencia/2026-12-25/03-definicoes-original-vs-next-antes.png), [depois](evidencia/2026-12-25/03-definicoes-original-vs-next-depois.png) |
| O meu endereço / Pedidos de contacto | Não existe na interface | Primeira linha da secção LIGAÇÃO no ecrã inicial das Definições, e atalho nas listas | Retirar os pontos de entrada, manter ligação por endereço de terceiros | #420 | em revisão · simulador: [definições antes](evidencia/2026-12-25/03-definicoes-original-vs-next-antes.png), [depois](evidencia/2026-12-25/03-definicoes-original-vs-next-depois.png); «O meu endereço» era a primeira linha da secção LIGAÇÃO do ecrã inicial das Definições, e na captura «antes» essa linha está tapada pela barra de separadores: vê-se a secção, não a linha |
| Endereço já criado em perfis de teste | n/a | Continua ativo no servidor sem ecrã | **Decisão de produto (Bernardo, 25/12/2026, em #420): sem migração, revogação automática nem ecrã de recuperação**; o Next só foi usado em testes | #420 | decidido |
| Definições → Chamadas | Não existe no ecrã inicial das definições | Linha «Chamadas» (TURN, opções) | Confirmar onde o original configura chamadas e alinhar | | decisão · visto em simulador a 25/12, no `main`: [definições antes](evidencia/2026-12-25/03-definicoes-original-vs-next-antes.png), com «Chamadas» só no Next |
| Cartão final das definições | Não existe | «Trancar o XauXat», «Código desta versão», «Condições de utilização» | Retirar ou mover para onde o original os tem | | decisão |
| Aspeto | TEMA e ÍCONE DA APLICAÇÃO | Acrescenta «Tema das conversas», «Forma das mensagens», «Fotografias de perfil» | Retirar os extras | | decisão · confirmado em simulador: [aspeto](evidencia/2026-12-25/07-aspeto-lado-a-lado.png) |
| Aspeto → ícone | Opções Escuro, Claro, Sistema; «Escuro» selecionado; texto «Escolhe um ícone escuro ou claro para o XauXat ou acompanha o aspeto do sistema.» | Terceira opção chama-se «Automático» e vem selecionada; texto diferente | Igualar nomes, seleção inicial e texto | | aberto · [aspeto](evidencia/2026-12-25/07-aspeto-lado-a-lado.png) |
| Onboarding, passo do nome | Subtítulo «Este nome não te identifica. Podes mudá-lo quando quiseres.»; sem botão «Concluído» sobre o teclado | Só «Este nome não te identifica.»; botão «Concluído»; «Continuar» mais abaixo | Igualar texto e disposição | | aberto · lido na árvore de acessibilidade |
| Onboarding, passo das notificações | «Imediatas», «Periódicas», «Desativado», com as descrições do original e texto explicativo longo | «Instantâneas», «Periódicas», «Desligadas», descrições e texto diferentes | Usar os textos do original | | aberto · lido na árvore de acessibilidade |
| Privacidade | — | «Partilha de outras apps» | Confirmar com o original e alinhar | | decisão |
| Menu «…» da conversa | Pesquisar, eliminação automática, silenciar, filtros | «Selecionar mensagens», «Voltar a ligar ao Tor», «Código desta versão» | Alinhar itens e ordem | | aberto |
| Estados «Entregue» e «Lida» | Sem texto de entregue ou lida | Mostra «Entregue» e «Lida» | Usar os textos do original | #427 | em revisão no balão · só Next: [render dos estados](evidencia/2026-12-25/09-baloes-estados-next.png); lista de conversas e «Informação da mensagem» por fazer |
| Limite de 2 h por chamada | Sem limite | Termina aos 2 h | Retirar | | aberto |
| Pré-visualização de notificações | Modos de pré-visualização | Sempre genérica | Depende da extensão de notificações real | | aberto |

## 2. Em falta no Next

| Ecrã ou funcionalidade | Original | Next | Alteração necessária | PR | Evidência |
|---|---|---|---|---|---|
| Privacidade → conversas arquivadas e PIN dos grupos arquivados | «Conversas arquivadas» e «PIN dos grupos arquivados» (`Hidden conversations`, `Hidden groups PIN` em `pt.lproj`) | As mesmas duas linhas, com os mesmos textos | Nada a fazer | | igual · leitura de código; corrige uma versão anterior desta matriz que as dava como ausentes |
| Identidades sem Plus | A linha abre o ecrã Plus | Mostra «Existentes» | Alinhar | | aberto |
| Subtítulo do perfil nas definições | Descrição curta do utilizador | Ausente | Acrescentar | | aberto |
| Separadores de data | «EEE, d MMM», mais cápsula flutuante ao deslizar | Ausentes | Implementar | #436 | em revisão, só as linhas de dia · só Next: [render](evidencia/2026-12-26/11-separadores-data-next.png); cápsula flutuante e grupos por fazer |
| Histórico | Deslizamento contínuo | Botão «Mensagens anteriores» | Carregar ao deslizar | | aberto |
| Pulso de entrega e pontos de envio | Contorno animado e três pontos | Ausentes | Implementar | | aberto |
| Ícones de estado | O código de `67d15d13a` desenha `checkmark.wide` depois de «Enviado» (`CIMetaView.swift`, `statusIcon`), cruz vermelha e aviso laranja nas falhas | Ausentes | **Decisão de produto (Ganchas, 25/12/2026): sem vistos**, só «Enviado». Diverge do código de referência; cruz e aviso com SF Symbols | #427 | decisão · só Next: [render dos estados](evidencia/2026-12-25/09-baloes-estados-next.png); por confirmar no aparelho se o original mostra o visto |
| CallKit, PushKit, chamadas em segundo plano | Completo | Ausente; chamada só em primeiro plano | CallKit e áudio em segundo plano; sem PushKit por decisão do Ganchas de 25/12 (opção B, registada em #35; a opção A, não adotada, está descrita em #433) | #428, #429, #431, #434 | em revisão · só simulador, nenhuma chamada real feita; ver #35 |
| Seletor de rota de áudio | Auricular, altifalante, Bluetooth | Só altifalante | Ver #36 | | aberto |
| Chamadas perdidas no histórico | Item de chamada | Ausente | Ver #35 | | aberto |
| Notificações com conteúdo, som, badge e abertura da conversa | Extensão com Tor e decifragem | Alerta genérico silencioso | Ver #24 | | aberto |

## 3. Conversa: divergências visuais

| Elemento | Original | Next | Alteração necessária | PR | Evidência |
|---|---|---|---|---|---|
| Cores dos balões | Recebido 38,38,38 / branco; enviado pendente 64,54,41 / 225,215,198; enviado 20,74,56 / 217,253,211 | Paleta própria, sem estado | Usar os valores e o estado do original | #421 | em revisão · só Next, tema claro: [pré-visualização](evidencia/2026-12-25/06-baloes-next-depois.png); falta conversa real lado a lado |
| Transição pendente → enviado | `easeInOut` 0,25 s | Ausente | Animar | #421 | em revisão |
| Margens do texto | Horizontal 14, topo 6, base 2 (enviado) ou 6 (recebido) | 12 horizontal, 7 vertical | Igualar | #426 | em revisão · só Next: [render do layout](evidencia/2026-12-25/08-baloes-margens-metadados-next.png); falta par com o original |
| Linha de metadados | `.caption`, cor secundária; linha própria no enviado, sobreposta no recebido | `.caption2`, numa pilha à direita | Igualar tipo e posição | #426 | em revisão · só Next: [render do layout](evidencia/2026-12-25/08-baloes-margens-metadados-next.png); falta par com o original |
| Ordem dos metadados | Estado, lápis, visto, hora | Lápis, hora, estado | Reordenar | #426 | em revisão · só Next: [render do layout](evidencia/2026-12-25/08-baloes-margens-metadados-next.png); sem visto, por decisão (ver «Ícones de estado») |
| Hora | Formato curto, dígitos proporcionais | Dígitos monoespaçados | Retirar `monospacedDigit` | #426 (balão normal), #435 (temporários e apagados) | em revisão · sem prova visual |
| Textos de estado | «Envio pendente», «A enviar para os relays», «Enviado», «A tentar enviar de novo», «A entrega falhou» | «Pendente no iPhone», «A enviar», «Aceite pelo servidor»… | Usar os textos do original | #427 | em revisão · só Next: [render dos estados](evidencia/2026-12-25/09-baloes-estados-next.png); «Envio por confirmar» não tem equivalente e fica |
| Espaço entre mensagens | 2 entre consecutivas, 10 após mudança de sentido ou mais de 60 s | 8 uniforme | Implementar a regra | #435 | em revisão · só Next: [render do agrupamento](evidencia/2026-12-26/10-agrupamento-next.png); falta conversa real lado a lado |
| Cauda | Só no último balão do grupo; nunca em fotografia ou vídeo sem legenda | Em todos | Cauda por linha | #435 | em revisão · só Next: [render do agrupamento](evidencia/2026-12-26/10-agrupamento-next.png); falta conversa real lado a lado; a exceção de fotografia e vídeo fica para a auditoria dos balões de média |
| Largura do balão | (largura − 32) × 0,84 | Margem fixa de 46 | Usar a regra de 0,84 | #435 | em revisão · só Next: [render do agrupamento](evidencia/2026-12-26/10-agrupamento-next.png); falta conversa real lado a lado; grupos por fazer |
| Botão de ir para o fim | `chevron.down`, círculo de 44, contador substitui o ícone, deslize animado | `arrow.down` em material, salto | Igualar | #437 | em revisão · sem prova visual; cor por confirmar; botão de primeira por ler por fazer |
| Reencaminhada | Ícone 14×14 e legenda em itálico numa faixa | `Label` simples | Igualar | #438 | em revisão · só Next: [claro](evidencia/2026-12-26/12-faixas-claro-next.png), [escuro](evidencia/2026-12-26/13-faixas-escuro-next.png); falta par com o original; grupos por fazer |
| Textos «encaminhado» e «você» | Strings portuguesas do original: «encaminhado», «você» | «Reencaminhada», «Tu», em toda a app | **Decisão de produto (Ganchas, 26/12/2026): ficam «Reencaminhada» e «Tu».** Divergência deliberada do texto do original | #438 | decidido |
| Citação | Faixa a toda a largura na cor de contexto; miniatura 68×68 e ícones de ficheiro e voz | Retângulo interior de raio 8 | Igualar | #438 | em revisão · só Next: [claro](evidencia/2026-12-26/12-faixas-claro-next.png), [escuro](evidencia/2026-12-26/13-faixas-escuro-next.png); falta par com o original; miniatura e ícones por fazer; no escuro a faixa não se distingue do balão, por confirmar no original |
| Menu de pressão prolongada | Reagir, Responder, Partilhar, Copiar, Guardar, Editar, Reencaminhar, Informação, Apagar, Denunciar, separador, Selecionar (só quando possível) | Mesma ordem, com Partilhar e Copiar; sem separador, «Selecionar» sempre visível, sem «Guardar» | Separador e «Selecionar» condicional; «Guardar» | #439 | em revisão · sem prova visual; corrige uma versão anterior desta linha, que dava Partilhar e Copiar como ausentes; «Guardar», «Transferir» e favoritos por fazer |

Coincidem em simulador: primeiro ecrã (com #419), lista de conversas vazia, abas e cabeçalho ([conversas](evidencia/2026-12-25/02-conversas-lado-a-lado.png)), cartão de perfil, PLANO e as quatro linhas comuns de APLICAÇÃO nas definições.

Coincidem no código, ainda sem prova visual: geometria do balão (raio 18 / 21,6, cauda 9), gesto de resposta e respetivo háptico, etiquetas de reação, contorno do compositor e folha de nova conversa.

## 4. Por auditar

Balões de fotografia, vídeo, documento e voz; barra de título e avatar da conversa; comportamento do teclado; linhas de grupo; transições entre ecrãs e abertura de conversas; onboarding passo a passo; cofres; arquivo; Free e Plus; diálogos e folhas modais.

## 5. Documentos a corrigir

| Documento | Divergência | Correção proposta |
|---|---|---|
| [PARIDADE.md](PARIDADE.md) P03 | Inclui «endereços» como parte do produto | Limitar a ligar por endereço de terceiros |
| [PARIDADE.md](PARIDADE.md) P15 | Pede exportação e restauro entre instalações Next | Limitar a ficheiros locais e recuperação após atualização |
| [ISSUES.md](ISSUES.md) #13 e #56 | Critérios referem o endereço pessoal | Rever critérios |
| [inventario.csv](inventario.csv) 242–243, 254, 285–286 | «Recriar usando a referência» para ecrãs que o original não mostra | Marcar como fora do produto |
| `ios/README.md` e cabeçalhos de ficheiros | Referência fixada na build 368 (`141caa446`) | Passar para o `xauxat/main` mais recente |
| `README.md` da raiz | Referência iOS fixada na 370 (`b69f3e3b`), diferente da desta matriz | Decidir qual prevalece e alinhar; a ligação para esta matriz já foi acrescentada |
