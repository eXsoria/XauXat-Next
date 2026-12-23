# M1 · Gravação do estado de entrega

[Issue 10](https://github.com/eXsoria/XauXat-Next/issues/10) · P01, P09, P15. Extensão do [registo da issue 14](DELIVERY.md). Implementação própria Rust sem novas dependências Cargo.

## Contrato de integração

O limite normal de leitura e gravação do adaptador é `MAX_SEALED`. Uma implementação que autentique estado da aplicação na mesma gravação pode definir `Protection::MAX_CHECKPOINT` para uma dimensão maior e fixa. A conversa direta usa essa extensão para até 303 616 bytes de edições, 159 750 bytes de datas e referências das respostas e 239 882 bytes de [reações e respetiva preferência](../api/CONTACT.md). Reserva ainda 1 040 384 bytes para estado da sessão, credenciais, perfil, referências de envio, proteção contra repetição, confirmação e fila. Os ficheiros independentes de texto dispensam essa extensão.

- Fornecer um diretório privado, estável, exclusivo desta conversa, sem entradas controladas por terceiros, protegido pelo sistema e excluído de backups antes da criação. Todos os escritores têm de respeitar o ficheiro de bloqueio. Nunca remover nem substituir o diretório ou o bloqueio em uso.
- O adaptador de plataforma implementa `Protection` com cifra autenticada, chaves por ambiente e gestão segura de nonces. Tem de autenticar o contexto fornecido, que inclui finalidade, versão do contexto, ambiente, perfil e conversa. A versão do contexto mantém-se para permitir abrir o esquema XDL1 e gravar XDL2 na mesma conversa. O motor não fornece um adaptador por omissão. O limite normal reserva 4 KiB adicionais sobre `MAX_SNAPSHOT_BYTES` para o invólucro cifrado.
- Usar `FileCheckpoint::create` unicamente na criação explícita da conversa. Para reabrir, passar o resultado de `FileCheckpoint::existing` a `Ledger::open`. Ficheiro ausente, autenticação falhada, esquema inválido e chave indisponível impedem a abertura. Nunca recuperar estes erros criando outro registo.
- A gravação sincroniza um temporário no mesmo diretório e substitui o ficheiro atual. Uma interrupção antes da substituição deixa a versão anterior como autoridade. O próximo commit descarta o temporário. Em Unix sincroniza também o diretório. No Windows falta provar durabilidade do nome após perda de energia. Perante resultado indeterminado, parar os trabalhadores, descartar o escritor e reabrir antes de decidir o que fazer.

## Cifra do histórico local

[#10](https://github.com/eXsoria/XauXat-Next/issues/10) · P01, P09, P15. A implementação própria em [history.rs](../api/src/history.rs) liga `FileCheckpoint` à biblioteca [RustCrypto AES-GCM](https://docs.rs/aes-gcm/0.11.1/aes_gcm/). Usar `HistoryCipher::from_key` com uma chave aleatória de 32 bytes, independente por ambiente e exclusiva desta finalidade. O chamador deve obtê-la do armazenamento protegido do sistema e fechar o registo ao trancar o ambiente. Uma chave em falta impede a reabertura. Nunca a substituir automaticamente nem derivar diretamente de um PIN.

O adaptador usa AES-256-GCM, nonce aleatório de 12 bytes fornecido pelo sistema, texto cifrado e etiqueta de 16 bytes, por esta ordem. O contexto de `FileCheckpoint` entra como dados associados. A chave mantida no adaptador usa `Zeroizing`. O texto apresentado e cópias em memória continuam a exigir cuidados de ciclo de vida na aplicação. A cifra local é separada da futura sessão ponta a ponta e não resolve a reposição de uma versão anterior do ficheiro.

Dependências diretas novas `aes-gcm` 0.11.1 e `zeroize` 1.9.2, MIT ou Apache-2.0. O [lockfile](../../Cargo.lock) fixa as transitivas. A política do motor inclui as novas bibliotecas de RustCrypto e o script de compilação de cpufeatures. Rever as atribuições antes de distribuir (#3 e #43).

Executar `cargo test --frozen -p xauxat-api --test sealed_history` após obter as dependências. O ensaio verifica um exemplo gerado de forma independente com Python cryptography e a reabertura de duas conversas sintéticas com chaves distintas, incluindo um envio interrompido. A passagem dos corpos de chat entre perfis é local em memória. Este teste não usa Python durante a execução.

## Evidência e limites

Ao abrir um registo XDL1 ou XDL2, a validação de chaves repetidas usa um conjunto temporário por sentido. O leitor de XDL2 desconta os bytes de texto de cada sentido à medida que avança, sem percorrer todo o histórico a cada linha. O formato em disco e os limites de linhas e bytes mantêm-se. `cargo test --frozen -p xauxat-storage --lib delivery::snapshot` cobre chaves iguais em sentidos opostos, repetições, referências com saltos, capacidade máxima e um byte em excesso com texto UTF-8.

Executar `cargo test --frozen -p xauxat-storage --test checkpoints`. Os testes de ficheiro usam referências opacas a dados sintéticos em memória para exercitar falhas de chave, saturação do limite de leitura, bloqueio, reabertura e interrupção durante a escrita.

O ensaio opcional usa Python 3 e a biblioteca [cryptography](https://github.com/pyca/cryptography) apenas no laboratório. Executar `cargo test --frozen -p xauxat-storage --test checkpoints -- --ignored` com a biblioteca já instalada. Validado em Windows x64, Rust 1.100.1, cryptography 48.0.0. O processo auxiliar usa AES-GCM com uma chave temporária, reabre o ficheiro durante o teste e verifica a recusa de outro perfil e de dados alterados. Só recebe dados sintéticos por pipes locais. Não é distribuído na aplicação.

O adaptador cobre metadados de entrega e texto individual. Ainda falta gerir chaves no iOS, verificar proteção de ficheiros e exclusão de backups em dispositivo, impedir reposição de versões anteriores, ensaiar disco cheio e perda de energia e persistir perfis, sessões e anexos numa transação coerente com as mensagens.
