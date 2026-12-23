# Mapa de execução

[Issue geral](https://github.com/eXsoria/XauXat-Next/issues/1) · [Marcos](https://github.com/eXsoria/XauXat-Next/milestones) · [Matriz de testes](PARIDADE.md) · [Estimativas](PLANO.md)

Começar em paralelo por [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#4](https://github.com/eXsoria/XauXat-Next/issues/4). As dependências indicam o necessário para fechar cada tarefa. A prioridade P0 indica bloqueio do respetivo marco, P1 indica paridade e P2 é complementar à entrega móvel. As colunas de cobertura usam os identificadores da matriz. O estado atual encontra-se no GitHub.

[Revisão das lacunas](COBERTURA.md) · [Catálogo de casos](casos-referencia.csv)

## [M0 · Fundamentos e viabilidade](https://github.com/eXsoria/XauXat-Next/milestone/1)

A prioridade de implementação é iOS. Usar a [referência 370](PERCURSOS-370.md#relatório-por-ação) sobre o inventário da 368 e testar Tor em laboratório. Retomar o cliente Android numa fase posterior.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#75](https://github.com/eXsoria/XauXat-Next/issues/75) | [Migrar a interface da build 368 para iOS](../ios/README.md) | P1 | Livre | P01 P03 P04 P09 |
| [#2](https://github.com/eXsoria/XauXat-Next/issues/2) | Fixar a versão de referência e inventariar todas as ações acessíveis | P0 | Livre | P01–P17 |
| [#3](https://github.com/eXsoria/XauXat-Next/issues/3) | Definir licenciamento, autoria e condições de utilização da rede | P0 | Livre | P01 P17 |
| [#4](https://github.com/eXsoria/XauXat-Next/issues/4) | Criar o workspace Rust e a integração contínua mínima | P0 | Livre | P17 |
| [#5](https://github.com/eXsoria/XauXat-Next/issues/5) | Definir a API do motor e provar a integração Swift e Kotlin | P0 | [#4](https://github.com/eXsoria/XauXat-Next/issues/4) | P01 P17 |
| [#6](https://github.com/eXsoria/XauXat-Next/issues/6) | Validar Tor obrigatório e falha segura sem acesso direto | P0 | [#4](https://github.com/eXsoria/XauXat-Next/issues/4) | P02 |
| [#7](https://github.com/eXsoria/XauXat-Next/issues/7) | Extrair os primeiros componentes próprios e medir dependências | P1 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2) | P04 P06 P09 |
| [#8](https://github.com/eXsoria/XauXat-Next/issues/8) | Montar o laboratório de interoperabilidade e os testes de referência | P0 | [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#4](https://github.com/eXsoria/XauXat-Next/issues/4) | P02 P03 P05 P06 P07 |
| [#9](https://github.com/eXsoria/XauXat-Next/issues/9) | Rever a viabilidade e recalcular o prazo ao fim de quatro semanas | P0 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#8](https://github.com/eXsoria/XauXat-Next/issues/8), [#65](https://github.com/eXsoria/XauXat-Next/issues/65) | P01–P17 |
| [#65](https://github.com/eXsoria/XauXat-Next/issues/65) | Converter a referência em casos rastreáveis e identificar testes sem equivalente | P0 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#8](https://github.com/eXsoria/XauXat-Next/issues/8) | P01–P17 |

## [M1 · Conversa interoperável](https://github.com/eXsoria/XauXat-Next/milestone/2)

Texto bidirecional entre perfis novos, XauXat e SimpleX, com retoma segura e recibos.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#10](https://github.com/eXsoria/XauXat-Next/issues/10) | Criar armazenamento cifrado para instalações novas | P0 | [#4](https://github.com/eXsoria/XauXat-Next/issues/4) | P01 P09 P15 |
| [#11](https://github.com/eXsoria/XauXat-Next/issues/11) | Implementar o cliente SMP e validar operadores por Tor | P0 | [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#8](https://github.com/eXsoria/XauXat-Next/issues/8) | P02 P03 P05 |
| [#12](https://github.com/eXsoria/XauXat-Next/issues/12) | Implementar o agente e sessões ponta a ponta compatíveis | P0 | [#8](https://github.com/eXsoria/XauXat-Next/issues/8), [#10](https://github.com/eXsoria/XauXat-Next/issues/10) | P03 P05 |
| [#13](https://github.com/eXsoria/XauXat-Next/issues/13) | Criar perfis, endereços, contactos e convites | P0 | [#11](https://github.com/eXsoria/XauXat-Next/issues/11), [#12](https://github.com/eXsoria/XauXat-Next/issues/12) | P01 P03 |
| [#14](https://github.com/eXsoria/XauXat-Next/issues/14) | Gerir fila persistente, recibos e entregas duplicadas | P0 | [#11](https://github.com/eXsoria/XauXat-Next/issues/11), [#12](https://github.com/eXsoria/XauXat-Next/issues/12) | P04 P05 |
| [#15](https://github.com/eXsoria/XauXat-Next/issues/15) | Entregar o primeiro diálogo de texto interoperável | P0 | [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#14](https://github.com/eXsoria/XauXat-Next/issues/14) | P04 P05 |
| [#16](https://github.com/eXsoria/XauXat-Next/issues/16) | Recuperar ligações sem reiniciar circuitos saudáveis | P0 | [#11](https://github.com/eXsoria/XauXat-Next/issues/11), [#14](https://github.com/eXsoria/XauXat-Next/issues/14) | P02 P05 |
| [#17](https://github.com/eXsoria/XauXat-Next/issues/17) | Construir o arranque e o primeiro percurso SwiftUI | P0 | [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#13](https://github.com/eXsoria/XauXat-Next/issues/13) | P01 P02 P03 P04 |
| [#55](https://github.com/eXsoria/XauXat-Next/issues/55) | Fixar a política onion e relay intermédio em todos os perfis e extensões | P0 | [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#11](https://github.com/eXsoria/XauXat-Next/issues/11) | P02 P13 |

## [M2 · Alfa iOS e rede](https://github.com/eXsoria/XauXat-Next/milestone/3)

Grupos, ficheiros, extensões, notificações reais e integração iOS com o motor independente.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#18](https://github.com/eXsoria/XauXat-Next/issues/18) | Construir lista, histórico e compositor de mensagens | P0 | [#15](https://github.com/eXsoria/XauXat-Next/issues/15), [#17](https://github.com/eXsoria/XauXat-Next/issues/17) | P04 P05 |
| [#19](https://github.com/eXsoria/XauXat-Next/issues/19) | Completar as ações e os temporizadores de mensagens | P1 | [#15](https://github.com/eXsoria/XauXat-Next/issues/15) | P04 P05 |
| [#20](https://github.com/eXsoria/XauXat-Next/issues/20) | Implementar grupos, papéis, moderação e permissões | P0 | [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#15](https://github.com/eXsoria/XauXat-Next/issues/15) | P06 |
| [#21](https://github.com/eXsoria/XauXat-Next/issues/21) | Aplicar regras de convite e capacidade dos grupos | P1 | [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#20](https://github.com/eXsoria/XauXat-Next/issues/20) | P03 P06 |
| [#22](https://github.com/eXsoria/XauXat-Next/issues/22) | Transferir ficheiros e multimédia por XFTP através do Tor | P0 | [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#11](https://github.com/eXsoria/XauXat-Next/issues/11), [#12](https://github.com/eXsoria/XauXat-Next/issues/12) | P02 P07 |
| [#23](https://github.com/eXsoria/XauXat-Next/issues/23) | Integrar fotos, vídeo, documentos e extensão de partilha | P0 | [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#22](https://github.com/eXsoria/XauXat-Next/issues/22) | P07 P13 |
| [#24](https://github.com/eXsoria/XauXat-Next/issues/24) | Integrar NTF e APNs com a VPS existente | P0 | [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#11](https://github.com/eXsoria/XauXat-Next/issues/11) | P02 P13 |
| [#25](https://github.com/eXsoria/XauXat-Next/issues/25) | Validar receção em segundo plano e extensão de notificações | P0 | [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#24](https://github.com/eXsoria/XauXat-Next/issues/24) | P02 P08 P13 |
| [#26](https://github.com/eXsoria/XauXat-Next/issues/26) | Qualificar a primeira alfa iOS independente | P0 | [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#19](https://github.com/eXsoria/XauXat-Next/issues/19), [#20](https://github.com/eXsoria/XauXat-Next/issues/20), [#21](https://github.com/eXsoria/XauXat-Next/issues/21), [#22](https://github.com/eXsoria/XauXat-Next/issues/22), [#23](https://github.com/eXsoria/XauXat-Next/issues/23), [#25](https://github.com/eXsoria/XauXat-Next/issues/25), [#55](https://github.com/eXsoria/XauXat-Next/issues/55), [#56](https://github.com/eXsoria/XauXat-Next/issues/56), [#57](https://github.com/eXsoria/XauXat-Next/issues/57), [#62](https://github.com/eXsoria/XauXat-Next/issues/62) | P01–P07 P13 |
| [#56](https://github.com/eXsoria/XauXat-Next/issues/56) | Reparar ligações e mudar o endereço de receção sem perder a conversa | P0 | [#12](https://github.com/eXsoria/XauXat-Next/issues/12), [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#16](https://github.com/eXsoria/XauXat-Next/issues/16) | P02 P03 P05 |
| [#57](https://github.com/eXsoria/XauXat-Next/issues/57) | Aplicar preferências por contacto e grupo e distinguir retenção local de expiração | P1 | [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#19](https://github.com/eXsoria/XauXat-Next/issues/19), [#20](https://github.com/eXsoria/XauXat-Next/issues/20) | P03 P04 P05 P06 |
| [#62](https://github.com/eXsoria/XauXat-Next/issues/62) | Autorizar a extensão de partilha antes de ler o conteúdo e novamente antes do envio | P0 | [#23](https://github.com/eXsoria/XauXat-Next/issues/23), [#25](https://github.com/eXsoria/XauXat-Next/issues/25) | P07 P09 P10 P13 |

## [M3 · Paridade XauXat](https://github.com/eXsoria/XauXat-Next/milestone/4)

Cofres, privacidade, voz, chamadas, personalização e Plus com testes de regressão.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#27](https://github.com/eXsoria/XauXat-Next/issues/27) | Preservar Arquivar, Trancar, ocultação e autenticação local | P0 | [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#18](https://github.com/eXsoria/XauXat-Next/issues/18) | P04 P09 |
| [#28](https://github.com/eXsoria/XauXat-Next/issues/28) | Separar identidades protegidas, disfarce e coação | P0 | [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#27](https://github.com/eXsoria/XauXat-Next/issues/27) | P09 P15 |
| [#29](https://github.com/eXsoria/XauXat-Next/issues/29) | Implementar cofres pessoais, notas e ficheiros | P1 | [#22](https://github.com/eXsoria/XauXat-Next/issues/22), [#27](https://github.com/eXsoria/XauXat-Next/issues/27) | P10 |
| [#30](https://github.com/eXsoria/XauXat-Next/issues/30) | Implementar cofres partilhados e compatibilidade de convites | P0 | [#20](https://github.com/eXsoria/XauXat-Next/issues/20), [#21](https://github.com/eXsoria/XauXat-Next/issues/21), [#29](https://github.com/eXsoria/XauXat-Next/issues/29) | P06 P10 |
| [#31](https://github.com/eXsoria/XauXat-Next/issues/31) | Preservar fotos únicas e visualização por pressão | P0 | [#22](https://github.com/eXsoria/XauXat-Next/issues/22), [#23](https://github.com/eXsoria/XauXat-Next/issues/23), [#27](https://github.com/eXsoria/XauXat-Next/issues/27) | P07 P08 |
| [#32](https://github.com/eXsoria/XauXat-Next/issues/32) | Implementar envelopes por código e limites de tentativas | P0 | [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#12](https://github.com/eXsoria/XauXat-Next/issues/12), [#22](https://github.com/eXsoria/XauXat-Next/issues/22) | P08 P09 |
| [#33](https://github.com/eXsoria/XauXat-Next/issues/33) | Recriar mensagens de voz e transformação de áudio | P1 | [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#22](https://github.com/eXsoria/XauXat-Next/issues/22) | P07 P11 |
| [#34](https://github.com/eXsoria/XauXat-Next/issues/34) | Extrair editor de avatar, stickers, sons e expressões | P1 | [#7](https://github.com/eXsoria/XauXat-Next/issues/7), [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#22](https://github.com/eXsoria/XauXat-Next/issues/22) | P01 P04 P11 |
| [#35](https://github.com/eXsoria/XauXat-Next/issues/35) | Reimplementar chamadas de áudio, WebRTC e CallKit | P0 | [#12](https://github.com/eXsoria/XauXat-Next/issues/12), [#15](https://github.com/eXsoria/XauXat-Next/issues/15), [#16](https://github.com/eXsoria/XauXat-Next/issues/16) | P02 P12 |
| [#36](https://github.com/eXsoria/XauXat-Next/issues/36) | Integrar máscaras de voz em tempo real e rotas de áudio | P1 | [#33](https://github.com/eXsoria/XauXat-Next/issues/33), [#35](https://github.com/eXsoria/XauXat-Next/issues/35) | P11 P12 |
| [#37](https://github.com/eXsoria/XauXat-Next/issues/37) | Preservar Free, Plus e StoreKit sem decisões novas de preço | P1 | [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#17](https://github.com/eXsoria/XauXat-Next/issues/17) | P09 P10 P14 |
| [#38](https://github.com/eXsoria/XauXat-Next/issues/38) | Reintegrar suporte, bloqueios e denúncias via SimpleX | P1 | [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#18](https://github.com/eXsoria/XauXat-Next/issues/18) | P01 P03 P14 |
| [#39](https://github.com/eXsoria/XauXat-Next/issues/39) | Criar exportação, cópia local e restauro entre instalações Next | P1 | [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#22](https://github.com/eXsoria/XauXat-Next/issues/22), [#28](https://github.com/eXsoria/XauXat-Next/issues/28) | P15 |
| [#40](https://github.com/eXsoria/XauXat-Next/issues/40) | Completar definições, localização, acessibilidade e identidade | P1 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#18](https://github.com/eXsoria/XauXat-Next/issues/18) | P01 P04 P17 |
| [#58](https://github.com/eXsoria/XauXat-Next/issues/58) | Separar limpar histórico, apagar conversa e remover contactos com autorização limitada | P0 | [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#27](https://github.com/eXsoria/XauXat-Next/issues/27), [#29](https://github.com/eXsoria/XauXat-Next/issues/29) | P03 P04 P09 P10 |
| [#59](https://github.com/eXsoria/XauXat-Next/issues/59) | Distinguir PIN de arquivo, conversas escondidas e bloqueio individual | P0 | [#27](https://github.com/eXsoria/XauXat-Next/issues/27) | P04 P09 |
| [#60](https://github.com/eXsoria/XauXat-Next/issues/60) | Enviar e receber mensagens em direto sem divulgar rascunhos | P1 | [#15](https://github.com/eXsoria/XauXat-Next/issues/15), [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#19](https://github.com/eXsoria/XauXat-Next/issues/19) | P04 P05 P08 |
| [#61](https://github.com/eXsoria/XauXat-Next/issues/61) | Separar prévias de ligações externas, convites e abertura por URL | P0 | [#13](https://github.com/eXsoria/XauXat-Next/issues/13), [#18](https://github.com/eXsoria/XauXat-Next/issues/18), [#55](https://github.com/eXsoria/XauXat-Next/issues/55) | P02 P03 P05 P08 |
| [#63](https://github.com/eXsoria/XauXat-Next/issues/63) | Definir a transição segura de Plus para Free e testar quotas concorrentes | P0 | [#28](https://github.com/eXsoria/XauXat-Next/issues/28), [#29](https://github.com/eXsoria/XauXat-Next/issues/29), [#30](https://github.com/eXsoria/XauXat-Next/issues/30), [#37](https://github.com/eXsoria/XauXat-Next/issues/37) | P06 P09 P10 P14 |
| [#64](https://github.com/eXsoria/XauXat-Next/issues/64) | Verificar canais, apoio a membros e denúncias de grupo por papel | P1 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#20](https://github.com/eXsoria/XauXat-Next/issues/20) | P06 P14 |

## [M4 · Validação e lançamento iOS](https://github.com/eXsoria/XauXat-Next/milestone/5)

Auditoria, compatibilidade, desempenho, licenças e ensaios de distribuição. A publicação requer decisão própria.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#41](https://github.com/eXsoria/XauXat-Next/issues/41) | Executar a matriz completa de paridade iOS e compatibilidade | P0 | [#26](https://github.com/eXsoria/XauXat-Next/issues/26), [#27](https://github.com/eXsoria/XauXat-Next/issues/27), [#28](https://github.com/eXsoria/XauXat-Next/issues/28), [#29](https://github.com/eXsoria/XauXat-Next/issues/29), [#30](https://github.com/eXsoria/XauXat-Next/issues/30), [#31](https://github.com/eXsoria/XauXat-Next/issues/31), [#32](https://github.com/eXsoria/XauXat-Next/issues/32), [#33](https://github.com/eXsoria/XauXat-Next/issues/33), [#34](https://github.com/eXsoria/XauXat-Next/issues/34), [#35](https://github.com/eXsoria/XauXat-Next/issues/35), [#36](https://github.com/eXsoria/XauXat-Next/issues/36), [#37](https://github.com/eXsoria/XauXat-Next/issues/37), [#38](https://github.com/eXsoria/XauXat-Next/issues/38), [#39](https://github.com/eXsoria/XauXat-Next/issues/39), [#40](https://github.com/eXsoria/XauXat-Next/issues/40), [#58](https://github.com/eXsoria/XauXat-Next/issues/58), [#59](https://github.com/eXsoria/XauXat-Next/issues/59), [#60](https://github.com/eXsoria/XauXat-Next/issues/60), [#61](https://github.com/eXsoria/XauXat-Next/issues/61), [#63](https://github.com/eXsoria/XauXat-Next/issues/63), [#64](https://github.com/eXsoria/XauXat-Next/issues/64), [#65](https://github.com/eXsoria/XauXat-Next/issues/65) | P01–P15 P17 |
| [#42](https://github.com/eXsoria/XauXat-Next/issues/42) | Rever o desenho de segurança e auditar o cliente integrado | P0 | [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#10](https://github.com/eXsoria/XauXat-Next/issues/10), [#12](https://github.com/eXsoria/XauXat-Next/issues/12) | P02 P08 P09 P10 P13 P15 P17 |
| [#43](https://github.com/eXsoria/XauXat-Next/issues/43) | Automatizar compilação e verificar proveniência e licenças | P0 | [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#4](https://github.com/eXsoria/XauXat-Next/issues/4), [#5](https://github.com/eXsoria/XauXat-Next/issues/5) | P17 |
| [#44](https://github.com/eXsoria/XauXat-Next/issues/44) | Medir estabilidade, bateria, latência e utilização de memória | P1 | [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#25](https://github.com/eXsoria/XauXat-Next/issues/25), [#26](https://github.com/eXsoria/XauXat-Next/issues/26) | P02 P04 P05 P07 P11 P12 P13 |
| [#45](https://github.com/eXsoria/XauXat-Next/issues/45) | Preparar identidade Apple, TestFlight e disponibilização do código | P0 | [#3](https://github.com/eXsoria/XauXat-Next/issues/3), [#24](https://github.com/eXsoria/XauXat-Next/issues/24), [#43](https://github.com/eXsoria/XauXat-Next/issues/43) | P01 P13 P17 |
| [#46](https://github.com/eXsoria/XauXat-Next/issues/46) | Decidir a entrada em beta e o lançamento iOS | P0 | [#9](https://github.com/eXsoria/XauXat-Next/issues/9), [#41](https://github.com/eXsoria/XauXat-Next/issues/41), [#42](https://github.com/eXsoria/XauXat-Next/issues/42), [#43](https://github.com/eXsoria/XauXat-Next/issues/43), [#44](https://github.com/eXsoria/XauXat-Next/issues/44), [#45](https://github.com/eXsoria/XauXat-Next/issues/45) | P01–P15 P17 |

## [M5 · Paridade Android](https://github.com/eXsoria/XauXat-Next/milestone/6)

Cliente Android nativo com a mesma cobertura funcional e testes cruzados.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#47](https://github.com/eXsoria/XauXat-Next/issues/47) | Criar aplicação Android e integrar Tor e armazenamento | P0 | [#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#6](https://github.com/eXsoria/XauXat-Next/issues/6), [#10](https://github.com/eXsoria/XauXat-Next/issues/10) | P01 P02 P09 P15 |
| [#48](https://github.com/eXsoria/XauXat-Next/issues/48) | Desenvolver a experiência de conversa em Kotlin e Compose | P1 | [#15](https://github.com/eXsoria/XauXat-Next/issues/15), [#20](https://github.com/eXsoria/XauXat-Next/issues/20), [#21](https://github.com/eXsoria/XauXat-Next/issues/21), [#22](https://github.com/eXsoria/XauXat-Next/issues/22), [#47](https://github.com/eXsoria/XauXat-Next/issues/47) | P01 P03 P04 P05 P06 P07 |
| [#49](https://github.com/eXsoria/XauXat-Next/issues/49) | Garantir notificações e entrega em segundo plano no Android | P0 | [#14](https://github.com/eXsoria/XauXat-Next/issues/14), [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#47](https://github.com/eXsoria/XauXat-Next/issues/47) | P02 P05 P13 |
| [#50](https://github.com/eXsoria/XauXat-Next/issues/50) | Completar funcionalidades próprias no Android | P1 | [#28](https://github.com/eXsoria/XauXat-Next/issues/28), [#30](https://github.com/eXsoria/XauXat-Next/issues/30), [#31](https://github.com/eXsoria/XauXat-Next/issues/31), [#32](https://github.com/eXsoria/XauXat-Next/issues/32), [#33](https://github.com/eXsoria/XauXat-Next/issues/33), [#34](https://github.com/eXsoria/XauXat-Next/issues/34), [#35](https://github.com/eXsoria/XauXat-Next/issues/35), [#36](https://github.com/eXsoria/XauXat-Next/issues/36), [#37](https://github.com/eXsoria/XauXat-Next/issues/37), [#38](https://github.com/eXsoria/XauXat-Next/issues/38), [#39](https://github.com/eXsoria/XauXat-Next/issues/39), [#48](https://github.com/eXsoria/XauXat-Next/issues/48), [#55](https://github.com/eXsoria/XauXat-Next/issues/55), [#56](https://github.com/eXsoria/XauXat-Next/issues/56), [#57](https://github.com/eXsoria/XauXat-Next/issues/57), [#58](https://github.com/eXsoria/XauXat-Next/issues/58), [#59](https://github.com/eXsoria/XauXat-Next/issues/59), [#60](https://github.com/eXsoria/XauXat-Next/issues/60), [#61](https://github.com/eXsoria/XauXat-Next/issues/61), [#63](https://github.com/eXsoria/XauXat-Next/issues/63), [#64](https://github.com/eXsoria/XauXat-Next/issues/64) | P08 P09 P10 P11 P12 P14 P15 |
| [#51](https://github.com/eXsoria/XauXat-Next/issues/51) | Qualificar a distribuição Android e a paridade móvel | P0 | [#42](https://github.com/eXsoria/XauXat-Next/issues/42), [#43](https://github.com/eXsoria/XauXat-Next/issues/43), [#48](https://github.com/eXsoria/XauXat-Next/issues/48), [#49](https://github.com/eXsoria/XauXat-Next/issues/49), [#50](https://github.com/eXsoria/XauXat-Next/issues/50), [#9](https://github.com/eXsoria/XauXat-Next/issues/9) | P01–P15 P17 |

## [M6 · Desktop interno](https://github.com/eXsoria/XauXat-Next/milestone/7)

Substituir a beta interna de Desktop nos sistemas suportados sem reativar o emparelhamento retirado no iPhone.

| Issue | Entrega | Prioridade | Depende de | Cobertura |
|---|---|---|---|---|
| [#52](https://github.com/eXsoria/XauXat-Next/issues/52) | Definir a cobertura da beta interna de Desktop | P2 | [#2](https://github.com/eXsoria/XauXat-Next/issues/2), [#5](https://github.com/eXsoria/XauXat-Next/issues/5) | P16 P17 |
| [#53](https://github.com/eXsoria/XauXat-Next/issues/53) | Integrar a interface Desktop no motor comum | P2 | [#15](https://github.com/eXsoria/XauXat-Next/issues/15), [#16](https://github.com/eXsoria/XauXat-Next/issues/16), [#52](https://github.com/eXsoria/XauXat-Next/issues/52) | P02 P16 |
| [#54](https://github.com/eXsoria/XauXat-Next/issues/54) | Validar pacotes internos e encerrar a dependência do fork | P2 | [#43](https://github.com/eXsoria/XauXat-Next/issues/43), [#53](https://github.com/eXsoria/XauXat-Next/issues/53) | P16 P17 |
