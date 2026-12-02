#!/usr/bin/env bash
# Focused behavior checks, no test framework, private env, Docker daemon or network.
set -Eeuo pipefail
backend="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cli="$backend/scripts/blacksmith"
temporary="$(mktemp -d /tmp/blacksmith-cli-checks.XXXXXXXX)"
trap 'rm -rf -- "$temporary"' EXIT
checks=0
expect() {
    local expected="$1"; shift
    local actual=0
    "$@" > "$temporary/output" 2>&1 || actual=$?
    [[ "$actual" == "$expected" ]] || { echo "FAIL: expected status $expected, got $actual (captured output suppressed)" >&2; exit 1; }
    checks=$((checks+1))
}
for script in "$backend/scripts/blacksmith" "$backend/scripts/install_dependencies.sh" "$0"; do bash -n "$script"; done
expect_help() {
    expect 0 "$@"
    [[ -s "$temporary/output" ]] || { echo 'FAIL: empty help output' >&2; exit 1; }
}
for command in help doctor setup restore build run test 'test postgres' db migration; do
    read -r -a words <<< "$command"
    expect_help "$cli" "${words[@]}" --help
done
for command in start stop status; do expect_help "$cli" db "$command" --help; done
for command in list add plan verify apply; do expect_help "$cli" migration "$command" --help; done
expect 2 "$cli" run --help --unknown
expect 2 "$cli" unknown
expect 2 "$cli" build --unknown
expect 2 "$cli" test -- --environment BLACKSMITH_TEST_POSTGRES=forbidden
expect 2 "$cli" test postgres -- --logger alternate
expect 2 "$cli" run --urls
expect 2 "$cli" db unknown
expect 2 "$cli" db stop --wait-timeout 1
expect 2 "$cli" migration add 'invalid name'
expect 2 "$cli" migration verify --unknown
expect 1 "$cli" migration verify
expect 3 "$cli" migration apply
expect 0 "$cli" migration plan --dry-run
original_directory="$PWD"
cd /
expect 0 "$cli" help
expect 0 "$cli" migration plan --dry-run
cd -- "$original_directory"
mkdir -p "$temporary/path with spaces/scripts"
cp "$cli" "$temporary/path with spaces/scripts/blacksmith"
cd /
expect 0 "$temporary/path with spaces/scripts/blacksmith" migration plan --dry-run
cd -- "$original_directory"
# Context rejection must precede calling any tool. SDK-specific checks are done
# through actual disposable SDK terminals, not a production bypass switch.
if [[ "$backend" != /workspaces/backend || ! -f /.dockerenv ]]; then
    expect 1 "$cli" build
    expect 1 "$cli" setup
    expect 1 "$cli" migration list
