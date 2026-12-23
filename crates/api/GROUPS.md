# M2 · Permissões em grupos privados

[P06 · #20](https://github.com/eXsoria/XauXat-Next/issues/20). A [lista de membros](../domain/src/group.rs) e o [leitor de eventos](src/chat/group.rs) tratam o grupo P2P normal depois de a adesão ser aceite. Esta etapa é local, em memória. Os testes usam eventos de chat entre sessões Rust, sem enviar dados a um operador.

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

1. Abrir uma `Session` por grupo, perfil e ambiente, apenas após a aceitação autenticada. O agente deve verificar a origem e a ordem antes de entregar um corpo. Obter o identificador do membro da ligação já associada ao grupo. Num reencaminhamento, entregar o corpo interno e os dois identificadores verificados. O nome visível nunca identifica o autor.
2. `compose` e `edit` preparam o texto e `PendingText::for_peer` volta a conferir os dois membros e a autorização ao escoar a fila, inclusive após um período sem rede. Para editar, a camada de histórico ainda precisa de localizar o original pelo grupo, autor e identificador e verificar o prazo. Só depois de `Group::forward` aceitar a origem e o destino pode o agente reencaminhar uma publicação.
3. `set_role` altera o papel e devolve um único corpo `x.grp.mem.role` para guardar com a mudança. Reutilizar o mesmo evento para todos os destinatários e repetições. Todos os corpos devolvidos são dados em claro. Devem passar pela sessão autenticada e cifrada e pela rota Tor antes de qualquer troca SMP.
4. `receive_authenticated` interpreta texto e edição simples, `x.grp.info`, `x.grp.prefs`, `x.grp.mem.new`, `x.grp.mem.role`, `x.grp.mem.del`, `x.grp.leave`, `x.grp.del` e `x.grp.direct.inv` sem mensagem anexa. Um pedido de remoção com `messages` sinaliza a intenção para posterior verificação dos direitos de moderação. Nenhuma mensagem é eliminada por este módulo.
5. A próxima etapa deve guardar membros, política, identificadores processados, sessão, operações e histórico na mesma transação cifrada antes de confirmar receção. A transação também deve guardar o identificador processado quando `receive_authenticated` devolve `Error::Denied` com `Requires`, `DirectDisabled` ou `UnknownRole`. Uma falha de escrita deve descartar a sessão provisória e impedir a confirmação. A autorização de um convite privado não estabelece o contacto. O fluxo de contactos continua a controlar a aceitação, os bloqueios, a versão e a política dos operadores.

## Repetições e recusas

A [receção da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L1064-L1075) regista a chegada antes da [verificação de permissões](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L3909-L3914). No Next, depois de validar a origem, o percurso e o conteúdo, cada sessão guarda o par de autor original e `msgId` para eventos aceites ou recusados por falta de permissão. Quando um anúncio antigo omite o `msgId`, usamos o autor e o identificador do membro anunciado numa chave distinta. Um corpo malformado, um intermediário indevido ou um convite privado reencaminhado deixam a chave disponível para uma entrega válida.

Se um moderador tentar remover um membro e for promovido depois, a cópia que chegar pelo proprietário devolve `Received::Repeated` e o membro mantém o acesso. O novo administrador pode emitir um novo pedido com outro identificador. O mesmo vale para publicações, edições e convites privados. Uma ação ainda em fila que nunca chegou ao destinatário será avaliada na primeira entrega.

## Limites e verificação

Os limites provisórios são 4096 membros por sessão, incluindo membros anteriores, e 16 384 pares de autor e evento. Uma repetição com a mesma chave não reaplica o evento. O leitor exige `msgId` para as alterações, exceto o primeiro anúncio que pode omiti-lo. A reabertura duradoura, a ordenação de eventos de origens diferentes, a admissão e aprovação pendente, as apresentações entre membros, os membros desconhecidos no histórico, os bloqueios, os perfis completos, os lotes, o suporte, os canais, os cofres, as filas reais e a interface continuam pendentes. Não entregar a esta sessão dados de um grupo de empresa, canal ou cofre. O leitor recusa perfis com `publicGroup` ou `sharedVault` ativo e eventos com âmbito de suporte.

```sh
cargo test --frozen -p xauxat-domain --test group
cargo test --frozen -p xauxat-api --test group
```

[Os testes de domínio](../domain/tests/group.rs) percorrem os papéis nos dois sentidos e as alterações autorizadas e recusadas. [Os testes da API](tests/group.rs) usam três participantes sintéticos, repetem o cenário [de escrita da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/tests/ChatTests/Groups.hs#L1280-L1302) e o de [observador do laboratório](../../lab/interop/reference_group.py), com troca dos eventos de papel do próprio Next. Cobrem ainda ações em espera, repetição por outro caminho, saída, remoção, separação entre sessões, versões e campos malformados. Os testes da API não demonstram uma troca de rede entre o Next e os clientes de referência.

## Proveniência

Implementação própria em Rust com as dependências já fixadas. Para comparar comportamento e formato, consultei a revisão 370 do XauXat 0.0.1, de eXsoria, derivada do SimpleX Chat de simplex.chat, [AGPLv3](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/LICENSE). As referências foram os [papéis](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types/Shared.hs#L19-L60), a [permissão de escrita](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Types.hs#L649-L664), os [comandos](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Commands.hs), a [regra de moderação na receção](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Internal.hs#L1291-L1295), a [receção e o reencaminhamento](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Library/Subscriber.hs#L3881-L3934) e os [campos JSON](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L1450-L1473). O motor não incorpora código, dados de utilizadores ou bibliotecas do cliente antigo.
