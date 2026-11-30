# Issue #85 / PR #86 — Final backend environment configuration cleanup

## Summary

This revision completes the configuration cleanup on the existing `issue_85`
branch. It keeps one standalone image-based SDK devcontainer, one Compose file
managing PostgreSQL/pgAdmin, one private `.env`, default/idempotent Google Cloud
CLI installation, and backend HTTP port 5100. No new issue, branch or PR was
created, and no merge was performed.

The final request explicitly authorizes completing the existing private `.env`
and restoring the existing external ADC mount. These requirements supersede the
previous revision's unchanged `.env` and optional-mount decisions. Application
business logic, cloud adapters, database schema, migrations and deployment policy
are unchanged. No dispatcher, configuration framework, extra environment file,
CI redesign or next-phase scripts cleanup was introduced.

## Files changed in this final revision

| File | Change |
| --- | --- |
| `.devcontainer/devcontainer.json` | Restores one external read-only ADC bind; moves HTTP binding ownership from `containerEnv` to the private `.env` |
| `src/CloudServices.Api/Program.cs` | Small startup mapping to existing configuration sections; exposes the mapping internally to the integration-test assembly |
| `tests/Blacksmith.IntegrationTests/EnvironmentConfigurationTests.cs` | Mapping, precedence, multiple projects, invalid indices and existing deployment-policy regression coverage |
| `tests/Support/DeploymentApiFactory.cs` | Uses canonical names and overrides both canonical/projected views from the same fixture values after startup mapping; clears inherited projects and removes unused token constant |
| `tests/Blacksmith.IntegrationTests/StorageDeploymentTests.cs` | Removes obsolete token headers/arguments and redundant token cases while retaining consent/no-token/enablement/project safeguards |
| `tests/Blacksmith.PostgreSql.Tests/StorageDeploymentTests.cs` | Removes unused fixture token headers |
| `tests/tooling/test_configuration.py` | Canonical environment contract, multiple projects and required read-only ADC mount assertions |
| `tests/tooling/test_configuration_runtime.py` | Actual isolated CLI/ADC mount checks, frontend test-host compilation and cleanup restricted to generated test resources |
| `../frontend/scripts/fixtures/{design,deployment}-test-backend/Program.cs` | Reads/passes the renamed database connection variable |
| `../frontend/scripts/tests/test_run_local.py` | Replaces obsolete token environment fixtures with neutral markers; retains launcher isolation/shell-evaluation checks |
| `../frontend/src/test_support/deployment_journey_checks.dart` | Removes the unused fake deployment token injection |
| `README.md`, `issue_85_report.md` | Updated configuration/authentication instructions and this report |
| `.env` (private, ignored; excluded from the PR) | Completes required values, renames application keys and removes the obsolete token |

Compose, setup/migration scripts, ports, root SDK user, `/workspaces/backend`,
`/root/.nuget/packages`, original VS Code extensions and separately managed DB/SDK
lifecycles retain the preceding revision's simplified architecture.

## Environment contract and configuration precedence

| Previous environment name | Canonical environment name | Existing configuration key |
| --- | --- | --- |
| `ConnectionStrings__BlacksmithDb` | `BLACKSMITH_DB_CONNECTION_STRING` | `ConnectionStrings:BlacksmithDb` |
| `BlacksmithDeployment__Enabled` | `BLACKSMITH_DEPLOYMENT_ENABLED` | `BlacksmithDeployment:Enabled` |
| `BlacksmithDeployment__ApprovedProjects__N` | `BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_N` | `BlacksmithDeployment:ApprovedProjects:N` |
| `BlacksmithDeployment__Token` | Removed; no replacement | No active consumer |

Standard `ASPNETCORE_URLS`, `GOOGLE_APPLICATION_CREDENTIALS`, `POSTGRES_*` and
`PGADMIN_*` names are preserved. Optional host-side
`BLACKSMITH_DOCKER_NETWORK` already follows the convention.

The mapping runs immediately after `WebApplication.CreateBuilder(args)`, keeping
normal .NET providers, sections and options. Precedence is:

1. Standard configuration section values, including appsettings/default providers.
2. Present canonical keys, projected into those sections.
3. Explicit command-line section overrides, reapplied last.

