# M1 · Cifra de blocos SMP

[#11](https://github.com/eXsoria/XauXat-Next/issues/11) e [#55](https://github.com/eXsoria/XauXat-Next/issues/55) · P02, P03, P05. O cliente regular usa `tunnel.connect_smp(pin, timeout, ClientCipher::new)` com a funcionalidade [smp-tls](TLS.md). O fornecedor recebe o resultado efémero X25519 e o Finished do cliente após autenticação. Criar uma instância por ligação. Nunca reutilizar o mesmo par de entradas.

A implementação Rust usa o HKDF-SHA512 e o XSalsa20-Poly1305 das bibliotecas RustCrypto. Cada direção tem uma cadeia própria. O codec SMP entrega o bloco interior já preenchido, com 16 368 bytes. A biblioteca antepõe uma etiqueta de autenticação de 16 bytes ao texto cifrado, totalizando 16 384 bytes. O resultado de uma leitura autenticada é entregue ao codec para validar o lote. Falhas de tamanho e autenticação descartam ambas as cadeias. Perante um erro de escrita ou leitura do fluxo, encerrar a ligação e negociar de novo. A proteção deste canal até ao router é distinta da cifra de sessão entre contactos.

## Origem e dependências

Código próprio a partir da semântica da referência simplexmq em `30d3edf`. Ver [inicialização e derivação das cadeias](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Crypto.hs#L1498-L1519), [ordem das direções](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport.hs#L820-L849) e [formato dos blocos](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Transport.hs#L714-L736). Sem código copiado nem primitivas criptográficas próprias.

Dependências RustCrypto do fornecedor, todas MIT ou Apache-2.0, fixadas em [Cargo.lock](../../Cargo.lock) com os pacotes transitivos. Usamos [crypto_secretbox 0.1.1](https://docs.rs/crypto_secretbox/0.1.1), hkdf 0.13.0, sha2 0.11.3 e zeroize 1.9.2. A versão estável do adaptador NaCl usa uma geração anterior de algumas dependências. A política de CI especifica os pares de versões aceites, incluindo a diferença de scripts de compilação de cpufeatures. O fornecedor não acrescenta bibliotecas C.

## Validação local

Após `cargo fetch --locked` executar `cargo test --frozen -p xauxat-transport block_cipher`. Os testes com dados sintéticos incluem quatro vetores de compatibilidade, falha após repetição, alteração de conteúdo, tamanhos inválidos e troca de direção.

Para reproduzir os vetores utilizar Python com cryptography e PyNaCl, fora da aplicação. Os dados são determinísticos e exclusivos do teste. Cada resultado é o resumo SHA-256 de um bloco completo, por ordem de envio e depois de receção do cliente.

```python
import sys
sys.path.insert(0, "lab/mobile")
from smp_box import smp_box
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.hashes import SHA512
from hashlib import sha256
secret, binding = bytes(range(32)), bytes(range(32,64))
keys=HKDF(SHA512(),64,binding,b'SimpleXSbChainInit').derive(secret)
plaintext=b'\x00\x04PING' + b'#' * (16368-6)
for direction in [keys[32:],keys[:32]]:
 for _ in range(2):
  block=HKDF(SHA512(),88,b'',b'SimpleXSbChain').derive(direction)
  direction=block[:32]
  encrypted=smp_box(block[32:64]).encrypt(plaintext,block[64:]).ciphertext
  print(sha256(encrypted).hexdigest())
```

O teste `cargo test --frozen -p xauxat-transport --features smp-tls --test tls authenticated_ping_pong` utiliza sockets estritamente em loopback. Um servidor sintético negocia SOCKS5 e TLS, verifica o PING cifrado e responde com um PONG cifrado pela direção oposta. O cliente verifica a correlação. Faltam os ensaios com Tor, servidor oficial, iPhone e mensagens de aplicação entre clientes.
