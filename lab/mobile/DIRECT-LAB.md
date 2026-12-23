# Duas instâncias da ABI v3 em loopback

O caso `exercise_local_alias` atribui um nome local sem rede, reabre, recebe uma atualização da fotografia e envia uma mensagem normal. Verifica que o par nunca vê o nome local, que o bloqueio o conserva e que apagar o contacto também o remove.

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

Em `exercise_forward`, quatro sessões representam duas conversas diretas com âmbitos de armazenamento independentes. O teste reencaminha uma resposta sem expor citação ou alcunha, recusa outra conta e uma versão alterada, simula uma falha de gravação e prepara a cópia sem rede. Depois de apagar a origem, perde a confirmação do servidor, reabre, repete o pacote e verifica uma só mensagem e um só recibo. Este ensaio usa pares Next sintéticos.

O ensaio `exercise_legacy_name_update` estabelece uma ligação com U+2028 no nome e uma fotografia. Confirma que uma tentativa de remover a fotografia com esse nome é recusada sem avanço da fila antes e depois do reinício. O outro cliente recebe o nome corrigido com o JPEG anterior e, depois, a remoção da fotografia. No sentido inverso, a adição de uma fotografia com U+200E no nome também exige a correção prévia. Os ensaios de pedido, cancelamento e bloqueio verificam o indicador `profile_private` nas fases elegíveis.

O ensaio `exercise_publish_name` muda apenas o nome, nos dois sentidos e sem fotografia. Recusa uma imagem nova, uma edição obsoleta e pedidos com campos de alcunha ou partilha. Repetir a confirmação depois de reabrir cria uma única atualização por sentido. A mensagem seguinte recebe o recibo de entrega.

O ensaio `exercise_peer_rename` muda o nome preservando a fotografia existente e perde a primeira confirmação de receção. Depois de reabrir, o aviso aparece uma única vez. Uma alteração posterior apenas de fotografia mantém o aviso original. O perfil privado do outro cliente mantém-se reservado. A mensagem seguinte recebe o recibo de entrega. Apagar uma linha anterior reajusta a posição do aviso. Bloquear mantém o histórico e limpá-lo conserva o nome e a fotografia atuais.

O ensaio `exercise_unicode_profiles` usa dois nomes de 135 e 200 bytes UTF-8. Verifica a recusa de nomes inválidos antes de criar a fila, a confirmação nos dois sentidos e a reabertura durante o consentimento, com a ligação ativa e depois do bloqueio. Uma atualização da fotografia sobrevive ao reinício e a mensagem seguinte recebe o recibo de entrega. O teste Rust `legacy_unicode_confirmation_and_updates_allow_the_next_text_after_reopen` cobre também os perfis comprimidos e a receção de atualizações com nomes incompatíveis.

O ensaio `exercise_delete_contact` entrega uma mensagem durante a confirmação e exige uma nova seleção. Simula uma resposta de envio perdida, coloca texto e uma alteração de perfil em espera e desliga a rota. Apagar o contacto preserva a cópia do outro aparelho, descarta os envios locais e conserva o necessário para revogar apenas a fila de receção do próprio utilizador. A resposta relativa à fila errada é recusada. O outro aparelho bloqueia a ligação, apaga o contacto e, depois de uma recusa do servidor, desiste explicitamente da revogação. O teste verifica a persistência da marca terminal e a ausência de novos pedidos, apesar de a fila continuar no servidor simulado.

O ensaio `exercise_contact_races` atrasa as respostas de envio, subscrição e remoção. Confirma que a conclusão do envio invalida a seleção anterior e que uma subscrição tardia não reativa o contacto. Uma desistência concorrente não substitui uma remoção entretanto confirmada. O caso de um contacto bloqueado com fila já removida não emite um segundo pedido.

O [ensaio de convite único](invitation_race.py) usa quatro instalações descartáveis do Next. Duas leem o mesmo convite com o autor desligado. O destino simulado só liberta as duas operações `SKEY` quando ambas chegaram. Só um perfil pode chegar ao pedido de aceitação. Depois da resposta do autor, a quarta instalação repete a leitura do QR guardado. O teste verifica a persistência do nome e da fotografia certos, uma mensagem e um recibo após reabrir, a remoção das duas filas de resposta recusadas e a continuação da conversa autorizada.