Canonical command-line keys are also projected. Do not pass secrets as command-
line arguments. Remove stale hierarchical environment exports: they are no longer
the documented environment contract, although the standard .NET provider still
understands hierarchical section keys. No explicit legacy aliases were added.

A supplied canonical project list replaces lower-priority section entries so old
projects do not remain silently approved. Multiple entries and gaps work; indices
must be nonnegative canonical integers. Negative, malformed, leading-zero and
out-of-range indices fail without disclosing configured values. Absent canonical
values preserve existing defaults; empty project values authorize no project.
Command-line section overrides retain normal .NET behavior.

## Completing the private configuration

The existing `.env` now contains the PostgreSQL role/password/database, pgAdmin
login/password, HTTP binding, full application connection, preserved deployment
flag and approved project, and ADC selector. No additional private file or `.env`
template was introduced.

Previously missing values were recovered by comparing historical Compose and
original devcontainer configuration with the stopped SDK's configured connection.
The database role/password/database agreed across these sources. The connection
preserves those credentials and database, with `Host=db` for the Compose network.
The full connection remains explicit rather than assembled in Bash or C#.

This proves configuration agreement, **not** a successful login to the existing
initialized database. No required values remain missing, but actual connectivity
must be checked after manual reconstruction. PostgreSQL initialization variables
do not rotate an existing volume's credentials.

The file remains ignored/untracked and mode 0600. Values were not printed in
reports or command output. Its digest was recorded after the authorized update
and checked again during final validation. Existing deployment values were kept;
the unused token entry was removed. The external ADC contents were never read.

Docker's raw `--env-file` and Compose interpolation have different parsing rules.
The README retains the explicit hidden-input/`COMPOSE_DISABLE_ENV_FILE=1` fallback
for literal values that Compose would interpolate differently, without adding a
second file or shell-sourcing secrets. Host overrides must match the same private
configuration and remain in effect for subsequent Compose commands.

## Google Cloud authentication

The existing external source is preserved with a HOME-relative tracked bind:

- Host source: `$HOME/.config/blacksmith/gcp-service-account.json`.
- Read-only container target: `/run/secrets/blacksmith/gcp-service-account.json`.
- Private selector: `GOOGLE_APPLICATION_CREDENTIALS` points to that target.

The source exists, verified using file metadata only. It stays outside the
repository and is reattached after rebuilding. The host source and container path
are distinct; no machine-specific absolute host path is committed. With remote
Docker, the source must exist on the daemon host.

The static bind makes the host file a prerequisite for creating this devcontainer.
A missing file fails container creation; it is not silently omitted. Compilation
and non-cloud tests do not need valid ADC contents or authentication. Isolated
runtime validation substitutes only the source with an invalid synthetic external
file, preserving the target and read-only mount settings.

Google Cloud CLI remains a default dependency. Setup checks existing installs,
uses the official APT repository when missing, verifies CLI/core storage help,
avoids duplicate owned repository entries, and restores .NET tools/solution.
Repeated preparation remains idempotent. No login, new key, IAM change, project
selection or real cloud operation was performed. Actual credential validity and
IAM permissions remain manual validation.

## Deployment token investigation

The API's deployment policy and endpoints no longer read a deployment-token
setting or validate `X-Blacksmith-Deployment-Token`. Frontend HTTP requests do not
send that header. The private setting and test token injections were leftovers,
so they were removed rather than renamed to another unused variable.

A no-token deployment regression remains. Duplicate test cases differing only in
an ignored token were consolidated, while real consent, Development-only
execution, explicit enablement and exact project allowlisting remain tested and
unchanged. Google SDK OAuth access tokens are unrelated and unchanged. The API
still has the existing trusted-local/single-operator boundary; this revision does
not introduce or remove user authentication. Ignored optional Dart API parameters
remain for source compatibility and have no authorization effect.

## Preserving PostgreSQL and Docker identities

The preserved configuration remains project `backend`, network `backend_default`,
volume `backend_blacksmith_pgdata`, PostgreSQL 16 and mount destination
`/var/lib/postgresql/data`. Compose still manages only `db` and `pgadmin`, keeps
loopback-only default host bindings and a PostgreSQL healthcheck, and makes
pgAdmin depend on database health.

