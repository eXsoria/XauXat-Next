# XauXat 2.0 para duas pessoas

O protótipo suporta uma conversa de texto individual por instalação. Inclui convites completos, aceitação explícita, retoma, envio por relay, receção em primeiro plano e recibos de entrega. O caminho de rede exige Tor. Não inclui notificações em segundo plano, chamadas, grupos ou anexos. A demonstração e a fila local das boas-vindas ficam separadas. A versão de marketing é 2.0 e o número de compilação local continua em 1. Os identificadores de desenvolvimento mantêm-se separados da aplicação anterior.

## Validação sem operadores externos

- O [ensaio de duas instalações](../lab/mobile/DIRECT-LAB.md) carrega a biblioteca Rust e usa filas, SOCKS e TLS em loopback. A prova de integração [DirectProbe.swift](../lab/mobile/DirectProbe.swift) verifica a ponte C, a ausência de tráfego sem rota e a invalidação do handle.
- No Mac, preparar as ferramentas do [motor](History.md) e o [pacote Tor](Tor.md). Executar os testes da aplicação no simulador pelo esquema partilhado XauXatNext. Confirmar os testes de histórico, convite, ciclo de vida Tor, navegação e partilha.
- Para verificar um arquivo de dispositivo sem assinatura, executar na raiz `bash ios/verify-device.sh "$(mktemp -d)"`. O script verifica a aplicação, a extensão de partilha, o framework TorRuntime, os avisos e a presença e sintaxe do [manifesto de privacidade](Privacy.md). Não envia a build para a Apple. Sem configuração de rede incluída valida apenas o modo offline.

## Ativação no final do projeto

O repositório continua privado até à decisão final de abertura. A app não inclui um arquivo do repositório. O fluxo [Conversa por convite](Paired.md) mantém o Tor desligado quando faltam os recursos de acesso.

1. Rever a origem, a licença escolhida e os avisos de todas as dependências. Rever o histórico antes de qualquer abertura do repositório. A autorização de publicação é separada da compilação.
2. Quando a publicação estiver autorizada e concluída, confirmar sem autenticação o acesso à revisão exata do código. Em `ios/XauXatNext/XauAccess.json`, usar a versão e o número de build da aplicação, os termos e o campo `source` com `https://github.com/eXsoria/XauXat-Next/tree/<SHA completo da revisão>`. Não utilizar um link móvel para main. Verificar no iPhone que os testers conseguem obter as fontes a partir da app.
3. Preparar `ios/XauXatNext/XauOperators.json` apenas com operadores autorizados. Rever os endereços onion, portas, pins, suporte de proxy para destinos onion, limites e termos atuais. Não colocar segredos administrativos nos recursos da app. Ambos os ficheiros ficam fora do Git. O verificador local confere estrutura, checksum dos endereços, identidades distintas, versão e revisão. Não garante a disponibilidade pública das fontes ou o funcionamento dos operadores.
4. Num checkout limpo, repetir a verificação de arquivo. Validar o pacote assinado, identificadores da app e extensão, permissões e requisitos de distribuição. Realizar o [ensaio entre iPhones](Paired.md#ensaio-autorizado) e registar a revisão, a versão, os dispositivos e os resultados sem guardar nomes, convites, conteúdo ou identificadores de filas.
5. Confirmar a receção após a mudança de rede, perda de circuito e reinício de cada dispositivo. Verificar que nenhum pacote segue diretamente ao destino. Uma falha de ligação fica visível e mantém o texto em espera. A interoperabilidade com o cliente de referência é um ensaio adicional.

A validação de arquivo, os testes nos dispositivos e a publicação são etapas independentes. Não classificar uma execução em loopback como aprovação de distribuição.