Num segundo percurso o autor recusa o pedido sem rede e apaga a sua fila após reabrir. A recusa é silenciosa. O leitor que conseguiu reservar o convite ainda vê o pedido enviado até o cancelar. O ensaio verifica a remoção independente das quatro filas e a ausência de contactos ativos. Estes dois percursos também correm no [ensaio com servidores oficiais](../interop/README.md#next-com-dois-servidores-smp-oficiais).

O caso `exercise_claim_recovery` cobre recusa no intermediário, falha temporária no destino e perda da resposta a uma reserva já aceite. Após reiniciar, o motor tem de recuperar a mesma chave de remetente e entregar uma única confirmação. O ensaio cancela o pedido do leitor e verifica que uma recusa ao responder mantém o pedido no dispositivo do autor. Depois testa uma leitura tardia com falha de escrita local e uma subscrição pendente. Só a gravação da recusa definitiva impede novas tentativas de envio após reabrir.

Uma subscrição em curso recebe a resposta inicial `SOK` só depois do cancelamento. O teste exige recusa nessa operação e nas duas leituras seguintes, sem revogar a rota Tor para mascarar uma eventual reutilização do socket.

Quem leu o convite cancela o pedido com uma fotografia JPEG sintética e, noutro ensaio, com um perfil privado. O teste reabre a sessão antes e depois de remover a fila de resposta, confirma a transição de `revocation_pending` e verifica que o convite do outro participante continua disponível.

O cenário de cancelamento usa duas filas de teste. Verifica falha de gravação local, operação sem Tor, reinício, recusa, resposta de outra fila, perda do recibo de remoção e repetição depois de sucesso. Confirma que um contacto ativo recusa o cancelamento. O servidor de teste só aceita o comando de remoção assinado pelo destinatário da fila correspondente.

Depois da troca de texto, um cliente sem rota apaga uma mensagem recebida, uma entregue e outra ainda por enviar. A reabertura tem de mostrar o histórico vazio e a fila sem trabalho. O outro cliente conserva as duas mensagens originais e nenhum pacote adicional deve chegar ao servidor.

O cenário `exercise_clear` perde o ACK na receção de uma mensagem. Sem rota, o destinatário limpa todo o histórico, incluindo um texto ainda na fila. O teste reabre a sessão e exige que a repetição do servidor deixe o histórico vazio e que o recibo pendente chegue ao outro aparelho. A seguir, o remetente limpa a conversa antes de obter o recibo. A chegada tardia do recibo e a entrega do texto seguinte confirmam a continuidade da ligação. Os dois aparelhos conservam as suas filas e quem não limpou a conversa mantém as mensagens.

Em `exercise_delete_chat`, o primeiro aparelho apaga uma conversa vazia e reinicia a sessão. O ensaio verifica a marca de remoção, o nome, a foto e as filas. Uma mensagem recebida repõe a conversa. O teste cruza os tokens das ações para confirmar a recusa, apaga a conversa sem rede e exige que a repetição após perda de ACK mantenha a conversa fora da lista. Enviar nova mensagem repõe a conversa. Depois de a apagar outra vez, um recibo tardio mantém a marca e a cópia do outro aparelho fica intacta.

O contacto ativo bloqueia a ligação sem rede com um texto e uma alteração de perfil pendentes. Uma falha de escrita preserva o estado anterior. O teste comprova o bloqueio após uma gravação válida e um reinício. Confirma o histórico local, a recusa de novos envios e a ausência de notificações de bloqueio. Uma resposta relativa a outra fila não pode concluir a revogação. O pedido confirmado remove apenas a fila do próprio utilizador. A limpeza recusa uma seleção da sessão anterior e mantém o contacto bloqueado depois de apagar o histórico.

- Criação das filas através de SOCKS5, TLS 1.3, ALPN, identidade do operador e assinatura de NEW. Cada operador simulado tem a sua autoridade, identidade e fila.
- Substituição da rota durante PRXY, limite de três tentativas e passagem para outro intermediário com autenticação própria após recusa. A perda de PRES depois de SEND não provoca nova seleção dentro da mesma operação.
- Convite completo, aceitação explícita, reabertura e confirmação mútua. O destinatário valida SKEY e SEND recebidos por PFWD. O intermediário é sempre distinto do destino.
- Fotografia em ambas as confirmações, rejeição de endereços externos e de imagens em identidades privadas, atualização após reinício, supressão de duplicados e remoção sem linhas de texto. Enfileirar ainda uma edição seguida de remoção da fotografia, reabrir com as duas pendentes, confirmar a edição, reabrir novamente e verificar a ordem de entrega e as versões preservadas. O ensaio usa JPEGs sintéticos de 8 × 8 píxeis.
- Estado da confirmação local antes e depois de falhas de envio e aceitação pelo destino. A substituição da rota Tor na mesma porta após uma subscrição vazia obriga o primeiro `poll` a receber a resposta na fila já criada.
- Destinatário desligado, aceitação de SEND no destino seguida de perda de PRES, reabertura do remetente em estado incerto e reenvio. A primeira entrega perde o ACK. O mesmo pacote de agente chega três vezes, uma delas com outro identificador de servidor. O histórico apresenta uma linha e emite um único recibo.
- Resposta após subscrição vazia, MSG sem correlação, confirmação de entrega e verificação do histórico nos dois sentidos. Revogar a rota impede nova subscrição e mantém a leitura local.

As filas são voláteis. O teste implementa em Python apenas os comandos e formatos necessários. A validação da ABI não demonstra interoperabilidade com um servidor oficial, encaminhamento onion por operadores reais, entrega em segundo plano nem funcionamento do Keychain, interface Swift, Tor ou TestFlight.
