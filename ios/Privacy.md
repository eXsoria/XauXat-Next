# Privacidade do protótipo iOS

O [manifesto da aplicação](XauXatNext/PrivacyInfo.xcprivacy) declara os motivos de acesso às APIs identificadas no código da aplicação. A pasta sincronizada `XauXatNext` pertence ao alvo da app. A Apple documenta as [categorias de API](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) e os [motivos permitidos](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons).

| API e motivo | Utilização local |
| --- | --- |
| `lstat` · `C617.1` | [DirectIdentity](XauXatNext/Engine/DirectIdentity.swift) distingue uma pasta ausente de um erro de acesso. [PairedEngine](XauXatNext/Engine/PairedEngine.swift) verifica se o ficheiro atual é regular antes de escolher entre criar e reabrir. [HistoryKeychain](XauXatNext/Engine/HistoryKeychain.swift) delimita estas operações à pasta Application Support da app. |
| `systemUptime` e tempo desde o arranque · `35F9.1` | [TorControl](XauXatNext/Engine/TorControl.swift) limita a espera pelas respostas no canal de controlo local. [ProfilePIN](XauXatNext/Engine/ProfilePIN.swift) usa `clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)` para contar o intervalo de bloqueio. Os valores ficam no dispositivo. |

A [extensão de partilha](Share/ShareViewController.swift) não consulta o conteúdo nem os tipos dos itens da aplicação de origem. A pesquisa, o comentário e o envio mostram «not implemented» sem recolher texto. Cancelar devolve o controlo à aplicação de origem sem enviar dados. A revisão do código Swift da extensão não identificou chamadas que justifiquem declarar estas categorias nesse alvo. Reavaliar quando a extensão passar a ler ou guardar anexos.

## Tentativas de PIN da aplicação

[P09 · #27](https://github.com/eXsoria/XauXat-Next/issues/27). A aplicação, o [arquivo de conversas diretas](Archive.md) e as [conversas trancadas](ConversationLock.md) com o PIN da aplicação partilham as três tentativas. Uma conversa com PIN próprio tem um contador independente. O terceiro erro inicia uma espera de uma hora. O PIN correto à terceira tentativa abre o perfil e repõe o contador. O bloqueio preserva os dados. A opção de eliminação automática continua indisponível.

O [perfil](XauXatNext/XauProfile.swift) reserva cada tentativa no Keychain antes de verificar o PIN. Se a gravação falhar, a verificação não avança. Uma interrupção antes de confirmar o sucesso pode consumir uma tentativa. As falhas e o prazo sobrevivem à reabertura. A chave do item, o sal e o conteúdo cifrado mantêm-se. Nas instalações anteriores, a primeira consulta respeita as falhas já registadas e uma espera ainda em curso. Um período já vencido devolve as três tentativas. Atualizações de aprovação ou do arquivo voltam a ler o perfil e recusam substituir uma falha posterior.

Durante o mesmo arranque do iPhone conta o [intervalo monotónico da plataforma](https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.3#L661-L672), incluindo o tempo em suspensão. Adiantar ou atrasar o relógio civil não altera esse intervalo. Se o valor monotónico recuar após reinício do dispositivo ou se só existir um prazo antigo, a aplicação calcula a espera que falta pela hora civil e volta a fixá-la no contador monotónico. Nesse caso a hora civil pode ter sido alterada. Um reinício em que o novo contador já alcançou o valor guardado pode prolongar a espera. A aplicação não consulta uma hora externa.

Os [testes da política](HistoryTests/ProfilePINTests.swift) usam instantes sintéticos e perfis sem dados reais. Os [testes do arquivo](HistoryTests/ConversationArchiveTests.swift) verificam as tentativas e a preservação de permissões e conversas com contas isoladas do Keychain. O teste de interface verifica a mensagem após um erro, a tentativa seguinte com sucesso e o novo arranque. Em iPhone de ensaio falta confirmar a contagem com o ecrã desligado, mudança da hora civil, reinício do aparelho e regresso à app.

## Antes de distribuir

1. Verificar no arquivo Release do Xcode se o recurso se encontra na raiz da app, conforme a [orientação de integração da Apple](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk). Executar `plutil -lint "$app/PrivacyInfo.xcprivacy"`, com `app` a apontar para `XauXatNext.app`.
2. Gerar o relatório de privacidade do arquivo. Conferir separadamente os símbolos e usos efetivos na app, em `Share.appex` e em `TorRuntime.framework`. Incluir na revisão o motor Rust, as bibliotecas compiladas estaticamente e as dependências do Tor. Os temporizadores Rust e as operações sobre o ficheiro de estado podem chamar APIs do sistema por intermédio da biblioteca padrão. Verificar os manifestos fornecidos pelos SDKs e resolver eventuais omissões com os respetivos fornecedores.
3. Rever a recolha de dados, o rastreamento e as declarações do App Store Connect com base na build e nos serviços efetivamente ativados. O manifesto atual cobre apenas os motivos das APIs identificadas. A validação da estrutura do ficheiro não substitui esta revisão.
