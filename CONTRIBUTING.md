# Como trabalhar no XauXat Next

1. Escolher uma [issue de arranque](https://github.com/eXsoria/XauXat-Next/labels/arranque) ou consultar as dependências no [mapa de trabalho](docs/ISSUES.md). As dependências indicam o necessário para fechar a tarefa e permitem protótipos prévios.
2. Criar uma branch curta por alteração. Ligar a revisão à issue e aos identificadores da [matriz](docs/PARIDADE.md).
3. Ao adaptar material, identificar a origem, revisão, titulares, licença, dependências e o que foi alterado. Verificar compilação independente e preservar avisos.
4. Adicionar um teste de comportamento. Cobrir falha, cancelamento e reinício quando aplicável. Identificar simulador ou aparelho físico e limites do que se verificou.
5. Registar decisões de arquitetura e novas lacunas no repositório. Atualizar o mapa e os critérios se o âmbito mudar.

Não guardar chaves, identificadores privados, mensagens, perfis ou dados operacionais em issues, código ou registos. Usar dados sintéticos. Consultar os [critérios de entrega](docs/ENTREGA.md) antes de qualquer ensaio que envolva serviços externos.

O repositório começa com documentação e planeamento. Os comandos de compilação e teste serão definidos na [issue 4](https://github.com/eXsoria/XauXat-Next/issues/4).
