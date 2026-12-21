# Arquitetura e decisões

[Início](../README.md) · [Plano](PLANO.md) · [Mapa das issues](ISSUES.md)

## Desenho proposto

```mermaid
flowchart TD
    I[iOS · SwiftUI e extensões] --> F[API tipada XauXat]
    A[Android · Kotlin Compose] --> F
    D[Desktop · beta interna] --> F
    F --> C[Motor Rust]
    C <--> L[Estado local cifrado]
    C --> T[Tor obrigatório para mensagens]
    T --> M[SMP · SimpleX e Flux]
    T --> X[XFTP · SimpleX e Flux]
    T --> N[NTF · VPS existente]
    N --> P[APNs]
    P --> I
    I --> W[Áudio WebRTC]
    A --> W
    W --> R[Relays de chamadas]
```

O diagrama representa fronteiras lógicas. O APNs entrega notificações através do sistema Apple. A ligação do cliente ao NTF e a recuperação de conteúdo têm de respeitar o Tor. O áudio da chamada é uma exceção controlada, com separação da sinalização e sem acesso direto a mensagens.

## Fronteiras de implementação

| Camada | Responsabilidade | Prova |
|---|---|---|
| Interface nativa | Navegação, gestos, acessibilidade, biometria, permissões, multimédia e integração de sistema | Ecrãs com dados sintéticos e sem classes ou comandos do cliente herdado |
| API comum | Operações tipadas, eventos ordenados, erros seguros, cancelamento e versão | Testes de concorrência em Swift e Kotlin, contrato validado à compilação |
| Domínio | Contactos, grupos, direitos de envio, convites, mensagens, cofres e estados de entrega | Mesmo resultado nas duas plataformas e para eventos adversos ou fora de ordem |
| Agente | Compatibilidade de sessões, filas, subscrições, recuperação e integração de bibliotecas criptográficas | Vetores de interoperabilidade e trocas bidirecionais com os clientes de referência |
| Transporte | SMP, XFTP, NTF, política de rotas e validação de identidade de servidores | Sem acessos de mensagem diretos após falha do circuito, inclusive nas extensões |
| Persistência | Transações, chaves por ambiente, índices, ficheiros, bloqueios e evolução de esquema | Interrupções recuperáveis, disfarce isolado, backup automático excluído e portabilidade Next |

### D01 · Cliente independente

Desenvolver um motor próprio que implemente as [especificações de transporte](https://github.com/simplex-chat/simplexmq/tree/stable/protocol) e o [protocolo de chat](https://github.com/simplex-chat/simplex-chat/blob/master/docs/protocol/simplex-chat.md). Usar bibliotecas mantidas para as primitivas criptográficas. Não criar um protocolo alternativo nem adaptar a rede às nossas necessidades. Tratar a implementação anterior como referência de comportamento. Avaliar a origem dos componentes próprios antes de os extrair. O resultado não deve depender das vistas, modelos, motor ou pontes do fork.

### D02 · Rede, Tor e chamadas

Um único ponto de decisão permite tráfego de mensagens depois de validar o Tor. O gestor nativo fornece a porta local ativa e anuncia invalidações. Preservar a configuração gerida com SOCKS local por processo, onion obrigatório e relay intermédio SMP em modo sempre. Validar o comportamento de allowProtected separadamente. Esta opção não autoriza desligar o Tor. Ver [#55](https://github.com/eXsoria/XauXat-Next/issues/55). Retomar sessões saudáveis, coalescer alterações de rede e repetir com espera limitada. Renovar subscrições quando necessário e reconciliar a fila antes de repetir envios. Nunca reenviar cegamente por ausência de recibo.

Preservar chamadas de áudio com relay WebRTC, seleção de dispositivos, máscaras e CallKit. Tratar qualquer modo de diagnóstico do cliente antigo isoladamente. Verificar no laboratório que a rota de áudio não é reutilizada para mensagens ou anexos.

### D03 · Identidade e notificações

Manter a VPS NTF atual, o endereço onion configurado de forma segura e o contacto de suporte existente. Não criar SMP, XFTP ou rede privada. Não replicar credenciais APNs no projeto. Usar ambientes de teste isolados. A app e as extensões têm de coordenar propriedade do estado para não consumir o mesmo evento duas vezes. Validar o custo de iniciar Tor na extensão e o comportamento quando o tempo terminar. O Android terá uma estratégia nativa validada com as restrições de bateria.

### D04 · Dados e compatibilidade

Um perfil novo é o ponto de partida. Não importar a base, a fila ou a sessão antiga. Testar atualização de esquemas do próprio Next e recuperação de exportações Next com perfis descartáveis. Não executar duas instâncias online com a mesma identidade. Preservar os contratos de rede já usados pelo XauXat, incluindo `membersCanSend`, `sharedVault`, `xauxat.image` e envelopes de conteúdo por código. Não apresentar proteção inexistente ao interagir com clientes sem suporte.

### D05 · Decisões ainda abertas

| Escolha | Como decidir |
|---|---|
| UniFFI ou interface C pequena | Medir tamanho, cancelamento, diagnóstico e custo de manutenção em ambas as plataformas |
| Biblioteca de persistência e Tor no Android | Validar licença, suporte, desempenho real, manutenção e limites do sistema |
| [Fontes por build](LICENCAS.md) | Confirmar acesso público à revisão exata pela app, integridade do pacote, licenças de terceiros e termos dos operadores |
| Compras na versão de lançamento | Manter os comportamentos de teste identificados e não fixar preços ou produtos novos |
| Políticas de acessibilidade e desempenho | Recolher valores de referência e testar em equipamentos representativos |

Registar cada escolha no repositório com motivo, alternativas consideradas, testes de suporte, consequências e issue. Qualquer alteração às decisões de produto deve ser explícita.
