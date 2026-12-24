# XauXat Next para iPhone

A interface segue a [build 368 do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios). Os ecrãs usam o perfil e as conversas do motor Next. Uma ação ainda indisponível mostra `not implemented` e mantém os dados intactos. Ver [#75](https://github.com/eXsoria/XauXat-Next/issues/75).

## Executar

O Xcode resolve o [pacote TorRuntime](Tor.md) na primeira compilação e verifica o SHA-256 do artefacto. A ligação exige perfil desbloqueado, configuração de distribuição e aceitação dos termos.

Preparar primeiro o [motor Rust para iOS](History.md#compilação). Abrir [XauXatNext.xcodeproj](XauXatNext.xcodeproj) em Xcode 26, selecionar o esquema partilhado XauXatNext e um simulador de iPhone. Usar ⌘R para explorar ou ⌘U para testar. O projeto tem como alvo iOS 16 ou superior. A navegação em iOS 26 usa as abas nativas. Os sistemas anteriores usam a barra flutuante da referência.

A partir da raiz do repositório, para compilar apenas a aplicação no Mac:

```sh
xcodebuild -project ios/XauXatNext.xcodeproj -scheme XauXatNext -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build
```

O [workflow](../.github/workflows/ios-ui.yml) testa o emissor de QR da 0.0.1, a leitura de imagens e o percurso de criação e bloqueio no simulador. As experiências antigas estão em Fixtures, fora dos alvos da aplicação. Não representam funcionalidades disponíveis.

## O que experimentar

- Criar nome e PIN, concluir a configuração e abrir Conversas, Contactos e Definições. Para testar notas privadas, seguir o [percurso dos cofres pessoais](Cofre.md).
- Seguir o [ensaio de convite e mensagens](Paired.md) numa build configurada.
- Alterar o tema em Definições → Aspeto. Trancar e voltar a abrir com o PIN. O perfil e a conversa persistem.

## Verificar a interface

| Área | Percurso | Resultado a confirmar |
| --- | --- | --- |
| Primeiro arranque | Criar o perfil e selecionar notificações imediatas | O aviso fecha com OK, sem pedir permissão. Desativado permite continuar. Na distribuição, manter o consentimento dos operadores. |
| Conversas, grupos e contactos | Puxar para pesquisar e tocar na ação do estado vazio | A pesquisa começa recolhida. O menu inclui conversa privada, grupo, criação de QR e leitura. |
| Convites | Abrir Nova conversa e depois Ler código QR | A primeira entrada aguarda um toque mesmo com permissão de câmara. A leitura explícita pode iniciar a câmara. A ajuda e a galeria suspendem a captura. |
| QR | Ler um convite válido da 0.0.1 e importar a imagem guardada | Verificar em dispositivo os dois percursos e o regresso após cancelar. Nenhum envia o pedido antes da confirmação. |
| Conversa | Abrir um contacto real, pesquisar, escrever e enviar texto | Conservar rascunhos, estados de entrega, pesquisa e envio. Ações futuras de multimédia, chamada e conteúdo mostram o aviso. |
| Ações da lista | Deslizar para a esquerda, abrir Mais e manter o dedo na linha para selecionar | Confirmar Arquivar, Trancar e ações de eliminação sem ocultar, trancar nem apagar dados. |
| Cofre e partilha | Criar um cofre pessoal, guardar uma nota e reabrir | O desbloqueio é obrigatório após fechar. A lista de cofres não mostra texto das notas. A partilha com outros utilizadores continua em desenvolvimento. |
| Definições | Abrir perfil, plano, identidades, privacidade, notificações, aspeto, ligação, ajuda e versão | Verificar os menus, a alteração de tema, o bloqueio e o desbloqueio reais. Conferir os links da distribuição. |

Os testes de interface registam capturas no simulador com um perfil criado durante o teste. O teste do compositor usa uma janela isolada no alvo de testes. Os percursos que precisam de câmaras, outros dispositivos ou serviços externos exigem validação própria.

## Proveniência

Consultar os [avisos de autoria, licenças e recursos gráficos](NOTICE.md) e a [licença do código do Next](../LICENSE).

Referência [eXsoria/XauXat, 141caa446](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared), 21 de dezembro de 2026. A [licença do repositório de origem](LICENSE.reference) acompanha as adaptações. Mantêm-se os direitos dos respetivos autores e titulares. A revisão de atribuição, da marca e dos recursos antes de qualquer distribuição continua em #3.

- XauXatHomeView.swift e XauXatSettingsStyle.swift foram acrescentados no XauXat relativamente à base SimpleX 4df04bdb. Foram adaptados os controlos, a navegação, as boas-vindas, as linhas de lista, a ficha de nova conversa, definições e temas. Foram removidas dependências do modelo e serviços do fork.
- De Shared/ContentView.swift, com aviso original de Evgeny Poberezkin, foi isolada a vista XauXatMask acrescentada no XauXat. AppIcon, xauxat-mask e xauxat-chat-wallpaper vêm do catálogo Shared/Assets.xcassets. Os PNG e o SVG são os da referência.
- A conversa usa como referência visual ChatView, ChatInfoToolbar, ComposeMessage e ThemeTypes. Quando não há fotografia, o perfil usa o ícone de utilizador da referência.

A verificação de paridade visual exige comparação das capturas com o XauXat, incluindo pelo menos um sistema anterior a iOS 26. O arranque no simulador não comprova o resultado em hardware.
