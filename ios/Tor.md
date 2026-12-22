# Tor no processo iOS

[#6](https://github.com/eXsoria/XauXat-Next/issues/6) e [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P02

## Origem e compilação

A build 368 usava o pacote iCepa 409.17.1 sem LZMA. O [manifesto local](TorRuntime/Package.swift) fixa o mesmo [artefacto publicado](https://github.com/iCepa/Tor.framework/releases/tag/409.17.1) e o SHA-256 publicado no [manifesto do fornecedor](https://github.com/iCepa/Tor.framework/blob/9c5df82840cd83a62b592293c2e53249ffa1e083/Package.swift). A biblioteca dinâmica separa o OpenSSL do Tor do usado pelo motor Rust. SwiftPM descarrega o XCFramework na resolução do projeto. O arquivo inclui iOS arm64 e simulador arm64 e x86_64. Não se adicionam CocoaPods nem os gestores da aplicação anterior.

O adaptador C usa a [API pública do Tor](https://gitlab.torproject.org/tpo/core/tor/-/blob/tor-0.4.9.17/src/feature/api/tor_api.h). O canal de controlo é um par de sockets locais criado pelo próprio fornecedor e entregue como [descritor proprietário autenticado](https://gitlab.torproject.org/tpo/core/tor/-/blob/tor-0.4.9.17/src/app/config/config.c). Sem porta TCP de administração. O diretório privado fica excluído das cópias de segurança e protegido com o iPhone trancado.

[Avisos incluídos na app](XauXatNext/TorNotices.txt) para iCepa, Tor 0.4.9.17, libevent 2.1.13 e OpenSSL 3.6.5 segundo o [inventário do fornecedor](https://github.com/iCepa/Tor.framework/blob/9c5df82840cd83a62b592293c2e53249ffa1e083/README.md). Rever o pacote final e a atualidade destas versões antes de distribuir.

## Contrato com o motor

Após autorização de acesso à rede, cada conversa pode chamar `EmbeddedTor.shared.subscribe(_:onRoute:)` no ator principal com um UUID local estável. Ao fechar, deve chamar `unsubscribe(_:)`. A subscrição adicional recebe a rota validada atual sem reiniciar o Tor. Remover a última subscrição desativa a rede. O par `start(onRoute:)` e `stop()` reserva uma subscrição para o cliente anterior de uma conversa. Não iniciar nas boas-vindas, exemplos, composição local ou extensões.

O callback deve invalidar de imediato o TorGate e cancelar os sockets quando recebe `nil`. Uma rota nova indica a classe da rede e a porta IPv4 local que o Tor comunicou após estabelecer circuito. Só então completar a validação do TorGate para essa geração. As restrições de onion e relay continuam obrigatórias no motor.

Para a [recuperação de ligações](https://github.com/eXsoria/XauXat-Next/issues/16), os avisos repetidos com a mesma classe, famílias IP, interfaces e gateways mantêm a geração e o circuito. Uma mudança nestes elementos invalida a rota antes de validar outra. Uma troca da porta SOCKS revoga primeiro a anterior para todas as conversas. A recuperação da rota é independente do envio de mensagens. Se um motor não tiver conseguido aceitar a rota atual, `retry(id)` permite entregá-la novamente só a esse motor. Na ausência de circuito, `retry()` antecipa a verificação seguinte. Nenhuma destas operações repete um envio.

O Tor inicia com rede desativada. Apenas quando a app está ativa, os dados protegidos disponíveis e a rede acessível se permite a ligação. O SOCKS está limitado a 127.0.0.1 e destinos onion. O gestor consulta [GETINFO](https://spec.torproject.org/control-spec/commands.html#getinfo) a cada segundo após a resposta anterior. A perda do circuito invalida a rota na próxima verificação. Os comandos têm limite de cinco segundos. Ao sair do primeiro plano, o gestor revoga a rota imediatamente e pede a desativação da rede na fila de controlo. O regresso exige nova verificação. O gestor rejeita resultados atrasados. Se o controlo falhar, fecha o descritor e é necessário relançar a aplicação. A API desaconselha iniciar novamente o Tor no mesmo processo.

## Validação pendente

O teste portátil `ios/Tests/TorRace/main.swift` suspende a fila do gestor antes de a app revogar uma validação. Também simula suspensão imediatamente antes do arranque e da ativação da rede, indisponibilidade temporária da pasta protegida antes de iniciar o Tor, duas subscrições, remoção durante uma entrega, cem eventos Wi-Fi repetidos, mudança de interface ou gateway, rede móvel e recuperação do circuito com nova porta. Verifica que a geração antiga não inicia tráfego e que uma nova geração pode retomar. Não acede à rede.

Os testes em HistoryTests consultam a versão da biblioteca sem a iniciar e verificam a leitura de respostas, perda de circuito e revogação. O workflow verifica framework e avisos na aplicação. Confirmar no Xcode a compilação, a assinatura e a ligação simultânea com o transporte TLS. Ensaiar depois numa rede autorizada o arranque, Wi-Fi e rede móvel, IPv6, suspensão, bloqueio e perda de circuito. Confirmar que os sockets antigos fecham, o motor nunca tenta destinos diretos e a porta de controlo não é exposta. Estes testes ainda não demonstram uma troca entre dispositivos.
