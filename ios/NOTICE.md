# Avisos e atribuições de iOS

O código do XauXat Next está sob a [GNU Affero General Public License, versão 3](../LICENSE) (`AGPL-3.0-only`). As adaptações da interface conservam os direitos dos autores do XauXat e do SimpleX Chat e a [licença de origem](LICENSE.reference). Mantêm-se os avisos e as licenças de cada componente de terceiros.

## Interface e extensão de partilha

A seleção múltipla em Conversas e Contactos adapta em 23 de dezembro de 2026 a [barra de eliminação e as regras da 0.0.1 (370)](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1818-L1994). Direitos dos autores do XauXat e do SimpleX Chat, [AGPLv3](LICENSE.reference). A verificação de cada sessão e o aviso de eliminações parciais são do Next.

A opção «Apagar contacto» foi adaptada em 23 de dezembro de 2026 a partir do [menu de ações](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L2160-L2194) e da [seleção de contactos ativos e inativos da 0.0.1 (370)](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1863-L1919). Direitos dos autores do XauXat e do SimpleX Chat, [AGPLv3](LICENSE.reference). As verificações do estado local, a rotação do espaço da conversa e a retoma da remoção da fila são do Next.

Em 23 de dezembro de 2026, a opção «Limpar conversa» em XauConversationMenus e XauClearConversation adapta a confirmação e a autorização do titular em [XauXatHomeView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L839-L947) e [ChatInfoView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift) da 0.0.1 (370). Direitos dos autores do XauXat e do SimpleX Chat, [AGPLv3](LICENSE.reference). A seleção por sessão e a limpeza local são do Next. Para o gesto e a ação «Apagar conversa» em XauThreadActions, a referência é [a seleção do modo de eliminação da mesma versão](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1898-L1914).

O [bloqueio de conversas diretas](ConversationLock.md) adapta os controlos de [ConversationAccess](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/LocalAuth/ConversationAccess.swift), [XauXatHomeView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L2643) e [ChatInfoView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift) da 0.0.1 (370). Direitos dos autores do XauXat e do SimpleX Chat, [AGPLv3](LICENSE.reference). A implementação da autorização por destino e do registo por conversa usa as sessões e a política de PIN do Next.

