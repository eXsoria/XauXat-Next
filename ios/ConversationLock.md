# Trancar uma conversa direta

[P09 · #27](https://github.com/eXsoria/XauXat-Next/issues/27) e [#59](https://github.com/eXsoria/XauXat-Next/issues/59). Na lista de conversas, deslizar para a esquerda ou abrir **Mais** e escolher **Trancar**. A ficha do contacto também permite **Trancar conversa**. A proteção exige o PIN da aplicação para configurar um dos dois modos.

- **PIN da aplicação** pede o PIN atual em cada abertura ou remoção e partilha o contador da aplicação e do [arquivo](Archive.md).
- **PIN próprio** exige um novo PIN de seis dígitos, diferente do PIN da aplicação, confirmado duas vezes. Abrir e destrancar usam o mesmo contador desta conversa. O PIN da aplicação não permite recuperar o PIN próprio esquecido nem retirar essa proteção.

Em ambos os modos, o terceiro erro inicia uma espera de uma hora. A [política de tentativas](Privacy.md#tentativas-de-pin-da-aplicação) regista cada tentativa antes da verificação. Uma verificação concluída com êxito repõe o contador. Cancelar uma verificação em curso pode consumir uma tentativa.

## Alcance e limites

Tal como na 0.0.1 (370), a lista de conversas mantém o nome, a imagem, o número local e o indicador de mensagens por ler. Ainda é possível encontrar a pessoa pelo nome. A prévia passa a **Conversa trancada**. Contactos, seleção múltipla e atalhos de convite excluem a conversa. Para a ocultar da lista e dos contadores, usar **Arquivar**. Mostrar uma conversa arquivada preserva o trinco. O contacto continua a poder escrever e a receção via Tor mantém-se.

A lista recebe uma cópia sem mensagens mesmo durante uma abertura autorizada. O histórico e o rascunho são apresentados apenas no destino autenticado. Pesquisa no histórico, ações, marcação de leitura e partilha de texto dependem da sessão atual. Sair da conversa, arquivá-la ou suspender a aplicação revoga a autorização. **Destrancar** pede o PIN correspondente para retirar a proteção de forma persistente.

O Keychain local guarda o método e, quando aplicável, um verificador do PIN próprio com sal aleatório e contador de tentativas. O âmbito inclui a conta local, o ambiente, o perfil e a conversa. Um registo ilegível impede abrir a conversa. O bloqueio controla a interface local, sem alterar a chave de cifragem do histórico. Evitar instalar versões anteriores que desconheçam estes registos.

O Face ID continua a apresentar «not implemented». A extensão de partilha de entrada, a abertura por notificações e as ligações externas diretas para o histórico ainda não estão ligadas a este fluxo. Quando existirem, devem passar pelo mesmo pedido de acesso antes de mostrar ou selecionar mensagens. A partilha de texto já entregue a outra aplicação fica fora do controlo do XauXat.

Se saíres durante o envio, a conversa oculta o histórico de imediato e espera pelo resultado local antes de permitir outra abertura. Uma recusa definitiva, como a fila cheia, conserva o texto para a abertura seguinte. Se a escrita do rascunho falhar ao sair, fica uma cópia cifrada temporária apenas em memória, associada a essa conversa. Ao reabrir, a aplicação tenta gravá-la e mostra um aviso. Terminar a aplicação ou destruir a sessão antes de a cópia ser gravada pode perder a última alteração. Uma escrita de envio com resultado incerto exige reconciliar o histórico antes de repetir o envio.

## Limpar a conversa

A opção «Limpar conversa» na ficha do contacto pede confirmação e o PIN da aplicação, mesmo quando se abriu a conversa com um PIN próprio. O limite de tentativas é o mesmo do desbloqueio geral. A seleção expira ao sair da conversa protegida, trocar de titular ou sessão e quando o histórico muda durante a confirmação. O PIN nunca passa ao motor.

Esta ação apaga as mensagens, incluindo as que ainda não foram enviadas, só neste dispositivo. Mantém o contacto, o rascunho independente e as proteções. Uma operação em curso ou com resultado incerto impede a limpeza. O pedido exige o token de seleção do motor e nunca se repete automaticamente. A lista e a pesquisa não recebem esse token quando a conversa está trancada.

Para validar, abrir uma conversa com mensagens, escrever um rascunho e confirmar a limpeza na ficha. Verificar que o rascunho ainda existe, que o outro cliente continua com as suas mensagens e que a mensagem seguinte aparece uma só vez. Repetir com uma nova mensagem recebida antes da confirmação do PIN. A seleção antiga deve ser recusada.

## Apagar uma conversa na lista

Em Conversas, deslizar para «Apagar» ou escolher «Mais → Apagar conversa». Para um contacto ativo, o histórico é removido neste dispositivo e a conversa sai da lista. O contacto continua em Contactos e mantém a mesma ligação. Uma mensagem nova volta a colocar a conversa na lista. Uma conversa recém-criada e ainda sem mensagens continua visível.

Esta ação distingue-se de «Limpar conversa» na ficha. As duas opções têm confirmações independentes e exigem o PIN da aplicação. Para retirar uma conversa trancada da lista, remover primeiro a sua proteção. A eliminação integral do contacto é uma ação distinta.

## Apagar um contacto

Na ficha do contacto ou em «Mais → Apagar contacto», confirmar com o PIN da aplicação. No caso de um contacto bloqueado, apagar pela lista também pede a remoção integral. Para contactos trancados, abrir a conversa protegida e usar a ficha ou destrancar antes de usar a lista. A confirmação refere-se a esse contacto e à versão local apresentada. O outro dispositivo mantém a sua cópia das mensagens.

Depois de o motor confirmar a remoção local, a aplicação elimina o rascunho, o marcador de leitura e a proteção individual daquele contacto. Uma interrupção antes de terminar estes passos faz com que sejam retomados na reabertura. A app exige um estado terminal válido antes de remover estes dados. Não reutiliza a identidade anterior.

Se estiver online, o Next tenta remover pelo Tor a sua própria fila. Enquanto faltar confirmação, «Contacto apagado · remoção pendente» permite repetir o pedido. A alternativa «Remover deste dispositivo» exige nova confirmação, descarta a credencial local e desiste da remoção remota. Não há garantia de que o servidor tenha eliminado a fila nesse caso.

Para validar, testar com um contacto ativo, um bloqueado e um cuja conversa já saiu da lista. Interromper a ligação, apagar, reabrir e voltar a ligar. Conferir que os dados locais não reaparecem, que o outro dispositivo não recebe aviso e que o espaço só é libertado após o resultado final ou desistência explícita.

## Verificação

Os [testes](HistoryTests/ConversationLockTests.swift) cobrem o isolamento dos âmbitos e dos destinos, a ocultação de versões anteriores das mensagens, o cancelamento, a substituição do trinco, o arquivo independente e a persistência das tentativas. Os testes do Keychain usam contas de ensaio aleatórias.

1. Num iPhone de ensaio, criar dois contactos com o mesmo nome. Trancar um pelo menu **Mais** e o outro pela ficha, com PINs diferentes. Confirmar que a pesquisa por texto, os atalhos e a seleção não revelam mensagens.
2. Receber mensagens com a conversa trancada. Abrir e voltar sem autenticar. Só após introduzir o PIN correto e mostrar as mensagens deve desaparecer o indicador de leitura. Verificar também o rascunho, a pesquisa e a partilha de uma versão anterior.
3. Voltar à lista, abrir novamente, alternar de aplicação durante o pedido de PIN e repetir com um envio em curso. Confirmar que o PIN é sempre pedido e que um envio interrompido não é repetido automaticamente.
4. Arquivar, mostrar e voltar a abrir. Alternar entre **Destrancar** e abrir até ao terceiro erro no PIN próprio. Reiniciar e verificar a espera, acesso independente à outra conversa e remoção com o PIN correto após a espera. Repetir com VoiceOver e os temas claro e escuro.
