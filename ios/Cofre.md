# Cofres pessoais no iPhone

Percurso de P10 e [#29](https://github.com/eXsoria/XauXat-Next/issues/29). O primeiro toque em **Cofre** abre a escolha de proteção. Para configurar um PIN independente, confirmar o PIN atual da aplicação e introduzir duas vezes outro PIN de seis dígitos. Se o esquecer, não existe recuperação. Em alternativa, escolher o PIN da aplicação.

1. Criar uma nota de teste. Manter o dedo na nota para editar ou selecionar várias notas. Fechar, reabrir e confirmar o texto.
2. Em **Adicionar cofre**, configurar a proteção, dar um nome e escolher uma cor. O cofre só é criado depois da confirmação do PIN. Fechar o editor a seguir mantém o nome predefinido.
3. Alterar o PIN de um cofre com proteção própria a partir do menu de opções. Confirmar o PIN antigo, o da aplicação e o novo. Verificar que a outra pasta continua a exigir a credencial inicial.
4. Apagar notas selecionadas. Abrir a lista de aplicações recentes, voltar e confirmar que o cofre está fechado e não há prévias. Repetir depois de reiniciar.

## Persistência e limites

Cada perfil tem no porta-chaves do dispositivo os nomes, as cores e as chaves de cada cofre protegidas pelo PIN. As tentativas de PIN próprio usam o mesmo mecanismo de espera do Next, com contador separado por cofre. A opção de usar o PIN da aplicação partilha o contador de autenticação do perfil. Mudar o PIN próprio substitui a proteção da chave. O conteúdo das notas permanece cifrado.

O documento de cada cofre fica em Application Support com proteção completa do iOS, excluído de cópias de segurança. A escrita substitui o documento de forma atómica depois de confirmar a versão, o perfil e a sessão. O protótipo aceita até 64 KiB de texto por nota e um documento cifrado de 16 MiB por cofre. Rascunhos só existem enquanto a vista estiver aberta.

A [configuração da revisão 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/AppGroup.swift#L17) inclui Plus na aplicação. Nesta fase a política local também permite cofres adicionais. O modo Free está coberto nos testes do modelo e restringe apenas a criação de cofres adicionais. Faltam o estado real da subscrição, bloqueio exclusivo por Face ID, anexos, seleção de cofres completos, alertas e cofres partilhados.

Os testes de modelo estão em [VaultNotesTests.swift](HistoryTests/VaultNotesTests.swift). O teste de persistência usa um perfil descartável no alvo iOS com porta-chaves e ficheiros reais. O ensaio de navegação cancela o pedido de proteção sem criar dados. Validar o bloqueio em equipamento físico.
