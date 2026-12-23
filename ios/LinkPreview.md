# Prévia de ligações no iPhone

Nas mensagens normais, tocar num endereço externo abre uma escolha. A partir do iOS 17, **Pré-visualizar pelo Tor** pede ao site o título e a descrição da página. A opção **Abrir no navegador** continua disponível em separado e avisa que o navegador pode revelar o endereço IP. Abrir uma conversa, receber uma mensagem ou ler um código QR não inicia a prévia.

A escolha exige um único endereço HTTPS autónomo, sem credenciais, porta, parâmetros, fragmento ou componentes percentuais. Convites e mensagens com código ou partes ocultas ficam excluídos. O site recebe o endereço escolhido, incluindo o caminho, e pode identificar a visita se esse caminho for único.

O cliente usa uma sessão efémera com a [configuração de proxy do iOS](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/proxyconfigurations). A única rota é o SOCKS5 local do Tor incorporado, com [fallback direto desativado](https://developer.apple.com/documentation/network/proxyconfiguration/allowfailover). A autorização termina se mudar a rota. A sessão recusa redirecionamentos e credenciais, não preserva cookies nem cache, e limita a leitura a 64 KiB de HTML. A validação TLS usa o nome original com [consultas de rede desativadas](https://developer.apple.com/documentation/security/sectrustsetnetworkfetchallowed(_:_:)). A prévia apresenta texto simples, sem imagens, scripts ou páginas incorporadas.

Os testes WebPreviewTests cobrem a seleção e extração local. WebPreviewRouteTests verifica a configuração em iOS. Continua por confirmar em equipamento Apple a ausência de consultas DNS externas e ligações diretas durante a troca de rede e a interrupção do Tor.