Em 23 de dezembro de 2026, a ação «Bloquear contacto» e a confirmação em XauConversationMenus seguem a [ficha da 0.0.1 (370)](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift#L680). Mantêm-se os direitos dos autores do XauXat e do SimpleX Chat e a licença de origem. O histórico local, a confirmação da remoção da fila e a opção de repetir por Tor usam a sessão própria do Next.

Em 23 de dezembro de 2026, [XauXatAvatarEditor.swift](XauXatNext/XauXatAvatarEditor.swift) e [XauAvatarPicker.swift](XauXatNext/XauAvatarPicker.swift) adaptam o [editor do XauXat 0.0.1, build 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Helpers/XauXatAvatarEditor.swift) e os controlos de [UserProfile.swift](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/UserSettings/UserProfile.swift) à fotografia do perfil desbloqueado. Direitos dos autores do XauXat e do SimpleX Chat, [AGPLv3](LICENSE.reference). Aviso de UserProfile.swift «Created by Evgeny Poberezkin on 31/01/2022. Copyright © 2022 SimpleX Chat. All rights reserved.» O seletor usa SwiftUI, UIKit, PhotosUI, AVFoundation, ImageIO e UniformTypeIdentifiers do iOS. O recorte recebe uma imagem já orientada e limitada, com textos em português, sem importar o motor de origem.

O [arquivo de conversas diretas](Archive.md) usa as vistas de gestão de [XauXatHomeView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L3151) e as regras de [ConversationAccess](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/LocalAuth/ConversationAccess.swift) da 0.0.1 (370) como referência. O Next usa o PIN, o perfil cifrado e as sessões próprios. Mantêm-se os direitos dos autores do XauXat e a licença de origem indicada acima.

A [política de PIN](Privacy.md#tentativas-de-pin-da-aplicação) foi implementada no Next com base no comportamento de [XauXatPINAttemptPolicy](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Model/XauXatPINAttemptPolicy.swift) e [LocalAuthView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/LocalAuth/LocalAuthView.swift) da mesma revisão. A lógica de tentativas, o contador e os testes são próprios. Sem novas dependências ou incorporação do código de autenticação antigo.

A referência de 21 de dezembro de 2026 é a [build 368 do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios), comparada com a [base SimpleX Chat](https://github.com/simplex-chat/simplex-chat/tree/4df04bdb3ff94059734ad2da7d2766de6dba2cc7/apps/ios). As adaptações dessa data separam a interface do modelo e dos serviços do cliente de origem. Os caminhos na primeira coluna são relativos a [XauXatNext](XauXatNext/), exceto a extensão de partilha.

| Componente | Origem na build 368 e alteração |
|---|---|
| `XauXatHomeView.swift`, `XauXatNavigation.swift`, `XauXatChatRow.swift`, `XauXatWelcomeView.swift`, `XauXatSettingsHome.swift` e `XauXatSettingsStyle.swift` | [XauXatHomeView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift) e [XauXatSettingsStyle.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatSettingsStyle.swift), acrescentados no XauXat. Separação dos controlos, navegação, temas e definições. |
| [XauXatMask.swift](XauXatNext/XauXatMask.swift) | Vista acrescentada no XauXat e extraída de [ContentView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/ContentView.swift). Aviso do ficheiro original «Created by Evgeny Poberezkin on 17/01/2022.» |
| [People](Fixtures/Prototype/People/) | Percursos de [NewChatView](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/NewChat/NewChatView.swift), ChatInfoView, ContactPreferencesView e [vistas de grupo](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/Group) adaptados a contactos sintéticos. Ver [detalhes](People.md). |
| [Privacy](Fixtures/Prototype/Privacy/) e [DemoAccess.swift](Fixtures/Prototype/DemoAccess.swift) | Gestos da lista, teclado dos cofres e percursos de [ConversationAccess.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/LocalAuth/ConversationAccess.swift) simulados no perfil de demonstração. |
| [Share/ShareViewController.swift](Share/ShareViewController.swift) | Interface de [SimpleX SE/ShareView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/SimpleX%20SE/ShareView.swift) isolada na extensão. Created by Levitating Pineapple on 09/07/2024. Copyright © 2024 SimpleX Chat. All rights reserved. |

A [demonstração de mensagens](Messages.md) usa as [vistas de conversa](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat) como referência de aspeto e comportamento. Os cabeçalhos das vistas de referência identificam os seguintes autores e avisos.

- ChatInfoView (Evgeny Poberezkin), ContactPreferencesView (Evgeny), GroupChatInfoView, AddGroupMembersView, GroupMemberInfoView e GroupLinkView (JRoberts). Copyright © 2022 SimpleX Chat. All rights reserved.
- NewChatView e ChatItemInfoView (spaced4ndy). Copyright © 2023 SimpleX Chat. All rights reserved.
- ChatItemForwardingView (spaced4ndy). Copyright © 2024 SimpleX Chat. All rights reserved.

Em 23 de dezembro de 2026, o nome local na [ficha do contacto](XauXatNext/XauConversationMenus.swift) e a [escolha do nome visível](XauXatNext/Engine/ContactAlias.swift) passaram a seguir [ChatInfoView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift#L482-L539) e [ChatTypes](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L347) da 0.0.1 (370). Evgeny Poberezkin, copyright © 2022 SimpleX Chat. All rights reserved. A pesquisa segue [Conversas](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1000-L1008) e [Contactos](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift#L1691-L1700) do XauXat. Mantêm-se a [AGPLv3 de origem](LICENSE.reference) e os direitos dos autores e tradutores do [catálogo português](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/pt.lproj/Localizable.strings). A validação, a autorização por sessão e o armazenamento local usam SwiftUI, Foundation e o motor próprio do Next.

Em 23 de dezembro de 2026, o [aviso de mudança de nome](XauXatNext/XauContactNameChange.swift) adaptou a apresentação de [ChatItemView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItemView.swift#L285-L298) e [ChatTypes](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift#L5841-L5868) de Evgeny Poberezkin e de [CIEventView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItem/CIEventView.swift) de JRoberts na 0.0.1 (370). Copyright © 2022 SimpleX Chat. All rights reserved. A formulação portuguesa segue o [catálogo da aplicação](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/pt.lproj/Localizable.strings). Mantêm-se a [AGPLv3 de origem](LICENSE.reference) e os direitos dos autores e tradutores. A validação, a ordenação com as mensagens e as regras de visibilidade usam os modelos do Next.

Em 23 de dezembro de 2026, a [comparação do código de segurança](XauXatNext/XauVerifyCode.swift) e a respetiva entrada na ficha do contacto passaram a seguir [VerifyCodeView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/VerifyCodeView.swift) e [ChatInfoView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatInfoView.swift#L555-L588) da 0.0.1 (370). Evgeny, copyright © 2022 SimpleX Chat. All rights reserved. Mantém-se a [AGPLv3 de origem](LICENSE.reference). O Next usa o leitor nativo de QR, a autorização local da conversa e a sua própria interface com o motor.

## Ecrãs da aplicação iOS

As adaptações de 22 de dezembro de 2026 usam a mesma referência 141caa446 e os textos portugueses da build 368. Os ficheiros em Fixtures são auxiliares de teste e ficam fora da aplicação.

- XauThreadActions, Vault/XauXatVaultView, os componentes de notificações e a navegação de definições adaptam XauXatHomeView. Perfil, identidades e privacidade seguem UserProfile, UserProfilesView, PrivacySettings e VaultPINView.
- XauNewChat e XauInviteOptions usam NewChatView e AddContactLearnMore (spaced4ndy, copyright © 2023 SimpleX Chat). XauInviteScanner e XauInviteCode mantêm o processamento de imagens do Next.
- XauConversationComposer e XauConversationMenus adaptam os controlos de ChatView, ComposeView, SendMessageView, NativeTextEditor, VoiceRecordingControls e ChatInfoView. O envio de texto e a persistência de rascunhos usam o motor Next.
- A extensão usa a composição visual de ShareView e não lê dados da aplicação de origem.

Em 23 de dezembro de 2026, `XauNewChat` e `XauXatHomeView` passaram a mostrar o cancelamento de convites, a confirmação pelo servidor e a opção de repetir por Tor. O controlo da sessão e os estados de cancelamento são do Next.

O gesto de resposta, a ação **Responder** e as citações de 23 de dezembro de 2026 adaptam [ChatView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatView.swift) e [FramedItemView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItem/FramedItemView.swift) da 0.0.1 (Evgeny Poberezkin, copyright © 2022 SimpleX Chat. All rights reserved.). XauQuotedText e o compositor usam as linhas e versões verificadas pelo Next. Não dependem do motor anterior.

Os controlos de edição de texto e o histórico de versões de 23 de dezembro de 2026 seguem as [vistas de conversa da 0.0.1](https://github.com/eXsoria/XauXat/tree/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat), em particular ChatView, ComposeView, SendMessageView, ContextItemView (JRoberts, copyright © 2022 SimpleX Chat) e ChatItemInfoView (spaced4ndy, copyright © 2023 SimpleX Chat). XauMessageInfo e o compositor usam o estado de edição e o histórico cifrado do Next. Os marcadores para ocultar mensagens protegidas seguem [XauXatCodeLockedContent](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Model/XauXatCodeLockedContent.swift).

Em 23 de dezembro de 2026, `XauXatAvatar` passou a adaptar os recortes de [ImageUtils.swift](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ImageUtils.swift#L648-L665) e de [ProfileImage.swift](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Helpers/ProfileImage.swift) da 0.0.1 (Evgeny, copyright © 2022 SimpleX Chat. All rights reserved.). As dimensões seguem XauXatHomeView, ChatInfoToolbar e ChatInfoView. A leitura limitada da fotografia e a atualização por conversa são do Next.

O menu e os indicadores de reações em conversas individuais de 23 de dezembro de 2026 adaptam [ChatView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatView.swift) da 0.0.1 (Evgeny Poberezkin, copyright © 2022 SimpleX Chat. All rights reserved.). A ordem dos oito símbolos segue [MREmojiChar](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/ChatTypes.swift). XauReactionStrip usa os autores, as permissões e a fila do motor Next.

Em 23 de dezembro de 2026, os menus **Partilhar** e **Copiar** passaram a seguir [ChatView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatView.swift) (Evgeny Poberezkin, copyright © 2022 SimpleX Chat) e [ChatItemInfoView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItemInfoView.swift) (spaced4ndy, copyright © 2023 SimpleX Chat) da 0.0.1. All rights reserved. Mantém-se a [licença de origem](LICENSE.reference). A seleção da versão, a área de transferência local com validade e o fornecedor de texto da folha do iOS usam o estado do Next e as bibliotecas do sistema.

Em 23 de dezembro de 2026, a confirmação **Eliminar mensagem?** e **Eliminar para mim** passou a seguir o [diálogo na 0.0.1](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatView.swift#L2345-L2360) (Evgeny Poberezkin, copyright © 2022 SimpleX Chat. All rights reserved.) e o [catálogo português](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/pt.lproj/Localizable.strings) dos tradutores do SimpleX Chat e do XauXat. Mantém-se a [AGPLv3 de origem](LICENSE.reference). A implementação do Next utiliza SwiftUI, CryptoKit, Keychain e a operação local do motor Next.

Em 23 de dezembro de 2026, a marcação nas conversas individuais passou a seguir o [menu de ChatView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatView.swift#L2539-L2550) (Evgeny Poberezkin) e a [bolha de MarkedDeletedItemView](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ChatItem/MarkedDeletedItemView.swift) (JRoberts) da 0.0.1. Copyright © 2022 SimpleX Chat. All rights reserved. Mantém-se a [AGPLv3 de origem](LICENSE.reference). A implementação do Next utiliza SwiftUI, CryptoKit e o seu motor para validar a mensagem, ocultar as prévias e limitar a revelação à bolha visível.

## Outras revisões da interface

O [trabalho de integração ecf631b](https://github.com/eXsoria/XauXat-Next/tree/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios) inclui outras adaptações de 21 de dezembro de 2026. Confirmar quais entram na revisão de cada build.

- O editor local de avatar deriva de `Shared/Views/Helpers/XauXatAvatarEditor.swift`. Os [controlos de gravação](https://github.com/eXsoria/XauXat-Next/blob/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios/Media.md) adaptam `VoiceRecordingControls.swift` e `VoiceRecordingInteraction.swift` de `Shared/Views/Chat/ComposeMessage` sem o motor de origem.
- Os [catálogos em 18 idiomas](https://github.com/eXsoria/XauXat-Next/blob/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios/Localization.md) adaptam os ficheiros `*.lproj/Localizable.strings` da build 368, com chaves em português e ajustes de contexto. Mantêm-se os direitos dos tradutores do SimpleX Chat e do XauXat e a [AGPLv3 de origem](LICENSE.reference).

## Recursos gráficos e marcas

Os ícones claro e escuro, a máscara e os dois fundos em [Assets.xcassets](XauXatNext/Assets.xcassets/) provêm do [catálogo do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Assets.xcassets). A revisão de integração também inclui as variantes `DarkAppIcon` e `LightAppIcon` desse catálogo.

A licença do código não concede direitos sobre marcas, logótipos ou recursos gráficos. Confirmar os direitos de utilização e distribuição de cada recurso. Os [termos dos recursos SimpleX](https://github.com/simplex-chat/simplex-chat/blob/4df04bdb3ff94059734ad2da7d2766de6dba2cc7/assets/ASSETS_LICENSE.md) são separados da licença do código. O XauXat Next é um cliente independente para a rede SimpleX.

## Dependências e distribuição

O [pacote TorRuntime](Tor.md) tem [avisos próprios](XauXatNext/TorNotices.txt) para iCepa, Tor, libevent e OpenSSL. Para cada build, verificar as versões ligadas, incluir os avisos aplicáveis às dependências nativas e Rust e validar a [disponibilização das fontes](../docs/LICENCAS.md#3-fontes-públicas-por-build).

### Motor Rust no iPhone

Antes da assinatura, [a fase de compilação](build-engine.sh) instala na raiz de `XauXatNext.app` três recursos gerados pelo [gerador de avisos](../ci/ios_notices.py).

| Ficheiro | Conteúdo |
|---|---|
| `RustNotices.txt` | 93 pacotes externos do grafo iOS de `xauxat-api/direct`, incluindo ferramentas de compilação. Referências numeradas para os textos completos de cada pacote, a licença do OpenSSL 4.1.0 fornecido pelo pacote `openssl-src` e as licenças MIT e Apache da biblioteca padrão |
| `RustLibraryNotices.html` | Avisos da biblioteca padrão fornecidos com o compilador Rust 1.100.1 |
| `XauXatLicense.txt` | Cópia da licença do código da aplicação |

O inventário inclui ferramentas que podem não ficar no binário. O OpenSSL do motor é compilado a partir do código-fonte fixado no Cargo. O OpenSSL do Tor mantém os seus avisos separados em `TorNotices.txt`.

Com as [dependências em cache](History.md#compilação) e Python 3.9 ou posterior, executar na raiz do projeto

```bash
python3 -B ci/test_ios_notices.py
python3 -B ci/ios_notices.py "$(mktemp -d)"
```

O Cargo usa `--frozen` e o alvo `aarch64-apple-ios` para reproduzir o inventário de distribuição mesmo no simulador. O gerador confere a política de dependências e o SHA-256 do inventário e dos textos extraídos das crates. Qualquer atualização requer rever o grafo, as atribuições, as licenças adicionais dos componentes nativos e os avisos da nova ferramenta antes de atualizar o valor de `GRAPH_DIGEST`. Confirmar estes recursos no arquivo assinado e comparar com os componentes efetivamente distribuídos.
