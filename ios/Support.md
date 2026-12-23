# Apoio do XauXat

Em Definições → Ajuda e apoio, o utilizador pode abrir a conversa privada de apoio. Denunciar contacto e Denunciar mensagem abrem a mesma explicação. A conversa começa sem citação nem conteúdo pré-preenchido. O apoio recebe o perfil escolhido na ligação e o que a pessoa escrever e enviar. Não há formulário HTTP. Bloquear o contacto é uma ação independente.

## Denúncias nos grupos

Em grupos comuns entre participantes Next, mantém premida uma mensagem de texto recebida e escolhe **Denunciar**. Membros e observadores escolhem um de cinco motivos. O comentário admite até 1024 bytes em UTF-8 e é obrigatório em **Outro motivo**. O editor é separado do rascunho do grupo. Ao confirmar, o motor guarda a denúncia para os moderadores, administradores e proprietários elegíveis. O apoio fica fora desse envio.

Se o autor da mensagem for moderador, administrador ou proprietário, **Denunciar** propõe o apoio em separado. O ecrã abre sem os dados da conversa. Se o papel mudar enquanto o editor estiver aberto, a app fecha o pedido. O comentário não é encaminhado.

Nas opções do grupo, **As minhas denúncias** apresenta os envios da pessoa e o respetivo estado. Para quem modera, **Denúncias dos membros** inclui as denúncias recebidas enquanto autorizado. Puxa a lista para atualizar. A moderação requer a mensagem original visível e sem alterações e pede confirmação antes de comunicar ao grupo a eliminação ou a marcação. **Arquivar denúncia** só muda a lista neste dispositivo. Ao trancar ou mudar de perfil, a app fecha a lista.

Esta versão trabalha com [denúncias entre clientes Next](../crates/api/GROUPS.md). Não inclui denúncias de anexos, cofres nem a negociação v12 exigida pela 370. No motivo **Conteúdo impróprio**, o Next usa `content`, conforme o [protocolo da 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/src/Simplex/Chat/Protocol.hs#L311-L329). O seletor Swift antigo usa `illegal`.

## Preparação

O arquivo local assinado aceita a variável opcional `XAUXAT_SUPPORT_CONTACT_B64`, com o valor Base64 do endereço público pessoal definido em `XauXatSupportContactB64` na aplicação 0.0.1. Usa o mesmo contacto do serviço de apoio, sem criar um servidor adicional. Trata-se de uma configuração pública para quem recebe a app. Mantém o valor fora dos argumentos, logs, testes, código-fonte e extensões. Sem o valor, o ecrã indica a indisponibilidade e sugere o TestFlight. A resolução do contacto usa o catálogo de operadores e o Tor, tal como o leitor de convites.

## Voltar ao apoio

Quando o motor aceita o pedido para o endereço exato da app, o Next guarda um marcador local no Porta-chaves associado à identidade dessa conversa. Se o endereço configurado mudar, o marcador anterior deixa de corresponder. Não há correspondência por nome, avatar ou texto recebido. O atalho retoma um pedido pendente ou uma conversa visível, incluindo o estado bloqueado. Conversas trancadas ou arquivadas e perfis diferentes são ignorados. Se o marcador faltar, a conversa continua acessível pela lista e o atalho pode propor uma nova ligação. A app exige autorização antes de enviar o pedido.

## Validação

`SupportContactTests` verifica a identificação pelo endereço da aplicação. Os testes de `PushPackaging` usam um identificador sintético sem o contactar. Para o ensaio entre aparelhos, configura uma conta de ensaio descartável, cancela um pedido e depois conclui outro em incógnito. Confirma que não foi enviada nenhuma mensagem, envia um texto de teste, responde, reabre o atalho e verifica o bloqueio e a perda de rede. Não uses denúncias reais. Os prazos de conservação indicados na 370 devem ser confirmados com o responsável pelo serviço antes de os apresentar nesta versão.
