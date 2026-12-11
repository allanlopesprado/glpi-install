#!/usr/bin/env bash
# GLPI installer — Allan Lopes Prado — GPL-2.0-or-later
set -Eeuo pipefail
IFS=$'\n\t'
umask 027

SCRIPT_VERSION=3.0.0
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
GLPI_DIR=${GLPI_DIR:-/var/www/glpi}
GLPI_CONFIG_DIR=${GLPI_CONFIG_DIR:-/etc/glpi}
GLPI_VAR_DIR=${GLPI_VAR_DIR:-/var/lib/glpi/files}
GLPI_LOG_DIR=${GLPI_LOG_DIR:-/var/log/glpi}
GLPI_TIMEZONE=${GLPI_TIMEZONE:-America/Sao_Paulo}
GLPI_LANGUAGE=${GLPI_LANGUAGE:-pt_BR}
SERVER_NAME=${GLPI_SERVER_NAME:-}
DB_NAME=${GLPI_DB_NAME:-glpi}
DB_USER=${GLPI_DB_USER:-glpi}
DB_PASSWORD=${GLPI_DB_PASSWORD:-}
ADMIN_PASSWORD=${GLPI_ADMIN_PASSWORD:-}
RELEASE_TOKEN=${GLPI_GITHUB_TOKEN:-}
unset GLPI_DB_PASSWORD GLPI_ADMIN_PASSWORD GLPI_GITHUB_TOKEN
export -n DB_PASSWORD ADMIN_PASSWORD RELEASE_TOKEN
REQUESTED_VERSION=${GLPI_VERSION:-latest}
TLS_MODE=${GLPI_TLS_MODE:-self-signed}
STATE_DIR=/var/lib/glpi-installer
TOOLS_DIR=/usr/local/lib/glpi-installer
SETTINGS_DIR=/etc/glpi-installer
CREDENTIALS_FILE=/root/glpi-credentials.txt
BACKUP_DIR=/var/backups/glpi
TMP_DIR=''
INSTALL_STARTED=0
MODE=install
NON_INTERACTIVE=0

