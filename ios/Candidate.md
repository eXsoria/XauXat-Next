# Arquivo assinado para duas pessoas

No Mac, usar um checkout limpo da revisão pública aprovada, o Xcode com a equipa Apple configurada e os perfis locais dos dois identificadores registados. Confirmar no App Store Connect a app e o próximo número de build. Usar identificadores próprios para testes separados. Reutilizar o identificador de uma app instalada pode substituí-la e expor o estado anterior ao protótipo.

## Protótipo com os servidores SimpleX

Preparar o [ambiente de compilação](History.md#compilação) num checkout limpo e descartável do commit aprovado. Rever a [lista de operadores](../docs/OPERADORES-IOS.md), as [condições de acesso](../docs/LICENCAS.md) e as [fontes da versão](../docs/PREPARAR-ACESSO-IOS.md). Reservar um número de build entre 1 e 9999. Definir `SHA` com os 40 caracteres do commit aprovado e `BUILD` com esse número. Exportar `TEAM_ID`, `APP_ID` e `SHARE_ID` no terminal. Só depois de concluir a revisão executar na raiz

```bash
out=$(mktemp -d)/XauXat &&
bash ios/prepare-prototype.sh --confirm-reviewed "${SHA:?}" "${BUILD:?}" "$out" &&
open "$out/XauXatNext.xcarchive"
```

O script obtém as duas listas públicas de referência, confere os respetivos resumos, verifica as fontes públicas da build e prepara o arquivo com onze servidores SMP e seis XFTP. A ordem SMP é a da beta. Se faltar uma lista, o processo para antes de preparar o acesso. A alteração dos destinos pede nova aceitação na app.

O script não contacta os operadores nem envia o arquivo à Apple. Os dois JSON gerados ficam na cópia de trabalho, mesmo que a assinatura falhe. Não a reutilizar para outra build. Seguir o [ensaio autorizado](Paired.md#ensaio-autorizado) antes de distribuir. O workflow do GitHub testa o empacotamento com operadores sintéticos num arquivo descartável sem assinatura.

## Chamadas opcionais

Para incluir relays TURN no arquivo local assinado, definir `XAUXAT_CALL_RELAYS_FILE` com o caminho absoluto de um [JSON fora do checkout](Calls.md#servidores-do-arquivo-local). As credenciais incluídas no arquivo ficam legíveis para os destinatários. Sem essa opção, cada perfil pode indicar os seus próprios servidores em Definições → Chamadas → Servidores TURN.

## Notificações opcionais

Para incluir notificações no arquivo local assinado, exportar `XAUXAT_NTF_SERVER` apenas no ambiente da preparação. Usar `ntf://<pin>@<onion>:443` ou `ntf://<pin>@<alias>,<onion>:443`. O pin corresponde ao SHA-256 em Base64 URL, com ou sem preenchimento. O destino é um endereço onion v3 válido. A porta é opcional e assume 443. A aplicação usa o destino onion. O valor não pode incluir credenciais, caminhos ou parâmetros.

Escolher `XAUXAT_PUSH_ENVIRONMENT=development` para uma assinatura de desenvolvimento ou `production` para distribuição. Com servidor e sem escolha explícita, o valor é `production`. O perfil da aplicação principal tem de permitir as notificações nesse ambiente. O [preparador](../ci/prepare_ios_push.py) verifica a correspondência entre a assinatura e a configuração final do arquivo. Uma eventual nova assinatura para distribuição obriga a confirmar outra vez a correspondência.

O arquivo inclui o endereço em Base64 no `Info.plist`. Essa codificação é legível por quem recebe a aplicação. Os ficheiros temporários são criados fora do checkout e removidos no fim da preparação. Para voltar a preparar sem notificações, executar `unset XAUXAT_NTF_SERVER XAUXAT_PUSH_ENVIRONMENT`. Os arquivos sem assinatura, o simulador e a extensão de partilha ficam sem esta configuração.

### Prévia protegida no ecrã bloqueado

Para incluir a extensão de serviço no arquivo local com notificações, definir `XAUXAT_NSE_ID` com o identificador registado para a extensão. Deve começar pelo identificador da app seguido de um ponto e ser diferente de `SHARE_ID`. O arquivo sem essa opção conserva os dois alvos habituais.

Nos alertas que a [Apple entrega à extensão](https://developer.apple.com/documentation/usernotifications/modifying-content-in-newly-delivered-notifications), a prévia é genérica. A extensão não tem chaves de conta, código de rede ou acesso ao grupo de partilha. Só conserva o par cifrado de mensagem e nonce para a app verificar depois do desbloqueio. O texto inicial enviado pelo serviço NTF também deve ser genérico para o caso de o iOS não executar a extensão. O suporte de dispositivo e a assinatura para distribuição continuam a precisar de validação.

## Partilha a partir de outras aplicações

Para disponibilizar a caixa de partilha no arquivo local, definir `XAUXAT_SHARE_APP_GROUP` com um App Group já autorizado para os dois identificadores. As assinaturas da app e da extensão Share têm de incluir esse grupo. O [preparador](../ci/prepare_ios_push.py) verifica a coincidência e mantém as permissões e o endereço das notificações apenas na aplicação principal.

A opção é independente das notificações. Sem essa variável, o fluxo habitual de arquivo não requer App Group. A preparação não cria perfis, não regista grupos na Apple e não exporta a aplicação.

## Se os recursos já estiverem preparados

1. Verificar os dois ficheiros de acesso revistos para esse commit e número de build conforme [o ensaio de conversa](Paired.md). Confirmar a disponibilidade das fontes, licença e termos. O número deve estar entre 1 e 9999.
2. Definir no terminal `TEAM_ID`, `APP_ID`, `SHARE_ID` e `BUILD` com os valores aprovados. O identificador da extensão começa com o da app seguido de um ponto. A partir da raiz executar

```bash
out=$(mktemp -d) &&
bash ios/verify-device.sh "$out" --candidate "${TEAM_ID:?}" "${APP_ID:?}" "${SHARE_ID:?}" "${BUILD:?}" &&
open "$out/XauXatNext.xcarchive"
```

O modo `--candidate` usa a assinatura automática com os perfis disponíveis. Não pede ao Xcode para criar perfis nem registar dispositivos. Confere a versão 2.0, assinaturas locais, equipa, identificadores, arquitetura, extensão, Tor, manifesto de privacidade e os ficheiros de rede incorporados. A opção sem `--candidate` continua destinada à verificação sem assinatura.

O script termina no arquivo local. A validação pelo Xcode Organizer, assinatura para distribuição, exportação, envio e processamento na Apple são etapas separadas. Não distribuir se falhar algum passo ou se o ensaio entre dispositivos estiver por confirmar. Não partilhar o arquivo, perfis, registos privados ou dados da conversa no GitHub.
