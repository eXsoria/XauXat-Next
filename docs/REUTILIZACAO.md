# O que já temos

A comparação entre a [base SimpleX Chat 7.0.2](https://github.com/simplex-chat/simplex-chat/tree/4df04bdb3ff94059734ad2da7d2766de6dba2cc7) e [xauxat/main após o PR 272](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a) abrange 696 ficheiros, com 313 adições, 358 modificações e 25 remoções. O plano toma como referência as [notas da build 368](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/docs/xauxat/TESTFLIGHT_NOTES.txt). Rever alterações posteriores apenas quando integradas. A referência de código não confirma a disponibilidade no TestFlight.

| Conjunto no destino | Novos | Modificados | Iguais à base | Leitura prática |
|---|---:|---:|---:|---|
| 241 Swift em apps/ios | 24 | 188 | 29 | A maior parte do trabalho de produto está misturada com o cliente herdado |
| 278 Haskell em src | 0 | 13 | 265 | As alterações locais são poucas em número, mas algumas controlam permissões e dados |
| 347 Kotlin em apps/multiplatform | 2 | 11 | 334 | As diferenças concentram-se no Desktop e código comum. Android com o mesmo nível de iOS é trabalho adicional |
| 142 ficheiros em scripts/ios | 134 | 0 | 8 | Boa base de cenários. Vários testes extraem trechos do código antigo e precisam de adaptação |
| 54 ficheiros em docs/xauxat | 54 | 0 | 0 | Especificações iniciais. Confrontar com a app e o código, pois há documentação histórica |

A contagem usa ficheiros presentes no destino. Os removidos não entram nas linhas da tabela. Um ficheiro novo pode depender profundamente do SimpleX. Os números não indicam percentagem de código reutilizável nem titularidade.

## O que aproveitar, adaptar e refazer

A primeira extração deve produzir componentes compiláveis fora do projeto SimpleX. Para cada candidato, verificar imports, direitos e testes de comportamento antes de o aceitar. As regras partilhadas devem ter uma única implementação de produção após a transição.

| Área | Aproveitar | Trabalho que fica |
|---|---|---|
| Marca, percurso e interação | Recursos próprios, textos revistos, temas, editor de avatar, estilo de definições, gestos e protótipos | Reconstruir navegação, lista, chat, componentes de mensagens, composição e acessibilidade sobre modelos XauXat. Confirmar origem de cada recurso |
| Regras locais | XauXatPINAttemptPolicy, XauXatGroupAccessRules, XauXatOutboundDeliveryPolicy, VoiceRecordingInteraction | Compilar isoladamente, extrair dependências e testar. Portar regras comuns para Rust com os mesmos casos de referência |
| UI iOS nova mas acoplada | XauXatHomeView, VaultPINView, ConversationAccess, suporte e estilos | Separar vistas de ChatModel e das chamadas api*. O ecrã principal tem cerca de 4 400 linhas e controla também perfis, operadores e cofres |
| Tor e recuperação | EmbeddedTorManager, NSEEmbeddedTorManager, estados de XauXatConnectionRecoveryManager, casos de mudança de rede | Adaptar a ligação ao novo motor. Refazer subscrições, fila persistente, confirmações, deduplicação, retomada e coordenação das extensões. Adaptar o transporte no Android |
| Voz, expressões e multimédia | XauXatRealtimeAudioDevice, XauXatLLVCCapture, editor, biblioteca de expressões, controlos, sons e modelos próprios com licença revista | Refazer a ponte WebRTC, sinalização, integração CallKit, permissões e envio XFTP. Distinguir áudio de chamadas, voz gravada e recuperação de rascunhos |
| Cofres e conteúdo privado | Fluxos, regras, formatos de dados, testes de PIN e exemplos sintéticos de conteúdo antigo | Novo motor implementa permissões em envio, receção e reencaminhamento. Preservar campos sharedVault e membersCanSend, formato xauxat.image e envelopes por código. Não substituir conteúdo protegido por texto aberto |
| Motor SimpleX | Especificações públicas, comportamento observável e resultados de testes com perfis de laboratório | Implementar em Rust cliente SMP, agente de ligações, gestão de sessões, protocolo de chat, XFTP e NTF. Integrar bibliotecas criptográficas mantidas e auditadas, sem criar novas primitivas |
| Armazenamento | Políticas de backup, requisitos de isolamento e exemplos sintéticos | Estrutura nova para chat, agente, ficheiros cifrados e chaves. Apenas perfis Next, com transações, atualização de esquema e portabilidade. Avaliar SQLCipher sem importar a base antiga |
| Plus e publicação | Identidade da app, grupos de acesso, Keychain, produtos, fluxos StoreKit, verificações de release e materiais de teste | Isolar compras das vistas antigas, substituir as etapas de compilação Haskell, verificar restauro e expiração. Na referência, includedInBuild está ativo. Não presumir compras reais nem alterar preços |
| Qualidade | Testes de gestos, Tor, gravação, chamadas, imagens, permissões, pastas e matriz iOS | Converter testes que procuram texto Swift em testes de entradas, eventos e resultados. Executar no cliente antigo e no novo com perfis distintos |

**Evidência direta:** [ecrã principal](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift), [preferências de grupo](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Types/Preferences.hs), [receção de convites](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Library/Subscriber.hs#L800), [formato de imagem](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/SimpleXChat/ChatTypes.swift#L5143), [configuração Plus](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/SimpleXChat/AppGroup.swift#L17).



## Inventário

[Abrir os 696 ficheiros no GitHub](inventario.csv) · [Mapa das issues](ISSUES.md)

Classificação preliminar por caminho e estado do ficheiro. A ligação das remoções aponta para a versão SimpleX. Para reproduzir, executar no repositório original a comparação abaixo e contar ficheiros presentes no destino por pasta e extensão.

    git diff --no-renames --name-status 4df04bdb3ff94059734ad2da7d2766de6dba2cc7 141caa446145ad76b45135fc78409b5c1901362a

O relatório é uma comparação estática, sem auditoria integral de direitos e dependências. Registar o resultado da extração na issue correspondente.
