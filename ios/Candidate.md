# Arquivo assinado para duas pessoas

No Mac, usar um checkout limpo da revisão pública aprovada, o Xcode com a equipa Apple configurada e os perfis locais dos dois identificadores registados. Confirmar no App Store Connect a app e o próximo número de build. Usar identificadores próprios para testes separados. Reutilizar o identificador de uma app instalada pode substituí-la e expor o estado anterior ao protótipo.

1. Preparar os dois ficheiros de acesso revistos para esse commit e número de build conforme [o ensaio de conversa](Paired.md). Confirmar a disponibilidade das fontes, licença e termos. O número deve estar entre 1 e 9999.
2. Definir no terminal `TEAM_ID`, `APP_ID`, `SHARE_ID` e `BUILD` com os valores aprovados. O identificador da extensão começa com o da app seguido de um ponto. A partir da raiz executar

```bash
out=$(mktemp -d) &&
bash ios/verify-device.sh "$out" --candidate "${TEAM_ID:?}" "${APP_ID:?}" "${SHARE_ID:?}" "${BUILD:?}" &&
open "$out/XauXatNext.xcarchive"
```

O modo `--candidate` usa a assinatura automática com os perfis disponíveis. Não pede ao Xcode para criar perfis nem registar dispositivos. Confere a versão 2.0, assinaturas locais, equipa, identificadores, arquitetura, extensão, Tor, manifesto de privacidade e os ficheiros de rede incorporados. A opção sem `--candidate` continua destinada à verificação sem assinatura.

O script termina no arquivo local. A validação pelo Xcode Organizer, assinatura para distribuição, exportação, envio e processamento na Apple são etapas separadas. Não distribuir se falhar algum passo ou se o ensaio entre dispositivos estiver por confirmar. Não partilhar o arquivo, perfis, registos privados ou dados da conversa no GitHub.
