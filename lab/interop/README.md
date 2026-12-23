# Laboratório de interoperabilidade · P01–P03, P05–P07

## P06 · Três clientes Next com Tor e SMP em loopback

O [workflow Next com Tor e SMP](../../.github/workflows/next-onion.yml) mantém a prova de conversa direta e executa depois o [exemplo de grupos](../../crates/api/examples/group_onion/main.rs). O laboratório cria três clientes Tor, dois serviços onion descartáveis e dois servidores SMP 7.1.0 numa rede Linux sem interfaces externas. Os perfis usam ficheiros cifrados separados, chaves efémeras e um cliente Tor por perfil. Os endereços e impressões digitais vêm dos ficheiros gerados pelo laboratório. Os registos só identificam as etapas do ensaio.

1. Abrir seis filas SMP e negociar duas ligações ao anfitrião e uma apresentação entre membros. As confirmações e todos os eventos passam por um intermediário diferente do destino.
2. Só o segundo cliente tem uma adesão identificada com publicação de perfil ativa. Enviar uma [seleção de nome e fotografia](../../crates/api/examples/group_onion/publication.rs) com o primeiro texto. Confirmar que os outros dois clientes recebem o perfil do autor antes desse texto. A imagem é um PNG sintético de um píxel.
3. Suspender o Tor do terceiro cliente e verificar a revogação das duas subscrições. Guardar uma resposta local, exigir a recusa de envio e fechar o cliente.
4. No segundo cliente, enfileirar dois textos com a mesma escolha explícita de remover a fotografia. Só deve existir uma atualização partilhada. Entregar a remoção ao anfitrião, reabrir o remetente, retirar o primeiro texto e voltar a abrir. A atualização deve estar aceite para o anfitrião e em espera para o terceiro cliente. O texto retirado tem de estar cancelado para ambos.
5. Entregar o texto restante ao anfitrião. Após outro reinício do remetente, enviar a remoção e o texto para o cliente desligado. Enviar uma edição a ambos. Ao reabrir o terceiro cliente, confirmar primeiro a fotografia guardada, depois a sua remoção, o texto e a edição, antes de transmitir a resposta.
6. O anfitrião muda o autor da resposta para observador. Exigir a recusa específica de publicação para os dois destinatários. Restaurar o papel de membro e conferir a resposta recebida por ambos.
7. Reabrir todos os perfis. Conferir os nomes e a ausência da fotografia, as três mensagens visíveis, a ausência do texto retirado, as versões, a autoria e a aceitação SMP dos dois eventos de perfil e das mensagens. As filas de envio devem estar vazias.

### Eliminação de filas num grupo separado

O [ensaio de remoção](../../crates/api/examples/group_onion/cleanup.rs) usa outros identificadores, ficheiros, chaves e filas. Dois membros negociam uma ligação num grupo com um proprietário externo. O laboratório guarda em memória uma cópia temporária da credencial de cada fila de receção. Antes da remoção, cada `SUB` tem de obter uma única resposta `SOK 0` ou `OK` associada à sessão, à fila e ao pedido exatos. Uma mensagem antecipada deixa o pedido em espera na receção normal e não satisfaz esta prova.

O cenário local fornece os eventos autenticados `x.grp.mem.del` do proprietário. O primeiro membro recebe a sua remoção. O segundo recebe essa decisão e depois a sua própria remoção. Apenas as filas encerradas passam a aguardar eliminação. Com o Tor suspenso a tentativa tem de falhar e manter a tarefa pendente.

Após reabrir cada perfil, o transporte envia `DEL` ao respetivo servidor através do Tor e exige a resposta correspondente. Outra reabertura tem de mostrar a lista vazia e a ausência da ligação encerrada. Uma nova subscrição com cada credencial anterior tem de obter uma única resposta `ERR AUTH` associada ao pedido. Qualquer outra recusa, desconexão ou tempo limite impede a validação.

A dependência de desenvolvimento ativa `onion-lab` nos ensaios. A compilação normal da app com `direct` mantém o tratamento genérico das recusas. O verificador não guarda nem apresenta o texto enviado pelo servidor.

