# M0 · Percursos da referência 368

[Inventário por ação](percursos-368.csv) · [Aplicar as alterações da 370](PERCURSOS-370.md#relatório-por-ação) · [Matriz de paridade](PARIDADE.md) · [Testes de origem](casos-referencia.csv) · [Issue 2](https://github.com/eXsoria/XauXat-Next/issues/2)

Em 21 de dezembro de 2026, a referência remota `xauxat/main` do projeto original coincidia com o [merge do PR 272](https://github.com/eXsoria/XauXat/commit/141caa446145ad76b45135fc78409b5c1901362a). As [notas de teste](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/docs/xauxat/TESTFLIGHT_NOTES.txt) identificam a versão 0.0.1 (368). Nenhuma alteração posterior estava integrada nessa referência. A 369 não foi incluída.

**Estado da prova** — levantamento estático. Não houve execução da build em dispositivos ou verificação de publicação na Apple. Os resultados da coluna «Resultado a verificar» são expectativas para o ensaio. A ligação de cada linha aponta para um ponto de entrada da investigação no código, teste ou documento da revisão fixa. Não demonstra por si só a acessibilidade do percurso.

| Plataforma | Linhas | Como ler |
|---|---:|---|
| iOS | 106 | Referência principal. Inclui casos condicionais, diagnóstico, beta e verificações de ausência |
| Android | 6 | Cinco entradas do cliente herdado que precisam de confirmação. A proteção de rede do Next é uma proposta para esta plataforma |
| Desktop | 3 | Apenas beta interna e suporte. Não transferir a expectativa histórica de emparelhar o iPhone para o Next |

## Triagem e execução

O inventário cobre P01–P17. Filtrar por plataforma, entrada e tipo. «Código» identifica evidência na árvore de referência, incluindo os testes que descrevem comportamento. «Condicional» exige confirmar plano, permissões, papel ou visibilidade da rota. «Herdada» não confirma exposição no XauXat. «Retirada» exige um teste de ausência. «Teste» não é uma função de produção. «Proposta» é um objetivo do Next sem equivalência afirmada.

Há 43 associações a casos nomeados, que tanto podem cobrir uma parte do percurso como servir de ponto de partida. As outras 72 linhas indicam ensaio manual e issue de destino. «Manual» significa que não foi atribuído um caso no catálogo atual. Verificar também scripts sem métodos de teste nomeados e cenários do motor na [issue 65](https://github.com/eXsoria/XauXat-Next/issues/65).

1. Usar perfis de laboratório independentes e dados fictícios. Respeitar os [critérios de entrega e acesso à rede](ENTREGA.md). Não usar contas de suporte reais. Ensaios de eliminação ou coação só em dados descartáveis.
2. Executar na referência antes de classificar uma ação como disponível. Para funções condicionais registar o estado mínimo, incluindo o plano e o papel. Para canais, distinguir criação pelo menu de entrada por convite. Na beta, separar Plus incluído da autorização por compra.
3. Registar uma linha por execução na issue indicada pelo número. Usar o modelo abaixo e indicar o aparelho por família e sistema, sem identificadores únicos. Não incluir códigos, convites, tokens, contactos ou registos brutos. Para NTF executar separadamente os 20 cenários da matriz em dois iPhones.
4. Registar no Next uma execução distinta, com a sua própria versão. Se faltar uma ação, adicionar novo ID estável e uma issue responsável. Não encerrar a verificação de cobertura com base apenas na validação do ficheiro.

| ID | Cliente e versão | Plataforma e sistema | Condições | Ação e resultado observado | Estado | Prova sanitizada |
|---|---|---|---|---|---|---|
| R… | Referência ou Next | Dispositivo ou simulador | Plano, papel, rede | Preencher após ensaio | Pendente | Ligação à prova |

## Reprodução

Na raiz do Next, com Python 3 e Git, o primeiro comando verifica a estrutura, os 115 IDs por ordem, as 17 áreas, a plataforma e classificação por ID, a cobertura declarada de cada issue e os nomes dos testes. O segundo também verifica a identificação da build e a existência de cada ficheiro e linha num checkout local do original que contenha a revisão. Não faz pedidos de rede intencionais. Usar um checkout com os objetos disponíveis localmente.

```sh
python scripts/check_reference_routes.py
python scripts/check_reference_routes.py --source ../XauXat
```

Nesta revisão a verificação completa leu 40 ficheiros de origem para 115 linhas. A correspondência semântica entre a ação, a prova e o teste continua a exigir revisão.

Para comparar a base com futuras integrações, consultar a branch remota do original. Se o SHA for diferente, obter os objetos no checkout de referência e rever a diferença de árvores antes de alterar o inventário. Um SHA diferente não garante por si só mudanças funcionais.

```sh
git -C ../XauXat ls-remote origin refs/heads/xauxat/main
git -C ../XauXat fetch origin refs/heads/xauxat/main
git -C ../XauXat diff --stat 141caa446145ad76b45135fc78409b5c1901362a FETCH_HEAD
```
