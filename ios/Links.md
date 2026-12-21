# Ligações de convite no iPhone

Ensaio de R048 e #61. O [tratamento diferido na build 368](https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/Shared/SimpleXApp.swift#L80) orientou o percurso. O novo código usa apenas os convites sintéticos da sessão atual do Next. Ver [licença de referência](LICENSE.reference).

## Como testar

1. Abrir o Next, configurar um PIN fictício em Privacidade e segurança e criar um código QR privado ou um convite de grupo. Experimentar também com um código de acesso.
2. Escolher Partilhar exemplo e copiar a ligação. O QR continua a conter o identificador local. O leitor aceita tanto esse texto como a ligação inteira.
3. Enviar o Next para segundo plano. No Mac, substituir a ligação abaixo pela que foi copiada e abrir no simulador.

```sh
xcrun simctl openurl booted 'xauxat-next-demo://invite/XAUXAT-DEMO-00000000-0000-0000-0000-000000000000'
```

4. Antes de desbloquear, confirmar que não aparecem detalhes. Introduzir o PIN. Recusar e voltar a abrir a ligação. A recusa não consome o convite. Aceitar, introduzindo o código em separado se necessário. Repetir com um convite revogado ou esgotado.
5. Reabrir com outro perfil selecionado ou desbloquear o ambiente alternativo. O convite da primeira identidade deve ficar indisponível. Mudar de identidade, de ambiente ou voltar ao segundo plano cancela a operação pendente.
6. Terminar o processo e reabrir pela ligação. O primeiro arranque tem de terminar antes de surgir o aviso de indisponibilidade. Os convites não sobrevivem ao fim da sessão.

## Limites

O [plist da aplicação](App-Info.plist) regista exclusivamente `xauxat-next-demo`. A ligação canónica contém apenas o identificador. O Next não pede uma prévia externa, não regista o URL e não consulta a rede. Só há um pedido pendente de cada vez. A seleção do perfil pertence à aplicação. O esquema não autentica a origem.

[Tests/main.swift](Tests/main.swift) verifica a forma exata, a recusa de campos adicionais, o bloqueio, o isolamento de perfis e ambientes, o código obrigatório e o limite de utilização. Abertura via iOS e transições de ciclo de vida precisam de validação no simulador e em aparelho. A integração de convites reais e a retoma persistente ficam para o motor.
