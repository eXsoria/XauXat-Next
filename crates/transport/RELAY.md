# Encaminhamento privado SMP

#11, #55 · P02, P03, P05. O módulo `smp::relay::provider` funciona com `smp-tls` e uma sessão v23 estabelecida por Tor com o proxy. O destino da fila tem uma identidade distinta. O módulo não abre sockets.

1. Obter o router de destino validado e a credencial do proxy, se existir. Criar `Pending::start` e enviar `request()` pela ligação ao proxy. A resposta PKEY deve corresponder ao pedido.
2. Consumir a operação com `accept`. O fornecedor verifica a cadeia apresentada pelo destino, o resumo SHA-256 do emissor imediato fixado, a finalidade de servidor e a assinatura Ed25519 ou Ed448 da chave X25519. Usa uma lista de confiança isolada e exige a mesma ordem da cadeia validada. A autorização da rota termina com a sessão do proxy.
3. Para uma fila de mensagens nova, usar `Route::secure` e enviar `Transfer::request`. Só depois de `Transfer::finish` confirmar SKEY enviar a confirmação pelo mesmo mecanismo com `Route::send`. O motor deve conservar o estado do remetente e da fila de saída até obter a confirmação de cada comando.
4. Cada PFWD usa uma chave efémera própria, uma correlação aleatória e a transformação do nonce prevista na versão 23. Apenas uma resposta PRES autenticada e associada à operação, fila e sessão corretas confirma o comando. Uma falha nunca autoriza o acesso direto ao destino. A entrega ao destinatário continua dependente de um recibo de agente.

## Pedidos para um endereço pessoal

O analisador `invitation::parse_contact` admite uma única fila pública SMP 4 num operador da configuração local. Verifica a impressão digital, o endereço onion e a porta. Exige um endereço pessoal longo com uma versão de agente compatível (7 ou 8) e recusa `data`, campos de convite privado e filas com autenticação de remetente. O analisador dos convites de utilização única permanece separado.

Para este destino, `Outbox::request_contact` segue o formato de [sendInvitation da versão usada na 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent/Client.hs#L1916-L1927). Cada tentativa protege o mesmo pedido de agente com uma chave de fila efémera. A fila pública recebe um `SEND T` sem assinatura de remetente através de PFWD autenticado. A fila é reutilizável e não deve receber `SKEY`. A fila privada de resposta continua a exigir `SKEY` e envios assinados.

O teste local `contact_request_is_one_unsigned_send_inside_the_authenticated_proxy` verifica o destino, o corpo recebido por uma fila sintética, o formato de autorização e a resposta protegida. A prova não utiliza endereços de pessoas nem de serviços reais.

## Receção de pedidos num endereço pessoal longo

`Worker::create_contact_queue` pede `QRContact Nothing` e exige `IDS` no mesmo modo, de acordo com o [protocolo SMP](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Protocol.hs). A credencial do endereço tem formato local distinto da credencial de uma conversa e deve ser persistida antes de se mostrar o link.

`Worker::subscribe_contact` reutiliza o canal Tor e a validação de metadados do broker. Processa a chave efémera de cada remetente separadamente. Um envelope público inválido é descartado depois de validar a entrega do broker. Para um pedido de agente v7 ou v8, só envia ACK quando o motor confirma que guardou o pedido, reconheceu uma repetição ou decidiu recusá-lo. Perante falha de armazenamento ou de autenticação do broker descarta a sessão e deixa a entrega por confirmar.

A prova local `address_inbox_accepts_two_independent_senders_and_never_promotes_a_peer` cobre a criação, a reabertura e dois remetentes separados por um pacote inválido. Confirma também a ausência de ACK quando o motor não consegue guardar o pedido.

## Consulta de endereço curto

Para a variante pessoal `/a#`, `Outbox::lookup_contact` envia `LGET` ao destino aprovado pelo mesmo proxy. A consulta inclui apenas o identificador do link. A chave do fragmento e o perfil local ficam no cliente. Depois da resposta correlacionada `LNK`, o motor valida os dois blocos, as assinaturas da chave raiz, a ligação ao fragmento, o operador e o identificador da fila. Só aceita uma fila pessoal direta sem delegações, relays ou dados de grupo. A consulta de um contacto não reserva a fila nem usa a credencial `LKEY` dos convites de utilização única.

O formato segue a [resolução de endereços no agente](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent.hs#L1145-L1186) e a [leitura dos dados assinados](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Crypto/ShortLink.hs). A prova sintética `personal_lget_checks_the_public_queue_and_both_signatures` cobre uma consulta pelo proxy, assinatura incompatível, identificador de fila incorreto e recusa de ligações sem entrega direta.

## Evidência e limites

Formato verificado contra [Client.hs](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Client.hs#L1130-L1154) e [Server.hs](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Server.hs#L2185-L2208).

`cargo test --frozen -p xauxat-transport --features smp-tls --lib relay::provider` cobre uma cadeia de três certificados, assinatura Ed448 da chave do destino, comandos SKEY e SEND assinados, resposta cifrada do destino, rejeições, alteração do conteúdo e sessão errada. O destino e a ligação são sintéticos. Falta validação numa rede autorizada com proxy e destino reais.

## Utilização pelo motor

`driver::Worker` usa a opção `smp-tls` e recebe a mesma instância de TorGate que o proprietário do ciclo de vida pode revogar. Executar numa tarefa de rede. O bloqueio do TorGate não é mantido durante o acesso à rede.

- `create_queue` executa NEW e verifica IDS numa ligação dedicada. Persistir Recipient antes de divulgar a fila. Não repetir automaticamente uma criação de resultado incerto.
- `create_short_invitation` cria uma fila de uma utilização na mesma ligação Tor com uma oferta híbrida v8. Segue o formato de `prepareLinkData` e `Crypto.ShortLink` do simplexmq. O operador recebe o identificador do remetente e dois blocos cifrados. A prévia de perfil fica vazia. Antes de divulgar o convite, guardar a fila, a oferta privada e o link juntos no armazenamento cifrado. Não repetir um NEW de resultado incerto.
- `subscribe` abre uma nova subscrição. Chamar `Inbox::receive` em ciclo. Só devolver verdadeiro depois de autenticar e persistir a entrega. Perante qualquer erro descartar a ligação e recuperar do estado durável.
- `relay` abre uma ligação ao intermediário, recusando a mesma impressão digital ou o mesmo onion do destino. Usar `secure`, `confirmation` e `message` por ordem. O sucesso significa que o destino aceitou o comando. Nunca recorrer a uma ligação direta se o intermediário não suportar onion.
- Para distinguir o consumo de um convite na primeira reserva, `Outbox::claim_sender` faz a operação `SKEY` e devolve `SenderClaim::Secured` apenas perante `OK`. Só `ERR AUTH` na resposta autenticada do destino com a mesma correlação e fila produz `SenderClaim::Denied`. Uma resposta do intermediário, um erro diferente, um pacote inválido ou a perda da ligação devolvem erro. A operação `secure` continua a representar toda a recusa como erro.

O teste local de NEW e IDS atravessa SOCKS e TLS, verifica a assinatura da criação e devolve uma fila sintética. Não demonstra a disponibilidade de operadores nem o encaminhamento onion no exterior.
