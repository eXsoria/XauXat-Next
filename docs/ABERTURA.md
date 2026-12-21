# Abertura do repositório em 21 de dezembro de 2026

A revisão de referência da `main` era [0eea9d4](https://github.com/eXsoria/XauXat-Next/tree/0eea9d4703e7cc1467038534634acef897d9adae). A auditoria cobriu todas as referências anunciadas pelo GitHub nessa altura, incluindo as que não pertenciam à árvore da `main`. As 104 referências remotas voltaram a ser comparadas com o espelho imediatamente antes de tornar o repositório público. A leitura anónima da página do projeto e da revisão exata foi confirmada após a abertura.

| Área | Verificação |
| --- | --- |
| Histórico Git | Espelho integral, `git fsck`, 50 branches, 54 referências de PRs, 192 commits e 710 conteúdos distintos de ficheiros, incluindo versões substituídas e eliminadas |
| Segredos e privacidade | Gitleaks 8.30.1 sobre o histórico completo, objetos extraídos e conteúdo associado no GitHub. Revisão adicional de padrões de credenciais, endereços, dados pessoais e metadados. Sem ocorrências de segredos detetadas nos três relatórios |
| GitHub | 115 issues e PRs em conjunto. Verificação de comentários, reviews, alterações de texto disponíveis, eventos, referências a commits e ligações |
| Actions | 247 execuções e 248 tentativas. Revisão dos registos disponíveis, oito artefactos de teste, incluindo capturas e vídeos com dados sintéticos, e das versões dos workflows e scripts |
| Recursos e licenças | Comparação de 42 conteúdos gráficos distintos com o XauXat de referência e os recursos do SimpleX. Revisão das adaptações Swift, traduções e avisos. Ver [origens da interface](../ios/NOTICE.md) |

Para identificar o conjunto original, o SHA-256 da saída de `git show-ref` no espelho com finais de linha LF era `4f731fa6b1bc42b22af8081a69b84ab965e7fb3414201d17bc953ed0af96b289`. As referências de um clone feito mais tarde podem ser diferentes. Os dados brutos da auditoria não integram a aplicação nem este repositório.

Não foram identificados impedimentos concretos à abertura nem foi necessário reescrever o histórico. Não é possível certificar a ausência absoluta de informação sensível, recuperar objetos que o servidor já não disponibilizava ou inferir titularidade apenas por comparação de ficheiros. A auditoria também não certifica builds futuras.

A publicação do repositório e a escolha da licença foram decisões distintas. O [PR de licenciamento](https://github.com/eXsoria/XauXat-Next/pull/117) aplicou a [AGPLv3](../LICENSE) ao código do projeto. Antes de distribuir, verificar as [condições dos operadores](LICENCAS.md), o conteúdo do arquivo, as fontes da revisão e o resultado do [ensaio em dois dispositivos](../ios/Paired.md#ensaio-autorizado).
