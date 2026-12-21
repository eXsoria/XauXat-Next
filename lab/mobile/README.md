# Sessão local de laboratório · P01 e P17

A primeira fronteira Swift e Kotlin usa a função C `xau_v1` e uma entrada JNI com os mesmos três inteiros de 64 bits. Uma API C pequena permite testar os dois ambientes sem dependências nem geradores no workspace inicial. UniFFI reduz trabalho manual para registos e tipos complexos, mas requer ferramentas e geração de bindings. Reavaliar antes de introduzir texto, anexos ou eventos ricos. Não passar chaves, contactos ou mensagens nesta API.

| Operação | Argumentos após o código | Resultado |
|---|---|---|
| 1 Open | 0, 0 | Identificador positivo, nunca reutilizado no processo |
| 2 Ping | sessão, número positivo único na fila | 0 e um evento disponível |
| 3 Poll | sessão, 0 | Próximo número na fila FIFO ou 0 se estiver vazia |
| 4 Cancel | sessão, número | 0 se retirado antes de ser consumido |
| 5 Close | sessão, 0 | 0 e libertação da fila, incluindo pendentes |

Erros estáveis sem dados de entrada: −1 inválido ou duplicado, −2 sessão encerrada ou inexistente, −3 capacidade, −4 ausente, −5 indisponível. Limites de 64 sessões e 32 eventos por sessão. O registo é local ao processo e protegido por mutex. As chamadas são curtas e não fazem I/O, mas podem aguardar o mutex. Os exemplos usam um executor de fundo e uma tarefa destacada. Só o executável de teste espera pelo resultado. Nenhum ponteiro ou alocação do chamador fica retido.

Executar `cargo test --frozen -p xauxat-api` para testar concorrência, cancelamento e reutilização de identificadores. O [workflow](../../.github/workflows/mobile.yml) compila e executa as sondas de Swift e Kotlin no Linux, num simulador iPhone e num emulador Android. Os scripts móveis destinam-se exclusivamente aos runners descartáveis da CI. O teste termina ao consumir o único evento não cancelado, encerrar a sessão e rejeitar o identificador antigo. As sondas não exercitam uma interface gráfica nem constituem provas em hardware.

Para concluir a validação física, integrar a sonda em apps locais de teste, chamar a partir da UI sem esperar no thread principal, alternar entre primeiro plano e suspensão, repetir abertura e fecho com chamadas concorrentes e observar memória e responsividade em Instruments e Android Studio. Anotar versão, plataforma e resultado sem identificadores pessoais. Não são necessárias contas ou credenciais de produção.
