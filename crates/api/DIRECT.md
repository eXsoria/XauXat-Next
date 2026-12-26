# Mensagens individuais no iPhone

A opção Cargo `direct` liga a ABI v3 ao ficheiro de conversa, às filas SMP v4 e ao transporte TLS do motor. O cabeçalho está em [XauChat.h](../../lab/mobile/XauChat.h). A integração com a plataforma é uma fronteira de confiança. Nunca fornecer um diretório de operadores recebido de um contacto.

## Permissões do convite pessoal

Os pedidos `invite_code`, `invite_signed` e `join` aceitam `invite_access` com `both`, `messages` ou `calls`. A ausência conserva as duas permissões como nas ligações anteriores. A aplicação valida a assinatura e obtém a aprovação local antes de entregar ao motor a escolha do convite. O campo opcional `invite_access` na captura mantém a restrição após a confirmação e a reabertura. O formato cifrado com o campo `P3` exige um leitor com este suporte.

A escolha só de mensagens impede iniciar e receber chamadas. A escolha só de chamadas impede enviar mensagens, anexos, reações e convites de grupo a partir desta ligação. As preferências do contacto podem restringir mais. Estes limites locais seguem [o envio da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Model/SimpleXAPI.swift#L1111-L1125). Um cliente externo pode ignorar o envelope e enviar conteúdo. O Next conserva o histórico recebido e os controlos de manutenção da ligação.

## Notificações por conta

Só o catálogo de grupos inicializado com `group_root` e `local_owner` pode receber o objeto opcional `ntf` com `onion`, `pin` e `port`. A configuração não inicia o registo. O endereço tem de ser onion e a ligação exige o Tor da sessão. O [cliente NTF](../transport/NTF.md) usa a credencial do notificador para a subscrição. A credencial do destinatário fica na conversa.

- `ntf_status` devolve localmente o modo, o estado, a disponibilidade e a contagem de subscrições aceites. A contagem não demonstra entrega pela Apple.
- Depois da autorização do utilizador, `ntf_register` recebe `device` em hexadecimal minúsculo, `provider` em `development` ou `production` e `mode` em `instant` ou `periodic`. O motor conserva o par de chaves para repetir um registo interrompido. A mudança de token exige nova verificação.
- `ntf_verify` recebe `device`, `nonce` e `verification` do desafio cifrado, autentica o conteúdo e ativa os avisos periódicos de recuperação de 20 em 20 minutos.
- `ntf_contact` recebe o handle direto em `contact` e o booleano `enabled`. O modo instantâneo permite subscrever conversas ativas da mesma conta. Enviar falso ao silenciar, arquivar, trancar ou remover o contacto. O estado local da fila sobrevive ao reinício entre NKEY e SNEW.
- `ntf_disable` persiste o pedido antes de remover o registo e as subscrições no serviço. Uma falha mantém a operação pendente. Depois da confirmação, passar `ntf_contact` com falso para retirar os notificadores SMP das filas disponíveis. A passagem a periódico também dispensa as subscrições de conversa.

Se a resposta a uma remoção se perder, a repetição pode receber uma recusa de autorização. Uma segunda consulta que receba a mesma recusa permite marcar a remoção local com o aviso `unconfirmed`. A app deve indicar que faltou a confirmação do servidor. Cancelar um registo antes de receber o identificador também mostra esse aviso. Neste caso, o motor conserva as chaves cifradas para uma futura adesão explícita do mesmo dispositivo. Nunca repete o registo para o desativar.

O ficheiro cifrado `notifications/current` usa o contexto da conta e um único escritor. Não incluir os comandos ou avisos em registos de diagnóstico. O teste `notification_enrollment_survives_lost_replies_and_consent_revocation` exercita perda de resposta, reabertura e revogação com um serviço local simulado.

O pedido `ntf_notice` recebe os textos `nonce` e `message` de `notificationData` e `contacts` com até 100 handles elegíveis da conta ativa. A resposta `contacts` só indica quais devem antecipar a receção normal. O motor valida o envelope do serviço e os metadados de cada fila, sem estabelecer uma ligação. Descarta repetições entre os 96 últimos avisos distintos. Um pedido com espaço insuficiente devolve o tamanho sem consumir o aviso. O aviso não confirma a mensagem ao servidor SMP nem altera o seu estado de leitura. Manter a receção normal mesmo se a entrega do aviso falhar.

## Ciclo de vida

- Depois do consentimento, `xau_v3_new` recebe a pasta privada com proteção de ficheiros e exclusão de backups, a chave de 32 bytes, o âmbito de 48 bytes e JSON de configuração. Não cria filas nem abre sockets. Usa um handle por pasta. A chave e o âmbito devem ser exclusivos deste contacto.
- O processo aceita até 100 conversas diretas e oito catálogos de grupos em separado. Cada conversa tem uma única receção em curso. Ao fechar uma conversa, o respetivo lugar fica disponível. A app só cria uma identidade em resposta ao pedido de um novo convite ou contacto.
- O campo opcional `local_owner` identifica a conta local entre conversas que usam âmbitos independentes. Ao abrir cada sessão, a aplicação junta ao JSON já validado os 16 bytes do UUID da conta ativa em Base64 padrão com preenchimento. Obter o UUID da conta autenticada na aplicação. Nunca aceitar este valor de um servidor, convite ou diretório externo. O motor guarda a associação apenas no handle, sem a publicar nem a incluir nas capturas. Rejeita valores inválidos, incluindo nulo e o UUID todo a zeros. Reabrir uma pasta ainda em uso por outra conta ou passar de um handle identificado a outro sem identificação na mesma pasta devolve -10.
- As operações entre conversas exigem o mesmo `local_owner` nos dois handles. Se ambos omitirem o campo, a compatibilidade exige os mesmos 32 bytes de ambiente e perfil nos âmbitos locais. A aplicação continua responsável por validar o titular, o acesso a cada conversa e o consentimento. Ao mudar de conta, fechar sempre os handles anteriores.
- O JSON de configuração usa `enabled` verdadeiro e `routers`, de 2 a 64 elementos com `onion`, `port`, `pin` em base64url com padding e `password` opcional. O primeiro servidor recebe a fila local. Para cada envio, o motor tenta abrir a rota por até três intermediários, pela ordem configurada, com identidade e endereço distintos do destino. Só incluir operadores autorizados com suporte comprovado de encaminhamento onion. A aplicação valida a versão e os termos antes de disponibilizar este JSON.
- `xau_v3_route` aceita o tipo de rede e a porta local apenas do gestor Tor depois de validar o circuito. Os valores 1, 2 e 3 significam Wi-Fi, móvel e outra rede. Usar 0 para revogar. Ao trancar ou fechar, chamar `xau_v3_close` e descartar texto e resultados tardios. Nenhuma operação de rede depende de manter o bloqueio do TorGate.
- `xau_v3_call` usa pedidos JSON UTF-8. A chave `op` indica a operação. O chamador mantém os buffers válidos e separados até ao retorno. Os erros são negativos e não incluem dados do contacto. Códigos de -1 a -7 como em v2, -8 para rede, -9 para rota indisponível, -10 para recusa e -11 para transferência de ficheiro cancelada. Em -6 reabrir e conferir antes de repetir. Uma criação de resultado incerto nunca deve ser repetida automaticamente.

| Operação | Outros campos | Resultado |
| --- | --- | --- |
| invite | expires_at opcional | Cria a fila local e persiste o convite |
| invite_code | expires_at opcional | Cria a fila com a mesma oferta híbrida num link curto de uma utilização. Durante `inviting` a captura mantém `link` vazio e devolve o material confidencial em `protected_link` apenas para a aplicação o assinar e cifrar com o código antes da partilha. Nunca o mostrar, copiar, imprimir ou publicar diretamente. Se a proteção falhar, cancelar o convite. |
| invite_signed | expires_at e invite_access opcionais | Cria uma fila com oferta curta. O campo `signed_link` é o material privado a assinar no envelope XauXat v3, com os mesmos prazo e permissões da captura. O campo `link` fica vazio. |
| join | link, name e os campos opcionais image, sharing e expires_at | Cria a fila de resposta, guarda o remetente e a primeira confirmação |
| request_contact | link, name e os campos opcionais image, sharing e expires_at | Prepara o pedido para um endereço pessoal autorizado e guarda o convite privado de retorno |
| confirm_contact | | Após aceitar a resposta ao pedido, protege a fila privada de resposta e prepara a confirmação com o perfil já escolhido |
| confirm | name e os campos opcionais image, bio, description e sharing | Só após aceitação explícita, protege a fila de resposta e prepara a segunda confirmação |
| profile | name e os campos opcionais image, bio e description | Guarda a alteração do perfil para envio por flush. Omitir um destes campos opcionais remove o respetivo valor |
| local_alias | expected e alias | Compara o nome local anterior e grava o novo sem rede. A string vazia remove o nome local |
| publish_name | expected, name e os campos opcionais image, bio e description | Após confirmação, guarda a mudança do nome da conta preservando exatamente os dados já partilhados |
| contact_preferences | nome, fotografia partilhada e escolhas conforme [preferências](#preferências-por-contacto--57) | Guarda as escolhas deste contacto e prepara a atualização do perfil se necessário |
| delivery_receipts | `expected` e `choice` conforme [recibos](#recibos-de-entrega-por-contacto) | Define localmente se este contacto recebe recibos de entrega |
| call_invite | | Inicia um convite de áudio neste contacto |
| call_offer | id, rtc_session, rtc_ice_candidates | Aceita um convite recebido após confirmação explícita |
| call_answer | id, rtc_session, rtc_ice_candidates | Responde à oferta no aparelho de quem iniciou |
| call_extra | id, rtc_ice_candidates | Acrescenta candidatos locais após a oferta ou resposta enviada |
| call_state | id | Lê apenas os dados de negociação recebidos nessa chamada |
| call_end | id | Recusa, cancela ou termina a chamada |
| cancel | | Invalida o convite ou pedido pendente no dispositivo, mesmo sem rede |
| block | | Bloqueia a ligação local e preserva o histórico |
| revoke | | Tenta remover do servidor a fila local de um convite cancelado ou contacto bloqueado ou apagado |
| delete_contact | expected | Apaga localmente o contacto ativo ou bloqueado e as mensagens sem avisar a outra pessoa |
| forget_contact | | Após decisão explícita de desistir da remoção remota, descarta a credencial pendente de um contacto já apagado |
| enqueue | text | Guarda o texto localmente no estado ativo |
| live_start | text | Inicia uma mensagem em direto após ativação explícita |
| live_update | id, expected, text | Atualiza a mesma linha durante a escrita |
| live_finish | id, expected, text | Termina a escrita nessa linha, mesmo sem mudança de texto |
| live_cancel | id, expected e full_delete opcional | Cancela o direto no modo confirmado e prepara o pedido de eliminação |
| smp_check | Nenhum | Pede PONG ao primeiro servidor SMP da configuração por uma sessão Tor e TLS independente. Não cria fila, não usa a fila do contacto e não aceita um endereço no pedido. Retorna 0 apenas com a resposta correspondente. Também disponível no catálogo da conta |
| transfer_begin | transfer | Reserva um UUID novo para a operação de ficheiro |
| transfer_progress | transfer | Devolve a fase e os contadores de blocos |
| transfer_cancel | transfer | Pede cancelamento antes da gravação final |
| attach | name, kind, caption, data, preview e duration conforme o tipo, transfer e reply opcionais | Carrega um anexo e guarda os eventos para flush |
| attachment | id, direction, transfer opcional | Devolve os bytes do ficheiro após autenticação |
| code_attachment | id, direction, code_lock, transfer opcional | Devolve o envelope cifrado de um anexo protegido por código |
| consume_code_attachment | id, direction, code_lock | Regista o consumo da fotografia protegida recebida |
| prepare_attachment | id, direction, mode, transfer opcional | Verifica e guarda a cópia cifrada de uso único, sem expor bytes |
| open_attachment | id, direction, mode | Regista a abertura única e devolve os bytes preparados |
| reply | id, direction, expected, text | Responde ao alvo local na direção `sent` ou `received`, após confirmar o texto selecionado |
| forward | source, id, direction, expected | Guarda uma cópia do texto escolhido na sessão de destino da mesma conta |
| forward_attachment | source, id, direction, expected, transfer opcional | Carrega uma cópia independente do anexo original no destino |
| edit | id, expected, text | Substitui o texto enviado apenas se a versão local ainda corresponder a `expected` |
| erase | id, direction, expected | Elimina apenas neste dispositivo a versão indicada de uma mensagem `sent` ou `received` |
| clear_history | expected | Limpa todo o histórico local da conversa selecionada após confirmação com PIN na aplicação |
| local_retention | expected, choice | Define o prazo local de conservação desta conversa após confirmação |
| delete_chat | expected | Apaga o histórico e remove a conversa ativa da lista até à próxima mensagem, conservando o contacto |
| retract | id, expected e full_delete opcional | Marca ou elimina uma mensagem própria no modo confirmado e prepara o pedido para a outra pessoa |
| reveal | id, direction | Após uma ação explícita, lê o texto de uma linha marcada em UTF-8 no buffer de saída e devolve o número de bytes |
| erase_marked | id, direction | Elimina localmente uma mensagem já marcada, se não houver ação pendente nessa mensagem |
| react | id, direction, expected, emoji, action | Aplica `add` ou `remove` à reação própria na linha `sent` ou `received` se o texto ainda corresponder ao observado em `expected` |
| poll | | Espera um bloco numa tarefa independente, confirma apenas após gravação |
| flush | | Envia uma confirmação ou pacote pendente. Retorna 1 se transmitiu, 0 sem trabalho |
| snapshot | | Devolve o comprimento do JSON de estado. Falha com -1 se o espaço for insuficiente |
| snapshot_sized | | Devolve o comprimento do JSON de estado. Se exceder a capacidade, deixa toda a saída intacta e o chamador pode repetir a leitura com mais espaço |

Cada leitura reflete o estado atual, que pode mudar entre pedidos. Usar apenas os bytes de uma resposta completa. O iOS começa com 64 KiB, aumenta pelo menos para o dobro até 16 MiB e limpa cada buffer ao terminar a tentativa. Uma resposta maior ou um identificador encerrado interrompem a leitura. A aplicação só conclui a abertura depois de validar a resposta inteira.

As operações restantes devolvem zero em caso de sucesso. A captura contém `phase` (inviting, joining, consent, active, blocked ou invalidated), `link` (só durante o convite), `name` (nome declarado pelo contacto) e `rows`. Cada linha contém `text`, `id` em base64 e `state` com os valores da ABI v2. A direção faz parte do identificador.

Em `join`, `confirm` e `profile`, o campo `name` aceita até 50 valores escalares Unicode ou até 128 bytes UTF-8. Em Swift usar `unicodeScalars.count` e `utf8.count`. Um nome vazio, com espaços nas extremidades, caracteres de controlo, U+202A a U+202E ou U+2066 a U+2069 devolve -1. Um comprimento superior a ambos os limites também devolve -1. O nome da captura acompanha as alterações válidas recebidas por `x.info`. Ver [nome do contacto direto](CONTACT.md#nome-do-contacto-direto--p01-e-p04).

Em `active` e `blocked`, o campo opcional `name_changes` contém até 64 avisos locais por ordem de receção. A ausência equivale a uma lista vazia. Cada aviso contém `id` (16 bytes em Base64 padrão com preenchimento), `from_name`, `to_name`, `created_at` (segundos Unix ou `null`) e `after_rows` (quantidade de linhas anteriores em `rows`, de zero ao total). Apresentar os avisos pela ordem indicada, mesmo quando coincidem na posição ou os relógios divergem. Distinguir os identificadores de avisos e de mensagens dentro de cada conversa.

Apresentar os nomes como texto simples na conversa autorizada. Manter estes dados fora das notificações, da pesquisa, das prévias, das contagens de mensagens e das ações de mensagem. Respeitar o bloqueio da conta e da conversa e descartar a vista ao mudar de perfil. Não usar os nomes para procurar ou associar identidades. Um aviso não reabre uma conversa apagada nem altera a alcunha escolhida localmente.

O campo `created_at` indica o instante local de criação das mensagens enviadas e o instante da entrega SMP das novas mensagens recebidas, em segundos Unix. Nas conversas antigas pode corresponder à primeira receção local, faltar ou valer `null`. Uma resposta tem um objeto `quote` com o `id` da mensagem citada, `outgoing` relativo a este cliente e `version` relativo à mesma captura. O valor zero seleciona o corpo atual do alvo. Um valor positivo seleciona `previous[version - 1]` do alvo. Com `null`, alvo ausente ou índice inválido, mostrar a mensagem citada como indisponível e impedir o salto. Um objeto `quote` ausente ou `null` corresponde a uma mensagem simples. A prévia respeita a proteção do conteúdo local.

Cada linha inclui `reactions`, uma lista de objetos com `emoji`, `mine` e `peer`. As duas marcas booleanas são independentes. Para retirar uma reação própria, usar `remove` apenas se `mine` for verdadeiro. O campo `can_react` exige uma mensagem disponível e permissão do contacto. Com `reaction_pending` verdadeiro, aguardar o envio antes de editar ou reagir novamente. Após `react`, atualizar a vista e chamar `flush` até escoar a fila. A aceitação da reação é independente do recibo da mensagem.

Uma linha pode incluir `edited`, `edit_pending`, `editable_until` (segundos Unix ou `null`), `previous` (versões anteriores disponíveis por ordem cronológica) e `previous_truncated`. O último campo indica que faltam versões, mesmo quando a lista está vazia. Atualizar a vista e escoar a fila após `edit`. A aceitação da edição é distinta do recibo do texto original. As versões anteriores são conteúdo privado, sujeito ao mesmo isolamento e bloqueio. Ver os [limites de conservação](CONTACT.md).

O campo opcional `image` contém a fotografia do contacto em `consent` ou `active`. As versões anteriores omitem o campo. Uma fotografia indisponível produz `null`. O limite de 12 500 bytes inclui o prefixo `data:image/png;base64,`, `data:image/jpg;base64,` ou `data:image/jpeg;base64,`. Verificar formato e dimensões antes de apresentar a imagem. Em caso de erro usar o avatar habitual. Nunca fazer pedidos de rede a partir do valor, partilhá-lo com outro contacto ou registá-lo nos logs.

Para publicar a fotografia própria, `join`, `confirm` e `profile` aceitam um JPEG recortado e sem metadados, limitado a 10 400 caracteres com o prefixo `data:image/jpg;base64,`. A imagem é opcional. O modo `sharing` predefinido é `standard`. Para uma identidade que não deva partilhar o perfil principal, usar `private` em `join` ou `confirm` sem imagem. A opção fica guardada e impede futuras publicações para esse contacto. Só executar `profile` num contacto ativo depois de confirmar as filas, com a conta correspondente desbloqueada. Repetir depois de reabrir para retomar uma alteração interrompida. Uma imagem igual à anterior não cria outro pacote.

### Bio e descrição · #40

O perfil de contacto direto da [370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types.hs#L708-L715) usa `shortDescr` e `description`. Na API local, enviar `bio` e `description` apenas por escolha expressa do titular em `join`, `request_contact`, `address_accept`, `confirm` ou `profile`. A escolha privada recusa ambos. O convite QR e os grupos não transportam estes campos. Para `publish_name` e `contact_preferences` incluir os mesmos dados já publicados, incluindo a imagem. Uma alteração simultânea começa pela atualização `profile` com o nome conhecido pelo contacto.

A bio ocupa até 160 bytes JSON, sem as aspas exteriores, conforme [chat_json_length](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Mobile.hs#L245-L246). O Next admite 2048 bytes JSON na descrição, incluindo quebras de linha. Ao publicar, o total da imagem com prefixo e dos dois textos não pode exceder 10 400 bytes. Reservar ainda 40 bytes dentro desse limite se algum texto estiver presente. Esta margem permite manter a oferta inicial sem compressão.

Os campos de texto são opcionais no `snapshot` e nos pedidos do endereço pessoal. O conteúdo destes pedidos ainda não está confirmado. Mostrar apenas como texto no ecrã autorizado do pedido ou do contacto. Não seguir ligações nem incluir estes campos nos registos ou notificações. Uma entrada remota inválida é descartada individualmente. As versões anteriores do Next não leem a nova secção opcional `J3` do registo cifrado.

O [teste com dois contactos sintéticos](src/contact/durable/profile_tests/details.rs) cobre a confirmação, a reabertura, a identidade privada, a remoção e a republicação sem criar linhas no histórico. Falta a validação entre dispositivos com a 370.

### Preferências por contacto · #57

Em `active`, `snapshot` inclui as preferências desta conversa. Exemplo de uma decisão local que permite ao contacto reagir mesmo que este recuse reciprocidade.

```json
{
  "preferences": {
    "editable": true,
    "reactions": {"choice":"always","peer":"no","for_user":false,"for_contact":true},
    "voice": {"choice":"default","peer":"yes","for_user":true,"for_contact":true},
    "calls": {"choice":"no","peer":"always","for_user":true,"for_contact":false},
    "full_delete": {"choice":"default","peer":"no","for_user":false,"for_contact":false},
    "timed_messages": {"choice":"no","peer":"yes","for_user":false,"for_contact":false}
  },
  "timed_messages": {"allow":"no","ttl":null}
}
```

O campo `choice` guarda a escolha local. Usar `default` para repor o valor de origem, atualmente `yes` exceto em `full_delete`, que começa em `no`. `peer` indica o que o contacto anunciou. As permissões efetivas aparecem em `for_user` para enviar e `for_contact` para receber. Nas reações, voz, chamadas e eliminação são possíveis `yes`, `no` e `always`. Nos temporários as escolhas explícitas são `yes` e `no`. Uma preferência remota de temporários desconhecida aparece como `unknown` e desativa o envio. O campo exterior `timed_messages` representa a disponibilidade efetiva para o compositor.

Após confirmação explícita, enviar no contacto desbloqueado o nome e a fotografia já publicados nesta ligação. Incluir os valores iniciais e escolhidos das reações e temporários. Para cada opção adicional incluir ambos os valores, ou omitir o par para conservar a escolha guardada. Um campo isolado ou `null` invalida o pedido.

```json
{
  "op":"contact_preferences","name":"Bia",
  "expected_reactions":"always","reactions":"default",
  "expected_timed_messages":"no","timed_messages":"yes",
  "expected_voice":"default","voice":"no",
  "expected_calls":"no","calls":"default",
  "expected_full_delete":"default","full_delete":"yes"
}
```

O exemplo assume que o perfil não tinha fotografia. Quando tiver, incluir em `image` o mesmo JPEG em data URL que a app partilhou. Se faltar, recarregar a fotografia em vez de a retirar. O motor recusa dados divergentes, sessões em incógnito, nomes ainda por confirmar e as alterações baseadas numa escolha local ultrapassada. Desativar a edição quando `editable` for falso. O nome de um contacto e a sua alcunha local nunca substituem o nome partilhado pelo titular.

Zero confirma a gravação local. Se mudou uma autorização efetiva, a atualização completa `x.info` fica na fila na mesma transação. Chamar `flush` e atualizar a captura após guardar. Uma troca de `default` por `yes` com autorização equivalente fica registada sem notificação redundante. Em erro, voltar a ler a captura e confirmar a sessão antes de tentar outra vez. Ver [regras do motor e teste](CONTACT.md#preferências-negociadas-por-contacto).

Usar `voice.for_user` para oferecer gravação e reencaminhamento de notas de voz. O motor valida a autorização antes de reservar blocos e ao guardar a mensagem. Mostrar `calls` como permissão de chamadas.

### Recibos de entrega por contacto

Numa ligação direta ativa, `snapshot.delivery_receipts` inclui a escolha guardada (`choice`) e o valor efetivo (`enabled`). O estado inicial e o dos registos antigos é `{"choice":"default","enabled":true}`. Esta versão usa o [valor inicial da 370 para conversas diretas](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L69-L73). As opções explícitas são `yes` e `no`.

Enviar, por exemplo, `{"op":"delivery_receipts","expected":"default","choice":"no"}` com a escolha anteriormente apresentada em `expected`. O motor rejeita uma escolha desatualizada ou campos adicionais. Zero confirma a escrita local no registo cifrado do contacto. Voltar a ler a captura. Dispensa `flush`, publicação do perfil e acesso à rede.

A opção controla a emissão de recibos nas próximas receções válidas de [mensagem nova, convite de grupo ou convite de chamada](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L1338-L1344). Nos anexos diz respeito ao anúncio do ficheiro. Os recibos já preparados conservam a ordem na fila. Voltar a ativar a opção não gera recibos retroativos, mesmo se o contacto repetir o evento numa nova transmissão. A opção não altera os ACK ao servidor SMP, a receção de recibos do contacto ou as preferências dos membros num grupo.

No envio, `state=5` indica aceitação pelo servidor e `state=6` confirma a entrega ao motor do destinatário. A leitura é um estado distinto. Um recibo de convite não autoriza entrar num grupo nem atender uma chamada.

### Sinalização de áudio · #35

Este protótipo suporta dois Next. A referência define [os cinco eventos](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L1551-L1555) e [os campos de negociação](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Call.hs#L122-L178). O motor só aceita `media: audio` e `capabilities.encryption: false`, sem chave adicional de cifragem das tramas. Recusa ofertas ou convites com essa proteção adicional, incluindo os que a [370 iOS](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Call/WebRTCClient.swift) anuncia por omissão.

A sinalização usa exclusivamente a fila cifrada da conversa via Tor. O motor não abre microfone, ligação WebRTC, servidor STUN ou TURN. A app deve exigir ação explícita e consentimento antes de captar áudio, validar as descrições e candidatos, exigir transporte de áudio cifrado por relay e parar se a autorização, a sessão ou a rota deixar de ser válida. Nunca apresentar nem registar em diagnóstico o conteúdo de SDP ou ICE.

1. Com o contacto ativo e `preferences.calls.for_user`, enviar `{"op":"call_invite"}`. Cada alteração abaixo também devolve zero após gravação local. Seguir com `flush`, `poll` e nova captura. Apenas uma chamada por contacto. Em erro incerto reler a captura antes de qualquer repetição.
2. Na origem aparece `snapshot.call` com `{"id":"I","outgoing":true,"phase":"inviting","expires_at":1800000000,"extras":0}`. No destinatário autorizado por `for_contact` aparece `incoming` e `outgoing: false`. Usar sempre o identificador da captura desta conta e contacto. Aqui `I` representa 16 bytes aleatórios em Base64 normal. Os prazos são segundos Unix inteiros.
3. Após aceitar, o destinatário envia `{"op":"call_offer","id":"I","rtc_session":"S","rtc_ice_candidates":"C"}` e passa a `offered`. Na origem aparece `offer_received`. Solicitar `{"op":"call_state","id":"I"}` com 48 KiB de saída. O retorno positivo conta bytes JSON, por exemplo `{"rtc_session":"S","rtc_ice_candidates":"C","extra":[]}`. Os dois primeiros campos são nulos até chegar a descrição remota.
4. A origem responde com `{"op":"call_answer","id":"I","rtc_session":"R","rtc_ice_candidates":"D"}`. O destinatário lê a resposta com `call_state`. A fase `answered` indica resposta sinalizada. Só o serviço WebRTC pode confirmar a ligação do áudio.
5. Cada lado pode enviar `{"op":"call_extra","id":"I","rtc_ice_candidates":"E"}` após enviar a sua descrição. `extras` é o número de entradas remotas na lista cumulativa `extra` da chamada. Aplicar só os índices novos. Os marcadores S, C, R, D e E representam as cadeias opacas LZString `compressToBase64` do JSON compatível com a 370. Até 12 288 bytes no conjunto descrição e candidatos iniciais. Até oito conjuntos adicionais de 4096 bytes cada por lado.
6. Usar `{"op":"call_end","id":"I"}` para recusar, cancelar ou desligar. A ausência de `snapshot.call` implica parar qualquer áudio associado ao contacto. Agendar uma nova leitura em `expires_at`. Cada etapa da negociação tem 180 segundos, o tempo que um cliente 370 fica a tocar, e o estado após resposta dura até duas horas. A receção limita o prazo pela hora SMP e pela extensão opcional `params.expiresAt` que o Next inclui para descontar tempo em fila antes do envio.

Só o convite recebido por aceitar pode permanecer ao reabrir o contacto noutro handle. A primeira operação descarta negociações expiradas ou de outra sessão. O fim segue na fila depois dos pacotes já preparados, preservando a sequência da conversa. Bloquear ou apagar o contacto localmente destrói a sessão e a negociação. O outro lado pode depender do seu próprio prazo para terminar. Uma oferta aceite no último segundo pode chegar depois de a origem ter retirado a chamada. A origem enviou o fim quando o prazo passou e ignora a oferta tardia, sem lhe responder; quem atendeu vê a chamada cair quando esse fim chega, ou no seu próprio prazo se a fila da origem estava cheia e o fim ainda não seguiu.

O [cenário sintético](src/direct/abi/tests/calls.rs) `direct_audio_signals_bind_consent_order_deadlines_and_app_session` percorre as duas pontas, a recusa, expiração, reabertura, revogação de autorização e continuidade do texto. A validação de áudio, notificações com a app fechada e mudanças de rede em dois iPhones é independente.

### Publicar o nome da conta

O indicador opcional `snapshot.profile_private` só aparece com valor `true` em `joining` e `active` quando a ligação usa uma identidade privada. A ausência equivale a falso. É incompatível com `name_confirmation_required`. Excluir estes destinos antes de guardar uma edição pendente ou associar dados da conta ao pedido. Descartar a pendência se a ligação deixar de ser elegível e voltar a consultar ambos os indicadores após reabrir.

1. A aplicação pede autorização explícita ao guardar. Mostra o nome que vai partilhar e explica que a atualização segue para os contactos diretos normais. Preservar a escolha de incógnito na criação da ligação. O motor ignora `publish_name` e `profile` em contactos privados. Nunca preencher os pedidos com `snapshot.name`, o nome de um contacto, uma alcunha local ou uma identidade privada.
2. No iOS, guardar a edição autorizada com o perfil protegido antes de a distribuir. Conservar, por destino, o nome anterior e o novo, a escolha de fotografia autorizada e a sessão correspondente. Descartar tentativas ultrapassadas por outra edição. Só retomar pendências autorizadas da mesma conta e ligação após desbloqueio. Serializar as operações com a reconciliação de fotografia. Aguardar `phase` igual a `active`, `confirmation_pending` falso e o escoamento dos envios anteriores.
3. Para mudar apenas o nome enviar `{"op":"publish_name","expected":"Ana","name":"Ana Maria"}` se a pessoa não partilhava fotografia. Se já tinha fotografia, incluir em `image` o mesmo JPEG anteriormente partilhado, byte por byte. O motor compara o nome anterior com o último nome autorizado nesta ligação e a imagem com o resumo da fotografia atual. Um pedido de mudança de nome não pode ativar, substituir nem remover a fotografia. Não inferir remoção a partir de uma leitura falhada do ficheiro.
4. Antes de alterar a fotografia consultar `snapshot.name_confirmation_required`. Só aparece, com valor `true`, em ligações normais antigas sem registo do nome partilhado. Ao arrancar não pedir confirmação nem fazer envio por causa desse indicador. Enquanto estiver presente, `profile` devolve zero sem gravar nem enviar, mesmo que a fotografia local seja diferente. Ao guardar uma fotografia, confirmar também o nome visível da conta no mesmo diálogo. Chamar primeiro `{"op":"publish_name","expected":"Ana","name":"Ana"}` sem imagem. Com os dois nomes iguais a operação apenas regista o nome autorizado. Reler a captura e verificar que o indicador desapareceu. Uma alteração explícita apenas do nome pode seguir diretamente o passo 3 nos registos antigos.
5. Se o titular autorizou também uma alteração de imagem, usar `profile` com o nome ainda partilhado e a nova fotografia, omitindo `image` para a remover. Escoar com `flush`. Se a mudança de nome continua por publicar, seguir o passo 3 com a fotografia agora partilhada. Se o nome já estiver atualizado, usar o nome novo na alteração posterior da fotografia. Revalidar a conta, a ligação e a decisão entre passos.
6. Zero indica que o motor terminou a operação local. Chamar `flush` até devolver zero. Um pedido idêntico já registado não acrescenta um segundo pacote. Em -1 verificar nome anterior, fotografia, sessão e consentimento. Em -3 escoar a fila antes de retomar. Em -5 manter a alteração autorizada pendente. Em -6 fechar e reabrir, reler a sessão e reconciliar apenas a última decisão válida. Não executar `publish_name` a cada arranque sem uma edição confirmada pendente.

Uma atualização efetiva com U+061C, U+200E, U+200F, U+2028 ou U+2029 no nome devolve -1 sem alterar a fila ou os resumos. Uma ligação antiga com esse nome continua a abrir e a reconciliação sem alterações mantém-se silenciosa. Neste caso, antes de alterar a fotografia, pedir autorização para corrigir o nome. Enviar `publish_name` com o nome anterior exato em `expected`, um nome válido em `name` e a fotografia já partilhada em `image`, caso exista. Escoar o envio e só depois chamar `profile` com o novo nome e a alteração de fotografia autorizada.

### Pedir ligação a um endereço pessoal

O convite privado de retorno usa a versão do agente negociada para o endereço. O motor conserva essa versão em todas as respostas e mensagens, incluindo após reinício. A [implementação de referência da 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent/Protocol.hs#L322-L329) anuncia a versão 7. Uma resposta de outra versão é recusada.

1. Distinguir o endereço reutilizável `simplex:/contact#/?…` ou `https://simplex.chat/contact#/?…` do convite de utilização única. Antes do pedido, mostrar o perfil que vai ser partilhado e pedir autorização. As regras de `name`, `image`, `sharing` e `expires_at` são as de `join`. O contacto em modo incógnito usa `sharing="private"` e o nome escolhido sem fotografia. A leitura do QR ou de um link nunca autoriza o pedido por si só.
2. Executar `request_contact` numa conversa nova com a rota Tor disponível. A operação valida a [fila pública](../transport/RELAY.md#pedidos-para-um-endereço-pessoal), cria uma fila privada de resposta e guarda o pedido no registo cifrado. O estado é `joining` com `contact_request=true` e `confirmation_pending=true`. Usar `flush` para enviar. A captura não contém o endereço, o convite de retorno, o nome local ou a foto escolhida.
3. Retomar com `snapshot`, `flush` e `poll`. Repetir apenas o envio pendente da mesma conversa. Um envio aceite desativa o prazo local de envio e descarta os dados da fila pública. A resposta válida do contacto tem o mesmo efeito mesmo se faltar o OK da fila pública. O nome e a fotografia recebidos ficam disponíveis em `consent` com `contact_request=true`. Nas duas fases, `profile_private=true` identifica a escolha de incógnito.
4. Mostrar a resposta e pedir nova confirmação. Depois de confirmar, enviar apenas `{"op":"confirm_contact"}`. O motor exige a fase correspondente e usa a cópia do perfil aprovada para o pedido. Os comandos `confirm` e `confirm_contact` não são intercambiáveis. Escoar a confirmação privada com `flush` e seguir o fluxo de uma conversa ativa. Em qualquer fase pendente pode usar-se `cancel` e depois `revoke`. O cancelamento retira o acesso à fila de retorno, sem recuperar um perfil já enviado ao contacto.

A compatibilidade segue [x.contact na 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L3902-L3917) e [AgentInvitation](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent/Protocol.hs#L841-L875). O primeiro pedido contém o perfil autorizado e um identificador aleatório próprio da tentativa de ligação, conservado nas retransmissões. O endereço é pessoal, sem mensagem de apresentação, dados de grupo ou canal. A caixa de pedidos de um endereço próprio é gerida pelo catálogo da conta.

### Endereços pessoais curtos

Usar a mesma operação `request_contact` para a variante `/a#` pessoal após confirmar o perfil. O fragmento contém 43 caracteres base64url canónicos sem preenchimento. O motor aceita HTTPS com um operador aprovado ou `simplex:/a#` com os nomes em `h`. Os parâmetros opcionais do fragmento são `h`, `p` e `c` para nomes, porta e impressão digital. Têm de corresponder ao mesmo operador da configuração local. O URL é um identificador interno. A app não deve abrir um navegador nem fazer pedidos HTTP.

A [consulta LGET](../transport/RELAY.md#consulta-de-endereço-curto) usa apenas o percurso Tor e proxy autenticado. O motor verifica se os dados assinados representam um contacto pessoal. Reserva até 65 536 bytes para a [descompressão dos metadados da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Internal.hs#L1579-L1598). Rejeita grupos, canais, negócios e metadados insuficientes antes de criar a fila local. Ignora a prévia e qualquer mensagem de boas-vindas. O nome e a foto para a confirmação vêm da resposta na fila privada. O registo cifrado conserva apenas o endereço pessoal longo resolvido até à entrega do pedido.

### Receber pedidos no endereço pessoal da conta

O catálogo autenticado desta conta (`group_root=true` com `local_owner`) mantém uma [fila de contacto dedicada](../transport/RELAY.md#receção-de-pedidos-num-endereço-pessoal-longo). O endereço longo compatível com os agentes 7 e 8 não contém nome nem fotografia. A publicação do link ou QR é uma ação do utilizador. A criação de endereços curtos e a aceitação automática ficam fora deste fluxo.

| Operação | Destino e campos | Resultado |
|---|---|---|
| `address_status` | Catálogo, local | `phase` igual a `absent`, `active` ou `revoking` e lista `requests`. Inclui `id` salvo quando ausente, e `link` apenas se ativo |
| `address_create` | Catálogo, Tor | Cria a fila do endereço e guarda-a antes de permitir a partilha. Reconsultar o estado perante um resultado incerto |
| `address_poll` | Catálogo, Tor | Processa um bloco da subscrição separada. 0 para entrega tratada, 1 para espera sem dados e −3 para capacidade ocupada |
| `address_decline` | Catálogo, `id` do pedido | Esquece a prévia e o convite de retorno sem contactar o remetente |
| `address_accept` | Conversa nova, `source` com o identificador decimal do catálogo em string, `id` do pedido, `name`, `image` e `sharing` como em `join` | Guarda uma confirmação privada pronta para `flush` e `poll` no destino. A fase inicial é `joining` |
| `address_delete` | Catálogo, `id` do endereço | Desativa o endereço localmente, descarta todos os pedidos e conserva a credencial mínima para DEL |
| `address_revoke` | Catálogo, Tor, em `revoking` | Repete o DEL até confirmação do operador. Uma resposta AUTH após perda do OK mantém a revogação por confirmar |

Cada prévia contém `id`, `name` e `image` opcional. Estes dados provêm de uma fila pública e não autenticam a identidade. Os identificadores de seleção têm 32 bytes aleatórios codificados em Base64 padrão com preenchimento. O motor valida a conta e o diretório de operadores das duas sessões e usa o convite de retorno da seleção, sem aceitar um link alternativo. Exigir consentimento para cada pedido e para o perfil a enviar, incluindo a escolha de incógnito. Apenas o perfil recebido depois da confirmação privada identifica o novo interlocutor na conversa.

O registo cifrado `contact-address/current` é independente das conversas e das notificações. Admite 32 pedidos pendentes e guarda um marcador de repetição das últimas 128 decisões. Uma prévia suportada exige `x.contact`, um perfil legível e um único convite privado compatível num operador autorizado. O motor ignora texto de apresentação opcional. Um pacote inválido não bloqueia a fila. Uma falha de gravação retém o pedido no operador. Reservar até 1 MiB para a resposta de estado.

Depois de preparar a fila e a confirmação, o motor volta a verificar a seleção e consome o pedido antes de tornar a conversa transmissível. Uma interrupção entre estas duas gravações pode exigir um novo pedido. Verificar o estado do destino e da caixa antes de voltar a tentar. A desativação do endereço não cancela ligações privadas já aceites.

### Informação da ligação · #56

Na conversa ativa, `{"op":"connection_info"}` consulta o estado local sem
abrir sockets. A resposta JSON cabe em 2 KiB. `receiving` e `sending` são
listas de servidores públicos onion do diretório autorizado, com a porta
quando difere de 5223. O motor valida as credenciais de cada direção contra
o operador antes de o mostrar. Identificadores de fila, chaves e código de
verificação ficam fora da resposta.

`agent_version` e `pq_enabled` descrevem a sessão guardada,
`confirmation_pending` refere-se à confirmação local por expedir e `verified`
indica a comparação explícita pelo utilizador. `tor_ready` indica a autorização
local da rota. `subscribed` requer uma subscrição SMP confirmada nessa rota,
é reposto quando a rota muda ou a app reabre e não indica se o contacto está
online.

### Recuperar a ligação existente · #56

`connection_info` distingue um problema de subscrição de uma sessão que
deixou de conseguir aceitar a sequência recebida. O diagnóstico fica no
registo cifrado do contacto. A verificação, as mensagens e as chaves da
sessão mantêm-se.

| `recovery_state` | Próximo passo |
|---|---|
| `ok` | Sem incidente detetado. Verificar `tor_ready` e `subscribed` separadamente. |
| `interrupted` | Se `can_recover` for verdadeiro, pedir confirmação e chamar `{"op":"recover_connection","expected":"T"}` com o `recovery_token` desta vista. |
| `retrying` | Retomar `poll` e `flush` por Tor. Um SUB confirmado resolve uma quebra de subscrição. Um erro de sequência exige uma mensagem válida na ordem esperada. |
| `new_invitation` | O servidor assinalou a eliminação da fila ou, após a tentativa autorizada, repetiu-se a recusa de autorização do SUB ou o mesmo pacote que a sessão não aceita. Recomendar novo convite, mantendo a conversa anterior. |

O token é local, de utilização única e em Base64 padrão com 44 caracteres.
A operação só é permitida numa sessão ativa, sem confirmação pendente nem
troca de fila em curso. O retorno 0 confirma que a nova tentativa ficou
guardada. Um `poll` já em curso pode devolver ocupação (−3). A recuperação
nunca salta mensagens, dá ACK por um pacote rejeitado ou reenvia o texto
como mensagem nova. Uma mensagem anterior que ainda chegue na ordem
esperada pode permitir a continuação da conversa.

A [renegociação da 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent.hs#L3628-L3701)
com duas propostas não mantém a condição de sessão híbrida aceite exigida
pelo Next. Um pedido `R` da versão negociada pode originar um aviso local.
O Next não responde com uma mudança de sessão. O utilizador pode voltar
a emparelhar por convite com a proteção habitual.

### Mudar o endereço de receção · #56

O utilizador confirma uma das ações permitidas por `connection_info`. Quando
`can_switch` ou `can_abort` é verdadeiro, `switch_token` identifica a escolha
local da fila e a fase apresentada no ecrã. O valor tem 44 caracteres em
Base64 padrão. A utilização consome a autorização e fechar a conversa
invalida-a. A mudança mantém a sessão, o código de verificação, o perfil e
o histórico.

| `switch_state` | Próximo passo |
|---|---|
| `idle` | Com autorização de Tor e outro operador, `switch_address` com `expected` igual ao token faz NEW e grava a nova fila com QADD. |
| `waiting_key` | Aguardar QKEY pela sessão existente. |
| `securing` | O recetor envia KEY por Tor. Um OK autenticado permite guardar a associação e QUSE juntos. |
| `waiting_test` | Alternar as duas subscrições. Só aceitar QTEST na nova fila, na ordem autenticada do agente. |
| `cleanup` | Retomar DEL da fila antiga após a troca, ou da candidata após cancelamento. |

`abort_switch` com `expected` igual ao token só pode cancelar a proposta
durante `waiting_key` ou `securing`. Depois de guardar QUSE, retirar a nova
fila podia interromper a entrega. O cancelamento é local e conserva as
mensagens de controlo já seladas para não criar lacunas. Uma resposta tardia
não volta a ativar a proposta. O bloqueio do contacto conserva apenas as
autorizações de DEL das filas a revogar.

Após sucesso local (0), continuar a executar `poll` e `flush`, incluindo
depois de reabrir sem mensagens de texto pendentes. Os controlos não
produzem linhas de conversa, recibos nem avisos de mensagem. A direção
oposta responde automaticamente a QADD válido de um operador autorizado.
Só o QTEST sai pela nova fila antes do primeiro OK. O remetente continua
a usar o proxy SMP por Tor. O registo de notificações verifica a fila
efetiva e retira a subscrição anterior na próxima reconciliação.

A [referência 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent.hs#L3530-L3603)
define a ordem dos controlos. A implementação suporta um destino SMP v4
por proposta, com a autorização Ed25519 usada pela referência. O teste
`switch_contact_queues_recovers_cancels_and_preserves_delivery` usa dois
clientes Next com sessões reais em disco e substitui localmente o serviço
SMP. `legacy_qadd_preserves_the_authorized_server_spelling_in_qkey` testa
o formato v1–4 com duas autoridades e serviço implícito. A prova de rede
com uma instalação 0.0.1 ainda está em aberto.

Uma resposta perdida a DEL mantém a limpeza pendente. Um AUTH posterior
não confirma a eliminação. A conversa em uso continua a enviar e a receber
mensagens. Se o processo for interrompido depois de NEW e antes da primeira
gravação, a nova fila não foi comunicada ao contacto e pode ficar sem
possibilidade de remoção pelo dispositivo.

### Confirmações e entrega

O campo booleano `confirmation_pending` indica se ainda existe uma confirmação local por enviar ou repetir. Em `joining`, passa a falso quando o servidor de destino aceita o envio. A aceitação da outra pessoa só é conhecida quando chega a resposta e a fase muda para `active`. Do lado de quem criou o convite, a fase já pode ser `active` enquanto a resposta ainda aguarda envio. Estes estados sobrevivem à reabertura. Nunca repetir `join` para recuperar uma ligação pendente.

Em `invite` e `join`, o campo opcional `"expires_at":"1893456000"` contém segundos inteiros desde a época Unix em texto decimal. Omitir o campo mantém o comportamento dos convites anteriores. Um valor malformado devolve -1. Um prazo já vencido devolve -10 antes da criação da fila. A política usa o relógio do dispositivo e fica no registo cifrado local. O motor mantém o link SimpleX intacto. Ao ler um QR com prazo, a app fornece esse prazo também em `join`.

O `snapshot` inclui `"invite_expires_at":1893456000` como **número** enquanto o prazo se aplica. Na origem abrange `inviting` e `consent` até à aceitação explícita. Em `joining` termina com a confirmação do primeiro envio pelo servidor ou com a resposta válida do contacto. Um envio iniciado a tempo pode receber confirmação depois do prazo. Cada nova tentativa volta a verificar o limite. Um envio sem confirmação permanece pendente.

Ao atingir o prazo ou reabrir, atualizar o `snapshot`. Durante um envio em curso, repetir após -3. Depois de expirar, a leitura ou a tentativa de envio cancela o pedido, remove a ligação local e deixa `phase=invalidated`, `invite_expired=true` e `revocation_pending=true`. Retomar a operação `revoke` via Tor para eliminar a fila local conforme no cancelamento manual. Só a expiração automática conserva o indicador `invite_expired`, mesmo após limpeza e reabertura.

Após substituir uma rota Tor, o primeiro `poll` descarta a subscrição revogada e volta a subscrever a mesma fila, mesmo quando a porta SOCKS se mantém. Uma operação que estava em curso durante a revogação ainda pode devolver um erro de rede.

Executar uma tarefa de receção e outra de envio. Escoar após join, confirm, enqueue, receção ou retoma. Respeitar o recuo após erros. O OK do destino não implica entrega. A aplicação não liga diretamente ao servidor de destino se o relay falhar. O limite do protótipo é uma conversa por handle e receção em primeiro plano.

Se houver desconexão ou recusa durante a abertura da rota, o motor pode tentar o intermediário seguinte com a credencial desse servidor. A revogação ou substituição da rota Tor cancela a seleção. A passagem a outro intermediário termina antes de SKEY e SEND. Não há repetição automática desses comandos durante a seleção.

## Prévia de uma ligação numa conversa direta · #61

Depois de o autor aprovar a prévia, `enqueue` e `reply` aceitam um objeto
`preview`. Uma resposta mantém também os campos habituais `id`, `direction`
e `expected`. Omitir o objeto para enviar só o texto.

```json
{"op":"enqueue","text":"Olha aqui https://example.org/noticias","preview":{"uri":"https://example.org/noticias","title":"Notícias","description":"Um resumo."}}
```

O motor exige uma única ligação HTTPS no texto, como palavra completa,
igual a `uri`. Aceita um nome de domínio público em ASCII, sem credenciais,
porta, parâmetros, fragmento ou codificação com percentagens. Exclui
convites, endereços de serviço SimpleX e mensagens com trechos secretos ou
protegidas por código. Os limites em UTF-8 são 2048 bytes para `uri`, 256
para `title` e 1024 para `description`. O título é obrigatório e a descrição
pode estar vazia. Continuam a aplicar-se os limites da mensagem completa.
Uma prévia inválida ou desatualizada impede o envio até o autor a corrigir
ou remover. Não anexar prévias a mensagens temporárias ou em direto.

O formato de [ligação da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L873-L878)
usa `x.msg.new` com `content.type=link`. O envio inclui `preview.image`
como cadeia vazia. Na receção ignoram-se imagens e dados multimédia,
preservando o texto mesmo quando os metadados são incompatíveis. O motor
nunca consulta a página. O cliente apresenta os dados recebidos como
informação do remetente e pede consentimento antes de consultar o site.

Apenas a linha original apresenta `rows[].preview`, com os três campos
acima. O registo cifrado guarda o cartão por direção e ID na extensão
opcional `Q2`, a seguir às referências `Q1`. Reabrir ou repetir o envio
reutiliza a mesma mensagem. Editar ou apagar a linha elimina o cartão.
A citação e o reencaminhamento usam apenas o texto.

## Escrever em direto

Na [370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift#L2057-L2111), quem escreve ativa este modo de forma explícita. Antes do primeiro texto a enviar, a aplicação mantém apenas uma indicação local. Cancelar nessa altura dispensa qualquer pedido ao motor. Manter o rascunho normal separado. O modo em direto está disponível entre contactos ativos, para texto simples. Exclui notas, anexos, respostas, reencaminhamentos, mensagens com prazo e conteúdo protegido por código.

1. Enviar `{"op":"live_start","text":"Bom"}` só após o aviso e a ativação. O motor só permite uma linha própria em direto por conversa. O resultado zero dos quatro comandos indica gravação local. Ler `snapshot` após gravar e chamar `flush` para escoar a fila, como no envio normal.
2. Na linha enviada com `live` verdadeiro, guardar `id` em Base64 e o texto exato atual como `expected`. Por exemplo, `{"op":"live_update","id":"I","expected":"Bom","text":"Bom dia"}`. O novo texto passa a ser visível e a valer como `expected` logo após a gravação. Enquanto o original aguarda confirmação ou `edit_pending` está ativo, manter o texto mais recente no compositor e evitar novas atualizações intermédias.
3. Enviar `{"op":"live_finish","id":"I","expected":"Bom dia","text":"Bom dia!"}`. O motor envia [`x.msg.new` e `x.msg.update`](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L487) com `live:true` durante a escrita e [omite esse campo ao terminar](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs#L769-L781). Cada atualização usa o identificador original em `params.msgId`. A conclusão fica com `live_finishing` e `edit_pending` até à aceitação do último pacote. O texto fica na mesma linha, sem versões intermédias em `previous`. Uma edição normal posterior conserva o texto final.
4. Para cancelar em vez de concluir, enviar `{"op":"live_cancel","id":"I","expected":"Bom dia"}` dentro das 24 horas da criação. Tal como em `retract`, incluir `"full_delete":"yes"` apenas quando a pessoa confirmou a eliminação definitiva. Se a autorização mudar, o pedido falha e a linha mantém-se em direto. A fila mantém a ordem dos pacotes já preparados e acrescenta `x.msg.del`. Com eliminação definitiva a linha desaparece. Se ficar marcada mostra `marked_deleted`, `delete_pending` e `live_cancelling`. O contacto pode já ter visto o conteúdo e a marcação permite revelação explícita.

Os campos `live`, `live_finishing` e `live_cancelling` são opcionais, mutuamente exclusivos e só aparecem com valor verdadeiro. O estado numérico acompanha o envio original. A conclusão ou o cancelamento pode ficar pendente antes do primeiro OK ou depois da aceitação ou entrega do original. A retoma escoa os pacotes guardados e permite recuperar a linha ativa da mesma conversa. Exigir nova ação explícita para continuar a transmitir texto escrito após a retoma.

Uma atualização vazia durante a escrita na 370 pode ser temporária. O recetor aguarda o texto seguinte. Se o autor concluir com uma atualização vazia, o recetor retira o fragmento da conversa. Uma atualização vazia nunca apaga uma mensagem normal.

O [teste local de duas sessões](src/contact/durable/live.rs) usa dados sintéticos e exercita as duas direções, a reabertura durante um envio, a repetição do pacote, a conclusão com e sem mudança de texto, a conclusão vazia e o cancelamento antes da confirmação. A prova de compatibilidade com um dispositivo na 370 continua pendente.

## Anexos diretos

A aplicação pode incluir `xftp` na configuração de `xau_v3_new`. A ausência ou uma lista vazia desativa transferências. Fornecer até 64 operadores XFTP autorizados com `onion`, `port`, `pin` em base64url com preenchimento, `host` opcional para comparar descrições e `password` opcional para reservar blocos. O motor escolhe um operador para carregar cada ficheiro. Ambos os sentidos usam exclusivamente o Tor. Reabrir o handle ao mudar a política.

| `kind` | Conteúdo enviado | `preview` | `duration` em segundos inteiros JSON |
| --- | --- | --- | --- |
| `file` | Ficheiro | Omitir | Omitir |
| `image` | JPEG ou PNG | Obrigatória | Omitir |
| `voice` | Gravação M4A | Omitir | De 1 a 300 |
| `video` | MP4 ou MOV | Obrigatória | Zero ou mais, incluindo clips curtos da 370 |

- Executar ambos os pedidos num worker. O limite habitual de 128 KiB para JSON aumenta apenas em `attach`, pelo tamanho em Base64 de 8 MiB. Codificar sem escapar as barras. `name` é o nome visível, até 255 bytes UTF-8. `caption` pode ser vazia. `data` contém entre 1 byte e 8 MiB em Base64 padrão com preenchimento. Enviar a miniatura como data URI de até 6 KiB de imagem. A legenda, o nome, a pré-visualização e o restante envelope têm de caber em 13 380 bytes. Após o retorno 0, atualizar a conversa e executar `flush` até escoar a fila.
- O campo opcional `row.attachment` inclui `name`, `size`, `kind`, `ready`, `cancelled` e os campos de miniatura e duração conforme a tabela. Validar dimensões antes de apresentar a miniatura. `ready` indica que a descrição chegou por inteiro. O motor só usa a rede por pedido explícito. Para abrir, indicar `id` e `direction` (`sent` ou `received`) da mesma linha e reservar `size` bytes de saída. O retorno positivo indica a quantidade de bytes binários copiados. O envio de voz e vídeo verifica a marca inicial `ftyp`. Cabe ao leitor da plataforma validar as faixas e a duração efetiva antes de reproduzir. Gerar um caminho seguro para exportar.
- As cópias locais cifradas continuam acessíveis mesmo após bloqueio do contacto ou desativação do XFTP. A abertura de uma cópia em falta requer o contacto ativo e a política atual. Ao apagar a linha, o motor remove a chave da cópia local e limpa o ficheiro cifrado. Ver [XFTP](../../docs/XFTP.md) para os limites do protótipo.

### Documentos grandes em conversas diretas

Para documentos comuns com mais de 8 MiB e até 64 MiB, usar a função síncrona
`xau_v3_document(handle, input, input_len, context, io)` fora da fila principal.
Cada chamada de `io(context, bytes, count)` processa até 256 KiB e devolve o número
de bytes lidos ou escritos, ou -1 em erro. O contexto pertence ao chamador.
Não guardar os ponteiros nem chamar o motor a partir de `io`.

1. Obter uma reserva com `transfer_begin`. Usar o mesmo UUID em `transfer`
   e nas operações de progresso e cancelamento. O perfil e a conversa
   têm de continuar ativos durante a operação.
2. No envio, usar `{"op":"attach_document","name":"ficheiro.pdf","caption":"Texto","size":9437184,"transfer":"UUID"}`.
   O campo opcional `reply` segue o formato dos anexos pequenos. Ler o
   ficheiro escolhido para `bytes` e devolver zero ao atingir o fim. Uma
   alteração no tamanho impede o envio. Depois do retorno 0 da função,
   executar `flush` e atualizar a conversa. Se o estado de gravação for
   incerto, reabrir sem repetir o envio. Na transferência ativa, o motor
   permite até duas novas tentativas por documento para erros de rede ao
   reservar ou carregar blocos. Reutiliza o bloco cifrado corrente com nova
   reserva no mesmo operador. Uma reserva substituída fica fora da descrição
   e o motor tenta removê-la pelo Tor no fim da operação. Cancelar ou fechar
   a app exige voltar a confirmar o envio, com nova transferência.
3. Na abertura, usar `{"op":"document","id":"ID","direction":"received","transfer":"UUID"}`
   ou `sent` para a cópia enviada. Escrever os bytes num ficheiro temporário
   privado, protegido e excluído das cópias de segurança. Apresentá-lo
   apenas após retorno 0, verificação do tamanho e confirmação da autorização.
   Descartá-lo em caso de falha, bloqueio, troca de perfil ou fim da apresentação.

Se uma receção for interrompida, obter outro UUID com `transfer_begin` e repetir
o pedido `document` para a mesma linha. A app só retoma por ação explícita.
O motor volta a verificar a autorização e o plano de operadores. O progresso
inclui cada bloco XFTP já autenticado e relido do registo temporário local.
Um bloco ausente, incompleto ou danificado volta a ser pedido pelo Tor.
O motor autentica o ficheiro integral antes de publicar a cache ou entregar
bytes ao chamador. A remoção da mensagem descarta a chave do registo.
Os registos `.resume` ficam de fora da transferência de conta e conservam as
réplicas remotas por confirmar até concluir a gravação local.

Esta função exclui grupos, cofres, modalidades de abertura única, áudio,
vídeo, fotografias e conteúdo protegido por código. Não enviar o caminho
do ficheiro no JSON. O reencaminhamento usa `forward_attachment` com uma
cópia autenticada em cache. Cada destino recebe nova transferência.
O limite agregado da cópia de segurança da app continua a ser 64 MiB.

### Responder com ou a um anexo

Para responder a um texto com um anexo normal, acrescentar a `attach` o campo `"reply":{"id":"…","direction":"received","expected":"Onde?"}`. Usar o identificador Base64 e o texto exato da linha selecionada. A direção é `sent` para uma mensagem própria já aceite ou `received` para uma recebida. Manter a mesma seleção durante a escolha ou gravação do ficheiro. Se o alvo mudar, pedir uma nova seleção. O motor valida a referência e o tamanho do envelope antes da reserva XFTP e volta a validar na gravação. Um campo nulo, uma referência obsoleta ou um envio com `mode` invalidam a resposta. Nunca repetir sem a citação.

Para uma resposta de texto a um anexo, usar a operação `reply` com `expected` igual ao `row.text` da linha. Só são elegíveis anexos normais com a descrição completa. A resposta dispensa descarregar o ficheiro. Seguindo a [0.0.1](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Internal.hs#L314-L341), a citação inclui a miniatura de uma imagem ou vídeo e a duração de uma gravação ou vídeo. O corpo inteiro tem de caber em 13 380 bytes. Não inclui o ficheiro nem a descrição XFTP. A conversa obtém o texto visível apenas do histórico local conforme `row.quote`. Uma cópia recebida que não corresponda ao conteúdo local fica indisponível.

### Anexos protegidos por código

O formato segue o [envelope da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Model/XauXatCodeLockedContent.swift#L57-L76) e o [envio pelo compositor](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift#L480-L645). Só a aplicação trata o código, a autenticação do conteúdo interior e os limites de tentativas. O motor valida a estrutura pública e transporta o envelope intacto por XFTP. Não enviar ao motor chaves da proteção por código, nomes ou legendas originais.

1. Em `attach`, enviar `code_lock` com `image`, `audio`, `video` ou `file` e `kind` com `image`, `voice`, `video` ou `file`, respetivamente. Enviar `name` vazio, `caption` com o marcador exato de `fileWireText(kind:)` e `data` com o JSON canónico do envelope em Base64. Omitir prévia, duração, modo, permissão para guardar e resposta. O limite do JSON antes do Base64 é 8 MiB, menos 16 bytes para a fotografia. O motor usa um nome opaco com extensão `.xauxat`, uma imagem neutra quando exigida pelo protocolo e duração zero para áudio e vídeo. Após confirmação local, executar `flush`.
2. No histórico, exigir que `row.text` e `row.attachment.code_lock` identifiquem o mesmo tipo. O motor oculta a prévia, recusa os pedidos de acesso comuns e impede a citação e o reencaminhamento. Nunca exportar o anexo. Em conversa ativa, chamar `code_attachment` com a direção `sent` ou `received`, o identificador e o tipo da linha. O resultado positivo indica o número de bytes brutos do JSON cifrado, igual a `attachment.size`. O envio próprio só admite a cópia local. Ler o envelope ou falhar o código preserva a abertura da fotografia.
3. Só a fotografia recebida exige `consume_code_attachment`. Após validar o código e a imagem, confirmar a sessão, a linha e `prepared=true`. Chamar com `direction=received`, `code_lock=image` e o mesmo `id`. Antes de revelar a imagem, exigir retorno zero e confirmar na mesma sessão que a linha passou de `open_count=0` para `open_count=1`, com `prepared=false` e `ready=false`. A autorização de descarga e a chave local são retiradas na mesma gravação. Em caso de dúvida, não mostrar a imagem. A fotografia mantém `mode=view_once` e `allow_save=false`.

O [ensaio local](src/direct/abi/tests/files.rs) usa dois contactos sintéticos, um operador em memória e envelopes fictícios. A interoperabilidade com um iPhone da 370 continua por verificar.

### Progresso e cancelamento de ficheiros

1. Gerar um UUID novo por tentativa e chamar `{"op":"transfer_begin","transfer":"00000000-0000-4000-8000-000000000001"}` antes de codificar o anexo. Depois do retorno 0, incluir a mesma string `transfer` em `attach`, `attachment`, `code_attachment`, `forward_attachment` ou `prepare_attachment`. Há uma operação acompanhada por handle. Omitir o campo mantém a chamada anterior sem acompanhamento. Nunca usar este controlo para `open_attachment` ou `consume_code_attachment`.
2. Noutro worker do mesmo handle, enviar `transfer_progress` com esse UUID. O resultado tem a forma `{"phase":"transferring","completed":1,"total":2}`. Em `preparing` os contadores começam a zero. Cada bloco conta uma vez após o servidor aceitar o envio ou após a verificação do bloco recebido. Podem faltar a validação do ficheiro completo e a gravação local mesmo quando os dois números coincidem. A operação desaparece no fim e a consulta devolve -4.
3. Enviar `transfer_cancel` com o UUID para interromper a tentativa, incluindo se a app desistir antes da chamada principal. O retorno 1 indica um pedido aceite. Enquanto a fase for `cancelling`, aguardar o resultado original. O retorno 0 indica uma operação obsoleta ou em `committing`, quando já não se pode cancelar. Só o resultado -11 da chamada principal confirma o cancelamento. Conservar o rascunho e usar um novo UUID se a pessoa decidir repetir. Depois de sucesso ou de resultado incerto (-6), conferir o histórico antes de qualquer novo envio.

O cancelamento interrompe apenas os sockets XFTP da tentativa. No envio, o motor tenta apagar no operador as reservas conhecidas antes de publicar a oferta. Uma reserva sem resposta ou uma falha de limpeza pode deixar blocos cifrados no operador. Na receção, a interrupção antes da gravação conserva a cópia remota sem confirmar a descarga e não consome a abertura única. A próxima tentativa recomeça no primeiro bloco.

### Visualização e audição únicas

Em `attach`, declarar `mode` apenas para uma modalidade de uso único. Omitir sempre `preview`. O motor escolhe o nome transmitido e envia um marcador neutro para a imagem. As fotografias protegidas admitem até 8 MiB menos 16 bytes, pois o ficheiro exterior inclui o autenticador do formato 370.

| `kind` | `mode` | `allow_save` | Gesto para revelar |
| --- | --- | --- | --- |
| `image` | `view_once` | Opcional, falso por omissão | Abrir a fotografia |
| `image` | `press_to_view` | Falso | Manter premido |
| `voice` | `listen_once` | Falso | Iniciar reprodução |

O objeto `row.attachment` inclui `mode`, `allow_save`, `prepared` e `open_count` apenas nestas modalidades. `size` indica o tamanho dos bytes que o leitor vai receber. Não há miniatura. Mostrar apenas o estado em envios próprios, após cancelamento e quando `open_count` vale 1. O pedido normal `attachment` recusa todos estes anexos.

1. Por escolha explícita do destinatário, chamar `prepare_attachment` com `direction=received`, `id` e `mode` da linha. O retorno 0 indica que a cópia local foi verificada e cifrada. Esta operação não consome a abertura. Atualizar o histórico.
2. No gesto de revelação, confirmar que a sessão e a linha continuam ativas e executar `open_attachment` com os mesmos campos e um buffer de `size` bytes. A operação é local. O motor persiste o consumo antes de devolver os bytes. Um buffer curto ou falha de leitura mantém a abertura disponível. Em resultado incerto, reabrir a conversa e consultar `open_count` antes de qualquer ação.
3. Apresentar os bytes apenas durante a visualização ou reprodução autorizada. Limpar a apresentação ao fechar, trancar, mudar de conta ou passar a segundo plano. No modo de pressão, limpar também quando o dedo se levantar, inclusive se a resposta tiver chegado tarde. Só permitir guardar na visualização em curso se `mode=view_once` e `allow_save=true`. A permissão não autoriza uma segunda leitura.

## Reencaminhar mensagens diretas

Confirmar o acesso à conversa de origem e ao destino no perfil ativo. Chamar `forward` no destino com o handle de origem em `source` como string decimal, o `id` da linha, a direção `sent` ou `received` e o texto exato em `expected`. Pode ser a mesma conversa. O motor valida as duas sessões e o texto novamente com acesso exclusivo. Rejeita destinos removidos da lista, mensagens temporárias, protegidas ou eliminadas, uma edição pendente e texto enviado sem confirmação do servidor. O retorno zero confirma a gravação local. Usar `flush` no destino ao recuperar a ligação. Nunca repetir `forward` automaticamente.

Cada cópia recebe um identificador novo. O evento `x.msg.new` inclui apenas o conteúdo de texto e `forward: true` nos parâmetros. A captura indica `forwarded: true` nas linhas visíveis correspondentes. A extensão opcional `F1` de `Q1` guarda somente a direção e o identificador da cópia no registo cifrado do destino. Não guarda a autoria, a alcunha, a conversa de origem ou uma citação. As cópias admitem eliminação e recusam edição, como na [0.0.1](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Messages.hs#L538). O formato segue o [comportamento de referência](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L715) em código Rust independente. Para copiar texto entre diretas e grupos usar os [pedidos do catálogo](GROUPS.md#reencaminhar-texto-entre-conversas).

### Anexos

Usar `forward_attachment` no destino com a mesma seleção de `forward`. Passar `row.text` em `expected`, mesmo quando a legenda é vazia e a linha mostra o nome. As duas sessões têm de estar ativas e ter o mesmo `local_owner` explícito. Para acompanhar o progresso e cancelar, reservar o UUID no destino e incluí-lo em `transfer`. Não passar bytes, miniaturas, chaves ou descrições de ficheiro nesta chamada.

São elegíveis documentos, fotografias, vídeos e mensagens de voz comuns com a descrição completa e uma cópia local autenticada. O estado `ready` só indica a conclusão da descrição. O retorno -4 antes do envio indica que a cópia ou o registo local está ausente. Se for um anexo recebido, oferecer uma descarga explícita na origem com `attachment` e permitir nova tentativa com outro UUID. Nunca descarregar em nome do destinatário de um anexo enviado. A abertura única, o acesso por pressão, as mensagens temporárias e os conteúdos apagados não são elegíveis.

O motor confirma a seleção antes do envio e antes da gravação local. Gera novos identificadores, chaves de ficheiro, blocos cifrados e réplicas XFTP pelos operadores do destino via Tor. O novo `x.msg.new` inclui o conteúdo normal, o convite de ficheiro e `forward: true`, sem a citação original. O limite do envelope inclui a marca de reencaminhamento. Depois do retorno zero, chamar `flush` no destino. A entrega e a cópia em disco permanecem independentes de uma posterior eliminação na origem.

## Convites de grupo no motor Rust

O cliente usa o diretório de operadores do perfil na receção de `x.grp.inv`. Um [convite de grupo](GROUPS.md#primeiro-convite-de-grupo-pela-conversa-direta) pode ter recibo na fila da conversa direta antes de haver uma decisão sobre a adesão. O estado dessa decisão permanece no ficheiro cifrado do contacto até à recusa, limpeza ou criação da sessão de grupo. A [ABI de grupos](GROUPS.md#catálogo-de-grupos-na-abi-v3) expõe a decisão no contacto e a adesão no catálogo da conta. O campo `link` da captura continua reservado ao emparelhamento direto.

## Mensagem marcada

Ao confirmar `retract`, guardar o modo apresentado ao utilizador. Com `preferences.full_delete.for_user` ativo, enviar `{"op":"retract","id":"I","expected":"texto","full_delete":"yes"}`. A linha desaparece ao gravar e o pedido continua em fila. Para marcar, omitir `full_delete` ou enviar `"no"`. O motor recusa a seleção se o modo efetivo mudar durante a confirmação. O contacto aplica a permissão conhecida quando processa o pedido.

As linhas com `marked_deleted` mostram «Mensagem eliminada». Não usar uma captura antiga, uma prévia de citação ou uma seleção anterior para apresentar o corpo. Após `retract` é preciso chamar `flush`. Enquanto `delete_pending` está ativo, o pedido aguarda aceitação pelo destino. A aceitação não demonstra leitura nem eliminação remota. `reveal` devolve até 16 384 bytes, sem JSON nem terminador. A vista deve descartar o resultado ao sair, trancar ou trocar de sessão.

## Verificar o código de um contacto

1. Abrir o ecrã protegido do contacto em `active` e chamar `{"op":"security_code"}` com espaço para 93 bytes. O resultado positivo dá o comprimento do texto ASCII para comparação em pessoa ou por outro canal de confiança. O QR contém exatamente esse texto. A operação é local e funciona sem rede. O código nunca faz parte de `snapshot`.
2. Comparar ambos os códigos. Usar `{"op":"verify","code":"…"}` com o texto do outro aparelho, ou o código que o utilizador confirmou explicitamente ter comparado por outro canal. São aceites algarismos ASCII, com ou sem espaços ASCII, até 78 algarismos e 128 bytes. Um formato inválido devolve −1. Um código diferente devolve −10 e preserva o estado anterior. Apenas o sucesso, zero, permite mostrar a marca.
3. Reler `snapshot`. O indicador local `verified` só aparece com valor verdadeiro para a ligação ativa já verificada. Para o remover, enviar `{"op":"unverify","code":"…"}` com o código apresentado e reler. Bloquear ou eliminar o contacto apaga a marca. Nenhuma operação publica uma mensagem ou altera a marca no outro aparelho.

A representação segue a 0.0.1 (370), em `Simplex.Chat.Types.verificationCode` e `Simplex.Messaging.Agent.getConnectionRatchetAdHash`. O resumo SHA-256 dos dados públicos associados à sessão é apresentado em decimal sem preenchimento, em grupos de cinco algarismos contados da esquerda. A marca fica associada a esse resumo no registo cifrado. Os contactos de versões anteriores começam sem marca. O código identifica a ligação. Não o incluir em análises, notificações, registos ou mensagens enviadas pela própria conversa que se pretende verificar.

## Cancelar um convite

Ao ler um convite completo, dois clientes podem guardar pedidos independentes antes de qualquer deles reservar a fila do destino. Só um pode completar a operação `SKEY`. Se o destino responder exatamente `ERR AUTH` à reserva do leitor, o motor verifica a autenticação, a fila e a correlação, confere que o mesmo pedido ainda está em `joining` e termina-o localmente. O primeiro `flush` devolve -10. Consultar `snapshot` para distinguir este resultado pela fase `invalidated`, sem confirmação a repetir e com `revocation_pending` a indicar que falta remover a própria fila de resposta. A fila do autor e o pedido da outra pessoa permanecem independentes.

Uma recusa do intermediário, outra resposta de erro ou a perda da resposta à reserva deixam o pedido pendente. Ao retomar, o motor usa a mesma chave de remetente. Um erro de gravação local exige consultar de novo o estado. Esta transição automática só se aplica à reserva inicial do leitor. A aceitação do autor, as confirmações já entregues, o envio de mensagens e a eliminação de filas mantêm os seus próprios critérios.

Depois de uma decisão do utilizador, chamar `cancel` e consultar o estado antes de libertar o lugar da conversa. Um contacto ativo recusa a operação. O cancelamento apaga o convite, a apresentação e a confirmação pendente. Um reinício não volta a ativá-los.

Em `invalidated`, `revocation_pending: true` indica que ainda há uma remoção por confirmar. Usar `revoke` com a rota Tor disponível. A operação só utiliza a fila de receção do próprio convite. Após a confirmação, `revocation_pending` passa a `false` e a operação pode ser repetida sem tráfego. Uma falha de ligação ou recusa não prova que a fila foi eliminada, mesmo que o pedido anterior tenha chegado. Se o campo faltar, não presumir que o servidor confirmou a remoção.

## Bloquear um contacto

Segue a ação de bloqueio da ficha do contacto no [XauXat 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift#L680). Após confirmação explícita, chamar `block` sem argumentos na sessão ativa. A ação é irreversível para esta ligação. Um novo convite pode criar outra. Não usar como proibição global de uma pessoa.

O sucesso local grava a fase `blocked`, o nome, a imagem, o histórico e a credencial de remoção da fila de receção. O novo estado deixa de conter a sessão de transporte, os pacotes pendentes, a publicação do perfil e as credenciais de envio. Permite consultar, revelar texto marcado e apagar localmente. Os envios em fila passam a não enviados na vista, as tentativas sem confirmação continuam de resultado incerto. Um envio já em curso pode ter chegado ao contacto. A operação não envia uma notificação de bloqueio.

Ler `revocation_pending` após uma falha ou reinício. Com o valor verdadeiro, usar `revoke` pela rota Tor antes de assinalar a remoção remota como confirmada. Um erro de rede deixa a ligação bloqueada neste aparelho. A remoção no servidor pode ficar sem confirmação se a resposta se perder. As versões anteriores que não reconhecem esta fase devem preservar o ficheiro e recusar a abertura.

## Nome local do contacto

Em `active` e `blocked`, o campo opcional `local_alias` é o nome atribuído apenas neste dispositivo. Se faltar, usar `""` como valor de `expected`. Comparar pelo UTF-8 exato. Em caso de mudança concorrente, atualizar a vista e deixar o utilizador decidir se ainda quer editar. O campo `name` continua a representar o nome do perfil do par. A ficha pode assim mostrar os dois em separado.

O nome local aceita até 1024 bytes UTF-8 após retirar espaços Unicode das extremidades. São recusados caracteres de controlo, os separadores U+2028 e U+2029 e os controlos de escrita bidirecional U+061C, U+200E, U+200F, U+202A a U+202E e U+2066 a U+2069. Um nome só com espaços equivale a remover o nome local.

O prefixo opcional `L1` fica dentro do registo cifrado do contacto, separado das publicações de perfil. Não há pacote a enviar, pedido de sincronização ou alteração da fotografia. Limpar ou apagar a conversa e bloquear o contacto preservam o nome local. Apagar o contacto retira-o também do estado terminal.

## Apagar automaticamente

Em `active` e `blocked`, o campo `local_retention` de `snapshot` inclui a opção atual `choice`, uma autorização descartável `expected` e a próxima remoção local prevista `next_at` em segundos Unix ou `null`. O prazo é específico desta conversa no aparelho. A escolha `default` usa a regra da conta, atualmente sem limite. A escolha `never` desativa expressamente este prazo. Os restantes valores são as cadeias `900`, `1800`, `3600`, `18000`, `86400`, `604800`, `2592000` e `31536000`, em segundos.

Avisar que a mudança pode apagar imediatamente mensagens e anexos locais. Após confirmação e nova verificação do acesso ao perfil e à conversa, enviar `{"op":"local_retention","choice":"900","expected":"<expected>"}` com o valor original. Não guardar nem registar a autorização. Consultas sem mudanças mantêm o valor. Uma mensagem entretanto recebida, uma mudança do conteúdo ou uma sessão reaberta exigem nova seleção. Em resultado incerto, reabrir e reler antes de propor outra mudança.

O resultado zero confirma a gravação da regra e a remoção das linhas elegíveis no mesmo registo cifrado. Voltar a ler a conversa após o pedido e ao atingir `next_at` enquanto visível. O motor também aplica o prazo ao reabrir o registo, antes de o consultar e nas escritas. O campo opcional `H2` está ausente nos registos de origem e quando se usa `default`.

A idade conta desde a criação local ou a hora original de receção no servidor. Mensagens antigas sem hora conhecida conservam-se. No contacto ativo, o envio, a edição, a reação ou a transferência pendente mantêm os dados necessários até à resolução. As mensagens temporárias conservam em separado a sua própria expiração. O prazo local não inicia a leitura de uma mensagem temporária. Esta escolha não envia comandos ao par, dispensa `flush` e não altera as regras de grupos ou cofres.

Uma mensagem recebida em direto ou um anexo à espera da continuação da descrição XFTP têm uma margem fixa de 15 minutos após o prazo local num contacto ativo. A conclusão ou cancelamento repõe imediatamente o prazo original. A margem termina mesmo sem a última parte, sem renovação por cada atualização. Este limite aplica-se à montagem da descrição e não depende de o utilizador descarregar o ficheiro.

## Limpar a conversa

A aplicação deve avisar que esta ação é irreversível e afeta apenas este aparelho. A ação preserva o contacto, a fotografia, a ligação ativa ou o bloqueio e qualquer remoção pendente da fila. Não exige rede. Uma mensagem por enviar, sem tentativa anterior, também é eliminada.

1. Obter `snapshot` na sessão do titular da conversa. Em `active` ou `blocked` com linhas ou avisos de mudança de nome e sem envios inseguros, `clear_token` contém 32 bytes aleatórios em Base64 padrão com preenchimento. Sem esse campo, não iniciar a operação. O valor pertence apenas ao modelo privado em memória. Nunca o guardar, mostrar ou registar em logs.
2. Fixar a sessão, o perfil, a conversa, o âmbito de acesso e o valor original antes de pedir o PIN. A aplicação de confiança é responsável pela validação do PIN e pela autorização de acesso à conversa, incluindo quando está trancada. Descartar a seleção se a aplicação bloquear, mudar de perfil, sessão ou conversa, ou perder autorização.
3. Após confirmar o PIN e revalidar o titular e o destino, enviar apenas `{"op":"clear_history","expected":"<clear_token>"}`. Não substituir o valor original por um mais recente. O motor rejeita campos adicionais, incluindo o PIN. O token confirma a seleção e não comprova a autenticação do utilizador.
4. Com resultado zero, descartar texto, versões, avisos de mudança de nome, seleções, citações, pesquisa e contadores antigos. Voltar a ler a conversa, pois podem já ter chegado mensagens posteriores. A limpeza não requer `flush`. A entrega de recibos anteriores segue o fluxo normal.

O token mantém-se entre capturas iguais, expira ao fechar a sessão e é consumido quando o motor verifica o pedido na conversa. O motor compara o estado integral no mesmo acesso exclusivo que grava a alteração. Uma mensagem, edição, reação ou outra alteração persistida pode invalidar a seleção. Um pedido obsoleto ou inválido devolve -1. Se entretanto há um pacote de texto, edição, reação ou marcação por confirmar ou um envio com resultado incerto, o motor recusa a ação com -10. Em Swift correspondem a `PairedFailure.invalid` e `PairedFailure.refused`. Em -5 a gravação falhou. Em -6 fechar, reabrir e conferir o resultado. Em caso de erro nunca repetir automaticamente. Para voltar a tentar, obter uma nova captura e novo consentimento.

## Apagar a conversa

Uma conversa ativa e visível pode incluir `delete_token` mesmo sem mensagens. O valor tem o mesmo formato que `clear_token`, com 32 bytes aleatórios em Base64 padrão e preenchimento. Cada ação tem o seu próprio token. Um pedido com o token da outra ação é inválido. Sem `delete_token` a aplicação não deve iniciar esta operação.

1. Fixar a seleção, a sessão e a ação antes da confirmação, aplicar as verificações de PIN e titular de [Limpar a conversa](#limpar-a-conversa) e verificar que o destino continua ativo e autorizado. O cliente é responsável pela restrição de acesso a conversas trancadas.
2. Na mesma sessão, enviar apenas `{"op":"delete_chat","expected":"<delete_token>"}`. O motor grava a limpeza e a remoção da lista em conjunto. Não envia pedidos ao contacto ou ao servidor. Não chamar `flush` por causa desta ação.
3. Reler `snapshot`. Uma conversa removida tem `phase` igual a `active`, `chat_deleted` igual a `true` e `rows` vazia. Omitir essa conversa da lista de conversas e manter a ligação acessível em Contactos. A ausência de `chat_deleted` equivale a falso. Uma conversa vazia só por ter sido limpa continua na lista.
4. Continuar a receber mensagens. Uma nova mensagem guardada, incluindo uma colocada em fila sem rede, repõe a conversa. Mesmo que essa linha seja apagada entretanto, a conversa permanece visível. Recibos, alterações de perfil e retransmissões de mensagens apagadas mantêm a conversa fora da lista.

Os tokens identificam uma revisão exata do ficheiro autenticado. Qualquer gravação posterior pode exigir nova confirmação, mesmo se o conteúdo apresentado voltar a ser o mesmo. Ao usar um token válido, o motor consome as autorizações dessa captura. Os erros de seleção, envio pendente e armazenamento seguem os códigos de `clear_history`. Em resultado incerto (-6), fechar e reabrir a sessão, consultar o estado e evitar presumir sucesso ou falha. Nunca repetir o pedido automaticamente.

## Apagar o contacto

1. Em `active` ou `blocked`, o campo `contact_token` de `snapshot` contém 32 bytes aleatórios em Base64 padrão com preenchimento. Também está disponível com a conversa vazia, fora da lista ou com pacotes por confirmar. Usar só na sessão que o emitiu e só para esta ação. Guardar o valor original em memória privada durante a confirmação.
2. Avisar que o contacto e as mensagens serão eliminados neste dispositivo e que um envio em curso pode já ter chegado. Depois de confirmar o PIN e revalidar a sessão, o titular, o destino e o acesso, enviar apenas `{"op":"delete_contact","expected":"<contact_token>"}`. O pedido não inclui o PIN, a identidade da fila nem opções de notificação do contacto.
3. O resultado zero confirma a gravação local, possível sem rede. Descartar a vista e os dados locais associados à conversa. Voltar a ler `snapshot`. A fase passa a `invalidated`, com `contact_deleted` igual a `true`, sem nome, fotografia, convite, mensagens ou tokens. Este indicador mantém-se após reinício e revogação até a aplicação substituir o espaço local da conversa. Convites inválidos ou cancelados não incluem esse indicador.
4. Se `revocation_pending` for verdadeiro, manter o espaço reservado. Usar `revoke` com Tor disponível para tentar remover a nossa fila. Não chamar `flush` para apagar um contacto. Um contacto bloqueado pode já ter concluído a revogação e devolver `revocation_pending` falso desde o início.
5. Se o servidor não confirmar a remoção, manter a pendência. A alternativa «Remover deste dispositivo» exige consentimento explícito após explicar que se perde a capacidade de remover a fila, que pode continuar no servidor. Só nessa situação enviar `{"op":"forget_contact"}` sem argumentos. A operação não envia tráfego. O resultado zero descarta a credencial pendente e grava `revocation_pending` falso, sem confirmar a eliminação no servidor. Nunca executar esta opção automaticamente após um erro, perda da resposta ou reinício.

Antes de reutilizar o espaço, confirmar `contact_deleted` verdadeiro e `revocation_pending` falso, retirar o rascunho e o marcador local de leitura do âmbito anterior. Se faltar qualquer indicador, não inferir que este percurso terminou. Uma seleção obsoleta ou campos inválidos devolvem -1. A tentativa de desistir sem uma revogação pendente de contacto apagado devolve -10, incluindo nos convites cancelados. Em -5, preservar a vista confirmada e consultar a gravação. Em -6, fechar e reabrir antes de decidir o que mostrar. Nunca repetir uma decisão destrutiva sem novo consentimento.

## Verificação

`cargo test --frozen -p xauxat-api --features direct` inclui validação da configuração, revogação, chave e reabertura offline. A opção native TLS precisa de OpenSSL e do SDK da plataforma. Ver também [a integração do relay](../transport/RELAY.md) e [o estado do contacto](CONTACT.md). A interoperabilidade com operadores externos, a compilação no Xcode e o ensaio entre dispositivos continuam a exigir validação.
