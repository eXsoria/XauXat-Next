# Filas individuais SMP

#11, #55 · P02, P03, P05. O módulo `smp::queue` usa a opção `smp-tls` e trabalha com as respostas autenticadas de `SmpConnection<ClientCipher>`. Perfil de mensagens v4 com SKEY, IDs de 24 bytes, filas sem credenciais de notificações e sem ligação curta.

## Receção

1. Abrir uma sessão dedicada a esta fila no router autorizado através de Tor e TLS. Enviar `Creation::new(session, password)?.request()` uma vez. Consumir a operação com `accept` e a resposta IDS correspondente. A fila fica subscrita. Guardar o estado de `Recipient::export` dentro da base cifrada antes de partilhar o convite obtido por `invitation`. A aplicação fornece o onion e a porta da tabela de operadores.
2. Após reconexão, usar `Recipient::restore` e `subscribe` com a nova sessão. Enviar `pending()` uma única vez. Processar por ordem todas as respostas do bloco com `process`, incluindo MSG sem correlação e MSG que chega na resposta SUB ou ACK. Se uma MSG assíncrona chegar antes da confirmação de SUB ou ACK, `Update::AwaitingReply` indica que se deve continuar a ler sem repetir o pedido. A fila retém em memória uma única MSG cifrada da sessão atual até receber a resposta correlacionada. Se a sessão terminar antes da gravação, a mensagem continua por reconhecer no servidor.
3. Na função de persistência, verificar a sessão de agente e deduplicar pela fila e pelo ID da mensagem e pela identidade da mensagem do agente. Uma primeira confirmação só é válida após autenticação no agente. Guardar atomicamente o novo estado exportado da fila, a sessão de agente, a deduplicação e a mensagem. Uma confirmação já guardada pode voltar a chegar se o ACK se perdeu. Não voltar a avançar a sessão. Tratar os avisos de quota como eventos próprios.
4. Devolver verdadeiro apenas com a gravação durável confirmada. Só então `Update::AckPending` autoriza enviar o novo `pending()`. Um erro de armazenamento devolve `StorageFailed` sem ACK. Perante erro ou perda do circuito descartar a ligação e retomar a partir da última gravação. END e DELD terminam a subscrição.

## Envio

Gerar `Sender::new` com a fila do convite validado e guardar o estado antes de usar SKEY. Usar `secure` e aguardar `Forward::finish` com sucesso antes de enviar a primeira confirmação. `seal_confirmation` e `seal_message` recebem envelopes já cifrados pelo agente. `send` e `secure` só geram operações via um `Relay` autenticado para a identidade prevista do destino. Ambas exigem um fornecedor da cifra de encaminhamento. O OK confirma o comando do router. A entrega depende do recibo de agente.

Os formatos locais XQR1 e XQS1 incluem segredos. Só podem circular em memória e dentro de armazenamento cifrado, autenticado e associado à conversa. Não guardam permissões de rede nem ACK pendentes. O módulo não implementa o armazenamento, o ciclo de rede ou a integração na aplicação.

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
