# Filas individuais SMP

#11, #24, #55 · P02, P03, P05. O módulo `smp::queue` usa a opção `smp-tls` e trabalha com as respostas autenticadas de `SmpConnection<ClientCipher>`. Perfil de mensagens v4 com SKEY, IDs de 24 bytes e filas criadas sem notificações nem ligação curta. As notificações são opcionais e ativadas separadamente.

## Receção

1. Abrir uma sessão dedicada a esta fila no router autorizado através de Tor e TLS. Enviar `Creation::new(session, password)?.request()` uma vez. Consumir a operação com `accept` e a resposta IDS correspondente. A fila fica subscrita. Guardar o estado de `Recipient::export` dentro da base cifrada antes de partilhar o convite obtido por `invitation`. A aplicação fornece o onion e a porta da tabela de operadores.
2. Após reconexão, usar `Recipient::restore` e `subscribe` com a nova sessão. Enviar `pending()` uma única vez. Processar por ordem todas as respostas do bloco com `process`, incluindo MSG sem correlação e MSG que chega na resposta SUB ou ACK. Se uma MSG assíncrona chegar antes da confirmação de SUB ou ACK, `Update::AwaitingReply` indica que se deve continuar a ler sem repetir o pedido. A fila retém em memória uma única MSG cifrada da sessão atual até receber a resposta correlacionada. Se a sessão terminar antes da gravação, a mensagem continua por reconhecer no servidor.
3. Na função de persistência, verificar a sessão de agente e deduplicar pela fila e pelo ID da mensagem e pela identidade da mensagem do agente. Uma primeira confirmação só é válida após autenticação no agente. Guardar atomicamente o novo estado exportado da fila, a sessão de agente, a deduplicação e a mensagem. Uma confirmação já guardada pode voltar a chegar se o ACK se perdeu. Não voltar a avançar a sessão. Tratar os avisos de quota como eventos próprios.
4. Devolver verdadeiro apenas com a gravação durável confirmada. Só então `Update::AckPending` autoriza enviar o novo `pending()`. Um erro de armazenamento devolve `StorageFailed` sem ACK. Perante erro ou perda do circuito descartar a ligação e retomar a partir da última gravação. END e DELD terminam a subscrição.

## Envio

Gerar `Sender::new` com a fila do convite validado e guardar o estado antes de usar SKEY. Usar `secure` e aguardar `Forward::finish` com sucesso antes de enviar a primeira confirmação. `seal_confirmation` e `seal_message` recebem envelopes já cifrados pelo agente. `send` e `secure` só geram operações via um `Relay` autenticado para a identidade prevista do destino. Ambas exigem um fornecedor da cifra de encaminhamento. O OK confirma o comando do router. A entrega depende do recibo de agente.

Os formatos locais XQR1 e XQS1 incluem segredos. Só podem circular em memória e dentro de armazenamento cifrado, autenticado e associado à conversa. Não guardam permissões de rede nem ACK pendentes. O módulo não implementa o armazenamento, o ciclo de rede ou a integração na aplicação.

## Mudar a fila de receção

Na [rotação da referência 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Agent.hs#L3561-L3598) a autorização é feita pelo recetor. A nova fila usada em QADD fica reservada à ligação existente. O remetente gera um `Sender` para esse destino e inclui `switch_keys()` em QKEY dentro da sessão autenticada. O recetor valida a proposta antes de usar `Worker::secure_replacement`, que envia KEY com as credenciais do titular da nova fila numa ligação Tor e TLS independente. A fila tem de ser restaurada e ainda não associada a um par.

Apenas um OK para o pedido assinado na sessão e na fila corretas devolve a fila vinculada ao par. Guardar a associação e QUSE antes de consumir mensagens nessa fila. Não enviar um novo convite, SKEY ou confirmação de contacto ao efetuar a mudança. O teste local `owner_key_binds_a_restored_replacement_before_the_first_message` confirma a autorização e a receção de uma primeira mensagem sem nova apresentação.

## Notificações de uma fila já existente

O [registo SMP](src/smp/queue/notifier.rs) usa os comandos [NKEY e NDEL do cliente de referência](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Client.hs) e o [formato NID e NMsgMeta](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Protocol.hs). Cada comando usa uma ligação Tor e TLS independente, sem SUB, GET ou ACK. A aplicação deve serializar as alterações por fila, mesmo quando retoma depois de uma falha.

1. Criar `NotifierKeys::new(&recipient)` e guardar `export()` no registo cifrado e autenticado da fila. XNK1 ocupa 124 bytes. As chaves Ed25519 de autenticação do notificador e X25519 de metadados são independentes das chaves do recetor.
2. Executar `worker.enable_notifications(&router, &recipient, &keys)` e guardar `notifier.export()` antes de contactar o serviço NTF. XNN1 ocupa entre 53 e 61 bytes. Cada NKEY [substitui o registo anterior no servidor](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/Messaging/Server.hs), mesmo que se usem as mesmas chaves. Após uma resposta perdida, repetir só se faltar o registo confirmado e a autorização continuar ativa.
3. Retomar com `NotifierKeys::restore` e `Notifier::restore`. Para SNEW fornecer a referência do servidor, `notifier.id()` e `keys.notifier_der()?`. Manter localmente a credencial do recetor e o segredo dos metadados. Depois de autenticar a notificação e identificar a fila, `notifier.open_metadata(nonce, encrypted)` devolve o ID SMP e a hora em segundos. A entrega e o ACK continuam a depender da receção e gravação da mensagem.
4. Revogar o registo com `worker.disable_notifications(&router, &recipient)` ou `worker.disable_notifications_for_deletion(&router, &deletion)` após um bloqueio. NDEL retira o notificador atual e deixa intactas as mensagens e a fila. Aguardar OK antes de dar a revogação por concluída. A remoção no serviço NTF é separada.

O [teste local](src/smp/queue/tests/notifications.rs) verifica as assinaturas, a correspondência da resposta, a persistência, os metadados, a recusa sem Tor e a receção da mensagem seguinte com um ACK anterior pendente. Usa sessões sintéticas.

## Verificação

Referência de formato no [simplexmq fixado](https://github.com/simplex-chat/simplexmq/tree/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging), em Protocol, Crypto e Agent/Client. Os testes usam um router sintético e um vetor independente reproduzível com PyNaCl e cryptography. A validação com o operador e com dispositivos continua pendente.

```python
import sys
sys.path.insert(0, "lab/mobile")
from smp_box import smp_box
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey as Key
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
from hashlib import sha256
def pad(msg,n):
    return (len(msg).to_bytes(2,'big')+msg).ljust(n,b'#')
recipient = Key.from_private_bytes(b'R'*32)
sender = Key.from_private_bytes(b'S'*32)
dh = sender.exchange(recipient.public_key())
pub = sender.public_key().public_bytes(Encoding.DER,PublicFormat.SubjectPublicKeyInfo)
client = b'\x00\x041\x2c'+pub+b'N'*24+smp_box(dh).encrypt(pad(b'_first',15904),b'N'*24).ciphertext
body=(42).to_bytes(8,'big')+b'T '+client
wire=smp_box(b'K'*32).encrypt(pad(body,16066),b'I'*24).ciphertext
print(len(client),len(wire),sha256(wire).hexdigest())
```
