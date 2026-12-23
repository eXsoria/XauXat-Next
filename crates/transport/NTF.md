# Notificações iOS

O módulo `ntf` da opção `smp-tls` implementa os pedidos da referência
`simplexmq` em `efaad8e73436d60f5052f07dda6b71151ad5039b`,
`Simplex.Messaging.Notifications.{Protocol,Transport,Client}` e
`Server.Push.APNS`. Usa a ligação Tor do Next e a validação de certificados
do transporte. Só aceita o operador onion configurado, TLS 1.3,
ALPN `ntf/1` e a negociação assinada das versões 2 e 3.

## Responsabilidades do motor

1. Gerar e guardar em armazenamento cifrado uma semente Ed25519 de 32 bytes
   para autorização e outra X25519 para os dados APNs. Reutilizar estas
   credenciais ao retomar um registo incompleto.
2. Enviar TNEW com o token APNs em hexadecimal minúsculo, a chave pública
   obtida por `public_dh` e o ambiente escolhido pela assinatura da app.
   TestFlight usa `Production`. Guardar o identificador e a chave recebidos.
3. Descodificar o nonce e a verificação de base64url. Entregar os bytes a
   `verification_code` e usar o resultado em TVFY. Confirmar o estado com
   TCHK. TRPL substitui o token e TCRN permite desativar as verificações
   periódicas com zero ou configurar um intervalo de pelo menos 20 minutos.
4. Para cada fila elegível, usar em SNEW o NID já persistido e a chave
   privada independente do notificador em PKCS#8 Ed25519. O serviço recebe
   estes dados e a morada onion do SMP. A chave de receção da fila, a
   chave dos metadados e o endereço alternativo público ficam de fora.
   Guardar o identificador da subscrição e reconciliar o estado com SCHK.
5. SDEL remove a subscrição. TDEL remove o registo do dispositivo. A
   revogação da capacidade de notificação no SMP é uma operação NDEL
   separada, a cargo do motor.

O cliente envia um pedido de cada vez em blocos de 512 bytes. Um erro de
transporte pode ocorrer depois de o servidor processar o pedido. A ligação
é descartada em caso de perda de sincronização e o cliente não repete o
pedido automaticamente. As mensagens de erro recebidas não passam à app.

## Avisos de mensagem

Os campos `message` e `verification` do APNs usam o mesmo envelope nas
versões 2 e 3. Depois da descodificação base64url, o nonce tem 24 bytes.
O cliente aceita de 50 a 3088 bytes de dados cifrados, valida a autenticação
e só depois interpreta o conteúdo e o preenchimento. O limite superior
corresponde ao preenchimento de 3072 bytes do serviço de referência.

`message_notices` devolve de um a seis avisos pela ordem recebida, que
pode incluir notificações anteriores. De cada aviso retém a impressão
digital do router, o identificador do notificador, o nonce e os 144 bytes
de metadados cifrados. O motor deve procurar o par local de router e
notificador e chamar `Notifier::open_metadata` para cada aviso. O endereço
e a data exteriores aos metadados são descartados. Um aviso não comprova
a entrega nem autoriza a confirmação de uma mensagem.

As provas usam uma ligação SOCKS/TLS de loopback, certificados e chaves
efémeros e uma amostra APNs sintética. Não validam a configuração da VPS,
a entrega pela Apple ou a autorização de notificações no dispositivo.
