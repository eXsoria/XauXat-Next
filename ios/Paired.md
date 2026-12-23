# XauXat 2.0 para duas pessoas

## Documentos nas conversas diretas

Com XFTP configurado, tocar em **Escolher ficheiro** numa conversa ativa e confirmar o documento, a legenda e o destinatário. Cada documento comum pode ter até 64 MiB. Numa seleção múltipla, o limite total é 64 MiB, dos quais até 24 MiB podem ser ficheiros de 8 MiB ou menos. As fotografias, os vídeos, o áudio, os anexos protegidos por código, as partilhas recebidas de outras apps, os grupos e os cofres mantêm o limite individual de 8 MiB.

Para documentos acima de 8 MiB, o iOS prepara uma cópia temporária protegida e lê-a em blocos de até 256 KiB. Alterar o original depois de o selecionar preserva os bytes já escolhidos. A transferência passa pelo Tor. Em caso de falha de rede durante o envio, a app pode voltar a tentar o bloco atual sem repetir os anteriores, até duas tentativas adicionais por documento. Cancelar um envio antes da confirmação do motor permite repetir o envio a partir do início. Após a confirmação, verificar o histórico antes de repetir o envio.

Tocar num documento recebido para o descarregar para a cache cifrada da conversa. Se a descarga for interrompida, tocar em **Tentar novamente** ou reabrir o anexo. Os blocos já recebidos e válidos contam para o progresso da nova tentativa, mesmo depois de reabrir a app. Os blocos temporários ficam neste dispositivo até concluir a descarga ou apagar a mensagem. **Guardar em Ficheiros** cria uma cópia temporária para o seletor do sistema só depois de validar o documento. Fechar o seletor ou bloquear o acesso retira essa cópia temporária. As cópias guardadas pelo utilizador ficam fora do controlo da app. A transferência de conta ainda tem um limite total de 64 MiB, incluindo os ficheiros da cache.

## Incógnito

Na leitura de um convite ou antes de confirmar um contacto, ativar **Incógnito** e conferir o nome aleatório. **Gerar outro nome** substitui a proposta. A escolha também está disponível ao criar e mostrar o QR. Fechar a folha e reabrir a aplicação antes da aceitação conserva a escolha para esta conversa. A opção pertence ao convite e não altera as outras conversas.

Com o perfil privado, a outra pessoa recebe o pseudónimo sem fotografia. As alterações posteriores do perfil da conta ficam excluídas dessa conversa. O motor conserva a política privada depois da ligação. O iOS guarda o pseudónimo no porta-chaves deste dispositivo e mostra-o na ficha do contacto. Cancelar o convite ou apagar o contacto retira essa escolha. Bloquear a conta limpa a cópia em memória.

## Conversas de grupo

Em **Grupos**, tocar em **+**, escrever o nome, criar e escolher um contacto. Também se pode abrir **Nova conversa → Criar grupo**. Se a lista de contactos estiver vazia, é possível concluir e adicionar um membro mais tarde. A lista só mostra conversas diretas ativas da conta em uso, fora do arquivo, sem bloqueio e com perfil identificado.

No outro Next, abrir **Grupos** e tocar no pedido para aceitar ou recusar. Os pedidos vêm da conversa direta. O grupo passa a ter uma ligação própria através do Tor e recebe em primeiro plano. Quando a ligação estiver estabelecida, enviar um texto de cada lado e voltar a abrir a aplicação. O nome é partilhado no grupo ao escrever. A indicação de envio refere-se à aceitação pelo servidor.

Esta primeira versão suporta o proprietário e um membro. Se a app for interrompida durante a preparação do convite, **Retomar convite** exige selecionar o mesmo contacto. A decisão de entrada e o catálogo de grupos são persistentes. O ecrã limpa o histórico em memória quando se fecha a conversa ou se bloqueia a conta. Não há migração de grupos da 0.0.1. A imagem do grupo, o modo incógnito, as ligações partilháveis, os anexos e a gestão de membros continuam pendentes.

## Conta das sessões

Cada conversa continua a ter os seus próprios identificadores, diretório e chave. Ao abrir uma sessão direta, o iOS acrescenta os 16 bytes do UUID da conta local desbloqueada à configuração em memória. Este campo permite ao motor comparar a conta de duas sessões abertas sem associar as conversas na rede. A lista de operadores da build conserva os bytes usados para o consentimento. O ficheiro de distribuição não pode definir a conta nem o tipo de sessão e reserva 64 bytes para os campos locais dentro do limite da ABI.

Os testes de configuração em Swift e Python rejeitam campos reservados, incluindo valores nulos. O teste da ponte com o motor real tenta reabrir a mesma pasta com o mesmo titular e com um titular diferente, ainda sem autorizar uma rota de rede.

## Comparar o código de segurança

Abrir uma conversa ativa, tocar no nome e em **Verificar código de segurança**. O código decimal e o QR são lidos localmente. Comparar os números em pessoa ou por outro canal de confiança antes de escolher **Marcar como verificado**. Em alternativa, tocar em **Ler código** e usar a câmara, uma imagem selecionada ou o texto que o outro dispositivo partilhou. Um QR de convite nunca serve para verificar uma ligação. A verificação só altera a marca neste dispositivo.

Após reiniciar, confirmar o escudo na ficha do contacto. **Ver código de segurança → Limpar verificação** remove a marca. A lista protegida e o histórico não recebem o código. A comparação termina ao trancar a conversa ou ao sair da sessão. As duas partes podem confirmar independentemente e sem rede. Bloquear ou apagar o contacto remove a marca.

Os testes `ContactVerificationTests` e `QRPhotoSelectionTests` cobrem a apresentação por grupos, formatos inválidos, a separação de convites e códigos, a leitura de imagem e o estado protegido. Num iPhone, verificar ainda a leitura do QR de outro aparelho, a partilha pelo painel do sistema e a saída durante a câmara.

## Conversas e convites

