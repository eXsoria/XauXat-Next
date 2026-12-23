# Mensagens temporárias em conversas diretas

## Preferências do contacto

O XauXat 0.0.1 (370, `b69f3e3b`) envia `userProfileDirect` com as preferências completas, tanto no perfil habitual como no incógnito. A configuração de origem envia `preferences.timedMessages.allow = "yes"` sem duração. É possível reconhecer esse consentimento sem exigir a configuração prévia de uma duração para a conversa. Uma duração positiva em `ttl` é expressa em segundos.

O Next conserva no registo cifrado do contacto três estados distintos.

* `yes` e `always` indicam que o contacto permite mensagens temporárias, com ou sem duração sugerida.
* `no` impede o envio temporário. Uma preferência malformada também impede o envio.
* Sem preferência anunciada, incluindo nos registos de versões anteriores, o suporte fica por confirmar. Um cliente antigo poderia ignorar o prazo. É necessário receber um perfil completo com autorização antes de enviar uma mensagem temporária.

A confirmação inicial e cada `x.info` autenticado atualizam a preferência. Uma atualização completa que retire o campo volta ao estado desconhecido. O registo dos identificadores de perfil impede que um reenvio já processado desfaça uma recusa. A preferência é independente da fotografia, do nome e das reações.

Referências de interoperabilidade da 370 em `src/Simplex/Chat/` incluem `Types.hs` (`userProfileDirect`, `contactUserPreferences`), `Types/Preferences.hs` (`defaultChatPrefs`, `toChatPrefs`) e `Library/Subscriber.hs` (`processContactProfileUpdate`). Os testes usam apenas perfis sintéticos.

## Alcance e formato

O motor permite escolher uma duração por mensagem de texto direta. O Next anuncia `yes` na ligação normal ou incógnita. Numa ligação normal já confirmada, [`contact_preferences`](../crates/api/DIRECT.md#preferências-por-contacto--57) permite escolher `yes`, `no` ou o valor de origem. A atualização de nome ou fotografia mantém a escolha desta ligação. Uma recusa local impede o envio de mensagens temporárias e descarta novos eventos com prazo sem guardar o texto ou emitir recibo de entrega. Conserva os prazos das mensagens já registadas. Na 370 uma alteração de `x.info` pode sincronizar a duração da conversa. No Next essa duração é uma sugestão para o compositor. Os envios habituais continuam sem prazo automático.

A 370 codifica a duração como um inteiro positivo em `params.ttl` de `x.msg.new`. O Next usa o mesmo campo e aceita uma duração de 1 a 2 147 483 647 segundos. Um pedido explícito recebido com prazo conserva-o mesmo que o perfil guardado seja antigo. Repetir o envio ou receber uma edição com outro prazo nunca reinicia a contagem. Os caminhos sem suporte a prazos recusam a mensagem. As referências da 370 são `Protocol.hs` (`MsgContainer`), `Messages.hs` (`contactTimedTTL`, `rcvCITimed_`), `Library/Internal.hs` (`sndCITimed_`) e `Store/Messages.hs` (leitura das mensagens diretas).

O comando de duração da 370 também pode produzir `ttl: 0`. Se uma mensagem ou edição de texto válida e autenticada trouxer um número inteiro fora do intervalo suportado, o contacto avança a sequência e guarda apenas os dados de controlo necessários para reconhecer repetições. A confirmação ao servidor só é possível depois da gravação. O motor não cria uma linha, não altera o original e não envia recibo de entrega ao contacto. Um pedido local de envio com essa duração continua a falhar. Campos duplicados, tipos errados e eventos malformados continuam a ser rejeitados.

## Contrato de xau_v3_call

* O `snapshot` de uma conversa ativa inclui `timed_messages`. O campo `allow` é `yes`, `no` ou `unknown`, considerando também a escolha local. O campo `ttl` é uma sugestão numérica em segundos ou `null`. O campo `preferences.timed_messages.peer` distingue o valor anunciado pelo contacto.
* Para enviar, usar `{"op":"timed","text":"Olá","ttl":"90"}`. O pedido usa uma cadeia de algarismos decimais sem zeros iniciais. A resposta zero confirma o registo local. O envio pela rede continua no fluxo habitual de `flush`. A operação falha se o contacto não tiver anunciado suporte, se a duração for inválida ou se a fila não tiver espaço para os pacotes selados. Nunca repetir o pedido como `enqueue`. As operações `enqueue`, `reply` e `edit` recusam um campo `ttl`.
* Uma linha temporária tem `text` igual a `Mensagem temporária` e um objeto `timed` com `ttl` numérico e `expires_at` em segundos Unix. Nas recebidas ainda por abrir, `expires_at` é `null`. O histórico, as prévias, a pesquisa e as citações usam exclusivamente os dados filtrados do `snapshot`.
* Para mostrar o conteúdo na conversa visível e desbloqueada, usar `{"op":"open_timed","id":"<id da linha>","direction":"received"}` ou `"sent"`. O identificador em Base64 tem de corresponder à direção. A resposta positiva dá o tamanho em bytes do JSON com `text` e `expires_at`. Uma falha de escrita ou um destino de saída demasiado pequeno não devolve texto. No segundo caso a leitura também não começa.
* A interface deve chamar `open_timed` apenas para uma linha realmente visível. Receção em segundo plano, notificações, indexação, conversas arquivadas fora de vista e conversas trancadas nunca justificam uma abertura. O motor não conhece o estado do ecrã. O texto aberto deve permanecer apenas em memória durante a visualização. A interface tem de o retirar ao sair, trancar, passar para segundo plano ou atingir o prazo e pedir um novo `snapshot`.
* Não oferecer edição, citação, reação ou retração de texto temporário. A eliminação local usa `erase` com o texto filtrado no campo `expected`. Uma marca de eliminação recebida impede a abertura do original por `reveal` ou `open_timed`. Os dois formatos protegidos por código ficam indisponíveis nesta operação.

## Contagem, interrupções e eliminação

O prazo de uma mensagem enviada começa na sua criação local. A confirmação da rede não modifica esse prazo. A transação inicial sela o pacote, incluindo o prazo, depois de quaisquer mensagens anteriores em fila. Se a entrega ficar pendente, a retoma preserva exatamente esse pacote cifrado mesmo depois de desaparecer a cópia local. O outro dispositivo tem o seu próprio prazo a contar da leitura.

O prazo de uma recebida começa na primeira abertura explícita. O tempo do servidor, o recibo de entrega, uma leitura do histórico ou um reinício não o iniciam. O motor persiste o prazo absoluto no registo cifrado do contacto. Se o relógio recuar para antes do início de um prazo já ativo, a cópia expira por precaução.

Antes de qualquer acesso, incluindo a reabertura e a consulta de um contacto bloqueado, o motor remove os corpos vencidos, versões e reações, e invalida as referências de citações. A eliminação é transacional e mantém os identificadores necessários para rejeitar repetições e reconhecer recibos tardios. Se o processo estiver suspenso, a remoção no armazenamento fica para o acesso seguinte. Não existe garantia de eliminação de cópias externas ou no dispositivo do interlocutor.

Os testes `cargo test --workspace --all-features --frozen` abrangem os dois sentidos com contactos locais sintéticos, perfis comprimidos, falhas de persistência, repetição, retoma, bloqueio, reserva da ordem de envio e recusa de prévias indevidas. A validação com dois dispositivos e a integração do compositor iOS são etapas independentes.
