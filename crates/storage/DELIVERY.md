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

## Texto de conversa individual

`enqueue_text` grava a chave, o texto UTF-8 e o estado de saída numa única operação. `receive_text` faz o mesmo para texto recebido e autenticado. O gestor só deve confirmar uma receção após sucesso. Uma repetição exata devolve `Ok(false)`. Uma chave recebida com conteúdo diferente ou antes guardada sem texto devolve `Error::Duplicate` e preserva o original. A chave pode coincidir entre sentidos.

`history` devolve as mensagens com texto por ordem de gravação local, com o estado corrente de cada envio e `None` para cada receção. A ordem local não determina a hora de envio pelo interlocutor. Mensagens antigas sem texto continuam acessíveis por `incoming` e `outgoing`. Para texto, usar as novas operações desde a primeira gravação.

## Contrato de armazenamento e limites

`Checkpoint` recebe um registo local versionado em memória. O adaptador tem de garantir isolamento exclusivo, autenticação e cifra antes de gravar, escrita atómica e leitura limitada. Uma escrita recusada preserva a versão anterior. Se o resultado for indeterminado, descartar a instância e reabrir. Um registo ausente só pode iniciar uma conversa nova.

O formato de metadados XDL1 admite até 41 992 bytes (`MAX_V1_SNAPSHOT_BYTES`). A primeira gravação com texto passa a XDL2. O novo registo preserva as duas tabelas antigas e acrescenta os textos com a direção, posição na tabela e comprimento. Uma versão desconhecida ou dados inválidos impedem a abertura. Os leitores antigos recusam XDL2.

Cada sentido aceita 1024 registos e até 1 MiB de texto no conjunto. O leitor aceita os ficheiros das versões anteriores. Se a conversa ultrapassar os limites antigos, não é possível reabri-la com uma versão que só reconhece 256 entradas ou 512 KiB por sentido. O limite local por mensagem é de 1 a 16 384 bytes UTF-8. O transporte tem de aplicar os seus próprios limites antes de enfileirar. Dimensionar as leituras com `MAX_SNAPSHOT_BYTES` e reservar espaço adicional para a cifra. Enquanto não houver retenção, a saturação recusa novas entradas sem perder as antigas. Cada alteração regrava a conversa completa.

Executar `cargo test --frozen -p xauxat-api --test delivery` e `cargo test --frozen -p xauxat-storage`. Os testes usam dados sintéticos e cobrem interrupção antes e depois da confirmação, reabertura, ordem de recibos, duplicados, falhas de escrita, capacidade máxima e rejeição de esquema inválido. Ver também o [ensaio de cifra em disco](CHECKPOINTS.md).

Ficam pendentes a gestão de chaves de produção (#10), a transação conjunta com o estado da sessão (#12), a correspondência entre resultados SMP e tentativas (#11), a retenção, a integração com a interface e a prova de receção offline entre dispositivos. Não gravar este formato diretamente em disco.
