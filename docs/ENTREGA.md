# Critérios de entrega

[Início](../README.md) · [Matriz de paridade](PARIDADE.md) · [Marcos](https://github.com/eXsoria/XauXat-Next/milestones)

## Desenvolvimento privado e acesso à rede

Consultar o [dossiê de materiais, operadores e fontes por versão](LICENCAS.md) para a triagem de origem, o percurso de laboratório isolado e os cenários de aceitação de P01 e P17.

O repositório mantém-se privado. A visibilidade do GitHub e as obrigações de licenciamento têm de ser tratadas em separado. O objetivo é um cliente open source. A proposta inicial é AGPLv3, sujeita à análise de origem e dependências da [issue 3](https://github.com/eXsoria/XauXat-Next/issues/3). A licença final do projeto ainda não foi adotada.

- Antes de usar operadores predefinidos, verificar as [condições para clientes de terceiros](https://simplex.chat/privacy/). Estas exigem disponibilizar código sob licença aberta através da interface, mesmo para uma implementação independente. Se for usado código SimpleX aplicam-se as condições específicas da AGPLv3. Verificar aviso sobre a rede, aceitação dos termos antes do acesso, regras e limites equivalentes, usos admitidos, marca e especificações de há menos de um ano.
- Enquanto o modelo de acesso não estiver validado, usar testes locais, simulações e ambientes expressamente autorizados. Não assumir que um repositório privado satisfaz a obrigação de disponibilizar as fontes.
- Antes de distribuir uma build, incluindo a testers, rever requisitos de [AGPLv3](https://github.com/simplex-chat/simplex-chat/blob/stable/LICENSE), licenças de terceiros e regras da plataforma. Propor um canal de publicação de código correspondente por versão e testar o acesso pela app. A decisão de publicação exige autorização própria.
- Cada componente adaptado precisa de referência à origem, titulares, licença, avisos e dependências. Usar apenas recursos próprios ou autorizados. Não presumir que o material gráfico do cliente oficial tem a licença do código.

## Checklist por candidato

- [ ] Identificar revisão, configuração, toolchain, versões dos protocolos e artefactos correspondentes. Confirmar que não existem bibliotecas do cliente antigo.
- [ ] Reproduzir a compilação sem segredos de assinatura. Verificar inventário de componentes, avisos, acesso às fontes, marca e privacidade.
- [ ] Executar a matriz da plataforma com instalações novas e dados sintéticos. Anotar versão, cenário, resultado e prova sanitizada.
- [ ] Verificar Tor sem fallback em mensagens e ficheiros, notificações em segundo plano, integridade da fila e separação da rota de áudio.
- [ ] Confirmar a proteção de prévias, cofres, perfis, ficheiros, Keychain ou Keystore, registos e backups. Ensaiar limpeza destrutiva apenas em aparelhos de laboratório.
- [ ] Recolher medições de bateria, memória, abertura, entrega e reconexão em condições comparáveis à referência.
- [ ] Concluir revisão independente e confirmar correções. Não distribuir com falhas críticas de perda de dados, confidencialidade, integridade ou compatibilidade.
- [ ] Documentar o procedimento de interromper uma versão, suporte e recuperação segura de dados Next. Obter decisão explícita para publicação, assinatura ou envio às lojas.

## Evidência e incidentes

Nunca anexar bases reais, chaves, tokens, contactos, mensagens privadas ou capturas de tráfego identificáveis. Guardar provas sanitizadas. Registar uma falha de privacidade por canal privado com acesso limitado. Suspender a expansão perante qualquer saída direta de mensagens, exposição de informação protegida, perda ou duplicação inexplicada.
