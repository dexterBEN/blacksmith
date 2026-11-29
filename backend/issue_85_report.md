# Issue #85 — Backend configuration and environment cleanup

## Problem and result

The default backend devcontainer required an external Google Cloud credential file
and installed gcloud with privileged apt commands, even for local development.
Compose and the devcontainer also embedded development credentials, exposed
database/admin ports on all host interfaces, and disagreed with the API launch
profiles about the HTTP port.

Local development now uses the existing private `backend/.env`, a shared Compose
configuration, loopback database/admin bindings and .NET-only preparation. Cloud
access is an explicit alternate devcontainer configuration. API business logic,
deployment safeguards, dependencies and database schema are unchanged.

## Repository review and scope

- Implementation started on `issue_85` at
  `4e8be7d3cae97f7a9f6dbeb1d82d064a362f0322`, matching the audited commit cited by
  [issue #85](https://github.com/dexterBEN/blacksmith/issues/85).
- The referenced `backend/backend_scripts_audit.md` was absent from this checkout.
  No audit report was removed or recreated; the ticket's findings were checked
  against the current configuration, setup script and frontend fixture directly.
- Only private environment **names** were inventoried:
  `BlacksmithDeployment__Enabled`, `BlacksmithDeployment__ApprovedProjects__0`,
  `BlacksmithDeployment__Token`. Database/application/pgAdmin variables therefore
  require an operator's private additions before adopting the new configuration.
- The existing `.env` was not modified, overwritten, committed or printed. A
  before/after digest comparison confirms it is unchanged, and Git still ignores it.
  No additional repository environment files were introduced.
- Docker metadata confirmed the existing database volume and network are
  `backend_blacksmith_pgdata` and `backend_default`. Their identities are preserved.

## Changes

### Private configuration and Compose

- Removed tracked database/pgAdmin credentials and the devcontainer's embedded
  connection string. Required interpolation fails clearly for missing **or empty**
  settings, without credential defaults: `POSTGRES_USER`, `POSTGRES_PASSWORD`,
  `POSTGRES_DB`, `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD`, and
  `ConnectionStrings__BlacksmithDb`.
- Kept `backend/.env` as the single local configuration source. Compose explicitly
  maps database/admin variables; the SDK uses `env_file` plus documented environment
  overrides. This provides real process propagation rather than relying on
  interpolation to export variables implicitly. The file is never shell-sourced.
- Declared Compose project `backend`, preserving the historical named volume and
  network. Removed fixed container names; service names and Compose container IDs
  replace machine-specific naming assumptions.
- Bound PostgreSQL/pgAdmin to `127.0.0.1` by default. Host ports and bind addresses
  are configurable through `POSTGRES_PORT`, `PGADMIN_PORT`,
  `POSTGRES_BIND_ADDRESS` and `PGADMIN_BIND_ADDRESS`.
- Added a bounded PostgreSQL healthcheck and `service_healthy` dependencies. The
  documented startup command uses `up --wait --wait-timeout 60`; readiness failures
  return nonzero and do not automatically stop services or modify their data.

### Local and optional cloud development

- Added a Compose `sdk` service behind the `devcontainer` profile. Both devcontainer
  configurations share its image, workspace, network and readiness contract.
  Ordinary DB/pgAdmin startup does not launch the SDK or API process.
- Preserved .NET SDK 8, root execution, `/workspaces/backend`, and the
  `/root/.nuget/packages` cache contract used by the existing frontend snapshot
  launcher. No frontend files or fixtures were modified.
- The default devcontainer has no credential mount and forces cloud deployment
  off, including when an older private `.env` contains an enabled cloud flag.
  Its ADC selector is empty. Closing the editor leaves services running.
- Added `.devcontainer/cloud/devcontainer.json` and an explicit cloud Compose
  override. `BLACKSMITH_ADC_FILE` selects an existing external host file mounted
  read-only; missing paths are not silently created. The override defaults cloud
  enablement to false and honors explicit private enablement only when selected.
- Preserved the adapter's lazy credential resolution and all existing Development,
  project allowlist and per-request consent safeguards. No token requirement was
  added. No Google Cloud operations were performed.
- Replaced default apt/gcloud installation with .NET preparation only:
  `dotnet tool restore`, then `dotnet restore BlacksmithBackend.sln`. The script
  works from other directories, handles spaces, provides side-effect-free help,
  reports a missing SDK clearly, and propagates failures. Optional CLI installation
  is now a deliberate operator step linked to Google's official instructions.

### API defaults and documentation

- Aligned HTTP launch profiles, including IIS Express, with port `5100`;
  HTTPS `7147` and IIS Express SSL port `44342` remain available.
  Explicit `--urls` overrides and frontend fixture ports remain supported.
- Replaced the obsolete WeatherForecast example with the existing read-only
  `GET /cloud_services/ping`, which needs neither PostgreSQL nor GCP.
- Kept container API binding `0.0.0.0:5100`, without Docker host port publishing;
  Dev Containers requests a localhost forward. The README distinguishes container
  listening, host forwarding, host SDK execution and database host/container ports.
- Updated `backend/README.md` with variable ownership, literal-value quoting,
  private setup, readiness, cloud opt-in and existing-volume transition steps.
  Updated only the stale backend setup summary in the root README. The backend
  README remains the maintained backend documentation entry point.

## Validation

Validation uses Python's standard library and synthetic temporary configuration;
no new test framework dependencies were added. Compose version: `2.40.3`.

| Check | Result |
| --- | --- |
| `bash -n backend/scripts/install_dependencies.sh` | Passed |
| Python syntax; devcontainer/launch JSON parsing | Passed |
| Configuration/setup regression checks | 15 passed; includes missing/empty settings, literal dollars/spaces, overrides, historical volume/network names, cloud separation and setup failure propagation |
| Opt-in isolated Docker checks | 5 passed; complete tooling run: 20 passed, including successful ownership restoration and cleanup |
| Local .NET tools and solution restore | Passed in disposable SDK without usable ADC or gcloud |
| Release solution build | Passed, 0 warnings and 0 errors |
| `Blacksmith.Application.Tests` | 97 passed |
| `Blacksmith.IntegrationTests` | 136 passed |
| `Blacksmith.PostgreSql.Tests` | 50 skipped with `BLACKSMITH_TEST_POSTGRES` explicitly empty |
| Existing `/cloud_services/ping` and `/db/ping` on 5100 | Passed against disposable API/PostgreSQL, without applying migrations |
| Private `.env` preservation and Git ignore | Passed |
| Final Docker cleanup / existing services | No test containers, networks or volumes remain; original PostgreSQL/pgAdmin container IDs remain running |
| Whitespace validation | `git -c core.whitespace=cr-at-eol diff --check` passed; existing CRLF files retain their line endings |

Commands from the repository root:

```bash
python3 -m unittest discover -s backend/tests/tooling -v
bash -n backend/scripts/install_dependencies.sh

BLACKSMITH_TOOLING_DOCKER_TESTS=1 \
BLACKSMITH_TOOLING_NUGET_CACHE=/tmp/blacksmith-issue85-nuget \
BLACKSMITH_TOOLING_RESULTS=/tmp/blacksmith-issue85-results \
python3 -m unittest discover -s backend/tests/tooling -v
```

The default Python invocation runs 15 checks and skips the five explicitly opt-in
Docker cases. Runtime validation creates generated `blacksmith_issue85_<UUID>`
projects, separate networks/volumes, random loopback host ports and synthetic
credentials. It verifies actual SDK environment values, Docker port bindings,
read-only mount metadata using an invalid dummy file, missing-file rejection,
bounded failure for a deliberately unhealthy PostgreSQL server, and API/DB pings.
The test helper returns its temporary root-written files to the host user before
cleanup; it never changes permissions on the working repository.

The .NET commands inside the disposable snapshot were:

```bash
bash scripts/install_dependencies.sh
dotnet build BlacksmithBackend.sln --configuration Release --no-restore --nologo
dotnet test BlacksmithBackend.sln --configuration Release --no-build --no-restore \
  --logger trx --results-directory /workspaces/backend/test-results
```

An existing package cache was copied out of the stopped SDK container and copied
into the disposable SDK. For offline repeatability, the temporary snapshot used
only that cache as its NuGet source and `NuGetAudit=false`. No repository NuGet
configuration changed; online package availability/vulnerability auditing was not
validated. Runtime logs/counters retained under `/tmp/blacksmith-issue85-results`
contain synthetic test context, not private development configuration.

## Required operator steps and limits

1. Privately add the six required settings to the existing `.env`, matching the
   database/role/password already held in the existing volume. Use `Host=db` and
   container port 5432 in the SDK connection. Direct host execution needs explicit
   private environment injection with the published host address/port.
2. Leave the development project identity unchanged. Coordinate any container
   recreation required for the new names/bindings/devcontainer setup. This work did
   not stop, recreate or start existing development services, delete their volumes,
   rotate roles/passwords, modify data or apply migrations.
3. Arrange credential rotation separately: removing values from tracked files
   does not remove previously committed credentials from Git history. Environment
   changes alone do not rotate credentials inside an existing PostgreSQL volume.
4. Use the alternate cloud configuration only deliberately, with a protected
   external ADC path and reviewed enablement/allowlist settings. No real credential
   file contents were inspected and no real cloud resource was accessed.

PostgreSQL health and `/db/ping` establish readiness/connectivity, not migrated
schema correctness or PostgreSQL-specific concurrency coverage. The 50 skipped
facts are not reported as passing. Full VS Code container recreation/port forwarding,
HTTPS/IIS Express, direct host SDK execution and graphical Godot E2E were not run; frontend
compatibility was checked against its unchanged launcher and the actual root SDK
cache/user contract. Real cloud authentication/provisioning was not tested.

The unified dispatcher, migration/backup hardening and migration-add documentation,
private PostgreSQL runner refactoring, required PostgreSQL lane and CI remain
deferred to later phases. In particular, `migrations.sh` retains its stale help name,
fixed database/container assumptions and independent `PG_USER` setting; its behavior
was not changed. No Dockerfile, framework/dependency upgrade, business logic,
controller, provider, repository or schema change is included.
