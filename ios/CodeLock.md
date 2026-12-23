# Conteúdos protegidos por código

[#32](https://github.com/eXsoria/XauXat-Next/issues/32) · Referência iOS 0.0.1 (370)

O formato v1 mantém o texto de compatibilidade e o envelope JSON da 370. Em mensagens de texto, o envelope segue em Base64. Para fotos, áudio, vídeo e ficheiros, a legenda de transporte identifica a modalidade e os bytes do ficheiro contêm o envelope. O nome original, a legenda pessoal e a duração pertencem ao conteúdo protegido.

O código escolhido viaja fora do XauXat. A aplicação usa CommonCrypto e CryptoKit localmente. A interface entrega o conteúdo aberto apenas à apresentação autorizada e revoga a autorização ao sair. A camada de acesso não cria ficheiros temporários, não regista mensagens e não guarda o código.

## Tentativas

Cada perfil tem um contador local por envelope, partilhado entre apresentações da mesma mensagem. O Keychain guarda a contagem antes da verificação. Um encerramento inesperado pode consumir uma tentativa. Uma verificação correta limpa o contador. Um registo ilegível ou indisponível impede a abertura.

O esgotamento e a opção de destruição afetam o acesso nesta aplicação e neste dispositivo. Não eliminam cópias noutros dispositivos. A proteção não permite prometer que um destinatário apagou todas as suas cópias.

## Casos de interoperabilidade

[XauCodeTests](HistoryTests/XauCodeTests.swift) inclui dois exemplos sintéticos com código conhecido, gerados com a biblioteca padrão de Node e os campos da 370. O teste de formato compara os bytes canónicos de uma mensagem de texto e de um ficheiro e verifica o contador após serialização. O teste de iOS em Debug verifica as duas aberturas, um código incorreto, isolamento entre perfis, uma alteração na política, o último erro com destruição e a revogação da apresentação. Usa um perfil aleatório descartável e remove apenas os registos desse ensaio.
