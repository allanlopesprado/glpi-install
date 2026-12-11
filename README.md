# Instalador automático do GLPI

Instalação nova do GLPI com Apache, PHP-FPM, MariaDB e HTTPS, preparada para execução interativa ou sem perguntas. O instalador consulta a versão estável oficial, verifica o pacote e confronta os requisitos dessa versão com o sistema antes de concluir a instalação.

**Use um servidor dedicado e recém-instalado.** O projeto não atualiza o sistema operacional, não migra bancos existentes e não substitui uma instalação anterior do GLPI.

## Sistemas operacionais

| Sistema | Uso |
| --- | --- |
| Debian 13 | Recomendado para instalar a versão estável mais recente. |
| Ubuntu Server 24.04 LTS | Suportado, sujeito aos requisitos do release selecionado. |
| Debian 12 | Somente para releases compatíveis com o PHP disponível nos repositórios. A versão mais recente pode exigir um sistema mais novo. |

A aceitação do sistema operacional não garante compatibilidade com toda versão futura do GLPI. Os requisitos são obtidos do pacote selecionado; uma incompatibilidade interrompe a instalação com a indicação do requisito e do sistema recomendado. O instalador não adiciona repositórios PHP externos nem escolhe silenciosamente uma versão antiga do GLPI.

O servidor precisa ter 64 bits, pelo menos 2 GiB de RAM e 5 GiB livres em `/var`. Deve usar `systemd`, ter acesso aos repositórios APT e às fontes oficiais do GLPI no GitHub. Prepare o nome DNS ou IP que os usuários utilizarão. Para Let's Encrypt, também são necessários DNS público correto e acesso externo à porta 80 durante a emissão e renovação.

## Instalação

Clone o repositório completo: os arquivos de `lib/`, incluindo `glpi-admin.php` e `verify-login.py`, fazem parte do instalador. Baixar apenas `glpi-install.sh` não é suficiente: mantenha também os helpers em `lib/`.

```bash
sudo apt-get update
sudo apt-get install -y git ca-certificates curl python3
git clone https://github.com/allanlopesprado/glpi-install.git
cd glpi-install
```

Confira a compatibilidade antes de instalar:

```bash
sudo bash glpi-install.sh --check
```

`--check` precisa de root, `curl` e `python3`. Consulta o release oficial, baixa e verifica o pacote em uma pasta temporária e verifica os candidatos disponíveis no cache local do APT. Cria apenas os arquivos temporários e o bloqueio de execução; não instala pacotes, não executa `apt-get update` e não configura serviços. Se o cache APT estiver ausente ou desatualizado, atualize-o e repita a verificação.

Instalação interativa:

```bash
sudo bash glpi-install.sh
```

Instalação sem perguntas, com senhas geradas automaticamente:

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  bash glpi-install.sh --non-interactive
```

Informe o nome de acesso explicitamente em instalações automatizadas. Na ausência dele, o instalador tenta detectar o IP do servidor; confirme se esse IP é acessível pelos usuários.

Ao finalizar, acesse `https://glpi.exemplo.com.br` e consulte as credenciais no próprio servidor:

```bash
sudo cat /root/glpi-credentials.txt
```

O arquivo contém dados sensíveis e tem permissão `0600`. Guarde a senha em um gerenciador seguro. As contas iniciais são tratadas automaticamente; não utilize a senha pública `glpi` como credencial de produção.

## HTTPS

O padrão é HTTPS com certificado autoassinado e redirecionamento do HTTP. **O navegador exibirá um aviso de confiança**, pois uma autoridade pública não emitiu esse certificado. O certificado autoassinado é verificado diariamente e renovado quando faltam menos de 30 dias para expirar. A renovação muda o certificado de confiança; clientes que confiam explicitamente no certificado anterior precisarão receber o novo. Para uso público, utilize um certificado confiável.

### Let's Encrypt

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  GLPI_TLS_MODE=letsencrypt \
  GLPI_ACME_EMAIL=infra@exemplo.com.br \
  bash glpi-install.sh --non-interactive
```

Este modo solicita um certificado público. O domínio deve apontar para o servidor e a validação HTTP deve ser alcançável. O instalador configura a renovação; mantenha as condições de validação funcionando. A validação standalone pausa brevemente o Apache durante a emissão e a renovação.

### Certificado existente

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  GLPI_TLS_MODE=provided \
  GLPI_TLS_CERT=/root/certificados/fullchain.pem \
  GLPI_TLS_KEY=/root/certificados/privkey.pem \
  bash glpi-install.sh --non-interactive
```

Forneça um certificado válido para o nome de acesso, com a cadeia intermediária, e a chave privada correspondente, sem senha para inicialização automática. A renovação de certificados fornecidos é responsabilidade da administração do servidor.

## Configuração

| Variável | Padrão ou finalidade |
| --- | --- |
| `GLPI_VERSION` | Último release estável oficial. Pode receber uma versão explícita, como `12.0.3`, para uma instalação reproduzível. |
| `GLPI_SERVER_NAME` | Nome DNS ou IP para acesso e certificado. |
| `GLPI_TLS_MODE` | `self-signed`, `provided` ou `letsencrypt`; padrão `self-signed`. |
| `GLPI_TLS_CERT` | Caminho do certificado/cadeia em modo `provided`. |
| `GLPI_TLS_KEY` | Caminho da chave privada em modo `provided`. |
| `GLPI_ACME_EMAIL` | E-mail de contato em modo `letsencrypt`. |
| `GLPI_TIMEZONE` | `America/Sao_Paulo`. |
| `GLPI_LANGUAGE` | `pt_BR`. |
| `GLPI_DB_NAME` | `glpi`. |
| `GLPI_DB_USER` | `glpi`. |
| `GLPI_DB_PASSWORD` | Senha do banco; gerada quando não informada. |
| `GLPI_ADMIN_PASSWORD` | Senha administrativa; gerada quando não informada. |
| `GLPI_GITHUB_TOKEN` | Opcional: autentica a consulta de releases para evitar o limite de requisições públicas do GitHub. |

