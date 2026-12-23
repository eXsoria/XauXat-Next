# Sessão local e histórico · P01, P04, P05 e P17

## ABI v2 · Texto e histórico no dispositivo

[#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#10](https://github.com/eXsoria/XauXat-Next/issues/10) e [#18](https://github.com/eXsoria/XauXat-Next/issues/18). Implementação própria sem novas dependências. Importar [XauChat.h](XauChat.h) e executar as chamadas numa fila de trabalho. O registo do processo serializa as operações de ficheiro e aceita até 16 históricos abertos. Os identificadores de sessão são transitórios. Nunca os persistir.

1. Preparar um diretório privado por conversa, com proteção e exclusão de backups. Obter do Keychain a chave de armazenamento do ambiente. A aplicação é responsável pelos seus próprios buffers de chave e de texto. O Rust não retém os ponteiros recebidos.
2. Abrir com `xau_v2_open`, indicando explicitamente criação ou reabertura. Usar sempre o mesmo âmbito de 48 bytes (ambiente, perfil e conversa). Uma falha de abertura nunca justifica criar automaticamente uma nova chave ou substituir o ficheiro.
3. Enfileirar com `xau_v2_enqueue`. O sucesso indica gravação local em estado pendente. Usar `xau_v2_count` e `xau_v2_read` para obter o histórico por ordem de gravação. Distinguir a direção e o identificador ao identificar as linhas. Não registar texto, caminhos ou identificadores.
4. Fechar com `xau_v2_close` ao trancar, trocar de ambiente ou terminar. Limpar os dados visíveis e os buffers da aplicação. Perante uma gravação de resultado indeterminado, fechar e reabrir para reconciliar o estado antes de decidir o próximo passo.

Executar `cargo test --frozen -p xauxat-api --test abi_history`. O teste usa os símbolos C, ficheiros protegidos com chaves sintéticas, reabertura após falhas, concorrência de escrita e fecho, isolamento entre perfis e limites dos buffers. A ABI v2 não liga à rede nem simula entregas. Faltam validar o ciclo de vida da aplicação em dispositivo, a integração com o Keychain e a comunicação entre clientes.

## ABI v1 · Sondas de laboratório

A primeira fronteira Swift e Kotlin usa a função C `xau_v1` e uma entrada JNI com os mesmos três inteiros de 64 bits. Uma API C pequena permite testar os dois ambientes sem dependências nem geradores no workspace inicial. UniFFI reduz trabalho manual para registos e tipos complexos, mas requer ferramentas e geração de bindings. Reavaliar antes de introduzir texto, anexos ou eventos ricos. Não passar chaves, contactos ou mensagens nesta API.

| Operação | Argumentos após o código | Resultado |
|---|---|---|
| 1 Open | 0, 0 | Identificador positivo, nunca reutilizado no processo |
| 2 Ping | sessão, número positivo único na fila | 0 e um evento disponível |
| 3 Poll | sessão, 0 | Próximo número na fila FIFO ou 0 se estiver vazia |
| 4 Cancel | sessão, número | 0 se retirado antes de ser consumido |
| 5 Close | sessão, 0 | 0 e libertação da fila, incluindo pendentes |

Erros estáveis sem dados de entrada: −1 inválido ou duplicado, −2 sessão encerrada ou inexistente, −3 capacidade, −4 ausente, −5 indisponível. Limites de 64 sessões e 32 eventos por sessão. O registo é local ao processo e protegido por mutex. As chamadas são curtas e não fazem I/O, mas podem aguardar o mutex. Os exemplos usam um executor de fundo e uma tarefa destacada. Só o executável de teste espera pelo resultado. Nenhum ponteiro ou alocação do chamador fica retido.

Executar `cargo test --frozen -p xauxat-api` para testar concorrência, cancelamento e validade dos identificadores. O [workflow](../../.github/workflows/mobile.yml) executa as sondas de Swift e Kotlin no Linux, num simulador iPhone e num emulador Android. Cada sonda lança quatro clientes com 32 ciclos de abertura, rejeição de duplicados, cancelamento, consumo do evento seguinte, fecho e rejeição do identificador anterior. Isto excede a capacidade do registo e deteta fugas de sessões.

Os scripts [iOS](ios.sh) e [Android](android.sh) também instalam as pequenas aplicações de teste em [ui](ui/) nos runners descartáveis. O trabalhador espera pelo evento de um botão na fila principal com uma sessão aberta. Só depois consome o evento nativo e deixa outro pendente. O script muda para outra aplicação ou para o ecrã inicial, verifica o fecho em segundo plano e volta à aplicação para repetir o teste no mesmo processo. Lê apenas marcas fixas no diretório privado da sonda (`ready`, `paused`, `resumed`). Os sinais finais são `swift-session-ui-ok` e `kotlin-session-ui-ok`. Os binários e as assinaturas são efémeros e exclusivos do laboratório.

No Android, o regresso após HOME pode recriar a atividade (`recreated`). A sonda conserva em memória um marcador de instância depois de verificar que o identificador fechado foi rejeitado. Uma segunda passagem exige a recriação da atividade ao limpar a tarefa da sonda. Um processo novo começa sempre por `ready` e falha o teste de retoma.

O teste verifica a execução do evento da interface e a recuperação de lugares no registo. Faltam a medição de latência e de memória em Instruments e Android Studio e a validação em aparelhos físicos. Anotar versão, plataforma e resultado sem identificadores pessoais. Não são necessárias contas ou credenciais de produção.
