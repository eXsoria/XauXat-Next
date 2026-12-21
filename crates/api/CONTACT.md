# Convite e conversa individual

P04 e P05. O motor suporta um convite completo com uma fila de mensagens SMP v4, agente v8 e sessão híbrida v3. A aplicação fornece uma lista local de operadores autorizados. São obrigatórios o endereço onion, a porta e a impressão digital correspondentes. Sem resolução de links curtos.

1. Criar uma fila de receção nova e protegida. Usar `Invite::create` e partilhar o link por um canal privado. O link dá acesso ao convite.
2. Quem recebe o link cria a sua fila e usa `Joining::start`. Proteger a fila de destino com SKEY antes de remeter a primeira confirmação por relay. Manter a resposta cifrada enquanto a entrega não estiver confirmada.
3. Quem criou o convite usa `Invite::receive` após autenticar o pacote exterior. Mostrar o nome declarado e pedir aceitação. Depois de proteger a fila de resposta, `Accepted::confirm` cria a segunda confirmação. A outra parte usa `Joining::finish`. O nome por si só não autentica a identidade da pessoa.
4. Cada confirmação é a mensagem 1 na respetiva direção. Guardar a referência de cada texto para conferir os recibos. Gravar em conjunto sessão, histórico e pendentes antes de reconhecer a receção no servidor. Usar cópias de trabalho que se possam descartar perante falhas. Nunca reencriptar um reenvio já preparado.

Os envelopes devolvidos ainda precisam da camada ClientMsg, do transporte e da política Tor. Os testes cobrem dois motores no mesmo processo, em memória. Faltam persistência da sessão, integração com o iOS e interoperabilidade externa.

Referência fixada em [SimpleX Agent](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent.hs#L4420-L4484) e [representação dos envelopes](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs#L896-L966). Implementação em Rust sem incorporar código do cliente oficial.

## Retoma após o emparelhamento

`contact::durable::Thread` guarda uma conversa estabelecida numa pasta exclusiva com uma chave própria do Keychain. O estado da sessão, as referências, o histórico, os identificadores de pacotes processados e os envelopes cifrados pendentes são autenticados e publicados na mesma substituição atómica. O limite do ficheiro reserva 180 000 bytes para os metadados e até oito pacotes pendentes. Se a fila de recibos encher, escoar a saída antes de retomar a receção.

- `enqueue` guarda texto local. `next_packet` prepara uma vez e volta a fornecer os mesmos bytes após reinício. O adaptador SMP aplica a caixa exterior com nonce novo a cada tentativa.
- `accepted` exige o pacote original e o OK correlacionado do destino. Apenas um recibo autenticado para a referência completa indica entrega.
- `receive` permite ACK do servidor apenas em caso de sucesso. Um duplicado já gravado devolve falso. Uma falha de escrita obriga a manter a mensagem no servidor e a reabrir em caso de resultado incerto.

Este formato interno ainda não inclui credenciais das filas nem convites pendentes. Nunca restaurar uma cópia antiga da sessão. Excluir a pasta de backups. Faltam o acesso móvel e os ensaios em rede.
