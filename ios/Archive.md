# Arquivo de conversas e grupos

P04 e P09 · [#18](https://github.com/eXsoria/XauXat-Next/issues/18) · [#27](https://github.com/eXsoria/XauXat-Next/issues/27) · [#59](https://github.com/eXsoria/XauXat-Next/issues/59) · R065

O utilizador pode arquivar uma conversa ativa por deslize, em **Mais** ou na ficha do contacto. A confirmação pede o PIN da aplicação. Para voltar a mostrá-la, abrir **Definições → Privacidade e segurança → Conversas arquivadas**, confirmar o PIN e tocar em **Mostrar**. A lista protegida apresenta apenas nome e avatar. Se o histórico estiver indisponível, a ação devolve a conversa à lista para a recuperação habitual.

O Next usa a mesma verificação e espera entre tentativas da abertura da aplicação. Uma autorização para arquivar uma conversa específica não abre a lista. A autorização de gestão dura até sair do ecrã, interromper a aplicação ou bloquear o perfil.

## Grupos

Na beta o acesso Plus está incluído. A criação do PIN de arquivo, uma nova ocultação e um novo trinco exigem o respetivo acesso quando a ação é autorizada. Se o plano mudar, podes continuar a abrir, mostrar, destrancar e alterar o PIN de arquivo já configurado. Esta regra aplica-se também ao arquivo e aos trincos das conversas diretas.

Em **Grupos**, deslizar para a esquerda, manter premida uma linha ou abrir o menu da conversa. **Arquivar** retira o grupo da lista, da pesquisa e dos contadores. A receção continua pelo Tor. Na primeira utilização, escolher entre o PIN da aplicação e um PIN próprio de seis dígitos para o arquivo deste perfil. **Definições → Privacidade e segurança → PIN dos grupos arquivados** permite alterar o método após confirmar o anterior.

Para consultar o arquivo, tocar no botão de arquivo ao lado da pesquisa de grupos. Tanto o PIN da aplicação como o PIN próprio são introduzidos exclusivamente no formulário protegido. A pesquisa só filtra nomes. Três erros bloqueiam o acesso durante uma hora. Sair pelo botão **Fechar**, sair da conversa protegida, trocar de separador ou interromper a aplicação invalida o acesso temporário. Para devolver um grupo à lista, escolher **Mostrar** e autenticar novamente.

**Trancar** protege um grupo individual com o PIN da aplicação ou outro PIN próprio. O nome continua pesquisável e a linha mostra o indicador local de mensagens por ler. A prévia passa a **Conversa trancada** e o contador do separador exclui o grupo. Para abrir a conversa trancada ou remover a proteção é necessário o respetivo PIN. Um PIN próprio esquecido não é recuperável. Mostrar um grupo arquivado mantém o trinco. Sair da conversa ou interromper a aplicação encerra o acesso protegido.

O Keychain local conserva o índice do arquivo por perfil, com identificadores derivados da conta e do grupo. Os trincos individuais e o PIN do arquivo têm âmbitos separados. Esta proteção é local à interface. As mensagens continuam na base de dados cifrada do motor. Evitar instalar versões anteriores que desconheçam o arquivo ou os trincos de grupo.

## Seleção em Conversas e Contactos

Em **Selecionar mais**, o menu **Mais ações** permite arquivar o conjunto ou limpar os históricos. O arquivo fica guardado numa só atualização do perfil. Limpar mantém os contactos e as conversas. O caixote do lixo mantém o efeito da 370. Em Conversas apaga as conversas mantendo os contactos ativos e remove os bloqueados. Em Contactos remove silenciosamente os contactos. Cada confirmação pede o PIN da aplicação.

O lote só inclui os itens visíveis e destrancados da lista atual. Uma alteração da seleção durante o PIN invalida a autorização. Uma falha durante a limpeza ou eliminação interrompe o lote e indica quantas operações terminaram. Os sucessos saem da seleção. Para continuar, rever os itens que restam e voltar a confirmar. Os testes sintéticos em [ConversationArchiveTests](HistoryTests/ConversationArchiveTests.swift) e [ConversationClearTests](HistoryTests/ConversationClearTests.swift) cobrem colisões no arquivo, autorizações e repetição parcial.

## Persistência e alcance das conversas diretas

O perfil cifrado no Keychain contém uma lista opcional com a posição local e o identificador do âmbito de histórico de cada conversa. O âmbito deriva do ambiente, do perfil e da conversa. Uma posição ainda sem identidade fica reservada durante o restauro. Um perfil antigo começa com a lista vazia. Uma lista inválida impede a abertura do perfil. Nunca substituir um perfil ilegível por um novo.

As sessões arquivadas mantêm o histórico, rascunhos, marcadores de leitura e receção via Tor. A lista pública de sessões omite essas conversas antes de calcular resultados, seleções ou contadores. A ocultação é local. Não envia eventos ao contacto, não apaga o histórico e não liberta uma vaga para convites. A integração futura de notificações e partilha tem de aplicar a mesma regra antes de apresentar dados. Uma versão anterior que desconheça este campo pode revelar as conversas ou perder o índice ao substituir o perfil. Evitar descer de versão com conversas arquivadas.

## Verificação

Os [testes do arquivo](HistoryTests/ConversationArchiveTests.swift) usam contas aleatórias isoladas no Keychain de testes. Cobrem os âmbitos, a reutilização de posição, a reabertura e remoção, o cancelamento, as concessões expiradas e o limite comum de tentativas.

Num iPhone de ensaio, criar dois contactos de teste com o mesmo nome. Receber mensagens em ambos. Arquivar apenas um e confirmar que a lista, Contactos, pesquisa, seleção, atalhos de convite e indicadores de leitura só mostram o outro. Receber nova mensagem no contacto arquivado e reiniciar a aplicação. Confirmar que os dois contactos continuam separados, que a gestão requer o PIN e que o regresso do segundo plano revoga a autorização. Tocar em **Mostrar** e verificar o histórico, o rascunho e as mensagens por ler. Repetir pelas três entradas e testar o cancelamento durante a autenticação e os temas claro e escuro.
