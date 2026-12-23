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

## Retoma após o emparelhamento

`contact::durable::Thread` guarda uma conversa estabelecida numa pasta exclusiva com uma chave própria do Keychain. O estado da sessão, as referências, o histórico, os identificadores de pacotes processados e os envelopes cifrados pendentes são autenticados e publicados na mesma substituição atómica. O limite do ficheiro reserva 180 000 bytes para os metadados e até oito pacotes pendentes. Se a fila de recibos encher, escoar a saída antes de retomar a receção.

- `enqueue` guarda texto local. `next_packet` prepara uma vez e volta a fornecer os mesmos bytes após reinício. O adaptador SMP aplica a caixa exterior com nonce novo a cada tentativa.
- `accepted` exige o pacote original e o OK correlacionado do destino. Apenas um recibo autenticado para a referência completa indica entrega.
- `receive` permite ACK do servidor apenas em caso de sucesso. Um duplicado já gravado devolve falso. Uma falha de escrita obriga a manter a mensagem no servidor e a reabrir em caso de resultado incerto.

Nunca restaurar uma cópia antiga da sessão. Excluir a pasta de backups.

## Respostas a mensagens de texto · P04 e P05

A referência de `x.msg.new` inclui identificador, direção do ponto de vista do remetente e data UTC. A data é a da criação local ou primeira receção. Para um alvo antigo sem data conhecida, o campo obrigatório no fio leva a hora da citação. A data do alvo antigo no histórico continua ausente.

O motor confirma o texto selecionado antes de publicar uma resposta. Prepara as mensagens que já estavam na fila pela ordem de criação e inclui o pacote da resposta na mesma gravação. Se os oito lugares não chegarem ou se o corpo completo exceder 13 380 bytes, a operação falha sem confirmar uma nova linha. Esperar que a fila escoe ou reduzir o texto. Não reenviar uma versão alterada da citação.

O bloco Q1 guarda horas de chegada, identificadores, direções e resumos locais de comparação, até 39 942 bytes por conversa. Apenas uma versão local que corresponda a uma mensagem anterior na conversa pode ser exibida como citação. O texto citado no pacote recebido nunca substitui o histórico. A data de chegada não muda na repetição do pacote. A leitura de sessões anteriores sem Q1 mantém-se. Para reabrir após uma gravação com Q1, usar um motor compatível.

Os testes `contact::durable::reply_tests` verificam enfileiramento, reinício, edição posterior, proteção, ausência de uma versão, autoria e repetição. O laboratório misto compara os dois sentidos com os identificadores persistidos pela CLI.

## Edições de texto · P04 e P05

A operação `edit` usa o identificador original, o texto que estava à vista no início da edição e o novo texto. Só admite mensagens próprias aceites pelo servidor, dentro das primeiras 24 horas desde a criação registada pelo motor. As linhas de versões anteriores à gravação da data continuam legíveis sem receber uma janela artificial de edição. Um `x.msg.update` enviado guarda a alteração e o pacote pendente numa única operação. Uma correção recebida afeta apenas a direção recebida. Os recibos tardios do original preservam a correção.

O formato E1 reserva até 256 KiB adicionais por conversa para datas, indicadores e versões anteriores. Pode conservar até 16 textos anteriores por linha. Quando uma linha ultrapassa esse número, perde a versão anterior mais antiga. Ao atingir o limite conjunto, a linha que ocupa mais espaço em versões anteriores perde a mais antiga até caber. A vista deve indicar que o histórico é parcial. A redução preserva o texto atual, a fila e os marcadores de repetição. O número de entradas da conversa e o limite de marcadores de pacotes permanecem os do protótipo.

O teste `long_edits_still_allow_a_following_message_after_restart` reproduz 73 edições de uma linha de 12 000 bytes. Verifica a última versão, a reabertura, a repetição do pacote inicial e a mensagem seguinte com recibo. A matriz mista compara o identificador antes e depois de uma correção na CLI. O motor antigo não interpreta o novo bloco E1. Para recuperação, preservar os dados e usar uma versão com suporte a esse bloco.

