# Free e XauXat Plus no iOS

Em **Definições → XauXat Plus**, a primeira linha mostra o preço mensal fornecido pela App Store. Se o catálogo estiver indisponível, a indicação de referência é a da [370](https://github.com/eXsoria/XauXat/blob/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/docs/xauxat/PLUS_STOREKIT.md), 2,99 € por mês. Este protótipo não inicia compras nem cria produtos.

O identificador de referência é `pt.exsoria.xauxat.plus.monthly`. A configuração pode fornecer `XauXatPlusProductID` no Info.plist. Em Debug, a variável de teste `XAUXAT_PLUS_PRODUCT_ID` prevalece sobre o plist. O preço localizado requer uma subscrição renovável de um mês com o identificador previsto.

## Acesso e restauro

O campo **Estado** distingue o Plus incluído nesta beta do plano Free e do Plus concedido por subscrição. **App Store** apresenta o resultado do StoreKit separadamente. A opção incluída vem de `XauXatPlusConfiguration.includedInBuild`, atualmente ativa. Não há um interruptor no dispositivo.

O observador da aplicação consulta os [direitos atuais](https://developer.apple.com/documentation/storekit/transaction/currententitlements) no arranque, ao regressar à aplicação, na data prevista de renovação e ao receber alterações. Uma subscrição verificada em período de tolerância dá acesso. Desligar a renovação automática mantém o acesso enquanto a App Store incluir a subscrição. O histórico explica uma expiração ou revogação, sem conceder acesso. Os dados e identificadores das transações não são guardados no perfil nem enviados aos contactos.

**Restaurar compras** pede confirmação antes de chamar [AppStore.sync()](https://developer.apple.com/documentation/storekit/appstore/sync%28%29). A Apple pode pedir autenticação. Mesmo na beta, só um direito verificado na nova consulta pode produzir uma confirmação de restauro.

## Transições

| Área | Comportamento ao perder o acesso Plus |
| --- | --- |
| Perfil, PINs e conversas protegidas | O cálculo do plano não abre perfis, altera visibilidade, remove proteções ou apaga o histórico. |
| Cofres pessoais | A criação de outro cofre requer Plus. Os existentes podem ser abertos e geridos. O plano Free permite adicionar texto ao principal e guardar até cinco ficheiros no conjunto dos cofres pessoais da conta. O ator de armazenamento verifica o plano e a contagem ao executar a escrita. Não elimina excedentes. |
| Cofres partilhados | Fecha a vista, revoga a autorização local e suspende as filas desses cofres. A subscrição recuperada volta a permitir consultar a lista. A abertura exige nova autenticação. |
| Voz | Os filtros disponíveis usam a autorização atual. As preferências guardadas permanecem no dispositivo. |
| Identidades | Criar outra identidade ou proteger uma visível exige Plus. Mudar entre as existentes, abrir uma protegida e torná-la visível continuam disponíveis. A contagem exclui as protegidas e cada ambiente mantém pelo menos uma visível. |
| Grupos | O [motor de convites](../crates/api/GROUPS.md#vários-convites-pessoais-no-mesmo-grupo) conta o criador, os participantes e os convites em curso. O limite é de 20 pessoas no Free e 100 no Plus. Ao atingir o limite, o grupo mantém os membros e as conversas. Os novos envios do lote aguardam vagas e podem ser cancelados. |

## Verificação

O teste `HistoryTests/XauPlusAccessTests/testIncludedBetaAndVerifiedSubscriptionTransitions` usa registos sintéticos de StoreKit. Cobre Free, beta, subscrição, restauro, cancelamento da renovação, tolerância, expiração, revogação, registo não verificado, catálogo indisponível, renovação e produto errado.

Para validar o comportamento no iOS, usar dados descartáveis e uma configuração StoreKit local no Xcode com o identificador e período acima. Comparar a beta com uma cópia local de teste sem o acesso incluído. Testar a passagem para Free com um cofre partilhado aberto, mais de cinco ficheiros pessoais, uma conversa trancada e uma arquivada. Confirmar que os dados permanecem, o cofre partilhado fecha e o acesso posterior continua sujeito ao PIN. [A Apple descreve o teste de restauro sem compras](https://developer.apple.com/documentation/storekit/testing-restoring-purchases-in-xcode).
