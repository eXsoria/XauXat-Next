# XauXat 2.0 para duas pessoas

O percurso **Conversa por convite** depende da ABI v3 do motor Rust e do gestor Tor embebido. Usa uma pasta própria em `Application Support/XauPaired`, uma identidade aleatória e um serviço Keychain separados da demonstração e do histórico local. O nome visível vem do contacto e não prova a sua identidade. Usar apenas texto de ensaio. Há uma conversa ativa por instalação.

## Antes de ligar

O acesso exige os dois recursos de distribuição revistos no bundle da app. A ausência ou incompatibilidade dos documentos impede o arranque do Tor. O ecrã apresenta links antes da aceitação dos termos e no menu da conversa.

- `XauOperators.json` segue o formato da [ABI v3](../crates/api/DIRECT.md) e inclui `enabled` e `routers`. São necessários dois ou mais servidores onion distintos com impressões digitais diferentes. O motor valida a configuração e escolhe o relay.
- `XauAccess.json` contém quatro strings. `terms` aponta para [os termos da rede](https://simplex.chat/privacy/). `source` é o endereço HTTPS das fontes correspondentes à build, acessível aos testers. `version` e `build` correspondem exatamente a `CFBundleShortVersionString` e `CFBundleVersion`. A validação local de formato e versão não verifica a licença, a disponibilidade das fontes, os operadores ou os termos em vigor. Ver [critérios de entrega](../docs/ENTREGA.md).

Estes ficheiros não são fornecidos por convites, utilizadores ou respostas de rede. Não incluir credenciais administrativas. A utilização de operadores depende de validação prévia. Esta alteração não ativa servidores no bundle.

## Ensaio autorizado

1. Abrir **Conversa por convite** em dois iPhones com a mesma build, consultar termos e código e aceitar a ligação. Aguardar o Tor. Manter a conversa aberta em ambos.
2. Criar um convite num dos iPhones. Copiar o link e partilhá-lo por um canal privado. A cópia no iPhone expira ao fim de cinco minutos. O link não é automaticamente invalidado por essa expiração.
3. No segundo iPhone, colar o link, escrever o nome e pedir para entrar. No primeiro, confirmar a pessoa por outro canal antes de aceitar o pedido e escolher o nome.
4. Trocar textos distintivos nos dois sentidos. Conferir os recibos. A aceitação pelo servidor é diferente de entrega ao contacto.
5. Colocar um iPhone em segundo plano, enviar uma mensagem no outro e reabrir a conversa. Confirmar a recuperação sem duplicação e o recibo no remetente. Repetir com troca de Wi-Fi para dados móveis. Confirmar que a demonstração e o histórico local permanecem isolados.

O ciclo de receção usa uma fila de execução independente do envio e do histórico. A perda de Tor revoga a rota. A app descarta chaves em uso, textos em memória da vista e o handle ao bloquear. Reabrir exige primeiro plano e dados protegidos disponíveis. Não há receção em segundo plano nem notificações neste percurso. Uma operação de resultado incerto exige reabrir e conferir o histórico antes de repetir. Para abandonar um convite pendente usar o menu e confirmar a mudança de identidade. Esta ação local não elimina filas no servidor.
