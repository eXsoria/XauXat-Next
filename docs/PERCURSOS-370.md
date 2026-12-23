# M0 · Referência iOS 0.0.1 (370)

[22 verificações da 370](percursos-370.csv) · [115 percursos da 368](PERCURSOS-368.md) · [Inventário](https://github.com/eXsoria/XauXat-Next/issues/2) · [Reconciliação](https://github.com/eXsoria/XauXat-Next/issues/65)

Para verificar a paridade no iOS, usar a [revisão da build 370](https://github.com/eXsoria/XauXat/tree/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf) e as [notas da versão](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/docs/xauxat/TESTFLIGHT_NOTES.txt). A [comparação com a 368](https://github.com/eXsoria/XauXat/compare/141caa446145ad76b45135fc78409b5c1901362a...b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf) inclui 59 ficheiros. A coluna **Base** liga cada alteração ao percurso anterior. Continuam disponíveis o catálogo, os resultados e as exclusões provisórias da [reconciliação 368](RECONCILIACAO.md).

Em caso de divergência, prevalece o comportamento da 370. Em particular, R097 deixa de presumir limpeza de dados ao perder o Plus. Em R101, a denúncia direta passa pela explicação de apoio manual. Só a denúncia nativa de grupo pede motivo e comentário. Em R052, o proprietário continua a poder revogar convites já existentes.

## Evidência do cliente original

| Prova no CSV | Origem e limite |
|---|---|
| abertura | [Abertura e autenticação](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555604125) passou na 370. Confirmar no aparelho a ordem de apresentação durante uma chamada. |
| retoma | [Recuperação por Tor](https://github.com/eXsoria/XauXat/actions/runs/50943926599/job/157266601134) passou com adaptações de laboratório. A troca física de rede continua pendente. |
| texto | A CI do Next extrai [o teste de envio do cliente original](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/ios/test-compose-text-resume.py). São dez confirmações, incluindo admissão do comando, retoma, recusa, troca de perfil, bloqueio e limite de espera. A entrega por SMP exige ensaio próprio. |
| denúncias | A mesma CI executa [a política de denúncias da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/ios/test-support-reports.py) com membros fictícios e uma API local. Verificar os textos, anexos e cancelamento na interface em separado. |
| apoio | [Fronteira de destino e interface de apoio](https://github.com/eXsoria/XauXat/actions/runs/50943920390/job/157266582595) passou. Confirmar o conteúdo da conversa apenas com um destino de teste controlado. |
| proteções | [Proteções e coação](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555582779) passou. Repetir a transição de plano e a autenticação em dados descartáveis. Uma beta com Plus incluído pode esconder esta transição. |
| voz | [Gestos e gravação](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555609953) passou na 370. Mudou o adaptador do editor. |
| iPhone | Ensaio manual pendente. As 17 línguas em D13 correspondem aos catálogos alterados. O verificador expande apenas a lista fixa desses idiomas. |
| simulação | D21 testa a [numeração entre versões](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/ios/test-testflight-status.py#L30) e três [cenários do distribuidor Next](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/next/test-next-status.py#L44). O relatório usa respostas locais e um diretório descartável. |
| operação | D22 requer inspeção do processo de distribuição. A assinatura, o arquivo e a publicação ficam fora da execução. |

## Relatório por ação

Usar Python 3.12 ou 3.11.9 com filtros de extração tar, Git e os objetos completos das duas revisões disponíveis localmente. O diretório de saída deve ser próprio para este ensaio. A opção `--report` escreve nele dois CSV após validar as ligações e executar as oito suites Python em isolamento.

```sh
python3 -B scripts/reconcile_370.py /caminho/XauXat --report /tmp/xauxat-referencia-370
```

- **acoes-370.csv** contém os 115 percursos, as alterações D01–D22 associadas, a issue responsável e as complementares, o caso ou lacuna e as ligações à revisão 370. Em R010, [#13](https://github.com/eXsoria/XauXat-Next/issues/13) cobre a identidade e [#28](https://github.com/eXsoria/XauXat-Next/issues/28) a proteção. Em R053, [#20](https://github.com/eXsoria/XauXat-Next/issues/20) cobre o grupo e [#19](https://github.com/eXsoria/XauXat-Next/issues/19) as menções. R097 e R101 usam os resultados esperados de D14 e D12. Consultar cada linha D no [suplemento](percursos-370.csv), incluindo as condições adicionais de D19.
- **casos-370.csv** liga os 128 casos de origem às declarações atuais e acrescenta os quatro de D21. [testPlusPrivacyTransitions](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/ios/kill-switch-tests.swift#L580) substitui o caso de atualização do bloqueio da 368 e cobre parte de R097. As asserções mudaram. O resultado anterior fica na revisão de origem.

O [verificador](../scripts/coverage_370.py) confronta as linhas com os objetos Git exatos. Foram atualizadas 46 posições ou ficheiros, incluindo os testes de receção sem envio em R037 e a substituição das antigas notas de fotografias pelo código de [submissão](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift#L2340) e de [citação da última fotografia](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift#L418). Uma linha deslocada precisa de uma correspondência única ou de uma nova indicação revista. Em R112, a fonte iOS serve apenas de contexto para a proposta Android. Os cinco percursos herdados Android e os três de laboratório Desktop permanecem separados dos 106 de iOS.

### Provas e limites da 370

| Âmbito | Resultado verificado |
|---|---|
| 49 testes Python | Passaram os 46 casos de `scripts/ios` e três de `scripts/next` em Windows com Python 3.11.9. O relatório exige correspondência exata entre ficheiro e nome de cada método aprovado. Nove percursos têm ligação direta a um destes testes. |
| 62 casos Swift | Passaram as suites de [conversas](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555595421), [gravação](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555609953), [máscaras](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555506494), [expressões](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555611746), [proteções](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555582779) e [avatar](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555615784) no commit da 370. Falta evidência individual de cada método. |
| Um caso de sinalização | Falta confirmar [testCallKitTimeout](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/scripts/ios/call-audio-tests/SignalingTests.swift#L5) em R085, [#35](https://github.com/eXsoria/XauXat-Next/issues/35). |
| 20 casos de notificações | O [passo de validação da matriz](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555511653) permite resultados pendentes. Continuam a exigir dois iPhones. |

Há 44 percursos associados a um caso nomeado e 71 sem essa ligação. Entre estes últimos há provas parciais. O [ensaio de arranque](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555604125) inclui a política de publicação no grupo de R051. O [ensaio de QR](https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/157555574254) abrange imagens e galeria em R017. A ligação entre aparelhos continua por ensaiar. Cada percurso conserva a sua lacuna de validação, mesmo após sucesso do teste associado.

## Estado do Next

Todas as linhas D01–D22 aguardam uma prova própria do Next. A CI desta matriz executa os testes **da referência**. Um resultado verde confirma a associação dos ficheiros e as duas provas isoladas. Não certifica paridade de dispositivo ou integração do motor. Para cada caso, usar o [modelo de execução](PERCURSOS-368.md#triagem-e-execução) na issue indicada, separando o cliente original e o Next por revisão e plataforma. Se um percurso não estiver disponível, assinalar a lacuna. Usar dados sintéticos e seguir os [critérios de entrega](ENTREGA.md).

## Reproduzir

Usar Python 3 e um repositório local do XauXat com as duas revisões Git exatas. A opção `--baseline` permite indicar outro checkout para a 368. A última linha requer também Swift e corre as provas de texto e denúncias em diretório temporário.

```sh
python3 -B scripts/test_reconcile_370.py
python3 -B scripts/reconcile_370.py /caminho/XauXat
python3 -B scripts/reconcile_370.py /caminho/XauXat --replay
```

O [verificador](../scripts/reconcile_370.py) compara as duas árvores Git, incluindo modos, adições e eliminações. Rejeita ficheiros sem correspondência, ações omitidas, fluxos incompatíveis com a base ou a issue e resultados incompletos dos testes Swift. A correspondência entre a ação descrita e a interface exige revisão humana. A [CI](../.github/workflows/reconcile-370.yml) lê apenas os dois programas de teste e os quatro ficheiros Swift necessários da revisão fixa. A saída das provas fica limitada a sucesso ou falha. Não são necessários perfis de utilizador, chaves ou serviços de mensagens.
