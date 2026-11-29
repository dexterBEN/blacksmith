#!/usr/bin/env bash
# Prepare the existing SDK devcontainer; installing tools never authenticates GCP.
set +x
set -Eeuo pipefail

case "${1:-}" in
  --help|-h)
    echo 'Usage: bash scripts/install_dependencies.sh'
    echo 'Install/verify Google Cloud CLI, then restore local .NET tools and dependencies.'
    exit 0
    ;;
esac
if [[ $# -ne 0 ]]; then
  echo 'ERROR: no arguments expected; use --help.' >&2
  exit 2
fi
if ! command -v dotnet >/dev/null 2>&1; then
  echo 'ERROR: .NET SDK 8 is required; use the backend devcontainer or install the SDK.' >&2
  exit 1
fi

fail() { echo "ERROR: $*" >&2; exit 1; }

if ! command -v gcloud >/dev/null 2>&1; then
  [[ "$(id -u)" == 0 ]] || fail 'Installing Google Cloud CLI requires root; use the SDK devcontainer.'
  command -v apt-get >/dev/null 2>&1 || fail 'Google Cloud CLI setup requires a Debian/Ubuntu APT environment.'
  command -v dpkg-query >/dev/null 2>&1 || fail 'dpkg-query is required to check installed prerequisites.'

  apt_sources_dir="/etc/apt/sources.list.d"
  source_file="$apt_sources_dir/google-cloud-sdk.list"
  key_file="/usr/share/keyrings/cloud.google.gpg"
  # Do not add another source alongside an operator-managed Google repository.
  for existing_source in "/etc/apt/sources.list" "$apt_sources_dir"/*.list "$apt_sources_dir"/*.sources; do
    [[ -f "$existing_source" && "$existing_source" != "$source_file" ]] || continue
    if grep -Eq '^[[:space:]]*(deb[[:space:]]|URIs:).*packages\.cloud\.google\.com/apt' "$existing_source"; then
      fail 'Google Cloud APT source exists outside google-cloud-sdk.list; consolidate it manually before retrying.'
    fi
  done
  if [[ -f "$source_file" ]] && grep -Evq '^[[:space:]]*(#.*)?$|^[[:space:]]*deb[[:space:]].*packages\.cloud\.google\.com/apt[[:space:]]+cloud-sdk[[:space:]]+main[[:space:]]*$' "$source_file"; then
    fail 'google-cloud-sdk.list contains custom entries; review it manually before retrying.'
  fi

  missing_packages=()
  for package in ca-certificates curl gnupg; do
    if [[ "$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true)" != 'install ok installed' ]]; then
      missing_packages+=("$package")
    fi
  done
  if [[ ${#missing_packages[@]} -gt 0 ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing_packages[@]}"
  fi

  install_directory="$(mktemp -d "${TMPDIR:-/tmp}/blacksmith-gcloud-install.XXXXXXXX")"
  trap 'rm -rf -- "$install_directory"' EXIT
  install -d -m 0755 "$apt_sources_dir" "$(dirname -- "$key_file")"
  if [[ ! -s "$key_file" ]]; then
    curl --fail --silent --show-error --location https://packages.cloud.google.com/apt/doc/apt-key.gpg --output "$install_directory/key.asc"
    gpg --batch --yes --dearmor --output "$install_directory/key.gpg" "$install_directory/key.asc"
    install -m 0644 "$install_directory/key.gpg" "$key_file"
  fi
  # Replace the dedicated source with one canonical entry, never append duplicates.
  printf 'deb [signed-by=%s] https://packages.cloud.google.com/apt cloud-sdk main\n' "$key_file" > "$install_directory/google-cloud-sdk.list"
  install -m 0644 "$install_directory/google-cloud-sdk.list" "$source_file"
  DEBIAN_FRONTEND=noninteractive apt-get update
  DEBIAN_FRONTEND=noninteractive CLOUDSDK_SKIP_PY_COMPILATION=1 apt-get install -y --no-install-recommends google-cloud-cli
fi

command -v gcloud >/dev/null 2>&1 || fail 'Google Cloud CLI installation did not provide gcloud.'
export CLOUDSDK_CORE_DISABLE_PROMPTS=1
export CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK=1
export CLOUDSDK_PAGER=cat
gcloud --version >/dev/null || fail 'Installed Google Cloud CLI is not functional; repair it before retrying.'
gcloud --quiet storage --help >/dev/null || fail 'Installed Google Cloud CLI lacks the core storage command group.'
# The provider uses Google.Cloud.Storage.V1 directly. No optional GCP components
# (kubectl, emulators, App Engine, etc.) are needed by this backend.
echo 'Google Cloud CLI and core storage commands verified (no authentication performed).'

backend_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd -- "$backend_dir"
echo 'Restoring local .NET tools...'
dotnet tool restore
echo 'Restoring backend solution dependencies...'
dotnet restore BlacksmithBackend.sln
