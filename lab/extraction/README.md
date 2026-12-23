# Laboratório Swift · M0 / #7

**Resultado.** Os cinco ficheiros candidatos da 368 são idênticos na [0.0.1 (370)](../../docs/PERCURSOS-370.md). Quatro regras dependem apenas de Foundation. A forma de onda pode ser isolada em SwiftUI. A vista inicial mudou, incluindo as condições de acesso às proteções após o fim do Plus. O laboratório lê duas revisões imutáveis e extrai cada candidato da 370 para um diretório temporário. Os testes usam apenas dados sintéticos. O código da aplicação original permanece fora do produto e dos artefactos.

## Reproduzir

Usar uma cópia de eXsoria/XauXat com as revisões [141caa446](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a) e [b69f3e3b](https://github.com/eXsoria/XauXat/tree/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf). Se as revisões estiverem em cópias diferentes, passar a da 370 como argumento principal e indicar a da 368 com `--baseline /caminho/368`. O script lê os objetos Git exatos e ignora a branch ativa. São necessários Python 3 e Git. As quatro sondas Foundation usam Swift 6. O ensaio adicional de renderização requer macOS 14 ou superior e Xcode com SwiftUI.

```sh
python3 -B lab/extraction/test_run.py
python3 -B lab/extraction/run.py /caminho/XauXat --inventory-only
python3 -B lab/extraction/run.py /caminho/XauXat --foundation-only
python3 -B lab/extraction/run.py /caminho/XauXat
```

O [workflow](../../.github/workflows/extraction.yml) executa os testes Python em ambos os sistemas. A seguir compara os cinco ficheiros completos, antes de isolar a vista, e verifica as dependências explícitas e os percursos da vista inicial. Uma divergência exige revisão. Ubuntu executa as quatro provas Foundation e macOS inclui a renderização. A opção `--inventory-only` faz apenas a análise estática. Cada compilação usa só o candidato e o respetivo exemplo.

## Decisões por candidato

Percursos do [inventário de ações](../../docs/percursos-368.csv) com as [atualizações da 370](../../docs/percursos-370.csv). Os exemplos verificam as regras indicadas em isolamento. A adoção no Next exige testes próprios.

| Candidato e âmbito | Ficheiro original em apps/ios/Shared | Dependências isoladas | Exemplo e decisão |
|---|---|---|---|
| PIN · P09, R064/R071 | [XauXatPINAttemptPolicy](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatPINAttemptPolicy.swift) | Foundation | [Tentativas, persistência, relógio e PIN reservado](pin.swift). O teste de destruição apenas observa a decisão. Portar regras comuns e separar a biometria e o Keychain. |
| Convites · P06, R052 | [XauXatGroupAccessRules](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatGroupAccessRules.swift) | Foundation | [Lotes, validade, capacidade, código, consumo e revogação](invites.swift). Implementar o consumo persistente no motor. O bloqueio local não valida concorrência entre equipamentos. |
| Entrega · P05, R036/R037 | [XauXatOutboundDeliveryPolicy](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatOutboundDeliveryPolicy.swift) | Foundation | [Intervalos e orçamento de suspensão](delivery.swift). Partilhar atrasos através do motor e manter os limites iOS no adaptador. Falta validar a fila real com Tor. |
| Gravação · P11, R077–R080 | [VoiceRecordingInteraction](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/ComposeMessage/VoiceRecordingInteraction.swift) | Foundation | [Permissão tardia, gesto curto, cancelamento, bloqueio e retoma](gesture.swift). Isolável na UI iOS. O exemplo não captura áudio. |
| Onda de voz · P11, R077 | [VoiceRecordingControls, linhas 13–15 e 115–136](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/ComposeMessage/VoiceRecordingControls.swift#L115) | SwiftUI | [Renderização de silêncio, saturação e recorte de amostras](waveform.swift). Conservar a vista e a função de cor se os direitos forem confirmados. O ficheiro completo depende também de UIKit e XauXatCore. |

### Origem e atribuição

Os cinco ficheiros foram adicionados no repositório XauXat da eXsoria relativamente à base SimpleX v7.0.2. O [README da revisão](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/README.md) declara [AGPLv3](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/LICENSE). Preservar os avisos e créditos de origem, incluindo o cabeçalho SimpleX em XauXatOutboundDeliveryPolicy. Os ficheiros não especificam por si só titularidade individual exclusiva. Confirmar autoria antes de integrar no produto, conforme a issue 3. Não se extraem imagens, ícones, modelos ou outros recursos gráficos. Os quatro ficheiros de regras são usados sem alterações. A vista conserva as duas declarações e importa SwiftUI em substituição dos imports do ficheiro inteiro.

## Diferenças no Next

Comparação estática com [236369a](https://github.com/eXsoria/XauXat-Next/tree/236369a89eb08cb1c4240c714ac8d86150c6f2b1). A regra de [PIN do Next](../../ios/XauXatNext/XauProfile.swift) usa espera progressiva a partir da terceira falha. Na referência, a política de bloqueio impõe uma hora nessa falha. O [envio do Next](../../ios/XauXatNext/Engine/PairedConversation.swift) já conserva a fila e tenta novamente em primeiro plano. O recuo da tarefa de rede duplica até 32 segundos. A política extraída inspeciona a recuperação de entregas aos 8, 20, 45 e 90 segundos e considera o tempo de suspensão. Essas operações têm finalidades diferentes. A regra de convites de grupo, a captura por gesto e a prévia gravada continuam por integrar nas [ações de criação](../../ios/XauXatNext/XauNewChat.swift) e no [compositor](../../ios/XauXatNext/XauConversationComposer.swift).

## Vista inicial · P04

O ficheiro passou de [4 398 linhas na 368](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift) para [4 363 na 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/XauXatHomeView.swift). Nas duas revisões importa SwiftUI e XauXatCore. Há 33 declarações de vistas, 24 ocorrências de ChatModel e quatro chamadas diretas diferentes na contagem textual do script. São `apiCreateActiveUser`, `apiClearChat`, `apiDeleteChat` e `apiCreateVault`. Não se mediram todas as dependências transitivas.

A [vista do Next](../../ios/XauXatNext/XauXatHomeView.swift) usa SwiftUI, o perfil local e o diretório de conversas. O inventário associa 29 percursos ao ficheiro original. A classificação abaixo indica o que o código de 236369a já permite fazer. Os testes de [entrada e navegação](../../ios/XauXatNextUITests/XauXatNextUITests.swift) exercitam os cinco separadores e verificam também ações ainda indisponíveis. Nenhum destes números representa aceitação em aparelho.

| Estado observado | Percursos | Implementação e lacunas |
|---|---|---|
| Ação disponível (7) | R006, R013, R016, R017, R026, R027, R028 | Tema, aviso de ligação, gerar e ler QR, cinco separadores, pesquisa por gesto e ações laterais. Confirmar recusa de segundo uso do QR, câmara e gestos em listas longas. |
| Ação parcial (8) | R001, R002, R003, R008, R029, R034, R064, R089 | O perfil, consentimento e reabertura precisam de validação com Tor e XFTP. A versão curta está em Acerca e a build aparece no acesso às fontes quando configurado. A pesquisa abrange conversas diretas e contactos. Faltam grupos, eliminação em lote, biometria e gestão de tokens ao desligar notificações. |
| Ação por ligar (14) | R007, R010, R012, R024, R065–R069, R073, R074, R090, R091, R100 | Ícone, identidades, diagnóstico, remoção de contacto, arquivo, perfis protegidos, cofre, notificações ativas e contacto de apoio. |

Dos cinco percursos P04, três têm a ação disponível e dois estão parciais. D15 e D16 da 370 alteram R069 e R068. Mesmo após o fim do Plus, a gestão de perfis protegidos e conversas escondidas tem de continuar acessível com autorização. Estes casos não aumentam o total de 29.

## Medições

Tempos em milissegundos na ordem extração / compilação / execução. A extração inclui Git e leitura da fonte. Na 370 exclui a leitura prévia da 368. A primeira compilação pode incluir a preparação da cache. As medidas não estimam o esforço de implementação.

| Componente | Linhas | Linux 368 | macOS 368 | Windows 370 |
|---|---:|---:|---:|---:|
| PIN | 139 | 2,4 / 9686 / 16 | 15,4 / 12618 / 23 | 65,4 / 4294 / 62 |
| Convites | 110 | 3,1 / 415 / 8 | 15,2 / 1169 / 21 | 69,3 / 3927 / 64 |
| Entrega | 38 | 2,3 / 416 / 16 | 17,0 / 1353 / 11 | 58,1 / 4008 / 54 |
| Gesto | 102 | 2,4 / 415 / 8 | 15,8 / 1032 / 13 | 68,1 / 4217 / 60 |
| Onda | 26 | — | 17,9 / 7748 / 557 | 63,8 / — / — |

Na [revisão do laboratório db4ea20](https://github.com/eXsoria/XauXat-Next/tree/db4ea20fc9dc4ca88eb0aa7ef7ee0a6d3673e732/lab/extraction) passaram quatro provas em [Ubuntu 24.04, Swift 6.4.3](https://github.com/eXsoria/XauXat-Next/actions/runs/50844524338/job/156925147895) e cinco em [macOS 26 Intel, Apple Swift 6.3.3](https://github.com/eXsoria/XauXat-Next/actions/runs/50844524338/job/156925148347).

A medição local da 370, com Swift 6.1.2 em Windows x64, executou as quatro provas Foundation com casos adicionais para bloqueio em curso, revogação antes do uso, orçamento de suspensão e recuperação de gravação. A onda só foi extraída em Windows. A prova de renderização atual inclui os dois temas e o alinhamento de amostras curtas e requer macOS.
