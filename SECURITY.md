# Política de segurança

## Relatar uma vulnerabilidade

Não publique senhas, chaves, dumps ou detalhes de exploração em issues públicas.

Use a área de [segurança deste repositório](https://github.com/allanlopesprado/glpi-install/security/advisories) e a opção de relato privado, quando disponível. Caso essa opção não esteja habilitada, abra uma issue contendo somente um pedido de canal privado, sem detalhes da vulnerabilidade.

O relato deve incluir a revisão do instalador, sistema operacional, versão do GLPI, impacto e passos mínimos de reprodução. Remova segredos dos logs e dos exemplos. O mantenedor avaliará o relato; este projeto não estabelece prazo contratual de resposta ou correção.

## Escopo de manutenção

As correções do instalador são destinadas à revisão atual da branch `main`. Consulte o README para a matriz de sistemas operacionais. Versões antigas do instalador podem conter verificações ou dependências que deixaram de ser compatíveis com os releases atuais do GLPI.

Vulnerabilidades do GLPI, PHP, Apache, MariaDB ou do sistema operacional também devem ser encaminhadas ao respectivo projeto. Consulte os [avisos oficiais do GLPI](https://github.com/glpi-project/glpi/security/advisories).

## Controles e limites

- O instalador exige privilégios administrativos e destina-se a um servidor dedicado para instalação nova.
- O pacote do GLPI vem do release oficial e sua integridade é verificada antes da instalação. Uma falha de validação interrompe a execução.
- HTTPS é configurado por padrão. Certificados autoassinados criptografam a conexão, mas precisam ser confiados explicitamente pelos clientes; para uso público, prefira uma autoridade confiável.
- Credenciais, chaves e backups são dados sensíveis. O arquivo inicial de credenciais e o log do instalador possuem acesso restrito; configuração e backups também devem permanecer protegidos.
- Backups locais precisam de cópia externa e teste de restauração. Não exponha seus arquivos por HTTP nem os envie em issues.
- O instalador não mantém GLPI, sistema operacional e integrações externos permanentemente atualizados. A administração do ambiente continua responsável por atualizações, renovação de certificados fornecidos, monitoramento, acesso à rede e recuperação de desastres.

Não execute uma revisão desconhecida de um script com `root`. Revise o código e utilize uma revisão identificada quando precisar reproduzir uma implantação.
