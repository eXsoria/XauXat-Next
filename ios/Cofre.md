# Cofres no iPhone

## Cofres pessoais

Percurso de P10 e [#29](https://github.com/eXsoria/XauXat-Next/issues/29). O primeiro toque em **Cofre** abre a escolha de proteção. Para configurar um PIN independente, confirmar o PIN atual da aplicação e introduzir duas vezes outro PIN de seis dígitos. Se o esquecer, não existe recuperação. Em alternativa, escolher o PIN da aplicação.

1. Criar uma nota de teste. Manter o dedo na nota para editar ou selecionar várias notas. Fechar, reabrir e confirmar o texto.
2. Em **Adicionar cofre**, configurar a proteção, dar um nome e escolher uma cor. O cofre só é criado depois da confirmação do PIN. Fechar o editor a seguir mantém o nome predefinido.
3. Alterar o PIN de um cofre com proteção própria a partir do menu de opções. Confirmar o PIN antigo, o da aplicação e o novo. Verificar que a outra pasta continua a exigir a credencial inicial.
4. Apagar notas selecionadas. Abrir a lista de aplicações recentes, voltar e confirmar que o cofre está fechado e não há prévias. Repetir depois de reiniciar.
5. Manter premido um cofre pessoal configurado e escolher **Selecionar mais**. Marcar dois cofres, ler os nomes na confirmação e validar o PIN de cada um. Cancelar durante o segundo pedido preserva ambos. A operação apaga o conteúdo e mantém os cofres e os respetivos bloqueios. Se uma escrita falhar ou a pessoa parar a operação entre cofres, só ficam selecionados os que faltam limpar. Para repetir é preciso voltar a confirmar os PINs. Os cofres partilhados ficam fora desta seleção.

Em **Definições → Privacidade e segurança → Bloqueio da aplicação → Bloqueio do cofre**, escolher o cofre pessoal e confirmar a proteção atual. É possível ligar o cofre ao PIN da aplicação, passar para um PIN próprio ou alterar esse PIN. O primeiro cofre pode ser configurado aqui. Com dois ou mais cofres a gestão é sempre individual. A alteração substitui apenas a proteção da chave do cofre escolhido, sem abrir a cronologia nem reescrever as notas ou os anexos. Os cofres partilhados têm proteção própria no separador **Cofre**.

## Persistência e limites

Cada perfil tem no porta-chaves do dispositivo os nomes, as cores e as chaves de cada cofre protegidas pelo PIN. As tentativas de PIN próprio usam o mesmo mecanismo de espera do Next, com contador separado por cofre. A opção de usar o PIN da aplicação partilha o contador de autenticação do perfil. Mudar o PIN próprio substitui a proteção da chave. O conteúdo das notas permanece cifrado.

O documento de cada cofre fica em Application Support com proteção completa do iOS, excluído de cópias de segurança. A escrita substitui o documento de forma atómica depois de confirmar a versão, o perfil e a sessão. O protótipo aceita até 64 KiB de texto por nota e um documento cifrado de 16 MiB por cofre. Rascunhos só existem enquanto a vista estiver aberta.

A [configuração da revisão 370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/SimpleXChat/AppGroup.swift#L17) inclui Plus na aplicação. A beta do Next também inclui o acesso Plus. O modo Free está coberto nos testes do modelo e restringe a criação de cofres adicionais e a adição de ficheiros. O bloqueio exclusivo por Face ID e os alertas continuam indisponíveis.

Os testes de modelo estão em [VaultNotesTests.swift](HistoryTests/VaultNotesTests.swift). O teste de persistência usa um perfil descartável no alvo iOS com porta-chaves e ficheiros reais. O ensaio de navegação cancela o pedido de proteção sem criar dados. Validar o bloqueio em equipamento físico.

## Cofres partilhados

O percurso de [#30](https://github.com/eXsoria/XauXat-Next/issues/30) usa o mesmo catálogo autenticado e a mesma ligação Tor dos grupos. Os comandos e as filas de cada cofre usam o prefixo **vault_**. O separador **Cofre** mostra os nomes e os convites. As notas, os membros e as ações de gestão só ficam disponíveis após confirmar o PIN da aplicação ou configurar o PIN próprio deste cofre neste dispositivo. Este PIN controla o acesso à interface. O catálogo cifrado da conta continua a receber alterações enquanto o perfil está aberto.

1. Em **Cofre → Criar cofre partilhado**, dar um nome, confirmar a criação e escolher a proteção. Convidar um contacto ativo em **Membros do cofre**.
2. No segundo dispositivo, receber o convite com o separador fechado. Abrir **Cofre**, confirmar o nome do perfil e aceitar ou recusar. Um convite já aprovado que tenha sido interrompido permite retomar a adesão.
3. Abrir o cofre em cada dispositivo e trocar notas. Fechar, reabrir e confirmar o pedido do PIN. A lista de grupos e as conversas diretas ficam sem prévias destas notas.
4. No dispositivo do proprietário, remover um membro ou encerrar o cofre. Um membro pode sair. A remoção interrompe a partilha futura e preserva as cópias que os participantes já receberam.

Este percurso inclui notas de texto de até 12 000 bytes e anexos comuns até 8 MiB em instalações com XFTP configurado. Depois do PIN, tocar em **+**, selecionar uma fotografia, vídeo ou documento e confirmar o cofre e a legenda antes do envio. O destinatário toca no anexo para o obter. Fechar o cofre interrompe a transferência em curso. Ao reabrir, a apresentação pede uma nova autorização.

A edição e a eliminação de notas partilhadas continuam desativadas. O [teste do modelo](HistoryTests/SharedVaultTests.swift) cobre separação das filas, consentimento e limites das notas.
