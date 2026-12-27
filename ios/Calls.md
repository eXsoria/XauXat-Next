# Chamadas de áudio no iOS

O serviço usa o alvo principal do projeto Xcode. A extensão de partilha e a extensão de notificações não abrem sessões WebRTC. Ao gerar um projeto equivalente com XcodeGen, manter as revisões e dependências do alvo.

```yaml
packages:
  WebRTC:
    url: https://github.com/simplex-chat/WebRTC.git
    revision: 34bedc50f9c58dccf4967ea59c7e6a47d620803b
  LZString:
    url: https://github.com/Ibrahimhass/lzstring-swift
    revision: 7f62f21de5b18582a950e1753b775cc614722407
targets:
  XauXatNext:
    dependencies:
      - package: WebRTC
      - package: LZString
```

## Servidores do perfil

Em Definições → Chamadas → Servidores TURN, ativar a lista personalizada para o perfil atual. Introduzir um endereço por campo ou colar várias linhas. O formato aceite é `turns:utilizador:senha@relay.example.test:443?transport=tcp` ou `turn:utilizador:senha@relay.example.test:3478?transport=udp`. A porta é obrigatória. Codificar um `@` dentro das credenciais como `%40`, um `%` como `%25` e um `:` no utilizador como `%3A`.

A lista substitui todos os servidores predefinidos nas próximas chamadas desse perfil. Os campos são protegidos e o resumo mostra apenas os endereços. O Porta‑chaves guarda as credenciais neste dispositivo, sem sincronização. Se a leitura falhar, a chamada para. Repor a predefinição pede confirmação e remove só a lista deste perfil.

## Servidores do arquivo local