The user's old PostgreSQL/pgAdmin containers had already been removed manually.
The preserved volume/network and stopped existing containers were inspected
read-only. No existing user resource was started, stopped, removed or rebuilt.
No database login, records deletion, schema reset, migration, volume-removing
Compose shutdown or Docker pruning was executed against that environment.

Runtime validation uses generated projects, new private networks/volumes,
synthetic credentials and random loopback ports. Cleanup removes only those new
resources, checking generated volume ownership. It does not use a volume-removing
Compose shutdown. Final metadata comparisons are reported below.

## Validation

The final complete run passed after correcting test-fixture configuration timing.
No test framework or package dependency was added.

| Check | Final result |
| --- | --- |
| Bash syntax: existing install, migrations and private-PostgreSQL scripts | Passed |
| Migration helper help and dry-run from `backend/` | Passed; no migration/rehearsal/apply executed |
| Configuration/setup regression tests | 18 passed |
| Actual Dev Containers CLI startup and configured post-create hook | Passed using the existing VS Code extension's bundled CLI |
| Real default gcloud installation and core storage help | Passed without authentication |
| Repeat dependency preparation | Passed; APT history/source/key metadata unchanged and one owned repository entry |
| Canonical SDK variables, HTTP binding and multiple projects | Passed using synthetic values |
| ADC mount | Passed: external synthetic source, correct target, Docker `RW=false` |
| Loopback bindings and bounded unhealthy DB failure | Passed using disposable projects |
| Complete tooling suite | **23 passed**, including five real Docker/CLI cases; 537.431 seconds |
| Release solution build | Passed; **0 warnings, 0 errors** |
| Application suite | **97 passed** |
| Integration suite | **147 passed**, including 12 new mapping/policy cases |
| PostgreSQL-specific suite | **50 skipped**, 0 executed; `BLACKSMITH_TEST_POSTGRES` explicitly empty |
| Frontend Design and deployment test-host builds | Both passed; **0 warnings, 0 errors** |
| Frontend launcher regression suite | **12 passed** |
| Actual API startup and `/db/ping` on port 5100 | Passed against the disposable PostgreSQL server with a delimiter/quote-containing synthetic password |
| Private file and preserved Docker metadata | Passed: completed `.env` digest/mode/ignore status, credential agreement, original container states/start times, volume creation metadata and network ID unchanged; no generated test resources remain |
| Tracked whitespace checks | Passed with the existing CRLF convention respected |

An initial full run failed one tooling case because 31 HTTP integration scenarios
received `403`: WebApplicationFactory applies configuration overlays after the
startup projection. The corrected fixture supplies its single set of values to
both canonical/projected keys and clears inherited projects. The final full
rerun above has no failures. Production deployment policy was not relaxed to make
tests pass.

Final read-only checks also validated the actual private Compose model without
printing it: only `db`/`pgadmin`, original private credentials, preserved physical
volume/network names and default loopback bindings. Existing container IDs and
states/start timestamps match the baseline; the original volume creation metadata
and network ID match as well. No generated test containers, networks or volumes
remain. The private `.env` matches its post-update digest, remains ignored and
untracked, and retains mode 0600. These checks do not establish database contents
or credential validity through a live login.

Commands from the repository root:

```bash
python3 -m unittest discover -s frontend/scripts/tests -p test_run_local.py -v
bash -n backend/scripts/install_dependencies.sh
bash -n backend/scripts/migrations.sh
bash -n backend/scripts/test-postgresql.sh

BLACKSMITH_TOOLING_DOCKER_TESTS=1 \
BLACKSMITH_TOOLING_NUGET_CACHE=/tmp/blacksmith-issue85-final-nuget \
BLACKSMITH_TOOLING_RESULTS=/tmp/blacksmith-issue85-final-verified-results \
python3 -m unittest discover -s backend/tests/tooling -v
```

