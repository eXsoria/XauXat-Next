# M0 · Admissão de tráfego com Tor

[Issue 6](https://github.com/eXsoria/XauXat-Next/issues/6) · [P02](../../docs/PARIDADE.md)

`TorGate` recebe eventos de um gestor de Tor por processo. Inicia sem rede e sem porta. Uma mudança de tipo de rede invalida a rota. Notificações repetidas do mesmo tipo preservam a rota saudável. O gestor deve chamar `invalidate` em caso de perda do circuito, troca de listener ou mudança de rede do mesmo tipo. A suspensão bloqueia validações. Após retoma, o gestor tem de verificar a rota novamente.

Cada `begin_validation` fecha a autorização anterior e emite um identificador descartável. Apenas a conclusão mais recente da mesma instância pode ativar a porta local. O gestor de confiança deve verificar o circuito e que a porta pertence ao seu processo antes de fornecer o resultado. Uma falha deve ser reportada como `None`. A política rejeita a porta zero e o marcador fechado da aplicação anterior.

A sonda síncrona de laboratório usa apenas o endereço numérico de loopback para o adaptador. O destino segue no pedido SOCKS5 como nome, conforme as [secções 4 a 6 do RFC 1928](https://www.rfc-editor.org/rfc/rfc1928.html#section-4). O nome passa por um filtro sintático de 56 caracteres base32 minúsculos e sufixo onion. Não há API de resolução DNS ou de ligação direta neste módulo. O canal termina no fim da sonda. Nunca se escreve conteúdo de aplicação nem se retira um pedido da fila. Uma falha de ligação ou negociação fecha a autorização até nova validação.

## M1 · Túnel SOCKS para o transporte

[#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#11](https://github.com/eXsoria/XauXat-Next/issues/11), [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P02, P03 e P05. Implementação própria Rust, sem dependências novas.

1. Depois de o gestor Tor validar o seu próprio listener, chamar `Recovery::prepare_tunnel` com a sessão, o nome onion, a porta de destino e uma duração positiva. `TorGate` também suporta este percurso isoladamente.
2. Executar `Dial::run` uma vez num trabalhador. Só existe ligação TCP a 127.0.0.1 na porta validada. A fila do trabalhador, a abertura local e a negociação SOCKS5 partilham um prazo máximo de 30 segundos, limitado também pelo prazo de reposição em curso. Um pedido expirado antes da execução não abre uma ligação.
3. Entregar o resultado opaco ao mesmo gestor com `finish_tunnel`, incluindo em caso de falha. Depois chamar `poll` e armar o prazo indicado. O `Tunnel` fica reservado ao futuro adaptador TLS interno. A API pública permite apenas consultar a revogação local e descartar o túnel.

Uma resposta CONNECT completa com erro de destino (`02` a `06` do [RFC 1928](https://www.rfc-editor.org/rfc/rfc1928.html#section-6) ou `F0` a `F7` das [extensões Tor](https://spec.torproject.org/socks-extensions.html)) devolve `DestinationFailed`. O gestor deve tratar a falha apenas para esse destino. As outras ligações continuam válidas.

Perda da rota, suspensão, nova validação, falha na negociação ou destruição do gestor encerram os sockets da geração anterior, mesmo durante o diálogo SOCKS. A abertura TCP local pode terminar depois da revogação. Nesse caso o trabalhador recusa a negociação antes de enviar o destino. A revogação não retira bytes já aceites pelo sistema. O gestor deve continuar a sinalizar alterações de listener e de rede do mesmo tipo. Uma resposta antiga não reativa o túnel nem invalida a nova geração.

Executar `cargo test --frozen -p xauxat-transport --lib tunnel`. Os testes de integração locais usam apenas um servidor SOCKS sintético em loopback, sem consultas DNS. Verificam a negociação, a continuidade da ligação, falhas, prazo, cancelamento e recusa após revogação. Faltam o gestor Tor em dispositivo, TLS com identidade verificada, relay intermediário SMP e provas de tráfego em aparelho. O destino passa apenas pela validação de formato onion da sonda.

## M1 · Recuperação de subscrições

[Issue 16](https://github.com/eXsoria/XauXat-Next/issues/16) · P02 e P05. Implementação própria em Rust, sem dependências novas.

Um gestor por processo serializa os eventos em `recovery::Recovery`. Após cada evento ou conclusão, chama `poll` com o instante monotónico atual, executa o trabalho devolvido e arma um temporizador para `deadline`, se existir. Uma validação bem-sucedida solicita a reposição das subscrições mesmo com a fila de saída vazia. O gestor só chama `subscribed` depois de confirmar todas. A recuperação nunca inicia envios.

O gestor cancela os trabalhadores e fecha os canais ao suspender, mudar de rede ou perder a rota. Usa `reset` para uma mudança efetiva de rede do mesmo tipo ou do listener. Um trabalhador comunica falhas com a sua própria sessão. Cada validação e reposição tem 30 segundos. A espera após falha cresce de 1 até 32 segundos. Avisos Wi-Fi repetidos preservam os prazos e as sessões saudáveis. Estes valores são provisórios.

Executar `cargo test --frozen -p xauxat-transport --test recovery`. Os testes usam tempo simulado e uma sonda em memória. Cobrem 100 avisos repetidos com o mesmo pedido, transições Wi-Fi e dados móveis, portas novas, suspensão, callbacks tardios, falhas e retoma sem envio. Falta integrar os eventos de iOS, verificar subscrições SMP reais (#11) e reconciliar entregas (#14).

## Evidência reproduzível

Na raiz do workspace executar `cargo test --frozen -p xauxat-transport --test tor`. O ensaio usa uma implementação de leitura e escrita em memória, sem sockets de sistema nem operadores externos. Os nomes, portas e pedidos são sintéticos.

| Cenário | Resultado em Windows x64, Rust 1.100.1 |
|---|---|
| Arranque sem rede, validação pendente, recusada ou porta inválida | Nenhuma chamada ao adaptador para SMP, XFTP ou NTF |
| Perda de circuito e substituição da porta | Autorizações antigas ou de outro processo rejeitadas. A sonda seguinte utiliza apenas a nova porta |
| Wi-Fi, rede móvel, suspensão, regresso a Wi-Fi e retoma | Os três serviços aguardam validação nova. Eventos repetidos da mesma rede conservam a rota |
| Nomes fora do formato esperado ou porta de destino zero | Recusa antes de qualquer pedido ao adaptador |
| Falha local, erro do proxy ou resposta incompleta | Erro genérico, revogação da rota para os três serviços, sem repetição direta |
| Recusa válida de um destino | Falha isolada, restantes túneis mantidos sem nova validação |

## Limites

O adaptador é uma fronteira de confiança. A sonda simula o diálogo SOCKS e descarta a ligação. A validação de identidade de servidores, a administração real de circuitos, a política de relay SMP da [issue 55](https://github.com/eXsoria/XauXat-Next/issues/55) e a instrumentação em aparelhos físicos ficam por executar. Um adaptador real deve limitar a duração da operação, executar fora da interface e impedir que trabalho em voo prossiga após uma invalidação. Será preciso medir o tráfego das aplicações e extensões em dispositivo para provar o comportamento real.
