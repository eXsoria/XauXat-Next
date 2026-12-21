# M0 · Casos da referência 368 e verificações em falta

[Catálogo reconciliado](reconciliacao-368.csv) · [Percursos](PERCURSOS-368.md) · [Issue 65](https://github.com/eXsoria/XauXat-Next/issues/65)

O CSV é uma triagem reproduzível da [revisão 141caa446](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a). Cada linha tem ID estável nesta revisão, origem, decisão proposta, razão, tarefa de destino, marco e método. Há 2 175 referências. Várias podem medir o mesmo efeito e outras podem apontar para código inativo.

| Conjunto | Linhas | Tratamento |
|---|---:|---|
| Métodos Swift e Python | 108 | Conservar intenção ou substituir inspeção do código por teste funcional |
| Cenários NTF | 20 | Repetir a matriz em dois iPhones com perfis de teste |
| Percursos da #2 | 115 | Voltar a verificar cada ação, incluindo condições de acesso, ausência ou modo de diagnóstico |
| Asserções em scripts | 1 085 | Comparar a condição na linha de origem com um teste novo |
| Declarações do motor | 847 | Selecionar equivalentes de comportamento e rever exclusões |

**Decisões provisórias.** 212 para portar, 1 878 para substituir e 85 a excluir do produto, sujeitas a revisão. Todas as linhas apontam para uma issue existente. Os 85 casos sem tarefa de implementação vão para a #2 apenas para decisão de âmbito. Incluem API WebSocket externa, serviço de badges, bots e esquema PostgreSQL do servidor. Não há atribuição nominal de pessoas. Uma ligação a uma issue não prova que o requisito esteja implementado.

Os 80 casos de `Direct` e 18 de `OperatorTests` têm atribuições explícitas por linha da revisão fixa. A seleção de operadores pertence à #17, validação SMP e papéis à #11, XFTP à #22 e exportação à #39. Casos novos destas suites sem equivalente e suites desconhecidas ficam com decisão pendente na #2. Rever as linhas se a revisão mudar. As restantes associações usam o ficheiro e, no motor, o título do exemplo. A deteção procura linhas com `it "` nas suites Haskell e asserções explícitas no início de linhas em scripts selecionados. Não expande geradores, chamadas indiretas ou condições de compilação. As linhas da família móvel e do motor têm de ser revistas antes de aceitar o destino ou descartar uma funcionalidade. Em particular, confirmar o acesso a canais, nomes públicos, opções de diagnóstico, funções herdadas do Android e versão interna do Desktop. A coluna Associação cruza os percursos com o catálogo inicial. Há 72 percursos sem método associado nesse catálogo. A ação e o resultado esperado são o guião manual.

## Evidência independente do produto novo

Windows, Python 3.11.9, instantâneo fixo obtido com Git. Passaram 45 testes sem rede. O teste de concorrência usa SQLite temporário. Os ensaios de configuração e TestFlight usam material sintético, sem autenticação ou publicação.

| Suite em scripts/ios | Testes aprovados |
|---|---:|
| test-desktop-retirement.py | 4 |
| test-free-vault.py | 5 |
| test-localization-audit.py | 7 |
| test-notification-configuration.py | 14 |
| test-share-permission.py | 6 |
| test-testflight-status.py | 7 |
| test-vault-setup.py | 2 |

A [CI](../.github/workflows/reconcile-368.yml) compara a geração, valida os destinos dos casos e repete as sete suites em Ubuntu e macOS de forma independente. O macOS ensaia também oito scripts com trechos Swift. Consultar o registo de cada execução. O ensaio da vista de chamada com AppKit requer contexto gráfico separado. O [laboratório da #8](https://github.com/eXsoria/XauXat-Next/actions/runs/50842897720) demonstrou texto nas duas direções entre os clientes oficiais 7.0.2 e 7.1.10. Não valida o Next nem a UI do XauXat.

**Lacuna confirmada na referência.** O [teste da seleção de relay](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/scripts/ios/test-message-relay-setting.py#L8) falha antes de compilar porque procura `setXauXatMessageRelayMode`, ausente da versão 368. As oito asserções estão marcadas como bloqueadas. A [issue 55](https://github.com/eXsoria/XauXat-Next/issues/55) deve testar o modo obrigatório efetivo em cada processo e a ausência de saída direta. Não recuperar o seletor antigo.

## Reprodução e fecho

Usar Python 3.12 ou 3.11.9 com suporte a filtros de extração tar e um checkout local da referência com os objetos da revisão fixa. Executar na raiz do Next.

```sh
python -B scripts/run_reference_368.py ../XauXat
python -B scripts/reconcile_368.py ../XauXat docs/reconciliacao-368.csv
python -B scripts/test_reconcile_368.py
git diff --exit-code -- docs/reconciliacao-368.csv
```

Não editar o CSV gerado manualmente. Registar o resultado efetivo na issue de destino, por ID, marco, revisão, plataforma, pré-condição, ação, resultado observado na referência, resultado Next e prova sanitizada. Guardar a decisão de exclusão aprovada ou indicar a tarefa que a substitui. Os estados iniciais do Next ficam por executar. Faltam os ensaios físicos, a confirmação de acesso a cada percurso e a execução das suites do motor. Apenas usar perfis descartáveis independentes e respeitar os [limites do laboratório](ENTREGA.md).
