# M0 · Admissão de tráfego com Tor

[Issue 6](https://github.com/eXsoria/XauXat-Next/issues/6) · [P02](../../docs/PARIDADE.md)

`TorGate` recebe eventos de um gestor de Tor por processo. Inicia sem rede e sem porta. Uma mudança de tipo de rede invalida a rota. Notificações repetidas do mesmo tipo preservam a rota saudável. O gestor deve chamar `invalidate` em caso de perda do circuito, troca de listener ou mudança de rede do mesmo tipo. A suspensão bloqueia validações. Após retoma, o gestor tem de verificar a rota novamente.

Cada `begin_validation` fecha a autorização anterior e emite um identificador descartável. Apenas a conclusão mais recente da mesma instância pode ativar a porta local. O gestor de confiança deve verificar o circuito e que a porta pertence ao seu processo antes de fornecer o resultado. Uma falha deve ser reportada como `None`. A política rejeita a porta zero e o marcador fechado da aplicação anterior.

A sonda síncrona de laboratório usa apenas o endereço numérico de loopback para o adaptador. O destino segue no pedido SOCKS5 como nome, conforme as [secções 4 a 6 do RFC 1928](https://www.rfc-editor.org/rfc/rfc1928.html#section-4). O nome passa por um filtro sintático de 56 caracteres base32 minúsculos e sufixo onion. Não há API de resolução DNS ou de ligação direta neste módulo. O canal termina no fim da sonda. Nunca se escreve conteúdo de aplicação nem se retira um pedido da fila. Uma falha de ligação ou negociação fecha a autorização até nova validação.

## Evidência reproduzível

Na raiz do workspace executar `cargo test --frozen -p xauxat-transport --test tor`. O ensaio usa uma implementação de leitura e escrita em memória, sem sockets de sistema nem operadores externos. Os nomes, portas e pedidos são sintéticos.

| Cenário | Resultado em Windows x64, Rust 1.100.1 |
|---|---|
| Arranque sem rede, validação pendente, recusada ou porta inválida | Nenhuma chamada ao adaptador para SMP, XFTP ou NTF |
| Perda de circuito e substituição da porta | Autorizações antigas ou de outro processo rejeitadas. A sonda seguinte utiliza apenas a nova porta |
| Wi-Fi, rede móvel, suspensão, regresso a Wi-Fi e retoma | Os três serviços aguardam validação nova. Eventos repetidos da mesma rede conservam a rota |
| Nomes fora do formato esperado ou porta de destino zero | Recusa antes de qualquer pedido ao adaptador |
| Falha local, recusa SOCKS ou resposta incompleta | Erro genérico, revogação da rota para os três serviços, sem repetição direta |

## Limites

O adaptador é uma fronteira de confiança. A sonda simula o diálogo SOCKS e descarta a ligação. A validação de identidade de servidores, a administração real de circuitos, a política de relay SMP da [issue 55](https://github.com/eXsoria/XauXat-Next/issues/55) e a instrumentação em aparelhos físicos ficam por executar. Um adaptador real deve limitar a duração da operação, executar fora da interface e impedir que trabalho em voo prossiga após uma invalidação. Será preciso medir o tráfego das aplicações e extensões em dispositivo para provar o comportamento real.
