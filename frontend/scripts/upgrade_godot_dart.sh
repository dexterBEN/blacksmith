#!/usr/bin/env bash
# Blacksmith frontend — reproducible Godot Dart upgrade (Linux x86_64).
# Place in frontend/scripts/. Run on the host OR in the devcontainer. Close host Godot first.
set -Eeuo pipefail

REPO=fuzzybinary/godot_dart
RUN_ID=50577056089
COMMIT=a43b1b9a088ad4927bc3c54185406637a2155f14
ARTIFACT=godot-extension
ARCHIVE_SHA=26f59e13ac48e0895e797712fd301c63c8f105b85d219c1dee8c8391cc298838
DART_PACKAGE=0.13.1
BUILD_PACKAGE=0.11.0
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
archive=
host_branch=
host_runtime_verified=0
git_available=0
branch_verified=0
dry_run=0
skip_tests=0
yes=0
work=
backup=
mutating=0

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '==> %s\n' "$*"; }
usage() {
  cat <<HELP
Usage: $0 [--archive FILE] [options]

Default: download the pinned CI run $RUN_ID using curl and GitHub authentication.
  --archive FILE   Use the original ZIP from that run, without downloading.
  --dry-run        Download/extract/check only; no project writes.
  --host-branch NAME  Confirm a branch checked on the host when .git is not mounted.
                      Required for actual installation in that devcontainer.
  --host-runtime-verified
                     Devcontainer only: assert that the SAME pinned artifact
                     passed the host dry run. Local ldd results are advisory.
  --skip-tests     Skip dart test (analysis is always required).
  --yes            Skip final confirmation (close Godot first).
  -h, --help       Show help.

Pinned packages: godot_dart $DART_PACKAGE / godot_dart_build $BUILD_PACKAGE.
Runs Dart in the current environment; Docker CLI and Godot are not required.
For downloads, set GH_TOKEN/GITHUB_TOKEN or authenticate gh if installed.
After switching environments, run dart pub get --enforce-lockfile in src/.
On failure, preserves the backup and logs. No automatic source rollback.
HELP
}
while (($#)); do
  case "$1" in
    --archive) (($# >= 2)) || die "Missing archive path"; archive="$2"; shift ;;
    --host-dart) : ;; # Compatibility with v1; Dart always runs locally.
    --container) die "Run this script directly in the devcontainer instead of using --container." ;;
    --host-branch) (($# >= 2)) || die "Missing branch name"; host_branch="$2"; [[ -n "$host_branch" ]] || die "Empty branch name"; shift ;;
    --host-runtime-verified) host_runtime_verified=1 ;;
    --dry-run) dry_run=1 ;;
    --skip-tests) skip_tests=1 ;;
    --yes) yes=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
  shift
done

