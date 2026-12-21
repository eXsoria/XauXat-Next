# M1 · Mensagens internas do agente

[#12](https://github.com/eXsoria/XauXat-Next/issues/12), [#14](https://github.com/eXsoria/XauXat-Next/issues/14) e [#15](https://github.com/eXsoria/XauXat-Next/issues/15) · P03 e P05.

Este subconjunto trata os corpos privados de uma conversa direta já estabelecida. Os bytes produzidos são internos à sessão ponta a ponta. Nunca fornecer estes bytes ao router, a `SEND` ou ao proxy sem as camadas de cifra do protocolo. A leitura assume que o agente autenticou e decifrou a mensagem para a conversa em causa.

- `agent::hello` produz a mensagem de controlo HELLO. Não executa o convite nem a confirmação.
- `agent::text` recebe o resultado de `chat::prepare`. Cada mensagem leva o número sequencial do remetente e a referência à mensagem precedente da mesma direção. O resumo é calculado sobre os bytes originais do agente.
- `agent::receipts` aceita um lote de referências de mensagens recebidas. O formato atual exige informação de recibo vazia. Antes de marcar uma entrega, o chamador deve verificar o número **e** o resumo da mensagem enviada na conversa correspondente. Um recibo de entrega não demonstra leitura.
- `agent::decode_authenticated` distingue continuidade, repetição, mensagem antiga, salto e divergência. Só um resultado `Next` indica continuidade. Os restantes exigem reconciliação pelo gestor da sessão, sem alterar automaticamente a posição ou a fila. Após a confirmação de uma ligação, inicializar cada direção com o estado negociado. Só usar `None` para uma cadeia vazia.

O módulo não guarda a posição, não envia nem confirma automaticamente. Faltam negociação de sessões, cifra e persistência conjunta de chaves, contadores, mensagens e histórico. O limite local do corpo de chat não dispensa o controlo final do tamanho pela sessão negociada.

Implementação própria a partir da [descrição do agente](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/protocol/agent-protocol.md). Conferidos [campos e tipos](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs#L939-L1226), [codificação de tamanhos e inteiros](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Encoding.hs) e [referência de envio](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent.hs#L2570-L2585). Dependências adicionais de RustCrypto, sha2 e digest 0.11.3, MIT ou Apache-2.0, sem novos scripts de compilação.

Após `cargo fetch --locked`, executar `cargo test --frozen -p xauxat-api --test agent`. Os testes são locais e sintéticos, incluindo uma troca de texto e recibo, comparação com um resumo de referência, repetição, lacunas e recusa de lotes incompletos.
