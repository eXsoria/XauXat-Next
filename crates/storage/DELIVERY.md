# M1 · Estado de entrega por conversa

[Issue 14](https://github.com/eXsoria/XauXat-Next/issues/14) · P04 e P05. Implementação própria em Rust. A API Rust expõe `delivery::Ledger` separadamente da fila volátil e dos tickets de laboratório da ABI v1.

Uma instância usa um único escritor por conversa, perfil e ambiente. A camada de sessão fornece chaves opacas estáveis por mensagem e direção. A mesma mensagem tem de produzir a mesma chave nas repetições, incluindo depois de reiniciar. Só aceitar dados previamente autenticados e associados à conversa correta.

| Evento | Resultado gravado |
|---|---|
| Enfileirar | `Queued` por ordem de inserção |
| Iniciar | `Sending` antes de devolver a tentativa ao transporte |
| Confirmação do serviço | `Accepted`, ainda sem prova de entrega ao destinatário |
| Falha comprovadamente anterior ao envio | `Rejected`. Apenas aqui `retry` pode voltar a enfileirar |
| Timeout, suspensão ou reinício durante envio | `Uncertain`. Aguardar recibo ou recuperar a tentativa com `pending_confirmation` para reconciliar com evidência conclusiva |
| Recibo do destinatário | `Delivered` ou `Read`, sem regressão por eventos atrasados |
| Receção | Uma entrada por chave, incluindo depois de reiniciar. Reconstruir a lista com `incoming` antes de apresentar novidades |

O gestor deve parar os trabalhadores antes de chamar `interrupt` e só iniciar novos envios após sucesso. Uma tentativa anterior ao reinício ou a uma repetição não pode concluir a nova. A API não decide se o protocolo consegue fornecer confirmação conclusiva. Na ausência desta, manter a incerteza.

## Contrato de armazenamento e limites

`Checkpoint` recebe um registo local versionado em memória. O adaptador tem de garantir isolamento exclusivo, autenticação e cifra antes de gravar, escrita atómica e leitura limitada. Uma escrita recusada preserva a versão anterior. Se o resultado for indeterminado, descartar a instância e reabrir. Um registo ausente só pode iniciar uma conversa nova. O formato aceita até 256 entradas em cada direção (MAX_SNAPSHOT_BYTES = 10 504 bytes antes da cifra). Enquanto não houver retenção, a saturação recusa novas entradas sem perder as antigas.

Executar `cargo test --frozen -p xauxat-api --test delivery` e `cargo test --frozen -p xauxat-storage`. Os testes usam apenas identificadores sintéticos e um adaptador em memória. Incluem interrupção antes e depois da confirmação, reabertura, ordem de recibos, duplicados, falhas de escrita e rejeição de esquema inválido.

Ficam pendentes a persistência cifrada (#10), a transação conjunta com conteúdo e estado da sessão (#12), a correspondência entre resultados SMP e tentativas (#11), a retenção, a integração com a interface e a prova de receção offline entre dispositivos. Não gravar este formato diretamente em disco.
