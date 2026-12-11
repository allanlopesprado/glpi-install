# GLPI Installer

**Instalação automatizada do GLPI para Debian e Ubuntu Server.**

[![Validação do instalador](https://github.com/allanlopesprado/glpi-install/actions/workflows/installer.yml/badge.svg?branch=main)](https://github.com/allanlopesprado/glpi-install/actions/workflows/installer.yml)
[![Licença: GPL-2.0-or-later](https://img.shields.io/badge/license-GPL--2.0--or--later-blue.svg)](LICENSE.md)

Provisiona uma instalação nova com **Apache, PHP-FPM, MariaDB e HTTPS**. O instalador consulta o release estável oficial, verifica a integridade do pacote e compara os requisitos dessa versão com os componentes disponíveis no sistema operacional.

A configuração inclui banco de dados, conta administrativa, permissões, ações automáticas, certificados, backups locais e verificações de funcionamento.

> [!IMPORTANT]
> Destinado a um **servidor dedicado e recém-instalado**. O projeto preserva instalações existentes e não executa migração de dados, atualização de uma instalação anterior do GLPI ou atualização do sistema operacional.

## Conteúdo

- [Recursos](#recursos)
- [Requisitos e compatibilidade](#requisitos-e-compatibilidade)
- [Instalação](#instalação)
- [HTTPS e certificados](#https-e-certificados)
- [Referência de configuração](#referência-de-configuração)
- [Operação e backups](#operação-e-backups)
- [Diagnóstico](#diagnóstico)
- [Testes e contribuição](#testes-e-contribuição)
- [Referências e licença](#referências-e-licença)

## Recursos

- **Seleção de versão:** consulta do último release estável ou instalação de uma versão explicitamente definida.
- **Compatibilidade:** validação do sistema operacional, dos requisitos de PHP e MariaDB e das dependências do próprio GLPI.
- **Integridade:** download do pacote oficial com conferência do SHA-256 publicado pelo GitHub e extração com validação de caminhos e tipos de arquivo.
- **Servidor web:** Apache com raiz pública em `public/`, pool dedicado do PHP-FPM e redirecionamento de HTTP para HTTPS.
- **Segurança inicial:** senha administrativa aleatória, política de senhas, desativação das contas padrão adicionais, geração de chaves e remoção do instalador web.
- **Operação:** ações automáticas via `systemd`, backup diário, rotação de logs e renovação de certificados conforme o modo selecionado.
- **Verificação:** checagem de requisitos, esquema do banco, serviços, acesso HTTPS, proteção de arquivos e integridade do backup.
- **Automação:** execução sem perguntas, bloqueio de execuções simultâneas, credenciais restritas a root e relatório em JSON.

## Requisitos e compatibilidade

### Sistema operacional

| Sistema | Política de compatibilidade |
| --- | --- |
| **Debian 13** | Recomendado para novas instalações; o release escolhido precisa ser compatível com os pacotes disponíveis. |
| **Ubuntu Server 24.04 LTS** | Suportado, com validação dos requisitos do release selecionado. |
| **Debian 12** | Suportado para releases compatíveis com seu PHP nativo. Pode exigir a seleção explícita de uma versão anterior do GLPI. |

O instalador usa os repositórios APT configurados no servidor e não adiciona repositórios PHP externos. Se o release solicitado exigir componentes incompatíveis, a execução é interrompida com o motivo; uma versão antiga não é selecionada automaticamente.

Os requisitos de PHP e MariaDB são lidos do pacote oficial escolhido e confirmados pelas verificações do GLPI. Alterações futuras no formato desses requisitos podem exigir uma atualização do instalador.

### Servidor

| Requisito | Condição |
| --- | --- |
| Arquitetura | Sistema e PHP de 64 bits. |
| Memória | Pelo menos 2 GiB de RAM. |
| Armazenamento | Pelo menos 5 GiB livres em `/var`, além do espaço necessário para dados, anexos e backups. |
| Privilégios | Execução como root, diretamente ou por `sudo`. |
| Serviços | `systemd` ativo em uma VM ou servidor completo. |
| Estado inicial | Sem instalação GLPI anterior, recursos gerenciados preexistentes ou outros VirtualHosts ativos além do padrão. |
| Portas | 80, 443 e 3306 livres antes da instalação. O MariaDB será configurado para acesso local. |
| Nome de acesso | Nome DNS ou endereço IPv4. IPv6 literal não é aceito pelo instalador. |
| Conectividade | Acesso aos repositórios APT, à API do GitHub e ao download oficial do GLPI. |

O acesso dos usuários utiliza HTTPS na porta 443. A porta 80 atende ao redirecionamento HTTP e, no modo Let's Encrypt, à validação do domínio. DNS, NAT e regras de firewall externas precisam estar preparados conforme o ambiente.

## Instalação

### 1. Preparar o servidor e obter o projeto

```bash
sudo apt-get update
sudo apt-get install -y git ca-certificates curl python3

git clone https://github.com/allanlopesprado/glpi-install.git
cd glpi-install
```

Mantenha o repositório completo: `glpi-install.sh` utiliza os arquivos de `lib/`. Baixar somente o script principal não é suficiente.

### 2. Verificar a compatibilidade

```bash
sudo bash glpi-install.sh --check
```

O modo `--check` consulta o release, baixa e valida o pacote em uma pasta temporária e confere os candidatos do APT. Ele exige root, `curl` e `python3`; cria arquivos temporários e um bloqueio de execução, mas não instala pacotes nem configura serviços.

Esse modo usa os índices APT locais e não executa `apt-get update`. A preparação do passo anterior mantém esses índices disponíveis. A pré-validação não substitui as verificações executadas ao final da instalação.

### 3. Executar o instalador

Para instalar sem perguntas, substitua o nome de exemplo pelo DNS ou IPv4 que será usado no acesso:

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  bash glpi-install.sh --non-interactive
```

As senhas do banco e da conta administrativa são geradas automaticamente quando não fornecidas. Sem `GLPI_SERVER_NAME`, o instalador tenta detectar o IP do servidor; informe o nome explicitamente em implantações automatizadas.

Para execução interativa:

```bash
sudo bash glpi-install.sh
```

O modo interativo solicita o nome de acesso quando ele não foi informado. A geração automática de senhas permanece habilitada.

### 4. Acessar e conferir a instalação

Após a conclusão, consulte o arquivo de credenciais no servidor:

```bash
sudo cat /root/glpi-credentials.txt
```

Acesse a URL indicada pelo instalador e utilize a conta **`glpi`** com a senha gerada. As contas `tech`, `normal` e `post-only` são desativadas automaticamente.

O arquivo de credenciais tem permissão `0600` e contém também os dados do banco. Armazene essas informações em um gerenciador de senhas com acesso apropriado.

Para repetir as verificações de uma instalação gerenciada:

```bash
sudo bash glpi-install.sh --verify
```

### Selecionar um release específico

Use `GLPI_VERSION` para definir explicitamente o release. Por exemplo, para a combinação Debian 12 / GLPI 11.0.14 validada na matriz de testes:

```bash
sudo env GLPI_VERSION=11.0.14 \
  bash glpi-install.sh --check

sudo env GLPI_VERSION=11.0.14 \
  GLPI_SERVER_NAME=glpi.exemplo.com.br \
  bash glpi-install.sh --non-interactive
```

Sem essa variável, ou com `GLPI_VERSION=latest`, é consultado o último release estável oficial. Versões de teste e pacotes sem SHA-256 oficial válido são recusados.

## HTTPS e certificados

| Modo | Configuração | Renovação |
| --- | --- | --- |
| `self-signed` | Padrão; gera um certificado autoassinado para o nome de acesso. | Verificação diária e renovação quando a validade restante é inferior a aproximadamente 30 dias. |
| `letsencrypt` | Solicita um certificado público usando Certbot e validação HTTP. | Agendamento pelo `certbot.timer`. |
| `provided` | Instala o certificado e a chave fornecidos pela administração. | Atualização dos arquivos instalados sob responsabilidade da administração. |

### Certificado autoassinado

É o modo usado no exemplo de instalação rápida. A conexão é criptografada, mas o navegador exibe um aviso de confiança até que o certificado seja confiado pelos clientes.

A renovação gera um novo certificado. Clientes que confiam especificamente no certificado anterior precisarão receber o novo. Para um serviço público, utilize uma autoridade certificadora confiável.

### Let's Encrypt

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  GLPI_TLS_MODE=letsencrypt \
  GLPI_ACME_EMAIL=infra@exemplo.com.br \
  bash glpi-install.sh --non-interactive
```

O domínio público deve apontar para o servidor e a porta 80 precisa estar alcançável durante a emissão e a renovação. A validação standalone interrompe brevemente o Apache; ao concluir, o serviço é iniciado novamente.

### Certificado fornecido

```bash
sudo env GLPI_SERVER_NAME=glpi.exemplo.com.br \
  GLPI_TLS_MODE=provided \
  GLPI_TLS_CERT=/root/certificados/fullchain.pem \
  GLPI_TLS_KEY=/root/certificados/privkey.pem \
  bash glpi-install.sh --non-interactive
```

Forneça um certificado válido para o nome de acesso, com a cadeia intermediária, e a chave privada correspondente **sem senha**, permitindo a inicialização automática. O certificado precisa ser confiável para o sistema usado nas verificações HTTPS; uma autoridade privada deve estar instalada no armazenamento de confiança do servidor.

O instalador copia esses arquivos para `/etc/glpi-installer/tls/`. A renovação dos arquivos originais não atualiza a cópia instalada: após validar o novo certificado e a chave, substitua `fullchain.pem` e `privkey.pem` nesse diretório, mantenha a chave com permissão `0600`, confira a configuração e recarregue o Apache.

```bash
sudo apache2ctl configtest
sudo systemctl reload apache2
```

## Referência de configuração

### Opções de linha de comando

| Comando ou opção | Finalidade |
| --- | --- |
| `bash glpi-install.sh` | Instalação interativa em um servidor novo. |
| `--non-interactive` | Instalação sem perguntas. |
| `--check` | Pré-validação de uma instalação nova, sem instalar pacotes ou configurar serviços. |
| `--verify` | Verificação de uma instalação gerenciada existente. |
| `--help` ou `-h` | Ajuda de uso; não exige root. |

Os modos de instalação e verificação exigem privilégios administrativos. `--check` e `--verify` são modos distintos e não devem ser combinados.

### Variáveis de ambiente

| Variável | Padrão | Finalidade |
| --- | --- | --- |
| `GLPI_VERSION` | `latest` | Release oficial a instalar. |
| `GLPI_SERVER_NAME` | Detecção local | Nome DNS ou IPv4 de acesso. |
| `GLPI_TLS_MODE` | `self-signed` | Modo HTTPS: `self-signed`, `letsencrypt` ou `provided`. |
| `GLPI_TLS_CERT` | — | Certificado/cadeia no modo `provided`. |
| `GLPI_TLS_KEY` | — | Chave privada sem senha no modo `provided`. |
| `GLPI_ACME_EMAIL` | — | Contato ACME no modo `letsencrypt`. |
| `GLPI_TIMEZONE` | `America/Sao_Paulo` | Fuso horário do PHP e da aplicação; não altera o fuso do sistema operacional. |
| `GLPI_LANGUAGE` | `pt_BR` | Idioma inicial da aplicação. |
| `GLPI_DB_NAME` | `glpi` | Nome do banco. |
| `GLPI_DB_USER` | `glpi` | Usuário local do banco. |
| `GLPI_DB_PASSWORD` | Gerada | Senha do banco. |
| `GLPI_ADMIN_PASSWORD` | Gerada | Senha inicial da conta `glpi`. |
| `GLPI_GITHUB_TOKEN` | — | Token opcional para autenticar a consulta de releases e reduzir restrições do limite público da API. |

Os nomes do banco e do usuário devem começar por uma letra, conter apenas letras, números e `_`, e ter até 32 caracteres.

Prefira as senhas geradas automaticamente. Senhas fornecidas devem ter ao menos 20 caracteres e não conter caracteres de controle. A senha administrativa deve ter até 72 bytes e incluir maiúscula, minúscula, número e símbolo. A política habilitada no GLPI exige complexidade e no mínimo 12 caracteres nas alterações futuras.

Evite digitar segredos diretamente nos exemplos de comando: eles podem permanecer no histórico do shell ou nos registros da ferramenta de automação. Utilize os mecanismos de proteção de segredos disponíveis no seu ambiente.

### Diretórios e arquivos

| Conteúdo | Local padrão |
| --- | --- |
| Código da aplicação | `/var/www/glpi` |
| Raiz pública do Apache | `/var/www/glpi/public` |
| Configuração e chaves do GLPI | `/etc/glpi` |
| Dados e anexos | `/var/lib/glpi/files` |
| Logs da aplicação | `/var/log/glpi` |
| Credenciais iniciais | `/root/glpi-credentials.txt` |
| Estado do provisionamento | `/var/lib/glpi-installer/settings.json` |
| Relatório de verificação | `/var/lib/glpi-installer/report.json` |
| Log do instalador | `/var/log/glpi-installer.log` |
| Certificados locais nos modos `self-signed` e `provided` | `/etc/glpi-installer/tls` |
| Backups | `/var/backups/glpi` |

Os diretórios de código, configuração, dados e logs podem ser definidos por `GLPI_DIR`, `GLPI_CONFIG_DIR`, `GLPI_VAR_DIR` e `GLPI_LOG_DIR`, respectivamente. Os caminhos precisam passar pelas validações de localização, nomes, links simbólicos e sobreposição do instalador. Preserve os padrões quando não houver necessidade de personalização.

Somente a pasta `public/` é publicada pelo Apache. Código e configuração ficam separados dos diretórios nos quais a aplicação precisa escrever.

## Operação e backups

### Agendamentos

| Unidade | Execução | Aplicação |
| --- | --- | --- |
| `glpi-cron.timer` | A cada minuto. | Ações automáticas do GLPI em modo CLI. |
| `glpi-backup.timer` | Diariamente às 03:00, com variação de até 15 minutos. | Backup local coordenado. |
| `glpi-cert-renew.timer` | Diariamente, com variação de até uma hora. | Renovação do certificado autoassinado, quando necessária. |
| `certbot.timer` | Conforme o agendamento do pacote Certbot. | Renovação dos certificados Let's Encrypt. |

Os timers de certificado são habilitados conforme o modo HTTPS escolhido. O horário do backup segue o **fuso do sistema operacional**, que pode ser diferente de `GLPI_TIMEZONE`.

```bash
sudo systemctl list-timers --all 'glpi-*'
sudo systemctl status apache2 mariadb --no-pager
```

As unidades `glpi-cron.service` e `glpi-backup.service` são do tipo `oneshot`: executam a tarefa e podem aparecer como inativas entre execuções. Consulte o resultado da última execução e os respectivos registros.

### Conteúdo e funcionamento do backup

A instalação cria uma primeira cópia e habilita o agendamento diário. Cada cópia concluída é armazenada em um diretório `backup-*`, com acesso restrito a root.

| Arquivo | Conteúdo |
| --- | --- |
| `database.sql` | Dump do banco GLPI. |
| `files.tgz` | Configuração, chaves de segurança, dados/anexos e marketplace. |
| `metadata.txt` | Versão do GLPI e data da cópia. |
| `SHA256SUMS` | Checksums dos arquivos da cópia. |

O backup pausa o timer das ações automáticas, aguarda a tarefa em execução e suspende o Apache durante a cópia. O estado anterior de manutenção é preservado. A aplicação fica indisponível durante a cópia; a duração depende do volume de dados.

As cópias são removidas automaticamente quando ultrapassam a janela de retenção local de aproximadamente oito dias, conforme a regra `find -mtime +7`. Essa retenção é definida no script, sem variável de ambiente dedicada.

Para executar um backup manual:

```bash
sudo systemctl start glpi-backup.service
sudo journalctl -u glpi-backup.service -n 50 --no-pager
```

A cópia não inclui toda a árvore do código da aplicação. Preserve a versão indicada em `metadata.txt` para uma recuperação compatível. O projeto não realiza restauração automática sobre uma instalação existente; valide a recuperação do banco, dos arquivos e das chaves em um ambiente isolado.

> [!NOTE]
> O backup local não protege contra perda do servidor. Mantenha uma cópia externa e teste periodicamente a restauração. As chaves em `/etc/glpi` fazem parte do conjunto necessário para recuperar os dados protegidos do GLPI.

### Alcance das verificações

Na instalação inicial, o instalador confirma a autenticação administrativa por HTTPS com a senha configurada, sessão e proteção de origem correspondente à versão do GLPI.

O modo `--verify` confere requisitos, contas, esquema do banco, serviços, redirecionamento HTTP, página de login HTTPS, bloqueio de caminhos sensíveis e integridade da cópia local mais recente. Ele não reutiliza a senha inicial, pois ela pode ter sido alterada.

As verificações web usam a interface local com o nome de acesso configurado e validação do certificado. Confirme também o acesso a partir da rede dos usuários para validar DNS, NAT e firewall externos.

### Atualizações e integrações

A seleção do último release ocorre em cada **nova instalação**. O projeto não aplica atualizações automáticas ao GLPI ou ao sistema operacional já provisionado. Atualizações exigem backup, análise dos requisitos e procedimento próprio.

SMTP, LDAP/Active Directory e demais integrações precisam dos endereços, permissões e credenciais do ambiente. Esses dados não são deduzidos pelo instalador.

## Diagnóstico

| Sintoma | Verificação recomendada |
| --- | --- |
| `--check` não encontra candidatos do APT | Execute `sudo apt-get update` e confira os repositórios configurados. |
| Release incompatível com PHP ou MariaDB | Utilize um sistema compatível ou selecione explicitamente um release adequado com `GLPI_VERSION`. |
| Limite de consultas da API do GitHub | Aguarde a liberação do limite ou forneça `GLPI_GITHUB_TOKEN` por um mecanismo seguro. |
| Recurso, porta ou instalação já existente | Confira o recurso informado. Em instalação gerenciada, utilize `--verify`; preserve os dados antes de qualquer intervenção. |
| Certificado autoassinado gera aviso no navegador | Configure a confiança nos clientes ou utilize certificado de uma autoridade confiável. |
| Emissão Let's Encrypt falha | Confira DNS público, porta 80, NAT e conectividade com a autoridade certificadora. |
| Verificação final falha | Consulte o erro exibido, o log do instalador e o relatório JSON, quando disponível. |
| Backup ou ação automática falha | Consulte o journal da unidade correspondente e os logs da aplicação. |

Comandos de consulta:

```bash
sudo tail -n 100 /var/log/glpi-installer.log
sudo cat /var/lib/glpi-installer/report.json
sudo journalctl -u glpi-cron.service -u glpi-backup.service -n 100 --no-pager
sudo apache2ctl configtest
```

Falhas retornam código de saída diferente de zero. Erros nas etapas iniciais podem ocorrer antes da criação do relatório. Após uma instalação parcial, os recursos criados são preservados e uma nova execução pode ser recusada; examine o estado antes de repetir o provisionamento.

## Testes e contribuição

O workflow [Installer validation](https://github.com/allanlopesprado/glpi-install/actions/workflows/installer.yml) executa em pushes, pull requests, acionamento manual e semanalmente. A execução semanal testa o release estável encontrado naquele momento, sem atualizar servidores já instalados.

A matriz de integração usa contêineres descartáveis com `systemd`:

| Ambiente | Release selecionado no workflow |
| --- | --- |
| Debian 13 | `latest` |
| Ubuntu 24.04 | `latest` |
| Debian 12 | `11.0.14` |

Os testes cobrem validação de entradas, requisitos por release, extração segura, autenticação HTTPS, esquema do banco, contas padrão, arquivos sensíveis, agendamentos, restauração de SQL/arquivos e proteção contra reinstalação. Também verificam a espera por ações em execução e a preservação de manutenção durante o backup.

Para executar a suíte local:

```bash
python3 -m unittest discover -s tests -v
```

Os testes de autenticação local utilizam OpenSSL. Os testes completos de instalação exigem Docker e privilégios elevados e devem ser executados em uma máquina descartável:

```bash
bash tests/run-integration.sh debian:13 latest
```

Para contribuir, descreva o problema ou comportamento pretendido, mantenha os exemplos alinhados ao código e inclua a validação apropriada. Registre problemas funcionais em [Issues](https://github.com/allanlopesprado/glpi-install/issues). Para vulnerabilidades, siga a [política de segurança](SECURITY.md) e não publique credenciais ou chaves.

## Referências e licença

- [Releases oficiais do GLPI](https://github.com/glpi-project/glpi/releases/latest).
- [Código-fonte e verificações oficiais do GLPI](https://github.com/glpi-project/glpi).
- [Pré-requisitos do GLPI](https://glpi-install.readthedocs.io/en/latest/prerequisites.html).
- [Documentação de instalação](https://glpi-install.readthedocs.io/en/latest/install/index.html).
- [Ferramentas de linha de comando](https://glpi-install.readthedocs.io/en/latest/command-line.html).

A documentação externa pode descrever uma linha anterior do GLPI. Os requisitos do pacote selecionado e as verificações internas da aplicação são utilizados para validar a instalação.

**Autor:** Allan Lopes Prado. Distribuído sob a GNU General Public License, versão 2 ou posterior. Consulte [LICENSE.md](LICENSE.md).
