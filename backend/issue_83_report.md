# Issue #83 — Consolidated backend documentation

Backend contracts were spread across five documents with contradictory historical
claims. `backend/README.md` is now the maintained reference for architecture,
persistence, the HTTP API, Cloud Storage lifecycle, local development and testing.
The root README provides an overview and links to that reference. The five
superseded backend documents were removed after coverage and link verification.

## Audit baseline and scope

- Audited source commit: **`7903f7e294f670acf44fa8545212bba749607d4f`**.
- Branch: `issue_83`; audit date: November 28, 2026.
- Inspected all five source documents; solution/project references; DI/policy;
  controllers, DTOs, validators and services; repository ports/implementations;
  entities, EF mappings, all eight migrations and snapshot; Google adapter;
  devcontainer/Compose/configuration/scripts; application, HTTP and PostgreSQL
  contract tests. Frontend repository calls were checked only for integration scope.
- Documentation-only changes. Runtime code, tests, project files, configuration,
  scripts, schema and deployment policy are unchanged. No running API restart,
  application database migration or live cloud operation was performed.

## Result

[The backend reference](README.md) now includes a navigable contents list,
project dependency and eight-entity ER diagrams, the complete 27-route inventory,
wire shapes, canonical configuration example, ETag/write outcomes, safe recovery,
stable catalog identities, the complete migration chain, container setup and
reproducible test instructions. Recovery records are distinguished from user audit
logs, and local status reads from provider reconciliation.

