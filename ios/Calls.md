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

## Ligação

O serviço aceita uma lista de `XauCallRelay` em memória. Em alternativa, `XauXatCallRelaysBase64` no Info.plist contém o JSON UTF-8 da lista em Base64. Cada registo tem `urls` (lista de URI TURN ou TURNS com porta explícita), `username` e `credential`. Uma configuração estática da app fica legível no pacote distribuído. Não guardar credenciais privadas no projeto. Sem uma configuração válida, o serviço recusa a chamada antes de pedir o microfone.

1. A sinalização segue pela conversa no Tor. Depois do consentimento, quem recebeu o convite chama `offer()` e quem convidou chama `answer(_:)`. Quem ofereceu aplica a resposta com `accept(_:)`.
2. Instalar `onICE` para enviar candidatos adicionais. Chamar `sentSession()` após o motor aceitar a descrição inicial. Entregar os candidatos adicionais recebidos a `addICE(_:)`.
3. O áudio usa DTLS-SRTP através de TURN, fora do Tor. O operador do relay pode ver o endereço de origem. O serviço restringe o WebRTC a `.relay`, remove endereços de rede locais da sinalização e só ativa áudio depois de validar o par selecionado. A sinalização anuncia `encryption: false`, sem a opção de cifragem adicional de frames.
4. Chamar `end()` ao desligar, bloquear a app, mudar de conta ou perder o acesso ao contacto. A sessão termina também ao passar a segundo plano, perder os dados protegidos ou sofrer uma interrupção do sistema. Cada chamada usa uma instância nova.

O teste sintético cobre anúncios de rede no formato 370, filtragem de rotas e dados truncados. A negociação entre iPhones, o comportamento da saída de áudio e o TURN do distribuidor exigem validação em equipamento.
