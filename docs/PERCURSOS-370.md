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
| operação | Inspeção do processo e dos testes de versão. Os ficheiros de distribuição contam para o inventário e ficam fora da execução. |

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
