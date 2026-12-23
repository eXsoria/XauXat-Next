# Anexos XFTP

A [tarefa #22](https://github.com/eXsoria/XauXat-Next/issues/22) cobre P02 e P07. O módulo `xauxat_api::chat::xftp` trata dos eventos de anexos numa conversa direta. O cliente `xauxat_transport::xftp::Client` transfere os blocos cifrados. O histórico mantém a descrição e a chave local de cada anexo.

## Fluxo

1. O emissor cria um `Offer` e envia `invitation()` como `x.msg.new` com `content.type` igual a `file`, `image`, `voice` ou `video`. A parte inicial tem número zero. `Incoming::open_authenticated` também reconhece a variante antiga `x.file`. O nome serve para apresentar o anexo. O armazenamento gera o seu próprio caminho privado.
2. Após o upload, `Offer::parts` recebe a descrição **do destinatário**, com as réplicas na ordem de preferência. Produz eventos `x.msg.file.descr` com números consecutivos a partir de 1. Cada `Packet` tem identificação própria e contém texto em claro para entregar à sessão cifrada. Guardar a tentativa cifrada antes do envio e reutilizá-la em caso de dúvida sobre a entrega.
3. Aplicar `apply_authenticated` apenas a eventos autenticados da mesma conversa recebidos do contacto. Para recuperar após reinício, repetir os eventos já confirmados por ordem. O registo de repetição e os eventos pertencem à mesma transação antes do ACK. Uma falha de validação da parte não altera a sequência. `x.file.cancel` limpa a descrição e impede nova montagem.
4. `State::Assembled` indica o fim das partes. Obter um `plan` com a lista local de operadores XFTP autorizados em cada arranque ou retoma. A lista SMP do protótipo é independente. Só a combinação aprovada de impressão digital, porta e onion pode ser destino. Os nomes públicos só servem para comparação com aliases locais, sem resolução DNS. Uma alteração de consentimento, de rede ou um cancelamento obriga o futuro cliente a interromper o trabalho e descartar planos antigos.
5. O cliente terá de usar Tor, validar a identidade TLS do servidor e verificar cada bloco por SHA-256 e o ficheiro cifrado completo por SHA-512. A validação do formato verifica o tamanho destes campos. Para um redirecionamento, só chamar `Plan::resolve` após verificar e decifrar o bloco exterior. A descrição final tem de respeitar a política atual, o tamanho e o resumo indicados. É proibido encadear redirecionamentos.

## Comandos de um destinatário

O protótipo trata ficheiros até 8 MiB em memória. `xauxat_transport::xftp::file::Encrypted::seal` prepara o cabeçalho, o enchimento e os blocos cifrados. A leitura verifica o SHA-512 do conjunto, a autenticação e a correspondência entre nome, tamanho e cabeçalho antes de devolver os bytes. O nome nunca é um caminho local. O formato segue [FileTransfer.Crypto da 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Crypto.hs).

Uma fotografia usa `content.type = image` e uma miniatura limitada em `content.image`. O ficheiro completo segue pelo XFTP. A leitura da miniatura aceita apenas dados de imagem incorporados, sem abrir endereços externos.

O módulo `xauxat_transport::xftp` usa o protocolo [FileTransfer.Protocol da revisão de referência](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Protocol.hs). Cada comando pertence à sessão autenticada e inclui a identificação da sessão TLS. `FNEW` cria autorizações distintas para o remetente e o destinatário de um bloco. Guardar a reserva antes de `FPUT`. Não repetir automaticamente `FNEW` se a entrega do pedido for incerta.

A receção por `FGET` verifica o identificador, a autenticação de transporte e o SHA-256 do bloco cifrado. O chamador ainda tem de verificar o ficheiro completo e guardar o resultado antes de `FACK`. Só as credenciais de envio permitem preparar `FDEL`. O teste local `cargo test --frozen -p xauxat-transport --features smp-tls --lib xftp` cobre este ciclo com respostas sintéticas e verificação de assinaturas.

### Processamento por blocos

O módulo [file::stream](../crates/transport/src/xftp/file/stream.rs)
aceita documentos até 64 MiB com blocos de até 4 MiB. `Upload` lê o
número declarado de bytes e entrega cada bloco já cifrado. A descrição
do destinatário só fica disponível depois de ler o fim do ficheiro.
O formato de [autenticação integral da referência](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Crypto/Lazy.hs#L202-L230)
usa as interfaces incrementais de `salsa20` 0.10.2 e `poly1305` 0.8.0
do RustCrypto. Ambos já constavam do grafo fixado para `crypto_secretbox`.
O transporte habilita a limpeza das chaves com `zeroize`.

Na receção, guardar temporariamente só os blocos cifrados. Passar os
blocos a `Download` pela ordem da descrição. A autenticação do conjunto
e o SHA-512 precedem a primeira leitura dos dados. Na segunda passagem,
`Verified` verifica de novo cada bloco contra o resumo da primeira
passagem antes de o abrir. Manter a saída privada e provisória até
`next_chunk` devolver `Ok(None)`. Assim um erro de nome, tamanho,
enchimento ou leitura descarta todo o resultado.

O [ensaio local](../crates/transport/src/xftp/file/stream/tests.rs)
compara os dois caminhos nos dois sentidos e cobre um ficheiro acima
de 8 MiB, alteração de blocos entre passagens e autenticação inválida.
Executar `cargo test --frozen -p xauxat-transport --features smp-tls --lib streamed_files_use_the_existing_format`.

## Ligação ao operador

Executar `Client::connect` num worker dedicado com a política local de operadores XFTP e o mesmo `TorGate` da aplicação. O cliente rejeita destinos ausentes ou ambíguos. O adaptador HTTP/2 só recebe o socket que o SOCKS5 já ligou à onion. A revogação da rota fecha o socket ativo. Cada sessão exige TLS 1.3, a impressão digital do emissor, ALPN `xftp/1` e a [negociação nativa da referência](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Client.hs#L136-L196), incluindo a verificação de identidade e da ligação à sessão TLS.

O estabelecimento da ligação dispõe de até 30 segundos. Cada operação usa o limite definido pelo worker, até cinco minutos. Uma falha de protocolo ou de transporte fecha a sessão. O cliente não segue redirecionamentos HTTP nem repete pedidos automaticamente. A aplicação deve invalidar os clientes quando mudar de operadores.

O teste `cargo test --frozen -p xauxat-transport --features smp-tls --test tls xftp` usa apenas loopback. Um servidor sintético verifica o destino SOCKS, negocia TLS e XFTP e transfere 256 KiB em ambos os sentidos sobre HTTP/2. O teste revoga a rota após a confirmação. Fica por verificar a interoperabilidade com um operador público.

## Limites e verificação

O leitor aceita o subconjunto ASCII de YAML emitido pela referência, com mapeamentos em bloco e sequências de servidores e réplicas. Rejeita sintaxe adicional, campos desconhecidos ou repetidos, números de bloco em falta, réplicas sem resumo para o bloco e tamanhos incompatíveis. A pasta de destino, as credenciais de remoção, os nomes dos servidores e o conteúdo dos eventos ficam fora de erros e registos.

O limite de receção é 14 000 caracteres por parte, até 1 024 continuações e 1 MiB no total. Na emissão usam-se até 12 000 caracteres para acomodar escapes JSON e o limite de 13 380 bytes do envelope sem compressão. Aceitam-se ficheiros entre 1 byte e 5 GiB e uma margem máxima de 10 MiB para os dados cifrados. A interface terá de sinalizar o limiar recomendado de 1 GiB. Os blocos podem ter 64 KiB, 256 KiB, 1 MiB ou 4 MiB.

Executar `cargo test --frozen -p xauxat-api --test xftp` para repetir os casos sintéticos, incluindo a ordem das réplicas, anulação, reprodução das partes, limites, redirecionamento e mudanças de autorização.

## Transferências em conversas diretas

A [ABI v3](../crates/api/DIRECT.md#anexos-diretos) aceita ficheiros, fotografias, voz e vídeo de até 8 MiB em memória. Os [documentos grandes](../crates/api/DIRECT.md#documentos-grandes-em-conversas-diretas) usam blocos até ao limite de 64 MiB por documento direto. Uma transferência envia os blocos cifrados, guarda uma cópia local cifrada com chave aleatória por anexo e publica a oferta e as continuações numa só transação. Só a descrição de destinatário e os dados de apresentação seguem pelo SMP. Se o envio falhar antes do compromisso local, o motor tenta apagar as reservas já conhecidas. Uma gravação de resultado incerto exige reabrir a conversa.

A cache dos documentos grandes mantém registos cifrados de 256 KiB. Cada registo inclui na autenticação a conversa, a direção, o ID da mensagem, o tamanho total e o deslocamento. Só o registo completo e sincronizado no disco substitui o ficheiro provisório. Os pedidos de rede têm até quatro minutos cada e há um orçamento de 30 minutos para iniciar pedidos durante esta transferência. A fase de ligação mantém o limite de 30 segundos. A retoma de uma operação interrompida antes do compromisso ainda requer repetir a transferência.

Executar `cargo test --frozen -p xauxat-api --lib --features direct large_document_authenticates_before_export` para verificar a transferência sintética acima dos 8 MiB, a rejeição de um bloco alterado, uma abertura local depois de reiniciar, o reencaminhamento após apagar a origem e a recusa de exportar qualquer prefixo de uma cache danificada.

A abertura por pedido explícito tenta primeiro a cópia local. Para descarregar, o motor revalida o contacto e os destinos autorizados. Percorre as réplicas de cada bloco pela ordem da descrição. A autenticação do ficheiro, o resumo integral, o nome e o tamanho são verificados antes de guardar a cópia. O motor só tenta confirmar o descarregamento ao servidor após persistência local.

Executar `cargo test --frozen -p xauxat-api --lib --features direct attachment`. Dois contactos sintéticos trocam os eventos reais e usam um servidor de blocos em memória. Os testes cobrem a reabertura entre eventos, uma miniatura da dimensão usada na 370, bloqueio sem Tor, recuperação de um bloco adulterado, persistência antes da confirmação e apagamento local. O teste `attachment_round_trip` verifica o [progresso e cancelamento](../crates/api/DIRECT.md#progresso-e-cancelamento-de-ficheiros) antes do envio, durante o segundo bloco e após a gravação. O teste `file_reply_round_trip` cobre respostas de texto a anexos e anexos a texto nos dois sentidos. Falta validar a interoperabilidade com a 370 em dispositivos. A retoma parcial, a persistência da limpeza remota, a expiração, as descrições indiretas, respostas entre dois anexos, mensagens temporárias e grupos ficam para fases seguintes.

## Voz e vídeo da 370

O evento de voz leva `text` e `duration` de 1 a 300 segundos. O vídeo acrescenta `image`. A [seleção de vídeo da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ImageUtils.swift#L527) trunca os segundos, pelo que um vídeo de duração inferior a um segundo pode anunciar zero. Executar `cargo test --frozen -p xauxat-api --lib --features direct voice_and_video` para verificar os campos e a transferência com blocos sintéticos. O teste não descodifica faixas multimédia.

### Uso único

A 370 [assinala a audição única](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItem/CIVoiceView.swift#L15-L18) pelo prefixo `xauxat-voice-once-` no nome. As fotografias com visualização única usam [`xauxat.image`](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L5201-L5206) com `caption`, `image` e o objeto `xauxat` de versão 1. A fotografia tem um envelope interior compatível com [CryptoFile](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Crypto/File.hs#L54-L74), usando a mesma biblioteca de secretbox do transporte e material independente por fotografia. O motor também reconhece as fotografias antigas `xauxat-otv-ns-` e `xauxat-otv-as-`. A miniatura da 370 nunca aparece na projeção da conversa. O Next envia uma imagem constante de um píxel.

O [contrato da ABI](../crates/api/DIRECT.md#visualização-e-audição-únicas) separa a descarga da abertura. A preparação só confirma ao servidor após verificar o anexo e guardar a cópia cifrada e o estado local. Ao abrir, o motor substitui a chave e a descrição por um registo de consumo antes de entregar os bytes e recolhe a cópia local cifrada. Uma falha após a gravação pode consumir a abertura mesmo que o leitor ainda não a tenha apresentado. A interface de confiança controla o gesto, a exportação e a eliminação dos bytes entregues. A regra de utilização única é local e não garante o comportamento de outro cliente.

Executar `cargo test --frozen -p xauxat-api --lib --features direct single_media` para repetir o teste de dois contactos sintéticos. Abrange os três modos, a ocultação da miniatura, a preparação sem consumo, o reinício, a falha de gravação e duas aberturas concorrentes. A reprodução em dispositivos e o intercâmbio com a 370 continuam por validar.

Os [conteúdos com código](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Model/XauXatCodeLockedContent.swift#L59-L61) usam os marcadores `xauxat-code-lock:v1:` e `xauxat-code-lock-file:v1:` na legenda. O motor continua a recusar estes anexos, políticas de uso único incompatíveis e anexos com prazo.

Implementação Rust independente sob AGPLv3. Os [avisos de iOS](../ios/NOTICE.md) identificam as dependências HTTP/2. As referências de comportamento foram o [protocolo do XauXat 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs), os [limites de receção](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Store/Files.hs#L520-L577) e o [formato da revisão SimpleXMQ fixada pela 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Description.hs). Ambos os projetos de referência usam AGPLv3. O Next não incorpora código, ficheiros de teste nem bibliotecas desses motores.
