# M1 · Leitura local de convites SimpleX

[#13](https://github.com/eXsoria/XauXat-Next/issues/13) e [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P01, P02, P03, P13.

`xauxat_domain::invitation::parse(link, directory)` interpreta um convite de utilização única em memória. Recebe o texto integral da partilha ou do QR. Nunca abrir o URL num browser, resolver nomes por DNS ou incluir o conteúdo em diagnósticos. Os tipos que contêm dados do convite não implementam `Debug`. O chamador continua responsável pelo ciclo de vida e proteção desses dados.

- `Invitation::Full` contém as filas, versões comuns à referência, material público X25519 e X448 em SPKI, eventual proposta SNTRUP761 e dados opacos do cliente. Exige o esquema `simplex:` ou o anfitrião HTTPS `simplex.chat`. Aceita a lista de nomes da autoridade SMP e o parâmetro alternativo `srv`.
- `Invitation::Short` contém o endereço, o identificador e a chave local. Quando o convite só identifica um anfitrião, o leitor recupera a porta, o nome onion e a impressão digital de um diretório local previamente verificado, seguindo a [expansão de endereços predefinidos](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs#L1832-L1864). Nos restantes endereços, a omissão da porta significa 5223. O leitor recusa entradas ambíguas e divergências de porta, endereço onion ou impressão digital. Com diretório vazio, cada rota tem de fornecer o nome onion e a impressão digital explicitamente.
- O resultado conserva apenas um destino onion por servidor. O parser não autoriza acesso a nenhum operador. O agente deve verificar a política de operadores, o circuito Tor, a identidade do servidor e o relay intermédio antes de contactar qualquer destino. A chave do convite curto nunca deve sair do cliente.

## Perfis e limites

Aceita até 16 KiB, 32 parâmetros por camada e oito filas. Rejeita campos duplicados, versões sem interseção, identificadores fora do perfil de 24 bytes, impressão digital fora dos 32 bytes, parâmetros truncados e rotas ambíguas. A referência usa agente 6–8, cliente SMP 1–4 e ratchet 3. As versões devolvidas são candidatas compatíveis com esse perfil. O motor terá de confirmar as versões efetivamente implementadas antes de usar os dados.

A validação é estrutural. A autenticidade das chaves, identidade, verificação do endereço onion, acesso ao diretório real, obtenção e autenticação dos dados do convite curto, consumo único, criação de novas filas, troca de chaves e persistência continuam pendentes. Não suporta endereços de contacto reutilizáveis, outros domínios HTTPS de convite completo nem sintaxe SMP antiga sem versão.

## Origem e testes

Implementação própria sem novas dependências. Consulta da [sintaxe do agente](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/protocol/agent-protocol.md#full-connection-link-syntax), [filas SMP](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/protocol/simplex-messaging.md#out-of-band-messages), [versões e modos](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent/Protocol.hs), [parâmetros de sessão](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto/Ratchet.hs) e [casos de referência](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/tests/AgentTests/ConnectionRequestTests.hs) do SimpleXMQ. Nenhum código ou vetor do cliente de referência foi importado.

Executar `cargo test --frozen -p xauxat-domain --test invitation`. Os seis testes usam dados sintéticos e verificam os dois formatos de convite, a codificação em camadas, compatibilidade de versões, múltiplas filas, diretório local e recusa de dados incoerentes. Falta comparar em dispositivo com convites recém-gerados pelos clientes de referência.