Prefira a geração de senhas pelo instalador. Senhas fornecidas precisam ter pelo menos 20 caracteres, sem caracteres de controle. A senha administrativa deve ter até 72 bytes e conter maiúscula, minúscula, número e símbolo. A política do GLPI exige complexidade e ao menos 12 caracteres nas futuras alterações. Senhas digitadas diretamente em comandos podem permanecer no histórico do shell ou nos registros da ferramenta de automação.

Os diretórios são separados para reduzir a exposição de dados:

| Conteúdo | Caminho padrão |
| --- | --- |
| Código e arquivos públicos | `/var/www/glpi` |
| Configuração e chave de criptografia | `/etc/glpi` |
| Dados e anexos | `/var/lib/glpi/files` |
| Logs do GLPI | `/var/log/glpi` |
| Credenciais iniciais | `/root/glpi-credentials.txt` |
| Relatório da instalação | `/var/lib/glpi-installer/report.json` |
| Log do instalador | `/var/log/glpi-installer.log` |
| Backups locais | `/var/backups/glpi` |

Somente `/var/www/glpi/public` é publicado pelo Apache. Código e configuração recebem permissões distintas dos diretórios que o GLPI precisa escrever. Alterações dos paths pelas variáveis `GLPI_DIR`, `GLPI_CONFIG_DIR`, `GLPI_VAR_DIR` e `GLPI_LOG_DIR` passam por validação; caminhos inseguros ou conflitantes são recusados.

## Verificação após instalar

```bash
sudo bash glpi-install.sh --verify
```

A verificação deve terminar com sucesso antes de considerar a entrega concluída. O instalador verifica requisitos do GLPI, banco, configuração dos serviços, resposta da aplicação e HTTPS. Na instalação inicial, confirma também o login administrativo com a senha configurada e cookies de sessão, enviando a proteção contra requisições de outras origens conforme a versão: token no GLPI 11 e cabeçalhos de origem no GLPI 12. `--verify` não reutiliza a senha inicial, pois ela pode ter sido alterada: verifica a página de acesso e a proteção das contas no banco. Falhas produzem código de saída diferente de zero; o relatório e o log ajudam a localizar o problema.

As ações automáticas do GLPI são executadas por agendamento do `systemd`. A disponibilidade de SMTP, LDAP/Active Directory e integrações externas depende dos respectivos endereços e credenciais e precisa ser configurada conforme o ambiente.

## Backup

Um agendamento diário, às 03:00 no fuso horário do sistema operacional, com variação de até 15 minutos, mantém backups locais do banco, configuração, dados e marketplace em `/var/backups/glpi`, com retenção de aproximadamente sete dias e acesso restrito a root. A configuração inclui a chave de criptografia necessária para recuperar informações protegidas do GLPI. O backup pausa o agendamento de ações, aguarda a tarefa em execução e suspende o Apache durante a cópia para coordenar banco e arquivos. A duração da indisponibilidade depende do volume de dados. O estado de manutenção anterior é preservado. A primeira cópia é criada e tem seus checksums conferidos durante a instalação.

**Backup no mesmo servidor não protege contra perda do servidor.** Copie os arquivos para outro equipamento ou serviço, aplique proteção adequada aos dados e teste a restauração. Evite alterações externas no banco e nos arquivos durante a cópia. Para operações críticas, teste a consistência da restauração e considere snapshots coordenados com a aplicação.

O projeto não executa restauração automática sobre ambientes existentes. Para recuperar uma instalação, preserve os originais e valide banco, arquivos e chave de criptografia em um ambiente isolado.

## Atualizações e falhas

A seleção da última versão ocorre **a cada nova instalação**. Nenhuma atualização automática do GLPI ou do sistema operacional é aplicada depois da entrega. Atualizações exigem backup, análise dos requisitos e procedimento próprio.

Se uma execução falhar, consulte `/var/log/glpi-installer.log` e o relatório antes de repetir. O instalador preserva dados existentes e pode recusar uma segunda instalação sobre recursos parcialmente criados. Não remova bancos ou diretórios para contornar a proteção sem conferir seu conteúdo.

Mudanças de firewall externo, NAT e DNS não podem ser deduzidas pelo instalador. Libere os acessos necessários na infraestrutura e confirme o acesso a partir da rede dos usuários.

## Testes e fontes

Os testes do repositório cobrem validações do instalador e a instalação em sistemas da matriz de integração. Consulte o resultado das execuções em [GitHub Actions](https://github.com/allanlopesprado/glpi-install/actions); a existência do workflow não comprova que uma execução passou. A opção `--verify` valida o servidor de destino.

As fontes oficiais utilizadas são:

- [Releases e pacote oficial do GLPI](https://github.com/glpi-project/glpi/releases/latest).
- [Código do GLPI: requisitos e comandos da versão selecionada](https://github.com/glpi-project/glpi).
- [Pré-requisitos e configuração do Apache](https://glpi-install.readthedocs.io/en/latest/prerequisites.html).
- [Instalação e separação dos diretórios](https://glpi-install.readthedocs.io/en/latest/install/index.html).
- [Ferramentas de linha de comando](https://glpi-install.readthedocs.io/en/latest/command-line.html).

As páginas de documentação podem descrever uma linha anterior do GLPI. Por isso, os requisitos do pacote oficial selecionado e as verificações do próprio GLPI prevalecem sobre números fixados neste README.

## Licença

GNU GPL versão 2 ou posterior. Consulte [LICENSE.md](LICENSE.md).