cleanup() {
  local rc=$?
  trap - EXIT
  if ((rc != 0 && mutating)); then
    printf '\nUpgrade did not complete. Do not start Godot yet.\nBackup and logs: %s\n' "$backup" >&2
    printf 'The native files are installed only after Dart validation succeeds.\n' >&2
    printf 'The snapshot reflects the state BEFORE this script, including any earlier manual changes.\n' >&2
  fi
  [[ -z "$work" ]] || rm -rf -- "$work"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
for task in python3 sha256sum readelf ldd git mktemp; do
  command -v "$task" >/dev/null || die "Missing command: $task"
done
[[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] || die "Only Linux x86_64 is supported."
[[ -f "$ROOT/project.godot" && -f "$ROOT/src/pubspec.yaml" && -f "$ROOT/src/pubspec.lock" ]] || die "Place this script in Blacksmith frontend/scripts/."
grep -Eq '^name:[[:space:]]*blacksmith_front[[:space:]]*$' "$ROOT/src/pubspec.yaml" || die "Unexpected Dart project."
if [[ -f /.dockerenv || -f /run/.containerenv || "$ROOT" == /workspaces/frontend ]]; then
  environment=devcontainer
else
  environment=host
fi
log "Project: $ROOT"
log "Environment: $environment"
if ((host_runtime_verified)); then
  [[ "$environment" == devcontainer ]] || die "--host-runtime-verified is for devcontainers only; host validation must remain strict."
  log "Native runtime: host (user confirms successful dry run with the pinned artifact)"
  log "Container ldd checks are diagnostic only. Never launch Godot here."
fi
if [[ "$(git -C "$ROOT" rev-parse --is-inside-work-tree 2>/dev/null || true)" == true ]]; then
  git_available=1
  branch="$(git -C "$ROOT" branch --show-current)"
  branch_verified=1
  if [[ -n "$host_branch" && "$host_branch" != "$branch" ]]; then
    die "Confirmed host branch does not match the actual Git branch."
  fi
else
  log "Git metadata unavailable from this directory (the frontend-only mount may exclude .git)."
  if [[ "$environment" != devcontainer ]] && ((!dry_run)); then
    die "Git repository unavailable on host. Run from the actual Blacksmith checkout."
  fi
  if [[ -z "$host_branch" ]] && ((!dry_run)); then
    die "Check git branch --show-current on the host, then pass --host-branch NAME."
  fi
  branch="$host_branch"
  if [[ -n "$branch" ]]; then
    git check-ref-format "refs/heads/$branch" || die "Invalid branch name."
  fi
fi
if ((git_available)) || [[ -n "$branch" ]]; then
  [[ -n "$branch" && "$branch" != master && "$branch" != main && "$branch" != HEAD ]] || die "Use an experimental branch, not main/master or detached HEAD."
fi
if ((branch_verified)); then
  log "Branch: $branch (verified by Git)"
elif [[ -n "$branch" ]]; then
  log "Branch: $branch (user-confirmed on host; not verified here)"
else
  log "Branch: unavailable (dry run only)"
fi
log "Target: $REPO CI $RUN_ID ($COMMIT)"
log "Package versions: $DART_PACKAGE / $BUILD_PACKAGE"
log "Current environment libc: $(getconf GNU_LIBC_VERSION)"
if command -v godot >/dev/null; then
  log "Godot: $(godot --version)"
else
  log "Godot not installed here; native application startup must be checked on the host."
fi
if ((git_available)); then git -C "$ROOT" status --short; fi

if (( ! dry_run )); then
  command -v dart >/dev/null || die "Dart is required in the current environment."
  dart --version
  # Match Blacksmith's shared devcontainer cache by default. Respect explicit
  # PUB_CACHE overrides. The package map itself is environment-specific.
  export PUB_CACHE="${PUB_CACHE:-$ROOT/.pub-cache}"
  log "Dart package cache: $PUB_CACHE"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/blacksmith-godot-dart.XXXXXXXX")"
zip="$work/godot-extension.zip"
stage="$work/unpacked"
if [[ -n "$archive" ]]; then
  [[ -f "$archive" ]] || die "Archive not found: $archive"
  cp -- "$archive" "$zip"
else
  for task in curl jq; do
    command -v "$task" >/dev/null || die "Missing command: $task (or use --archive)."
  done
  # Do not source .env, print a token, persist it, or put it in curl's argv.
  # GitHub CLI is optional; prefer an explicitly exported token.
  set +x
  token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if [[ -z "$token" ]] && command -v gh >/dev/null; then
    token="$(gh auth token --hostname github.com 2>/dev/null || true)"
  fi
  [[ -n "$token" ]] || die "Export GH_TOKEN or GITHUB_TOKEN, or use --archive."
  [[ "$token" =~ ^[A-Za-z0-9_]+$ ]] || die "Unexpected GitHub token format."
  github_api() {
    # curl strips Authorization on a cross-host redirect by default.
    # Never use --location-trusted. -q disables user curl configuration.
    printf 'header = "Authorization: Bearer %s"\n' "$token" |
      curl -q --config - --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' \
        --header 'Accept: application/vnd.github+json' \
        --header 'X-GitHub-Api-Version: 2022-11-28' "$@"
  }
  log "Downloading exact CI artifact (GitHub authentication required)"
  api="https://api.github.com/repos/$REPO/actions"
  actual="$(github_api "$api/runs/$RUN_ID" | jq -er '.head_sha + ":" + .conclusion')"
  [[ "$actual" == "$COMMIT:success" ]] || die "Unexpected workflow commit or unsuccessful run."
  aid="$(github_api "$api/runs/$RUN_ID/artifacts?per_page=100" |
    jq -r --arg name "$ARTIFACT" '.artifacts[] | select(.name == $name and .expired == false) | .id')"
  [[ "$aid" =~ ^[0-9]+$ ]] || die "Artifact unavailable or ambiguous. Use --archive with the original ZIP."
  github_api --output "$zip" "$api/artifacts/$aid/zip"
  unset token
fi
log "Checking pinned archive SHA-256"
printf '%s  %s\n' "$ARCHIVE_SHA" "$zip" | sha256sum -c -
mkdir "$stage"
# Extract only the expected installation files; never import the upstream src/.
python3 - "$zip" "$stage" <<'PY'
import pathlib, shutil, stat, sys, zipfile
archive, out = sys.argv[1:]
out = pathlib.Path(out)
allowed = {"libgodot_dart.so", "libdart_dll.so", "godot_dart.gdextension"}
seen = set()
with zipfile.ZipFile(archive) as z:
    bad = z.testzip()
    if bad:
        raise SystemExit(f"Corrupt ZIP member: {bad}")
    for member in z.infolist():
        name = pathlib.PurePosixPath(member.filename)
        if name.is_absolute() or ".." in name.parts or "\\" in member.filename:
            raise SystemExit(f"Unsafe ZIP member: {member.filename}")
        if member.is_dir():
            continue
        if str(name) not in allowed and not (len(name.parts) > 1 and name.parts[0] == "godot_dart"):
            continue
        if stat.S_ISLNK(member.external_attr >> 16) or str(name) in seen:
            raise SystemExit(f"Unexpected ZIP member: {name}")
        seen.add(str(name))
        dest = out.joinpath(*name.parts)
        dest.parent.mkdir(parents=True, exist_ok=True)
        with z.open(member) as inp, dest.open("wb") as target:
            shutil.copyfileobj(inp, target)
if not allowed.issubset(seen) or not (out / "godot_dart/logo_dart.svg").is_file():
    raise SystemExit("Required artifact files are missing")
PY
check_local_dependencies() {
  local directory="$1" lib="$2" output rc=0
  output="$(LC_ALL=C LD_LIBRARY_PATH="$directory" ldd "$directory/$lib" 2>&1)" || rc=$?
  printf '%s\n' "$output"
  if ((rc != 0)) || grep -Eqi 'not found|undefined symbol' <<<"$output"; then
    if ((host_runtime_verified)); then
      printf 'WARNING: %s is incompatible with the local devcontainer. Host runtime compatibility was user-confirmed; recheck on host before launching Godot.\n' "$lib" >&2
    else
      die "Incompatible library: $lib. If Godot runs only on the host, verify the same archive with a strict host dry run, then use --host-runtime-verified inside the devcontainer."
    fi
  fi
}
log "Checking ELF architecture and native dependencies in $environment"
for lib in libgodot_dart.so libdart_dll.so; do
  LC_ALL=C readelf -h "$stage/$lib" | grep -E 'Class:|Machine:'
  LC_ALL=C readelf -h "$stage/$lib" | grep -q 'Advanced Micro Devices X86-64' || die "Wrong ELF architecture: $lib"
  LC_ALL=C readelf -h "$stage/$lib" | grep -Eq 'Class:[[:space:]]+ELF64' || die "Wrong ELF class: $lib"
  check_local_dependencies "$stage" "$lib"
done
if ((dry_run)); then
  if ((host_runtime_verified)); then
    log "Dry run successful for archive and ELF checks. Native host compatibility user-confirmed, not independently verified here."
  else
    log "Dry run successful, including local native dependencies."
  fi
  log "No project files modified."
  exit 0
fi
# Do not auto-stop processes: the user may have unsaved Godot work.
log "Close all Godot editors and games ON THE HOST before continuing."
if ((!yes)); then
  read -r -p "Install the pinned upgrade on $branch? [y/N] " answer
  [[ "$answer" == y || "$answer" == Y ]] || die "Cancelled."
fi

# Snapshot all Dart source, generated code and native installation before changes.
# Caches are intentionally excluded; they are rebuilt by pub/build_runner.
mkdir -p "$ROOT/.cache/upgrade"
backup="$(mktemp -d "$ROOT/.cache/upgrade/backup-$(date +%Y%m%d-%H%M%S).XXXXXXXX")"
log "Backing up to $backup"
tar -C "$ROOT" --exclude='src/.dart_tool' --exclude='src/.pub-cache' -cf "$backup/src.tar" src
for item in libgodot_dart.so libdart_dll.so godot_dart.gdextension godot_dart; do
  if [[ -e "$ROOT/$item" ]]; then cp -a -- "$ROOT/$item" "$backup/"; fi
done
if ((git_available)); then
  git -C "$ROOT" status --short > "$backup/git-status.txt"
  git -C "$ROOT" diff --binary > "$backup/git-diff.patch"
else
  printf 'Git metadata unavailable. Host branch (user-confirmed): %s\nFull src snapshot and native backups are available.\n' "$branch" > "$backup/git-status.txt"
fi
mutating=1
exec > >(tee -a "$backup/upgrade.log") 2>&1

# Only replace the two explicit direct dependency constraints, not other YAML.
python3 - "$ROOT/src/pubspec.yaml" "$DART_PACKAGE" "$BUILD_PACKAGE" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
for name, version in (("godot_dart", sys.argv[2]), ("godot_dart_build", sys.argv[3])):
    pattern = rf"^(  {name}:)[ \t]*[^\n#]+?([ \t]*(?:#.*)?)$"
    # Existing Blacksmith declarations use simple scalar versions.
    s, count = re.subn(pattern, lambda m: f"{m[1]} {version}{m[2]}", s, flags=re.M)
    if count != 1:
        raise SystemExit(f"Expected exactly one scalar declaration for {name}")
p.write_text(s)
PY
dart_cmd() {
  (cd "$ROOT/src" && dart "$@")
}
log "Resolving pinned Dart packages"
dart_cmd pub get
deps="$(dart_cmd pub deps --style=compact)"
printf '%s\n' "$deps" | grep -E '^[-] godot_dart(_build)? '
grep -Fq -- "- godot_dart $DART_PACKAGE " <<<"$deps" || die "Unexpected godot_dart resolution"
grep -Fq -- "- godot_dart_build $BUILD_PACKAGE " <<<"$deps" || die "Unexpected generator resolution"
log "Regenerating bindings"
dart_cmd run build_runner clean
dart_cmd run build_runner build
log "Static analysis"
dart_cmd analyze
if ((!skip_tests)); then
  log "Running Dart tests"
  dart_cmd test
fi
log "Installing verified archive files"
for lib in libgodot_dart.so libdart_dll.so godot_dart.gdextension; do
  cp -a -- "$stage/$lib" "$ROOT/$lib"
  cmp -s -- "$stage/$lib" "$ROOT/$lib" || die "Copy verification failed: $lib"
done
# Preserve other existing assets (including any locally retained hot-reload icon).
mkdir -p "$ROOT/godot_dart"
cp -a -- "$stage/godot_dart/." "$ROOT/godot_dart/"
for lib in libgodot_dart.so libdart_dll.so; do
  check_local_dependencies "$ROOT" "$lib"
done
{
  printf 'repository=%s\nrun_id=%s\ncommit=%s\nartifact=%s\narchive_sha256=%s\ngodot_dart=%s\ngodot_dart_build=%s\nenvironment=%s\n' "$REPO" "$RUN_ID" "$COMMIT" "$ARTIFACT" "$ARCHIVE_SHA" "$DART_PACKAGE" "$BUILD_PACKAGE" "$environment"
  printf 'branch=%s\nbranch_verified_by_git=%s\n' "$branch" "$branch_verified"
  printf 'host_runtime_verified_by_user=%s\n' "$host_runtime_verified"
  sha256sum "$ROOT/libgodot_dart.so" "$ROOT/libdart_dll.so"
} > "$backup/installed-version.txt"
if ((git_available)); then
  git -C "$ROOT" diff --stat
else
  log "Git diff unavailable in this container; run git diff --stat on the host."
fi
if ((host_runtime_verified)); then
  log "Upgrade complete (Dart checks and verified archive; launch on host only after strict native checks)."
else
  log "Upgrade complete (static checks; native application validation still required)."
fi
log "Backup and logs: $backup"
if [[ "$environment" == devcontainer ]]; then
  log "NEXT STEPS (on the host, from Blacksmith frontend):"
  cat <<'NEXT'
  (cd src && PUB_CACHE="$PWD/../.pub-cache" dart pub get --enforce-lockfile)
  LD_LIBRARY_PATH="$PWD:${LD_LIBRARY_PATH:-}" ldd ./libgodot_dart.so
  LD_LIBRARY_PATH="$PWD:${LD_LIBRARY_PATH:-}" ldd ./libdart_dll.so
  LD_LIBRARY_PATH="$PWD:${LD_LIBRARY_PATH:-}" godot -e
Do not start Godot if dependency resolution fails, or if either ldd prints missing versions, not found, or undefined symbols (even with exit code 0).
NEXT
else
  log "Next: launch from frontend using LD_LIBRARY_PATH=\"\$PWD:\${LD_LIBRARY_PATH:-}\" godot -e"
fi
log "When switching environments, resolve the local package map again using dart pub get --enforce-lockfile."
