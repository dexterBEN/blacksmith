# Issue #85 / PR #86 — Development environment revision

## Result

The review requested configuration cleanup within the original development
workflow. This revision restores one standalone SDK devcontainer and one Compose
file for PostgreSQL/pgAdmin, installs Google Cloud CLI by default, and preserves
developer-owned deployment settings. It retains the credential externalization,
loopback bindings, PostgreSQL readiness and port 5100 improvements.

Changes are on the existing `issue_85` branch, revising implementation commit
`f2dad2a`. No new issue, branch or pull request was created and no merge was
performed. No domain/controller/service/repository/provider/schema changes,
framework upgrades, dispatcher, CI workflow or frontend refactor are included.

## Decisions corrected following review

| Rejected first implementation | Final implementation |
| --- | --- |
| Separate local/cloud devcontainer configurations | One image-based `.devcontainer/devcontainer.json`, using the original base-branch SDK setup as reference |
| Compose SDK service and profile | Compose manages only `db` and `pgadmin`; VS Code manages its standalone SDK |
| Cloud-specific Compose override | Removed; only `docker-compose.yml` remains |
| Forced deployment disablement and empty ADC selector | Removed; developer settings pass through Docker `--env-file` unchanged |
| Optional gcloud installation | Required default setup dependency, installed only when missing and verified on every preparation run |
| Compose-managed SDK lifecycle / editor shutdown leaves SDK running | Original image-based lifecycle: closing the editor stops its SDK container; DB services remain separately managed |

Root user, .NET SDK 8 image, `/workspaces/backend`, VS Code extensions, and the
root NuGet cache contract are preserved. The workspace bind is expressed using
`workspaceMount`, avoiding a duplicate default mount at the same destination.

## Final relevant directory structure

```text
backend/
  .env                              # existing private file, ignored and unchanged
  .config/dotnet-tools.json          # existing pinned EF tool, unchanged
  .devcontainer/
    devcontainer.json               # the only backend devcontainer configuration
  docker-compose.yml                # db + pgadmin only
  scripts/
    install_dependencies.sh         # gcloud install/check + .NET preparation
    migrations.sh                   # unchanged legacy helper
    test-postgresql.sh              # unchanged private-server test helper
  src/CloudServices.Api/
    Properties/launchSettings.json  # HTTP 5100; retained HTTPS support
    CloudServices.Api.http          # existing read-only /cloud_services/ping
  tests/tooling/
    test_configuration.py           # standard-library model/setup regression checks
    test_configuration_runtime.py   # actual CLI + isolated Docker checks
  README.md                         # maintained backend documentation entry point
  issue_85_report.md                 # this updated implementation/PR report
```

The removed files are `.devcontainer/cloud/devcontainer.json` and
`.devcontainer/docker-compose.cloud.yml`. No additional permanent documentation or
environment files were introduced. The referenced original scripts audit was
already absent from this checkout; none was removed by this revision.

## Configuration and data preservation

- The existing `.env` was inventoried by variable **names only**, preserved byte
  for byte, and remains ignored/untracked. Existing deployment enablement,
  approved-project and legacy token entries were not edited or printed.
- The operator must add `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`,
  `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD`, and the application setting
  `ConnectionStrings__BlacksmithDb` privately, using the actual existing values.
  No passwords/roles/databases were invented, replaced or rotated.
- A separate connection string is retained deliberately. Safe derivation needs
  Npgsql-aware escaping and a choice between container `db:5432` and host loopback/
  published port. Adding a serializer/environment loader would expand this
  configuration-only revision. Keep the bootstrap variables and full application
  connection consistent in the same private file; Npgsql quoting is documented
  and exercised with semicolons, embedded quotes and whitespace.
- Docker loads raw single-line `KEY=value` entries with `--env-file`. Compose uses
  its own dotenv/interpolation parser and passes only explicit DB/admin settings.
  Neither mechanism shell-sources the file, and Compose interpolation alone does
  not export application settings to the SDK or host.
- For values interpreted differently by Compose (for example literal `$`), the
  README documents the explicit host fallback: `COMPOSE_DISABLE_ENV_FILE=1` plus
  hidden input/export of the five existing values from the same private file.
  This avoids a second file, silent credential rewriting or an executable loader.
  A focused regression check covers that literal-value path.
- Compose project `backend`, volume key `blacksmith_pgdata`, physical volume
  `backend_blacksmith_pgdata`, network `backend_default`, service names `db` and
  `pgadmin`, and their existing persistence responsibilities are retained.
  PostgreSQL/pgAdmin credentials are required environment inputs without secret
  defaults; host bindings remain loopback with explicit port/interface overrides.
