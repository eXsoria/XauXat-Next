# Preparar a lista SMP do protótipo iOS

Para os dois dispositivos usar a mesma revisão e a mesma ordem dos servidores. Em 21 de dezembro de 2026 a lista ativa de **SimpleX Chat Ltd** na [revisão de referência](https://github.com/simplex-chat/simplex-chat/blob/3d1abbbb916dc742f3fec82fe2901d813be73a40/src/Simplex/Chat/Operators/Presets.hs#L66-L79) incluía onze entradas SMP com o mesmo endereço onion e impressão digital que a entrada correspondente na [base do XauXat](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/src/Simplex/Chat/Operators/Presets.hs#L66-L79). Usa-se a porta SMP 5223. A ferramenta descarta os nomes públicos, servidores desativados, outros operadores, XFTP e canais.

Rever os [termos](https://simplex.chat/privacy/) e confirmar que a lista continua atual. No Mac ou no Linux, com Python 3.9 ou posterior, executar na raiz do projeto

```bash
(
  set -eu
  dir=$(mktemp -d)
  rev=3d1abbbb916dc742f3fec82fe2901d813be73a40
  curl -fsS "https://raw.githubusercontent.com/simplex-chat/simplex-chat/$rev/src/Simplex/Chat/Operators/Presets.hs" -o "$dir/Presets.hs"
  python3 -B ci/simplex_presets.py "$dir/Presets.hs" "$dir/operators.json"
  printf 'Ficheiro a rever para OPERATORS = %s\n' "$dir/operators.json"
)
```

O script lê apenas dados. Confere o SHA-256 do ficheiro original e do resultado canónico. Uma revisão diferente exige rever ambos os valores, a identificação do operador no iOS e os testes. Não executa o ficheiro Haskell nem contacta servidores SMP. O resultado é externo ao repositório, sem credenciais, e não ativa a app.

**Antes de configurar uma build** confirmar a compatibilidade das versões e os limites de utilização. A existência de um endereço onion de entrada não garante que um servidor encaminhe pedidos PRXY para destinos onion. Exigir prova de encaminhamento entre servidores distintos e um ensaio em dois dispositivos antes de classificar a build como pronta para distribuição. Nunca recorrer diretamente ao destino se falhar o relay. Usar o ficheiro revisto como entrada externa da preparação de acesso da versão. Ver [ensaio entre dispositivos](../ios/Paired.md).