fi
# Keep small regression coverage for installer failures that would otherwise be
# lost with the Python fixtures. Only the test copy's OS paths are relocated.
mkdir -p "$temporary/backend/scripts" "$temporary/bin" "$temporary/apt/sources.list.d"
installer="$(< "$backend/scripts/install_dependencies.sh")"
installer="${installer//\/etc\/apt/$temporary/apt}"
installer="${installer//\/usr\/share\/keyrings/$temporary/keyrings}"
printf '%s\n' "$installer" > "$temporary/backend/scripts/install_dependencies.sh"
for tool in dirname mktemp install grep rm; do ln -s "$(command -v "$tool")" "$temporary/bin/$tool"; done
export CLI_CHECK_LOG="$temporary/calls"
cat > "$temporary/bin/dotnet" <<'STUB'
#!/bin/bash
printf '%s\n' dotnet >> "$CLI_CHECK_LOG"
exit "${CLI_DOTNET_STATUS:-0}"
STUB
cat > "$temporary/bin/gcloud" <<'STUB'
#!/bin/bash
printf '%s\n' gcloud >> "$CLI_CHECK_LOG"
exit "${CLI_GCLOUD_STATUS:-0}"
STUB
cat > "$temporary/bin/id" <<'STUB'
#!/bin/bash
printf '%s\n' "${CLI_USER_ID:-0}"
STUB
cat > "$temporary/bin/dpkg-query" <<'STUB'
#!/bin/bash
printf '%s' 'install ok installed'
STUB
cat > "$temporary/bin/apt-get" <<'STUB'
#!/bin/bash
printf '%s\n' apt >> "$CLI_CHECK_LOG"
STUB
cat > "$temporary/bin/curl" <<'STUB'
#!/bin/bash
printf '%s\n' curl >> "$CLI_CHECK_LOG"
exit 19
STUB
for stub in dotnet gcloud id dpkg-query apt-get curl; do chmod +x "$temporary/bin/$stub"; done
installer="$temporary/backend/scripts/install_dependencies.sh"
expect 0 env PATH="$temporary/bin" /bin/bash "$installer" --help
expect 2 env PATH="$temporary/bin" /bin/bash "$installer" --unknown
mv "$temporary/bin/dotnet" "$temporary/dotnet-stub"
expect 1 env PATH="$temporary/bin" /bin/bash "$installer"
mv "$temporary/dotnet-stub" "$temporary/bin/dotnet"
expect 0 env PATH="$temporary/bin" /bin/bash "$installer"
expect 1 env PATH="$temporary/bin" CLI_GCLOUD_STATUS=9 /bin/bash "$installer"
expect 7 env PATH="$temporary/bin" CLI_DOTNET_STATUS=7 /bin/bash "$installer"
[[ "$(grep -c '^apt$' "$CLI_CHECK_LOG" || true)" == 0 ]] || { echo 'Unexpected APT call'; exit 1; }
rm "$temporary/bin/gcloud"
expect 1 env PATH="$temporary/bin" CLI_USER_ID=1000 /bin/bash "$installer"
printf 'deb https://packages.cloud.google.com/apt cloud-sdk main\n' > "$temporary/apt/sources.list"
expect 1 env PATH="$temporary/bin" /bin/bash "$installer"
rm "$temporary/apt/sources.list"
printf 'deb https://operator.invalid/apt custom main\n' > "$temporary/apt/sources.list.d/google-cloud-sdk.list"
expect 1 env PATH="$temporary/bin" /bin/bash "$installer"
grep -q operator.invalid "$temporary/apt/sources.list.d/google-cloud-sdk.list"
rm "$temporary/apt/sources.list.d/google-cloud-sdk.list"
expect 19 env PATH="$temporary/bin" /bin/bash "$installer"
# A Compose success must not hide a DB that is still starting. Simulate only
# external commands; no production bypass switch and no Docker daemon involved.
cp "$cli" "$temporary/backend/scripts/blacksmith"
cat > "$temporary/bin/docker" <<'STUB'
#!/bin/bash
case "$1" in
  info) exit 0 ;;
  compose) case " $* " in *" ps -q db "*) echo fake_db ;; *" ps -q pgadmin "*) echo fake_admin ;; esac; exit 0 ;;
  inspect) echo starting; exit 0 ;;
  *) exit 90 ;;
esac
STUB
chmod +x "$temporary/bin/docker"
expect 1 env PATH="$temporary/bin" /bin/bash "$temporary/backend/scripts/blacksmith" db start
grep -q 'readiness not confirmed' "$temporary/output"
rm "$temporary/bin/docker"
# Actual Compose parsing with synthetic inputs only. This needs the CLI, not a
# daemon. Host env values avoid interpolation of literal credential characters.
if command -v docker >/dev/null 2>&1; then
    mkdir "$temporary/compose"
    cp "$backend/docker-compose.yml" "$temporary/compose/docker-compose.yml"
    compose_check=(env -i "PATH=$PATH" "HOME=$temporary" COMPOSE_DISABLE_ENV_FILE=1
        docker compose --project-directory "$temporary/compose" -f "$temporary/compose/docker-compose.yml")
    compose_status=0
    "${compose_check[@]}" config --quiet > "$temporary/output" 2>&1 || compose_status=$?
    [[ "$compose_status" != 0 ]] || { echo 'FAIL: missing Compose settings accepted'; exit 1; }
    checks=$((checks+1))
    literal='literal$#="quoted"; value'
    compose_check=(env -i "PATH=$PATH" "HOME=$temporary" COMPOSE_DISABLE_ENV_FILE=1
        POSTGRES_USER=synthetic_test "POSTGRES_PASSWORD=$literal" POSTGRES_DB=synthetic_test
        PGADMIN_DEFAULT_EMAIL=synthetic@example.test PGADMIN_DEFAULT_PASSWORD=synthetic_only
        docker compose --project-directory "$temporary/compose" -f "$temporary/compose/docker-compose.yml")
    expect 0 "${compose_check[@]}" config --quiet
    expect 0 "${compose_check[@]}" config --format json
    # Compose escapes dollars in reusable rendered models; the literal host value is preserved.
    grep -Fq '"POSTGRES_PASSWORD": "literal$$#=\"quoted\"; value"' "$temporary/output"
    grep -q 'backend_blacksmith_pgdata' "$temporary/output"
    grep -q 'backend_default' "$temporary/output"
    grep -q '127.0.0.1' "$temporary/output"
    grep -q 'service_healthy' "$temporary/output"
else
    echo 'Compose parsing checks skipped: Docker Compose CLI unavailable.'
fi
echo "CLI/installer/Compose behavioral checks passed: $checks"
