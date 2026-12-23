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
