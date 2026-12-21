# Mensagens na demonstração iOS

Esta implementação de SwiftUI usa o estado em memória da demonstração. As referências de comportamento foram [ChatView](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/ChatView.swift), ChatItemInfoView, ChatItemForwardingView, ComposeView e ChatTypes na build 368. A vista conserva as cores, o papel de parede, os balões e os controlos da primeira migração. Ver [proveniência e licença](README.md).

## Verificação

- R030. Pesquisar no menu da conversa, filtrar por ligação, resposta ou reação e tocar num resultado para voltar ao contexto. As mensagens anteriores são carregadas em blocos de 40 quando existentes no estado local.
- R036 e R038. Escrever um rascunho e trocar de contacto. Reabrir, arrastar uma mensagem recebida para a direita ou uma enviada para a esquerda e enviar a resposta. Tocar na resposta deve mostrar o original.
- R039 a R042. Manter um balão premido para editar texto próprio, copiar para a área de transferência local, reagir, consultar versões, selecionar vários, apagar ou reencaminhar. As reações são as do utilizador local e o limite é três por mensagem. A cópia para outra conversa usa identificadores novos e mantém a ordem de origem. O reencaminhamento recusa destinos bloqueados, arquivados, trancados ou sem permissão de escrita. Por precaução os cofres ficam fora deste percurso até existir autorização de acesso.
- R046 e R047. Ativar escrita em direto no menu da conversa e confirmar o texto no compositor. Ao escrever um URL HTTP ou HTTPS, a opção de prévia local acrescenta apenas o nome do servidor. Recusar e voltar a autorizar no menu. Nenhuma destas ações contacta a rede.
- R053. No grupo, escrever @ e escolher a pessoa por identificador. A lista usa contactos locais de demonstração elegíveis enquanto a lista real de membros não estiver integrada.

As ações de rede, incluindo receção após perda de ligação (R037), validação de membros, reações remotas, prévias obtidas por Tor e entrega em direto, ficam dependentes do novo motor. A proteção física dos dados não é exercitada aqui. O código de apresentação exclui mensagens assinaladas como protegidas da citação, da pesquisa e da cópia.

Os testes em [Tests/main.swift](Tests/main.swift) exercitam as regras locais e [MessageTests.swift](XauXatNextUITests/MessageTests.swift) cobre rascunhos, envio e pesquisa em simulador. A paridade de gestos, VoiceOver e apresentação com teclado físico continua a precisar de um aparelho.
