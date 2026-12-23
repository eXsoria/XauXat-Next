# Convite e conversa individual

P04 e P05. O motor suporta um convite completo com uma fila de mensagens SMP v4, agente v8 e sessão híbrida v3. A aplicação fornece uma lista local de operadores autorizados. São obrigatórios o endereço onion, a porta e a impressão digital correspondentes. Sem resolução de links curtos.

1. Criar uma fila de receção nova e protegida. Usar `Invite::create` e partilhar o link por um canal privado. O link dá acesso ao convite.
2. Quem recebe o link cria a sua fila e usa `Joining::start`. Proteger a fila de destino com SKEY antes de remeter a primeira confirmação por relay. Manter a resposta cifrada enquanto a entrega não estiver confirmada.
3. Quem criou o convite usa `Invite::receive` após autenticar o pacote exterior. Mostrar o nome declarado e pedir aceitação. Depois de proteger a fila de resposta, `Accepted::confirm` cria a segunda confirmação. A outra parte usa `Joining::finish`. O nome por si só não autentica a identidade da pessoa.
4. Cada confirmação é a mensagem 1 na respetiva direção. Guardar a referência de cada texto para conferir os recibos. Gravar em conjunto sessão, histórico e pendentes antes de reconhecer a receção no servidor. Usar cópias de trabalho que se possam descartar perante falhas. Nunca reencriptar um reenvio já preparado.

Os envelopes devolvidos ainda precisam da camada ClientMsg, do transporte e da política Tor. Os testes cobrem dois motores no mesmo processo, em memória e com ficheiros cifrados que voltam a ser abertos após cada etapa. Faltam a integração com o iOS e a interoperabilidade externa.

