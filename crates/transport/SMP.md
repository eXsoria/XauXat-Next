# M1 · Formato dos blocos SMP

[#11](https://github.com/eXsoria/XauXat-Next/issues/11) e [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P02, P03, P05 e P13.

Código Rust próprio sem dependências adicionais. O módulo `smp` implementa uma parte do formato binário do cliente regular. Só transforma bytes em memória. Não abre sockets, cria circuitos ou autoriza ligações.

## Sequência e fronteiras de confiança

1. O transporte futuro deverá usar a rota Tor verificada, TLS com ALPN `smp/1` e a identidade esperada do operador. Passar o bloco inicial e a ligação de canal TLS a `Session::negotiate`. O módulo verifica comprimentos e igualdade do identificador de sessão, escolhe a maior versão comum no intervalo 17–23 e exige um verificador externo da cadeia, assinatura e chave do servidor. Esse verificador só pode devolver a chave pública efémera do cliente depois de validar o servidor e preparar a cifra de transporte. O codec trata o DER como opaco. Os blocos iniciais medem 16 384 bytes.
2. `Session::request` prepara PING, NEW com subscrição de uma fila de mensagens, SUB e ACK. O agente deve gerar uma correlação aleatória nova de 24 bytes por pedido, exigir autorização para todos exceto PING e emitir ACK apenas depois de guardar a mensagem. A sessão entra nos bytes autorizados e fica implícita no pedido transmitido. Aplicar a cifra autenticada de transporte sobre o resultado de `inner_block` (16 368 bytes) antes do envio.
3. `Session::responses` recebe apenas o bloco já autenticado e decifrado. Valida o lote completo de PONG, IDS, SOK, MSG, OK, ERR, END ou DELD. `Response::matches` compara sessão, correlação, fila e tipo de pedido. O agente deverá consumir cada pedido uma só vez, tratar eventos sem correlação apenas nas subscrições ativas e invalidar a sessão ao perder a rota. Erros não autorizam reenvio automático.
4. SKEY e SEND seguem uma API separada. `proxy_payload` usa a sessão de destino previamente autenticada em PKEY e prepara 16 226 bytes para a cifra do pedido PFWD. Não há conversão destes comandos em pedidos diretos. O conteúdo de SEND já tem de chegar cifrado pelo agente. Este subconjunto só cobre filas protegidas com autorização.

## Referência e testes

A [especificação SMP](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/protocol/simplex-messaging.md) foi confrontada com o comportamento de referência da mesma revisão nos módulos [Transport](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport.hs), [Protocol](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Protocol.hs) e [Client](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Client.hs). A implementação de referência anuncia a versão 23. Considerámos a informação opcional do servidor desde v21, o marcador de ausência da assinatura de serviço nos comandos autorizados e os 16 bytes de metadados reservados no corpo de receção.

Executar `cargo test --frozen -p xauxat-transport --test smp`. Os exemplos binários são sintéticos e independentes do codificador. Usam substitutos para as operações externas. Cobrem recusa de versões e identidades, subscrição seguida de mensagem assíncrona, limites e rejeição de lotes truncados.

## Relay obrigatório em SMP v23

O percurso de envio por relay implementa o [formato de proxy SMP](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/protocol/simplex-messaging.md#proxying-sender-commands). A versão 23 usa um nonce de resposta explícito. O cliente recusa versões inferiores neste percurso, inclusive se a gama anunciada em PKEY for alterada. O enquadramento de receção para filas locais continua a suportar 17–23.

1. Abrir a sessão com um proxy onion previamente validado por Tor. `Session::proxy` cria PRXY com um único destino onion, porta explícita e impressão digital distinta da do proxy. A palavra-passe opcional pertence ao proxy. A política de operadores e a validação do endereço onion completo competem ao gestor externo.
2. Validar o PKEY através de `ProxyRequest::accept`. O fornecedor de confiança tem de verificar a cadeia e a assinatura da chave X25519 do destino contra a impressão digital esperada. A ligação devolvida fica associada a esta sessão de proxy.
3. `Relay::forward` prepara PFWD. Usar uma correlação aleatória nova por pedido. O fornecedor deve gerar uma chave efémera nova e cifrar o lote já preenchido com o nonce v23 fornecido. O módulo só aceita 16 242 bytes cifrados. A chave privada e o segredo partilhado ficam no fornecedor, que devolve o contexto para abrir a resposta. Os blocos PRXY e PFWD precisam ainda da cifra de transporte antes de sair.
4. `Forward::finish` consome o contexto uma vez. Verifica a sessão e a correlação exteriores, requer uma abertura autenticada de PRES e confirma um único OK interior para a mesma correlação e fila de envio. O [servidor de referência](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Server.hs#L2176-L2236) distingue erros do proxy dos erros do destino. Uma falha nunca autoriza saída direta, reenvio automático ou confirmação de leitura.

Executar `cargo test --frozen -p xauxat-transport --test relay`. Os testes de formato usam dados sintéticos e fornecedores simulados. Falta integrar o transporte, a seleção de operadores, a política Tor, as bibliotecas de cifra reais e testar os blocos com o cliente e o servidor de referência em ambiente autorizado. Não há prova de interoperabilidade de rede, entrega ou segurança de produção.
