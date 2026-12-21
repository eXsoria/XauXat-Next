# M1 · Gravação do estado de entrega

[Issue 10](https://github.com/eXsoria/XauXat-Next/issues/10) · P01, P09, P15. Extensão do [registo da issue 14](DELIVERY.md). Implementação própria Rust sem novas dependências Cargo.

## Contrato de integração

- Fornecer um diretório privado, estável, exclusivo desta conversa, sem entradas controladas por terceiros, protegido pelo sistema e excluído de backups antes da criação. Todos os escritores têm de respeitar o ficheiro de bloqueio. Nunca remover nem substituir o diretório ou o bloqueio em uso.
- O adaptador de plataforma implementa `Protection` com cifra autenticada, chaves por ambiente e gestão segura de nonces. Tem de autenticar o contexto fornecido, que inclui finalidade, versão do contexto, ambiente, perfil e conversa. A versão do contexto mantém-se para permitir abrir o esquema XDL1 e gravar XDL2 na mesma conversa. O motor não fornece um adaptador por omissão. O limite do ficheiro é `MAX_SEALED`, que reserva 4 KiB adicionais sobre `MAX_SNAPSHOT_BYTES` para a cifra.
- Usar `FileCheckpoint::create` unicamente na criação explícita da conversa. Para reabrir, passar o resultado de `FileCheckpoint::existing` a `Ledger::open`. Ficheiro ausente, autenticação falhada, esquema inválido e chave indisponível impedem a abertura. Nunca recuperar estes erros criando outro registo.
- A gravação sincroniza um temporário no mesmo diretório e substitui o ficheiro atual. Uma interrupção antes da substituição deixa a versão anterior como autoridade. O próximo commit descarta o temporário. Em Unix sincroniza também o diretório. No Windows falta provar durabilidade do nome após perda de energia. Perante resultado indeterminado, parar os trabalhadores, descartar o escritor e reabrir antes de decidir o que fazer.

## Evidência e limites

Executar `cargo test --frozen -p xauxat-storage --test checkpoints`. Os testes de ficheiro usam referências opacas a dados sintéticos em memória para exercitar falhas de chave, saturação do limite de leitura, bloqueio, reabertura e interrupção durante a escrita.

O ensaio opcional usa Python 3 e a biblioteca [cryptography](https://github.com/pyca/cryptography) apenas no laboratório. Executar `cargo test --frozen -p xauxat-storage --test checkpoints -- --ignored` com a biblioteca já instalada. Validado em Windows x64, Rust 1.100.1, cryptography 48.0.0. O processo auxiliar usa AES-GCM com uma chave temporária, reabre o ficheiro durante o teste e verifica a recusa de outro perfil e de dados alterados. Só recebe dados sintéticos por pipes locais. Não é distribuído na aplicação.

O adaptador cobre metadados de entrega e texto individual. Ainda falta gerir chaves no iOS, verificar proteção de ficheiros e exclusão de backups em dispositivo, impedir reposição de versões anteriores, ensaiar disco cheio e perda de energia e persistir perfis, sessões e anexos numa transação coerente com as mensagens.
