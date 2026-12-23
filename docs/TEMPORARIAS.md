# Mensagens temporárias em conversas diretas

## Preferências do contacto

O XauXat 0.0.1 (370, `b69f3e3b`) envia `userProfileDirect` com as preferências completas, tanto no perfil habitual como no incógnito. A configuração de origem envia `preferences.timedMessages.allow = "yes"` sem duração. É possível reconhecer esse consentimento sem exigir a configuração prévia de uma duração para a conversa. Uma duração positiva em `ttl` é expressa em segundos.

O Next conserva no registo cifrado do contacto três estados distintos.

* `yes` e `always` indicam que o contacto permite mensagens temporárias, com ou sem duração sugerida.
* `no` impede o envio temporário. Uma preferência malformada também impede o envio.
* Sem preferência anunciada, incluindo nos registos de versões anteriores, o suporte fica por confirmar. Um cliente antigo poderia ignorar o prazo. É necessário receber um perfil completo com autorização antes de enviar uma mensagem temporária.

A confirmação inicial e cada `x.info` autenticado atualizam a preferência. Uma atualização completa que retire o campo volta ao estado desconhecido. O registo dos identificadores de perfil impede que um reenvio já processado desfaça uma recusa. A preferência é independente da fotografia, do nome e das reações.

Referências de interoperabilidade da 370 em `src/Simplex/Chat/` incluem `Types.hs` (`userProfileDirect`, `contactUserPreferences`), `Types/Preferences.hs` (`defaultChatPrefs`, `toChatPrefs`) e `Library/Subscriber.hs` (`processContactProfileUpdate`). Os testes usam apenas perfis sintéticos.
