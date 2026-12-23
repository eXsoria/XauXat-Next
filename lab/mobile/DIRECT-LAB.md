# Duas instâncias da ABI v3 em loopback

O [teste](test_direct.py) carrega a biblioteca Rust compilada com a opção `direct`. Dois perfis usam chaves, diretórios e âmbitos distintos. A cada reabertura o teste recria o identificador da instância com a mesma chave e o mesmo diretório. A simulação termina o SOCKS5 num único socket em `127.0.0.1`, numa porta efémera. Não há resolução de nomes externos, serviço Tor, operador público nem servidor de produção.

## Execução local e CI

Instalar a biblioteca nativa libsodium para a referência independente em Python (em Ubuntu, `libsodium23`). No Windows, definir `SODIUM_LIBRARY` com o caminho absoluto da DLL da plataforma. A aplicação usa RustCrypto. O teste usa a pré-computação NaCl de `crypto_box` por meio de libsodium e PyNaCl.

Correr na raiz do repositório, com o ambiente de compilação da aplicação, Python 3.11 e um ambiente virtual isolado. As dependências Python utilizadas nesta prova destinam-se exclusivamente ao teste e não integram a aplicação.

```sh
python -m venv .venv-direct
. .venv-direct/bin/activate
python -m pip install --only-binary=:all: pyOpenSSL==26.5.1 cryptography==51.0.1 PyNaCl==1.6.2
cargo build --release --locked -p xauxat-api --features direct
python -B lab/mobile/test_direct.py target/release/libxauxat_api.so
```

Em macOS usar a extensão `.dylib`. Em Windows com PowerShell usar `.venv-direct\Scripts\python.exe` e `target\release\xauxat_api.dll`. Se a compilação tiver ligado OpenSSL dinamicamente em Windows, acrescentar `--windows-dll-directory` seguido do diretório de confiança que contém as DLLs correspondentes. Com `CARGO_TARGET_DIR` definido, substituir `target` pelo caminho configurado. Evitar `-O`, porque desativa as verificações do teste. O comando devolve zero após todos os cenários e falha perante uma exceção ou verificação incorreta. O ensaio pode correr sem acesso à rede externa depois de instalar dependências e compilar a biblioteca.

## Cobertura e limites

Depois da troca de texto, um cliente sem rota apaga uma mensagem recebida, uma entregue e outra ainda por enviar. A reabertura tem de mostrar o histórico vazio e a fila sem trabalho. O outro cliente conserva as duas mensagens originais e nenhum pacote adicional deve chegar ao servidor.

O [ensaio de convite único](invitation_race.py) usa quatro instalações descartáveis do Next. Duas leem o mesmo convite com o autor desligado. O destino simulado só liberta as duas operações `SKEY` quando ambas chegaram. Só um perfil pode chegar ao pedido de aceitação. Depois da resposta do autor, a quarta instalação repete a leitura do QR guardado. O teste verifica a persistência do nome e da fotografia certos, uma mensagem e um recibo após reabrir, a remoção das duas filas de resposta recusadas e a continuação da conversa autorizada.

Num segundo percurso o autor recusa o pedido sem rede e apaga a sua fila após reabrir. A recusa é silenciosa. O leitor que conseguiu reservar o convite ainda vê o pedido enviado até o cancelar. O ensaio verifica a remoção independente das quatro filas e a ausência de contactos ativos. Estes dois percursos também correm no [ensaio com servidores oficiais](../interop/README.md#next-com-dois-servidores-smp-oficiais).

O caso `exercise_claim_recovery` cobre recusa no intermediário, falha temporária no destino e perda da resposta a uma reserva já aceite. Após reiniciar, o motor tem de recuperar a mesma chave de remetente e entregar uma única confirmação. O ensaio cancela o pedido do leitor e verifica que uma recusa ao responder mantém o pedido no dispositivo do autor. Depois testa uma leitura tardia com falha de escrita local e uma subscrição pendente. Só a gravação da recusa definitiva impede novas tentativas de envio após reabrir.

Uma subscrição em curso recebe a resposta inicial `SOK` só depois do cancelamento. O teste exige recusa nessa operação e nas duas leituras seguintes, sem revogar a rota Tor para mascarar uma eventual reutilização do socket.

Quem leu o convite cancela o pedido com uma fotografia JPEG sintética e, noutro ensaio, com um perfil privado. O teste reabre a sessão antes e depois de remover a fila de resposta, confirma a transição de `revocation_pending` e verifica que o convite do outro participante continua disponível.

O cenário de cancelamento usa duas filas de teste. Verifica falha de gravação local, operação sem Tor, reinício, recusa, resposta de outra fila, perda do recibo de remoção e repetição depois de sucesso. Confirma que um contacto ativo recusa o cancelamento. O servidor de teste só aceita o comando de remoção assinado pelo destinatário da fila correspondente.

- Criação das filas através de SOCKS5, TLS 1.3, ALPN, identidade do operador e assinatura de NEW. Cada operador simulado tem a sua autoridade, identidade e fila.
- Substituição da rota durante PRXY, limite de três tentativas e passagem para outro intermediário com autenticação própria após recusa. A perda de PRES depois de SEND não provoca nova seleção dentro da mesma operação.
- Convite completo, aceitação explícita, reabertura e confirmação mútua. O destinatário valida SKEY e SEND recebidos por PFWD. O intermediário é sempre distinto do destino.
- Fotografia em ambas as confirmações, rejeição de endereços externos e de imagens em identidades privadas, atualização após reinício, supressão de duplicados e remoção sem linhas de texto. Enfileirar ainda uma edição seguida de remoção da fotografia, reabrir com as duas pendentes, confirmar a edição, reabrir novamente e verificar a ordem de entrega e as versões preservadas. O ensaio usa JPEGs sintéticos de 8 × 8 píxeis.
- Estado da confirmação local antes e depois de falhas de envio e aceitação pelo destino. A substituição da rota Tor na mesma porta após uma subscrição vazia obriga o primeiro `poll` a receber a resposta na fila já criada.
- Destinatário desligado, aceitação de SEND no destino seguida de perda de PRES, reabertura do remetente em estado incerto e reenvio. A primeira entrega perde o ACK. O mesmo pacote de agente chega três vezes, uma delas com outro identificador de servidor. O histórico apresenta uma linha e emite um único recibo.
- Resposta após subscrição vazia, MSG sem correlação, confirmação de entrega e verificação do histórico nos dois sentidos. Revogar a rota impede nova subscrição e mantém a leitura local.

As filas são voláteis. O teste implementa em Python apenas os comandos e formatos necessários. A validação da ABI não demonstra interoperabilidade com um servidor oficial, encaminhamento onion por operadores reais, entrega em segundo plano nem funcionamento do Keychain, interface Swift, Tor ou TestFlight.