Opcionalmente, preparar um ficheiro fora do checkout para a [compilação local assinada](Candidate.md#protótipo-com-os-servidores-simplex). Exemplo com dados fictícios

```json
[{"urls":["turns:relay.example.test:443?transport=tcp"],"username":"example","credential":"example"}]
```

Definir `XAUXAT_CALL_RELAYS_FILE` com o caminho absoluto do ficheiro antes de executar o preparador. O ficheiro aceita até oito registos, com uma a quatro URI TURN por registo, sem duplicados. O preparador valida o JSON antes do arquivo. Só a app principal assinada recebe o valor em Base64. A configuração fica legível por qualquer pessoa com o arquivo. Usar apenas credenciais próprias para distribuição e manter o ficheiro fora do repositório, de registos e de artefactos partilhados.

Para uma compilação sem estes servidores, executar `unset XAUXAT_CALL_RELAYS_FILE`. O simulador, os arquivos sem assinatura e as extensões ficam sem a lista predefinida.

## Máscara de voz

Em chamadas entre clientes Next, o botão **Stealth** permite atender ou ligar com a voz modificada desde o início. Durante a chamada, o botão da máscara permite mudar de efeito ou adicionar os fundos Chuva e Exterior. Os efeitos de pitch requerem Plus, incluído nesta beta. Stealth e os fundos não dependem de Plus.

O dispositivo de áudio só abre a captura depois da confirmação do utilizador e da validação dos dois relays. Quando o microfone é silenciado, a rota é interrompida ou o efeito muda, o cliente invalida os blocos de áudio anteriores. Cada chamada começa com o som de fundo desligado. O modelo Stealth usa entradas de 16 ou 48 kHz. A falha de processamento termina a chamada. Os fundos são gerados no iPhone.

Os testes de modelo cobrem a seleção, a rejeição de áudio desatualizado e a mistura estéreo. Falta experimentar com microfone, Bluetooth, auricular e altifalante em dois iPhones e medir o atraso.

## Ligação

Em dois iPhones com Next, configurar os servidores em Definições → Chamadas → Servidores TURN, caso o distribuidor não os tenha incluído. Manter as duas aplicações abertas e os contactos desbloqueados. O ícone do telefone na conversa e o botão Áudio nos detalhes apresentam a mesma confirmação. Ligar não inicia a captura antes de o outro lado atender. O contador começa quando o WebRTC confirma a ligação por relay. Experimentar em ambos os sentidos, recusar o convite, silenciar, mudar para altifalante e desligar. Bloquear o dispositivo pára a captura, exceto numa chamada já ligada que o ecrã de chamadas do sistema mostra como ligada: essa continua só com o áudio (ver abaixo). Uma chamada que o sistema não mostra, ou que ainda está a tocar ou a negociar, termina com o bloqueio.

A app declara o modo de segundo plano `voip` e nenhum outro. O CallKit recusa chamadas de uma app sem `voip` (verificado no simulador: sem o modo, `callservicesd` nega a fonte de chamadas e nunca responde); `ci/prepare_ios_push.py` exige exatamente este modo no arquivo, mais `remote-notification` quando há servidor de notificações. Decisão de 25/12/2026 (#35): a regra «chamadas só em primeiro plano» deixou de impedir a declaração de `voip`. `audio` não é declarado: o áudio de uma chamada em segundo plano conta com `voip`, o que só um dispositivo confirma; se o áudio cortar ao sair da app, `audio` tem de ser declarado aqui e em `ci/prepare_ios_push.py`.

As chamadas passam pelo ecrã de chamadas do sistema (`XauCallKit`, com o estado em `CallLedger`): uma chamada recebida só toca no CallKit se a conversa permitir som. Nas conversas silenciadas o convite fica na app e o áudio exige a app visível; atender ou terminar no sistema ou na app têm o mesmo efeito, e silenciar no sistema silencia a app (silenciar na app ainda não é comunicado ao sistema). O sistema nunca recebe o nome nem o identificador do contacto: mostra «XauXat» e as chamadas ficam fora dos Recentes. Sair do ecrã deixou de terminar a chamada (decisão de 26/12/2026, #35; regras em `XauCallPresence`), em duas partes. Com a app só tapada, pelo Centro de Controlo ou pelo ecrã de chamadas do sistema, a conversa da chamada mantém o motor e a rota Tor, para a chamada poder ser atendida e negociada no ecrã do sistema; as outras conversas fecham como sempre. Em segundo plano ou com o iPhone bloqueado a conta e todas as conversas trancam, incluindo a da chamada: de uma chamada com áudio já estabelecido que o ecrã de chamadas do sistema mostra como ligada continua apenas o áudio, sem sinalização e sem nada legível; uma chamada ainda a tocar ou a negociar termina, e também uma que o sistema recusou, não atendeu ou deixou de mostrar: sem esse ecrã, nada num iPhone bloqueado diria que o microfone está ativo. A chamada verifica isto várias vezes por segundo, não só ao bloquear. Uma chamada já ligada que o sistema não mostra termina também quando a app fica só tapada: a app esconde o seu ecrã de chamada e não sobra nenhum. Fora de um bloqueio, perder a conversa (contacto apagado, conversa arquivada, falha do motor) termina a chamada. O motor termina uma chamada atendida quando a conversa volta a abrir noutra sessão (`crates/api/DIRECT.md`), por isso a posição dessa conversa fica fechada até a chamada acabar; ao abrir, o motor envia o fim ao outro lado. Ao recusar ou desligar no ecrã do sistema com a app tapada, a conversa espera no máximo dois segundos pela escrita do fim; se a app não voltar a primeiro plano, o envio espera pela próxima abertura. Enquanto só há áudio, o ecrã da chamada não mostra o contacto, não há troca de candidatos ICE e o fim pelo outro lado só é notado pela perda do áudio, até 45 s depois. O bloqueio manual e a transferência terminam o áudio. A troca de conta termina a chamada anterior antes da aprovação do novo perfil. Tudo isto está por validar em dois iPhones: o simulador não mantém chamadas nem áudio em segundo plano. O motor só é consultado em primeiro plano, por isso um convite só é detetado com a app aberta: com a app fechada uma chamada chega como a notificação genérica de qualquer mensagem, por decisão de produto (#35; alternativa não adotada em #433). O cliente da 379 e o Next anunciam cifragem adicional de áudio e trocam chaves públicas efémeras no convite e na oferta. A sinalização de chamadas não muda a compatibilidade das mensagens de texto.

O serviço aceita uma lista de `XauCallRelay` em memória. Em alternativa, `XauXatCallRelaysBase64` no Info.plist contém o JSON UTF-8 da lista em Base64. Cada registo tem `urls` (lista de URI TURN ou TURNS com porta explícita), `username` e `credential`. Uma configuração estática da app fica legível no pacote distribuído. Não guardar credenciais privadas no projeto. Sem uma configuração válida, o serviço recusa a chamada antes de pedir o microfone.

1. A sinalização segue pela conversa no Tor. Depois do consentimento, quem recebeu o convite chama `offer()` e quem convidou chama `answer(_:)`. Quem ofereceu aplica a resposta com `accept(_:)`.
2. Instalar `onICE` para enviar candidatos adicionais. Chamar `sentSession()` após o motor aceitar a descrição inicial. Entregar os candidatos adicionais recebidos a `addICE(_:)`.
3. O áudio usa DTLS-SRTP através de TURN, fora do Tor. O operador do relay pode ver o endereço de origem. O serviço restringe o WebRTC a `.relay`, remove endereços de rede locais da sinalização e só ativa áudio depois de validar o par selecionado. Os convites novos exigem a cifragem adicional da 379 (X25519 e AES-256-GCM). Só um convite antigo que anuncie explicitamente `encryption: false` usa apenas DTLS-SRTP.
4. Chamar `end()` ao desligar, mudar de conta ou perder o acesso ao contacto. Um bloqueio também a termina, exceto se o áudio já estiver estabelecido e o ecrã de chamadas do sistema mostrar a chamada como ligada. A sessão termina sempre numa interrupção do sistema. Cada chamada usa uma instância nova.

O teste sintético cobre anúncios de rede no formato 370, filtragem de rotas e dados truncados. A negociação entre iPhones, o comportamento da saída de áudio e o TURN do distribuidor exigem validação em equipamento.
