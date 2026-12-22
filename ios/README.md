# XauXat Next para iPhone

Primeira migração da interface do XauXat 368, [#75](https://github.com/eXsoria/XauXat-Next/issues/75). Prioridade atual em iOS. O aspeto e os percursos da referência orientam as próximas ligações ao motor.

## Executar

O Xcode resolve o [pacote TorRuntime](Tor.md) na primeira compilação e verifica o SHA-256 do artefacto. A ligação exige perfil desbloqueado, configuração de distribuição e aceitação dos termos.

Preparar primeiro o [motor Rust para iOS](History.md#compilação). Abrir [XauXatNext.xcodeproj](XauXatNext.xcodeproj) em Xcode 26, selecionar o esquema partilhado XauXatNext e um simulador de iPhone. Usar ⌘R para explorar ou ⌘U para testar. O projeto tem como alvo iOS 15 ou superior. A navegação em iOS 26 usa as abas nativas. Os sistemas anteriores usam a barra flutuante da referência.

A partir da raiz do repositório, para compilar apenas a aplicação no Mac:

```sh
xcodebuild -project ios/XauXatNext.xcodeproj -scheme XauXatNext -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build
```

O [workflow](../.github/workflows/ios-ui.yml) testa o emissor de QR da 0.0.1, a leitura de imagens e o percurso de criação e bloqueio no simulador. As experiências antigas estão em Fixtures, fora dos alvos da aplicação. Não representam funcionalidades disponíveis.

## O que experimentar

- Criar nome e PIN, concluir a configuração e abrir Conversas, Contactos e Definições. Grupos e Cofre ainda não têm funcionalidades ligadas ao motor.
- Seguir o [ensaio de convite e mensagens](Paired.md) numa build configurada.
- Alterar o tema em Definições → Aspeto. Trancar e voltar a abrir com o PIN. O perfil e a conversa persistem.

## Proveniência

Consultar os [avisos de autoria, licenças e recursos gráficos](NOTICE.md) e a [licença do código do Next](../LICENSE).

Referência [eXsoria/XauXat, 141caa446](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared), 21 de dezembro de 2026. A [licença do repositório de origem](LICENSE.reference) acompanha as adaptações. Mantêm-se os direitos dos respetivos autores e titulares. A revisão de atribuição, da marca e dos recursos antes de qualquer distribuição continua em #3.

- XauXatHomeView.swift e XauXatSettingsStyle.swift foram acrescentados no XauXat relativamente à base SimpleX 4df04bdb. Foram adaptados os controlos, a navegação, as boas-vindas, as linhas de lista, a ficha de nova conversa, definições e temas. Foram removidas dependências do modelo e serviços do fork.
- De Shared/ContentView.swift, com aviso original de Evgeny Poberezkin, foi isolada a vista XauXatMask acrescentada no XauXat. AppIcon, xauxat-mask e xauxat-chat-wallpaper vêm do catálogo Shared/Assets.xcassets. Os PNG e o SVG são os da referência.
- DemoInbox, projeto, testes e a implementação de conversa para o novo modelo são específicos desta demonstração. A conversa usa como referência visual ChatView, ChatInfoToolbar, ComposeMessage e ThemeTypes. Os avatares usam iniciais de exemplo.

A verificação de paridade visual exige comparação das capturas com o XauXat, incluindo pelo menos um sistema anterior a iOS 26. O arranque no simulador não comprova o resultado em hardware.
