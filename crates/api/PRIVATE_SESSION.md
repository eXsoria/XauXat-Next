# M1 · Sessões privadas de texto

[#12](https://github.com/eXsoria/XauXat-Next/issues/12) e [#15](https://github.com/eXsoria/XauXat-Next/issues/15) · P03 e P05. Implementação independente e experimental do percurso híbrido ordenado da versão 3. Sem negociação para uma versão inferior.

- `Offer::create` separa a parte pública da proposta das chaves locais. `Proposal::from_invitation` lê uma proposta completa com chaves X448 e SNTRUP761. Aceitar um convite consome a oferta local apenas após autenticação da confirmação.
- `Proposal::join` prepara os parâmetros de resposta e o estado de envio. `Session::seal` cifra um corpo de confirmação ou de mensagem. Cada chamada bem-sucedida avança a cadeia. Guardar o pacote exato com o estado atualizado antes de o transmitir. Uma repetição deve reutilizar o pacote, sem cifrar novamente.
- `Session::open` autentica o cabeçalho e o corpo e trata a alternância das direções. Os pacotes com lacunas ficam por entregar até estarem disponíveis os seus predecessores. Nenhuma escrita no histórico ou confirmação de rede deve ocorrer antes da autenticação. Um convite de utilização única é sensível e só deve ser partilhado pelo canal combinado entre os dois participantes.

A sessão vive em memória. Não ativar o percurso de rede antes de integrar a persistência transacional das chaves com o histórico, a fila de retransmissão, a vinculação ao contacto e a validação de interoperabilidade. Não há retenção de chaves ignoradas, renegociação, suporte a propostas clássicas ou ensaio entre aparelhos nesta etapa.

## Referências e validação

O alvo é o [formato do agente](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs#L346-L356). Consultámos [inicialização e mensagens](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto/Ratchet.hs), [codificação dos campos](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs) e [proteção do corpo](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto.hs). Não foi importado código Haskell.

Bibliotecas adicionais de crates.io, com versões e checksums fixados em Cargo.lock. x448 0.14.0-pre.12 e ed448-goldilocks 0.14.0-pre.15 são pré-lançamentos. Rever esta escolha antes de distribuir. sntrup 0.4.0, hkdf 0.13 e rand_chacha 0.10 fornecem as restantes operações usadas com aes-gcm e sha2. As dependências diretas novas são MIT ou Apache-2.0. Verificar as transitivas e os avisos por versão em #3 e #43.

Depois de `cargo fetch --locked`, executar `cargo test --frozen -p xauxat-api --test private_session`. Os testes com dados sintéticos passam texto, recibo e resposta entre duas instâncias Rust. Exercitam rotações, lacunas, duplicados, dados alterados e ofertas diferentes. Estes testes internos não substituem vetores independentes, o cliente oficial ou uma revisão especializada.