- The standalone devcontainer joins `backend_default`, with an optional **host**
  `BLACKSMITH_DOCKER_NETWORK` override for an intentionally different project.
  The Docker client resolves this before the container environment file is loaded.
- The PostgreSQL healthcheck remains; pgAdmin requires health and documented
  `compose up --wait --wait-timeout 60` bounds readiness. The SDK does not start or
  recreate Compose services: start the intended DB/network first.

Changing PostgreSQL initialization variables does not change credentials already
stored in the existing volume. Container-name/port changes from the initial PR
still need an operator-planned recreation, preserving that volume. Existing
services, roles, data, schema, migrations and volumes were not changed in this
validation. Previously committed credentials remain in Git history; any rotation
is a separate coordinated operator action, not part of this revision.

## Dependency preparation and cloud behavior

`install_dependencies.sh` now:

1. Handles help/argument errors without side effects and checks the .NET SDK.
2. Checks whether gcloud is installed. Only the missing case uses root/APT, checks
   installed prerequisites, and installs the missing prerequisite packages plus
   `google-cloud-cli` using noninteractive commands.
3. Uses the official Google HTTPS APT key/repository procedure. The dedicated
   source file is written with one canonical entry instead of appended. Duplicate
   owned entries can be normalized during installation; unrelated entries or a
   Google source managed elsewhere cause a clear failure and manual review rather
   than silent overwriting or a second repository definition.
4. Verifies `gcloud --version` and the core `gcloud storage --help` command group.
   An existing broken CLI fails clearly instead of triggering an automatic reinstall.
5. Restores the pinned local .NET tools and `BlacksmithBackend.sln` from the backend
   directory, including when invoked from another directory with spaces in its path.
   Download, installation, verification and restore failures return nonzero.

The provider uses Google.Cloud.Storage.V1 directly; no additional GCP components,
Kubernetes plugins, App Engine packages or emulators are required by the current
project. No optional components are installed separately. CLI presence does not
change deployment enablement, authenticate, select a project, generate service-
account keys, alter IAM or access cloud resources.

No ADC bind mount or selector is forced. Credential-free startup, compilation and
non-cloud testing are supported. Developer-owned settings are preserved, including
an explicitly configured selector; real cloud operations still require valid ADC
and all existing Development/enablement/allowlist/request-consent safeguards.

A single image-based config cannot cleanly omit a static file bind when the host
file is absent. The default therefore has no such mount. The README explains
manual ADC login when needed and proposes, **for operator review**, adding a
verified external read-only file bind to the same devcontainer configuration.
This proposal is not an automatic mount, second environment or new credential
file. It deliberately makes the source a prerequisite only for the developer who
opts into that local change. Authentication was not executed during validation.

## Final development workflow

1. Privately complete the existing `.env` using the matching stored database
   credentials and Npgsql connection, reviewing any special-character fallback.
2. From `backend/`, validate with `docker compose config --quiet` and start the
   existing intended DB project with `docker compose up -d --wait --wait-timeout
   60 db pgadmin`, after authorizing any required service recreation.
3. Open `backend/` in VS Code and reopen in its single devcontainer. Post-create
   installs/verifies gcloud and restores .NET tools/dependencies; it does not start
   the API, authenticate or migrate the database.
4. Build Release, then run `dotnet run --project src/CloudServices.Api --urls
   http://0.0.0.0:5100`. VS Code forwards 5100 locally. Check the existing read-only
   `/cloud_services/ping` and `/db/ping` endpoints. Database readiness/connectivity
   does not prove schema currency; migration application remains deliberate.
5. Run the existing .NET suites. Supply the standalone SDK ID explicitly to
   `DOTNET_CONTAINER` for the legacy migration helper; supply `PG_USER` when its
   old default does not match. Do not use destructive tests against the dev DB.

The unchanged frontend snapshot launcher accepts the SDK ID and continues using
`/workspaces/backend`, `/root/.nuget/packages`, root execution and the SDK's private
connection setting. No frontend compatibility change was required. The existing
migration/private-PG helpers retain their interfaces and service/database/workspace
contracts. Their legacy container nickname, fixed database, stale help name and
private-server prerequisites are documented; their broader refactor remains deferred.

## Validation

No new test framework dependencies were introduced. Rejected architecture tests
were removed or rewritten to verify the single image-based environment and actual
installation behavior. All runtime DB writes were limited to new isolated test
projects/databases; no EF migration or real cloud operation was executed.

