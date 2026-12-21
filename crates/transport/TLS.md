# M1 · TLS e autenticação do router SMP

[#11](https://github.com/eXsoria/XauXat-Next/issues/11) e [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P02, P03, P05. Implementação independente sobre a biblioteca mantida [rust-openssl](https://docs.rs/openssl/0.10.83/openssl/).

A funcionalidade Cargo `smp-tls` de `xauxat-transport` acrescenta `Tunnel::connect_smp`. Executar num trabalhador, após a validação do circuito Tor e a abertura de um túnel onion pelo SOCKS local. Entregar a impressão digital de 32 bytes obtida de uma configuração ou convite de confiança. O gestor continua responsável pela validação dos operadores e pelo cancelamento. Não há DNS, SNI, transmissão direta ou comunicação com operadores nos testes.

- TLS 1.3, ALPN `smp/1`, X25519, ChaCha20-Poly1305 e assinaturas Ed25519 ou Ed448. Sessões novas, sem retoma. A confiança vem da impressão SHA-256 do certificado de identidade, segundo elemento da cadeia de 2 a 4 certificados na implementação de referência. Só a raiz privada autoassinada pode ser aceite com base nessa impressão. O OpenSSL valida a cadeia e o cliente exige que corresponda à lista apresentada.
- O identificador de sessão é a mensagem Finished do cliente. Um exporter TLS não é equivalente. O primeiro bloco SMP tem de conter o mesmo identificador e a mesma cadeia. Verificamos a assinatura EdDSA do SPKI X25519 com a chave da folha TLS. O cliente gera uma chave efémera e entrega o segredo partilhado e o Finished ao inicializador de cifra de transporte, por esta ordem.
- O inicializador de confiança tem de devolver um fornecedor de `BlockCipher` para a negociação terminar. Uma falha de ligação, de cifra ou de leitura do lote fecha a ligação. Nenhum bloco de aplicação pode ser transmitido diretamente pela API. Os dados das mensagens têm ainda de passar pela sessão ponta a ponta. O transporte não confirma automaticamente nenhuma entrega.

## Validação

Após `cargo fetch --locked`, executar `cargo test --frozen -p xauxat-transport --features smp-tls --test tls`. Requer compilador C, make e Perl nativo para a versão vendorizada de OpenSSL ou uma instalação de desenvolvimento compatível com `OPENSSL_NO_VENDOR=1` e `OPENSSL_DIR`. A compilação Apple com esta funcionalidade exige o SDK da plataforma em Xcode. A compilação normal sem esta funcionalidade não inclui a biblioteca TLS.

Os testes geram chaves e certificados efémeros em memória e utilizam um servidor SOCKS e TLS sintético em loopback. Verificam a negociação, recusa de impressão diferente, assinatura de certificado inválida, ausência de ALPN, identificador de sessão ou assinatura de chave incorretos e recusa de cifra antes de escrever. O ensaio local usou o fornecedor OpenSSL dinâmico em Windows. Faltam o ensaio com Tor em aparelho, a validação com o servidor de referência e a qualificação da distribuição do binário nativo.

## Proveniência

Ver [perfis TLS e Finished](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport.hs#L370-L397), [negociação](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport.hs#L784-L806), [identidade e cadeia](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport/Shared.hs#L29-L55) e [assinatura da chave](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto.hs#L1213-L1232). Sem código do cliente oficial.

`Cargo.lock` fixa openssl 0.10.83 (Apache-2.0), openssl-sys 0.9.119 (MIT), openssl-src 400.1.0+4.1.0 (MIT ou Apache-2.0, [OpenSSL](https://openssl-library.org/source/license/) Apache-2.0) e auxiliares. A política limita a ligação nativa nova a openssl-sys e os scripts adicionais a openssl-sys e openssl. Rever atribuições e formas de ligação da build final em #3 e #43.
