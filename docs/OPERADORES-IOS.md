# Preparar os servidores de mensagens e ficheiros no iOS

Para os dois dispositivos usar a mesma revisão e a mesma ordem dos servidores. Em 21 de dezembro de 2026 a lista ativa de **SimpleX Chat Ltd** na [revisão de referência](https://github.com/simplex-chat/simplex-chat/blob/3d1abbbb916dc742f3fec82fe2901d813be73a40/src/Simplex/Chat/Operators/Presets.hs#L66-L79) incluía onze entradas SMP com o mesmo endereço onion e impressão digital que a entrada correspondente na [base do XauXat](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Operators/Presets.hs#L66-L79). Usa-se a porta SMP 5223.

Para anexos, incluir os seis [servidores XFTP de referência da 370](https://github.com/simplex-chat/simplexmq/blob/efaad8e73436d60f5052f07dda6b71151ad5039b/src/Simplex/FileTransfer/Client/Presets.hs) na porta 443. O alias público permite reconhecer a descrição recebida. A ligação usa apenas o endereço onion via Tor. A lista faz parte do consentimento e uma alteração requer nova aceitação. As configurações anteriores sem a lista continuam a permitir mensagens e deixam os anexos desativados.

Rever os [termos](https://simplex.chat/privacy/) e confirmar que a lista continua atual. No Mac ou no Linux, com Python 3.9 ou posterior, executar na raiz do projeto

```bash
(
  set -eu
  dir=$(mktemp -d)
  rev=3d1abbbb916dc742f3fec82fe2901d813be73a40
  curl -fsS "https://raw.githubusercontent.com/simplex-chat/simplex-chat/$rev/src/Simplex/Chat/Operators/Presets.hs" -o "$dir/Presets.hs"
  mq=efaad8e73436d60f5052f07dda6b71151ad5039b
  curl -fsS "https://raw.githubusercontent.com/simplex-chat/simplexmq/$mq/src/Simplex/FileTransfer/Client/Presets.hs" -o "$dir/Files.hs"
  python3 -B ci/simplex_presets.py "$dir/Presets.hs" "$dir/operators.json" --release-order --xftp-source "$dir/Files.hs"
  printf 'Ficheiro a rever para OPERATORS = %s\n' "$dir/operators.json"
)
```

O script confere o SHA-256 de cada entrada e do resultado canónico. Uma revisão diferente exige rever os valores, a identificação do operador no iOS e os testes. Não executa o código Haskell nem contacta os servidores. O resultado é externo ao repositório e não inclui credenciais. A opção `--release-order` conserva a ordem SMP da beta. O processo que prepara a próxima versão com anexos tem de usar este resultado combinado no lugar da lista anterior.

**Antes de configurar uma build** confirmar a compatibilidade das versões e os limites de utilização. A existência de um endereço onion de entrada não garante que um servidor encaminhe pedidos PRXY para destinos onion. Exigir prova de encaminhamento entre servidores distintos e um ensaio em dois dispositivos antes de classificar a build como pronta para distribuição. Nunca recorrer diretamente ao destino se falhar o relay. Usar o ficheiro revisto como entrada externa da preparação de acesso da versão. Ver [ensaio entre dispositivos](../ios/Paired.md).
