# M0 · Direitos, rede e fontes por versão

[Issue 3](https://github.com/eXsoria/XauXat-Next/issues/3) · [P01 e P17](PARIDADE.md) · [Entrega](ENTREGA.md) · Revisão documental de 21 de dezembro de 2026

**Estado atual.** O [repositório](https://github.com/eXsoria/XauXat-Next) é público. O código do Next usa a [GNU AGPLv3](../LICENSE) (`AGPL-3.0-only`). As dependências mantêm as respetivas licenças. A licença do código não concede direitos sobre marcas, logótipos ou recursos gráficos. Consultar os [avisos de iOS](../ios/NOTICE.md).

A validação é feita por build, incluindo betas. Até verificar o acesso às fontes pela app e as condições dos operadores, manter os ensaios em laboratório isolado com dados sintéticos. A publicação das fontes não ativa servidores nem autoriza a distribuição de binários.

## 1. Triagem antes de importar material

| Material | Decisão de engenharia | Prova a guardar |
|---|---|---|
| Código e arte originais da equipa | Usar após confirmar direitos da contribuição e dependências | Autor, revisão, titular, base de autorização, licença de distribuição e crédito |
| Protocolo | Implementar as funções das [especificações de transporte](https://github.com/simplex-chat/simplexmq/tree/stable/protocol) e de [chat](https://github.com/simplex-chat/simplex-chat/blob/master/docs/protocol/simplex-chat.md) com código próprio | Revisões consultadas e ensaios de interoperabilidade. Não transferir texto, exemplos ou implementações sem verificar os direitos |
| Módulo do XauXat antigo | Avaliar cada origem. Um prefixo XauXat ou um ficheiro novo no Git não prova titularidade independente | Histórico, partes herdadas, licenças de terceiros, alterações e datas, dependências e avisos preservados. Ver [inventário](inventario.csv) |
| Código SimpleX Chat ou SimpleXMQ | Manter fora do produto independente. Pode servir de referência em laboratório isolado. Uma adaptação requer avaliação AGPLv3 antes da integração | Registar qualquer reutilização, ainda que parcial. A forma de empacotamento não dispensa rever a obra resultante |
| Ícones, ilustrações, desenhos, capturas e imagens de testes do SimpleX | Excluir do Next e das suas publicações, salvo permissão escrita que cubra o uso concreto | [Licença dos recursos](https://github.com/simplex-chat/simplex-chat/blob/stable/assets/ASSETS_LICENSE.md). A exceção de distribuição da aplicação intacta não abrange o Next |
| Nome e logótipo | Identidade XauXat. Referência textual de compatibilidade e aviso de utilização da rede. Não insinuar afiliação, usar o logótipo ou anunciar com a marca sem autorização aplicável | [Política de marca](https://github.com/simplex-chat/simplex-chat/blob/stable/docs/TRADEMARK.md), revisão de nome, ecrãs, descrição da loja e campanhas |
| Bibliotecas Rust, dependências transitivas, Tor, codecs, modelos de voz, sons e tipos de letra | Rever por versão e plataforma, incluindo dependências nativas e recursos incorporados | Origem e revisão fixa, licença completa, limites de distribuição, avisos e localização da cópia no pacote. Avaliar código, pesos e dados separadamente |

**Ficha por componente.** Registar no PR o nome, caminho, produto e plataforma, URL e revisão imutável, titular e autor, licença e exceções, alterações com data, ficheiros de atribuição, obrigações sobre fontes e decisão fundamentada. Uma origem ou autorização em falta mantém o componente fora do pacote até ser esclarecida. Gerar o inventário e os avisos da versão em [#43](https://github.com/eXsoria/XauXat-Next/issues/43).

**Exemplos reais a verificar na extração.** Na [referência 368](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a), o código de áudio em tempo real inclui partes de RTCAudioDevice de Yury Yaroshevich, 2022, [aviso MIT](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/docs/xauxat/THIRD_PARTY_NOTICES.md). O [aviso MIT do LLVC](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/Views/Call/LLVC-LICENSE.txt) identifica Koe AI, 2023. Se utilizados, incluir os textos integrais aplicáveis no pacote e nos créditos. Estes avisos não resolvem por si sós os direitos de todo o ficheiro Swift ou dos pesos distribuídos.

## 2. Escolha do ambiente e consentimento

As [condições dos operadores, secções Conditions of Use e 3rd party client applications](https://simplex.chat/privacy/) abrangem o acesso à infraestrutura dos operadores predefinidos, mesmo quando o endereço não aparece na lista inicial do Next. Não presumir exceção para protótipos, testes, convites ou acesso via Tor.

### Percurso do laboratório isolado

1. Usar testes em memória ou serviços efémeros em loopback, sem operadores públicos, sem VPS de produção, APNs real ou pares externos. Fixar versões e usar perfis independentes descartáveis. Não distribuir builds a terceiros nesta etapa.
2. Desativar listas de servidores reais e impedir tráfego de saída no ambiente, incluindo DNS e destinos recebidos de contactos. Ensaiar a interface Tor com um substituto local controlado. Isso não prova roteamento Tor real. Um interlocutor que não permita isolamento fica pendente em [#8](https://github.com/eXsoria/XauXat-Next/issues/8).
3. Confirmar no registo do laboratório que não houve saída externa, descartar os perfis e guardar apenas versões, estados e resultados sanitizados. Se a prova de isolamento faltar, repetir em ambiente preparado. Antes de um ensaio externo, avaliar autorização escrita dos intervenientes ou completar as condições de acesso aplicáveis.

### Antes de ativar um operador em [#17](https://github.com/eXsoria/XauXat-Next/issues/17)

| Verificação | Comportamento e evidência necessários |
|---|---|
| Entrada | Aviso proposto «O XauXat é uma aplicação independente para utilizar a rede SimpleX.» Mostrar operadores, termos e fontes antes do acesso. Aplicar idade mínima de 13 anos e requisitos locais de consentimento parental quando superiores |
| Consentimento | Exigir aceitação das mesmas condições antes do primeiro pedido. Registar localmente a versão e os operadores aceites. Recusa, ausência de aceitação ou mudança para operador não aceite impedem o acesso, inclusive por extensões, links, ficheiros e tarefas em segundo plano |
| Alterações | Mostrar novas versões e recolher nova aceitação. A política prevê revisão e aceitação em 30 dias. Como opção de implementação conservadora, suspender acesso quando se deteta uma revisão por aceitar |
| Compatibilidade | Verificar em cada lançamento e periodicamente no uso continuado a compatibilidade com especificações de há **no máximo um ano**. Registar revisão, data, versão do cliente oficial e prova por camada. Não confundir data do ensaio com data da especificação. Para documento antigo ainda vigente, documentar a situação e obter esclarecimento antes de assumir conformidade |
| Limites e usos | Comparar limites, regras e restrições da revisão oficial com o Next para mensagens, anexos, grupos e frequência de pedidos, incluindo casos de fronteira. Mensagens entre utilizadores. Eventuais bots apenas identificados e a pedido. Não cobrar pela infraestrutura pública, perturbar o serviço ou recolher dados dos utilizadores |
| Privacidade | Sem rastreio ou analítica. Não comprometer a cifra ponta a ponta. Exigir consentimento explícito para transmissões não necessárias às comunicações. Testar Tor obrigatório, inclusive quando falha, independentemente do consentimento |
| Código | Oferecer acesso pela interface à fonte correspondente. Quando incorpora código SimpleX, os termos exigem AGPLv3. Para implementação independente, exigem uma licença livre e aberta amplamente reconhecida. Registar avaliação das licenças das dependências em ambos os casos |

A lista operacional acompanha os termos integrais. Validar também regras específicas dos operadores escolhidos e rever mudanças de condições antes de cada acesso novo. A revisão 3 de chat de 17/12/2026 é um ponto de partida documental. Permanecem por provar as versões e os limites implementados de chat, agente, SMP, XFTP e NTF.

## 3. Fontes públicas por build

A [AGPLv3](https://github.com/simplex-chat/simplex-chat/blob/stable/LICENSE) distingue trabalho privado sem entrega (§2), preservação de avisos e entrega de versões modificadas (§§4–5), código objeto e fonte correspondente (§§1 e 6), restrições adicionais (§10) e oferta de fontes a utilizadores remotos de versões modificadas que admitam essa interação (§13). Na VPS NTF mantida pela Exsoria, rever separadamente a oferta efetiva da fonte da [variante instalada](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/server/ntf/README.md), incluindo modificações. Acesso à rede e entrega de uma cópia são verificações distintas.

1. Verificar a compatibilidade das condições de cada loja e do TestFlight com a licença, os avisos de terceiros e a modalidade de entrega. Avaliar termos adicionais e informação de instalação quando aplicável. Não copiar uma exceção de loja de outro projeto.
2. Fixar a revisão pública usada para compilar. No [protótipo iOS](../ios/Prototype.md), `XauAccess.json` associa versão e build ao endereço `https://github.com/eXsoria/XauXat-Next/tree/<SHA completo da revisão>`. O [verificador](../ci/check_ios_access.py) compara o endereço com a revisão prevista. Um link para `main` pode passar a apontar para outro código.
3. Preparar o pacote de fontes por versão, build e plataforma. Incluir alterações, licenças, créditos, manifestos, ficheiros de versões fixas, definições de interfaces e scripts e instruções necessários à compilação e instalação. Explicar como gerar os recursos de configuração sem segredos nem perfis reais. Após autorização, disponibilizar o pacote, a revisão e a soma SHA-256 num endereço estável, sem conta, pagamento ou convite. Quando aplicável o §6(d), dar acesso equivalente e instruções claras junto da oferta do binário.
4. Antes da distribuição ou do acesso aos operadores, conforme o primeiro evento aplicável, abrir **Consultar o código desta versão** antes de aceitar os termos e **Código desta versão** no menu da [conversa por convite](../ios/Paired.md). Confirmar sem sessão GitHub a mesma revisão em ambos os percursos. Verificar a identificação da versão, build, créditos e acesso ao pacote. Conferir o SHA-256 e repetir a compilação a partir do pacote num ambiente limpo. Guardar os resultados por plataforma.
5. Se o pacote estiver ausente, privado, incompleto ou divergente, reter a entrega e o acesso aos operadores até corrigir. Conservar os pacotes anteriores. Verificar os resultados em [#45](https://github.com/eXsoria/XauXat-Next/issues/45).

## 4. Ensaio local reproduzível

Executar na raiz com Python 3.10 ou superior, sem rede e sem dependências externas.

```sh
python -B -m unittest discover -s tools/compliance -p "test_*.py" -v
```

Os casos sintéticos em [test_policy.py](../tools/compliance/test_policy.py) exercitam a triagem de evidências em [policy.py](../tools/compliance/policy.py). Um resultado sem lacunas apenas indica que as declarações simuladas satisfazem as regras verificadas. A ferramenta não contacta operadores, inspeciona binários, avalia titularidade, concede autorização nem substitui testes na app e revisão jurídica.
