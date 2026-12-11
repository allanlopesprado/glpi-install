#!/usr/bin/env bash
# Runs only inside a disposable systemd container; never on a production host.
set -Eeuo pipefail

[[ ${GLPI_TEST_CONTAINER:-} == 1 && -d /run/systemd/system ]] || {
    printf 'Run through tests/run-integration.sh in a disposable container.\n' >&2
    exit 1
}

cd /repo
export GLPI_SERVER_NAME=glpi.example.test
export GLPI_TIMEZONE=America/Sao_Paulo
export GLPI_DB_NAME=glpi
export GLPI_DB_USER=glpi

# Pre-flight must inspect current repositories without installing packages or
# leaving GLPI configuration behind. Refresh indexes explicitly for this test.
if ! apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=3 update; then
    printf 'APT update failed; retrying once with signature validation enabled.\n' >&2
    sleep 2
    apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=3 update
fi
packages_before=$(sha256sum /var/lib/dpkg/status)
# shellcheck disable=SC1091 # Standard operating system metadata in the container.
if [[ $(. /etc/os-release; printf '%s:%s' "$ID" "$VERSION_ID") == debian:12 ]]; then
    negative_log=$(mktemp)
    if GLPI_VERSION=latest bash glpi-install.sh --check >"$negative_log" 2>&1; then
        printf 'Debian 12 unexpectedly accepted the latest incompatible release.\n' >&2
        cat "$negative_log" >&2
        exit 1
    fi
    # Ensure it rejected actual runtime incompatibility, rather than a network
    # error or another unrelated failure that happens to produce a nonzero code.
    if ! grep -q 'requer PHP' "$negative_log"; then
        printf 'Debian 12 pre-flight failed for an unexpected reason:\n' >&2
        cat "$negative_log" >&2
        exit 1
    fi
    rm "$negative_log"
fi
bash glpi-install.sh --check
[[ $(sha256sum /var/lib/dpkg/status) == "$packages_before" ]]
for path in /var/www/glpi /etc/glpi /var/lib/glpi-installer /etc/glpi-installer; do
    [[ ! -e $path ]]
done

bash glpi-install.sh --non-interactive
bash glpi-install.sh --verify

sql() { mariadb --protocol=socket -uroot --batch --skip-column-names "$@"; }

