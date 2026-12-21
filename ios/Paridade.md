# Estado da migração iOS da build 368

O [inventário de referência](../docs/percursos-368.csv) contém 106 percursos iOS. Esta tabela indica como localizar cada superfície e o que falta para repetir o resultado da referência. Uma ação local permite testar a interface com dados de demonstração. A passagem a produção depende dos critérios do issue de cada percurso, de comparação visual e de verificação em aparelho.

| Percursos | Superfície para ensaio | Falta para paridade |
| --- | --- | --- |
| R001–003 | Boas-vindas, nome, PIN e notificações em [Conta](Account.md) | Retoma após fecho, operadores, aceitação e registo real |
| R004–005 | Editor de avatar com amostras e recorte | Câmara, biblioteca e colagem de imagens reais |
| R006–008 | Aspeto, ícone alternativo e Acerca do XauXat | Comparação nos aparelhos e no ecrã inicial |
| R009 | [Rótulos das ações e navegação em 18 idiomas](Localization.md) | Auditoria de traduções e de acessibilidade por idioma |
| R010–013 | Identidades, ligação, cópia do diagnóstico e faixa de estado | Ligar diagnóstico e alertas a resultados reais por perfil |
| R014–015 | Sem ligação durante a demonstração | Tor obrigatório, mudança de rede e recuperação |
| R016–024 | [Convites e detalhes do contacto](People.md), QR e solicitações locais | Leitor da câmara, endereços, códigos e operações do protocolo |
| R025–029 | Seleção em lote, cinco abas, pesquisa e gestos da lista | Rolagem extensa e arbitragem dos gestos em várias versões do iOS |
| R030–032 | [Histórico](Messages.md), favoritos, silêncio, alcunha e fundo | Histórico paginado do motor, persistência de preferências |
| R033–035 | PIN e confirmação no detalhe e na lista, caixas distintas por identidade | Transações do motor, falha e retoma com várias identidades |
| R036–037 | Escrita e leitura locais | Envio pelo Tor, entrega e receção após perda de rede |
| R038–042 | Responder, editar, copiar, selecionar, reagir, reencaminhar e consultar informação | Autores e reações remotas, negociação de eliminação, sincronização |
| R043–047 | Preferências, recibos, retenção, escrita em direto e prévia de domínio | Acordo entre clientes, expiração e prévia por Tor |
| R048 | [Abertura de ligações da sessão após o PIN](Links.md) | Ligações externas reais e retoma após reinício do processo |
| R049–055 | [Grupos](People.md), papéis, convites, permissões, menções e apoio | Sincronização, imposição de permissões e validação por outros clientes |
| R056–058 | [Anexos](Media.md), lotes, legendas e progresso de exemplo | Seleção de ficheiros, transferência XFTP e retoma real |
| R059–060 | [Extensão de partilha](Share) e ensaio de partilha dentro da aplicação | Acesso autorizado e coordenado entre processos, envio e suspensão |
| R061–063 | Uso único, pressão prolongada e código de conteúdo | Proteção real, persistência das tentativas e política do destinatário |
| R064–069 | [Privacidade](XauXatNext/Privacy), Arquivar, Trancar, perfis protegidos e máscara no seletor | Keychain, biometria, snapshots do sistema em hardware e retoma persistente |
| R070–071 | [Ambientes separados e troca por coação](Account.md) em memória | Separação de armazenamento, recuperação após interrupção e validação física |
| R072–076 | [Cofres](Vault.md), desafio individual ou em lote, convites e alertas | Ficheiros, permissões entre utilizadores, alertas reais e sincronização |
| R077–083 | [Voz, sons e autocolantes](Media.md) com amostras | Permissões, gravação, transformação de voz, biblioteca e sessão de áudio |
| R084–088 | Chamada de áudio local e controlos de rota e máscara | CallKit, sinalização, relay, áudio, expiração e emparelhamento em aparelho |
| R089–091 | Escolha de notificações e diálogo de consentimento | Permissões, inscrição e modos de entrega reais |
| R092–094 | Sem receção de sistema | Extensão de notificações, VPS, APNs e abertura após autenticação |
| R095–099 | Plus incluído, capacidade de grupo e quota de exemplo nos cofres | StoreKit, restauro, expiração, limites por plano e concorrência |
| R100–101 | Apoio e motivos de denúncia | Contacto e envio reais |
| R102–105 | Menus de exportação, restauro e ligação remota ausentes, como na referência XauXat | Verificar política de cópias de segurança e revogação no motor |
| R106 | O workflow compila e inspeciona a extensão de partilha | Assinatura para aparelho e validação das extensões de produção |

## Critérios de comparação

1. Abrir a build 368 e a branch de integração no mesmo modelo, versão de sistema, idioma, tamanho de texto e tema. Usar dados sintéticos equivalentes.
2. Comparar hierarquia, tipografia, espaçamento, áreas de toque, animações, gestos, navegação de regresso e resposta à suspensão. Repetir com VoiceOver e movimento reduzido.
3. Guardar as capturas dos dois lados com o identificador do percurso e o commit. Os [testes XCTest](XauXatNextUITests) registam apenas o lado Next.
4. Verificar a barra flutuante antes de iOS 26, a barra nativa atual e as permissões no aparelho. Registar separadamente os casos sem motor, sem equipamento e os defeitos observados.
