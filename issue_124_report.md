# Issue #124 — Establish Safe Cloud Storage Object Access

**Issue:** [#124](https://github.com/dexterBEN/blacksmith/issues/124), prerequisite for [#123](https://github.com/dexterBEN/blacksmith/issues/123).  
**Date:** January 2, 2027, America/Toronto.  
**Branch:** `issue_124`.  
**Starting commit:** `f3054eebfd8b5a67c6c9125e30c9ef473b7b1bf2`.

## Result and scope

Implemented the internal object-access foundation: explicit local request policy, strict current-deployment resolution, read-only live managed-bucket verification, and a callback execution boundary that retains a PostgreSQL shared session lock until the operation and cleanup finish.

**No object listing, upload, download or deletion implementation or public route was added.** No production diagnostic endpoint exists. The future listing issue must use this boundary; it is not implemented by this prerequisite.

The existing resource/configuration/lifecycle architecture remains intact. Domain entities, database mappings/migrations, dependency versions, frontend, development environment, credentials and IAM were not changed. Existing test assertions were not removed or weakened.

## Preparation and baseline

- The existing branch and clean tracked working tree matched the audited commit. The only initial untracked file was the empty `issue_124_report.md`.
- Verified all 137 tracked backend files against the #123 audit's SHA-256 baseline: no intervening backend changes. Re-read the relevant lifecycle, repository, policy, provider, DI and networking implementation rather than repeat the full audit.
- Confirmed the existing lock key: the first signed little-endian 64 bits of SHA-256 over `Guid.ToByteArray()`. Lifecycle admission acquires that exclusive transaction advisory lock before the resource row lock; its transaction commits before Google execution.
- Confirmed scoped application/repository services and the shared scoped lifecycle store. The new admission manager is singleton per API host; its connections are independent of scoped EF contexts.
- Baseline evidence from the unchanged audited commit included 99 passing Application tests and 150 passing integration tests after the previously documented rerun. A fresh supported PostgreSQL baseline ran **50 tests: 50 passed, zero skipped**.
- [Credential-remediation issue #4](https://github.com/dexterBEN/blacksmith/issues/4) was still **open** when checked. No secret values were inspected, displayed or used. No real-cloud validation or permission expansion was attempted.
- The developer SDK container `5deee604b8f3` was stopped. PostgreSQL `ac10536b2489` was healthy. No host listener on port 5100 was present at preparation. The SDK was not started and the existing database was not queried or modified.

The proposed shared-session mechanism did not require a replacement design or schema change. Two focused implementation details supplement the audit: a strict read-only verification port, and controlled lifecycle admission timeout handling. Both are described below.

## Architecture and execution lifetime

```text
Future resource-scoped object endpoint — not added here
    |
    v
IStorageObjectAccess.ExecuteAsync(resourceId, callback, requestToken)
    |
    +--> API request policy
    |      disabled by default / Development / reviewed exposure
    |      exact Host + Origin checks / existing deployment enablement
    |
    +--> Infrastructure admission
    |      bounded per-host slots + dedicated pooled PostgreSQL session
    |      pg_advisory_lock_shared(existing resource key)
    |
    +--> Application eligibility
    |      fresh aggregate + owning Design + deletion receipt
    |      current successful revision + consistent frozen binding
    |      approved server-resolved project
    |
    +--> ICloudBucketVerifier
    |      independent project resolution + bucket metadata GET
    |      existing managed ownership/settings verification
    |
    +--> await callback(immutable verified target, linked token)
    |
    +--> stop connection monitor
    +--> confirm shared unlock, then return connection and slot
    v
Return callback result

Existing deployment/deletion service
    -> same resource key, exclusive transaction advisory lock
    -> waits while admitted shared callbacks are active
    -> existing durable intent/claim/receipt, then cloud call
```

No SQL transaction is retained across verification or callback I/O. The callback is awaited inside the lease scope; no public resolve-only method returns a verified target after releasing coordination.

Future callbacks must honor cancellation, complete all I/O before returning, and avoid deferred streams/tasks or lifecycle commands. In particular, future HTTP streaming must execute inside this boundary, not in a later action-result execution after the callback has returned.

## Implementation details

### 1. Trusted-local policy and validated configuration

`StorageObjectAccessPolicy` is called by the application coordinator itself. Checking access is therefore not left to an optional controller check. Calls without an HTTP request context are denied.

The configuration section is `CloudStorageObjectAccess`:

| Option | Default / supported values |
| --- | --- |
| `Enabled` | `false` |
| `Exposure` | Unset by default; enabling requires `HostLoopback` or `IsolatedDevelopmentNetwork` |
| `AllowedHosts` | `localhost`, `127.0.0.1`, `[::1]` when not configured |
| `AllowedOrigins` | Empty: requests carrying Origin are rejected |
| `MaxConcurrentOperations` | 4; allowed range 1–16 |
| `AdmissionTimeoutSeconds` | 5; allowed range 1–30 |
| `OperationTimeoutSeconds` | 30; allowed range 1–300 |

Options are validated on host startup. Missing enablement remains disabled; invalid limits, wildcard/malformed allowlists and contradictory enabled exposure fail closed. Host-loopback mode accepts only loopback host configuration.

Security allowlists **replace** defaults. .NET binding otherwise appends to initialized arrays; a regression test verifies that replacing the host allowlist actually removes localhost. Explicit empty host arrays are rejected, including case-insensitive configuration keys. Origins must be exact canonical HTTP(S) authorities with no path, credentials, wildcard or trailing slash. Duplicate/malformed origins and hosts are denied.

Existing Development/deployment enablement and approved-project policy are reused intentionally. The project is checked only after resolving the frozen server-side binding, before provider access. There is no caller bucket/project/credential override and no new token/authentication scheme.

Global permissive CORS does not bypass the application request check: denied simple POST requests cannot reach verification. Native requests without Origin still require a trusted network boundary. Forwarded host/IP headers and container-side remote addresses are not used to grant trust.

`Exposure` is an operator acknowledgement, not automatic firewall discovery. The checked-in devcontainer uses localhost host forwarding; Compose does not publish the API and publishes DB/pgAdmin on loopback by default. Enabling the feature requires checking actual host exposure. A container's `0.0.0.0` Kestrel binding does not prove host-side isolation. No enabled live deployment was certified here: the backend was stopped during preparation.

### 2. Conservative deployed-target resolution

The coordinator reads the existing no-tracking resource aggregate, including configuration, classification and deployment history, after shared admission. It also checks Design existence and the deletion store. Existing repository ports suffice; no EF query or API DTO was added to the application boundary.

It rejects:

- Unknown resources or missing/invalid owning Designs.
- Unsupported type/classification/configuration, while preserving supported legacy null classification.
- Any deletion receipt, regardless of pending/failed/unknown/succeeded status.
- Unresolved or unrecognized deployment states, including expired pending leases.
- Missing/duplicate current-revision deployment, failed current revision, or historical success offered as a fallback.
- Unverified ownership, incomplete execution/remote observations, malformed private marker or nonpositive/noncanonical numeric observations.
- Contradictory resource/Design associations, future/history revisions, target/marker history or frozen configuration/hash.
- A current desired configuration inconsistent with the successful frozen revision.

Selection uses **Resource.Revision**, not creation timestamps or the aggregate DTO's display-oriented latest deployment. A valid current success remains authoritative even if an older failed record has a later timestamp. Resource metadata changes can advance revision and make a subsequent request ineligible; this strict limitation is intentional.

An immutable `StorageObjectTarget` contains Design/deployment/revision, bucket target and verified remote identity. It contains **no private ownership marker or credentials**, including in generated record string representations. The private resolver binding is a class without a generated marker-bearing `ToString`.

The target is frozen before live verification. Concurrent Save-only edits cannot redirect an admitted operation; subsequent operations resolve fresh state and reject an undeployed newer revision. Verified higher metageneration is permitted after live ownership/settings checks; a contradictory lower value is rejected. Neither bucket name/ID nor metageneration is advertised as an immutable incarnation identifier.

### 3. Read-only live verification

Added `ICloudBucketVerifier`, implemented by the existing `GoogleCloudStorageService`. It reuses independent project resolution, metadata lookup and the existing `Verify` ownership/settings function.

A dedicated read-only method is justified because the lifecycle recovery `InspectAsync` may enumerate project buckets after a forbidden metadata GET and returns recovery-oriented absence outcomes. Future object access needs a strict bucket metadata check and a distinct provider-denial result. Existing ensure/inspection/deletion behavior is unchanged.

The new method verifies project number, exact bucket name, resource label, private owner marker, location, STANDARD class, uniform access and enforced public access prevention. It rejects missing/nonpositive live metageneration. Missing bucket, provider denial and temporary/unconfirmed verification are distinguished safely. Cancellation propagates. It never creates, adopts, relabels, enumerates project buckets or deletes anything.

ADC/client initialization remains lazy. Real credentials and IAM were neither inspected nor changed.

### 4. PostgreSQL admission, cancellation and cleanup

`ResourceLifecycleLockKey` shares the **unchanged** key calculation with the existing exclusive lifecycle path. Object admission acquires `pg_advisory_lock_shared` on a dedicated, nonmultiplexed, non-enlisted pooled connection. The singleton bounds both slots and its separate connection-string pool to the configured concurrency limit.

This protects the EF/lifecycle pool from long-lived object leases. Limits are per API host, not distributed quotas: each host can reserve up to N additional PostgreSQL connections. Actual server capacity and future transfer sizing must be reviewed before increasing limits. Direct PostgreSQL/session-affine proxying is required; transaction-pooling proxies are unsupported.

Request cancellation and admission deadlines cover slot waiting, connection opening and lock acquisition. The execution deadline covers fresh reads, live verification and the entire callback. A one-second read-only heartbeat detects known connection failure and cancels the operation. Heartbeat commands are serialized with unlock cleanup.

Cleanup uses an independent bounded token even if the request is cancelled. The shared unlock must return confirmation before the session is returned normally. Acquisition with an uncertain result, failed unlock or lost connection clears that lease manager's dedicated pool and disposes the session. Other active connections in that pool are closed when returned, not interrupted in the middle of their callbacks.

The explicit connection-string pool is deliberate for **Npgsql 8.0.6**: its public `NpgsqlConnection.ClearPool(connection)` targets connection-string-managed pools. It must not be assumed to clear an independently created `NpgsqlDataSource` pool. No driver upgrade or unsupported pool workaround is used. References: [Npgsql 8 implementation](https://github.com/npgsql/npgsql/blob/v8.0.6/src/Npgsql/NpgsqlConnection.cs), [pool invalidation contract](https://www.npgsql.org/doc/api/Npgsql.NpgsqlConnection.html#Npgsql_NpgsqlConnection_ClearPool_Npgsql_NpgsqlConnection_).

The existing exclusive acquisition now disposes its transaction on acquisition failure and maps expired SQL lock waits to controlled **503 `resource_lifecycle_busy`**, without cloud dispatch. Existing command/request bounds, lock ordering, durable claims/receipts and post-dispatch cancellation behavior remain in place. No automatic retry was added.

Session/exclusive interaction is supported by PostgreSQL and validated against actual production lifecycle paths, not an independent test-only lock-key implementation: [PostgreSQL advisory lock semantics](https://www.postgresql.org/docs/16/explicit-locking.html#ADVISORY-LOCKS).

### 5. Controlled outcomes and diagnostics

The existing `ResourceConflictException` / `{ code, error }` API convention is reused.

| Condition | Outcome |
| --- | --- |
| Local request denied | 403 `object_access_denied` |
| Existing deployment/project policy denied | Existing policy code/status retained |
| Unknown resource | 404 `resource_not_found` |
| Ineligible or contradictory managed binding | 409 `resource_not_eligible` |
| Managed bucket absent | 404 `bucket_not_found` |
| Provider forbids metadata verification | 403 `provider_access_denied` |
| Object admission deadline | 503 `object_access_busy` |
| Object execution deadline | 503 `object_access_timeout` |
| Lost/unconfirmed coordination | 503 `object_access_lost` |
| Lifecycle lock acquisition timeout | 503 `resource_lifecycle_busy` |
| Temporary/unconfirmed provider or DB access | 503 `provider_unavailable` |
| Request cancellation | Cancellation propagated; no fake success/401 challenge |

Policy/admission warnings use existing logging and trace context. Safe Activity events record resource, outcome and elapsed time, with the admitted deployment ID attached to the request Activity. No credentials, private markers, raw provider exceptions, contents or object names are logged by this foundation. Success is recorded only after confirmed lease cleanup.

## Validation

### Environment and commands

The host has no .NET SDK. Builds and ordinary tests used a disposable source copy, cached .NET 8 SDK image and read-only existing package cache, with `--network none`, no published ports, no ADC mount and no development database connection. No package versions or project-reference directions changed; the test projects only link a new synthetic support fixture.

Inside the isolated source copy:

```bash
./scripts/blacksmith build --no-restore
./scripts/blacksmith test --no-build --no-restore \
  --logger 'trx;LogFilePrefix=final' --results-directory /evidence/final-results
```

The supported host launcher was used for the real PostgreSQL baseline, focused scenarios and complete regression:

```bash
./backend/scripts/blacksmith test postgres --sdk-container 5deee604b8f3
./backend/scripts/blacksmith test postgres --sdk-container 5deee604b8f3 \
  -- --filter 'FullyQualifiedName~StorageObjectAdmissionTests'

bash -n backend/scripts/blacksmith backend/scripts/*.sh backend/tests/cli-checks.sh
bash backend/tests/cli-checks.sh
git diff --check
```

The PostgreSQL launcher copies source/cache into its own SDK, uses PostgreSQL 16 with tmpfs and no published ports on a labelled internal network, generates synthetic test credentials, and creates/drops isolated test databases. It never starts or changes the cache/devcontainer or uses the development database. Restore is offline from the existing cache; it is not a dependency upgrade.

### Results

| Validation | Result |
| --- | --- |
| Pre-change PostgreSQL baseline | 50/50 passed, zero skipped |
| Focused shared-lease PostgreSQL validation after fixture correction | 16/16 passed, zero skipped |
| Final solution build | Passed: 0 warnings, 0 errors |
| Full Application suite | **139/139 passed** (99 existing + 40 new) |
| Full HTTP/provider integration suite | **195/195 passed** (150 existing + 45 new) |
| PostgreSQL facts in ordinary run | 68 intentionally skipped; not claimed as executed there |
| Final isolated PostgreSQL suite | **68/68 passed** (50 existing + 18 new), zero skipped |
| Bash syntax | Passed |
| CLI/installer/Compose behavioral checks | 51 passed; mock/behavior checks, not installation or development Compose mutations |
| Git whitespace check | Passed |
| Real GCP / live development database | Not used |
| Godot/frontend visual or launch validation | Not run; frontend unchanged |

Final regression total: **402 executed tests passed**, plus the 51 shell behavioral checks. The final PostgreSQL suite took 1 min 11 s. The previously observed HTTP 500/409 baseline intermittency did not reproduce in the successful final integration run.

The only file revised after the ordinary suite's snapshot was the new PostgreSQL test fixture, separating cold startup from the deliberately short contention deadline. All production and ordinary-test source hashes remain identical to that successful run. The final isolated PostgreSQL command builds the revised fixture and current production tree together.

### New coverage

- Disabled/default/environment/request-context/project/origin/host policy, exact replacement allowlists, explicit empty and malformed configuration, startup validation, forwarded-header rejection, loopback/isolated-host configurations and no production probe/object route.
- Strict current-revision selection, supported legacy classification, malformed/missing configuration and identity, all deletion-receipt states, unresolved/expired history, timestamps versus current revision, inconsistent history and remote observations.
- Frozen target across asynchronous verification and Save-only edits, safe serialization/string representation, higher verified metadata revisions and no fallback to an older success.
- Read-only provider calls, wrong project/name/labels/settings, missing metadata, safe provider-denial/error mapping and cancellation, with zero mutation/project-list calls.
- Real PostgreSQL: actual deployment and deletion admission blocked by shared operation; reverse committed-claim/receipt ordering; independent API hosts sharing a resource; independent resource IDs; admission timeout/cancellation; bounded slots; confirmed release and physical connection reuse; callback/provider/eligibility/verification failure; operation deadline; backend termination/callback cancellation; concurrent desired-configuration edits; controlled deployment/deletion acquisition timeouts without provider dispatch.

Tests use independent connections/service instances, gates and observed `pg_stat_activity`/`pg_locks` state. A short polling interval only waits for an observed DB condition; elapsed sleeping is not treated as proof of exclusion.

### Failed attempts retained and explained

No existing assertions were changed to obtain a passing run. Earlier outputs remain available:

1. Initial focused run: Application 38/38; integration 35/38. It found the real default-array append problem, plus two test-boundary problems: HttpClient omitted an empty Origin header, and failed WebApplicationFactory startup wrapped an options failure as a disposed-host exception. Empty/duplicate headers are now tested against the real policy with a controlled request context; unsafe configuration uses the actual registered startup validator directly. HTTP coverage remains intact.
2. Initial PostgreSQL focus: 12/14. Both failures came from a fixture deployment body with a null catalog ID, rejected before production lock admission. It now supplies the required existing catalog UUID, and gate waits surface early task failures.
3. A subsequent focused Application cancellation case used the same 100 ms deadline for cold startup and the request-cancellation assertion. Only the deliberately timed case retains a short deadline; request/loss/exception cases use normal budgets. The cancellation assertion still requires cancellation, not a timeout result.
4. An initial full HTTP run correctly rejected two loopback addresses that the fixture had not allowlisted. The fixture now explicitly allows the address it claims to test.
5. A full PostgreSQL run passed 65/66; the short concurrency deadline also covered first-connection startup. The revised fixture gives startup its normal budget and applies the short deadline only to the deliberately contending request, observes actual lock waits, and retains all exclusion/pool/cancellation assertions.

The #123 audit's pre-existing intermittent `Deletion_freezes_all_resource_writes_and_deployment_replays` HTTP 500/409 failure remains documented. That existing test was not changed and passed in the successful full integration run here. This does not prove the old intermittency is resolved; no unrelated flakiness fix is claimed.

## Changed files

| File | Purpose |
| --- | --- |
| `backend/src/Blacksmith.Application/Interfaces/IStorageObjectAccess.cs` | Execution/policy/admission/verification contracts, safe immutable target and bounded limits |
| `backend/src/Blacksmith.Application/Services/StorageObjectAccess.cs` | Eligibility, live verification, frozen callback lifetime, cancellation and safe outcomes |
| `backend/src/Blacksmith.Infrastructure/Repositories/ResourceLifecycleLockKey.cs` | Exact shared existing key derivation |
| `backend/src/Blacksmith.Infrastructure/Repositories/NpgsqlStorageObjectAdmission.cs` | Bounded dedicated shared-session admission, monitoring, unlock/discard and pool cleanup |
| `backend/src/Blacksmith.Infrastructure/Repositories/EfStorageDeploymentStore.cs` | Shared key helper, failed-acquisition disposal and controlled timeout |
| `backend/src/Blacksmith.Infrastructure/DependencyInjection.cs` | Singleton admission manager registration |
| `backend/src/CloudServices.Api/StorageObjectAccessPolicy.cs` | Validated opt-in/exposure/host/origin policy |
| `backend/src/CloudServices.Api/Program.cs` | New service/options registrations; no route added |
| `backend/src/Providers.GoogleCloud/Class1.cs` | Read-only verifier reusing existing project/ownership/settings logic |
| `backend/tests/Support/ObjectAccessFixture.cs` | Synthetic no-cloud fixture that rejects unexpected writes |
| `backend/tests/Blacksmith.Application.Tests/StorageObjectAccessTests.cs` | Application eligibility/lifetime tests |
| `backend/tests/Blacksmith.IntegrationTests/StorageObjectPolicyTests.cs` | Actual policy/DI/startup validator and test-host-only HTTP probe |
| `backend/tests/Blacksmith.IntegrationTests/CloudBucketVerificationTests.cs` | SDK-boundary read-only verification tests |
| `backend/tests/Blacksmith.PostgreSql.Tests/StorageObjectAdmissionTests.cs` | Real cross-connection/lifecycle/concurrency and cleanup tests |
| Three backend test `.csproj` files | Link the new shared fixture; no package/reference version change |
| `backend/README.md` | Enablement, network boundary, revision policy, callback usage, limits and guarantees |
| Root `issue_124_report.md` | This report |

## Remaining limitations and next issue

- This is a trusted-local/single-operator foundation, **not user authentication or per-Design authorization**. Host/origin checks do not make a publicly exposed API safe. Real authentication/resource authorization must precede untrusted/shared deployment.
- No automatic network-safety certification, remote permission change or credential remediation is performed. Issue #4 remains a separate prerequisite before relying on real credentials or expanding permissions.
- Strict Resource revision eligibility intentionally blocks access after edits until a current successful verified deployment exists.
- Shared leases exclude cooperating Blacksmith lifecycle admission, not ordinary metadata writers, direct SQL or privileged external GCP administrators. The admitted target remains fixed.
- Cancellation is cooperative. Callbacks cannot deliberately continue after known lease loss, ignore cancellation or launch detached work. Session/process failure can release coordination while already-dispatched remote work has an unknown outcome.
- Verification and cloud use remain separate remote calls. No immutable bucket-incarnation, distributed-transaction or exactly-once/crash-proof mutation guarantee is claimed. Reassess ambiguous mutations before upload/deletion.
- Foundation timeouts and per-host connection limits are not future transfer sizing. Session-affine PostgreSQL connectivity is required.

The next functional step is a **separate resource-scoped object-listing issue** reusing this boundary. No automatic continuation into listing or later operations was performed.

## Evidence and environment preservation

Primary retained directory: `/tmp/blacksmith-issue124-b6jumwto/`.

- `baseline.json`, `preparation.json`: audited commit/hash comparison, initial state and credential-ticket status.
- `first-build.*`, `attempt1-targeted-*`, `targeted-*`, `attempt1-final-*`, `final-*` and associated TRX directories: build/test attempts, including failures.
- `ordinary-results.json`, `validated-source-sha256.json`: successful ordinary results and corresponding source hashes.
- `shell-checks.log`: syntax/51 behavioral check result.
- Versioned Npgsql source used to confirm supported pool invalidation.
- `postgres-results.json`, `final-verification.json`, `evidence-sha256.json`: final PostgreSQL counters, scope/environment checks and retained artifact hashes.

PostgreSQL artifacts retained by the supported launcher:

| Run | Directory |
| --- | --- |
| Unchanged baseline, 50/50 | `/tmp/blacksmith-isolated.vnfMak5l` |
| First focus, 12/14 | `/tmp/blacksmith-isolated.n1gsn4MW` |
| Corrected focus, 16/16 | `/tmp/blacksmith-isolated.izuPtFnW` |
| First full run, 65/66 | `/tmp/blacksmith-isolated.RcCXCqTt` |
| Final full regression | `/tmp/blacksmith-isolated.9XvPucmf` |

Artifacts are outside the checkout and subject to normal `/tmp` cleanup. The report and README are the durable deliverables. Validation used only disposable sources/databases, cached dependencies, internal/no-network containers and fake cloud operations.

Final checks confirmed that all C# source/project files match the successful final PostgreSQL snapshot, production/ordinary-test source matches the successful ordinary-suite snapshot, and `git diff --check` passes. Production dependency project files are unchanged; restored GCS remains 4.13.0 and Npgsql 8.0.6. Frontend, Domain and migrations have no diff. The branch/HEAD remain unchanged.

No validation containers or labelled test networks remained. The developer SDK remained stopped; the original PostgreSQL container remained healthy and pgAdmin remained running. The developer SDK was not started, no live database/GCP operation or frontend launch occurred, no migration file/branch/PR was created, and nothing was committed, pushed or merged.
