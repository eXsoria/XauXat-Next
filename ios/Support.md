# Apoio do XauXat

Em Definições → Ajuda e apoio, o utilizador pode abrir a conversa privada de apoio. Denunciar contacto e Denunciar mensagem abrem a mesma explicação. A conversa começa sem citação nem conteúdo pré-preenchido. O apoio recebe o perfil escolhido na ligação e o que a pessoa escrever e enviar. Não há formulário HTTP. Bloquear o contacto é uma ação independente.

## Preparação

O arquivo local assinado aceita a variável opcional `XAUXAT_SUPPORT_CONTACT_B64`, com o valor Base64 do endereço público pessoal definido em `XauXatSupportContactB64` na aplicação 0.0.1. Usa o mesmo contacto do serviço de apoio, sem criar um servidor adicional. Trata-se de uma configuração pública para quem recebe a app. Mantém o valor fora dos argumentos, logs, testes, código-fonte e extensões. Sem o valor, o ecrã indica a indisponibilidade e sugere o TestFlight. A resolução do contacto usa o catálogo de operadores e o Tor, tal como o leitor de convites.

## Voltar ao apoio

Quando o motor aceita o pedido para o endereço exato da app, o Next guarda um marcador local no Porta-chaves associado à identidade dessa conversa. Se o endereço configurado mudar, o marcador anterior deixa de corresponder. Não há correspondência por nome, avatar ou texto recebido. O atalho retoma um pedido pendente ou uma conversa visível, incluindo o estado bloqueado. Conversas trancadas ou arquivadas e perfis diferentes são ignorados. Se o marcador faltar, a conversa continua acessível pela lista e o atalho pode propor uma nova ligação. A app exige autorização antes de enviar o pedido.

## Validação

`SupportContactTests` verifica a identificação pelo endereço da aplicação. Os testes de `PushPackaging` usam um identificador sintético sem o contactar. Para o ensaio entre aparelhos, configura uma conta de ensaio descartável, cancela um pedido e depois conclui outro em incógnito. Confirma que não foi enviada nenhuma mensagem, envia um texto de teste, responde, reabre o atalho e verifica o bloqueio e a perda de rede. Não uses denúncias reais. Os prazos de conservação indicados na 370 devem ser confirmados com o responsável pelo serviço antes de os apresentar nesta versão.
