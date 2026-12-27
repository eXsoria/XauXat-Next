# Transferir uma conta entre duas instalações do XauXat Next

> **Estado: retirado da interface.** O XauXat original não tem transferência de conta entre iPhones, por isso o Next deixou de a oferecer: não há botão no primeiro ecrã nem linha em Definições. Mantêm-se o motor de cópia cifrada, os respetivos testes e dois percursos de recuperação para instalações que já tinham iniciado uma transferência: **Retomar transferência** no destino interrompido e voltar a guardar a cópia na origem já desativada. O texto abaixo descreve o fluxo anterior e fica apenas como referência técnica do motor.

Este fluxo move uma conta principal para um iPhone sem conta Next. A transferência é definitiva. Mantém as duas instalações até confirmares que as tuas conversas abriram no novo iPhone. Esta versão aceita apenas ficheiros produzidos pelo Next para esse destino. Não importa a base de dados da 0.0.1.

1. No novo iPhone, escolhe **Transferir de outro iPhone** no primeiro ecrã. Mantém o código em segredo. Não o envies por mensagens nem guardes imagens dele.
2. No antigo, abre **Definições → Transferir para outro iPhone**. Lê o QR do teu novo iPhone ou digita os cinco grupos. Compara os últimos oito caracteres e confirma com o PIN principal. Se tiveres identidades protegidas, torna-as visíveis primeiro. Desliga as notificações e a partilha de outras apps nas identidades a transferir.
3. Depois de confirmar, espera até aparecer **Cópia cifrada pronta**. Guarda o ficheiro em Ficheiros e leva-o para o novo iPhone. Podes usar uma unidade externa. A app não envia a cópia automaticamente. O destino escolhido em Ficheiros pode usar um fornecedor de armazenamento na nuvem.
4. No novo iPhone, toca em **Escolher cópia cifrada**, seleciona o ficheiro e introduz o PIN da conta principal. Depois do restauro, desbloqueia a conta e confirma os termos dos operadores antes de voltar a usar a rede.

## Se a operação for interrompida

Antes de concluir a preparação, uma falha de leitura, falta de espaço ou cancelamento mantém a origem ativa. Quando o ficheiro está pronto e o estado foi gravado, o perfil principal fica desativado na origem. Os seus dados permanecem no dispositivo. O PIN principal permite voltar a guardar exatamente a mesma cópia. O disfarce continua a funcionar só na origem. Se estiver em pausa, reativa-o antes da transferência.

Se a entrega falhar, volta a guardar a cópia no iPhone antigo. Se interromperes a instalação depois de começar a escrever os dados, o novo iPhone oferece **Retomar transferência**. A retoma aceita apenas a cópia preparada para esse destino, preserva os registos já instalados e recusa conflitos. Até à conclusão, a conta não fica disponível para enviar mensagens.

O código gerado pelo destino fica no Porta-chaves desse dispositivo até ao restauro. Perder o novo iPhone ou o respetivo código antes do restauro pode tornar a conta inacessível. A desativação da origem não é reversível nesta versão. Não partilhes o código e o ficheiro com terceiros.

## Limites do protótipo

O conjunto de dados admite até 64 MiB e 4096 registos e ficheiros combinados. O processo precisa ainda de espaço para o ficheiro cifrado, os dados restaurados e os ficheiros temporários. O destino recusa dados preexistentes. Registos antigos de bloqueios ou tentativas sem indicação de proprietário podem impedir a transferência se existir um disfarce.

O inventário abrange as identidades visíveis, os históricos atuais, grupos, cofres, ficheiros já guardados, fotografias dos perfis, expressões, rascunhos e preferências locais das conversas. A transferência preserva os PINs dos cofres e das conversas. A app volta a pedir as permissões e os termos aplicáveis. Configura de novo a biometria, os servidores personalizados de chamadas, a partilha de outras apps e as notificações. Os dados de notificações da instalação e as filas de partilha da extensão ficam no dispositivo de origem.

O ficheiro usa AES-GCM do CryptoKit e a derivação de chave já usada para as identidades do Next. O controlo de digitação do código permite detetar erros de transcrição. A origem fecha as sessões e verifica o ficheiro antes de mudar de estado no Porta-chaves. O destino verifica a integridade, o PIN, os limites e a associação dos registos a cada identidade antes de gravar o perfil. Estes controlos dependem de instalações íntegras. O serviço de mensagens não mantém um registo central da transferência.
