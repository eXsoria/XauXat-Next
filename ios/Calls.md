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

Em dois iPhones com Next, configurar os servidores em Definições → Chamadas → Servidores TURN, caso o distribuidor não os tenha incluído. Manter as duas aplicações abertas e os contactos desbloqueados. O ícone do telefone na conversa e o botão Áudio nos detalhes apresentam a mesma confirmação. Ligar não inicia a captura antes de o outro lado atender. O contador começa quando o WebRTC confirma a ligação por relay. Experimentar em ambos os sentidos, recusar o convite, silenciar, mudar para altifalante e desligar. Bloquear o dispositivo deve parar a captura.

A app declara os modos de segundo plano `audio` e `voip`. O CallKit recusa chamadas de uma app sem `voip`; `ci/prepare_ios_push.py` exige exatamente estes modos no arquivo, mais `remote-notification` quando há servidor de notificações.

As chamadas passam pelo ecrã de chamadas do sistema (`XauCallKit`, com o estado em `CallLedger`): uma chamada recebida é anunciada ao CallKit, e atender, terminar ou silenciar no sistema ou na app têm o mesmo efeito. O sistema nunca recebe o nome nem o identificador do contacto: mostra «XauXat» e as chamadas ficam fora dos Recentes. Enquanto o sistema tiver a chamada, ela continua com a app em segundo plano; termina quando os dados protegidos deixam de estar disponíveis (iPhone bloqueado). O motor só é consultado em primeiro plano, por isso um convite só é detetado com a app aberta: a entrada com a app fechada depende do PushKit e da extensão de notificações, que ainda não identificam chamadas. A app já regista o PushKit ao arrancar (`XauCallPush`): um push VoIP com `{"xauCall": {"id": …}}` faz tocar uma chamada sem nome, que o convite do motor adota pelo mesmo id; se o motor não o encontrar em 20 s, deixa de tocar. Um push ilegível, repetido ou com a linha ocupada é anunciado e terminado de imediato, como o iOS exige. Ainda nada envia esse push. O cliente da 370 anuncia a cifragem adicional de frames e essa negociação ainda é recusada. A sinalização de chamadas não muda a compatibilidade das mensagens de texto.

O serviço aceita uma lista de `XauCallRelay` em memória. Em alternativa, `XauXatCallRelaysBase64` no Info.plist contém o JSON UTF-8 da lista em Base64. Cada registo tem `urls` (lista de URI TURN ou TURNS com porta explícita), `username` e `credential`. Uma configuração estática da app fica legível no pacote distribuído. Não guardar credenciais privadas no projeto. Sem uma configuração válida, o serviço recusa a chamada antes de pedir o microfone.

1. A sinalização segue pela conversa no Tor. Depois do consentimento, quem recebeu o convite chama `offer()` e quem convidou chama `answer(_:)`. Quem ofereceu aplica a resposta com `accept(_:)`.
2. Instalar `onICE` para enviar candidatos adicionais. Chamar `sentSession()` após o motor aceitar a descrição inicial. Entregar os candidatos adicionais recebidos a `addICE(_:)`.
3. O áudio usa DTLS-SRTP através de TURN, fora do Tor. O operador do relay pode ver o endereço de origem. O serviço restringe o WebRTC a `.relay`, remove endereços de rede locais da sinalização e só ativa áudio depois de validar o par selecionado. A sinalização anuncia `encryption: false`, sem a opção de cifragem adicional de frames.
4. Chamar `end()` ao desligar, bloquear a app, mudar de conta ou perder o acesso ao contacto. A sessão termina também ao passar a segundo plano, perder os dados protegidos ou sofrer uma interrupção do sistema. Cada chamada usa uma instância nova.

O teste sintético cobre anúncios de rede no formato 370, filtragem de rotas e dados truncados. A negociação entre iPhones, o comportamento da saída de áudio e o TURN do distribuidor exigem validação em equipamento.
