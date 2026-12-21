# Multimédia e chamadas da demonstração iOS

A referência é a [build 368 do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios). Os gestos e controlos Swift de `VoiceRecordingInteraction.swift` e `VoiceRecordingControls.swift` provêm de Shared/Views/Chat/ComposeMessage. A adaptação de 21 de dezembro de 2026 remove o import do motor, conserva o reconhecimento de toques UIKit e integra as traduções pt-PT e avisos de demonstração em memória. Os nomes de efeitos, emoji e sequências de notas seguem AudioRecPlay e XauXatExpressionLibrary. Mantêm-se os direitos dos autores do XauXat e SimpleX e a [licença de referência](LICENSE.reference). Rever atribuições na #3.

Usar apenas amostras e códigos fictícios. Não há cifragem, acesso à câmara, galeria, microfone ou rede. A substituição por serviços reais depende das tarefas de cada linha em [percursos-368.csv](../docs/percursos-368.csv).

| Percursos | Experimentar na conversa | Por validar e integrar |
|---|---|---|
| R056–058 | Tocar em +, selecionar uma ou várias amostras, escrever uma legenda e responder. A última fotografia recebe a citação e a legenda. Abrir vídeo ou documento para simular, cancelar e retomar o progresso. | Ficheiros reais, prévias de vídeo, XFTP, rede móvel, retoma persistente e integridade. |
| R059–060 | No menu da conversa, escolher Simular partilha. A folha dentro da app exclui destinos indisponíveis e recusa a partilha quando existe bloqueio da aplicação. | Extensão de partilha do iOS, autorizações e suspensão entre processos. |
| R061–063 | Testar Ver uma vez, Permitir guardar (cópia de exemplo em Ficheiros), Manter premido e a tranca de código. Abrir pela bolha. O limite de erros é aplicado à amostra em memória. | Proteção real, persistência de tentativas, gravação e comportamento de remetente e destinatário em separado. |
| R077–081 | Manter premido, deslizar à esquerda ou para cima, pausar, ouvir uma amostra, ajustar velocidade, retomar e enviar. Testar Ouvir uma vez e os efeitos de voz. | As prévias são tons locais. Faltam captação, permissões, transformação de voz, modelo Stealth e recuperação em hardware. |
| R082–083 | Abrir autocolantes ou sons, adicionar amostras, procurar, marcar favoritos e selecionar. A audição de um som não o envia. O microfone interrompe a prévia. | Ficheiros reais, biblioteca persistente por perfil e sessão de áudio. |
| R084–088 | Tocar no telefone para simular uma chamada de áudio, testar a rota, o silêncio, a máscara e o ambiente. No simulador Debug há uma chamada recebida de exemplo que expira. | CallKit, teste de emparelhamento entre dispositivos, relay, sinalização e áudio real. A UI de chamada não oferece vídeo. |

Os testes de modelo em `Tests/main.swift` verificam lotes, rascunhos, citações, restrições e tentativas. O XCTest `MediaTests` percorre o painel de autocolantes, a chamada de áudio, a prévia de gravação e o envio de duas fotografias. As capturas e os resultados pertencem à execução da CI de cada commit.
