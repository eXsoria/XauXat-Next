# XauXat 2.0 para duas pessoas

O percurso **Conversas → Nova conversa** depende da ABI v3 do motor Rust e do gestor Tor embebido. Usa uma pasta própria em `Application Support/XauPaired`, uma identidade aleatória e um serviço Keychain separados da demonstração e do histórico local. O nome visível vem do contacto e não prova a sua identidade. Usar apenas texto de ensaio. Há até oito conversas ou convites em simultâneo por perfil. É o limite atual da ABI v3. Cada conversa tem pasta, chave e sessão próprias. Todas partilham a ligação Tor, sem partilhar o conteúdo nem os recibos.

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

## Vários contactos

1. Com uma conversa ativa, ler um segundo convite privado. Verificar os dois contactos em Conversas e Contactos. A pesquisa por nome deve abrir a conversa escolhida.
2. Enviar textos diferentes para cada contacto. Deixar ambos responder com a outra conversa aberta e conferir mensagens e recibos em cada histórico.
3. Criar e cancelar um convite pendente. Trancar a app, desbloquear e confirmar que os dois históricos continuam separados. Repetir depois de reiniciar o processo. Não utilizar conteúdo sensível.
4. Preencher os oito lugares com contactos ou convites. Confirmar que adicionar outro não substitui qualquer contacto e que um cancelamento confirmado pelo servidor liberta um lugar.

O teste de integração em lab/interop/next_smp.py verifica duas sessões simultâneas atrás do mesmo proxy SOCKS de ensaio. Fecha e reabre uma enquanto a outra recebe mensagens. Os testes de iOS verificam as oito entradas de Keychain e a separação por perfil. A validação num iPhone com mudanças físicas de rede continua necessária.

## Fotografia do contacto

### Publicar a fotografia do perfil

Em Definições, abrir o perfil, escolher a câmara, a fototeca ou uma imagem copiada e confirmar o recorte. O botão de remoção e a ação Repor só alteram o rascunho até Guardar. Tal como no arranque da 0.0.1, o primeiro perfil começa apenas com o nome. O JPEG é criado num novo contexto, sem transportar os metadados originais. A aplicação limita a imagem enviada a 10 400 caracteres com o prefixo de dados, abaixo do máximo de 12 500 da referência. Assim a primeira confirmação híbrida também inclui a fila de resposta e o nome completo sem precisar de compressão.

O perfil local mantém a fotografia fora do item de Keychain, num ficheiro com proteção completa e excluído de cópias de segurança. Uma subchave do perfil aberta após o PIN protege este ficheiro. Se a leitura falhar, a aplicação permite recuperar a conta sem transmitir remoções aos contactos. Em Definições, a ação Remover fotografia pede confirmação explícita para substituir o ficheiro danificado e informar os contactos que tinham a fotografia. Cancelar mantém os dados originais. Uma identidade diferente usa um convite privado, que não recebe esta fotografia nem as suas atualizações.

Antes de adicionar ou aceitar um contacto, o aviso descreve os campos da apresentação que vai ser enviada. Só inclui a fotografia se a conta e a identidade corresponderem e a imagem estiver disponível. Se o perfil mudar entre a apresentação do aviso e o envio, a aplicação exige uma nova escolha.

O pedido e a confirmação incluem a imagem no perfil cifrado. O QR permanece inalterado. Uma conversa ativa compara a fotografia com a última alteração guardada para esse contacto ao reabrir e depois de Guardar. O motor persiste um evento de perfil na mesma transação que o pacote pendente. Um reinício recupera o mesmo envio e a tarefa de rede segue o percurso habitual por Tor. Guardar indica sucesso local. A receção pode demorar se a app estiver bloqueada ou sem ligação.

Para validar P01 com dois dispositivos, escolher apenas imagens de teste. Experimentar convites nos dois sentidos com a 0.0.1, substituir a fotografia sem enviar texto, bloquear antes da entrega e reabrir. Verificar a alteração no outro dispositivo, repetir com remoção e confirmar que cancelar o recorte ou repor o rascunho conserva a imagem anterior. Os [testes do perfil](HistoryTests/ProfilePhotoTests.swift) cobrem o formato, o ficheiro, o isolamento e a remoção. A autorização da câmara e a proteção de dados em aparelho físico exigem validação própria.

### Apresentar a fotografia recebida

Uma conversa ativa pode incluir `image` no snapshot do motor. A aplicação aceita PNG e JPEG em base64 até 12 500 bytes com o prefixo, com uma única imagem e dimensões até 2048 × 2048. O iOS gera uma miniatura de até 576 píxeis na fila local da conversa. A vista conserva apenas a miniatura e uma impressão digital no snapshot para evitar leituras repetidas. O bloqueio limpa o snapshot. Não há pedidos de rede para obter a imagem, ficheiros auxiliares ou cache partilhada entre perfis.

Um perfil antigo, ausente, removido ou com imagem inválida mantém o ícone habitual até o motor receber uma fotografia válida. Para verificar P01, mudar a fotografia na 0.0.1 sem mudar o nome nem enviar mensagens. Conferir a atualização em Conversas, Contactos, no título, em Mais e na ficha aberta. Remover a fotografia e testar novamente depois de bloquear e desbloquear. Confirmar que um segundo contacto com o mesmo nome conserva a sua própria imagem. Os [testes do componente](HistoryTests/ContactPhotoTests.swift) usam apenas imagens sintéticas.