The cache path above is the local validation copy, not a required permanent
project setting. Restore used that copied offline cache and disabled NuGet
vulnerability auditing **only in the synthetic snapshot**; online NuGet access
and vulnerability auditing were not validated. Project dependencies/restore
settings are unchanged. Logs and TRX counters are retained under
`/tmp/blacksmith-issue85-final-verified-results` and contain synthetic test context.
The 50 PostgreSQL tests are skipped, not counted among the 244 passing backend
tests. Without explicit runtime opt-in the five Docker/CLI cases are also skipped.

## Remaining limitations and manual checks

- No required private values remain missing. Recovered credentials agree across
  existing configurations, but were not tested against the preserved database.
- Recreate DB/pgAdmin and rebuild the actual SDK manually using the next section.
  The user's existing resources were not started/rebuilt during this task.
- The real ADC source exists; its contents/validity/IAM permissions and actual
  cloud operations were not checked. Only the isolated synthetic mount was tested.
- Graphical VS Code attachment/port-forwarding, HTTPS, direct host SDK execution
  and Godot/Dart E2E were not run. The frontend hosts were compiled, not launched,
  because their normal startup applies migrations to disposable databases.
- The specialized PostgreSQL migration/concurrency cases remain skipped. No
  existing database was migrated or tested. SQLite passing and a disposable DB
  ping do not provide PostgreSQL schema/concurrency coverage.
- Migration helper compatibility covers syntax/help/dry-run and existing
  service/workspace/database contracts, not backup/rehearsal/apply execution.
  Its legacy fixed database, container default and `PG_USER` interface are
  unchanged; their broader cleanup belongs to the deferred scripts phase.

## Exact manual reconstruction procedure

These commands are provided for the operator and were **not executed against the
existing development services** during this task. From the host:

```bash
cd /home/dexter/Documents/isometric_map_test/blacksmith/backend
docker volume inspect backend_blacksmith_pgdata --format '{{.Name}}'
docker network inspect backend_default --format '{{.Name}}'
test -r "$HOME/.config/blacksmith/gcp-service-account.json"
docker compose -p backend config --quiet
docker compose -p backend up -d --wait --wait-timeout 60 db pgadmin
docker compose -p backend ps
```

Stop if the preserved volume/network or external source is missing. The explicit
project selector prevents a host project override from selecting a replacement
volume. Keep any literal-value fallback exports in effect when applicable. Do
not reset the volume or change credentials to make startup succeed.

Open this `backend` folder in VS Code. In the Command Palette select **Dev
Containers: Rebuild and Reopen in Container**, or **Dev Containers: Rebuild
Container** if already attached. The configured post-create command installs or
verifies gcloud and restores dependencies; it does not start the API, authenticate
or migrate the database. A plain reopen of an old container does not apply new
mount/environment settings.

If the standalone `devcontainer` CLI is already available, the equivalent manual
SDK reconstruction command from this same `backend/` directory is:

```bash
devcontainer up --workspace-folder "$PWD" --config .devcontainer/devcontainer.json --remove-existing-container
```

This deliberately replaces the SDK associated with this workspace, then runs its
lifecycle hooks; it does not recreate Compose database services. It was not run
against the user's workspace. The VS Code command above works without installing
a standalone CLI.

In the rebuilt SDK terminal:

```bash
cd /workspaces/backend
test "$GOOGLE_APPLICATION_CREDENTIALS" = /run/secrets/blacksmith/gcp-service-account.json
test -r "$GOOGLE_APPLICATION_CREDENTIALS"
gcloud --version
dotnet build BlacksmithBackend.sln --configuration Release --no-restore
dotnet test BlacksmithBackend.sln --configuration Release --no-build --no-restore
dotnet run --project src/CloudServices.Api --urls http://0.0.0.0:5100
```

Confirm private localhost forwarding of 5100 in VS Code. From the host:

```bash
curl --fail http://localhost:5100/cloud_services/ping
curl --fail http://localhost:5100/db/ping
```

These read-only probes verify reachability and database time/connectivity; they
do not validate schema currency or Google credentials. No migration command is
required simply to reconstruct these services. The unchanged migration helper
still requires the correct explicit `DOTNET_CONTAINER`/`PG_USER` and assumes the
fixed database documented in README; its broader cleanup is deferred.
