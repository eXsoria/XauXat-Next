# M2 · Permissões em grupos privados

[P06 · #20](https://github.com/eXsoria/XauXat-Next/issues/20). A [lista de membros](../domain/src/group.rs) e o [leitor de eventos](src/chat/group.rs) tratam o grupo P2P normal depois de a adesão ser aceite. A [camada persistente](src/chat/group/durable.rs) guarda o estado local de cada adesão num ficheiro cifrado. Os testes usam eventos de chat entre sessões Rust, sem enviar dados a um operador.

## Regras aplicadas

| Ação | Condição |
| --- | --- |
| Publicar e editar | O mínimo é `author`. Se `membersCanSend` for `false`, até um moderador precisa de ser promovido a `admin`. Um observador continua a poder ler. |
| Iniciar contacto em privado | Exige `directMessages.enable` igual a `on`, o papel configurado e pelo menos `author`. A ligação entre os dois membros tem de estar estabelecida. Esta regra só se aplica ao convite. Uma conversa direta já independente continua fora do grupo. |
| Alterar um papel | Quem comanda no próprio cliente precisa de ser pelo menos `admin` e alcançar o maior dos papéis anterior e novo. Na receção, a 370 admite também um moderador quando ambos os papéis são até `member`. |
| Anunciar e remover | O convite exige o papel de admissão, por omissão `admin`, e pelo menos o papel concedido. A remoção exige `admin` e alcançar o papel do membro alvo. Uma saída ou remoção impede que o mesmo identificador volte a participar. |
| Alterar as preferências ou apagar o grupo | Só o proprietário. Neste leitor, também um perfil completo exige proprietário. Falta a exceção da 370 para administradores alterarem exclusivamente o papel de convite, que pressupõe comparar o perfil integral. |
| Reencaminhar | O intermediário tem de ser administrador ou proprietário e ter convidado o autor ou o destinatário. A autoria original determina o direito a publicar, editar ou gerir o grupo. Um convite privado nunca é reencaminhado. |

Um perfil anterior à opção de escrita permite publicar a partir de `author` e desativa convites privados por omissão. Um novo perfil substitui as preferências. Um papel desconhecido passa a ter zero privilégios de escrita e gestão. A receção distingue o membro anunciado, a quem já se pode atribuir um reencaminhamento válido, do membro cuja ligação já foi verificada. Uma falha de rede conserva a associação ao grupo.

## Integração no agente

1. Criar uma `durable::Thread` por adesão autenticada e reabri-la com o mesmo ambiente, perfil, grupo e membro local. O agente deve verificar a origem e a ordem antes de entregar um corpo. Obter o identificador do membro da ligação já associada ao grupo. Num reencaminhamento, entregar o corpo interno e os dois identificadores verificados. O nome visível nunca identifica o autor.
2. Na sessão em memória, `compose` e `edit` preparam o texto e `PendingText::for_peer` volta a conferir os dois membros e a autorização ao escoar a fila, inclusive após um período sem rede. Para editar, a camada de histórico ainda precisa de localizar o original pelo grupo, autor e identificador e verificar o prazo. Só depois de `Group::forward` aceitar a origem e o destino pode o agente reencaminhar uma publicação.
3. `Thread::set_role` guarda uma intenção com o papel anterior e o corpo `x.grp.mem.role`. O papel anterior continua a determinar as permissões. Após reinício, `pending_role` recupera o mesmo evento. O agente deve conferir cada ligação, cifrar por destinatário e preparar a operação em todas as filas necessárias. Só depois chama `role_staged` com o corpo original. Esta operação volta a validar a autoridade e grava em conjunto o novo papel e a remoção da intenção. Apenas depois do sucesso pode o agente libertar os envios. Os corpos devolvidos são dados em claro. Devem passar pela sessão autenticada e cifrada e pela rota Tor antes de qualquer troca SMP.
4. `receive_authenticated` interpreta texto e edição simples, `x.grp.info`, `x.grp.prefs`, `x.grp.mem.new`, `x.grp.mem.role`, `x.grp.mem.del`, `x.grp.leave`, `x.grp.del` e `x.grp.direct.inv` sem mensagem anexa. Um pedido de remoção com `messages` sinaliza a intenção para posterior verificação dos direitos de moderação. Nenhuma mensagem é eliminada por este módulo.
5. Só um resultado `Ok` de `Thread::receive_authenticated` permite confirmar a receção ao transporte. `Committed::Accepted` inclui as repetições. `Committed::Refused` grava apenas a chave do evento recusado por falta de permissão. Qualquer erro impede o ACK. A sessão em memória por si só nunca confirma a gravação.

## Ficheiro e recuperação

O [adaptador](src/chat/group/durable/storage.rs) reutiliza `FileCheckpoint`, `HistoryCipher` e `Ledger`. Usa a chave de armazenamento do ambiente e uma pasta privada, exclusiva e excluída das cópias de segurança. A autenticação inclui um prefixo próprio para grupos e os identificadores de ambiente, perfil, grupo e membro local. A aplicação deve fechar a sessão ao bloquear. Uma leitura falhada mantém o ficheiro existente e exige recuperar a chave ou o âmbito correto.

O [formato XGR2](src/chat/group/durable/format.rs) guarda a árvore de convites, as saídas, os papéis, a política, as chaves processadas, a intenção de mudar um papel e as ações a decidir. A mesma transação inclui os textos recebidos e o par de autor e identificador de cada linha. Dois autores podem publicar com o mesmo `msgId`. Antes de publicar e ao reabrir, a leitura verifica a estrutura, os limites e a correspondência entre linhas e autores. Os ficheiros experimentais XGR1 são recusados porque omitiam o papel anterior e podiam conter uma promoção já invalidada.

Se o autor perder autoridade ou chegar uma nova atribuição legítima para o mesmo membro, a intenção é descartada sem modificar o papel efetivo. Isto também se aplica quando a nova atribuição confirma o papel anterior. Uma confirmação atrasada da intenção devolve `Failure::Stale`. Se a preparação da escrita de `role_staged` falhar, o agente pode recuperar a intenção e repetir com o mesmo corpo. A chamada `Session::set_role` continua reservada ao processamento em memória que já se encontra dentro de uma transação do agente.

Se a escrita falhar antes da substituição, a próxima tentativa parte da última versão gravada. Com `Failure::Indeterminate`, fechar o escritor e reabrir antes de repetir. Uma saída, remoção, eliminação ou perda de autoridade do intermediário pode encerrar o percurso antes do ACK. Nesse caso, o ficheiro conserva até 4096 marcadores para reconhecer a repetição exata do mesmo corpo pela mesma origem autenticada. A cifra do ficheiro por si só não deteta a reposição externa de uma cópia antiga válida.

`deferred` recupera convites privados, pedidos de edição e pedidos de moderação ainda por tratar. Verificar os prazos, o autor do original, as permissões de moderação e as regras de contactos no respetivo fluxo. Só chamar `resolved` após guardar a decisão de forma idempotente. Um convite privado guardado não estabelece um contacto. Um pedido de remoção com `messages` não apaga o histórico.

## Repetições e recusas

A [receção da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L1064-L1075) regista a chegada antes da [verificação de permissões](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L3909-L3914). No Next, depois de validar a origem, o percurso e o conteúdo, cada sessão guarda o par de autor original e `msgId` para eventos aceites ou recusados por falta de permissão. Quando um anúncio antigo omite o `msgId`, usamos o autor e o identificador do membro anunciado numa chave distinta. Um corpo malformado, um intermediário indevido ou um convite privado reencaminhado deixam a chave disponível para uma entrega válida.

Se um moderador tentar remover um membro e for promovido depois, a cópia que chegar pelo proprietário devolve `Received::Repeated` e o membro mantém o acesso. O novo administrador pode emitir um novo pedido com outro identificador. O mesmo vale para publicações, edições e convites privados. Uma ação ainda em fila que nunca chegou ao destinatário será avaliada na primeira entrega.

## Limites e verificação

Os limites provisórios são 4096 membros por sessão, incluindo membros anteriores, 16 384 pares de autor e evento, 256 textos recebidos até 512 KiB no total, oito ações a decidir e uma alteração local de papel em espera. O estado do grupo tem uma reserva de 1 MiB adicional ao limite do histórico. A saturação recusa a operação sem apagar registos. O leitor exige `msgId` para as alterações, exceto o primeiro anúncio que pode omiti-lo.

Faltam integrar na transação as sessões de transporte e as filas por destinatário, ligar ao iOS e testar a troca real via Tor. Continuam pendentes a ordenação de origens diferentes, a admissão e aprovação, as apresentações, membros desconhecidos no histórico, bloqueios, perfis completos, lotes, suporte, canais e cofres. Não entregar a esta sessão dados de um grupo de empresa, canal ou cofre. O leitor recusa perfis com `publicGroup` ou `sharedVault` ativo e eventos com âmbito de suporte.

```sh
cargo test --frozen -p xauxat-domain --test group
cargo test --frozen -p xauxat-api --test group
cargo test --frozen -p xauxat-api --lib chat::group
```

[Os testes de domínio](../domain/tests/group.rs) percorrem os papéis nos dois sentidos e as alterações autorizadas e recusadas. [Os testes da API](tests/group.rs) usam três participantes sintéticos, repetem o cenário [de escrita da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/tests/ChatTests/Groups.hs#L1280-L1302) e o de [observador do laboratório](../../lab/interop/reference_group.py), com troca dos eventos de papel do próprio Next. Cobrem ainda ações em espera, repetição por outro caminho, saída, remoção, separação entre sessões, versões e campos malformados. Os testes da API não demonstram uma troca de rede entre o Next e os clientes de referência.

[Os testes de persistência](tests/group/checkpoint.rs) usam três participantes, ficheiros cifrados reais e falhas na preparação da escrita. [Os testes internos](src/chat/group/durable/tests.rs) simulam a perda da confirmação de escrita antes e depois da publicação e verificam a recusa de estruturas incoerentes após autenticação.

## Proveniência

Implementação própria em Rust com as dependências já fixadas. Para comparar comportamento e formato, consultei a revisão 370 do XauXat 0.0.1, de eXsoria, derivada do SimpleX Chat de simplex.chat, [AGPLv3](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/LICENSE). As referências foram os [papéis](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types/Shared.hs#L19-L60), a [permissão de escrita](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types.hs#L649-L664), os [comandos](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs), a [regra de moderação na receção](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Internal.hs#L1291-L1295), a [receção e o reencaminhamento](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L3881-L3934) e os [campos JSON](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L1450-L1473). O motor não incorpora código, dados de utilizadores ou bibliotecas do cliente antigo.
