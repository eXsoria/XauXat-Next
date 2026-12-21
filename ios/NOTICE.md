# Avisos e atribuições de iOS

O código do XauXat Next está sob a [GNU Affero General Public License, versão 3](../LICENSE) (`AGPL-3.0-only`). As adaptações da interface conservam os direitos dos autores do XauXat e do SimpleX Chat e a [licença de origem](LICENSE.reference). Mantêm-se os avisos e as licenças de cada componente de terceiros.

## Interface e extensão de partilha

A referência de 21 de dezembro de 2026 é a [build 368 do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios), comparada com a [base SimpleX Chat](https://github.com/simplex-chat/simplex-chat/tree/4df04bdb3ff94059734ad2da7d2766de6dba2cc7/apps/ios). As adaptações dessa data separam a interface do modelo e dos serviços do cliente de origem. Os caminhos na primeira coluna são relativos a [XauXatNext](XauXatNext/), exceto a extensão de partilha.

| Componente | Origem na build 368 e alteração |
|---|---|
| `XauXatHomeView.swift`, `XauXatNavigation.swift`, `XauXatChatRow.swift`, `XauXatWelcomeView.swift`, `XauXatSettingsHome.swift` e `XauXatSettingsStyle.swift` | [XauXatHomeView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift) e [XauXatSettingsStyle.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatSettingsStyle.swift), acrescentados no XauXat. Separação dos controlos, navegação, temas e definições. |
| [XauXatMask.swift](XauXatNext/XauXatMask.swift) | Vista acrescentada no XauXat e extraída de [ContentView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/ContentView.swift). Aviso do ficheiro original «Created by Evgeny Poberezkin on 17/01/2022.» |
| [People](XauXatNext/People/) | Percursos de [NewChatView](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/NewChat/NewChatView.swift), ChatInfoView, ContactPreferencesView e [vistas de grupo](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/Group) adaptados a contactos sintéticos. Ver [detalhes](People.md). |
| [Privacy](XauXatNext/Privacy/) e [DemoAccess.swift](XauXatNext/DemoAccess.swift) | Gestos da lista, teclado dos cofres e percursos de [ConversationAccess.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/LocalAuth/ConversationAccess.swift) simulados no perfil de demonstração. |
| [Share/ShareViewController.swift](Share/ShareViewController.swift) | Interface de [SimpleX SE/ShareView.swift](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/SimpleX%20SE/ShareView.swift) isolada na extensão. Created by Levitating Pineapple on 09/07/2024. Copyright © 2024 SimpleX Chat. All rights reserved. |

A [demonstração de mensagens](Messages.md) usa as [vistas de conversa](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat) como referência de aspeto e comportamento. Os cabeçalhos das vistas de referência identificam os seguintes autores e avisos.

- ChatInfoView (Evgeny Poberezkin), ContactPreferencesView (Evgeny), GroupChatInfoView, AddGroupMembersView, GroupMemberInfoView e GroupLinkView (JRoberts). Copyright © 2022 SimpleX Chat. All rights reserved.
- NewChatView e ChatItemInfoView (spaced4ndy). Copyright © 2023 SimpleX Chat. All rights reserved.
- ChatItemForwardingView (spaced4ndy). Copyright © 2024 SimpleX Chat. All rights reserved.

## Outras revisões da interface

O [trabalho de integração ecf631b](https://github.com/eXsoria/XauXat-Next/tree/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios) inclui outras adaptações de 21 de dezembro de 2026. Confirmar quais entram na revisão de cada build.

- O editor local de avatar deriva de `Shared/Views/Helpers/XauXatAvatarEditor.swift`. Os [controlos de gravação](https://github.com/eXsoria/XauXat-Next/blob/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios/Media.md) adaptam `VoiceRecordingControls.swift` e `VoiceRecordingInteraction.swift` de `Shared/Views/Chat/ComposeMessage` sem o motor de origem.
- Os [catálogos em 18 idiomas](https://github.com/eXsoria/XauXat-Next/blob/ecf631b33a845dc096e02b3702c7c918b10a4ea4/ios/Localization.md) adaptam os ficheiros `*.lproj/Localizable.strings` da build 368, com chaves em português e ajustes de contexto. Mantêm-se os direitos dos tradutores do SimpleX Chat e do XauXat e a [AGPLv3 de origem](LICENSE.reference).

## Recursos gráficos e marcas

Os ícones claro e escuro, a máscara e os dois fundos em [Assets.xcassets](XauXatNext/Assets.xcassets/) provêm do [catálogo do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Assets.xcassets). A revisão de integração também inclui as variantes `DarkAppIcon` e `LightAppIcon` desse catálogo.

A licença do código não concede direitos sobre marcas, logótipos ou recursos gráficos. Confirmar os direitos de utilização e distribuição de cada recurso. Os [termos dos recursos SimpleX](https://github.com/simplex-chat/simplex-chat/blob/4df04bdb3ff94059734ad2da7d2766de6dba2cc7/assets/ASSETS_LICENSE.md) são separados da licença do código. O XauXat Next é um cliente independente para a rede SimpleX.

## Dependências e distribuição

O [pacote TorRuntime](Tor.md) tem [avisos próprios](XauXatNext/TorNotices.txt) para iCepa, Tor, libevent e OpenSSL. Para cada build, verificar as versões ligadas, incluir os avisos aplicáveis às dependências nativas e Rust e validar a [disponibilização das fontes](../docs/LICENCAS.md#3-fontes-públicas-por-build).