log() { printf '[INFO] %s\n' "$*"; }
success() { printf '[OK] %s\n' "$*"; }
warn() { printf '[AVISO] %s\n' "$*" >&2; }
fatal() { printf '[ERRO] %s\n' "$*" >&2; exit 1; }
cleanup() {
    local rc=$?
    trap - EXIT
    [[ -z "$TMP_DIR" ]] || rm -rf -- "$TMP_DIR"
    unset DB_PASSWORD ADMIN_PASSWORD RELEASE_TOKEN GLPI_DB_PASSWORD GLPI_ADMIN_PASSWORD
    if (( rc != 0 )) && [[ "$INSTALL_STARTED" == 1 || "$MODE" == verify ]]; then
        if [[ -d "$STATE_DIR" ]] && command -v python3 >/dev/null; then
            python3 - "$STATE_DIR/report.json" <<'PY'
import datetime,json,sys
with open(sys.argv[1],'w') as f:
    json.dump({'status':'failed','checked_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'log':'/var/log/glpi-installer.log'},f,indent=2)
PY
        fi
        if [[ "$MODE" == verify ]]; then
            warn 'A verificação foi reprovada. Consulte as mensagens acima e o relatório; os dados foram preservados.'
        else
            warn 'Instalação incompleta. Consulte /var/log/glpi-installer.log. Os dados não foram apagados; não execute uma reinstalação por cima.'
        fi
    fi
    exit "$rc"
}
usage() {
    cat <<'EOF'
Uso: sudo bash glpi-install.sh [--non-interactive | --check | --verify]
  --non-interactive  Instala sem perguntas; gera credenciais fortes automaticamente.
  --check            Consulta release e compatibilidade sem alterar o sistema.
  --verify           Valida uma instalação gerenciada existente.
  --help             Exibe esta ajuda.
Variáveis: GLPI_SERVER_NAME, GLPI_VERSION (latest), GLPI_TLS_MODE
(self-signed|provided|letsencrypt), GLPI_TLS_CERT, GLPI_TLS_KEY,
GLPI_ACME_EMAIL, GLPI_TIMEZONE, GLPI_LANGUAGE, GLPI_DB_NAME,
GLPI_DB_USER, GLPI_DB_PASSWORD, GLPI_ADMIN_PASSWORD.
Requer clone completo do repositório. Destinado a servidor dedicado novo.
EOF
}
validate_identifier() {
    [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_]{0,31}$ ]] || fatal "${2:-Identificador} inválido."
}
validate_server_name() {
    python3 - "$1" <<'PY'
import ipaddress, re, sys
s=sys.argv[1]
try:
    ip=ipaddress.ip_address(s)
    if ip.version != 4: raise ValueError('Use IPv4 ou DNS para o VirtualHost.')
except ValueError:
    if not s or len(s)>253 or re.fullmatch(r'[0-9.]+',s) or any(not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?',p) for p in s.split('.')):
        sys.exit('Nome DNS/IPv4 inválido.')
PY
}
validate_path() {
    [[ "$1" =~ ^/[A-Za-z0-9_/-]+$ && "$1" != *'//'* && "$1" != */ ]] || fatal "Caminho inválido: $1"
    case "$1" in /var/www/*|/etc/glpi|/etc/glpi-*|/var/lib/glpi/*|/var/lib/glpi-*/*|/var/log/glpi|/var/log/glpi-*) ;; *) fatal "Caminho fora dos diretórios permitidos: $1";; esac
    [[ "$(realpath -m -- "$1")" == "$1" ]] || fatal "Caminho não canônico ou contém link simbólico: $1"
}
validate_os() {
    case "$1:$2" in debian:12|debian:13|ubuntu:24.04) ;; *) fatal "Sistema não suportado: $1 $2. Use Debian 13 ou Ubuntu 24.04 LTS.";; esac
}
check_host() {
    [[ $EUID == 0 ]] || fatal 'Execute como root.'
    [[ -r /etc/os-release ]] || fatal 'Sistema não identificado.'
    # shellcheck disable=SC1091
    source /etc/os-release
    validate_os "$ID" "$VERSION_ID"
    [[ $(getconf LONG_BIT) == 64 ]] || fatal 'GLPI requer sistema de 64 bits.'
    [[ -d /run/systemd/system ]] || fatal 'É necessário systemd ativo (VM ou servidor completo).'
    local path other
    for path in "$GLPI_DIR" "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"; do
        validate_path "$path"
        for other in "$GLPI_DIR" "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"; do
            [[ "$path" == "$other" || "$path" != "$other/"* ]] || fatal 'Diretórios GLPI não podem se sobrepor.'
        done
    done
    [[ "$GLPI_DIR" != "$GLPI_CONFIG_DIR" && "$GLPI_DIR" != "$GLPI_VAR_DIR" && "$GLPI_DIR" != "$GLPI_LOG_DIR" && "$GLPI_CONFIG_DIR" != "$GLPI_VAR_DIR" && "$GLPI_CONFIG_DIR" != "$GLPI_LOG_DIR" && "$GLPI_VAR_DIR" != "$GLPI_LOG_DIR" ]] || fatal 'Diretórios devem ser distintos.'
}
check_fresh_install() {
    local path
    for path in "$GLPI_DIR" "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" "$STATE_DIR" "$SETTINGS_DIR" "$TOOLS_DIR" "$CREDENTIALS_FILE" "$BACKUP_DIR" /etc/apache2/sites-available/glpi.conf; do
        [[ ! -e "$path" && ! -L "$path" ]] || fatal "Recurso existente: $path. Use --verify para instalação gerenciada; não reinstale sobre dados existentes."
    done
    if [[ -d /etc/apache2/sites-enabled ]]; then
        for path in /etc/apache2/sites-enabled/*; do
            [[ ! -e "$path" || "${path##*/}" == 000-default.conf ]] || fatal "VirtualHost existente: $path. Use um servidor dedicado novo."
        done
    fi
    if command -v ss >/dev/null; then
        [[ -z $(ss -H -ltn '( sport = :80 or sport = :443 or sport = :3306 )') ]] || fatal 'Portas 80/443/3306 ocupadas. Use servidor dedicado novo.'
    fi
    [[ $(df -Pk /var | awk 'END {print $4}') -ge 5242880 ]] || fatal 'Reserve pelo menos 5 GiB livres em /var.'
    [[ $(awk '/MemTotal/ {print $2}' /proc/meminfo) -ge 1900000 ]] || fatal 'Reserve pelo menos 2 GiB de RAM.'
    [[ -f "$SCRIPT_DIR/lib/glpi-admin.php" && -f "$SCRIPT_DIR/lib/verify-login.py" ]] || fatal 'Clone o repositório completo; helpers lib/ ausentes.'
}
bootstrap() {
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
    apt_run update
    apt_run install -y --no-install-recommends ca-certificates curl python3
}
apt_run() { apt-get -o Acquire::Retries=3 -o DPkg::Lock::Timeout=120 "$@"; }
curl_secure() {
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 600 --retry 3 --retry-delay 2 "$@"
}
parse_release_metadata() {
    local parsed
    parsed=$(python3 -c '
import json,re,sys
r=json.loads(sys.argv[1]); v=r.get("tag_name","")
if r.get("draft") is not False or r.get("prerelease") is not False or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+",v): sys.exit("Release não estável ou inválido")
a=[a for a in r.get("assets",[]) if a.get("name")==f"glpi-{v}.tgz"]
if len(a)!=1: sys.exit("Pacote oficial ausente/ambíguo")
a=a[0]; u=a.get("browser_download_url",""); d=a.get("digest","")
if u!=f"https://github.com/glpi-project/glpi/releases/download/{v}/glpi-{v}.tgz": sys.exit("Origem de download inválida")
if not re.fullmatch(r"sha256:[a-fA-F0-9]{64}",d): sys.exit("SHA-256 oficial ausente; download recusado")
print(v); print(u); print(d[7:].lower())
' "$1") || fatal 'Metadados do release inválidos.'
    GLPI_VERSION=$(sed -n '1p' <<< "$parsed")
    DOWNLOAD_URL=$(sed -n '2p' <<< "$parsed")
    SHA256=$(sed -n '3p' <<< "$parsed")
}
extract_archive() {
    python3 - "$1" "$2" <<'PY'
import pathlib, shutil, sys, tarfile
destination=pathlib.Path(sys.argv[2])
destination.mkdir(parents=True,exist_ok=True)
base=destination.resolve()
with tarfile.open(sys.argv[1],'r:gz') as t:
    members=t.getmembers()
    if len(members)>100000 or sum(m.size for m in members)>3*1024**3: sys.exit('Arquivo muito grande.')
    for m in members:
        p=pathlib.PurePosixPath(m.name)
        if not p.parts or p.parts[0]!='glpi' or p.is_absolute() or '..' in p.parts or not (m.isfile() or m.isdir()):
            sys.exit('Conteúdo inseguro no pacote GLPI.')
    # Extract only regular files/directories. Do not restore archive ownership,
    # device types, links or permission bits; works on Debian 12's Python too.
    for m in members:
        target=destination/m.name
        if not target.resolve().is_relative_to(base): sys.exit('Destino de extração inseguro.')
        if m.isdir():
            target.mkdir(parents=True,exist_ok=True)
        else:
            target.parent.mkdir(parents=True,exist_ok=True)
            with t.extractfile(m) as source, target.open('xb') as output:
                shutil.copyfileobj(source,output)
PY
}
resolve_release() {
    [[ "$REQUESTED_VERSION" == latest || "$REQUESTED_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fatal 'GLPI_VERSION inválida.'
    local endpoint=latest release
    [[ "$REQUESTED_VERSION" == latest ]] || endpoint="tags/$REQUESTED_VERSION"
    local api_url="https://api.github.com/repos/glpi-project/glpi/releases/$endpoint"
    if [[ -n "$RELEASE_TOKEN" ]]; then
        [[ "$RELEASE_TOKEN" =~ ^[A-Za-z0-9_.-]+$ ]] || fatal 'Token GitHub inválido.'
        release=$(printf 'header = "Authorization: Bearer %s"\n' "$RELEASE_TOKEN" | curl_secure --config - -H 'Accept: application/vnd.github+json' -H 'User-Agent: glpi-install' "$api_url")
    else
        release=$(curl_secure -H 'Accept: application/vnd.github+json' -H 'User-Agent: glpi-install' "$api_url")
    fi
    unset RELEASE_TOKEN
    parse_release_metadata "$release"
    log "Release estável: GLPI $GLPI_VERSION. Validando SHA-256 oficial..."
    curl_secure "$DOWNLOAD_URL" -o "$TMP_DIR/glpi.tgz"
    printf '%s  %s\n' "$SHA256" "$TMP_DIR/glpi.tgz" | sha256sum --check --status || fatal 'Falha na integridade SHA-256.'
    mkdir "$TMP_DIR/extracted"
    extract_archive "$TMP_DIR/glpi.tgz" "$TMP_DIR/extracted"
    RELEASE_DIR="$TMP_DIR/extracted/glpi"
    [[ -f "$RELEASE_DIR/vendor/autoload.php" && -f "$RELEASE_DIR/bin/console" && -f "$RELEASE_DIR/public/index.php" ]] || fatal 'Release incompleto.'
}
plan_runtime() {
    local requirements fpm_candidate db_candidate
    requirements=$(python3 - "$RELEASE_DIR" <<'PY'
import json,pathlib,re,sys
p=pathlib.Path(sys.argv[1]); c=p/'src/autoload/constants.php'
if not c.is_file(): sys.exit('Layout de requisitos desconhecido; revise o instalador antes de continuar.')
s=c.read_text(); out=[]
for key in ['GLPI_MIN_PHP','GLPI_MAX_PHP']:
    m=re.search(r"define\(\s*['\"]"+key+r"['\"]\s*,\s*['\"]([0-9.]+)['\"]",s)
    if not m: sys.exit('Limites PHP ausentes no release.')
    out.append(m[1])
s=(p/'src/Glpi/System/Requirement/DbEngine.php').read_text()
m=re.search(r"case\s+['\"]MariaDB['\"]\s*:\s*\$min_version\s*=\s*['\"]([0-9.]+)['\"]",s)
if not m: sys.exit('Requisito MariaDB desconhecido; instalação recusada.')
print(*out,m[1],sep='\n')
PY
) || fatal 'Não foi possível determinar requisitos oficiais do release.'
    PHP_MIN=$(sed -n '1p' <<< "$requirements")
    PHP_MAX=$(sed -n '2p' <<< "$requirements")
    DB_MIN=$(sed -n '3p' <<< "$requirements")
    fpm_candidate=$(apt-cache depends php-fpm | sed -nE 's/.*Depends: (php[0-9]+\.[0-9]+-fpm).*/\1/p' | head -1)
    [[ "$fpm_candidate" =~ ^php([0-9]+\.[0-9]+)-fpm$ ]] || fatal 'PHP-FPM padrão não encontrado nos índices APT. Execute apt-get update e confira os repositórios oficiais.'
    PHP_VERSION=${BASH_REMATCH[1]}
    PHP_BIN="/usr/bin/php$PHP_VERSION"
    db_candidate=$(apt-cache policy mariadb-server | awk '/Candidate:/ {print $2}')
    db_candidate=${db_candidate#*:}
    if ! dpkg --compare-versions "$PHP_VERSION" ge "$PHP_MIN" || ! dpkg --compare-versions "$PHP_VERSION" le "$PHP_MAX"; then fatal "GLPI $GLPI_VERSION requer PHP $PHP_MIN até $PHP_MAX.x; $ID $VERSION_ID oferece $PHP_VERSION. Use Debian 13/Ubuntu 24.04 compatível ou GLPI_VERSION explicitamente compatível. Não alteramos o S.O. automaticamente."; fi
    if [[ -z "$db_candidate" || "$db_candidate" == '(none)' ]] || ! dpkg --compare-versions "$db_candidate" ge "$DB_MIN"; then fatal "MariaDB do APT ($db_candidate) não atende ao mínimo $DB_MIN."; fi
    success "Plano: $ID $VERSION_ID; GLPI $GLPI_VERSION; PHP $PHP_VERSION; MariaDB $db_candidate (mínimo $DB_MIN)."
}
collect_configuration() {
    if [[ -z "$SERVER_NAME" ]]; then
        SERVER_NAME=$(hostname -I | awk '{print $1}')
        [[ -n "$SERVER_NAME" ]] || SERVER_NAME=$(hostname -f)
        if (( ! NON_INTERACTIVE )); then
            local answer
            read -r -p "DNS/IPv4 do GLPI [$SERVER_NAME]: " answer
            SERVER_NAME=${answer:-$SERVER_NAME}
        fi
    fi
    validate_server_name "$SERVER_NAME" || fatal 'GLPI_SERVER_NAME inválido.'
    validate_identifier "$DB_NAME" Banco
    validate_identifier "$DB_USER" Usuário
    [[ "$GLPI_LANGUAGE" =~ ^[a-z]{2}_[A-Z]{2}$ ]] || fatal 'Idioma inválido.'
    [[ "$GLPI_TIMEZONE" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ && -f "/usr/share/zoneinfo/$GLPI_TIMEZONE" ]] || fatal 'Fuso horário inválido. Instale tzdata se necessário.'
    case "$TLS_MODE" in
        self-signed) ;;
        provided)
            [[ -f ${GLPI_TLS_CERT:-} && -f ${GLPI_TLS_KEY:-} ]] || fatal 'Informe GLPI_TLS_CERT e GLPI_TLS_KEY legíveis.'
            openssl pkey -in "$GLPI_TLS_KEY" -passin pass: -noout >/dev/null 2>&1 || fatal 'A chave TLS precisa ser válida e sem senha para inicialização automática.';;
        letsencrypt)
            [[ "$SERVER_NAME" == *.* && ! "$SERVER_NAME" =~ ^[0-9.]+$ && ${GLPI_ACME_EMAIL:-} =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || fatal 'ACME requer DNS público e GLPI_ACME_EMAIL válido.';;
        *) fatal 'GLPI_TLS_MODE inválido.';;
    esac
    DB_PASSWORD=${DB_PASSWORD:-$(openssl rand -hex 24)}
    ADMIN_PASSWORD=${ADMIN_PASSWORD:-$(openssl rand -hex 24)Aa1!}
    [[ ${#DB_PASSWORD} -ge 20 && ${#ADMIN_PASSWORD} -ge 20 ]] || fatal 'Senhas fornecidas precisam ter pelo menos 20 caracteres.'
    if [[ "$DB_PASSWORD$ADMIN_PASSWORD" =~ [[:cntrl:]] ]]; then fatal 'Senha contém caracteres de controle.'; fi
    printf '%s' "$ADMIN_PASSWORD" | python3 -c 'import sys; p=sys.stdin.buffer.read(); sys.exit(0 if len(p)<=72 and any(65<=c<=90 for c in p) and any(97<=c<=122 for c in p) and any(48<=c<=57 for c in p) and any(c in b"!@#$%^&*()_+-=[]{};:,.<>?/|~`" for c in p) else 1)' || fatal 'Senha administrativa: máximo 72 bytes e precisa de maiúscula, minúscula, número e símbolo.'
}
install_packages() {
    local packages=(apache2 mariadb-server mariadb-client tzdata logrotate openssl iproute2 util-linux tar gzip
        "php$PHP_VERSION-fpm" "php$PHP_VERSION-cli" "php$PHP_VERSION-mysql" "php$PHP_VERSION-curl"
        "php$PHP_VERSION-gd" "php$PHP_VERSION-intl" "php$PHP_VERSION-mbstring" "php$PHP_VERSION-xml"
        "php$PHP_VERSION-bcmath" "php$PHP_VERSION-ldap" "php$PHP_VERSION-zip" "php$PHP_VERSION-bz2" php-apcu)
    if apt-cache show "php$PHP_VERSION-opcache" >/dev/null 2>&1; then packages+=("php$PHP_VERSION-opcache"); fi
    [[ "$TLS_MODE" != letsencrypt ]] || packages+=(certbot)
    apt_run install -y --no-install-recommends "${packages[@]}"
    "$PHP_BIN" -r 'exit(PHP_INT_SIZE === 8 ? 0 : 1);' || fatal 'PHP precisa ser 64 bits.'
    # Never publish GLPI until DB installation and account hardening have finished.
    systemctl stop apache2
}
setup_directories() {
    install -d -m 0700 "$STATE_DIR" "$SETTINGS_DIR" "$BACKUP_DIR"
    install -d -m 0755 "$TOOLS_DIR"
    install -m 0644 "$SCRIPT_DIR/lib/glpi-admin.php" "$TOOLS_DIR/glpi-admin.php"
    install -m 0644 "$SCRIPT_DIR/lib/verify-login.py" "$TOOLS_DIR/verify-login.py"
    install -d -o root -g www-data -m 0750 "$GLPI_DIR"
    cp -a "$RELEASE_DIR/." "$GLPI_DIR/"
    install -d -o www-data -g www-data -m 0750 "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"
    cp -a "$GLPI_DIR/config/." "$GLPI_CONFIG_DIR/"
    cp -a "$GLPI_DIR/files/." "$GLPI_VAR_DIR/"
    cat > "$GLPI_DIR/inc/downstream.php" <<EOF
<?php
define('GLPI_CONFIG_DIR', '$GLPI_CONFIG_DIR');
require_once GLPI_CONFIG_DIR . '/local_define.php';
EOF
    cat > "$GLPI_CONFIG_DIR/local_define.php" <<EOF
<?php
define('GLPI_VAR_DIR', '$GLPI_VAR_DIR');
define('GLPI_LOG_DIR', '$GLPI_LOG_DIR');
define('GLPI_SYSTEM_CRON', true);
EOF
    chown -R root:www-data "$GLPI_DIR"
    find "$GLPI_DIR" -type d -exec chmod 0750 {} +
    find "$GLPI_DIR" -type f -exec chmod 0640 {} +
    chown -R www-data:www-data "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" "$GLPI_DIR/marketplace"
    find "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" -type d -exec chmod 0750 {} +
    find "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" -type f -exec chmod 0640 {} +
}
setup_php() {
    local children memory
    memory=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
    children=$((memory / 256)); ((children < 2)) && children=2; ((children > 16)) && children=16
    cat > "/etc/php/$PHP_VERSION/fpm/pool.d/glpi.conf" <<EOF
[glpi]
user = www-data
group = www-data
listen = /run/php/glpi.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
pm = ondemand
pm.max_children = $children
pm.process_idle_timeout = 10s
pm.max_requests = 500
clear_env = yes
security.limit_extensions = .php
php_admin_value[memory_limit] = 256M
php_admin_value[max_execution_time] = 300
php_admin_value[max_input_vars] = 5000
php_admin_value[upload_max_filesize] = 64M
php_admin_value[post_max_size] = 64M
php_admin_value[date.timezone] = $GLPI_TIMEZONE
php_admin_flag[expose_php] = off
php_admin_flag[display_errors] = off
php_admin_flag[log_errors] = on
php_admin_flag[session.cookie_httponly] = on
php_admin_flag[session.cookie_secure] = on
php_admin_value[session.cookie_samesite] = Lax
php_admin_flag[session.use_strict_mode] = on
EOF
    cat > "/etc/php/$PHP_VERSION/cli/conf.d/99-glpi.ini" <<EOF
memory_limit = 512M
date.timezone = $GLPI_TIMEZONE
apc.enable_cli = 1
session.cookie_httponly = 1
session.cookie_secure = 1
session.cookie_samesite = Lax
EOF
    "/usr/sbin/php-fpm$PHP_VERSION" --test
    systemctl enable --now "php$PHP_VERSION-fpm"
    systemctl restart "php$PHP_VERSION-fpm"
}
setup_database() {
    cat > /etc/mysql/mariadb.conf.d/60-glpi.cnf <<'EOF'
[mariadb]
bind-address = 127.0.0.1
local_infile = 0
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
max_allowed_packet = 64M
EOF
    systemctl enable --now mariadb
    systemctl restart mariadb
    mariadb --protocol=socket -uroot -Nse 'SELECT 1' >/dev/null || fatal 'MariaDB root/socket indisponível.'
    local existing escaped
    existing=$(mariadb -uroot -Nse "SELECT (SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DB_NAME') + (SELECT COUNT(*) FROM mysql.user WHERE User='$DB_USER');")
    [[ "$existing" == 0 ]] || fatal 'Banco ou usuário já existente; preservado sem alterações.'
    mariadb-tzinfo-to-sql /usr/share/zoneinfo 2>/dev/null | mariadb -uroot mysql
    escaped=${DB_PASSWORD//\'/\'\'}
    mariadb -uroot <<SQL
SET SESSION sql_mode='NO_BACKSLASH_ESCAPES';
CREATE DATABASE \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$DB_USER'@'localhost' IDENTIFIED BY '$escaped';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';
GRANT SELECT ON mysql.time_zone_name TO '$DB_USER'@'localhost';
SQL
    unset escaped
    local actual
    actual=$(mariadb -uroot -Nse 'SELECT VERSION()'); actual=${actual%%-*}
    dpkg --compare-versions "$actual" ge "$DB_MIN" || fatal 'MariaDB em execução não atende ao release.'
}
admin_json() {
    # Pipe transport: passwords never enter process arguments, exported environment or logs.
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$DB_NAME" "$DB_USER" "$DB_PASSWORD" "$ADMIN_PASSWORD" "$GLPI_LANGUAGE" "$GLPI_TIMEZONE" "https://$SERVER_NAME" | \
        python3 -c 'import json,sys; x=sys.stdin.read().split("\n")[:-1]; print(json.dumps(dict(zip(["db_name","db_user","db_password","admin_password","language","timezone","url"],x))))'
}
run_admin() {
    if [[ "$1" == requirements || "$1" == verify ]]; then
        runuser -u www-data -- "$PHP_BIN" "$TOOLS_DIR/glpi-admin.php" "$GLPI_DIR" "$1" </dev/null
    else
        runuser -u www-data -- "$PHP_BIN" "$TOOLS_DIR/glpi-admin.php" "$GLPI_DIR" "$1"
    fi
}
run_console() {
    (cd "$GLPI_DIR" && runuser -u www-data -- "$PHP_BIN" bin/console "$@" --no-interaction)
}
setup_application() {
    admin_json | run_admin install
    admin_json | run_admin harden
    run_console database:enable_timezones
    run_admin requirements
    run_console database:is_up_to_date
    run_console database:check_schema_integrity
    rm -f -- "$GLPI_DIR/install/install.php"
    chown -R root:www-data "$GLPI_CONFIG_DIR"
    find "$GLPI_CONFIG_DIR" -type d -exec chmod 0750 {} +
    find "$GLPI_CONFIG_DIR" -type f -exec chmod 0640 {} +
    printf 'URL=https://%s\nUsuário=glpi\nSenha=%s\nBanco=%s\nUsuário banco=%s\nSenha banco=%s\n' "$SERVER_NAME" "$ADMIN_PASSWORD" "$DB_NAME" "$DB_USER" "$DB_PASSWORD" > "$CREDENTIALS_FILE"
    chmod 0600 "$CREDENTIALS_FILE"
}
setup_tls() {
    install -d -m 0700 "$SETTINGS_DIR/tls"
    TLS_CERT="$SETTINGS_DIR/tls/fullchain.pem"
    TLS_KEY="$SETTINGS_DIR/tls/privkey.pem"
    case "$TLS_MODE" in
        self-signed)
            local san="DNS:$SERVER_NAME"
            [[ ! "$SERVER_NAME" =~ ^[0-9.]+$ ]] || san="IP:$SERVER_NAME"
            cat > "$TOOLS_DIR/renew-self-signed.sh" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
if [[ -f $TLS_CERT ]] && openssl x509 -in $TLS_CERT -noout -checkend 2592000 >/dev/null; then exit 0; fi
renew_work=\$(mktemp -d $SETTINGS_DIR/tls/.renew.XXXXXXXX)
trap 'rm -rf -- "\$renew_work"' EXIT
openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 \\
    -keyout "\$renew_work/key.pem" -out "\$renew_work/cert.pem" \\
    -subj /CN=$SERVER_NAME -addext subjectAltName=$san >/dev/null 2>&1
install -m 0600 "\$renew_work/key.pem" $TLS_KEY
install -m 0644 "\$renew_work/cert.pem" $TLS_CERT
if systemctl is-active --quiet apache2; then systemctl reload apache2; fi
EOF
            chmod 0700 "$TOOLS_DIR/renew-self-signed.sh"
            "$TOOLS_DIR/renew-self-signed.sh"
            cat > /etc/systemd/system/glpi-cert-renew.service <<EOF
[Unit]
Description=Renew GLPI self-signed certificate when expiration is near
[Service]
Type=oneshot
ExecStart=$TOOLS_DIR/renew-self-signed.sh
UMask=0077
EOF
            cat > /etc/systemd/system/glpi-cert-renew.timer <<'EOF'
[Unit]
Description=Check GLPI self-signed certificate every day
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
EOF
            systemctl daemon-reload
            systemctl enable --now glpi-cert-renew.timer;;
        provided)
            install -m 0644 "$GLPI_TLS_CERT" "$TLS_CERT"
            install -m 0600 "$GLPI_TLS_KEY" "$TLS_KEY";;
        letsencrypt)
            certbot certonly --standalone --preferred-challenges http --pre-hook "systemctl stop apache2" --post-hook "systemctl start apache2" --non-interactive --agree-tos --email "$GLPI_ACME_EMAIL" -d "$SERVER_NAME"
            TLS_CERT="/etc/letsencrypt/live/$SERVER_NAME/fullchain.pem"
            TLS_KEY="/etc/letsencrypt/live/$SERVER_NAME/privkey.pem"
            install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
            printf '#!/bin/sh\nsystemctl reload apache2\n' > /etc/letsencrypt/renewal-hooks/deploy/glpi-reload
            chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/glpi-reload
            systemctl enable --now certbot.timer;;
    esac
    openssl x509 -in "$TLS_CERT" -noout -checkend 86400 >/dev/null || fatal 'Certificado expirado ou perto de expirar.'
    openssl x509 -in "$TLS_CERT" -noout -checkhost "$SERVER_NAME" >/dev/null || {
        if [[ ! "$SERVER_NAME" =~ ^[0-9.]+$ ]] || ! openssl x509 -in "$TLS_CERT" -noout -checkip "$SERVER_NAME" >/dev/null; then fatal 'Certificado não corresponde ao nome do servidor.'; fi
    }
    [[ $(openssl x509 -in "$TLS_CERT" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum) == "$(openssl pkey -in "$TLS_KEY" -passin pass: -pubout -outform DER | sha256sum)" ]] || fatal 'Certificado e chave não correspondem.'
}
setup_apache() {
    a2enmod proxy_fcgi setenvif rewrite ssl headers
    printf 'ServerTokens Prod\nServerSignature Off\nTraceEnable Off\n' > /etc/apache2/conf-available/glpi-security.conf
    a2enconf glpi-security
    cat > /etc/apache2/sites-available/glpi.conf <<EOF
<VirtualHost *:80>
    ServerName $SERVER_NAME
    Redirect permanent / https://$SERVER_NAME/
</VirtualHost>
<VirtualHost *:443>
    ServerName $SERVER_NAME
    DocumentRoot $GLPI_DIR/public
    SSLEngine on
    SSLCertificateFile $TLS_CERT
    SSLCertificateKeyFile $TLS_KEY
    SSLProtocol -all +TLSv1.2 +TLSv1.3
    DirectoryIndex index.php
    <Directory $GLPI_DIR/public>
        Options -Indexes -Includes -ExecCGI +FollowSymLinks
        AllowOverride None
        Require all granted
        RewriteEngine On
        RewriteCond %{HTTP:Authorization} ^(.+)$
        RewriteRule .* - [E=HTTP_AUTHORIZATION:%{HTTP:Authorization}]
        RewriteCond %{REQUEST_URI} (^|/)\\.
        RewriteRule ^ - [F,L]
        RewriteCond %{REQUEST_URI} ^/(config|files|inc|install|vendor)(/|$) [NC]
        RewriteRule ^ - [F,L]
        RewriteCond %{REQUEST_FILENAME} !-f
        RewriteRule ^(.*)$ index.php [QSA,L]
        <FilesMatch "\\.php$">
            SetHandler "proxy:unix:/run/php/glpi.sock|fcgi://localhost/"
        </FilesMatch>
        <FilesMatch "^\\.">
            Require all denied
        </FilesMatch>
    </Directory>
    Header always set X-Content-Type-Options nosniff
    Header always set Referrer-Policy strict-origin-when-cross-origin
    Header always set Strict-Transport-Security "max-age=31536000"
    ErrorLog \${APACHE_LOG_DIR}/glpi_error.log
    CustomLog \${APACHE_LOG_DIR}/glpi_access.log combined
</VirtualHost>
EOF
    a2dissite 000-default.conf
    a2ensite glpi.conf
    apache2ctl configtest
    systemctl enable --now apache2
    systemctl restart apache2
}
verify_initial_login() {
    local ca_file=''
    [[ "$TLS_MODE" != self-signed ]] || ca_file="$SETTINGS_DIR/tls/fullchain.pem"
    printf '%s\n%s\n%s\n%s\n' "$SERVER_NAME" "$ADMIN_PASSWORD" "$ca_file" "$GLPI_VERSION" | \
        python3 -c 'import json,sys; x=sys.stdin.read().split("\n"); print(json.dumps({"server_name":x[0],"password":x[1],"ca_file":x[2] or None,"glpi_version":x[3]}))' | \
        python3 "$TOOLS_DIR/verify-login.py"
}
setup_jobs() {
    cat > /etc/systemd/system/glpi-cron.service <<EOF
[Unit]
Description=GLPI automatic actions
After=mariadb.service
[Service]
Type=oneshot
User=www-data
Group=www-data
WorkingDirectory=$GLPI_DIR
ExecStart=$PHP_BIN front/cron.php
TimeoutStartSec=15min
UMask=0027
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
EOF
    cat > /etc/systemd/system/glpi-cron.timer <<'EOF'
[Unit]
Description=Run GLPI actions every minute
[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
[Install]
WantedBy=timers.target
EOF
    cat > "$TOOLS_DIR/backup.sh" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
exec 8>/run/lock/glpi-backup.lock
flock -n 8 || exit 0
install -d -m 0700 $BACKUP_DIR
work=\$(mktemp -d $BACKUP_DIR/.incomplete.XXXXXXXX)
maintenance=0
cron_was_active=0
apache_was_active=0
cleanup() {
    rc=\$?
    if ((maintenance)); then
        cd $GLPI_DIR
        runuser -u www-data -- $PHP_BIN bin/console maintenance:disable --no-interaction || rc=1
    fi
    if ((apache_was_active)); then systemctl start apache2 || rc=1; fi
    if ((cron_was_active)); then systemctl start glpi-cron.timer || rc=1; fi
    rm -rf -- "\$work"
    exit "\$rc"
}
trap cleanup EXIT
cd $GLPI_DIR
if systemctl is-active --quiet glpi-cron.timer; then
    cron_was_active=1
    systemctl stop glpi-cron.timer
fi
for attempt in {1..900}; do
    cron_state=\$(systemctl show -p ActiveState --value glpi-cron.service)
    case "\$cron_state" in active|activating|deactivating) sleep 1;; *) break;; esac
done
case "\$cron_state" in active|activating|deactivating) exit 1;; esac
existing_maintenance=\$(mariadb --database=$DB_NAME -uroot -Nse "SELECT value FROM glpi_configs WHERE context='core' AND name='maintenance_mode';")
if [[ "\$existing_maintenance" != 1 ]]; then
    runuser -u www-data -- $PHP_BIN bin/console maintenance:enable --no-interaction
    maintenance=1
fi
if systemctl is-active --quiet apache2; then
    apache_was_active=1
    systemctl stop apache2
fi
mariadb-dump --protocol=socket -uroot --single-transaction --quick --routines --triggers --hex-blob $DB_NAME > "\$work/database.sql"
tar -czf "\$work/files.tgz" -- $GLPI_CONFIG_DIR $GLPI_VAR_DIR $GLPI_DIR/marketplace
printf 'GLPI=%s\\nDate=%s\\n' $GLPI_VERSION "\$(date -Is)" > "\$work/metadata.txt"
(cd "\$work" && sha256sum database.sql files.tgz metadata.txt > SHA256SUMS)
final=$BACKUP_DIR/backup-\$(date -u +%Y%m%dT%H%M%S%NZ)-\${work##*.}
mv -T -- "\$work" "\$final"
find $BACKUP_DIR -mindepth 1 -maxdepth 1 -type d -name 'backup-*' -mtime +7 -exec rm -rf -- {} +
EOF
    chmod 0700 "$TOOLS_DIR/backup.sh"
    cat > /etc/systemd/system/glpi-backup.service <<EOF
[Unit]
Description=GLPI local database and files backup
After=mariadb.service
[Service]
Type=oneshot
ExecStart=$TOOLS_DIR/backup.sh
TimeoutStartSec=2h
UMask=0077
EOF
    cat > /etc/systemd/system/glpi-backup.timer <<'EOF'
[Unit]
Description=Daily GLPI local backup
[Timer]
OnCalendar=*-*-* 03:00:00
RandomizedDelaySec=15min
Persistent=true
[Install]
WantedBy=timers.target
EOF
    cat > /etc/logrotate.d/glpi <<EOF
$GLPI_LOG_DIR/*.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    su www-data www-data
}
/var/log/glpi-installer.log {
    monthly
    rotate 3
    compress
    missingok
    notifempty
    create 0600 root root
}
EOF
    systemctl daemon-reload
    systemctl enable --now glpi-cron.timer glpi-backup.timer
    systemctl start glpi-cron.service
    systemctl start glpi-backup.service
}
save_state() {
    python3 - "$STATE_DIR/settings.json" "$GLPI_DIR" "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" "$SERVER_NAME" "$PHP_VERSION" "$GLPI_VERSION" "$DB_NAME" "$TLS_MODE" <<'PY'
import json,sys
keys=['app_dir','config_dir','var_dir','log_dir','server_name','php_version','glpi_version','db_name','tls_mode']
with open(sys.argv[1],'w') as f: json.dump(dict(zip(keys,sys.argv[2:])),f,indent=2)
PY
    chmod 0600 "$STATE_DIR/settings.json"
}
load_state() {
    [[ -f "$STATE_DIR/settings.json" ]] || fatal 'Nenhuma instalação gerenciada encontrada.'
    local values
    values=$(python3 - "$STATE_DIR/settings.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1])); print(*[s[k] for k in ['app_dir','config_dir','var_dir','log_dir','server_name','php_version','glpi_version','db_name','tls_mode']],sep='\n')
PY
)
    mapfile -t settings <<< "$values"
    GLPI_DIR=${settings[0]}; GLPI_CONFIG_DIR=${settings[1]}; GLPI_VAR_DIR=${settings[2]}; GLPI_LOG_DIR=${settings[3]}
    SERVER_NAME=${settings[4]}; PHP_VERSION=${settings[5]}; GLPI_VERSION=${settings[6]}; DB_NAME=${settings[7]}; TLS_MODE=${settings[8]}
    PHP_BIN="/usr/bin/php$PHP_VERSION"
}
verify_installation() {
    local service status
    rm -f -- "$STATE_DIR/report.json"
    apache2ctl configtest
    "/usr/sbin/php-fpm$PHP_VERSION" --test
    for service in apache2 mariadb "php$PHP_VERSION-fpm" glpi-cron.timer glpi-backup.timer; do
        systemctl is-active --quiet "$service" || fatal "Serviço inativo: $service"
    done
    if [[ "$TLS_MODE" == self-signed ]]; then systemctl is-active --quiet glpi-cert-renew.timer; fi
    if [[ "$TLS_MODE" == letsencrypt ]]; then systemctl is-active --quiet certbot.timer; fi
    run_admin requirements
    run_admin verify
    run_console database:is_up_to_date
    run_console database:check_schema_integrity
    status=$(curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' -H "Host: $SERVER_NAME" http://127.0.0.1/)
    [[ "$status" == 301 || "$status" == 302 ]] || fatal 'Redirecionamento HTTP para HTTPS falhou.'
    local tls_args=()
    [[ "$TLS_MODE" != self-signed ]] || tls_args+=(--cacert "$SETTINGS_DIR/tls/fullchain.pem")
    curl -fsSL --max-redirs 5 --proto-redir '=https' --max-time 30 --noproxy '*' "${tls_args[@]}" --resolve "$SERVER_NAME:443:127.0.0.1" "https://$SERVER_NAME/" -o "$TMP_DIR/login.html"
    python3 - "$TMP_DIR/login.html" "$TOOLS_DIR/verify-login.py" "$GLPI_VERSION" <<'PY'
import importlib.util,sys
spec=importlib.util.spec_from_file_location('login_verifier',sys.argv[2])
module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
page=module.LoginForms(); page.feed(open(sys.argv[1]).read())
forms=page.password_forms()
if len(forms)!=1: sys.exit('Página de login GLPI não encontrada.')
if int(sys.argv[3].split('.')[0])<12 and not any(f.get('name')=='_glpi_csrf_token' and f.get('value') for f in forms[0]['inputs']):
    sys.exit('Proteção CSRF do GLPI 11 ausente.')
PY
    local resource
    for resource in config/config_db.php files/_log/php-errors.log install/install.php vendor/autoload.php .git/config; do
        status=$(curl -sS --noproxy '*' "${tls_args[@]}" --resolve "$SERVER_NAME:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$SERVER_NAME/$resource")
        [[ "$status" == 403 || "$status" == 404 ]] || fatal "URL sensível não bloqueada: $resource ($status)"
    done
    [[ $(stat -c '%a' "$CREDENTIALS_FILE") == 600 ]] || fatal 'Permissões inseguras no arquivo de credenciais.'
    [[ ! -e "$GLPI_DIR/install/install.php" ]] || fatal 'Instalador web ainda presente.'
    [[ -n $(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'backup-*' -print -quit) ]] || fatal 'Backup inicial ausente.'
    local latest_backup
    latest_backup=$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'backup-*' | sort | tail -1)
    (cd "$latest_backup" && sha256sum --check --status SHA256SUMS && gzip -t files.tgz) || fatal 'Integridade do backup local reprovada.'
    python3 - "$STATE_DIR/report.json" "$GLPI_VERSION" "$SERVER_NAME" "$TLS_MODE" <<'PY'
import datetime,json,sys
with open(sys.argv[1],'w') as f: json.dump({'status':'success','verified_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'glpi_version':sys.argv[2],'url':'https://'+sys.argv[3],'tls_mode':sys.argv[4],'checks':['services','php-fpm','requirements','accounts','schema','https-login','sensitive-paths','backup']},f,indent=2)
PY
    success "GLPI $GLPI_VERSION validado: https://$SERVER_NAME/"
}
main() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            --help|-h) usage; return 0;;
            --non-interactive) NON_INTERACTIVE=1;;
            --check) [[ "$MODE" == install ]] || fatal 'Escolha um modo.'; MODE=check;;
            --verify) [[ "$MODE" == install ]] || fatal 'Escolha um modo.'; MODE=verify;;
            *) fatal "Opção desconhecida: $arg";;
        esac
    done
    trap cleanup EXIT
    trap 'rc=$?; printf "[ERRO] Falha na linha %s (código %s).\n" "$LINENO" "$rc" >&2; exit "$rc"' ERR
    log "GLPI Installer $SCRIPT_VERSION"
    check_host
    exec 9>/run/lock/glpi-installer.lock
    flock -n 9 || fatal 'Outra execução do instalador está em andamento.'
    TMP_DIR=$(mktemp -d -t glpi-installer.XXXXXXXX)
    chmod 0700 "$TMP_DIR"
    if [[ "$MODE" == verify ]]; then load_state; verify_installation; return; fi
    check_fresh_install
    if [[ "$MODE" == check ]]; then
        if ! command -v curl >/dev/null || ! command -v python3 >/dev/null; then fatal '--check requer curl e python3 previamente instalados.'; fi
        resolve_release; plan_runtime
        success 'Pré-validação concluída; nenhum pacote/configuração foi alterado. Os índices APT locais precisam estar atualizados.'
        return
    fi
    [[ -t 0 || "$NON_INTERACTIVE" == 1 ]] || fatal 'Sem terminal: use --non-interactive.'
    touch /var/log/glpi-installer.log
    chmod 0600 /var/log/glpi-installer.log
    exec > >(tee -a /var/log/glpi-installer.log) 2>&1
    INSTALL_STARTED=1
    bootstrap
    resolve_release
    plan_runtime
    # openssl and tzdata are needed to generate credentials/configuration before the full package set.
    apt_run install -y --no-install-recommends openssl tzdata
    collect_configuration
    install_packages
    setup_directories
    setup_php
    setup_database
    setup_application
    setup_tls
    setup_apache
    setup_jobs
    save_state
    verify_initial_login
    verify_installation
    printf '\nCredenciais: %s (somente root). Relatório: %s/report.json\n' "$CREDENTIALS_FILE" "$STATE_DIR"
    [[ "$TLS_MODE" != self-signed ]] || warn 'HTTPS usa certificado autoassinado: o navegador exibirá aviso de confiança. Para certificado público, use letsencrypt com DNS público ou provided.'
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
