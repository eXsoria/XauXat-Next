# Preparar o acesso para uma build iOS

Esta etapa é opcional. Sem os dois recursos de acesso a [conversa por convite](../ios/Paired.md) mantém o Tor desligado. O utilitário prepara apenas os recursos locais. Não assina nem distribui a aplicação.

## Antes de começar

Usar uma cópia de trabalho descartável, reservada para este arquivo, com o Xcode, as [dependências do motor](../ios/History.md), o [pacote Tor](../ios/Tor.md) e Python 3.9 ou posterior. Confirmar previamente os [direitos, termos e acesso às fontes](LICENCAS.md) da revisão pública exata. A opção `--confirm-reviewed` regista a decisão do responsável apenas nesta invocação. O utilitário não avalia a licença nem obtém autorização dos operadores.

Guardar fora do repositório um JSON revisto segundo a [ABI v3](../crates/api/DIRECT.md). Só são aceites `enabled` verdadeiro e `routers` com 2 a 64 entradas. Cada entrada requer `onion`, `port` e `pin`. O campo opcional `password` destina-se exclusivamente ao acesso que o operador permite distribuir aos utilizadores. **Tudo o que entrar neste JSON poderá ser lido por quem receber a aplicação.** Excluir credenciais administrativas e dados pessoais. Confirmar a ordem da lista, a autorização dos destinos, a capacidade de encaminhar para onion e a independência do relay. A verificação local de formato não testa a rede.

## Preparação no Mac

Na raiz do checkout limpo, definir `SHA` com os 40 caracteres da revisão já aprovada e `OPERATORS` com o caminho do ficheiro externo. Para usar a versão e o número de compilação definidos pelo projeto, executar

```sh
python3 -B ci/prepare_ios_access.py --commit "$SHA" --operators "$OPERATORS" --confirm-reviewed
bash ios/verify-device.sh "$(mktemp -d)"
```

A primeira instrução obtém os valores de Release para dispositivo com `xcodebuild -showBuildSettings`. O Xcode resolve as dependências só a partir do `Package.resolved` do repositório: todas as chamadas a `xcodebuild` nos scripts e na CI passam `-disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile` e falham se o ficheiro já não corresponder ao projeto, em vez de o reescreverem. Nesse caso a preparação mostra o erro do `xcodebuild` sobre a resolução de pacotes e termina com «Cannot prepare access». Para o corrigir, abrir o projeto no Xcode, escolher File → Packages → Resolve Package Versions, confirmar com `python3 -B ci/test_ios_packages.py` que as revisões são as do projeto e submeter o `Package.resolved` a revisão. O script valida a configuração com [check_ios_access.py](../ci/check_ios_access.py), compara o commit e a árvore Git através da API pública do GitHub e verifica a resposta HTTP do link mostrado na aplicação. As duas consultas usam HTTPS sem credenciais, cookies ou redirecionamentos. Não enviam a lista de operadores. Uma falha ou limite da API interrompe a preparação.

Se for preciso escolher outro número de compilação, acrescentar `--build 369` à preparação e passar o mesmo `CURRENT_PROJECT_VERSION=369` ao comando de arquivo do Xcode. O exemplo admite um inteiro de 1 a 9999. O script `verify-device.sh` usa por omissão o valor do projeto. Conferir os valores da aplicação e extensão no arquivo efetivo e validar o pacote antes de o distribuir

```sh
python3 -B ci/check_ios_access.py "$ARCHIVE/Products/Applications/XauXatNext.app" --commit "$SHA"
```

O utilitário cria `ios/XauXatNext/XauOperators.json` e `ios/XauXatNext/XauAccess.json` sem substituir ficheiros existentes. O Git ignora ambos. O Xcode pode incorporá-los também em Debug, mesmo depois de uma mudança de branch. Não reutilizar esta cópia de trabalho noutras builds. Depois da validação, retirar os dois ficheiros gerados e guardar os arquivos de forma adequada. Não os publicar em PRs, logs ou artefactos de CI.

Por fim, abrir no dispositivo o link de fontes, verificar os avisos e termos e seguir o [ensaio autorizado nos dois iPhones](../ios/Paired.md#ensaio-autorizado). A validação local de um arquivo sem assinatura não comprova comunicação entre dispositivos.

## Testes offline

Os testes usam um repositório temporário, dados sintéticos e substitutos de Xcode e GitHub.

```sh
python3 -B ci/test_ios_access.py
python3 -B ci/test_prepare_ios_access.py
```