### Primeiro convite por uma conversa direta

Depois das provas anteriores, o [lançador](next_onion.py) usa os mesmos dois contactos que se emparelharam pela ABI e já trocaram duas mensagens diretas e os respetivos recibos. Os dois clientes fecham os ficheiros antes de cada passo do [exemplo Rust](../../crates/api/examples/group_onion/paired.rs). Uma entrada anónima transmite apenas a fase, a chave efémera e o âmbito local de cada perfil de teste. Os caminhos são fixos dentro do diretório temporário. Os pacotes, o convite e a lista de membros nunca passam por essa entrada.

1. `reserved` exige a criação de um grupo com o proprietário como único membro e uma fila SMP nova. O primeiro convite fica no contacto direto. Reabrir ambos os ficheiros e verificar o mesmo evento e pacote em espera.
2. Enviar pela ABI, impedindo a gravação local do OK através de uma pasta temporária no caminho de escrita. Com o remetente desligado, exigir que o destinatário já consiga receber o convite e enviar o recibo. Voltar a abrir o remetente e repetir o envio antes de consultar esse recibo. Enviar depois uma terceira mensagem direta. A receção tem de avançar para o texto e emitir exatamente mais um recibo.
3. `delivered` exige o recibo da referência do convite, um único pedido por decidir, o grupo ainda sem adesão ativa e nenhum ficheiro de grupo no destinatário. Conferir os nomes e as três mensagens diretas. A identidade do proprietário no segundo cliente vem do evento autenticado.
4. `approved` exige consentimento explícito, reabertura e uma segunda fila SMP nova. Reabrir com a referência guardada, ainda sem poder publicar. `admitted` exige a troca de `x.grp.acpt` e `x.ok` pelo Tor, a confirmação das duas identidades e os papéis de proprietário e membro. Nenhum membro é adicionado pelo cenário de teste.
5. `messaged` exige a publicação de um perfil próprio do grupo, um texto em cada direção e a reabertura dos dois clientes. Verificar os autores, os identificadores, os instantes do broker nas mensagens recebidas, a aceitação SMP dos envios e as filas vazias. O histórico do grupo contém dois textos e o direto conserva apenas os três anteriores. O recibo de entrega verificado no passo 3 é o da conversa direta.

A execução exige os marcadores pela ordem prevista e rejeita saídas adicionais. Os [testes do lançador](test_next_onion.py) simulam o controlo das etapas sem iniciar a rede. Só o trabalho Linux do workflow exercita os servidores e clientes Tor em loopback.

### Execução

Para repetir no Ubuntu 24.04 com as dependências do workflow, executar na raiz do repositório, como utilizador comum com acesso a `sudo`.

```sh
cargo +1.100.1 fetch --locked
cargo +1.100.1 build --locked --offline -p xauxat-api --features direct --lib --example group_onion
bash lab/interop/next_smp.sh target/debug/libxauxat_api.so --onion target/debug/examples/group_onion
```

O argumento final é opcional. Se for omitido, o comando executa apenas as provas diretas, incluindo o cancelamento de convites. Com o exemplo, as provas de três clientes e de remoção mantêm as listas iniciais e as ofertas em memória. A prova de dois contactos transporta o convite pela conversa direta. Ficam fora deste ensaio as adesões entre 370 e Next, o transporte das decisões de remoção e a app iOS. A saída encerra os processos e remove o diretório efémero. Nenhum operador público participa.

## Clientes 7.0.2 e 7.1.10 com Next e retoma offline