tables=$(sql -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='glpi'")
[[ $tables -gt 200 ]]
[[ $(sql glpi -e "SELECT COUNT(*) FROM glpi_users WHERE name='glpi' AND is_active=1") == 1 ]]
[[ $(sql glpi -e "SELECT COUNT(*) FROM glpi_users WHERE name IN ('tech','normal','post-only') AND is_active=1") == 0 ]]

# Check the original default password cannot authenticate. Never print the hash.
# shellcheck disable=SC2016 # PHP variables, not shell interpolation.
sql glpi -e "SELECT password FROM glpi_users WHERE name='glpi'" |
    php -r '$hash = trim(stream_get_contents(STDIN)); exit(password_verify("glpi", $hash) ? 1 : 0);'

systemctl is-enabled --quiet glpi-cron.timer
systemctl is-active --quiet glpi-cron.timer
systemctl start glpi-cron.service
systemctl is-enabled --quiet glpi-backup.timer
systemctl is-active --quiet glpi-backup.timer
systemctl is-enabled --quiet glpi-cert-renew.timer
systemctl start glpi-cert-renew.service
bash -n /usr/local/lib/glpi-installer/backup.sh
bash -n /usr/local/lib/glpi-installer/renew-self-signed.sh
test -S /run/php/glpi.sock
test -s /var/lib/glpi-installer/report.json
test "$(stat -c %a /root/glpi-credentials.txt)" = 600
test "$(stat -c %a /var/log/glpi-installer.log)" = 600
python3 - <<'PY'
import json
from pathlib import Path
report = json.loads(Path('/var/lib/glpi-installer/report.json').read_text())
assert report['status'] == 'success', report
PY

# Verify the first backup is complete and restore the SQL into a separate
# database. A checksum alone cannot prove a database dump is restorable.
backup=$(find /var/backups/glpi -mindepth 1 -maxdepth 1 -type d -name 'backup-*' -print -quit)
[[ -n $backup ]]
(cd "$backup" && sha256sum --check --status SHA256SUMS)
[[ $(stat -c %a "$backup") == 700 ]]
restore=$(mktemp -d)
tar -xzf "$backup/files.tgz" -C "$restore"
test -s "$restore/etc/glpi/config_db.php"
cmp /etc/glpi/config_db.php "$restore/etc/glpi/config_db.php"
test -d "$restore/var/lib/glpi/files"
sql -e 'CREATE DATABASE glpi_restore_test CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci'
sql glpi_restore_test < "$backup/database.sql"
[[ $(sql -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='glpi_restore_test'") == "$tables" ]]
[[ $(sql glpi_restore_test -e 'SELECT COUNT(*) FROM glpi_users') == "$(sql glpi -e 'SELECT COUNT(*) FROM glpi_users')" ]]
sql -e 'DROP DATABASE glpi_restore_test'
rm -rf "$restore"

# Exercise a oneshot cron job while its actual systemd state is "activating".
# Backup must wait before placing GLPI in maintenance and stopping Apache.
systemctl stop glpi-cron.timer glpi-cron.service
mkdir -p /run/systemd/system/glpi-cron.service.d
cat > /run/systemd/system/glpi-cron.service.d/test-wait.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/bin/sleep 8
EOF
systemctl daemon-reload
systemctl start --no-block glpi-cron.service
for _ in {1..30}; do
    [[ $(systemctl show -p ActiveState --value glpi-cron.service) == activating ]] && break
    sleep 0.1
done
[[ $(systemctl show -p ActiveState --value glpi-cron.service) == activating ]]
systemctl start --no-block glpi-backup.service
sleep 1
[[ $(systemctl show -p ActiveState --value glpi-backup.service) == activating ]]
systemctl is-active --quiet apache2
[[ $(sql glpi -e "SELECT value FROM glpi_configs WHERE context='core' AND name='maintenance_mode'") != 1 ]]
systemctl start glpi-backup.service
[[ $(systemctl show -p Result --value glpi-backup.service) == success ]]
rm /run/systemd/system/glpi-cron.service.d/test-wait.conf
systemctl daemon-reload
systemctl start glpi-cron.timer

# An administrator's pre-existing maintenance window must survive a backup.
runuser -u www-data -- php /var/www/glpi/bin/console maintenance:enable --no-interaction
systemctl start glpi-backup.service
[[ $(sql glpi -e "SELECT value FROM glpi_configs WHERE context='core' AND name='maintenance_mode'") == 1 ]]
runuser -u www-data -- php /var/www/glpi/bin/console maintenance:disable --no-interaction
systemctl is-active --quiet apache2
systemctl is-active --quiet glpi-cron.timer

# Validate the certificate against its actual generated trust anchor, even though
# it is self-signed.
cert=$(find /etc/glpi-installer/tls -type f \( -iname '*.crt' -o -iname '*.pem' \) ! -iname '*key*' -print -quit)
[[ -n $cert ]]
headers=$(curl -sS --max-time 15 -D - -o /dev/null -H 'Host: glpi.example.test' http://127.0.0.1/)
[[ $headers == *'https://glpi.example.test'* ]]
page=$(mktemp)
curl --fail --silent --show-error --max-time 30 --location \
    --resolve glpi.example.test:443:127.0.0.1 \
    --cacert "$cert" https://glpi.example.test/ -o "$page"
python3 - "$page" <<'PY'
from html.parser import HTMLParser
from pathlib import Path
import sys

class LoginForm(HTMLParser):
    found_password = False
    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "input" and attrs.get("type") == "password":
            self.found_password = True

parser = LoginForm()
parser.feed(Path(sys.argv[1]).read_text())
assert parser.found_password, "The GLPI login page did not contain a password field"
PY
rm "$page"

for path in /config/config_db.php /files/_log/php-errors.log /install/install.php /.git/config; do
    response=$(curl --silent --show-error --max-time 15 \
        --resolve glpi.example.test:443:127.0.0.1 --cacert "$cert" \
        -o /dev/null -w '%{http_code}' "https://glpi.example.test$path")
    [[ $response == 403 || $response == 404 ]]
done

# A second installation must fail without changing database/configuration state.
before=$(sql glpi -e 'SELECT COUNT(*) FROM glpi_users')
config_before=$(sha256sum /etc/glpi/config_db.php)
if bash glpi-install.sh --non-interactive; then
    printf 'An existing installation was overwritten.\n' >&2
    exit 1
fi
[[ $(sql glpi -e 'SELECT COUNT(*) FROM glpi_users') == "$before" ]]
[[ $(sha256sum /etc/glpi/config_db.php) == "$config_before" ]]
bash glpi-install.sh --verify
printf 'Integration passed: actual installation, TLS, DB, accounts, cron, and rerun protection.\n'
