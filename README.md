# XauXat Next

Cliente independente para a rede SimpleX, com motor Rust e interface nativa iOS. O [protótipo 2.0](ios/Prototype.md) permite uma conversa de texto por convite, com Tor e relay SMP. A demonstração e o histórico local têm dados separados. A compilação normal não inclui configuração de rede.

**[Acompanhamento geral](https://github.com/eXsoria/XauXat-Next/issues/1) · [Começar pelas primeiras quatro semanas](https://github.com/eXsoria/XauXat-Next/labels/arranque) · [Marcos](https://github.com/eXsoria/XauXat-Next/milestones)**

## Testar o protótipo

O [ensaio de falhas e retoma](lab/mobile/DIRECT-LAB.md) usa operadores simulados. O [ensaio com servidores oficiais](lab/interop/README.md) verifica a conversa entre dois clientes Next com instâncias locais de SMP. Estes testes não requerem infraestrutura própria em produção.

Para o ensaio físico, preparar um [arquivo para iPhone](ios/Candidate.md) e seguir os [passos para dois dispositivos](ios/Paired.md). Testar com o cliente oficial e o XauXat de referência continua a ser um objetivo de interoperabilidade separado.

## Decisões de produto

- O XauXat ainda não foi lançado. Começamos com instalações novas, sem importar perfis, chaves ou bases do fork.
- Usamos os protocolos e os servidores de mensagens e ficheiros da rede SimpleX, incluindo os operadores SimpleX e Flux. Não vamos criar uma rede nem servidores SMP ou XFTP da Exsoria.
- Mantemos a VPS de notificações iOS já existente. O áudio de chamadas usa relays WebRTC e é testado separadamente.
- Preservamos as funcionalidades ativas do XauXat, incluindo as exclusivas. Uma limitação num cliente externo deve ser explícita.
- Antes de ativar a rede ou entregar uma build, validamos as [condições dos operadores e as fontes dessa versão](docs/LICENCAS.md).

## Licença e código-fonte

O código do XauXat Next está disponível neste repositório público sob a [GNU Affero General Public License, versão 3](LICENSE) (`AGPL-3.0-only`). As dependências e os componentes de terceiros mantêm os respetivos avisos e licenças. A licença do código não concede direitos sobre marcas, logótipos ou recursos gráficos. Consultar a [proveniência e os avisos de iOS](ios/NOTICE.md).

Para obter as fontes de uma build iOS configurada, escolher **Consultar o código desta versão** antes de aceitar os termos ou **Código desta versão** no menu da conversa por convite. O endereço identifica a [revisão exata da build](ios/Prototype.md).

## Guia de trabalho

| Documento | Para que serve |
|---|---|
| [Plano e estimativas](docs/PLANO.md) | Sequência, capacidade, riscos e primeira revisão |
| [Arquitetura e decisões](docs/ARQUITETURA.md) | Fronteiras entre motor, UI, Tor, dados e serviços |
| [Mapa das issues](docs/ISSUES.md) | Ordem de trabalho, prioridades e dependências |
| [Paridade](docs/PARIDADE.md) | 17 áreas de aceitação e respetivas issues |
| [Auditoria de cobertura](docs/COBERTURA.md) | Lacunas, decisões pendentes e 128 referências de teste |
| [Auditoria de abertura](docs/ABERTURA.md) | Histórico, registos e artefactos verificados antes da publicação do repositório |
| [Reutilização](docs/REUTILIZACAO.md) | O que extrair, adaptar ou reimplementar |
| [Inventário dos 696 ficheiros](docs/inventario.csv) | Comparação entre SimpleX 7.0.2 e a base XauXat 368, com ligações por ficheiro |
| [Referências técnicas](docs/REFERENCIAS.md) | Índice dos 54 documentos de origem e especificações externas |
| [Critérios de entrega](docs/ENTREGA.md) | Privacidade, licenças, testes físicos e decisão de lançamento |
| [Como contribuir](CONTRIBUTING.md) | Branches, evidência, revisão e validação |

A primeira referência é [eXsoria/XauXat após o PR 272](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a). O histórico do fork fica no repositório de origem. O inventário é uma triagem inicial, sem transferência de código ou de dados privados.
