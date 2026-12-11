#!/usr/bin/env bash
# Requires Docker on a disposable test machine. No host services are installed.
set -Eeuo pipefail
cd "$(dirname "$0")/.."

distro=${1:-debian:13}
release=${2:-latest}
image="glpi-installer-test:${distro//[:\/]/-}"
name="glpi-installer-test-${RANDOM}-${RANDOM}"
cleanup() {
    local result=$?
    if (( result != 0 )); then
        docker exec "$name" journalctl --no-pager -n 150 || true
    fi
    docker rm --force "$name" >/dev/null 2>&1 || true
    exit "$result"
}
trap cleanup EXIT

docker build --build-arg "DISTRO=$distro" -f tests/Dockerfile.systemd -t "$image" .
docker run --detach --name "$name" --privileged --cgroupns=host \
    --volume /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock --tmpfs /tmp:exec \
    --volume "$PWD:/repo:ro" --env GLPI_TEST_CONTAINER=1 \
    --env GLPI_GITHUB_TOKEN \
    --env "GLPI_VERSION=$release" "$image" >/dev/null

ready=0
state=unknown
for _ in {1..30}; do
    state=$(docker exec "$name" systemctl is-system-running 2>/dev/null || true)
    case "$state" in
        running|degraded) ready=1; break;;
    esac
    sleep 1
done
if (( ! ready )); then
    printf 'Container did not finish systemd boot (state: %s).\n' "$state" >&2
    exit 1
fi
docker exec "$name" bash /repo/tests/integration.sh
