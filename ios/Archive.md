# Arquivo de conversas diretas

P04 e P09 · [#18](https://github.com/eXsoria/XauXat-Next/issues/18) · [#27](https://github.com/eXsoria/XauXat-Next/issues/27) · [#59](https://github.com/eXsoria/XauXat-Next/issues/59) · R065

O utilizador pode arquivar uma conversa ativa por deslize, em **Mais** ou na ficha do contacto. A confirmação pede o PIN da aplicação. Para voltar a mostrá-la, abrir **Definições → Privacidade e segurança → Conversas arquivadas**, confirmar o PIN e tocar em **Mostrar**. A lista protegida apresenta apenas nome e avatar. Se o histórico estiver indisponível, a ação devolve a conversa à lista para a recuperação habitual.

O Next usa a mesma verificação e espera entre tentativas da abertura da aplicação. Uma autorização para arquivar uma conversa específica não abre a lista. A autorização de gestão dura até sair do ecrã, interromper a aplicação ou bloquear o perfil. O PIN próprio do arquivo da referência aplica-se a grupos. A proteção individual de **Trancar**, o PIN de grupos, a biometria e a verificação de direitos Plus ficam nas tarefas respetivas. A referência 370 inclui Plus na beta. A gestão e reposição das conversas existentes deve continuar disponível após perder esse acesso.

## Persistência e alcance

O perfil cifrado no Keychain contém uma lista opcional com a posição local e o identificador do âmbito de histórico de cada conversa. O âmbito deriva do ambiente, do perfil e da conversa. Uma posição ainda sem identidade fica reservada durante o restauro. Um perfil antigo começa com a lista vazia. Uma lista inválida impede a abertura do perfil. Nunca substituir um perfil ilegível por um novo.

As sessões arquivadas mantêm o histórico, rascunhos, marcadores de leitura e receção via Tor. A lista pública de sessões omite essas conversas antes de calcular resultados, seleções ou contadores. A ocultação é local. Não envia eventos ao contacto, não apaga o histórico e não liberta uma vaga para convites. A integração futura de notificações e partilha tem de aplicar a mesma regra antes de apresentar dados. Uma versão anterior que desconheça este campo pode revelar as conversas ou perder o índice ao substituir o perfil. Evitar descer de versão com conversas arquivadas.

## Verificação

Os [testes do arquivo](HistoryTests/ConversationArchiveTests.swift) usam contas aleatórias isoladas no Keychain de testes. Cobrem os âmbitos, a reutilização de posição, a reabertura e remoção, o cancelamento, as concessões expiradas e o limite comum de tentativas.

Num iPhone de ensaio, criar dois contactos de teste com o mesmo nome. Receber mensagens em ambos. Arquivar apenas um e confirmar que a lista, Contactos, pesquisa, seleção, atalhos de convite e indicadores de leitura só mostram o outro. Receber nova mensagem no contacto arquivado e reiniciar a aplicação. Confirmar que os dois contactos continuam separados, que a gestão requer o PIN e que o regresso do segundo plano revoga a autorização. Tocar em **Mostrar** e verificar o histórico, o rascunho e as mensagens por ler. Repetir pelas três entradas e testar o cancelamento durante a autenticação e os temas claro e escuro.
