# Como trabalhar no XauXat Next

O código do projeto usa a [GNU AGPLv3](LICENSE) (`AGPL-3.0-only`). Ao contribuir, confirmar que se pode disponibilizar o código nesses termos. Preservar as licenças de terceiros e documentar permissões específicas para marcas e recursos gráficos. Ver os [avisos de iOS](ios/NOTICE.md).

1. Escolher uma [issue de arranque](https://github.com/eXsoria/XauXat-Next/labels/arranque) ou consultar as dependências no [mapa de trabalho](docs/ISSUES.md). As dependências indicam o necessário para fechar a tarefa e permitem protótipos prévios.
2. Criar uma branch curta por alteração. Ligar a revisão à issue e aos identificadores da [matriz](docs/PARIDADE.md).
3. Ao adaptar material, identificar a origem, revisão, titulares, licença, dependências e o que foi alterado. Verificar compilação independente e preservar avisos.
4. Adicionar um teste de comportamento. Cobrir falha, cancelamento e reinício quando aplicável. Identificar simulador ou aparelho físico e limites do que se verificou.
5. Registar decisões de arquitetura e novas lacunas no repositório. Atualizar o mapa e os critérios se o âmbito mudar.

Não guardar chaves, identificadores privados, mensagens, perfis ou dados operacionais em issues, código ou registos. Usar dados sintéticos. Consultar os [critérios de entrega](docs/ENTREGA.md) antes de qualquer ensaio que envolva serviços externos.

## Motor Rust · M0

A [issue 4](https://github.com/eXsoria/XauXat-Next/issues/4) introduz quatro bibliotecas locais. `domain` define os serviços, `storage` mantém uma fila de laboratório em memória, `transport` representa pedidos pendentes e `api` expõe o percurso integrado. A fila aceita apenas o tipo de serviço, gera identificadores locais e aplica um limite de 64 entradas para testar saturação. Não há rede, mensagens reais, persistência nem interface estrangeira nesta etapa.

Usar Rust 1.100.1 com rustfmt, Clippy, o linker da plataforma e Python 3.10 ou superior. A CI usa Ubuntu 24.04 e binutils. Num checkout limpo, a partir da raiz, correr os comandos seguintes. Usar `python` se esse for o nome do interpretador Python 3 no sistema. O M1 introduz as [dependências do texto direto](crates/api/TEXT.md). A primeira execução precisa de obter os pacotes fixados no lockfile.

```sh
cargo fetch --locked
python3 -B ci/test_core_policy.py
python3 -B ci/check_core.py
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --frozen -- -D warnings
cargo test --workspace --all-features --frozen
cargo build --release --workspace --all-features --frozen
# Apenas no Linux com binutils, após compilar em modo release
python3 -B ci/check_core.py --linux-release
```

O Cargo usa `Cargo.lock` sem acesso à rede. A instalação inicial da toolchain é separada. O teste de integração `crates/api/tests/outbox.rs` cobre ordem, leituras repetidas, isolamento entre instâncias e recusa de novos pedidos sem perda da fila. Nenhum passo requer contas ou segredos do produto.

### Independência do cliente

Manter ferramentas e clientes de referência fora de `crates/` e do grafo Cargo. A [CI](.github/workflows/core.yml) verifica os quatro pacotes locais, recusa scripts de compilação locais, limita as dependências externas e respetivos scripts à lista revista em `ci/check_core.py` e compara o SHA-256 de `Cargo.lock` com finais de linha LF. Continua a rejeitar bibliotecas nativas incorporadas na árvore e a pesquisar marcadores do motor antigo nos símbolos, nas dependências dinâmicas e nos membros do arquivo estático de Linux. Os testes negativos estão em `ci/test_core_policy.py`.

A pesquisa por marcadores não comprova autoria nem deteta todos os objetos renomeados. Rever a origem, licença, configuração de ligação e política de CI antes de adicionar dependências. Inspecionar também os binários finais de cada plataforma na [issue 43](https://github.com/eXsoria/XauXat-Next/issues/43).