| Validation | Result |
| --- | --- |
| Bash syntax for all three existing backend scripts | Passed |
| JSON / single devcontainer / Compose model and script checks | 18 regression checks passed |
| Actual Dev Containers CLI startup and configured post-create hook | Passed with VS Code extension's bundled CLI 0.91.0 |
| Real gcloud APT installation | Passed; `google-cloud-cli` 594.0.1-0 installed, CLI/core storage help verified without authentication |
| Repeated dependency preparation | Passed; APT history, repository and key metadata unchanged, one repository entry |
| Actual environment propagation | Passed; synthetic deployment flag/allowlist/token/ADC selector unchanged, no external ADC mount, root cache preserved |
| Loopback bindings / bounded unhealthy DB failure | Passed in isolated Docker environments |
| Complete tooling run | 23 passed: 18 model/setup checks + 5 runtime checks |
| Local tools and solution restore | Passed in actual configured lifecycle hook |
| Release solution build | Passed, 0 warnings / 0 errors |
| Application tests | 97 passed |
| Integration tests | 136 passed |
| PostgreSQL-specific facts | 50 skipped; `BLACKSMITH_TEST_POSTGRES` explicitly empty |
| API startup / DB connection on port 5100 | Passed against the disposable DB with a quote/delimiter-containing synthetic password |
| Migration helper compatibility | Bash syntax, help/dry-run and unchanged service/database/workspace interfaces checked; no apply/rehearsal executed |
| Private file preservation / final cleanup | `.env` digest unchanged, ignored and untracked; no synthetic SDK containers, networks or volumes remain; original PostgreSQL/pgAdmin IDs remain running |

Commands from the repository root:

```bash
python3 -m unittest discover -s backend/tests/tooling -p test_configuration.py -v
bash -n backend/scripts/install_dependencies.sh
bash -n backend/scripts/migrations.sh
bash -n backend/scripts/test-postgresql.sh

BLACKSMITH_TOOLING_DOCKER_TESTS=1 \
BLACKSMITH_TOOLING_NUGET_CACHE=/tmp/blacksmith-issue85-nuget \
BLACKSMITH_TOOLING_RESULTS=/tmp/blacksmith-issue85-review-results \
python3 -m unittest discover -s backend/tests/tooling -v
```

The full run completed successfully in 222.749 seconds. The documented literal-
dollar fallback regression was also run separately after its final adjustment.
Without runtime opt-in, the five Docker/CLI cases are explicitly skipped.

The runtime harness uses a generated workspace and `blacksmith_issue85_<UUID>`
Compose project, private network/volume, synthetic credentials and random loopback
host ports. It invokes the installed extension's actual CLI with `up
--skip-post-create`, copies an existing package cache into that new SDK, then calls
`run-user-commands` to execute the real configured post-create hook. A temporary
NuGet.Config restricts the snapshot to that copied cache and `NuGetAudit=false`;
repository restore settings and dependencies remain unchanged. Online NuGet
availability/vulnerability auditing was not validated. Google package installation
used the real public APT service. Logs/counters under
`/tmp/blacksmith-issue85-review-results` contain synthetic context only.

Useful setup tests run without privileges/network by relocating APT paths in a
temporary script copy and stubbing commands. They cover missing/broken CLI,
installation/download/key/restore failures, missing prerequisites, duplicate owned
source entries, preservation of operator-managed/custom sources and repeat runs.
These mocks supplement the actual installation; they are not presented as runtime
proof on their own.

## Remaining limitations and manual actions

- Add the six missing private values to the existing `.env`; do not rotate the
  actual database role/password or replace its named volume to satisfy setup.
- Coordinate any existing container recreation manually. The SDK uses its original
  separate lifecycle and requires the correct Compose network to exist first.
- Use the documented literal-value fallback if the raw environment file cannot be
  interpreted consistently by Compose. Supply any nondefault ports/project
  explicitly when Compose's dotenv reader is disabled.
- Review the optional external ADC mount proposal only if that workflow is needed.
  The default starts without credentials; real cloud authentication/provisioning
  and the proposed mount were not tested or performed.
- The actual CLI startup/hook was validated, including installation and environment
  propagation. The graphical VS Code connection/forwarding UI, HTTPS/IIS Express,
  direct host SDK path and Godot E2E were not run. Frontend compatibility was
  checked against its unchanged launcher and actual SDK user/cache/connectivity.
- SQLite/integration passing and DB ping are not PostgreSQL schema/concurrency
  coverage. The 50 specialized facts remain explicitly skipped. The private PG
  runner still requires unprivileged execution and PostgreSQL server binaries;
  its full execution, migration backup/rehearsal/apply and future tooling phases
  are outside this revision.

The revised implementation remains subject to PR review. It has not been merged.
