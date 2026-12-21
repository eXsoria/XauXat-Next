# Laboratório Swift · M0 / #7

**Pergunta.** Que partes da build 368 conseguimos compilar fora da aplicação original? O laboratório lê uma revisão imutável, extrai cinco candidatos para diretórios temporários distintos e testa cada um com dados sintéticos. Não se adicionam classes do cliente antigo ao produto. O código de referência vem de Git e não é guardado nos artefactos.

## Reproduzir

Usar uma cópia local de [eXsoria/XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a) que contenha o commit `141caa446145ad76b45135fc78409b5c1901362a`. O script ignora a branch ativa e usa sempre o objeto Git da revisão indicada. Instalar Python 3 e Git. As quatro sondas Foundation usam Swift 6 no Linux ou macOS. O ensaio adicional de renderização requer macOS 14 ou superior e Xcode com SwiftUI.

```sh
python3 -B lab/extraction/run.py /caminho/XauXat --inventory-only
python3 -B lab/extraction/run.py /caminho/XauXat --foundation-only
python3 -B lab/extraction/run.py /caminho/XauXat
```

O [workflow](../../.github/workflows/extraction.yml) executa o segundo comando em Ubuntu e o terceiro em macOS. Ambos compilam o mesmo código Swift para PIN, convites, entrega e gravação. Só o macOS valida a forma de onda. O primeiro comando apenas confirma extração e dependências explícitas. Qualquer divergência das condições testadas falha o processo. Cada compilação usa só o candidato e o respetivo exemplo. A extração inclui o tempo de invocar Git e ler o ficheiro. As medidas variam com o cache do compilador. Não representam velocidade de desenvolvimento nem prazos de integração.

## Decisões por candidato

Percursos da [referência da issue 2](https://github.com/eXsoria/XauXat-Next/blob/f7bba28739144706db3ab7d87b426e93e86201b1/docs/percursos-368.csv). Os exemplos verificam as regras indicadas em isolamento. Nenhum deles certifica um percurso completo ou equivalência com uma futura implementação Rust.

| Candidato e âmbito | Ficheiro original em apps/ios/Shared | Dependências isoladas | Exemplo e decisão |
|---|---|---|---|
| PIN · P09, R064/R071 | [XauXatPINAttemptPolicy](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatPINAttemptPolicy.swift) | Foundation | [Tentativas, persistência, relógio e PIN reservado](pin.swift). O teste de destruição apenas observa a decisão. Portar regras comuns e separar a biometria e o Keychain. |
| Convites · P06, R052 | [XauXatGroupAccessRules](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatGroupAccessRules.swift) | Foundation | [Lotes, validade, capacidade, código, consumo e revogação](invites.swift). Implementar o consumo persistente no motor. O bloqueio local não valida concorrência entre equipamentos. |
| Entrega · P05, R036/R037 | [XauXatOutboundDeliveryPolicy](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Model/XauXatOutboundDeliveryPolicy.swift) | Foundation | [Intervalos e orçamento de suspensão](delivery.swift). Partilhar atrasos através do motor e manter os limites iOS no adaptador. Falta validar a fila real com Tor. |
| Gravação · P11, R077–R080 | [VoiceRecordingInteraction](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/ComposeMessage/VoiceRecordingInteraction.swift) | Foundation | [Permissão tardia, gesto curto, cancelamento, bloqueio e retoma](gesture.swift). Isolável na UI iOS. O exemplo não captura áudio. |
| Onda de voz · P11, R077 | [VoiceRecordingControls, linhas 13–15 e 115–136](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Chat/ComposeMessage/VoiceRecordingControls.swift#L115) | SwiftUI | [Renderização de silêncio, saturação e recorte de amostras](waveform.swift). Conservar a vista e a função de cor se os direitos forem confirmados. O ficheiro completo depende também de UIKit e XauXatCore. |

### Origem e atribuição

Os cinco ficheiros foram adicionados no repositório XauXat da eXsoria relativamente à base SimpleX v7.0.2. O [README da revisão](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/README.md) declara [AGPLv3](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/LICENSE). Preservar os avisos e créditos de origem, incluindo o cabeçalho SimpleX em XauXatOutboundDeliveryPolicy. Os ficheiros não especificam por si só titularidade individual exclusiva. Confirmar autoria antes de integrar no produto, conforme a issue 3. Não se extraem imagens, ícones, modelos ou outros recursos gráficos. Os quatro ficheiros de regras são usados sem alterações. A vista conserva as duas declarações e importa SwiftUI em substituição dos imports do ficheiro inteiro.

## Vista inicial · P04

O [ficheiro da vista](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift#L611) tem 4 398 linhas. O script conta 33 declarações de vistas com a assinatura indicada, 24 ocorrências de ChatModel e quatro chamadas diretas com prefixo api seguido de maiúscula. São marcadores textuais de acoplamento, não uma análise de todas as dependências transitivas.

Na referência da issue 2 há 29 percursos que citam diretamente este ficheiro, incluindo cinco em P04. Nenhum dos cinco candidatos substitui o ecrã principal. Permanecem por reconstruir os cinco separadores, a gestão de estado da navegação e seleções, contadores, estados de bloqueio e autorizações. Desacoplar primeiro criação de perfil, limpeza da conversa, eliminação de grupo e criação de cofre. Usar projeções da API tipada para perfis, conversas, etiquetas, identidade e direitos Plus. Confirmar em aparelhos os percursos completos de P04, incluindo pesquisa, gestos e ações em lote.

## Medições

Uma execução local em Windows, em milissegundos, com `--inventory-only`. A medição da compilação e execução dos exemplos Swift consta do registo de cada executor do workflow.

| Candidato | Linhas isoladas | Extração local |
|---|---:|---:|
| PIN | 139 | 46,7 |
| Convites | 110 | 47,6 |
| Entrega | 38 | 47,1 |
| Gravação | 102 | 47,4 |
| Onda | 26 | 47,7 |
