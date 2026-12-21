# Histórico privado no iPhone

[#5](https://github.com/eXsoria/XauXat-Next/issues/5), [#10](https://github.com/eXsoria/XauXat-Next/issues/10) e [#18](https://github.com/eXsoria/XauXat-Next/issues/18) · P01, P04, P09, P15.

Código Swift próprio para a [ABI v2](../lab/mobile/XauChat.h). A aplicação usa Foundation, CryptoKit, UIKit e Security do SDK do iOS. A extensão de partilha não recebe a chave nem a biblioteca Rust.

## Compilação

Na raiz, com Xcode 26, Rustup e Cargo disponíveis, preparar a cache de dependências antes de abrir o projeto.

```sh
rustup toolchain install 1.100.1 --profile minimal --target aarch64-apple-ios,aarch64-apple-ios-sim,x86_64-apple-ios
cargo +1.100.1 fetch --locked
```

A fase de compilação da aplicação usa [build-engine.sh](build-engine.sh) para produzir uma biblioteca estática por arquitetura. As dependências Rust permanecem congeladas. A fase precisa de ler a cache local do Cargo e os fontes do workspace fora de `ios`. A configuração de sandbox de scripts está desativada apenas no alvo principal. A CI também prepara o simulador Intel.

No Xcode, escolher um simulador de iPhone, esquema XauXatNext e executar HistoryTests. O teste hospedado cria um âmbito aleatório no contentor de demonstração e usa o Keychain real do sistema. Verifica fila, bloqueio, leitura após reabertura, proteção do ficheiro, exclusão de backup, perda da chave e criação interrompida. Só elimina a chave e a pasta do âmbito de teste. Validar também num dispositivo físico o bloqueio do aparelho e o conteúdo de uma cópia de segurança antes da distribuição.

## Integração

O chamador deve manter três UUIDs estáveis para ambiente, perfil e conversa. Criar uma instância de `XauHistory`, chamar `unlock()` após autorização da interface em primeiro plano e `create()` apenas para uma nova conversa. A chamada `messages()` lê uma conversa existente. A chamada `enqueue(_:)` grava em fila local. Não há transporte de mensagens neste adaptador.

O identificador do Keychain e da pasta é o resumo dos três UUIDs. Uma chave aleatória por âmbito fica no Keychain com `WhenUnlockedThisDeviceOnly` e sincronização desativada. Uma criação interrompida antes da publicação do primeiro ficheiro permite retomar a criação explícita com a mesma chave pendente. Se já existir histórico, nunca o recriar por falha de abertura. Perante `refreshRequired`, desbloquear e reler antes de tomar decisões. Não repetir automaticamente o envio.

Se a criação for interrompida entre a publicação de `current` e a atualização do Keychain, a primeira reabertura autenticada confirma o marcador antes de ler ou enfileirar texto. Se a atualização falhar, a operação é recusada. Depois da confirmação, perder o ficheiro não permite criar um histórico vazio com a mesma chave.

Um ator de trabalho serializa a abertura e fecha o registo Rust após cada operação. Perder o primeiro plano ou a disponibilidade dos dados protegidos revoga o acesso. Uma escrita já iniciada pode terminar. O chamador deve invocar `lock()` ao mudar de identidade e remover as próprias cópias de texto, inclusive ao suspender. Esta alteração introduz o adaptador e os testes. O compositor de demonstração continua a usar o seu próprio modelo até à integração posterior.
