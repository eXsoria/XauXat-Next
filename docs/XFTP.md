# Descrições de anexos XFTP

A [tarefa #22](https://github.com/eXsoria/XauXat-Next/issues/22) cobre P02 e P07. Este passo implementa o formato de um ficheiro normal numa conversa direta em `xauxat_api::chat::xftp`. A integração com a conversa, a persistência cifrada, o cliente XFTP e o iOS continuam pendentes. O módulo funciona localmente e não abre ligações.

## Fluxo

1. O emissor cria um `Offer` e envia `invitation()` como `x.msg.new` com `content.type = file`. A parte inicial tem número zero. `Incoming::open_authenticated` também reconhece a variante antiga `x.file`. O nome serve para apresentar o anexo. O armazenamento terá de gerar o seu próprio caminho privado.
2. Após o upload, `Offer::parts` recebe a descrição **do destinatário**, com as réplicas na ordem de preferência. Produz eventos `x.msg.file.descr` com números consecutivos a partir de 1. Cada `Packet` tem identificação própria e contém texto em claro para entregar à sessão cifrada. Guardar a tentativa cifrada antes do envio e reutilizá-la em caso de dúvida sobre a entrega.
3. Aplicar `apply_authenticated` apenas a eventos autenticados da mesma conversa recebidos do contacto. Para recuperar após reinício, repetir os eventos já confirmados por ordem. O registo de repetição e os eventos pertencem à mesma transação antes do ACK. Uma falha de validação da parte não altera a sequência. `x.file.cancel` limpa a descrição e impede nova montagem.
4. `State::Assembled` indica o fim das partes. Obter um `plan` com a lista local de operadores XFTP autorizados em cada arranque ou retoma. A lista SMP do protótipo é independente. Só a combinação aprovada de impressão digital, porta e onion pode ser destino. Os nomes públicos só servem para comparação com aliases locais, sem resolução DNS. Uma alteração de consentimento, de rede ou um cancelamento obriga o futuro cliente a interromper o trabalho e descartar planos antigos.
5. O cliente terá de usar Tor, validar a identidade TLS do servidor e verificar cada bloco por SHA-256 e o ficheiro cifrado completo por SHA-512. A validação do formato verifica o tamanho destes campos. Para um redirecionamento, só chamar `Plan::resolve` após verificar e decifrar o bloco exterior. A descrição final tem de respeitar a política atual, o tamanho e o resumo indicados. É proibido encadear redirecionamentos.

## Comandos de um destinatário

O módulo `xauxat_transport::xftp` usa o protocolo [FileTransfer.Protocol da revisão de referência](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Protocol.hs). Cada comando pertence à sessão autenticada e inclui a identificação da sessão TLS. `FNEW` cria autorizações distintas para o remetente e o destinatário de um bloco. Guardar a reserva antes de `FPUT`. Não repetir automaticamente `FNEW` se a entrega do pedido for incerta.

A receção por `FGET` verifica o identificador, a autenticação de transporte e o SHA-256 do bloco cifrado. O chamador ainda tem de verificar o ficheiro completo e guardar o resultado antes de `FACK`. Só as credenciais de envio permitem preparar `FDEL`. O teste local `cargo test --frozen -p xauxat-transport --features smp-tls --lib xftp` cobre este ciclo com respostas sintéticas e verificação de assinaturas. A ligação HTTP/2 aos operadores ainda está pendente.

## Limites e verificação

O leitor aceita o subconjunto ASCII de YAML emitido pela referência, com mapeamentos em bloco e sequências de servidores e réplicas. Rejeita sintaxe adicional, campos desconhecidos ou repetidos, números de bloco em falta, réplicas sem resumo para o bloco e tamanhos incompatíveis. A pasta de destino, as credenciais de remoção, os nomes dos servidores e o conteúdo dos eventos ficam fora de erros e registos.

O limite de receção é 14 000 caracteres por parte, até 1 024 continuações e 1 MiB no total. Na emissão usam-se até 12 000 caracteres para acomodar escapes JSON e o limite de 13 380 bytes do envelope sem compressão. Aceitam-se ficheiros entre 1 byte e 5 GiB e uma margem máxima de 10 MiB para os dados cifrados. A interface terá de sinalizar o limiar recomendado de 1 GiB. Os blocos podem ter 64 KiB, 256 KiB, 1 MiB ou 4 MiB.

Executar `cargo test --frozen -p xauxat-api --test xftp` para repetir os casos sintéticos, incluindo a ordem das réplicas, anulação, reprodução das partes, limites, redirecionamento e mudanças de autorização. A troca efetiva entre dois clientes, a verificação de integridade dos dados, expiração, progresso e retoma do transporte aguardam as fases seguintes. Anexos de voz, fotografia, vídeo, citações, mensagens temporárias e grupos também ficam fora deste passo.

Implementação Rust independente sob AGPLv3, sem novas dependências. As referências de comportamento foram o [protocolo do XauXat 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs), os [limites de receção](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Store/Files.hs#L520-L577) e o [formato da revisão SimpleXMQ fixada pela 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Description.hs). Ambos os projetos de referência usam AGPLv3. O Next não incorpora código, ficheiros de teste nem bibliotecas desses motores.
