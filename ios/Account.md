# Perfil e definições no iPhone

A [build de referência](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views) orienta a apresentação e a ordem destas vistas. [Licença da referência](LICENSE.reference). Em 21 de dezembro de 2026 foram adaptados XauXatHomeView (boas-vindas, nome, PIN, notificações, definições e diagnóstico), Helpers/XauXatAvatarEditor (recorte), UserSettings/SettingsView (Plus incluído) e UserSettings/XauXatSupportView (apoio). A gestão dos exemplos, das caixas por identidade e dos avisos é local.

## Verificação

- R001–003. Tocar em Continuar em privado, escrever um nome fictício, usar o PIN de exemplo 000000 e escolher o modo de notificações. Voltar atrás e repetir. O PIN fica em memória até o processo terminar. Após o primeiro arranque, enviar a aplicação para segundo plano e introduzir o mesmo PIN ao regressar. O atalho Explorar entra diretamente. A demonstração não cria perfis na rede nem aceita condições.
- R004–010. Nas Definições, editar nome e descrição, escolher uma imagem sintética e testar arrastamento, zoom, confirmação e cancelamento. Criar uma identidade em Identidades e mudar para ela. Escrever um texto e regressar à anterior para verificar o isolamento. A mudança de ícone usa a API do iOS e o tema dura durante o processo. Experimentar a proteção de uma identidade quando existir outra visível. Não há acesso a fotos, câmara ou colagem do sistema.
- R011–012. Verificar a ligação desativada e copiar o diagnóstico local. A ação de cópia exclui os nomes, não sincroniza com outros dispositivos e solicita expiração após dois minutos. A verificação termina antes do transporte.
- R089–091. Comparar os avisos periódico e imediato, cancelar, simular recusa e selecionar Desativadas. A aplicação não pede autorização ao iOS nem obtém um token.
- R095–097 e R100. Confirmar Plus incluído, abrir Ajuda e apoio, consultar exemplos de formatação e experimentar o diálogo local. Acesso incluído na build 368 não comprova uma compra. Restauro, expiração e envio ao apoio dependem das integrações futuras.
- R102–105. Mantém-se a ausência de exportação, restauro e emparelhamento remoto no menu XauXat da referência. Não há armazenamento privado persistente nem dados para importar.

O teste AccountTests cobre o primeiro arranque, validação básica, cancelamento de consentimento, entrada sem notificações e passagem do nome às Definições. Permanecem por testar a conservação de estado persistente, validação de rotas e operadores, biometria, perfis protegidos, dispositivos, permissões e integrações reais. O código de apresentação é pt-PT.


## Ambientes de demonstração

Conforme [DECOY_PIN](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/docs/xauxat/DECOY_PIN.md) e [DURESS_PIN](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/docs/xauxat/DURESS_PIN.md) da build 368, ensaiar R070 e R071 com dados sintéticos. Configurar primeiro um PIN da aplicação, depois o alternativo e por fim o de coação. Bloquear entre tentativas. O alternativo deve abrir um ambiente separado, sem os contactos do primeiro. Editar o nome nesse ambiente e regressar ao principal. Ao introduzir o PIN de coação, confirmar que o alternativo passou a principal com o novo nome, o antigo principal deixou de estar disponível e o PIN alternativo abre outro ambiente vazio. Só há estado em memória. Este ensaio não mede proteção de dados, eliminação física nem recuperação após interrupção.
