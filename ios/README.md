# XauXat Next para iPhone

Migração da interface do XauXat 368 em [#75](https://github.com/eXsoria/XauXat-Next/issues/75). O [PR de integração](https://github.com/eXsoria/XauXat-Next/pull/84) reúne as sete áreas da aplicação, as [ligações externas de demonstração](Links.md) e a [localização](Localization.md). Para ensaiar o conjunto, usar a branch `ios/368-integrated`. O [inventário de percursos](../docs/percursos-368.csv) descreve os resultados esperados na referência. Os testes desta demonstração cobrem apenas parte desses percursos. Ver [estado e lacunas de cada área](Paridade.md).

## Executar

Abrir [XauXatNext.xcodeproj](XauXatNext.xcodeproj) em Xcode 26, selecionar o esquema partilhado XauXatNext e um simulador de iPhone. Usar ⌘R para explorar ou ⌘U para testar. O projeto tem como alvo iOS 15 ou superior. A navegação em iOS 26 usa as abas nativas. Os sistemas anteriores usam a barra flutuante da referência.

A partir da raiz do repositório, para compilar apenas a aplicação no Mac:

```sh
xcodebuild -project ios/XauXatNext.xcodeproj -scheme XauXatNext -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build
```

O [workflow](../.github/workflows/ios-ui.yml) compila a aplicação e os testes, abre a demonstração num simulador e recolhe capturas do XCTest. O teste Linux analisa a sintaxe Swift e executa as verificações de DemoInbox e da seleção de partilha. Só o Xcode valida a compilação com SwiftUI.

## O que experimentar

| Área | Ensaio local |
| --- | --- |
| #77 · Navegação e privacidade | Explorar as cinco abas, pesquisar, deslizar para silenciar, arquivar e trancar. Configurar um PIN fictício em Definições antes de limpar uma conversa. Sair da aplicação com uma folha aberta e regressar. |
| #78 · [Identidades](Account.md) | Criar um perfil, editar o avatar, alternar identidades, proteger uma delas, alterar tema e ícone. O bloqueio da aplicação acompanha a troca de perfil. |
| #79 · [Mensagens](Messages.md) | Continuar um rascunho, responder por gesto, editar, reagir, pesquisar e reencaminhar. |
| #80 · [Contactos e grupos](People.md) | Criar um convite, gerir membros e testar restrições de envio, menções e chamadas. |
| #81 · [Cofres](Vault.md) | Criar, trancar, reabrir, simular convites e alertas de ficheiros, verificar o limite com anexos e amostras. |
| #82 · Partilha | Selecionar a extensão na folha de partilha do iOS. Inspecionar tipos declarados e destinos fictícios. A extensão não carrega o conteúdo nem envia. |
| #83 · [Multimédia](Media.md) | Ensaiar voz, anexos, conteúdo de visualização única e controlos de chamada com exemplos gerados localmente. |

Usar apenas dados e códigos fictícios. A sessão termina ao fechar o processo. O ícone alternativo é uma preferência do próprio iOS. O PIN de exemplo escolhido no primeiro arranque vale apenas durante a sessão. O atalho Explorar inicia a sessão sem PIN. Os bloqueios em memória servem para testar o percurso da interface. Não há proteção de produção, persistência de conversas, biometria, pedidos de permissões, captura de multimédia, CallKit, compras, notificações do sistema ou entrega real. A aplicação usa um identificador separado e usa pt-PT para os textos sem tradução e disponibiliza parte dos rótulos em 18 idiomas.

Falta ligar a apresentação à API de #5, incluindo Tor, servidores SimpleX e notificações, e validar o fluxo completo de #26. Manter em aberto os casos de retoma, ligações externas, localização, extensões de notificações, acessibilidade, aparelhos físicos e assinatura. Comparar ambos os temas e movimento reduzido com a referência.

## Proveniência

Referência [eXsoria/XauXat, 141caa446](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared), 21 de dezembro de 2026. A [licença do repositório de origem](LICENSE.reference) acompanha as adaptações. Mantêm-se os direitos dos respetivos autores e titulares. A revisão de atribuição, da marca e dos recursos antes de qualquer distribuição continua em #3.

- XauXatHomeView.swift e XauXatSettingsStyle.swift foram acrescentados no XauXat relativamente à base SimpleX 4df04bdb. Foram adaptados os controlos, a navegação, as boas-vindas, as linhas de lista, a ficha de nova conversa, definições e temas. Foram removidas dependências do modelo e serviços do fork.
- De Shared/ContentView.swift, com aviso original de Evgeny Poberezkin, foi isolada a vista XauXatMask acrescentada no XauXat. AppIcon, xauxat-mask e xauxat-chat-wallpaper vêm do catálogo Shared/Assets.xcassets. Os PNG e o SVG são os da referência.
- DemoInbox, projeto, testes e a implementação de conversa para o novo modelo são específicos desta demonstração. A conversa usa como referência visual ChatView, ChatInfoToolbar, ComposeMessage e ThemeTypes. Os avatares usam iniciais de exemplo.

A verificação de paridade visual exige comparação das capturas com o XauXat, incluindo pelo menos um sistema anterior a iOS 26. O arranque no simulador não comprova o resultado em hardware.
