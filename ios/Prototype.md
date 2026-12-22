# XauXat 2.0 para duas pessoas

O protótipo suporta até oito conversas individuais ou convites por perfil, com receção simultânea em primeiro plano. Inclui convites completos, aceitação explícita, retoma, envio por relay, receção em primeiro plano e recibos de entrega. O caminho de rede exige Tor. Não inclui notificações em segundo plano, chamadas, grupos ou anexos. A entrada abre diretamente o perfil e as conversas. Os exemplos anteriores ficam fora da aplicação. A versão de marketing é 2.0 e o número de compilação local continua em 1. Os identificadores de desenvolvimento mantêm-se separados da aplicação anterior.

## Validação sem operadores externos

- O [ensaio de duas instalações](../lab/mobile/DIRECT-LAB.md) carrega a biblioteca Rust e usa filas, SOCKS e TLS em loopback. A prova de integração [DirectProbe.swift](../lab/mobile/DirectProbe.swift) verifica a ponte C, a ausência de tráfego sem rota e a invalidação do handle.
- No Mac, preparar as ferramentas do [motor](History.md) e o [pacote Tor](Tor.md). Executar os testes da aplicação no simulador pelo esquema partilhado XauXatNext. Confirmar os testes de histórico, convite, ciclo de vida Tor, navegação e partilha.
- Para verificar um arquivo de dispositivo sem assinatura, executar na raiz `bash ios/verify-device.sh "$(mktemp -d)"`. O script verifica a aplicação, a extensão de partilha, o framework TorRuntime, os avisos e a presença e sintaxe do [manifesto de privacidade](Privacy.md). Não envia a build para a Apple. Sem configuração de rede incluída valida apenas o modo offline.

## Fontes da build e ativação da rede

O código está público sob a [GNU AGPLv3](../LICENSE) (`AGPL-3.0-only`). A app aponta para a revisão exata do repositório. O fluxo [de convite](Paired.md) mantém o Tor desligado quando faltam os recursos de acesso.

1. Rever a [origem e os avisos dos componentes](NOTICE.md), incluindo todas as dependências da build. Preparar e testar o [pacote de fontes correspondente](../docs/LICENCAS.md#3-fontes-públicas-por-build).
2. Em `ios/XauXatNext/XauAccess.json`, usar a versão e o número de build da aplicação, os termos e o campo `source` com `https://github.com/eXsoria/XauXat-Next/tree/<SHA completo da revisão>`. Substituir o marcador pelos 40 caracteres de `git rev-parse HEAD` num checkout limpo da revisão publicada. No iPhone, sem sessão GitHub, verificar o acesso à mesma revisão antes da aceitação dos termos e no menu da conversa.
3. Preparar `ios/XauXatNext/XauOperators.json` apenas com operadores autorizados. Rever os endereços onion, portas, pins, suporte de proxy para destinos onion, limites e termos atuais. Não colocar segredos administrativos nos recursos da app. Ambos os ficheiros ficam fora do Git. O verificador local confere estrutura, checksum dos endereços, identidades distintas, versão e revisão. Não garante a disponibilidade pública das fontes ou o funcionamento dos operadores.
4. Num checkout limpo, repetir a verificação de arquivo. Validar o pacote assinado, identificadores da app e extensão, permissões e requisitos de distribuição. Realizar o [ensaio entre iPhones](Paired.md#ensaio-autorizado) e registar a revisão, a versão, os dispositivos e os resultados sem guardar nomes, convites, conteúdo ou identificadores de filas.
5. Confirmar a receção após a mudança de rede, perda de circuito e reinício de cada dispositivo. Verificar que nenhum pacote segue diretamente ao destino. Uma falha de ligação fica visível e mantém o texto em espera. A interoperabilidade com o cliente de referência é um ensaio adicional.

A validação de arquivo, os testes nos dispositivos e a publicação são etapas independentes. Não classificar uma execução em loopback como aprovação de distribuição.