| Migrated material | Maintained section |
| --- | --- |
| Architecture, catalog and ownership | [Architecture](README.md#architecture-and-project-structure), [database](README.md#domain-model-and-database) |
| Standalone configuration | [HTTP API](README.md#http-api-reference), [configuration](README.md#resource-configuration) |
| Conditional aggregate persistence | [Conditional editing](README.md#canonical-configured-write-and-conditional-editing), recovery and constraints |
| Deployment | [Cloud Storage lifecycle](README.md#cloud-storage-lifecycle), policy, claims and reconciliation |
| Explicit deletion | [Empty-bucket deletion](README.md#explicit-empty-bucket-deletion), frozen targets, receipts and cleanup recovery |
| Development and validation | [Setup/migrations](README.md#local-development-and-database-migrations), [testing](README.md#testing) |

The [root README](../README.md) no longer advertises the retired creation endpoint
as usable, presents implemented deployment/recovery as future work, or links to
missing historical architecture/smoke-test reports. Frontend documentation and
unrelated assets were retained.

## Contradictions reconciled against source and contract tests

| Historical claim | Verified current behavior |
| --- | --- |
| No tile uniqueness | Unique `(design_id,x,y)` index applies to every kind/writer; migration aborts on duplicates without relocating/deleting data. |
| No revisions or concurrency | Resource revision exists. Scoped aggregate PUT uses ETag conditions; legacy metadata/configuration PUT remain unconditional and advance revision. |
| Direct bucket creation is the current API | Legacy creation is `410 legacy_provisioning_disabled`; missing old query parameters still bind as `400`. |
| Token-free text alongside token-required examples | Policy and frontend do not require a token; Development, enablement, allowlist and explicit mutation consent remain. The HTTP test explicitly verifies token-free deployment. |
| Design deletion is only possible when empty | Transactional local deletion removes undeployed Resources/configurations; any deployment history blocks it. Restrictive database FKs remain. |
| No cloud deletion API / missing bucket blocks cleanup | Explicit empty-bucket deletion supports confirmed absence, ownership checks, nonrecursive conditional deletion and durable receipts. A 403 alone is not absence; fallback listing must complete successfully. |
| Any deleted UUID can be recreated | Ordinary local deletion has no general tombstone; retained explicit cloud-deletion receipts block configured-API UUID reuse. |
| Frontend has no persistence/configuration integration | Current Design browser/save/open and configuration/deployment repository calls exist; frontend details stay in their own guide. |
| Machine-specific migration state describes the release | Eight committed migrations and a deliberate inspection/backup/preflight/application procedure replace historical machine-state assertions. |

## Existing quirks documented, not changed

- `scripts/migrations.sh` names a nonexistent `manage_migrations.sh` in its help,
  hard-codes the development DB/default container, retains its rehearsal DB,
  compares only three table counts, and writes apply-mode backups in the checkout.
  Its verify-only backup override does not control apply output. The new reference
  explains these limits and gives the protected-backup/manual inspection procedure.
- The SDK devcontainer lacks PostgreSQL server tools and an unprivileged test user;
  the private-cluster helper cannot simply be run there as root.
- Launch profiles use HTTP 5256/HTTPS 7147 while the devcontainer forwards 5100;
  the documented startup uses an explicit URL override.
- The credential bind mount is unconditional even though metadata paths initialize
  no ADC. Compose credentials are fixed development defaults; none were copied
  into the new documentation.
- Legacy Resource name/type database lengths are not enforced by the configured
  writer's API validator. The reference does not promise a friendly legacy `400`
  for every database constraint failure.
- The API has global lists and a trusted-local security boundary, not per-user
  authorization. Reconciliation reads Google but can write observed DB outcomes.
  HTTP 200 and stored success are not proof of current live cloud state.

No source/test disagreement was observed in the executed contract cases. These
quirks remain implementation constraints rather than fixes hidden in a docs PR.

## Validation actually executed

The existing .NET SDK devcontainer (`2a491f48dabc`, SDK **8.0.426**) was used because
the host has no dotnet/PostgreSQL server tools. Build outputs were redirected to
`/tmp/blacksmith-issue83-build/`, preserving the running API's output directory.
Dependencies were already restored; no upgrade or installation script was run.

Inside that container:

```bash
dotnet build /workspaces/backend/BlacksmithBackend.sln --configuration Release --no-restore -p:BaseOutputPath=/tmp/blacksmith-issue83-build/ --nologo
```

Result: **build succeeded, 0 warnings, 0 errors**. The full test command below ran
with `BLACKSMITH_TEST_POSTGRES` explicitly empty, preventing use of an inherited
external database connection:

```bash
dotnet test /workspaces/backend/BlacksmithBackend.sln --configuration Release --no-build --no-restore -p:BaseOutputPath=/tmp/blacksmith-issue83-build/ --logger "trx;LogFilePrefix=issue83" --results-directory /tmp/blacksmith-issue83-test-results
```

| Check | Result |
| --- | --- |
| Application tests | **97 passed** |
| HTTP/adapter/model tests | **136 passed**; SQLite in memory and injected fake provider/SDK clients |
| PostgreSQL tests | **50 explicitly skipped**; no isolated PostgreSQL server configured |
| Controller/Program route extraction versus documentation tables | **27/27 matched**, including exact lifecycle suffixes |
| Local Markdown links/anchors and JSON example parsing | Passed for backend reference, report and root README |
| Migration/catalog identity checks | All eight migration IDs and six stable catalog UUIDs matched source |
| Mermaid | Both diagrams parsed and rendered with Mermaid 10.9.3 in local headless Chrome; rendering visually reviewed |
| Obsolete reference search, Markdown diff and scope check | Completed after cleanup; documentation changes only |

Build/test logs and TRX results are retained under `/tmp/blacksmith-issue83-*`
inside the SDK container. Diagram renders and temporary documentation-checking
scripts are under the same prefix on the host; no tooling dependency was added.

## Verification limits

PostgreSQL migration execution, native JSONB/FK behavior and lock/concurrency tests
were **not** exercised in this environment; the model/snapshot contract did pass.
The private-cluster migration helper, development database and live provider were
not invoked. No live ADC/IAM, bucket creation/deletion, frontend native journey or
Google billing/retention behavior is claimed as validated by this documentation PR.
The README describes the implemented adapter/contract rather than presenting an
old manual smoke result as evidence for the current lifecycle.