O [ensaio misto](../../.github/workflows/mixed.yml) testa convites curtos e completos criados pelas duas CLI SimpleX e convites completos criados pelo Next. Usa a biblioteca Rust do Next e dois servidores SMP 7.1.0 com proxy obrigatório em ambos os sentidos. Cada combinação usa perfis novos num ambiente isolado. O [programa](mixed.py) corre apenas em loopback, com dados sintéticos e SOCKS limitado às rotas locais. Cobre parte de [#14](https://github.com/eXsoria/XauXat-Next/issues/14) e [#15](https://github.com/eXsoria/XauXat-Next/issues/15).

1. Verificar a ligação, o texto nos dois sentidos e a resposta citada seguida de outro texto. A 7.1.10 permite testar diretamente os dois formatos. Na 7.0.2, o convite completo omite a chave híbrida. Nesse caso o ensaio exige que o Next recuse o convite, reabre o motor, confirma que nenhum contacto foi guardado e usa explicitamente a forma curta do mesmo convite para os passos seguintes. Esta escolha é feita pelo laboratório. A app nunca reduz os requisitos de cifragem para estabelecer a ligação.
2. Fechar o handle do Next antes de enviar uma mensagem de mais de 5 000 bytes com acentos e emoji. Confirmar no histórico da referência que o servidor a aceitou. Reabrir o Next, receber sem enviar primeiro e verificar o texto exato após outra reabertura. Só depois transmitir o recibo e exigir o estado de entrega confirmado pela referência.
3. Na direção inversa, reabrir o Next com a resposta longa em fila e fechar após a aceitação pelo servidor. Reabrir para receber o recibo, repetir a abertura e verificar que o estado se mantém. Conferir a unicidade dos textos nos históricos e a ausência de envios pendentes.

4. No caso `short-avatar` com 7.0.2, usar uma imagem PNG sintética de 11 850 bytes em formato de URL de dados, dentro do limite da 0.0.1. Exigir que a referência confirme a ligação antes de o Next receber o perfil. Comparar a imagem recebida após reabertura. Testar também um texto superior a 13 380 bytes, a reabertura, o recibo e a mensagem seguinte. A versão 8 do protocolo de chat permite comprimir uma única mensagem ou perfil. A versão do agente continua a ser 7 nesta ligação.
5. No caso `upgrade-avatar`, criar o contacto e trocar mensagens com o [motor da 373](https://github.com/eXsoria/XauXat-Next/commit/8c7b6db5de0f4d5f67e4e4cadc259d290917dcaa). Reabrir a mesma pasta com o motor atual, as mesmas chaves e o mesmo histórico. A 373 guardava apenas o nome. Alterar a preferência de reações na referência só para esse contacto e verificar que o perfil reenviado traz a fotografia original. Repor a preferência. Nos dois casos com imagem, substituir e remover a fotografia, reabrir após cada alteração e assegurar que as linhas e recibos continuam intactos. Ver [#153](https://github.com/eXsoria/XauXat-Next/issues/153).
6. Adicionar e retirar reações com os dois clientes sobre texto recebido e texto enviado já editado. Confirmar o coração na CLI como um único carácter, a contagem conjunta e a autoria de cada reação. Reabrir o Next antes do envio e depois de cada alteração, sem novas linhas nem recibos. Em `upgrade-avatar`, confirmar também que a preferência do contacto impede reagir enquanto estiver desativada. Ver [#19](https://github.com/eXsoria/XauXat-Next/issues/19).

Para repetir um caso no ambiente Ubuntu do workflow, executar `bash lab/interop/next_smp.sh target/debug/libxauxat_api.so --mixed short 7.1.10`. Escolher `short` ou `full` e uma das duas versões fixadas, ou `short-avatar 7.0.2` para o teste com imagem. Para ensaiar a atualização, compilar o motor da 373 numa pasta separada com a funcionalidade `direct` e usar `--mixed upgrade-avatar 7.0.2 /caminho/373/libxauxat_api.so`. Omitir a versão quando a CLI cria o convite seleciona 7.0.2.

Nos cenários com fotografia, confirmar também a outra direção. O Next envia um JPEG sintético na apresentação inicial e a referência guarda essa imagem no perfil do contacto. O cenário de atualização começa sem fotografia do Next, porque a 373 enviava só o nome. Depois de editar texto, mudar a fotografia do Next e a seguir removê-la, com uma reabertura e uma segunda tentativa de publicação antes de cada envio. Conferir os dados persistidos pela referência e a igualdade do histórico de texto do Next. Ver [#13](https://github.com/eXsoria/XauXat-Next/issues/13).

### Quando o Next cria o convite

O Next oferece a versão 8 do protocolo do agente. O XauXat 0.0.1 inclui uma alteração que permite essa versão. A CLI oficial 7.0.2 suporta até à versão 7, pelo que o laboratório usa a 7.1.10 para ler o convite completo sem o alterar. A versão do agente é independente da versão do protocolo de chat.

| Caso com a CLI 7.1.10 | Porta na fila de resposta | Fotografia do perfil que lê o convite |
| --- | --- | --- |
| `next-invite` | Omitida, usa 5223 | Sem foto |
| `next-invite-avatar` | Omitida, usa 5223 | PNG sintético de 11 850 bytes em URL de dados |
| `next-explicit-avatar` | 5223 explícita | O mesmo PNG |

O Next gera o convite por `invite`. A CLI usa `/_connect plan` e `/_connect` com o perfil normal, tal como o cliente iOS. Depois de `sentConfirmation`, o Next tem de mostrar o pedido em `consent` com o nome e a fotografia esperados, mesmo após reabertura. Não pode enviar uma confirmação antes de `confirm`. Após a aceitação explícita, a CLI tem de indicar `contactConnected` e o Next tem de reabrir com o contacto ativo. Seguem-se os mesmos testes de texto, recibos, reabertura sem duplicação e, nos casos com fotografia, alteração e remoção da imagem.

Para repetir o caso com fotografia e porta omitida, executar `bash lab/interop/next_smp.sh target/debug/libxauxat_api.so --mixed next-invite-avatar 7.1.10`. O laboratório usa apenas endereços onion sintéticos. Os ensaios não verificam os nomes alternativos dos servidores públicos, a leitura do QR em iPhone, a reativação do Tor incorporado, a receção em segundo plano ou as notificações. A perda artificial de ACK e a duplicação no servidor são ensaiadas à parte em [test_direct.py](../mobile/test_direct.py).

### CLI da versão 0.0.1 (370) do XauXat

No [workflow de convites](../../.github/workflows/mixed.yml), ativar `original_370` ao iniciar manualmente o ensaio. A CLI de Linux é compilada a partir da [revisão da 370](https://github.com/eXsoria/XauXat/tree/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf) com GHC 9.6.3, Cabal 3.10.2.0 e o índice fixado no projeto. A [preparação](original_370.py) verifica as árvores, aplica as quatro alterações de `simplexmq` e a de SQLCipher indicadas em `flake.nix` e ativa os comandos de filas adicionais. As dependências originais ficam em `target/`, separadas da aplicação e do grafo Cargo.

O caso `short-avatar` exercita um convite curto criado pela 0.0.1. Os três casos da tabela usam convites completos do Next. Cada um verifica a ligação e a troca de mensagens com perfis novos num espaço de rede local isolado. O ensaio cobre parte de [#8](https://github.com/eXsoria/XauXat-Next/issues/8) e [#15](https://github.com/eXsoria/XauXat-Next/issues/15). A CLI usa JSON de Linux e OpenSSL. A confirmação no iPhone, incluindo a leitura do QR e a interface Swift, continua a exigir um ensaio no dispositivo.

### Mensagens temporárias com a 370

Os quatro casos de `original_370` acrescentam uma troca de texto com prazo individual de seis segundos no fim do percurso anterior. A 370 envia com `/_send` e recebe a mensagem do Next pela API WebSocket, que permite adiar a leitura. O ensaio espera que as cópias enviadas desapareçam dos dois históricos enquanto as recebidas continuam por ler. Confirma então a leitura explícita com `/_read chat items` e `open_timed`, a preservação do prazo após reabrir o Next e a expiração das duas cópias recebidas. Verifica as prévias filtradas e a conservação das linhas anteriores do Next.

O caso seguinte verifica que o Next recusa enviar com duração zero e consegue consumir um envio real da 370 com essa duração. Compara a identidade do ficheiro de estado antes e depois da gravação atómica, sem ler o seu conteúdo. Exige que não surja uma linha ou um recibo de entrega e que a comunicação habitual funcione nos dois sentidos depois de reabrir a conversa.

Para repetir no ambiente Linux preparado pelo workflow, usar `bash lab/interop/next_smp.sh target/debug/libxauxat_api.so --original-370 short-avatar "$RUNNER_TEMP/cli-370"`. Os outros convites são `next-invite`, `next-invite-avatar` e `next-explicit-avatar`. Estes passos descrevem o ensaio e não acrescentam resultados ao registo de execuções.

### Nome confirmado e fotografia de contactos anteriores

Nos casos com fotografia, o laboratório lê o perfil pelo identificador do contacto na CLI. Altera o nome de apresentação duas vezes, reabre o motor e repete cada decisão. Exige um único pacote por mudança, a mesma fotografia no outro extremo e o histórico de texto intacto. Seguem-se a substituição e a remoção da fotografia.

O caso `upgrade-avatar` cria primeiro a ligação com a 373. Depois da atualização, uma fotografia local diferente deve ficar por publicar, inclusive depois de reabrir. A confirmação explícita do nome anterior guarda a decisão sem emitir uma mensagem. Só depois se ensaiam a edição do nome e da fotografia.

## Next com dois servidores SMP oficiais

O [ensaio de referência](https://github.com/eXsoria/XauXat-Next/actions/runs/50912554039) usa a biblioteca Rust do Next através da ABI v3 e duas instâncias descartáveis de `smp-server` 7.1.0. Passaram o convite, a aceitação explícita, o envio e a leitura dos recibos de entrega nos dois sentidos. Os servidores fazem o encaminhamento PRXY. O SOCKS local só pode alcançar o serviço esperado em loopback. Este ensaio não mede a disponibilidade dos operadores públicos.

O teste identificou duas diferenças face ao simulador anterior. A leitura da chave assinada tem de preservar a estrutura completa de `SignedExact`, e os blocos SMP usam a pré-computação NaCl de `crypto_box`. O [PR #121](https://github.com/eXsoria/XauXat-Next/pull/121) corrigiu ambas e atualizou os vetores independentes. As verificações de identidade e assinatura continuam obrigatórias.

Para repetir no Ubuntu 24.04 x86-64, executar o [workflow SMP](../../.github/workflows/next-smp.yml). A preparação obtém as ferramentas e verifica a soma do executável de referência. Só depois de isolar a rede arranca os processos com um utilizador sem privilégios. Usar perfis gerados para cada execução. O resultado deve indicar as duas entregas e os dois recibos, sem revelar o conteúdo.

O [ensaio de retoma](https://github.com/eXsoria/XauXat-Next/actions/runs/50914337052) repete o percurso com a mesma ordem de operadores em duas instalações novas. Fecha o destinatário antes de enviar e reabre os clientes entre o envio, a receção e o recibo. Confirma o histórico após nova abertura e verifica que não resta trabalho nas filas de saída. O processo de retoma usa armazenamento persistente da ABI num diretório temporário. A suspensão do iOS exige um ensaio adicional em dispositivos.

Para [#13](https://github.com/eXsoria/XauXat-Next/issues/13), o mesmo workflow também submete concorrentemente dois pedidos com o mesmo convite completo e perfis distintos. Só um pode chegar à aceitação. Uma leitura posterior deve falhar tanto depois da aceitação como depois da recusa. O [ensaio de utilização única](../mobile/invitation_race.py) reabre as instalações de teste, valida a fotografia, a mensagem e o recibo e remove as filas de resposta recusadas. O teste da ABI [com servidor simulado](../mobile/DIRECT-LAB.md) sincroniza adicionalmente a chegada dos dois pedidos ao destino.

## Next com Tor e dois serviços onion

Os dois ensaios `next-smp` e `next-onion` incluem um convite descartável. O criador cancela-o, reabre o estado e solicita a remoção da sua própria fila. Um segundo cliente tenta enviar a confirmação com a cópia anterior do convite. O teste exige recusa do destino e verifica também a remoção da fila de resposta. A prova de entrega entre dois perfis ativos corre em separado.

O [ensaio com Tor](https://github.com/eXsoria/XauXat-Next/actions/runs/50913784682/job/157164916924) substitui o SOCKS simulado por uma rede Tor de teste local com três autoridades, cinco relays, dois serviços onion v3 e dois clientes. O teste confirmou a formação da rede e a acessibilidade dos dois serviços antes de criar o convite. Os dois perfis Next aceitaram a conversa e trocaram texto com recibos nos dois sentidos através de instâncias oficiais de SMP.

Esta execução usa o pacote Tor de Ubuntu dentro de um espaço de rede sem saída externa. O Tor incorporado na aplicação iOS e o encaminhamento entre os operadores públicos requerem validação própria. Os serviços e os perfis do teste são descartados no fim. Nenhum deles é necessário em produção.

## Next e clientes de referência em Tor isolado

O [ensaio misto por Tor](onion_reference.py) usou a [revisão 5cece36](https://github.com/eXsoria/XauXat-Next/commit/5cece364fbfe2bb2e0f509413b8044e2e692357f) do Next. A CLI e o motor usaram processos Tor diferentes com portas SOCKS próprias e dois servidores SMP 7.1.0 com serviços onion v3. A rede local tinha três autoridades entre oito relays e nenhuma interface externa. As CLI usaram a opção obrigatória de serviço onion e proxy SMP sem recurso à ligação direta. Cada convite usou bases de dados e perfis novos.

| Caso | CLI | Convite e resultado |
|---|---|---|
| TOR-01 | SimpleX 7.0.2 | [Curto criado pela CLI](https://github.com/eXsoria/XauXat-Next/actions/runs/51366835713/job/158701130045) |
| TOR-02 | SimpleX 7.1.10 | [Curto criado pela CLI e completo criado pelo Next](https://github.com/eXsoria/XauXat-Next/actions/runs/51366835713/job/158701130209) |
| TOR-03 | XauXat 0.0.1 (370) | [Curto criado pela CLI e completo criado pelo Next](https://github.com/eXsoria/XauXat-Next/actions/runs/51366843226/job/158701160549) |

Em cada ligação, a CLI enviou texto Unicode com mais de 5 000 bytes enquanto o Next estava fechado. O laboratório confirmou a aceitação pelo servidor na CLI, reabriu o motor e recebeu sem enviar primeiro. Voltou a abrir antes de emitir o recibo. No sentido inverso, reabriu o motor com o texto ainda em fila, enviou e fechou antes de receber o recibo. No fim, os dois históricos continham uma única cópia de cada mensagem e os estados de entrega esperados. Os processos Tor mantiveram-se ativos durante o ensaio.

Para repetir, iniciar o [workflow Tor](../../.github/workflows/next-onion.yml) para as CLI SimpleX ou ativar `original_370` no [workflow de convites](../../.github/workflows/mixed.yml) para a 370. O [lançador](next_smp.sh) também aceita `--reference-onion 7.1.10` após o caminho da biblioteca no Ubuntu 24.04. A prova limita-se aos jobs indicados. O ensaio separado entre dois Next parou no arranque da rede na primeira tentativa. O cenário não envolve operadores públicos, iPhone, processo iOS em segundo plano ou notificações.

Em alguns ensaios, os quatro processos de acesso aos serviços chegaram aos 95% e ficaram à espera do primeiro circuito. Os registos antigos não permitem identificar a causa exata. Com a configuração anterior, os cinco relays sem autoridade podiam precisar de um circuito de autoteste antes de anunciar os seus descritores. Nesse momento o consenso podia incluir apenas as três autoridades.

Na rede isolada, cada relay publica agora o seu descritor logo no arranque (`AssumeReachable 1`). As três autoridades continuam a verificar se os relays respondem (`AuthDirTestReachability 1`). São opções distintas no [manual do Tor](https://manpages.ubuntu.com/manpages/noble/en/man1/tor.1.html). Todos os relays recusam saídas. As autoridades deixaram de forçar o voto de saída. O laboratório espera que uma autoridade tenha em cache um consenso aceite com pelo menos seis relays utilizáveis, dos quais três estáveis, antes de criar os clientes e os serviços onion. O diagnóstico apresenta apenas contagens e categorias. Esta etapa usa o mesmo prazo do arranque. O teste continua a exigir os quatro processos a 100%, acesso aos dois serviços e a troca completa de mensagens.

O laboratório permite uma nova rede temporária com doze relays apenas quando os quatro processos ficam a 95% até ao limite inicial, antes de arrancar o SMP. Encerra primeiro os processos e cria identidades novas. Uma falha no consenso inicial, no acesso a um serviço, no convite, na entrega, no recibo ou numa asserção termina o ensaio. A app e as redes dos operadores ficam fora desta alteração. Para verificar as condições de arranque sem rede, executar `python3 -B lab/interop/test_onion_reference.py`.

## Dois clientes oficiais de referência

O ensaio [REF-01](https://github.com/eXsoria/XauXat-Next/actions/runs/50842897720) entregou texto nos dois sentidos em 21 de dezembro de 2026. Dois clientes CLI oficiais, [7.0.2](https://github.com/simplex-chat/simplex-chat/blob/v7.0.2/src/Simplex/Chat/Protocol.hs#L94) e [7.1.10](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/src/Simplex/Chat/Protocol.hs), declaram versões correntes do protocolo de chat 19 e 22. O servidor de referência é SMP 7.1.0 (versão do binário). A versão negociada no fio não foi medida. Cada lado criou um perfil novo, trocou um convite por memória e confirmou no destinatário um evento de receção direta com o marcador esperado.

O primeiro binário representa a versão do SimpleX que serviu de base ao fork. A prova REF-01 não inclui XauXat, Next, extensões exclusivas ou a rota Tor.

## Grupo entre clientes de referência

O job `reference-group` cria dois perfis novos num espaço de rede isolado e usa as mesmas versões fixas da prova REF-01. Executar `bash lab/interop/run.sh --group` no ambiente Linux do workflow. A CLI 7.1.10 cria o grupo e convida a 7.0.2 como membro. Ambas têm de receber texto no grupo. Após passar a observador, o segundo cliente tem de receber a recusa específica de escrita e continuar a receber texto. A promoção a membro tem de repor o envio. No fim, conferir em ambos os históricos uma única cópia de cada mensagem permitida e a ausência da mensagem recusada.

Esta execução independente fornece uma referência para [#20](https://github.com/eXsoria/XauXat-Next/issues/20). Não envolve o Next nem a 0.0.1. O cenário MIX-01 com três clientes permanece pendente.

## Reinício da 0.0.1 e do SimpleX

O caso [XX-02](https://github.com/eXsoria/XauXat-Next/actions/runs/51364720971/job/158693823465) juntou a CLI 7.0.2 e a CLI da 370. Depois de confirmar texto Unicode e recibos nos dois sentidos, o [ensaio](reference_original.py) terminou ambos os processos. Reabriu apenas o emissor, esperou a aceitação pelo SMP e arrancou o destinatário com a base de dados anterior. O destinatário recebeu sem ter de enviar primeiro. O ensaio repetiu o percurso na direção oposta e reabriu ambos para confirmar uma única cópia de cada texto, os recibos e a identidade do contacto em cada histórico.

A 370 criou depois um grupo com o mesmo contacto. As duas partes receberam mensagens. Ao passar a observador, o membro continuou a receber, deixou de poder enviar e voltou a escrever quando o proprietário repôs o papel. Os dois históricos foram comparados. A prova de grupo é entre estas duas CLI, sem Next.

Para repetir no Ubuntu 24.04, ativar `original_370` no [workflow de convites](../../.github/workflows/mixed.yml). Com a CLI já preparada, executar `bash lab/interop/run.sh --original-370 /caminho/cli-370`. O lançador cria uma rede local isolada para os dois executáveis e o SMP. Os dados são sintéticos e descartáveis.

## Provas de conversa direta

O [catálogo](cases.json) associa cada resultado ao cliente, ao transporte e às expectativas dessa execução. O [registo misto](mixed-results.json) fixa as revisões e os jobs públicos. A [revisão do Next ensaiada](https://github.com/eXsoria/XauXat-Next/commit/49513e0851b5f4089d5e8119b3af5e5a58dac2eb) é anterior à interface de edição de texto e à publicação da fotografia própria.

| Caso | Participantes | Prova observada |
|---|---|---|
| XX-02 | CLI 7.0.2 e CLI da 370 | [Reinício dos dois processos e permissões de grupo](https://github.com/eXsoria/XauXat-Next/actions/runs/51364720971/job/158693823465) |
| NEXT-01 | Next e CLI 7.1.10 | [Cinco casos](https://github.com/eXsoria/XauXat-Next/actions/runs/51251731801) com convites das duas origens |
| NEXT-03 | Next e CLI 7.0.2 | [Três casos](https://github.com/eXsoria/XauXat-Next/actions/runs/51251731801) incluindo a recusa esperada do convite completo e a utilização posterior do curto pelo laboratório |
| UPGRADE-01 | Motor 373, CLI 7.0.2 e motor atualizado | [Troca e retoma com o motor 373](https://github.com/eXsoria/XauXat-Next/actions/runs/51251731801/job/158312523120), seguida da reabertura do histórico e atualização do perfil no novo motor |
| NEXT-04 | Next e CLI da [0.0.1 (370)](https://github.com/eXsoria/XauXat/commit/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf) | [Quatro casos no mesmo job](https://github.com/eXsoria/XauXat-Next/actions/runs/51251725089/job/158312510145) com convite curto da 370 e três convites completos do Next |

Cada um dos 13 casos com o Next verificou receção nos dois sentidos, leitura da fila após reabrir sem enviar primeiro, recibos e uma única cópia de cada mensagem longa. A prova usa um espaço de rede isolado e rotas locais. Os cenários XX-01, NEXT-02 e MIX-01 da 368 continuam pendentes. A interface em iPhone, a rede pública, os ficheiros por XFTP e os grupos mistos com o Next exigem ensaios próprios.

Executar `python3 lab/interop/check_result.py` e `python3 lab/interop/test_result.py` com jsonschema para verificar o catálogo local e a rejeição de provas incompletas ou trocadas. A opção manual `--github` consulta os metadados públicos dos jobs, confirmando o nome, a revisão e o sucesso. A execução normal dispensa rede e mantém as provas verificáveis localmente mesmo depois do prazo dos logs. Uma nova revisão ou um cenário novo exige observar a execução e rever o âmbito autorizado em `check_result.py`.

## Reprodução

Num runner Ubuntu 24.04 x86-64 descartável, com sudo, iproute2, util-linux, openssl, libnuma1 e python3-websockets, correr `bash lab/interop/run.sh`. Ver o [workflow](../../.github/workflows/interop.yml). Não executar com perfis de utilizadores. O teste descarrega apenas os artefactos de referência de releases oficiais e verifica os SHA-256 fixados. Estes não integram a aplicação.

O script estabelece um espaço de rede novo, ativa exclusivamente loopback, retira privilégios e limpa o ambiente antes de executar os binários. A configuração SMP sem proxy é exclusiva dos dois processos CLI dentro desse espaço, com servidor efémero na mesma máquina. Não há rede externa nem destino de produção. Nenhuma opção da app Next é alterada. O teste falha se não conseguir isolar a rede. O fim da execução destrói as bases, certificados e filas temporárias. Não guardar relatórios com respostas integrais, URLs de convite ou endereços de servidores.

## Novos cenários e registo

1. Reservar uma identidade independente e descartável por cliente e por cenário. Não copiar ficheiros entre perfis. Impedir saída pública antes de iniciar os participantes. Manter Tor no XauXat e no Next com uma rede de teste autorizada e isolada. Se a configuração não suportar o isolamento, manter o cenário pendente.
2. Criar um convite, aceitar uma vez, verificar ambos os contactos e testar as expectativas em ordem. Interromper e retomar apenas quando previsto. Em grupos mistos documentar cada papel e o comportamento seguro perante tipos desconhecidos.
3. No [formato de resultados](result.schema.json), guardar apenas identificador, versões públicas, origem da prova, direção, resultado e classe de falha. Não confundir o estado planeado de um caso com o resultado de uma execução. Descartar a identidade no final.
