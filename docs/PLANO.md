# Plano de execução

[Início](../README.md) · [Trabalho por marco](ISSUES.md) · [Paridade](PARIDADE.md)

## Âmbito revisto

A decisão de começar com perfis novos elimina o importador de bases antigas, conversão de chaves, continuidade de contactos existentes e reversão de uma transição de utilizadores. Conservam-se a interoperabilidade com outros clientes, a persistência após atualizações do Next e a exportação e recuperação dos dados criados no Next. O NTF atual continua na VPS. Não há negociação com outro operador de notificações no caminho de lançamento.

O XauXat original é uma referência funcional. Manter a sua árvore e os seus testes separados. Rever alterações posteriores à build 368 na [issue 2](https://github.com/eXsoria/XauXat-Next/issues/2). Não copiar o projeto inteiro, nem converter propostas de produto ou funcionalidades já removidas em requisitos.

## Primeiras quatro semanas

| Semana | Entrega concreta | Issues |
|---|---|---|
| 1 | Registar fluxos em dispositivos, termos dos operadores e versões. Abrir o workspace de desenvolvimento e testes. | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#4](https://github.com/eXsoria/XauXat-Next/issues/4) |
| 2 | Carregar a biblioteca mínima em Swift e Kotlin, extrair componentes locais e medir o acoplamento com o cliente antigo. | [#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#7](https://github.com/eXsoria/XauXat-Next/issues/7) |
| 3 | Verificar isolamento de rede com Tor num ambiente autorizado e criar casos de referência para os três clientes. | [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#8](https://github.com/eXsoria/XauXat-Next/issues/8) |
| 4 | Mostrar protótipos, lacunas de especificação, estimativa medida e resultados de rede. Decidir a sequência de investimentos. | [#9](https://github.com/eXsoria/XauXat-Next/issues/9) |

## Marcos e estimativa acumulada

A ordem dos marcos é uma forma de agrupar a entrega. Android, revisão de segurança, testes e automação começam assim que os seus pré-requisitos existirem. Não esperar pelo final do iOS para integrar o motor no Android.

| Marco | Janela indicativa | Prova de conclusão |
|---|---|---|
| M0 · Viabilidade | Semanas 1–4 | Contratos mínimos, teste de isolamento com Tor e inventário de referência |
| M1 · Conversa | Semanas 8–14 | Diálogo bidirecional, persistência de perfil novo e receção offline com clientes distintos |
| M2 · Alfa iOS | Meses 4–6 | Contas locais, contactos, grupos, XFTP e notificações em dispositivos reais |
| M3 · Paridade | Meses 8–12 | Fluxos próprios completos em teste, incluindo cofres, chamadas e proteção de conteúdo |
| M4 · Candidato iOS | Meses 11–17 | Matriz aprovada, auditoria, fontes correspondentes e ensaio de distribuição |
| M5 · Paridade móvel | Meses 14–21 | Android qualificado e testes cruzados com iOS e SimpleX |
| M6 · Desktop interno | Meses 18–26 | Pacotes internos verificados nos três sistemas. Não bloqueia os marcos móveis |

### Hipóteses de capacidade

Orçamento preliminar de engenharia, sem datas assumidas de contratação ou lançamento. Seis pessoas experientes, duas no motor, uma por sistema móvel, uma em persistência e integração e uma em qualidade. Reservam-se 20% para coordenação, imprevistos e acompanhamento da referência. A disponibilidade de revisão externa é uma dependência. Os marcos são cumulativos e não se somam.

| Frente móvel | Pessoas-mês |
|---|---:|
| Inventário, contratos e laboratório | 3–5 |
| Motor, SMP, agente, sessões, Tor, filas e retoma | 16–22 |
| Conversas, grupos, XFTP e formatos próprios | 10–15 |
| Dados locais, evolução de esquema e portabilidade Next | 4–7 |
| iOS, NTF existente, extensões, chamadas e StoreKit | 12–17 |
| Android, notificações, áudio e integração | 11–16 |
| Validação, auditoria, correções e distribuição | 10–15 |
| **Total móvel** | **66–97** |

A estimativa original de 70–102 pessoas-mês incluía 8–12 para persistência e transição de dados. Retirar o importador reduz o intervalo dessa frente para 4–7. A VPS já fazia parte da estimativa base, portanto não se desconta uma segunda vez. Com 4,8 pessoas equivalentes, o esforço móvel corresponde a cerca de 14–21 meses. Com três pessoas e a mesma reserva, cerca de 28–41 meses. Não há ainda dados que permitam prometer ganhos específicos de produtividade. Reavaliar às semanas 4 e 14.

## Riscos que podem mudar a decisão

| Risco | Como decidir |
|---|---|
| A especificação não cobre uma interação real | Reproduzir com perfis de teste, documentar o comportamento observado e comparar com versões suportadas |
| Perda de proteção em grupos mistos | Provar compatibilidade antes de permitir ações sensíveis. Avisar ou recusar uma operação que o destinatário não suporta |
| Tor ou NTF falha em segundo plano | Ensaiar a matriz física antes da beta, confirmar recuperação e não abrir rota direta |
| Código adaptado continua dependente do fork | Inspecionar dependências e binários e testar cada extração fora da árvore antiga |
| Equipa ou esforço diferentes do previsto | Medir semanas consumidas por fluxo aprovado, rever previsão sem baixar critérios de privacidade |
| Build sem acesso validado às fontes ou sem cumprir as condições da rede | Manter ensaios em laboratório e verificar os [requisitos de acesso](LICENCAS.md) antes de ativar os operadores |

Cada nova função validada na referência deve ter caso de aceitação e issue correspondente. A decisão de distribuição é separada da conclusão de engenharia.