O percurso **Conversas → Nova conversa** depende da ABI v3 do motor Rust e do gestor Tor embebido. Usa uma pasta própria em `Application Support/XauPaired`, uma identidade aleatória e um serviço Keychain separados da demonstração e do histórico local. O nome visível vem do contacto e não prova a sua identidade. Usar apenas texto de ensaio. Há até 100 conversas ou convites em simultâneo por perfil. O desbloqueio procura apenas os endereços desse perfil no Keychain. Cada endereço ocupado conserva o número anterior e abre uma sessão. Um lugar livre recebe uma sessão apenas ao adicionar um contacto. As conversas arquivadas e trancadas continuam a ocupar o respetivo lugar. Cada conversa tem pasta, chave e sessão próprias. Todas partilham a ligação Tor, sem partilhar o conteúdo nem os recibos.

## Antes de ligar

O acesso exige os dois recursos de distribuição revistos no bundle da app. A ausência ou incompatibilidade dos documentos impede o arranque do Tor. O ecrã apresenta links antes da aceitação dos termos e em Definições.

- `XauOperators.json` segue o formato da [ABI v3](../crates/api/DIRECT.md) e inclui `enabled` e `routers`. São necessários dois ou mais servidores onion distintos com impressões digitais diferentes. O motor valida a configuração e escolhe o relay.
- `XauAccess.json` contém quatro strings. `terms` aponta para [os termos da rede](https://simplex.chat/privacy/). `source` é o endereço HTTPS das fontes correspondentes à build, acessível aos testers. `version` e `build` correspondem exatamente a `CFBundleShortVersionString` e `CFBundleVersion`. A validação local de formato e versão não verifica a licença, a disponibilidade das fontes, os operadores ou os termos em vigor. Ver [critérios de entrega](../docs/ENTREGA.md).

Estes ficheiros não são fornecidos por convites, utilizadores ou respostas de rede. Não incluir credenciais administrativas. A utilização de operadores depende de validação prévia. Esta alteração não ativa servidores no bundle.

## Ensaio autorizado

1. Na 2.0 criar o perfil e o PIN, consultar os termos e confirmar o acesso. Aguardar o Tor. O perfil usa uma nova entrada no Keychain. O conteúdo da 369 não é importado nem apagado.
2. Na 0.0.1 gerar um QR privado normal de uma utilização, sem código de proteção, prazo ou permissões especiais. Manter a app aberta. Na 2.0 tocar no leitor no topo de Conversas. Apontar a câmara, escolher uma imagem ou colar o convite. O leitor verifica a assinatura, que por si só não identifica a pessoa.
3. Confirmar o destinatário por um canal de confiança. Na 2.0 tocar em **Adicionar contacto** para partilhar o nome. Aguardar a ligação e abrir a conversa. Para ensaios 2.0 com 2.0 usar **Nova conversa → Criar código QR privado** e aceitar o pedido no dispositivo que criou o QR. A cópia do link expira após cinco minutos, o convite continua válido.
4. Trocar textos distintivos nos dois sentidos. Conferir os recibos. A aceitação pelo servidor é diferente de entrega ao contacto.
5. Colocar um iPhone em segundo plano, enviar uma mensagem no outro e reabrir a conversa. Confirmar a recuperação sem duplicação e o recibo no remetente. Repetir com troca de Wi-Fi para dados móveis. Confirmar que a lista apresenta apenas o contacto real.

O ciclo de receção usa uma fila de execução independente do envio e do histórico. A perda de Tor revoga a rota. A app descarta chaves em uso, textos em memória da vista e o handle ao bloquear. Reabrir exige primeiro plano e dados protegidos disponíveis. Não há receção em segundo plano nem notificações neste percurso. Uma operação de resultado incerto exige reabrir e conferir o histórico antes de repetir.

## Convite pendente

Após ler o QR, **A enviar pedido…** significa que o motor ainda tem a primeira confirmação por enviar ou por confirmar no servidor. **A aguardar confirmação** significa que o servidor já aceitou o pedido e falta receber a resposta do outro dispositivo. A ligação ao Tor, por si só, não prova que a outra pessoa já respondeu.

Com o convite aberto e o Tor ligado, **Voltar a ligar** renova a receção apenas desse convite. Não é preciso cancelar nem voltar a ler o QR. Para testar, manter uma conversa ativa, ler um convite num segundo lugar e aguardar a aceitação pelo servidor. Tocar em **Voltar a ligar** e aceitar o pedido do outro lado. Confirmar que não aparece um segundo pedido e que ambas as conversas funcionam. Repetir depois de trancar e desbloquear.

## Cancelar um convite

Em **Conversas**, abrir o convite, tocar em **Cancelar convite** e confirmar. A app verifica novamente a fase na mesma sessão. Um contacto que entretanto ficou ativo mantém a conversa. A operação `cancel` invalida o convite neste dispositivo mesmo sem rede. Com o Tor ligado, a app pede ao servidor a remoção da sua própria fila de receção com `revoke`. O pedido não apaga dados do outro dispositivo.

Até o motor guardar a confirmação do servidor, a linha **Cancelamento pendente** conserva o lugar e permite **Tentar novamente** por Tor. Reabrir a app ou restabelecer a ligação não repete o pedido por si só. **Remover deste dispositivo** exige uma segunda confirmação. Liberta o lugar sem garantir a remoção da fila no servidor e perde-se a opção de repetir o pedido. Um convite inválido sem registo de cancelamento continua a mostrar o erro original.

Para validar #13 em aparelho, manter outra conversa ativa e ensaiar os dois sentidos do QR com perfis de teste.

1. Abrir o aviso, voltar atrás e confirmar que o convite funciona. Repetir com a aceitação do contacto enquanto o aviso está aberto. A conversa ativa deve sobreviver.
2. Desligar a rede, confirmar o cancelamento e reiniciar a app. Verificar que o QR desapareceu e que o cancelamento continua pendente. Ligar o Tor e tocar em **Tentar novamente**. Uma confirmação guardada liberta só esse lugar, mesmo se a app fechar antes da mudança de identidade.
3. Noutro convite, cancelar sem rede e escolher **Remover deste dispositivo**. Verificar que **Voltar** mantém a opção de repetir e que confirmar liberta apenas o lugar escolhido. Verificar as mensagens e os recibos na conversa inicial.

Os [testes do modelo](HistoryTests/InvitationCancellationTests.swift) usam respostas sintéticas e cobrem a aceitação concorrente, bloqueio, falha de leitura, ausência de rede e perda da resposta do servidor.

## Não lidas em Conversas

A lista soma as mensagens recebidas após a última leitura local de cada conversa. Ao chegar ao fim da conversa em primeiro plano, fora da pesquisa, a app guarda no Keychain o identificador da última mensagem recebida. O marcador é exclusivo dessa identidade e desse dispositivo. Não altera recibos nem envia eventos à outra pessoa. Ao trancar, a app limpa o marcador em memória. Sem marcador válido, por exemplo na primeira atualização ou após falha do Keychain, as mensagens recebidas sem prova de leitura voltam a contar.

Para validar P04 e P05 (#18, #15), receber duas mensagens numa conversa e outra numa segunda. Confirmar três no separador e os totais de cada linha. Abrir a primeira, chegar ao fim e voltar. Confirmar que resta uma após trancar e desbloquear. Na segunda, procurar uma mensagem antiga, receber outra e sair durante a pesquisa. Repetir com a conversa deslocada para cima. Confirmar que o contador só desaparece ao ver o fim da conversa fora da pesquisa. O teste automático [ConversationReadMarkerTests](HistoryTests/ConversationReadMarkerTests.swift) cobre o marcador, as direções, a reabertura e o isolamento.

Como na abertura do ChatView da 0.0.1 (revisão b69f3e3b), ao entrar com mensagens por ler o histórico inclui a primeira recebida por ler, mesmo antes da última página. A posição de leitura manual tem precedência enquanto a conversa estiver desbloqueada. Guarda apenas o identificador e o tipo da primeira linha visível, incluindo a direção se for uma mensagem. Perde-se ao trancar. O marcador de leitura no Keychain continua independente. A paginação da vista usa as linhas disponíveis na memória do motor e mantém o limite atual do histórico.

Ensaiar com mais de 48 mensagens sintéticas. Tocar num resultado de pesquisa da primeira página, voltar à lista e reabrir a conversa. Confirmar que se vê o contexto da mensagem escolhida. Cancelar uma nova pesquisa sem escolher um resultado deve conservar a posição. Receber mais mensagens sem saltar para o fim, verificar o contador no botão de descida e tocar nesse botão. Confirmar que o fim visível limpa o contador. Os [testes da posição de leitura](HistoryTests/ConversationBookmarkTests.swift) cobrem páginas, direções, alterações ao histórico, geometria e bloqueio. Não simulam os gestos de um iPhone.

## Enviar e ler mensagens temporárias

Escrever uma mensagem de texto numa conversa direta. Manter **Enviar** premido e escolher **Mensagem temporária**. Com VoiceOver, usar a ação com o mesmo nome. Escolher **30 segundos**, **1 minuto**, **5 minutos** ou **Horário personalizado**. As rodas permitem escolher segundos, minutos, horas, dias, semanas e meses de 30 dias. A app conserva só a última duração personalizada em segundos nas preferências do dispositivo. Pode sugerir a duração anunciada pelo contacto se ainda não existir uma escolha local.

A opção requer que o contacto tenha anunciado suporte. A 0.0.1 (370) permite mensagens temporárias por omissão. Um contacto antigo com suporte por confirmar precisa de enviar uma atualização do perfil. Uma recusa, uma resposta com citação ou uma edição impedem o envio com duração. Cancelar mantém o rascunho. Confirmar volta a verificar a conversa, a autorização e o texto antes de enfileirar o comando `timed`. A app nunca repete esse pedido como mensagem normal. Um toque normal em **Enviar** mantém o comportamento habitual e não ativa uma duração para a conversa.

No dispositivo de envio, o prazo começa quando o motor aceita a mensagem localmente. A cópia recebida inicia o seu prazo na primeira leitura. A app pede `open_timed` depois de o balão estar pelo menos 600 ms na conversa visível, autorizada, em primeiro plano e fora da pesquisa. Para mensagens curtas tem de estar visível pelo menos metade do balão. Para as que excedem o ecrã, pelo menos metade da área da conversa. A receção, a lista e o marcador no Keychain não iniciam a contagem. Cada temporária recebida por abrir conta como uma não lida, mesmo quando se chega ao fim do histórico. O marcador das mensagens normais continua ancorado a uma linha sem prazo.

O balão inclui o temporizador e a duração. Tocar nesse rodapé abre **Informação**, com o prazo de expiração quando conhecido, e **Apagar** quando for possível eliminar localmente. A prévia usa «Mensagem temporária». A lista, a ficha e o menu não recebem o corpo. Também não é possível pesquisar, editar, citar, copiar, partilhar, reagir ou marcar esse texto como eliminado para todos.

O balão descarta o texto ao sair da área visível, abrir outra apresentação, trancar, mudar de perfil, passar a app para segundo plano ou atingir o prazo. O motor guarda o prazo absoluto. A sessão pede um novo histórico no primeiro vencimento, mesmo sem ligação ou com o contacto bloqueado. Se o sistema suspender a app, o motor aplica a expiração no acesso seguinte. Estas regras não impedem que o destinatário mantenha uma cópia externa.

Para validar em dois dispositivos com texto de ensaio, confirmar os dois sentidos com a 370 e o Next.

1. Deixar o destinatário na lista por mais de 30 segundos. Confirmar que a prévia continua oculta e a mensagem por ler. Abrir a conversa e confirmar que o texto desaparece no prazo contado a partir da leitura.
2. Repetir com a mensagem fora do ecrã, pesquisa aberta, conversa arquivada e conversa trancada. Sair rapidamente antes dos 600 ms. Confirmar que o prazo só arranca depois de a mensagem estar à vista e a conversa autorizada.
3. Após ler, sair e voltar a abrir antes do vencimento. Verificar que o prazo não reinicia. Bloquear o contacto e verificar a remoção sem rede. Confirmar que reabrir após o vencimento não recupera o conteúdo.
4. Cancelar a escolha de duração, editar uma mensagem normal e responder a outra. Confirmar que o texto anterior e a fotografia continuam disponíveis. Ensaiar o seletor com VoiceOver, texto grande e teclado físico.

Os [testes do modelo](HistoryTests/ConversationTimedTests.swift), [do marcador de leitura](HistoryTests/ConversationReadMarkerTests.swift) e [da interface compacta](HistoryTests/ConversationComposerTests.swift) cobrem a política de envio, o tratamento dos dados filtrados, a visibilidade, a perda de acesso e a disposição dos controlos.

## Editar mensagens de texto

Em conversas individuais, manter premida uma mensagem própria e escolher **Editar**. O compositor mostra a mensagem original. A cruz cancela a edição e o visto confirma a alteração. O rascunho de uma nova mensagem fica separado e volta ao compositor quando a edição termina. Trancar a app descarta a edição em curso. Uma edição já guardada na fila sobrevive ao reinício.

Como na 0.0.1, a janela de edição dura 24 horas desde a criação. O Next exige também que o servidor tenha aceite o original e que não exista outra edição por enviar dessa mensagem. Mensagens antigas sem data local de criação continuam legíveis e não ganham um prazo novo na atualização.

O lápis identifica uma mensagem editada. **Informação → Histórico** mostra a versão atual e as anteriores disponíveis, da mais recente para a mais antiga. Se o motor tiver limitado o histórico, a app assinala a falta de versões. O estado **A enviar edição…** refere-se à alteração em curso. Após a aceitação pelo servidor, o estado de entrega volta a descrever a mensagem original. As edições não recebem um recibo próprio.

Para verificar P04 e P05 (#19), deixar um rascunho, editar uma mensagem anterior e cancelar. Confirmar que o rascunho se manteve. Repetir sem rede, confirmar, trancar e reabrir. Voltar a ligar e verificar no outro iPhone a mesma linha atualizada, sem duplicação. Editar no sentido inverso e consultar o histórico nos dois aparelhos. Repetir na pesquisa e com uma mensagem recebida, que não deve oferecer **Editar**. Os [testes do compositor](HistoryTests/ConversationEditTests.swift) cobrem permissões, validade, reenvio após falha local e versões incompletas.

## Responder com citação

Manter premida uma mensagem de texto e escolher **Responder**. Também se pode deslizar uma mensagem recebida para a direita ou uma enviada para a esquerda. O texto já escrito fica no compositor. A cruz remove a citação e mantém o rascunho. A seleção desaparece ao trancar a app e ao iniciar uma edição. Se o original mudar enquanto se escreve, voltar a selecioná-lo para confirmar o novo conteúdo.

O Next permite responder a mensagens recebidas e a mensagens próprias já aceites pelo servidor, sem edição pendente. Não oferece esta ação em envelopes protegidos por código. No histórico, a citação usa o texto local confirmado pelo motor para aquela versão. Se faltar o original ou a versão, aparece **Mensagem indisponível**. Tocar numa citação verificada abre a mensagem no contexto da conversa, mesmo que esteja numa página anterior. A hora só aparece nos balões e na ficha de informação quando existe uma data local.

Para validar P04 e P05 (#19), escrever um rascunho e experimentar os dois gestos e o cancelamento. Verificar que deslizar na vertical continua a percorrer as mensagens. Enviar uma resposta em cada sentido, editar um original e confirmar que a citação preserva a versão anterior. Abrir a resposta pela pesquisa e tocar na citação. Confirmar o regresso à mensagem original. Trancar e reabrir com uma resposta por enviar e conferir que o rascunho não contém o texto citado. Os [testes da resposta](HistoryTests/ConversationReplyTests.swift) cobrem a direção do gesto, o comando, a versão, os limites da navegação e os estados do compositor.

## Reagir numa conversa individual

Manter premida uma mensagem de texto e escolher um emoji. O menu omite as reações próprias e desaparece ao atingir três. Tocar numa reação sob o balão para acompanhar o contacto ou retirar a própria reação. Manter o emoji premido para consultar os autores e tocar no nome do contacto para abrir a ficha. O número **2** aparece quando ambos usaram o mesmo emoji. Se a mensagem mudar durante a seleção, a app ignora o toque para evitar reagir ao texto errado. Voltar a abrir o menu na mensagem atualizada.

Para validar P04 e P05 (#19), repetir nos dois sentidos com a 0.0.1. Experimentar um coração partilhado, chegar ao limite e retirar um emoji. Sem rede, confirmar que **A enviar reação…** impede outro toque na mesma mensagem. Trancar e reabrir, voltar a ligar e verificar uma única alteração, com o rascunho intacto. Os [testes de reações](HistoryTests/ConversationReactionTests.swift) cobrem permissões, direção, limites, duplicados e comandos atrasados.

## Copiar e partilhar texto individual

Premir uma mensagem e escolher **Partilhar** ou **Copiar**. Em **Informação**, premir uma versão concreta ou uma citação verificada para usar apenas esse texto. A aplicação exclui citações indisponíveis e conteúdos protegidos por código. Não junta nomes, datas, ficheiros, reações ou outras versões à seleção.

**Copiar** segue a regra dos convites. A cópia fica na área de transferência local do iPhone durante cinco minutos, com [Handoff desativado para este item](https://developer.apple.com/documentation/uikit/uipasteboard/optionskey/localonly). Bloquear a aplicação não apaga uma cópia já pedida.

**Partilhar** abre a folha do sistema com [um fornecedor de texto UTF-8](https://developer.apple.com/documentation/uikit/uiactivityitemsconfiguration/init(itemproviders:)). O fornecedor volta a verificar a sessão, a direção e a versão quando o iOS pede os bytes. Cancelar, bloquear ou mudar de sessão invalida pedidos pendentes. Um destino que já recebeu o texto passa a controlar a sua própria cópia. A opção de cópia geral do sistema fica excluída para manter a política de cópia local.

Para validar P04 e P05 (#18 e #19), usar apenas dados de teste. Copiar uma mensagem recebida e outra enviada, incluindo emoji, espaços, uma edição e uma citação. Conferir os bytes de cada seleção e a expiração. Abrir **Partilhar**, cancelar e repetir com a mensagem alterada ou a aplicação trancada antes da leitura. Confirmar que não aparecem opções de exportação em conteúdo protegido. Os testes de [seleção](HistoryTests/ConversationExportTests.swift) e [partilha](HistoryTests/MessageShareTests.swift) abrangem estas verificações sem escrever na área de transferência do aparelho nem enviar texto a terceiros. Confirmar a apresentação e a expiração em iPhone.

## Reencaminhar uma mensagem ou um anexo

Manter premida uma mensagem recebida ou aceite pelo servidor, escolher **Reencaminhar**, pesquisar a conversa e confirmar o texto e o destino antes de tocar em **Enviar**. É possível escolher a mesma conversa. A lista inclui apenas ligações ativas e confirmadas da mesma conta. Conversas arquivadas, trancadas, bloqueadas ou apagadas ficam fora desta ação.

A confirmação usa um ecrã separado para conservar os dois rascunhos. Uma edição ou eliminação da mensagem durante a seleção invalida o pedido. O aviso de gravação refere-se à fila local. Verificar a entrega na conversa de destino, onde a cópia tem a indicação **Reencaminhada**. Ao copiar uma resposta, só segue o corpo atual da mensagem. Ficam de fora mensagens temporárias, conteúdo protegido ou de abertura única, versões anteriores, seleção múltipla e grupos.

Para fotografias, vídeos, mensagens de voz e documentos comuns, confirmar o nome, o tamanho e a legenda. Se faltar a cópia local de um anexo recebido, a app pede uma segunda confirmação em **Descarregar e reencaminhar**. Um anexo enviado cuja cópia local se perdeu fica indisponível. O motor valida a cópia na origem e cria uma transferência nova para o destino. Testar o cancelamento durante cada transferência e verificar que trancar o perfil ou alterar a sessão impede iniciar um novo envio. Se houver dúvida sobre o resultado, verificar a conversa de destino antes de repetir.

Os testes de [seleção](HistoryTests/ConversationExportTests.swift) e [leitura](HistoryTests/ConversationReplyTests.swift) cobrem a direção, o texto exato, as versões e a marca sem permissão de edição. A validação visual em aparelhos e a verificação de entrega com a 0.0.1 continuam pendentes.

## Eliminar uma mensagem neste iPhone

Manter a mensagem premida, escolher **Apagar** e confirmar **Eliminar para mim**. A ação local funciona sem rede e só atua na conversa e na versão escolhidas. Quando a mensagem ainda está na fila e o envio não começou, a eliminação impede o envio. Se já chegou à outra pessoa, esta mantém a sua cópia. A opção local fica indisponível durante um envio por confirmar, uma edição pendente ou uma reação pendente.

O Next envia ao motor o comando local `erase` com o identificador, a direção e o texto exato verificado no momento da confirmação. O menu guarda apenas o identificador, a direção, o prazo e um resumo do texto. Ao apagar a última mensagem recebida que ficou marcada como lida, a app aguarda que o Keychain guarde também o identificador da recebida anterior, quando existe. Se esta gravação falhar, a mensagem é mantida. Após a gravação, a app verifica de novo a sessão e a versão da mensagem antes de concluir a eliminação.

Para validar P04 e P05 (#19), testar a eliminação durante uma pesquisa e com uma resposta em preparação. Verificar que o texto do rascunho continua disponível, a citação desaparece do editor e uma resposta existente apresenta **Mensagem indisponível**. Confirmar que as mensagens por ler continuam certas após trancar e reabrir. Repetir com uma mensagem local por enviar, outra já recebida pela outra pessoa e uma mensagem alterada enquanto o diálogo está aberto. A operação não remove cópias já partilhadas fora da app.

A seleção de várias mensagens é tratada separadamente. Os testes [ConversationErasureTests](HistoryTests/ConversationErasureTests.swift) e [ConversationReadMarkerTests](HistoryTests/ConversationReadMarkerTests.swift) cobrem o modelo e a reabertura. A interação com o diálogo e o transporte entre aparelhos requerem validação própria.

## Marcar como eliminada para todos

Escolher **Apagar** e **Marcar como eliminada para todos** nas primeiras 24 horas após criar uma mensagem. A opção aplica-se a mensagens enviadas e já aceites pelo servidor, sem edição ou reação pendente. O Next verifica novamente o texto, o estado e o prazo ao confirmar. A operação `retract` prepara o pedido localmente e agenda o envio por Tor. **A enviar marcação…** indica que o pedido está pendente. **Marcada como eliminada** descreve o estado local. A outra pessoa pode conservar uma cópia e, consoante o cliente, consultar a mensagem marcada.

Manter premida uma mensagem marcada e escolher **Revelar** para ver o texto dessa versão na própria bolha. A leitura `reveal` devolve até 16 384 bytes de texto UTF-8. O texto fica oculto ao escolher **Ocultar**, ao sair da conversa, ao abrir a pesquisa ou outra vista, ou ao trancar a app. Uma resposta atrasada não volta a abrir a bolha. A operação recusa conteúdo protegido.

Para validar P04 e P05 (#19), testar a marcação recebida com uma resposta em preparação, uma pesquisa ou o histórico de versões aberto. Confirmar que a marca impede respostas, edições, reações e exportações, que a pesquisa deixa de encontrar o texto e que a lista, as citações e a informação da mensagem não o mostram, mesmo durante a revelação. Trancar e voltar a abrir a app. Confirmar que o texto volta a estar oculto.

Repetir sem rede com uma mensagem enviada elegível e confirmar o estado pendente até o servidor aceitar o pedido. A opção **Eliminar para mim** fica disponível quando já não há marcação nem reação pendente. Nesse caso a app usa `erase_marked` só neste dispositivo. Conferir os contadores após reabertura. Ver [ConversationRetractionTests](HistoryTests/ConversationRetractionTests.swift) para a verificação do modelo. Faltam os ensaios em aparelhos e o suporte da opção de eliminação definitiva por acordo entre os contactos.

## Vários contactos

1. Com uma conversa ativa, ler um segundo convite privado. Verificar os dois contactos em Conversas e Contactos. A pesquisa por nome deve abrir a conversa escolhida.
2. Enviar textos diferentes para cada contacto. Deixar ambos responder com a outra conversa aberta e conferir mensagens e recibos em cada histórico.
3. Criar e cancelar um convite pendente. Trancar a app, desbloquear e confirmar que os dois históricos continuam separados. Repetir depois de reiniciar o processo. Não utilizar conteúdo sensível.
4. Preencher os 100 lugares com contactos ou convites. Confirmar que adicionar outro não substitui qualquer contacto e que um cancelamento confirmado pelo servidor liberta um lugar.

O teste de integração em lab/interop/next_smp.py verifica duas sessões simultâneas atrás do mesmo proxy SOCKS de ensaio. Fecha e reabre uma enquanto a outra recebe mensagens. Os testes de iOS cobrem os 64 endereços do Keychain, a separação por perfil e a reserva de lugares livres. A validação num iPhone com mudanças físicas de rede continua necessária.

## Nome local do contacto

Na ficha de uma conversa direta, tocar em **Definir nome do contacto…**, por baixo do nome anunciado pelo contacto. Escrever um nome e tocar em **Concluído** ou sair do campo. Para voltar a usar o nome do perfil, apagar o texto e confirmar. O cabeçalho da ficha mantém sempre o nome do perfil recebido.

Como na 0.0.1 (370), **Conversas** e **Contactos** pesquisam pelo nome apresentado. Se estiver definido um nome local, é esse o nome usado na lista, na ordenação dos contactos, no título da conversa, nas opções, na lista de reações e no arquivo autorizado. A pesquisa de mensagens e a proteção das pré-visualizações continuam independentes.

A app aceita até 1 024 bytes em UTF-8 depois de retirar os espaços Unicode das extremidades. Recusa caracteres de controlo, os separadores de linha e parágrafo e os controlos de escrita bidirecional indicados no [contrato do motor](../crates/api/DIRECT.md). Um nome composto apenas por espaços remove a escolha local.

A operação `local_alias` compara o nome anterior byte a byte e grava a alteração no registo cifrado do contacto. Funciona sem rede e em conversas bloqueadas. O nome não entra no perfil partilhado, nos rascunhos das mensagens nem na fila de envio. Limpar o histórico ou apagar só a conversa preserva o nome. Apagar o contacto remove-o. Uma troca de sessão, o arquivo ou a perda de acesso invalidam uma alteração ainda em fila.

Para validar as issues #13 e #18, usar contactos de ensaio.

1. Sem rede, dar nomes locais diferentes a dois contactos com o mesmo nome de perfil. Confirmar a pesquisa nos dois separadores, o título, a reação e a ficha. Reiniciar e confirmar os nomes.
2. Alterar a fotografia no outro dispositivo. Confirmar a atualização na ficha e a manutenção do nome local. Alterar depois o nome do perfil remoto e confirmar que o cabeçalho da ficha acompanha o novo nome. O título da conversa deve manter o nome local. Conferir que o interlocutor não recebe a alteração local.
3. Repetir com uma conversa trancada e uma bloqueada. Confirmar que as prévias protegidas continuam ocultas. Verificar a listagem do arquivo apenas com autorização. Testar a remoção do nome e da conversa em separado.
4. Alterar o nome e fechar a ficha por gesto antes de tocar em **Concluído**. Confirmar a gravação ao voltar à conversa. Repetir com um nome demasiado longo. A conversa original deve mostrar o aviso sem reproduzir o texto introduzido. Ao trancar ou sair da conversa, o aviso e a edição em memória devem desaparecer.

Os [testes do nome local](HistoryTests/ContactAliasTests.swift) cobrem o contrato, a pesquisa, a validação de Unicode, alterações concorrentes e a privacidade da lista. Os [testes do campo](HistoryTests/ContactAliasFieldTests.swift) verificam a apresentação em ecrãs compactos e com texto grande.

## Mudanças de nome do contacto

Quando o contacto muda o nome do perfil, surge um aviso discreto na conversa, por exemplo «contacto Ana alterado para Eva». O aviso usa os nomes anunciados pelo contacto e inclui a hora quando disponível. Alterar só a fotografia ou o nome local não gera aviso. Remover o nome local volta a mostrar o nome de perfil mais recente.

O [motor](../crates/api/DIRECT.md) fornece até 64 avisos em `name_changes`. A app intercala os avisos com as mensagens pela posição `after_rows` e pela ordem de receção. A paginação conta os dois tipos de linha. Só as mensagens entram na pesquisa, nas prévias, nas ações de mensagem e na contagem de não lidas. A marca de leitura exige que o fim da última mensagem fique visível. Ver uma página só com avisos não basta.

Para validar com perfis de ensaio na 0.0.1 (370) e na 2.0, seguir estes passos.

1. Na 370, mudar o nome antes da primeira mensagem, duas vezes entre mensagens e depois da última. Na 2.0, conferir a ordem e a hora. Pesquisar uma mensagem, saltar para o resultado e confirmar o contexto. Os avisos não devem ter menu de mensagem nem aparecer nos resultados.
2. Com nome local definido, confirmar o aviso e a atualização da ficha. Retirar o nome local e confirmar o nome novo nas listas e na conversa. Trancar e reabrir com o PIN. Os nomes antigos só devem aparecer no histórico autorizado.
3. Apagar só a conversa na 2.0 e mudar o nome na 370. Confirmar que a conversa continua fora de **Conversas**. Abrir por **Contactos** e confirmar que há apenas o novo aviso. Em **Limpar conversa**, confirmar com o PIN e reabrir. A conversa deve estar vazia e continuar fora da lista até haver uma nova mensagem.
4. Repetir a limpeza com um contacto bloqueado. Se entretanto tiver chegado outro aviso numa conversa ativa, a confirmação antiga deve falhar sem apagar o histórico novo.

Os [testes do histórico misto](HistoryTests/ContactNameChangeTests.swift) cobrem a ordem, a paginação, a pesquisa, a leitura, a proteção, os nomes Unicode e a limpeza. O [teste de apresentação](HistoryTests/ContactNameChangeViewTests.swift) cobre nomes compridos em ecrãs compactos e tamanhos de texto de acessibilidade.

## Editar e publicar o perfil da conta

Em **Definições**, abrir o perfil e preencher o nome, a **Bio** e, se necessário, **Adicionar descrição**. **Repor** recupera o perfil guardado. **Guardar** mostra os dados a publicar. Confirmar com **Guardar e avisar contactos**. Ao fechar uma edição é possível guardar, descartar ou continuar a editar. Os nomes locais definidos nas fichas dos contactos mantêm-se só neste dispositivo.

A bio admite uma linha com até 160 bytes JSON. A descrição admite várias linhas e até 2048 bytes JSON. Acentos, emojis e caracteres com escape podem ocupar mais de um byte. Se a fotografia e o texto não couberem juntos no convite, **Ajustar fotografia** prepara uma versão mais pequena para rever antes de guardar. Apagar o texto de um campo e confirmar remove-o do perfil partilhado.

Antes de enviar ou aceitar um pedido de contacto direto, usar **Rever o meu perfil** para consultar os textos escolhidos. O modo incógnito usa apenas o pseudónimo. A ficha do contacto apresenta a bio e a descrição como texto simples. Estes campos ficam fora da pesquisa, das prévias de conversa e dos grupos. Os perfis com texto usam o formato local cifrado v3. As versões anteriores do Next não leem este formato. O [teste isolado da publicação](HistoryTests/ProfileDetailsTests.swift) cobre reabertura, alteração do conteúdo após aprovação, exclusão de outras contas e remoção dos campos.

Como na 0.0.1 (370), o campo retira os espaços das extremidades. Os nomes novos seguem `valid_direct_update`. Aceitam até 50 valores escalares Unicode ou 128 bytes em UTF-8. O limite absoluto é de 200 bytes. Os caracteres de controlo, os separadores de linha e parágrafo e as marcas de direção excluídas pelo motor impedem a gravação. Se um nome antigo tiver uma dessas marcas, a app mostra um aviso e pede a correção antes de alterar a fotografia ou adicionar um contacto. Só o pedido de correção usa os bytes exatos do nome antigo em `expected`.

A confirmação fica associada ao perfil desbloqueado, à versão editada e ao conjunto de identidades diretas já apresentadas. Mudar de conta, trancar ou substituir um contacto invalida a confirmação aberta. Enquanto alguma conversa estiver a abrir, indisponível ou por recuperar, a app adia a gravação e preserva as decisões anteriores. Volta a verificar o conjunto ao confirmar. As ligações incógnitas, os pedidos ainda por aceitar, os contactos bloqueados e os contactos apagados ficam excluídos. O arquivo, o PIN da conversa e apagar apenas a conversa preservam a ligação normal ao contacto. A edição não abre o histórico.

A primeira edição confirmada substitui o antigo ficheiro de fotografia por um registo cifrado da decisão, da imagem e dos destinos pendentes. A gravação é atómica e antecede qualquer envio. Perfis antigos continuam a abrir com o nome inicial protegido pelo PIN e com a imagem anterior, se existir. Uma falha ao abrir o ficheiro permite recuperar a conta com o nome inicial, suspende os envios da app e exige uma escolha explícita para substituir ou remover a imagem. As versões anteriores que só sabem ler o JPEG não interpretam o novo formato.

O [contrato de publicação](../crates/api/DIRECT.md) distingue a confirmação inicial de um nome antigo da mudança efetiva. Uma ligação antiga com `name_confirmation_required` não inicia envios ao desbloquear. Depois de o titular guardar uma fotografia, a app confirma primeiro o nome da ligação antiga sem imagem e volta a ler o estado. Se nome e fotografia mudarem em conjunto, o contacto pode receber primeiro a alteração da fotografia com o nome anterior. Se o nome antigo precisar de correção, o motor exige primeiro o novo nome com a fotografia já partilhada. Se faltar a imagem exigida, a app pede revisão em Definições e conserva a pendência.

A fila de saída termina os envios anteriores e aguarda a confirmação da ligação. Uma interrupção entre a aceitação pelo motor e a gravação local pode deixar duas versões possíveis do nome. Depois de desbloquear, a app verifica qual foi confirmada, sem criar um segundo anúncio. Uma nova gravação substitui as decisões locais por enviar. Os pacotes já entregues ao motor seguem a ordem da fila. Cada confirmação só se aplica às identidades autorizadas no momento da gravação.

Se o ficheiro ficar ilegível, o nome inicial da conta pode diferir do último nome partilhado. Ao confirmar uma substituição ou remoção, cada ligação já inicializada verifica localmente o nome escolhido antes de alterar a fotografia. Se a verificação falhar, o editor pede o **Nome anteriormente partilhado**. O titular pode confirmá-lo para as ligações pendentes. Uma resposta errada mantém a alteração suspensa. A app não mostra os nomes dos contactos nesta recuperação nem usa uma alcunha para adivinhar o nome anterior. As ligações antigas sem nome registado continuam a exigir a confirmação do nome visível e nova leitura do estado.

Para validar P01 com contas de ensaio nas duas versões, seguir estes passos.

1. Abrir um perfil da 373 com fotografia. Confirmar que o nome se mantém e que reabrir sem editar não gera qualquer atualização. Editar o nome, tocar em **Repor**, fechar e confirmar que nada mudou no outro dispositivo.
2. Alterar apenas o nome. Confirmar o novo nome no diálogo de saída, trancar, voltar a abrir com o PIN e verificar o nome na ficha do outro dispositivo. A fotografia deve manter-se e a alcunha local continuar a ter prioridade na lista.
3. Alterar nome e fotografia sem rede. Guardar uma segunda edição antes da ligação. Reabrir e confirmar o último nome e a última imagem. Repetir com remoção e com um contacto ainda em fase de confirmação.
4. Verificar que uma identidade incógnita não recebe o nome ou a imagem. Bloquear ou apagar um contacto durante uma pendência. Uma ligação nova que reutilize a mesma posição não deve herdar a edição antiga.
5. Deixar uma edição por enviar e simular uma ligação indisponível. Tentar guardar outra edição antes e depois de abrir o diálogo de confirmação. A gravação deve aguardar a recuperação da ligação. Ao reabrir, a edição mais recente deve usar o nome que o contacto ainda conhece.
6. Nos testes de recuperação, usar um perfil de ensaio criado como «Ana» que tenha partilhado «Eva» e uma fotografia. Após uma falha de leitura, confirmar «Eva» e remover a imagem. Repetir com outro nome novo. Verificar que um nome anterior errado não remove a fotografia e que indicar «Eva» permite concluir a operação.

Os [testes da decisão e da fila](HistoryTests/ProfileDeliveryTests.swift) cobrem validação, destinos, consentimento e interrupções. Os [testes da edição](HistoryTests/ProfileEditingTests.swift) e do [armazenamento de fotografia](HistoryTests/ProfilePhotoTests.swift) cobrem o ecrã, o PIN, o ficheiro cifrado, a atualização do formato anterior e a retoma.

## Fotografia do contacto

### Publicar a fotografia do perfil

Em Definições, abrir o perfil, escolher a câmara, a fototeca ou uma imagem copiada e confirmar o recorte. O botão de remoção e a ação Repor só alteram o rascunho até Guardar. Tal como no arranque da 0.0.1, o primeiro perfil começa apenas com o nome. O JPEG é criado num novo contexto, sem transportar os metadados originais. A aplicação limita a imagem enviada a 10 400 caracteres com o prefixo de dados, abaixo do máximo de 12 500 da referência. Assim a primeira confirmação híbrida também inclui a fila de resposta e o nome completo sem precisar de compressão.

O perfil local mantém a fotografia fora do item de Keychain, num ficheiro com proteção completa e excluído de cópias de segurança. Uma subchave do perfil aberta após o PIN protege este ficheiro. Se a leitura falhar, a aplicação permite recuperar a conta sem transmitir remoções aos contactos. Em Definições, a ação Remover fotografia pede confirmação explícita para substituir o ficheiro danificado e informar os contactos que tinham a fotografia. Cancelar mantém os dados originais. Uma identidade diferente usa um convite privado, que não recebe esta fotografia nem as suas atualizações.

Antes de adicionar ou aceitar um contacto, o aviso descreve os campos da apresentação que vai ser enviada. Só inclui a fotografia se a conta e a identidade corresponderem e a imagem estiver disponível. Se o perfil mudar entre a apresentação do aviso e o envio, a aplicação exige uma nova escolha.

O pedido e a confirmação incluem a imagem no perfil cifrado. O QR permanece inalterado. Uma conversa ativa retoma apenas as edições confirmadas para essa ligação. O motor persiste um evento de perfil na mesma transação que o pacote pendente. Um reinício recupera o mesmo envio e a tarefa de rede segue o percurso habitual por Tor. Guardar indica sucesso local. A receção pode demorar se a app estiver bloqueada ou sem ligação.

Para validar P01 com dois dispositivos, escolher apenas imagens de teste. Experimentar convites nos dois sentidos com a 0.0.1, substituir a fotografia sem enviar texto, bloquear antes da entrega e reabrir. Verificar a alteração no outro dispositivo, repetir com remoção e confirmar que cancelar o recorte ou repor o rascunho conserva a imagem anterior. Os [testes do perfil](HistoryTests/ProfilePhotoTests.swift) cobrem o formato, o ficheiro, o isolamento e a remoção. A autorização da câmara e a proteção de dados em aparelho físico exigem validação própria.

### Bloquear um contacto

Em Conversas, abrir a ficha e confirmar **Bloquear contacto**. A ação interrompe o envio e a receção desta ligação. A conversa passa a só de leitura, sai de Contactos e continua disponível em Conversas. Permite pesquisar, consultar versões, revelar uma mensagem marcada, apagar localmente e arquivar. O compositor e o rascunho deixam de estar disponíveis. Um convite diferente pode criar outra ligação.

A app tenta remover a nossa fila ao receber uma rota Tor após o bloqueio e em cada reabertura com remoção pendente. Se a tentativa falhar, o rodapé permite repetir. Não libertar a identidade da conversa como se fosse um convite cancelado. Mesmo após confirmação, a fase continua a ser `blocked` e as mensagens locais ficam disponíveis.

Para verificar P03 e P05, bloquear sem rede após um envio de resultado incerto. Trancar e reabrir, procurar uma mensagem antiga, apagar a tentativa localmente e voltar a ligar o Tor. Verificar que só desaparece a indicação de remoção pendente, sem voltar a enviar mensagens ou fotografias. Repetir com outra conversa ativa e verificar que essa continua a receber. Não registar identificadores, mensagens ou dados de rede. Ver [testes do modelo](HistoryTests/ContactBlockTests.swift).

### Apresentar a fotografia recebida

Uma conversa ativa pode incluir `image` no snapshot do motor. A aplicação aceita PNG e JPEG em base64 até 12 500 bytes com o prefixo, com uma única imagem e dimensões até 2048 × 2048. O iOS gera uma miniatura de até 576 píxeis na fila local da conversa. A vista conserva apenas a miniatura e uma impressão digital no snapshot para evitar leituras repetidas. O bloqueio limpa o snapshot. Não há pedidos de rede para obter a imagem, ficheiros auxiliares ou cache partilhada entre perfis.

Um perfil antigo, ausente, removido ou com imagem inválida mantém o ícone habitual até o motor receber uma fotografia válida. Para verificar P01, mudar a fotografia na 0.0.1 sem mudar o nome nem enviar mensagens. Conferir a atualização em Conversas, Contactos, no título, em Mais e na ficha aberta. Remover a fotografia e testar novamente depois de bloquear e desbloquear. Confirmar que um segundo contacto com o mesmo nome conserva a sua própria imagem. Os [testes do componente](HistoryTests/ContactPhotoTests.swift) usam apenas imagens sintéticas.