Referência fixada em [SimpleX Agent](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent.hs#L4420-L4484) e [representação dos envelopes](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs#L896-L966). Implementação em Rust sem incorporar código do cliente oficial.

## Retoma do emparelhamento

Usar `contact::durable::Thread` para persistir o convite, a sessão e até 2048 bytes de credenciais das filas na mesma operação. O adaptador é responsável pelo formato das credenciais, pela correspondência das filas à conversa e por validar o operador antes de cada ligação. Ler as credenciais atuais com `credentials` e manter os bytes temporários protegidos em memória. Uma confirmação repetida conserva as credenciais mais recentes.

1. Criar com `Thread::invite` e só depois partilhar o link devolvido por `phase` em `Inviting`. No destinatário usar `Thread::join` com as credenciais de ambas as filas antes do SKEY. A fase `Joining` conserva o destino para retoma.
2. Em ambas as pontas, após autenticar a caixa exterior, passar a confirmação e as credenciais atualizadas a `receive_confirmation`. Só reconhecer no servidor após sucesso. O resultado falso identifica uma confirmação repetida. Se a primeira confirmação estiver autenticada mas a fila ou o perfil forem incompatíveis, o convite fica gasto na fase terminal `Invalidated`.
3. Na fase `Consent`, obter aceitação explícita, guardar a chave do remetente com `set_credentials` antes de enviar SKEY e chamar `confirm` depois do OK do destino. Uma interrupção exige recuperar a mesma chave e conferir o resultado da operação antes de retomar. Nunca gerar outra chave para repetir o pedido.
4. Dar prioridade a `pending_confirmation` mesmo em `Active`. Reenviar os mesmos bytes de agente com nova caixa exterior. Após o OK do destino, usar `confirmation_accepted` com os bytes exatos. Uma resposta autenticada que chegue primeiro também retira a confirmação pendente. Um OK posterior devolve `Stale`.
5. Em caso de gravação incerta, reabrir com `Thread::reopen` e conferir fase, credenciais e pendentes antes de repetir. O ficheiro aceita contactos já estabelecidos no formato XDC1. A primeira alteração guarda o formato XDP1.

## Cancelamento antes do emparelhamento

O estado terminal de cancelamento substitui o estado de emparelhamento na gravação autenticada. Até à confirmação da remoção conserva apenas a identificação do operador, o identificador do destinatário e a chave de assinatura necessária ao comando SMP `DEL`. Não conserva chaves de leitura, o pedido ou os dados do perfil. O cliente só descarta o material de remoção depois de receber um `OK` com a correlação e a fila esperadas. Uma falha ao gravar exige consultar de novo o estado persistido. O cancelamento não elimina a fila criada pela outra pessoa.

Quando a pessoa que leu o convite cancela o pedido, a mesma transação apaga a indicação de perfil privado ou o resumo da fotografia partilhada. Ao reabrir, a remoção da fila de resposta pode continuar pendente sem voltar a publicar o perfil. O ensaio `cancel_profile_join` em [test_direct.py](../../lab/mobile/test_direct.py) cobre os dois perfis e verifica que a fila da pessoa que criou o convite permanece intacta.

## Remoção local do contacto · #13 e #18

Na [seleção da lista da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1893-L1912), apagar a partir de Contactos ou remover uma ligação inativa usa `.full(notify: false)`. A [operação original](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L1304-L1337) elimina o contacto sem enviar aviso ao par nesse modo. A [implementação independente](DIRECT.md#apagar-o-contacto) mantém a remoção da fila de receção separada da escrita local.

O motor espera pelo envio ou revogação em curso e compara a revisão autenticada selecionada sob o mesmo bloqueio que protege as receções. Uma entrega já gravada invalida o consentimento anterior. Um pedido pendente de subscrição não impede o compromisso local e uma resposta tardia não pode repor a sessão. O motor descarta o histórico nos dois sentidos, o perfil, as referências de entrega, os pacotes, as chaves de sessão e as preferências numa só substituição do ficheiro. O contacto apagado não volta a enviar. Uma tentativa anterior pode já ter sido recebida.

A marca terminal `R` em `XDP1` distingue um contacto apagado de um convite cancelado (`Z`). Nenhuma das duas marcas identifica a pessoa. A única credencial que pode restar em `R` é o registo cifrado `XQD1` de 92 bytes para remover a própria fila. Um contacto já bloqueado conserva a sua credencial de remoção sem a substituir por outra. Depois de um `OK` correlacionado para `DEL`, ou de uma desistência local explícita com `forget_contact`, a marca `R` persiste sem credencial. A desistência não está disponível para `Z`. Clientes antigos devem preservar e recusar ficheiros com marcas desconhecidas. Não se garante limpeza física de versões anteriores no armazenamento.

Os testes `delete_contact_tests` e `direct::abi::tests::delete_contact` verificam o conteúdo exato do registo terminal, os limites de mensagens e repetição, o isolamento entre confirmações, falhas de gravação e a disputa entre dois pedidos. No Windows, uma prova adicional força um resultado incerto ao apagar e ao desistir e verifica a versão confirmada após reabertura.

## Retoma após o emparelhamento

`contact::durable::Thread` guarda uma conversa estabelecida numa pasta exclusiva com uma chave própria do Keychain. O estado da sessão, as referências, o histórico, os identificadores de pacotes processados e os envelopes cifrados pendentes são autenticados e publicados na mesma substituição atómica. Cada sentido admite até 1024 linhas e 1 MiB de texto. A sessão, a confirmação, a foto, até oito pacotes pendentes, referências de envio e 16 384 marcadores de repetição têm um orçamento separado do texto. Se a fila de recibos encher, escoar a saída antes de retomar a receção.

- `enqueue` guarda texto local. `next_packet` prepara uma vez e volta a fornecer os mesmos bytes após reinício. O adaptador SMP aplica a caixa exterior com nonce novo a cada tentativa.
- `accepted` exige o pacote original e o OK correlacionado do destino. Apenas um recibo autenticado para a referência completa indica entrega.
- `receive` permite ACK do servidor apenas em caso de sucesso. Um duplicado já gravado devolve falso. Uma falha de escrita obriga a manter a mensagem no servidor e a reabrir em caso de resultado incerto.

Nunca restaurar uma cópia antiga da sessão. Excluir a pasta de backups.

## Respostas a mensagens de texto · P04 e P05

A referência de `x.msg.new` inclui identificador, direção do ponto de vista do remetente e data UTC. A data é a da criação local ou primeira receção. Para um alvo antigo sem data conhecida, o campo obrigatório no fio leva a hora da citação. A data do alvo antigo no histórico continua ausente.

O motor confirma o texto selecionado antes de publicar uma resposta. Prepara as mensagens que já estavam na fila pela ordem de criação e inclui o pacote da resposta na mesma gravação. Se os oito lugares não chegarem ou se o corpo completo exceder 13 380 bytes, a operação falha sem confirmar uma nova linha. Esperar que a fila escoe ou reduzir o texto. Não reenviar uma versão alterada da citação.

O bloco Q1 guarda horas de chegada, identificadores, direções e resumos locais de comparação, até 159 750 bytes por conversa. Apenas uma versão local que corresponda a uma mensagem anterior na conversa pode ser exibida como citação. O texto citado no pacote recebido nunca substitui o histórico. A data de chegada não muda na repetição do pacote. A leitura de sessões anteriores sem Q1 mantém-se. Para reabrir após uma gravação com Q1, usar um motor compatível.

Os testes `contact::durable::reply_tests` verificam enfileiramento, reinício, edição posterior, proteção, ausência de uma versão, autoria e repetição. O laboratório misto compara os dois sentidos com os identificadores persistidos pela CLI.

## Reações em conversas individuais · P04 e P05

A [#19](https://github.com/eXsoria/XauXat-Next/issues/19) usa uma implementação própria de `x.msg.react`. As referências de comportamento foram `Protocol.hs`, `Types/Preferences.hs`, `Library/Commands.hs` e `Library/Subscriber.hs` da revisão `b69f3e3b` do XauXat. Cada pessoa pode escolher até três símbolos diferentes por mensagem entre 👍 👎 😀 😂 😢 ❤️ 🚀 ✅. O coração é enviado como U+2764 e exibido com U+FE0F. A opção local predefinida é `yes`. O contacto pode desativar novas alterações através de `preferences.reactions.allow` no perfil inicial ou em `x.info`. A ausência desta preferência equivale a `yes`, incluindo nas sessões antigas que descartavam o perfil.

Cada ação tem um identificador de evento e indica o identificador da mensagem alvo. O motor recusa alterações locais em alvos ambíguos, conteúdo protegido, mensagens próprias ainda sem aceitação, edições pendentes ou reações por enviar na mesma linha. A fila de oito pacotes, o estado da sessão e as escolhas dos dois autores são gravados juntos. Após reabertura, `next_packet` recupera o mesmo pacote. A receção de uma reação dispensa recibo e preserva o texto, a direção e a ordem das mensagens. Um pacote fora de sequência exige nova tentativa depois de receber o anterior.

O bloco cifrado opcional `R1` reserva até 239 880 bytes. Guarda as escolhas nas duas direções, até 256 alvos de reações recebidas antes do texto e os últimos 4096 pares de resumo de pacote e identificador de evento. Um alvo antecipado só pode ser associado a texto recebido. Quando a lista de antecipados está cheia, outros alvos desconhecidos são ignorados. A deteção de eventos repetidos em novos envelopes limita-se à janela de 4096 pacotes de reação. O marcador `N1` acrescenta dois bytes quando as reações estão desativadas. A leitura de sessões antigas mantém-se. Para reabrir ficheiros com estes campos ou pacotes de reação pendentes, usar uma versão compatível.

Como na 370, `reaction` exige um objeto com `type` textual. Uma modalidade desconhecida ou um valor de emoji que a referência classifica como `MRUnknown` avança a sessão e fica registado para detetar repetições, sem alterar as escolhas dos autores. As propriedades adicionais de `x.msg.react` são ignoradas. Os identificadores de evento e alvo e o booleano `add` continuam obrigatórios.

Os testes `contact::durable::reaction_tests` e `direct_reactions_commit_once_with_packets_and_recover_after_failed_writes` usam contactos sintéticos. Cobrem falhas de escrita, recuperação, limites, preferências e repetição. O [laboratório misto](../../lab/interop/README.md) verifica os estados na CLI e no Next.

## Preferências negociadas por contacto

O [motor](src/contact/durable/preferences.rs) segue os [valores de origem da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types/Preferences.hs#L517-L528), a [negociação em cada sentido](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types/Preferences.hs#L1120-L1125) e a [publicação por perfil completo](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L4009-L4022). As escolhas aplicam-se apenas à conversa direta aberta.

| Função | Origem na 370 | Alcance no Next |
|---|---|---|
| Reações | `yes` | `yes` exige reciprocidade. `always` concede ao outro mesmo quando ele escolheu `no`. A receção e o envio verificam o respetivo sentido. |
| Mensagens temporárias | `yes`, sem duração | A escolha por contacto limita os novos envios e uma recusa local impede novas receções temporárias. A duração permanece individual por mensagem. |
| Voz | `yes` | O motor verifica a permissão [antes do envio](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L4735) e ao gravá-lo. Na [receção](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L1923) descarta notas recusadas, mesmo em trânsito. As notas antigas permanecem acessíveis. |
| Chamadas | `yes` | O motor valida a permissão de iniciar ou receber um [convite de áudio](DIRECT.md#sinalização-de-áudio--35). Revogar a autorização termina a negociação no próprio contacto. |
| Eliminação definitiva | `no` | A preferência `fullDelete` determina se o pedido de eliminação do autor remove a mensagem ou a marca. Cada dispositivo aplica a autorização conhecida quando processa o pedido. |

O perfil geral ainda não permite substituir estes valores de origem. O registo cifrado de uma sessão guarda quatro bytes em `J1` se só substituir reações ou temporários e sete em `J2` se também configurar voz, chamadas ou eliminação. O valor remoto de reações usa `N1` para `no`, `N2` para `always` e nenhum marcador para `yes`. Os três campos remotos adicionais ocupam cinco bytes em `B1` quando diferem dos valores de origem. Registos anteriores mantêm os valores conhecidos até à próxima atualização. Uma mudança do nome ou fotografia preserva as autorizações do contacto. Limpar a conversa preserva as escolhas. Bloquear descarta os dados de publicação.

Os [testes da ABI](src/direct/abi/tests/preferences.rs) usam sessões sintéticas. Cobrem alterações recusadas em incógnito, falha de gravação, retoma, escolhas assimétricas, reposição, mudança de fotografia e nome e preservação de prazos anteriores. O cenário `feature_overrides_block_voice_and_require_an_exact_full_delete_confirmation` verifica também uma nota em trânsito, compatibilidade com pedidos antigos, a confirmação do modo de eliminação e o cancelamento de texto em direto.

## Eliminar para mim · P04 e P05

A operação `erase` exige o identificador, o sentido e o texto exato da linha selecionada. Elimina o texto, as versões anteriores, a hora e as reações locais na mesma gravação. As respostas perdem a prévia da citação e mantêm o seu próprio texto. A interface tem de voltar a consultar o histórico, a pesquisa e os contadores. Um erro de gravação não autoriza ocultar a linha como eliminada.

Uma mensagem ainda na fila, sem tentativa de envio, pode ser retirada antes de qualquer tráfego. Uma que já tenha um pacote em trânsito, edição ou reação própria pendente aguarda confirmação. Um envio aceite pode ser apagado antes do recibo. O registo cifrado conserva identificadores, referências de envio e marcas de repetição para reconhecer recibos tardios e evitar repor o texto. Por isso, apagar uma linha liberta espaço para texto, mas pode não libertar um identificador dos limites do histórico. Esta operação não promete limpeza física de cópias antigas do armazenamento nem altera mensagens no dispositivo de outra pessoa.

Referência funcional da 370 em [CIDMInternal](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L837-L853). Implementação independente. A marcação para todos e a eliminação negociada são operações distintas.

## Limpar a conversa · #18 e #13

Implementação independente da ação da [ficha da conversa na 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift#L691-L713). A [lista da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L839-L903) pede o PIN, volta a verificar o titular e só atualiza a vista após sucesso. O [contrato da ABI](DIRECT.md#limpar-a-conversa) separa a confirmação pelo cliente da comparação do conteúdo no motor.

`clear_history` substitui uma única vez o ficheiro cifrado. Descarta os corpos das mensagens nas duas direções, incluindo as marcadas, o histórico de edições, as citações, as datas e as reações. Mantém o perfil e o estado do contacto. Conserva os pacotes de controlo, os recibos pendentes e os registos de repetição nas ligações ativas. Não cria um pedido de eliminação nem garante limpeza física de versões anteriores no armazenamento. Numa ligação bloqueada, sem sessão de transporte, pode também limpar texto de resultado incerto. A credencial para revogar a fila permanece disponível.

O bloco opcional `H1` no registo ativo conserva até 16 384 identificadores por sentido e 16 384 referências exatas de recibos. Ocupa no máximo 1 179 656 bytes adicionais e só é escrito quando necessário. Assim as linhas apagadas libertam espaço para novas mensagens sem permitir que uma repetição noutro pacote restaure o texto. Um recibo tardio só é consumido se a sequência e o resumo corresponderem. Se um sentido já não couber nesse bloco, as referências desse sentido ficam nas tabelas de entrega. A operação continua a libertar os bytes dos textos, os lugares das mensagens nunca enviadas e os lugares do outro sentido quando possível. Os limites de repetição da sessão continuam em vigor. Versões anteriores sem suporte a `H1` devem preservar o ficheiro e recusar a abertura.

## Apagar a conversa ativa · #18 e #13

Na [lista da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1904-L1912), apagar uma conversa ativa escolhe o modo `.messages`. A [operação original](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L1328-L1331) mantém o contacto e a [gravação de novo conteúdo](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Store/Messages.hs#L411-L415) repõe a conversa. A implementação independente usa a operação [`delete_chat`](DIRECT.md#apagar-a-conversa) e aplica as garantias de entrega e repetição de `clear_history`. A eliminação do contacto e os destinos bloqueados ficam fora desta ação.

O marcador opcional `V1` ocupa dois bytes no estado ativo e pode preceder o arquivo `H1` ou existir sozinho. Ficheiros anteriores sem esse marcador continuam visíveis e mantêm o formato anterior até à remoção explícita da conversa. Motores antigos devem preservar um ficheiro com extensões desconhecidas e recusar a abertura. A primeira gravação com uma nova mensagem elimina o marcador na mesma transação. Não há ficheiro auxiliar nem estado de visibilidade dependente de o utilizador ter aberto a lista.

Os testes `delete_chat_tests` e `direct::abi::tests::delete_chat` incluem uma conversa que volta a ficar vazia durante o pedido de PIN. O motor deteta a alteração pela revisão do registo autenticado. No Windows, o teste `indeterminate_publication_requires_a_reread_and_never_uses_the_staged_marker` impede a substituição do ficheiro atual depois de o motor preparar a nova versão. Confirma o resultado -6 e verifica que a reabertura ignora a marca temporária e recusa a seleção anterior.

## Marcar como eliminada para todos · P04 e P05

A política inicial da [370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types/Preferences.hs#L520) mantém o texto disponível por decisão explícita. O pedido direto [`x.msg.del`](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L845-L854) identifica a mensagem partilhada pelo autor. Para retirar texto normal é preciso selecionar uma mensagem própria aceite, durante as primeiras 24 horas, com o texto esperado e sem ação pendente. O motor compara o modo confirmado com a permissão atual. Se houver autorização de eliminação definitiva, descarta a linha local, versões e referências a conteúdo. Caso contrário guarda a marca. A mesma transação grava o pacote para retoma após falha de ligação.

Como na [receção da referência](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L2055-L2076), um pedido do contacto só pode marcar ou remover mensagens desse contacto. Comparam-se os segundos das duas entregas SMP com o limite de 78 horas. Um pedido com tempo desconhecido, anterior ao texto, fora do prazo ou sem alvo não se aplica. Registos anteriores podem ter apenas o instante local de receção. A repetição de um pedido sem alvo não o faz passar a valer no futuro. A marca bloqueia respostas, reações e edições. As linhas de conversa e as citações deixam de expor texto e versões anteriores. Se a mensagem contiver conteúdo protegido, `reveal` não disponibiliza o corpo.

Os testes `deletions`, `retract_and_reveal` e `lab/mobile/test_direct.py` cobrem as duas cópias, erros de gravação e retoma. A moderação de grupos segue as regras próprias do grupo.

## Edições de texto · P04 e P05

A operação `edit` usa o identificador original, o texto que estava à vista no início da edição e o novo texto. Só admite mensagens próprias aceites pelo servidor, dentro das primeiras 24 horas desde a criação registada pelo motor. As linhas de versões anteriores à gravação da data continuam legíveis sem receber uma janela artificial de edição. Um `x.msg.update` enviado guarda a alteração e o pacote pendente numa única operação. Uma correção recebida afeta apenas a direção recebida. Os recibos tardios do original preservam a correção.

O formato E1 reserva até 303 616 bytes adicionais por conversa para datas, indicadores e versões anteriores. Pode conservar até 16 textos anteriores por linha. Quando uma linha ultrapassa esse número, perde a versão anterior mais antiga. Ao atingir o limite conjunto, a linha que ocupa mais espaço em versões anteriores perde a mais antiga até caber. A vista deve indicar que o histórico é parcial. A redução preserva o texto atual, a fila e os marcadores de repetição. O aumento do índice de datas mantém os 248 316 bytes anteriores para versões e comprimentos.

O teste `long_edits_still_allow_a_following_message_after_restart` reproduz 73 edições de uma linha de 12 000 bytes. Verifica a última versão, a reabertura, a repetição do pacote inicial e a mensagem seguinte com recibo. A matriz mista compara o identificador antes e depois de uma correção na CLI. O motor antigo não interpreta o novo bloco E1. Para recuperação, preservar os dados e usar uma versão com suporte a esse bloco.

## Nome do contacto direto · P01 e P04

A [370, em `mkValidName`](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L6108-L6131), filtra os caracteres antes de conservar até 50 valores escalares Unicode. Um nome com 45 ideogramas de três bytes ocupa 135 bytes. O máximo de 50 escalares pode ocupar 200 bytes. O Next aceita esse comprimento e mantém o limite anterior de 128 bytes como alternativa para os perfis existentes. Preserva a sequência recebida, sem cortar ou normalizar o nome.

As confirmações e a reabertura das fases de consentimento, contacto ativo e contacto bloqueado validam o mesmo nome. Numa atualização `x.info` posterior com envelope direto válido e autenticado, um perfil ausente, um nome ambíguo ou incompatível e parâmetros de grupo deixam o perfil intacto e permitem avançar para a mensagem seguinte. As atualizações recusam também as marcas direcionais U+061C, U+200E e U+200F e os separadores U+2028 e U+2029. Os comprimentos no ficheiro continuam codificados em dois bytes. Versões anteriores do motor com limite de 128 bytes não conseguem ler contactos que ultrapassem esse valor.

A [receção na 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L2715-L2755) comunica alterações de perfil e a [gravação](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Store/Direct.hs#L564-L590) resolve o novo nome local preservando o alias. No iOS a 370 mostra [o nome anterior e o novo](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L5841-L5868) [sem notificação](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L3659-L3664).

Um `x.info` válido atualiza o nome declarado pelo contacto, a fotografia e a permissão de reações na mesma transação. Só a ligação direta autenticada identifica o autor. Nomes iguais não associam contactos. A atualização não altera a alcunha local, a conta do titular ou a política de publicação. O motor não envia o perfil em resposta.

A [370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L3931-L3988) envia o perfil completo quando o perfil partilhado mudou e exclui ligações incógnitas. O iOS permite [guardar a edição](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/UserSettings/UserProfile.swift#L271-L303) e [confirmar ao sair](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/ChatList/ChatListView.swift#L188-L196). O motor do Next separa a [autorização de mudança do nome](DIRECT.md#publicar-o-nome-da-conta) da reconciliação automática da fotografia.

O bloco cifrado opcional `W1` guarda os 64 avisos de mudança de nome mais recentes pela ordem de receção. Guarda cada nome anterior uma vez, com identificador do evento, hora SMP e número de linhas de texto anteriores ainda presentes. A reserva máxima é de 14 596 bytes. Conversas anteriores funcionam sem conversão. Versões do motor sem suporte a `W1` não abrem uma conversa que já contém estes avisos. Apagar linhas reajusta as posições. Bloquear conserva os avisos no histórico local. Limpar ou apagar a conversa elimina os avisos, conserva o nome atual e mantém a tabela de eventos recebidos. Essa tabela impede que uma repetição restaure um nome antigo, mesmo quando o aviso correspondente já desapareceu.

## Fotografia recebida · P01 e P04

O motor lê a fotografia da apresentação inicial nos dois sentidos e de cada novo perfil completo `x.info` autenticado, incluindo a forma comprimida. A falta de imagem, um valor nulo ou um formato inválido mostram o avatar padrão. Uma atualização de perfil avança a sequência sem criar mensagens nem recibos de texto. Uma alteração apenas da fotografia mantém o nome e dispensa o aviso de mudança de nome.

O nome e a fotografia local seguem dentro das confirmações cifradas e das atualizações de perfil, nunca no convite partilhado. O marcador opcional `U1` antes da fase guarda o resumo da última fotografia publicada ou enfileirada. Remover a fotografia omite `U1`. O marcador `U0` impede enviar atualizações do perfil principal a uma identidade privada.

O marcador opcional `U2` guarda um resumo de 32 bytes do nome autorizado, incluindo enquanto a confirmação de uma ligação normal está em fila. Fica no mesmo ficheiro cifrado, após `U1` quando presente. A gravação é atómica com o pacote respetivo. O resumo não integra a captura nem segue na rede. Cancelar, bloquear ou apagar o contacto remove-o. Uma ligação privada nunca tem `U2`. Os registos antigos continuam a abrir sem migração nem envio no arranque. Motores anteriores sem suporte a `U2` não abrem registos com o novo marcador.

Os ficheiros da 373 abrem sem conversão. Essa versão descartava a foto, pelo que uma conversa existente precisa de receber um novo perfil do contacto para a mostrar. A imagem binária e os identificadores de eventos de perfil ficam no sufixo opcional `P1` da mesma gravação cifrada. Depois de gravar o sufixo, a 373 já não consegue abrir esse ficheiro, mesmo após a remoção da foto. Manter a versão atualizada e nunca substituir os dados por uma cópia anterior.

A tabela de eventos de perfil evita que uma repetição noutro pacote restaure uma fotografia antiga. Cada pacote de perfil ocupa uma das 16 384 entradas gerais e pode incluir um identificador de 16 bytes. A reserva separada admite uma fotografia de tamanho máximo mesmo quando as filas, o histórico e as tabelas de referências e eventos estão completos.

## Edições de texto recebidas · P04 e P05

O motor interpreta `x.msg.update` em conversa direta segundo o formato de `Protocol.hs` e `Library/Commands.hs` da referência XauXat 141caa446. O identificador exterior identifica a edição. O `params.msgId` identifica a mensagem recebida do contacto nesta conversa. Apenas texto simples é elegível. Um alvo desconhecido ou exclusivamente local é ignorado, sem criar mensagens. Uma edição válida preserva posição, direção e identificador. A próxima captura da ABI v3 e a pesquisa sobre essa captura usam o texto atualizado.

A atualização, a sessão e a proteção contra repetição são gravadas juntas antes de autorizar o ACK. Não há recibo de entrega para edições. Uma edição nova utiliza duas das 16 384 entradas de deduplicação da conversa, uma para o pacote e outra para o identificador do evento. A primeira alteração de cada texto reserva mais duas entradas cifradas para identificar a linha editada e verificar o conteúdo original pelo seu resumo. Uma retransmissão do original num novo pacote recebe o recibo sem desfazer a edição. Conteúdo diferente sob o mesmo identificador continua a ser recusado. Um reenvio no mesmo pacote não consome espaço adicional. A tabela cheia suspende a receção, tal como o limite de histórico. Os formatos de ficheiro e da ABI mantêm-se.

O [ensaio misto](../../lab/interop/mixed.py) edita uma mensagem anterior na CLI, compara todas as linhas após a reabertura e verifica a mensagem e o recibo seguintes. Os [testes do motor](src/contact/durable/edit_tests.rs) cobrem também falha de escrita, pacote adulterado e repetição depois de uma segunda edição.

Ficam de fora o envio de edições, versões anteriores e indicador de edição na interface, grupos, multimédia, mensagens temporárias e em direto. Pedidos fora do formato suportado e lacunas na sequência do agente continuam a bloquear a confirmação e podem impedir a leitura de mensagens posteriores nestes casos. Ver #19 e #15.
