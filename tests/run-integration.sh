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

for _ in {1..30}; do
    if docker exec "$name" test -d /run/systemd/system; then
        break
    fi
    sleep 1
done
docker exec "$name" bash /repo/tests/integration.sh
