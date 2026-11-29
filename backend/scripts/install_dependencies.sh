#!/usr/bin/env bash
# Prepare .NET only. Google Cloud CLI is optional and installed separately.
set +x
set -Eeuo pipefail

case "${1:-}" in
  --help|-h)
    echo 'Usage: bash scripts/install_dependencies.sh'
    echo 'Restore the pinned local .NET tools and solution dependencies (no cloud CLI).'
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

backend_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd -- "$backend_dir"
echo 'Restoring local .NET tools...'
dotnet tool restore
echo 'Restoring backend solution dependencies...'
dotnet restore BlacksmithBackend.sln
