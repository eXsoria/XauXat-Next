# Laboratório de interoperabilidade · P02, P03, P05–P07

O ensaio [REF-01](https://github.com/eXsoria/XauXat-Next/actions/runs/50842897720) entregou texto nos dois sentidos em 21 de dezembro de 2026. Dois clientes CLI oficiais, [7.0.2](https://github.com/simplex-chat/simplex-chat/blob/v7.0.2/src/Simplex/Chat/Protocol.hs#L94) e [7.1.10](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/src/Simplex/Chat/Protocol.hs), declaram versões correntes do protocolo de chat 19 e 22. O servidor de referência é SMP 7.1.0 (versão do binário). A versão negociada no fio não foi medida. Cada lado criou um perfil novo, trocou um convite por memória e confirmou no destinatário um evento de receção direta com o marcador esperado.

O primeiro binário representa a versão do SimpleX que serviu de base ao fork. Não é o cliente XauXat. Não houve ensaio do motor Next, das extensões exclusivas ou da rota Tor nesta prova. Os outros quatro cenários em [cases.json](cases.json) continuam pendentes.

## Reprodução

Num runner Ubuntu 24.04 x86-64 descartável, com sudo, iproute2, util-linux, openssl, libnuma1 e python3-websockets, correr `bash lab/interop/run.sh`. Ver o [workflow](../../.github/workflows/interop.yml). Não executar com perfis de utilizadores. O teste descarrega apenas os artefactos de referência de releases oficiais e verifica os SHA-256 fixados. Estes não integram a aplicação.

O script estabelece um espaço de rede novo, ativa exclusivamente loopback, retira privilégios e limpa o ambiente antes de executar os binários. A configuração SMP sem proxy é exclusiva dos dois processos CLI dentro desse espaço, com servidor efémero na mesma máquina. Não há rede externa nem destino de produção. Nenhuma opção da app Next é alterada. O teste falha se não conseguir isolar a rede. O fim da execução destrói as bases, certificados e filas temporárias. Não guardar relatórios com respostas integrais, URLs de convite ou endereços de servidores.

## Novos cenários e registo

1. Reservar uma identidade independente e descartável por cliente e por cenário. Não copiar ficheiros entre perfis. Impedir saída pública antes de iniciar os participantes. Manter Tor no XauXat e no Next com uma rede de teste autorizada e isolada. Se a configuração não suportar o isolamento, manter o cenário pendente.
2. Criar um convite, aceitar uma vez, verificar ambos os contactos e testar as expectativas em ordem. Interromper e retomar apenas quando previsto. Em grupos mistos documentar cada papel e o comportamento seguro perante tipos desconhecidos.
3. No [formato de resultados](result.schema.json), guardar apenas identificador, versões públicas, origem da prova, direção, resultado e classe de falha. Não confundir o estado planeado de um caso com o resultado de uma execução. Descartar a identidade no final.
