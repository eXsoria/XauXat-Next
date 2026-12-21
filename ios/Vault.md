# Cofres no iPhone

Adaptação de 21 de dezembro de 2026 dos percursos de [XauXatHomeView](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/XauXatHomeView.swift#L1289), VaultPINView, AddGroupView e SharedVaultFileAlertToggle da referência 368. Mantêm-se os direitos dos autores do XauXat e SimpleX e a [licença de referência](LICENSE.reference). Rever atribuições em #3.

Usar apenas códigos fictícios e notas de exemplo. A demonstração guarda os dados no perfil em memória, sem autenticação ou proteção de produção. A passagem a segundo plano fecha o cofre. O fim do processo descarta toda a sessão.

| Percurso | Ensaio local |
|---|---|
| R072–073 · #29 | Adicionar cofre, escolher nome e cor, confirmar o código. Cancelar a meio não cria um cofre. Abrir o menu de opções, editar o nome e alterar o código. Trancar e tentar reabrir. Três erros bloqueiam os ensaios durante uma hora na sessão. |
| R074 · #58 | Escolher Selecionar nas opções de um cofre local. Se algum cofre ainda não tiver PIN, abrir primeiro esse cofre e só depois reiniciar a seleção. Confirmar os nomes e autenticar todos os cofres selecionados. Cancelar o último conserva todas as notas. Confirmar limpa conteúdo, ficheiros de exemplo e rascunhos e conserva nomes e códigos. |
| R075 · #30 | Aceitar ou recusar o convite de exemplo no separador Cofre. Criar outro cofre partilhado e gerir os membros enquanto proprietário. A lista exclui contactos trancados, arquivados ou bloqueados. O convite de amostra é independente de um grupo comum. |
| R076 · #30 | Depois de abrir o cofre partilhado, entrar em Cofre partilhado no topo. Ativar alertas, simular receção de ficheiro e abrir a amostra local. Desativar e repetir. A remoção restringe-se à cópia local. |
| R099 · #63 | Abrir Ficheiros no cofre principal, experimentar o limite Free e adicionar amostras até cinco. A sexta é recusada e as notas de texto continuam disponíveis. |

As regressões Swift de Tests/main.swift exercitam a criação interrompida depois de confirmar o PIN, a seleção mista, o cancelamento no último desafio e a revalidação antes de limpar. O XCTest VaultTests cobre a recusa da eliminação antes de configurar o PIN, a configuração inicial do cofre principal, o acesso aos ficheiros e o novo desafio após trancar. Faltam Keychain, Face ID, permissões e persistência reais, ligação a Plus, validação de convites externos, XFTP, alertas do sistema, sincronização de membros e o ensaio de escritas concorrentes no motor. A quota desta branch abrange os ficheiros demonstrativos do próprio cofre.
