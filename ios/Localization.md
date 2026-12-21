# Localização da interface iOS

Em 21 de dezembro de 2026 foram adaptados os catálogos `*.lproj/Localizable.strings` da [build 368 do XauXat](https://github.com/eXsoria/XauXat/tree/141caa446145ad76b45135fc78409b5c1901362a/apps/ios) para a aplicação do Next. Mantêm-se os direitos dos respetivos autores e a [licença de referência](LICENSE.reference). A pasta sincronizada do alvo da aplicação contém os recursos.

A seleção abrange 199 rótulos estáticos em 18 idiomas, com 3 482 entradas. Inclui os cinco separadores, ações de conversa, opções de privacidade, definições e botões dos percursos iniciais. As chaves são os textos portugueses da interface. Com um idioma sem a tradução de uma chave, o utilizador continua a ver a versão portuguesa. Em inglês foi preservado o texto de origem ou a substituição explícita do catálogo inglês. Para o separador Grupos foram acrescentados Ryhmät em finlandês e กลุ่ม em tailandês. O filtro de pesquisa Ligações usa traduções de endereços web adaptadas a esse contexto, incluindo Links em inglês e Enlaces em espanhol. Os nomes de contactos, cofres e o conteúdo das conversas ficam fora dos catálogos.

Em R009, Arquivar corresponde a `Hide chat`, Trancar a `Lock`, Destrancar a `Unlock chat` e Bloquear a `Block`. O bloqueio de um contacto tem uma ação própria. A seleção de idioma preserva os identificadores de acessibilidade usados nos testes.

## Verificação

- A partir da raiz, executar `python3 ios/Tests/verify_localizations.py`. Verifica chaves utilizadas, duplicações, campos vazios, separadores e distinção entre ações nos 18 idiomas.
- No Xcode, executar `LocalizationTests`. O teste inicia a app em inglês e português, abre Conversas e desliza uma linha para verificar as duas ações. Os restantes testes usam português de Portugal explicitamente.
- Em dispositivo, confirmar também as opções ao manter premida uma linha, a acessibilidade e o espaço das traduções mais compridas.

Esta transposição é parcial. Faltam textos interpolados, plurais, parte das explicações e alertas de demonstração e a localização da extensão de partilha. A revisão linguística e visual em cada idioma continua em #40.
