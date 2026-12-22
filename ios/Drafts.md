# Rascunhos privados em conversas individuais

[#18](https://github.com/eXsoria/XauXat-Next/issues/18) · P04 e P05 · R036

O compositor guarda o texto e uma eventual recusa por resolver na pasta privada de cada conversa. Usa AES-GCM do CryptoKit com uma chave própria derivada por HKDF-SHA256 da chave local do histórico, com separação por identidade e finalidade. A pasta tem proteção completa e fica fora dos backups. Nenhum rascunho é enviado pela rede.

A gravação automática ocorre após 300 ms sem alterações. Ao trancar, a aplicação tenta gravar as últimas alterações e descarta os dados da sessão em memória. Antes de entregar um envio ao motor, tem de substituir a cópia persistida pela escrita seguinte. Se falhar, mantém o texto e avisa. Só uma recusa conhecida na sessão atual ou o cancelamento anterior à entrega ao motor recupera a mensagem. Perante um resultado incerto, consultar o histórico ao reabrir.

Uma saída abrupta pode perder a escrita ainda por guardar. O ficheiro cifrado tem um limite de 512 KiB. Um erro de leitura gera aviso e permite abrir o histórico. Escrever de novo substitui o ficheiro danificado.

## Verificação

Executar [ConversationDraftTests](HistoryTests/ConversationDraftTests.swift) e [ConversationInputTests](HistoryTests/ConversationInputTests.swift) no esquema XauXatNext. Em dois contactos de teste, escrever textos diferentes, alternar entre conversas, trancar imediatamente e desbloquear. Confirmar cada texto depois de reiniciar. Enviar, escrever logo outra mensagem e verificar que só a segunda volta ao reabrir. Repetir com uma mensagem demasiado longa e testar as opções de juntar e descartar o texto recusado. A verificação da classe de proteção do ficheiro exige um iPhone físico.
