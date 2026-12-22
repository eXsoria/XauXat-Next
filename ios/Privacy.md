# Privacidade do protótipo iOS

O [manifesto da aplicação](XauXatNext/PrivacyInfo.xcprivacy) declara os motivos de acesso às APIs identificadas no código da aplicação. A pasta sincronizada `XauXatNext` pertence ao alvo da app. A Apple documenta as [categorias de API](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) e os [motivos permitidos](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons).

| API e motivo | Utilização local |
| --- | --- |
| `lstat` · `C617.1` | [DirectIdentity](XauXatNext/Engine/DirectIdentity.swift) distingue uma pasta ausente de um erro de acesso. [PairedEngine](XauXatNext/Engine/PairedEngine.swift) verifica se o ficheiro atual é regular antes de escolher entre criar e reabrir. [HistoryKeychain](XauXatNext/Engine/HistoryKeychain.swift) delimita estas operações à pasta Application Support da app. |
| `systemUptime` · `35F9.1` | [TorControl](XauXatNext/Engine/TorControl.swift) limita a espera pelas respostas no canal de controlo local. [DemoAccess](XauXatNext/DemoAccess.swift) calcula o período de bloqueio após tentativas de PIN na demonstração. Os valores ficam no dispositivo. |

A [extensão de partilha](Share/ShareViewController.swift) não consulta o conteúdo nem os tipos dos itens da aplicação de origem. A pesquisa, o comentário e o envio mostram «not implemented» sem recolher texto. Cancelar devolve o controlo à aplicação de origem sem enviar dados. A revisão do código Swift da extensão não identificou chamadas que justifiquem declarar estas categorias nesse alvo. Reavaliar quando a extensão passar a ler ou guardar anexos.

## Antes de distribuir

1. Verificar no arquivo Release do Xcode se o recurso se encontra na raiz da app, conforme a [orientação de integração da Apple](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk). Executar `plutil -lint "$app/PrivacyInfo.xcprivacy"`, com `app` a apontar para `XauXatNext.app`.
2. Gerar o relatório de privacidade do arquivo. Conferir separadamente os símbolos e usos efetivos na app, em `Share.appex` e em `TorRuntime.framework`. Incluir na revisão o motor Rust, as bibliotecas compiladas estaticamente e as dependências do Tor. Os temporizadores Rust e as operações sobre o ficheiro de estado podem chamar APIs do sistema por intermédio da biblioteca padrão. Verificar os manifestos fornecidos pelos SDKs e resolver eventuais omissões com os respetivos fornecedores.
3. Rever a recolha de dados, o rastreamento e as declarações do App Store Connect com base na build e nos serviços efetivamente ativados. O manifesto atual cobre apenas os motivos das APIs identificadas. A validação da estrutura do ficheiro não substitui esta revisão.