## Fotografia recebida · P01 e P04

O motor lê a fotografia da apresentação inicial nos dois sentidos e de cada novo perfil completo `x.info` autenticado, incluindo a forma comprimida. A falta de imagem, um valor nulo ou um formato inválido mostram o avatar padrão. O nome inicial mantém-se. Uma atualização de perfil avança a sequência sem criar linhas de conversa nem recibos de texto.

O nome e a fotografia local seguem dentro das confirmações cifradas e das atualizações de perfil, nunca no convite partilhado. O marcador opcional `U1` antes da fase guarda o resumo da última fotografia publicada ou enfileirada. `U0` impede enviar atualizações do perfil principal a uma identidade privada. A remoção num perfil normal omite ambos os marcadores. As conversas sem estes campos continuam a abrir. A build 374 não lê conversas com os novos marcadores. Não tentar reverter o motor reutilizando históricos mais recentes.

Os ficheiros da 373 abrem sem conversão. Essa versão descartava a foto, pelo que uma conversa existente precisa de receber um novo perfil do contacto para a mostrar. A imagem binária e os identificadores de eventos de perfil ficam no sufixo opcional `P1` da mesma gravação cifrada. Depois de gravar o sufixo, a 373 já não consegue abrir esse ficheiro, mesmo após a remoção da foto. Manter a versão atualizada e nunca substituir os dados por uma cópia anterior.

A tabela de eventos de perfil evita que uma repetição noutro pacote restaure uma fotografia antiga. Cada pacote continua a ocupar uma das 512 entradas gerais. A reserva de 180 000 bytes permite uma foto de tamanho máximo e até 256 atualizações distintas mesmo com histórico, filas e referências no limite. O motor aceita mais atualizações enquanto houver espaço. Se o conjunto exceder o tamanho do ficheiro, descarta apenas a imagem e preserva a sessão, as mensagens e todos os identificadores. O próximo perfil completo pode voltar a fornecer a fotografia.

## Edições de texto recebidas · P04 e P05

O motor interpreta `x.msg.update` em conversa direta segundo o formato de `Protocol.hs` e `Library/Commands.hs` da referência XauXat 141caa446. O identificador exterior identifica a edição. O `params.msgId` identifica a mensagem recebida do contacto nesta conversa. Apenas texto simples é elegível. Um alvo desconhecido ou exclusivamente local é ignorado, sem criar mensagens. Uma edição válida preserva posição, direção e identificador. A próxima captura da ABI v3 e a pesquisa sobre essa captura usam o texto atualizado.

A atualização, a sessão e a proteção contra repetição são gravadas juntas antes de autorizar o ACK. Não há recibo de entrega para edições. Uma edição nova utiliza duas das 512 entradas de deduplicação da conversa, uma para o pacote e outra para o identificador do evento. A primeira alteração de cada texto reserva mais duas entradas cifradas para identificar a linha editada e verificar o conteúdo original pelo seu resumo. Uma retransmissão do original num novo pacote recebe o recibo sem desfazer a edição. Conteúdo diferente sob o mesmo identificador continua a ser recusado. Um reenvio no mesmo pacote não consome espaço adicional. A tabela cheia suspende a receção, tal como o limite de histórico. Os formatos de ficheiro e da ABI mantêm-se.

O [ensaio misto](../../lab/interop/mixed.py) edita uma mensagem anterior na CLI, compara todas as linhas após a reabertura e verifica a mensagem e o recibo seguintes. Os [testes do motor](src/contact/durable/edit_tests.rs) cobrem também falha de escrita, pacote adulterado e repetição depois de uma segunda edição.

Ficam de fora o envio de edições, versões anteriores e indicador de edição na interface, grupos, multimédia, mensagens temporárias e em direto. Pedidos fora do formato suportado e lacunas na sequência do agente continuam a bloquear a confirmação e podem impedir a leitura de mensagens posteriores nestes casos. Ver #19 e #15.
