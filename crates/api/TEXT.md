# M1 · Texto direto simples

[#15](https://github.com/eXsoria/XauXat-Next/issues/15) e [#14](https://github.com/eXsoria/XauXat-Next/issues/14) · P04 e P05.

Implementação Rust independente do evento de chat `x.msg.new`. Referências usadas para verificar o formato, sem copiar código do cliente de referência.

- [Especificação de chat](https://github.com/simplex-chat/simplex-chat/blob/stable/docs/protocol/simplex-chat.md) e [formato da build 368](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Protocol.hs).
- [Geração do identificador na build 368](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Store/Shared.hs#L628-L648), [SharedMsgId](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Types.hs#L244-L259) e [codificação de ByteString](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Encoding/String.hs#L70-L83).

## Percurso

1. `chat::enqueue` obtém 12 bytes aleatórios do sistema, usa Base64 e depois Base64url como na referência e valida o tamanho do JSON antes de guardar o texto e a identidade na mesma operação. A receção aceita também o identificador de 12 bytes da especificação com uma representação local distinta.
2. `chat::prepare` reconstrói o corpo de uma linha de saída em espera e regista a tentativa antes de o devolver ao futuro agente de sessão. O JSON é texto em claro, nunca pode ir diretamente para SMP. A falha de ligação sem confirmação deixa o resultado incerto.
3. `chat::receive_authenticated` deve ser chamado apenas com conteúdo já autenticado e decifrado na conversa correta. Grava uma só vez e recusa identificadores repetidos com conteúdo divergente. A confirmação de receção tem de aguardar a transação da sessão e do histórico.

O emissor anuncia apenas a versão 1 de chat. O leitor aceita intervalos que começam em 1 e o intervalo exato `9-22` da CLI SimpleX 7.1.10, definido pelo [mínimo](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/src/Simplex/Chat/Types.hs) e pelo [máximo](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/src/Simplex/Chat/Protocol.hs) dessa versão. Esta exceção aplica-se aos mesmos eventos individuais já suportados e mantém as verificações de estrutura. A prova de compatibilidade está no [ensaio misto](../../lab/interop/README.md).

O leitor de texto aceita um objeto JSON por corpo, até 13 380 bytes após codificação. Numa resposta citada valida a referência e a citação de texto, mas guarda apenas o texto da resposta. Continua a recusar lotes, compressão, anexos, TTL, mensagens ao vivo e eventos desconhecidos.

## Dependências e prova

O [lockfile](../../Cargo.lock) fixa versões e checksums. As novas dependências diretas são base64 0.22.1, getrandom 0.4.4, serde 1.0.230 e serde_json 1.0.157 (MIT ou Apache-2.0). Das transitivas, unicode-ident exige ainda Unicode-3.0. Consultar `cargo metadata --format-version 1 --frozen` para licenças, repositórios e scripts por pacote. Rever avisos e distribuição em #3 e #43. A CI permite apenas os pacotes de registo enumerados e os scripts identificados em [check_core.py](../../ci/check_core.py). Rever alterações do grafo antes de atualizar a impressão do lockfile.

Após `cargo fetch --locked`, executar `cargo test --frozen -p xauxat-api --test chat_text`. Dois históricos sintéticos trocam os corpos em memória, sem rede, e reabrem após interrupção. O ensaio cobre Unicode, recibos, duplicados e rejeição de reenvio incerto. Não demonstra comunicação com outro cliente, proteção ponta a ponta ou funcionamento no iPhone.
