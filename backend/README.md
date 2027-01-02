# Blacksmith backend

The maintained reference for the implemented backend: ASP.NET Core/.NET 8,
EF Core/Npgsql and PostgreSQL, with explicit Google Cloud Storage operations.


## Contents

- [Overview and scope](#overview-and-scope)
- [Architecture and project structure](#architecture-and-project-structure)
- [Domain model and database](#domain-model-and-database)
- [HTTP API reference](#http-api-reference)
- [Resource configuration](#resource-configuration)
- [Cloud Storage lifecycle](#cloud-storage-lifecycle)
- [Cloud Storage object-access foundation](#cloud-storage-object-access-foundation)
- [Cloud Storage object listing](#cloud-storage-object-listing)
- [Local development and database migrations](#local-development-and-database-migrations)
- [Testing](#testing)
- [Current limitations](#current-limitations)

## Overview and scope

The API persists Designs and Resources, exposes a read-only generic resource
catalog, and supports one deployable provider type: **`gcp.storage.bucket`**.
Saving configuration is a database operation. Deployment and empty-bucket deletion
are separate, explicit commands with durable recovery records. AWS, Azure,
whole-Design deployment and other GCP service provisioning are not implemented.

This is a **single-operator local development API**. It has no user authentication,
tenant ownership or per-user Design filtering. `UseAuthorization()` does not add
those features; the configured CORS policy allows every origin/method/header.
Keep access restricted to a trusted local environment. Cloud commands are disabled
by default and require Development mode, explicit enablement, an approved target
project and mutation consent. **No deployment token header is required or checked.**

## Architecture and project structure

[BlacksmithBackend.sln](BlacksmithBackend.sln) contains six production projects
and three test projects. All target `net8.0`.

| Project | Responsibility | Direct project references |
| --- | --- | --- |
| `CloudServices.Api` | Controllers, HTTP preconditions/errors, deployment policy, DI composition, Swagger | Application, Infrastructure, Core, GoogleCloud |
| `Blacksmith.Application` | Use cases, DTOs, validators, persistence and provider ports | Domain |
| `Blacksmith.Domain` | Entities and stable legacy Design identity; no EF, HTTP or SDK dependency | None |
| `Blacksmith.Infrastructure` | EF mappings/migrations, Npgsql repositories, transaction/claim storage, DB health | Application, Domain |
| `CloudServices.Core` | Retained legacy `ICloudStorageService` contract | None |
| `Providers.GoogleCloud` | Google SDK/ADC adapter for provision, inspect and delete | Application, Core |

Solid arrows below are project references; dotted arrows are runtime I/O.

```mermaid
flowchart TD
    API["CloudServices.Api"] --> APP["Blacksmith.Application"]
    API --> INFRA["Blacksmith.Infrastructure"]
    API --> CORE["CloudServices.Core"]
    API --> GCP["Providers.GoogleCloud"]
    APP --> DOMAIN["Blacksmith.Domain"]
    INFRA --> APP
    INFRA --> DOMAIN
    GCP --> APP
    GCP --> CORE
    INFRA -. "SQL" .-> PG[("PostgreSQL")]
    GCP -. "ADC / Resource Manager / Storage" .-> GOOGLE["Google Cloud"]
```

[`Program.cs`](src/CloudServices.Api/Program.cs) is the composition root. Services,
repositories, provider adapters and `BlacksmithDbContext` are scoped. The deployment
policy is singleton. Infrastructure registers the same scoped
`EfStorageDeploymentStore` for both lifecycle store interfaces. Repositories expose
entities/operations through application ports, not `IQueryable` or EF exceptions.

Ordinary flow: **controller → application service → repository port → EF/Npgsql**.
Configured persistence commits metadata, revision and configuration together.
Save & Deploy additionally commits the immutable operation before dispatching the
provider. A separate short transaction claims execution; Google runs outside DB
transactions; another transaction records the result. Explicit deletion follows
the same boundary and commits successful local cleanup with its receipt outcome.
There is no distributed transaction or automatic cloud compensation.

The Google adapter implements `ICloudBucketProvisioner` and `ICloudBucketDeleter`
from Application. The old Core interface remains registered for compatibility,
but its `CreateBucketAsync` throws and the old HTTP creation route is retired.
ADC/client initialization is lazy: metadata/configuration use cases do not read
credentials or contact Google.

## Domain model and database

The ER diagram shows physical relationships from
[`BlacksmithDbContext`](src/Blacksmith.Infrastructure/Persistence/BlacksmithDbContext.cs)
and its [model snapshot](src/Blacksmith.Infrastructure/Migrations/BlacksmithDbContextModelSnapshot.cs).
Names follow the actual mixed-case SQL mappings. Not every operational column is
shown; the lifecycle records are described below.

```mermaid
erDiagram
    designs ||--o{ resources : owns_RESTRICT
    resource_types |o--o{ resources : classifies_RESTRICT
    resources ||--o| resource_configurations : owns_CASCADE
    resources ||--o{ storage_deployments : history_RESTRICT
    storage_deployments ||--o{ storage_deployment_attempts : deduplicates_RESTRICT
    storage_deletions ||--o{ storage_deletion_attempts : deduplicates_RESTRICT
    designs {
        uuid Id PK
        varchar Name "required, max 200"
        text Description "nullable"
        timestamptz created_at_utc
        timestamptz updated_at_utc
    }
    resources {
        uuid Id PK
        uuid design_id FK
        uuid resource_type_id FK "nullable"
        varchar Name "required, max 200"
        varchar Type "required, max 100"
        int x "column"
        int y "row"
        bigint revision "default 1, concurrency token"
        timestamptz created_at_utc
    }
    resource_types {
        uuid Id PK
        varchar Code UK "required, max 100"
        varchar DisplayName "required, max 200"
        varchar Category "required, max 100"
    }
    resource_configurations {
        uuid resource_id PK, FK
        int schema_version "positive"
        jsonb configuration
    }
    storage_deployments {
        uuid id PK
        uuid resource_id FK
        uuid design_id "snapshot, not FK"
        bigint resource_revision "positive"
        varchar RequestHash
        varchar ConfigurationHash
        jsonb Configuration
        varchar OwnershipMarker
        varchar ProjectId
        varchar BucketName
        varchar Location
        varchar status
        varchar Code
        uuid CurrentAttemptId "nullable"
        timestamptz LeaseUntilUtc "nullable"
        bigint Version "concurrency token"
    }
    storage_deployment_attempts {
        uuid Id PK
        uuid DeploymentId FK
        timestamptz CreatedAtUtc
    }
    storage_deletions {
        uuid ResourceId PK "no Resource FK"
        uuid Id UK "operation ID"
        uuid DesignId "snapshot, not FK"
        bigint ResourceRevision
        varchar ProjectId
        varchar BucketName
        varchar Location
        varchar OwnershipMarker
        varchar Status
        varchar Code
        uuid CurrentAttemptId
        timestamptz LeaseUntilUtc "nullable"
        timestamptz UpdatedAtUtc
        bigint Version "concurrency token"
    }
    storage_deletion_attempts {
        uuid Id PK
        uuid ResourceId FK "references receipt"
    }
```

A Resource has exactly one existing Design, an optional generic classification,
and zero or one configuration. Design names are trimmed, required and limited to
200 characters; duplicates are allowed. Descriptions are trimmed and blank values
become null. Creation sets both Design timestamps; metadata PUT updates
`updatedAtUtc`. **Resource writes do not update the Design timestamp.**

Resource `Name` is a display label; `Type` is retained legacy text, separate from
catalog classification and the bucket name. Legacy POST/PUT validate nonblank name
and type, then trim them. Their database length constraints are **not** equivalent
to the configured writer's explicit length validation; do not assume an overlong
legacy string produces the configured API's friendly `400`.

### Constraints and transactions

| Constraint / record | Current behavior |
| --- | --- |
| `FK_resources_designs_design_id`, `IX_resources_design_id` | Required owner, indexed, `RESTRICT` |
| `FK_resources_resource_types_resource_type_id`, `IX_resources_resource_type_id` | Nullable catalog reference, indexed, `RESTRICT` |
| `AK_resource_types_Code` | Unique, case-sensitive stable code |
| `UX_resources_design_id_x_y` | Unique `(design_id,x,y)` for **all** resource kinds and writers |
| Configuration PK/FK | One document per Resource; Resource deletion cascades its configuration |
| Resource `revision` | `bigint`, default 1, EF concurrency token; application advances it, not a DB-generated timestamp |
| Deployment | Client operation ID PK; unique `(resource_id,resource_revision)`; restrictive Resource FK; positive revision and allowed-status checks |
| Deployment attempt | Request ID PK; restrictive deployment FK; consumed retry identity |
| Deletion receipt | Resource ID PK, unique operation ID; **no Resource or Design FK**, so it survives cleanup |
| Deletion attempt | Request ID PK; restrictive FK to receipt by Resource ID |

There is no database 6×6 bound or coordinate CHECK: `x/y` are signed Int32 values.
The current frontend imposes its own grid bounds. Configuration schema versions
are positive in SQL; currently only version 1 is supported by application validation.
Both lifecycle status checks allow `pending`, `succeeded`, `failed`, `unknown`.

Existing-Resource metadata/configuration/aggregate writes use a PostgreSQL parent
row lock. Primary-key and occupancy constraints arbitrate competing creates.
Lifecycle operations additionally use a transaction-scoped advisory lock keyed
from the Resource UUID, including when a Resource does not yet exist. Lifecycle
`Version` values are EF concurrency tokens. Specific ownership/catalog FK,
occupancy, identity and revision conflicts are translated to application errors;
unrelated database failures are not turned into success.

Design DELETE explicitly removes its Resources in one transaction, relying on the
configuration cascade. It rejects **any** deployment history, including failed,
pending or unknown operations, with `409`. Restrictive FKs and revision checks
protect races; the whole transaction rolls back. Local Resource DELETE likewise
rejects deployment history and never calls Google. Explicit cloud deletion removes
deployment attempts/history itself only after confirmed bucket deletion/absence,
then removes the Resource/configuration and retains the deletion receipt/attempts.
These technical recovery records are not a user action audit log.

### Stable catalog and legacy compatibility

| UUID | Code | Display name | Category |
| --- | --- | --- | --- |
| `10000000-0000-0000-0000-000000000001` | `virtual-machine` | Virtual Machine | Compute |
| `10000000-0000-0000-0000-000000000002` | `storage` | Storage | Storage |
| `10000000-0000-0000-0000-000000000003` | `database` | Database | Data |
| `10000000-0000-0000-0000-000000000004` | `network` | Network | Networking |
| `10000000-0000-0000-0000-000000000005` | `gateway` | Gateway | Networking |
| `10000000-0000-0000-0000-000000000006` | `load-balancer` | Load Balancer | Networking |

Codes/IDs are stable and seeded by migrations. The catalog has no mutation API.
A generic `storage` classification alone does not identify a GCP bucket or confer
deployment capability. Only exact provider type `gcp.storage.bucket` is eligible.

Legacy POST without `designId` uses `00000000-0000-0000-0000-000000000001`
(initially **Legacy design**). An atomic insert recreates that owner if absent,
without overwriting edited metadata. PUT without `designId` preserves the owner.
Validation of name/type/classification precedes compatibility-owner creation.

With explicit `resourceTypeId`, that catalog entry must exist (`404` otherwise).
A known generic `Type` cannot conflict with the explicit entry (`400`). Without
an explicit ID, exact trimmed code matches resolve classification; unknown strings
remain unclassified. An update preserving Type preserves an explicit classification;
a changed Type resolves again and may clear it. Null means omission, not forced
clearing. Provider strings are not automatically mapped to generic codes. The
catalog migration matches historical strings verbatim, without trimming or aliases.

## HTTP API reference

[Controllers](src/CloudServices.Api/Controllers) and
[DTOs](src/Blacksmith.Application/DTOs) define these contracts. Paths use GUID route
constraints. Send JSON bodies with `Content-Type: application/json`. Lifecycle
identifiers must be nonempty UUIDs. No route requires a deployment token. Headers
below are the application preconditions/consent requirements, not authentication.

ASP.NET handles malformed JSON, null required bodies, route binding and unsupported
content types (`400`/`404`/`415`). Legacy service errors usually use `{error}`;
configured writes and lifecycle conflicts use `{code,error}`. Strict JSON key
allowlisting belongs to the configuration/configured-body validators, not a global
change to legacy DTO binding. Framework/Kestrel
errors need not use either envelope. A failed DB health query is not a schema check
or a documented `503` health contract. Lists are global/unpaginated unless scoped
by Design; scope does not enforce user authorization.

### Health and retired provisioning

| Method / path | Headers / input | Response and effects |
| --- | --- | --- |
| `GET /cloud_services/ping` | None | `200 {message:"CloudServices backend is alive 🚀"}`; no DB/provider call |
| `GET /db/ping` | None | `200 {status:"ok",dbTime}` from SQL `select now()`; no migration check |
| `POST /cloud_services/create-bucket` | Historical required query `projectId`, `bucketName` | `410 {code:"legacy_provisioning_disabled",error}`; missing required parameters yield framework `400`; never resolves ADC or creates a bucket |

### Designs and catalog

| Method / path | Headers / input | Response and effects |
| --- | --- | --- |
| `POST /designs` | `{name,description?}` | `201 Design`, `Location`; server-generated ID; invalid name `400` |
| `GET /designs` | None | `200 Design[]`, creation time descending |
| `GET /designs/{id}` | None | `200 Design` or `404` |
| `PUT /designs/{id}` | `{name,description?}` | `200 Design`, `400` or `404`; replaces metadata; no revision precondition |
| `DELETE /designs/{id}` | None | `204`, `404`, or `409 {error}` if history/concurrent Resource changes block transactional local deletion; no Google call |
| `GET /designs/{id}/resources` | Optional exact `?include=configuration` | Plain `200 DesignResource[]` newest first, or `200 Aggregate[]` ordered Y/X/ID; absent Design `404`; invalid include `400 invalid_include` |
| `GET /resource-types` | None | `200 CatalogEntry[]`, sorted by code |
| `GET /resource-types/{id}` | None | `200 CatalogEntry` or `404` |

Matching catalog paths reject POST/PUT/DELETE with `405`. Design POST is not
idempotent; a lost response does not justify blindly creating another Design.

### Resources and configuration

| Method / path | Headers / input | Response and effects |
| --- | --- | --- |
| `POST /resources` | `{name,type,x,y,designId?,resourceTypeId?}`; omitted coordinates bind to 0 | `201 LegacyResource`, `Location`; server ID, unconfigured Resource; `400` validation, `404` references, `409 tile_occupied` |
| `GET /resources` | None | `200 LegacyResource[]`, all Designs, creation time descending |
| `GET /resources/{id}` | Optional exact `?include=configuration` | Plain `200 LegacyResource` or opt-in `200 Aggregate` with strong ETag; `404`; invalid include `400 invalid_include` |
| `PUT /resources/{id}` | Same metadata shape as POST; omitted owner/classification follow compatibility rules | `200 LegacyResource`, `400`, `404`, `409`, or `412` on a concurrent revision conflict; unconditional replacement; increments revision, preserves configuration/identity/creation time |
| `DELETE /resources/{id}` | None | `204` or `404`; `409 deployment_history_exists` / `resource_deleting`; only local undeployed aggregate deletion |
| `DELETE /designs/{designId}/resources/{id}` | One strong Resource `If-Match`; no `If-None-Match` | Scoped undeployed deletion; `204` / `404`, missing precondition `428`, malformed precondition `400`, stale revision `412`; same history/lifecycle guards; never contacts Google |
| `GET /resources/{resourceId}/configuration` | None | `200 Configuration`; absent Resource/document `404`; ineligible stored type/catalog `400`; unsupported historical document `409` |
| `PUT /resources/{resourceId}/configuration` | Complete v1 envelope described below | `200 Configuration` for create/replace; `400`, `404`, `413`, lifecycle `409` or revision race `412`; unconditional, increments revision; never creates a Resource or calls Google |
| `PUT /designs/{designId}/resources/{id}` | Complete configured body; **one** `If-None-Match: *` for creation or Resource `If-Match` for edit | `201 Aggregate` + `Location` on create, `200 Aggregate` on edit/no-op; `X-Resource-Write-Outcome`; see conflict table |

Legacy metadata and standalone configuration PUT do not implement conditional
HTTP editing or return a Resource ETag. They remain last-successful-write-wins
between valid API edits, despite short DB serialization and revision increments.
An `If-Match` supplied to those legacy routes does not add stale-editor protection.
A configured Resource cannot change provider type through metadata PUT; bucket
classification must remain compatible. Deployment history additionally prevents
moving the Resource to another Design. Any deletion receipt freezes normal writes.

### Response shapes

The names below denote JSON objects, not additional endpoints. Dates are ISO-8601
UTC timestamps; GUIDs are strings.

| Shape | JSON fields |
| --- | --- |
| `Design` | `id,name,description,createdAtUtc,updatedAtUtc` |
| `CatalogEntry` | `id,code,displayName,category` |
| `LegacyResource` | `id,name,x,y,type,createdAtUtc` |
| `DesignResource` | LegacyResource fields plus `designId` |
| `Configuration` | `resourceId,schemaVersion,configuration` (the latter is a JSON object) |
| `Aggregate` | `id,designId,resourceTypeId,name,x,y,type,createdAtUtc,revision,configurationState,configuration`; optional `deployment` and `deletion` (`DeletionReceipt`) are omitted when absent |
| `Deployment` | `id,resourceId,designId,resourceRevision,projectId,bucketName,location,status,code,updatedAtUtc,remoteProjectNumber,remoteBucketId,remoteMetageneration,ownershipVerified` |
| `DeletionReceipt` | `id,resourceId,designId,resourceRevision,projectId,bucketName,location,status,code,updatedAtUtc` |

Legacy Resource DTOs do not expose `resourceTypeId` or revision. Aggregate
`resourceTypeId` may be null. `configurationState` is `validated`, `absent` or
`unsupported`; only validated documents return a `Configuration`, otherwise null.
Aggregate reads keep unsupported metadata readable without exposing raw historical
JSON. Standalone configuration GET instead reports unsupported content as `409`.
GET does not repair/write stored data. The optional deployment is the latest by
creation time, then ID, and can belong to an older Resource revision.

### Canonical configured write and conditional editing

This is the single complete configuration example used throughout this reference.
All identifiers are fictitious; they are not approved targets or available bucket
names. For standalone configuration PUT, send just the outer body's
`configuration` value (the `{schemaVersion,configuration}` envelope).

```http
PUT /designs/22222222-2222-4222-8222-222222222222/resources/11111111-1111-4111-8111-111111111111
Content-Type: application/json
If-None-Match: *
```

```json
{
  "name": "Storage display label",
  "type": "gcp.storage.bucket",
  "resourceTypeId": "10000000-0000-0000-0000-000000000002",
  "x": 3,
  "y": 2,
  "configuration": {
    "schemaVersion": 1,
    "configuration": {
      "projectId": "example-project-123",
      "bucketName": "blacksmith-example-assets",
      "location": "europe-west9",
      "storageClass": "STANDARD",
      "uniformBucketLevelAccess": true,
      "publicAccessPrevention": "enforced"
    }
  }
}
```

All configured-body top-level keys are required. Name is trimmed, 1–200 UTF-16 code
units; type must be exact `gcp.storage.bucket`; catalog UUID must exist with code
`storage`. Signed Int32 `x/y` include negative values; fractions, strings and overflow
are invalid. Unknown/duplicate/case-variant keys and identity overrides are rejected.
An edit also verifies persisted type/catalog compatibility; a legacy null
classification can be explicitly assigned the storage catalog entry.

Allocate the Resource UUID once per intent. To edit, first read:

```http
GET /resources/11111111-1111-4111-8111-111111111111?include=configuration
```

Its strong ETag is, for example:

```http
ETag: "resource-11111111111141118111111111111111-r1"
```

Use that exact value in `If-Match` instead of `If-None-Match`, sending the complete
body to the same scoped PUT. Wildcard/weak/list edit tags, both preconditions,
a tag for another ID and malformed tags are rejected. An edit never creates an
absent Resource or reassigns its Design. The Resource revision is independent of
configuration schemaVersion. A changed aggregate advances revision once; a semantic
no-op at the **current** revision returns `unchanged` without advancing it. Stale
revisions fail before comparison. Canonical comparison ignores JSON property order
and fills fixed defaults; a historical but valid document may remain physically
unchanged on a no-op. New configured creation timestamps use microsecond precision.

Successful PUT returns `X-Resource-Write-Outcome: created|updated|unchanged` and the
canonical aggregate. **It does not emit ETag after normalization**: obtain the
current validator from aggregate GET. A Design list has no whole-Design ETag,
transaction spanning later reads, or list-level conditional write.

| Configured write outcome | HTTP / code |
| --- | --- |
| Created | `201`, `created`; Location is `/resources/{id}?include=configuration` |
| Updated / semantic no-op | `200`, `updated` / `unchanged` |
| Replayed create ID / stale revision | `412 resource_exists` / `revision_conflict` |
| No precondition | `428 precondition_required` |
| Bad body/precondition/provider/catalog association | `400 invalid_payload` |
| Missing Design/catalog/edit target | `404 design_not_found` / `catalog_not_found` / `resource_not_found` |
| Existing ID owned by another Design | `409 resource_design_mismatch` (after applicable create/revision checks) |
| Occupied tile / exhausted revision / deletion receipt | `409 tile_occupied` / `revision_exhausted` / `resource_deleting` |
| Body too large | `413 payload_too_large` |

After a lost or invalid response, read the **original Resource ID** and compare its
owner, coordinates, type/catalog, canonical configuration and revision. A match can
recover a committed save without another create. A mismatch needs deliberate
reconciliation. An immediate `404` does not prove the original command stopped.
Do not allocate another ID or delete a possibly committed Resource as compensation.
There is no exactly-once guarantee or durable client-side intent journal. Normal
local deletion has no general tombstone; explicit cloud deletion receipts do block
UUID resurrection through the configured API. Never reuse an ID for another intent.

## Resource configuration

Configuration is nonsecret intent stored as native JSONB, not a JSON-encoded string;
its separate `schema_version` column is independent of EF migrations and Resource
revision. The supported type is exact `gcp.storage.bucket`, with null classification
or catalog code `storage` for standalone configuration; configured writes require
the explicit storage catalog UUID. The generic catalog alone cannot enable it.

| v1 field | Validation / canonical value |
| --- | --- |
| `schemaVersion` | Required JSON integer **1**; `1.0`, strings and other versions are invalid |
| `configuration` | Required JSON object, not an array, primitive, string or null |
| `projectId` | Required 6–30 lowercase ASCII letters/digits/hyphens; starts with a letter, ends with letter/digit; `google` and `ssl` substrings rejected |
| `bucketName` | Required conservative 3–63 lowercase ASCII letter/digit/hyphen subset, alphanumeric ends; `goog` prefix and `g[o0]{2}gle` fragments rejected; no dots/underscores |
| `location` | Required exact `europe-west9`, `us-central1` or `northamerica-northeast1`; no default/multi-/dual-region |
| `storageClass` | Optional, only string `STANDARD`; materialized when omitted |
| `uniformBucketLevelAccess` | Optional, only boolean `true`; materialized when omitted |
| `publicAccessPrevention` | Optional, only string `enforced`; materialized when omitted |

Configuration keys/values are case-sensitive and not silently trimmed/lowercased.
Envelope and document allowlists reject unknown keys, duplicates including case
variants/JSON-escaped equivalents, credential fields, nested arbitrary provider
requests and `softDeleteRetentionDays`. **No soft-delete retention default is set.**
This is not a generic secret detector: permitted identifiers/display names must
also be nonsecret. Local format checks do not prove project existence, bucket
availability, IAM permission or provider acceptance.

Configured/configuration/deployment request bodies have a **16,384 UTF-8 byte**
limit; configuration traversal depth is capped at **8**, including its envelope.
Kestrel's limit and application checks apply; framework errors may precede the
action. Validation occurs before Resource lookup for standalone PUT, so bad input
can yield `400`/`413` even when the Resource is absent. Requests are complete
replacements, not patches. A valid replacement can overwrite an eligible historical
unsupported document; GET may materialize fixed defaults without changing storage.
No raw configuration JSON or provider error bodies are added to application errors.

## Cloud Storage lifecycle

### Save-only, policy and provider prerequisites

Metadata POST/PUT, configured PUT, configuration PUT, ordinary GET/list, New Design,
header Save, Open and local DELETE do **not** provision/delete Google resources.
The current frontend uses Design create/list/get and canonical Resource save/read;
its Cloud Storage dialog offers explicit Save & Deploy and read/reconcile/retry.
Check Save reads database state; Check deployment requests provider inspection.
The backend deletion API has no frontend deletion action. Other GCP visual kinds
are local placements, not provider deployments.

Cloud mutations/reconciliation require all of:

- ASP.NET Core environment `Development` and `BlacksmithDeployment:Enabled=true`.
- Exact approved project membership in `BlacksmithDeployment:ApprovedProjects`.
- A working DB/schema and backend Application Default Credentials for the target.
- Consent for mutation: exact `X-Blacksmith-Deploy-Consent: true` or, independently,
  `X-Blacksmith-Delete-Consent: true`, plus the applicable Resource precondition.

Environment overrides use `BLACKSMITH_DEPLOYMENT_ENABLED` and indexed
`BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0` etc. Neither the frontend nor backend
needs `X-Blacksmith-Deployment-Token`. The obsolete local token setting and
fixture headers have been removed; no replacement token variable is needed. Disabled/out-of-Development requests
return `403 deployment_disabled`; an unapproved target returns `403 project_not_approved`;
missing mutation consent returns `400 consent_required`. Validation/policy rejects
initial commands before saving or invoking the provider. Metadata status GET does
not require cloud enablement/consent and does not resolve ADC.

The adapter resolves the **configured** project through Cloud Resource Manager v1,
checks its exact ID/ACTIVE state and numeric project identity, then uses Storage.
It does not infer the target from an ADC default project or the frontend's gcloud
account. Permissions include `resourcemanager.projects.get`, `storage.buckets.get`
and, by command, `storage.buckets.create` or `storage.buckets.delete`.
`storage.buckets.list` is additionally needed for the 403/absence fallback described
below. No object-deletion permission is used. Credentials/IAM are operator-managed;
use narrowly scoped grants. No credentials belong in ResourceConfiguration.

### Deployment commands and ownership

Let `D = /designs/{designId}/resources/{resourceId}/deployments/{operationId}`.
The client retains nonempty operation/Resource UUIDs across uncertain responses.

| Method / path | Required headers / body | Response and side effects |
| --- | --- | --- |
| `PUT D` | Deploy consent; exactly one create-only `If-None-Match: *` or strong Resource `If-Match`; canonical configured body above | `200 {resource:Aggregate,deployment:Deployment}` or `202` while pending; saves and records intent before Google |
| `GET D` | None | `200 Deployment` or `404 deployment_not_found`; **database-only**, no provider call |
| `POST D/reconcile` | Local enabled policy and approved frozen project; no consent/precondition/body | `200 Deployment` / pending `202`; inspect Google without mutation, persist observed result |
| `POST D/retry/{requestId}` | Deploy consent and strong `If-Match`; no body | `200 Deployment` / pending `202`; deliberate failed/never-dispatched retry; deduplicated request ID |

Initial deployment also exposes configured-write validation/reference conflicts:
`400 invalid_payload` / `invalid_precondition`, `404 design_not_found` /
`catalog_not_found` / `resource_not_found`, `409 tile_occupied` /
`resource_design_mismatch` / `resource_deleting`, `412 resource_exists` /
`revision_conflict`, `413 payload_too_large`, and `428 precondition_required`.
Retry without If-Match is `428`; malformed tags are `400 invalid_precondition`.
Missing operations/scope are `404 deployment_not_found`; policy errors are `403`.
Use a strong edit tag for retry, not a create-only precondition.

The initial command validates/hashes canonical intent and commits Resource,
configuration and operation atomically. The immutable operation retains target,
Resource revision, hashes, configuration and a server-generated ownership marker.
Matching replay does not repeat Save or enforce its old Resource precondition;
only a definitely queued/unclaimed intent may be dispatched. A new operation ID
for the same revision can resolve to its existing identical operation. Always use
the returned operation ID for recovery. Reusing an ID with changed intent is
`409 operation_id_reused`; another intent for that revision is
`409 deployment_revision_conflict`. Retry request IDs cannot target another
operation (`409 request_id_reused`).

A first deployment binds the Resource to its original configuration hash, including
target/security fields. Retargeting is `409 deployment_target_locked`; an unresolved
prior operation blocks another revision (`409 deployment_unresolved`). Save-only
edits remain possible before deletion, but do not deploy the new revision or erase
old status. Metadata cannot move the Resource to another Design
(`409 deployment_identity_locked`). Retry requires both the current and original
operation revision; a mismatch returns `412 revision_conflict`. Dispatch also
rechecks revision and records `failed/revision_changed` if it changed.

The provider reads the exact bucket name first. Success requires **all** of:
matching project number, Resource label `blacksmith-resource` (UUID without hyphens),
server marker label `blacksmith-owner`, location, STANDARD, uniform bucket access
and enforced public-access prevention. A name match alone cannot adopt a bucket.
Creation sets these values, disables SDK mutation retries (`RetryOptions.Never`),
then reads back; a provider `409` is also verified rather than assumed successful.
Markers are correlation evidence in the trusted project/IAM boundary, not defense
against an actor who can edit that project's bucket labels.

### Outcomes, leases and recovery

**HTTP 200 alone is not cloud success.** Inspect `status`, `code`, Resource revision
and (for deployment) `ownershipVerified`. Absence of aggregate `deployment` means
not requested, not deployed. Remote identity fields record an observation, not a
live guarantee; an older revision's success does not certify new saved settings.

| State / code | Interpretation and recovery |
| --- | --- |
| `pending/queued` | Intent committed, never claimed; same command can deliberately resume |
| `pending/deploying`, `checking`, `deleting`, `checking_deletion` | Active execution claim; wait/read rather than duplicate mutation |
| `succeeded/verified` | Project, ownership and managed settings verified at observation time |
| `failed` | Known refusal/mismatch; keep intent, investigate and explicitly retry when appropriate |
| `unknown` | Timeout, lost/ambiguous response, expired lease or unverifiable observation; reconcile first |
| `unknown/execution_interrupted` | Pending claim expired; exposed by DTO projection without an automatic DB transition |

Both lifecycles use a **45-second lease** and a **20-second provider cancellation
budget**. After commit, a disconnected client does not cancel provider execution.
A durable attempt precedes dispatch. Reconciliation claims a new attempt; a late
completion cannot overwrite a superseding attempt. Provider/protocol exceptions
produce sanitized outcomes such as `provider_timeout`, `provider_unconfirmed`,
`provider_protocol_error`, `provider_access_failed`, `provider_unavailable`,
`credentials_or_provider_unavailable`, `project_identity_unverified`,
`bucket_absence_unverified`, `unrelated_bucket` or `remote_settings_mismatch`.
There is no background worker or automatic mutation retry.

Deployment inspection never creates/updates a bucket. A direct metadata `404` after
an ambiguous deployment is conservatively `unknown/bucket_not_found`; an already
failed operation can instead become `failed/not_created`. When bucket metadata GET
returns `403`, a **complete successful project bucket listing** that excludes the
name can confirm `failed/not_created`. Presence, failed listing or partial traversal
cannot establish absence and leaves an uncertain outcome. Inspection does not
blindly recreate a missing bucket. Mutation retry is accepted only from known
failure or an unclaimed queued operation; successful/unknown command replay never
creates again. Consumed retry IDs prevent repeating an uncertain retry.

### Explicit empty-bucket deletion

Let `E = /designs/{designId}/resources/{resourceId}/deletions/{operationId}`.
Use this workflow even if an externally deleted bucket is already absent; local
CRUD must not erase the deployment evidence needed to establish that outcome.

| Method / path | Required headers / body | Response and side effects |
| --- | --- | --- |
| `PUT E` | Delete consent and strong Resource `If-Match`; **no body**, no `If-None-Match` | `200 DeletionReceipt` / pending `202`; explicit empty-bucket deletion and conditional local cleanup |
| `GET E` | None | `200 DeletionReceipt` or `404 deletion_not_found`; database-only, available after Resource/Design removal |
| `POST E/reconcile` | Enabled local policy and approved frozen project; no consent/precondition/body | `200 DeletionReceipt` / pending `202`; inspect Google, complete local cleanup only on confirmed absence |
| `POST E/retry/{requestId}` | Fresh delete consent, frozen revision `If-Match`; no body, no `If-None-Match` | `200 DeletionReceipt` / pending `202`; deliberate retry after confirmed failure; request ID deduplicated |

Deletion requires a recorded Cloud Storage deployment target; it does not require
that a prior deployment succeeded, but **every pending/unknown deployment must be
resolved first** (`409 deployment_unresolved`). No history yields
`409 deployment_required`; incompatible kind yields `400 unsupported_resource`;
inconsistent recorded targets yield `409 deployment_target_conflict`.
The target/marker comes from deployment history, **not current editable JSON**.
Aggregate Resource and Design-resource reads expose an existing deletion receipt,
including its original operation UUID, so a reopened frontend can resume recovery.
After Resource cleanup the original operation GET remains available independently.
The initial revision must match the Resource; retry uses the receipt's frozen
revision. Missing If-Match returns `428 precondition_required`; malformed tags or
If-None-Match return `400 invalid_precondition`; stale revisions return `412`.
Missing/mismatched Resource/receipt scope returns `404`. Missing consent/disabled
policy/unapproved project have the policy errors documented above.

Before Google, commit the receipt/attempt and freeze Resource writes, local DELETE,
UUID reuse through configured writes and deployment dispatch/replay
(`409 resource_deleting`). The freeze remains after failure; no cancel/unfreeze
endpoint exists. The first accepted operation permanently binds the Resource UUID;
another deletion operation ID for that Resource returns `404`. Original PUT replay
returns its receipt without another cloud call; retry IDs are consumed once.

The provider verifies project, labels and managed settings, then calls
`DeleteBucketAsync` with **`DeleteObjects=false`**, the observed
`IfMetagenerationMatch`, and `RetryOptions.Never`. It never enumerates/deletes
objects; Google enforces bucket emptiness. Results include:

| Status / code | Meaning |
| --- | --- |
| `succeeded/bucket_deleted` | Provider confirmed deletion |
| `succeeded/bucket_absent` | Metadata 404 or complete successful 403-fallback project listing confirms absence; no delete is necessary |
| `failed/bucket_not_empty` | Google rejected a nonempty bucket; local data retained |
| `failed/remote_changed` | Metageneration precondition failed; investigate |
| `failed/unrelated_bucket`, `remote_settings_mismatch`, `provider_rejected`, `remote_identity_unverified`, `project_identity_unverified` | No permitted deletion; investigate without bypassing checks |
| `failed/bucket_still_exists` | Reconciliation found the verified bucket still present; deliberate retry may follow |
| `unknown` | Outcome unconfirmed; reconcile, do not automatically retry |

A forbidden metadata GET is not by itself absence: the fallback must successfully
finish listing the configured project and not find the name. A present name or
listing failure never permits local cleanup. An unrelated replacement is protected.

Only confirmed `bucket_deleted`/`bucket_absent` results permit one transaction to
remove the Resource, its configuration, deployment operations and deployment
attempts, and mark the receipt succeeded. The Design, catalog and siblings remain.
If local cleanup fails after Google succeeded, the transaction rolls back and the
committed pending receipt/history survive; reconcile after lease expiry, without
another delete. Receipt/attempt retention enables recovery and application-level
UUID resurrection protection after Resource/Design removal. Do not purge these
records as an ordinary cleanup step. Retention/soft-delete and billing remain
provider-controlled; this API does not override them or recursively empty buckets.

## Cloud Storage object-access foundation

Issue #124 establishes the shared access boundary. Issue #126 adds the read-only
object listing route described below. There are no object upload, download or
deletion routes, production diagnostic endpoint or frontend integration yet.
Object content/listings are not stored in PostgreSQL.

`IStorageObjectAccess.ExecuteAsync` owns the full admitted operation: request policy
→ shared session lease → fresh aggregate eligibility → approved frozen project
→ read-only live bucket verification → awaited callback → confirmed unlock.
The callback receives an immutable `StorageObjectTarget` without the private
ownership marker or credentials. It must honor its cancellation token and finish
all I/O before returning; never return a deferred stream/task or invoke a bucket
lifecycle command from inside the callback. Future HTTP streaming must execute
inside this boundary, not after returning an action result that has lost its lease.

Object access is disabled by default. An example **operator-reviewed local-only**
configuration, supplied through normal ASP.NET configuration (or equivalent
`CloudStorageObjectAccess__...` environment variables), is:

```json
{
  "CloudStorageObjectAccess": {
    "Enabled": true,
    "Exposure": "HostLoopback",
    "AllowedHosts": ["localhost", "127.0.0.1", "[::1]"],
    "AllowedOrigins": [],
    "MaxConcurrentOperations": 4,
    "AdmissionTimeoutSeconds": 5,
    "OperationTimeoutSeconds": 30
  }
}
```

This also requires **Development**, existing deployment enablement and approval
of the server-resolved project. The dependency on deployment enablement is
intentional; existing lifecycle consent/project rules are unchanged. Invalid
options fail host startup. Supported bounds are 1–16 concurrent operations, 1–30
seconds admission and 1–300 seconds execution. These are foundation defaults,
not reviewed limits for future uploads/downloads. Allowlist configuration replaces
defaults rather than appending to them.

`HostLoopback` is an operator acknowledgement of actual loopback-only **host**
publication. Verify the listening socket/port forwarding before enabling:
`ss -ltn 'sport = :5100'`. VS Code's checked-in devcontainer configuration forwards
to host localhost; Compose publishes DB/pgAdmin on loopback by default and does
not publish the API. Kestrel may listen on `0.0.0.0` inside the container; that
does not prove or disprove host-side isolation. Never infer trust from a container
remote address or untrusted forwarded headers. For an explicitly reviewed isolated
development network use `Exposure = "IsolatedDevelopmentNetwork"` and exact
`AllowedHosts` for that topology. The option cannot inspect firewalls or certify
network isolation automatically. Do not enable on a public/shared network.

Browser requests carrying `Origin` are denied by default. Explicit entries, when
needed, must be exact canonical HTTP(S) origins without path, user information,
wildcards or trailing slash. Malformed/duplicate origins and unapproved hosts are
denied by the application boundary before provider access. Global permissive CORS
does not bypass that check. Requests without `Origin` rely on the trusted network
boundary; origins and host allowlists are **not authentication**. Full user and
Design authorization is required before any untrusted/shared deployment.

Eligibility requires the successful verified deployment for the **current Resource
revision**, supported type/classification/configuration and consistent frozen
history/remote observations. Any deletion receipt or unresolved deployment blocks
access. A rename, position or configuration edit advancing the revision can block
access until that revision is successfully deployed/verified; no fallback to an
older success or latest-by-timestamp DTO is performed. Live verification uses the
independently resolved project, managed labels/private marker and existing required
bucket settings, with no create/adopt/relabel/delete or project-wide absence scan.
Bucket ID/name and metageneration are not immutable incarnation identifiers.

Admission uses the unchanged resource-key convention of existing exclusive
`pg_advisory_xact_lock` lifecycle transactions. A dedicated pooled connection holds
`pg_advisory_lock_shared` through verification and callback execution, with no SQL
transaction held across cloud I/O. The singleton per API host bounds admission
slots and its separate pool to `MaxConcurrentOperations`; it does not consume the
EF/lifecycle connection pool. Limits are **per API host**, not a distributed global
quota: budget up to N extra connections per host in PostgreSQL, in addition to
ordinary traffic. Multiple admitted readers may coexist. Lifecycle admission on
that resource waits for release under its existing request/command bounds.
An expired lifecycle lock wait returns controlled 503 `resource_lifecycle_busy`
and disposes the unadmitted transaction, without dispatching cloud work. Existing
command timeouts and cancellation behavior are retained; no automatic retry is added.
This requires direct PostgreSQL or session-affine proxying; transaction-pooling
proxies cannot preserve this session-lock guarantee and are unsupported here.

Independent three-second cleanup confirms unlock before pool return; uncertain
sessions clear their dedicated connection-string pool and are discarded. Active
sessions in that pool close when returned, not during another admitted callback.
A one-second read-only heartbeat detects known connection loss and cancels the
operation. Errors are sanitized; request cancellation propagates, admission timeout
returns 503 `object_access_busy`, execution deadline 503 `object_access_timeout`,
and lost/unconfirmed coordination 503 `object_access_lost`. Provider denial is
distinguished from local denial and temporary verification failure. Policy/admission
warnings and safe request Activity events omit private markers and SDK payloads.

The guarantee covers cooperating Blacksmith lifecycle paths. Ordinary metadata
writers can still edit a resource; the admitted target stays frozen and later
requests recheck the revision. Connection/process failure can release a lease while
already-dispatched remote work has an unknown outcome. Cancellation is cooperative;
callbacks must not ignore it or launch detached work. External privileged Google
administrators are outside these locks. This is no distributed transaction or
exactly-once/crash-proof mutation guarantee. Reassess those limits before enabling
upload/deletion. Credential-remediation issue #4 must be checked independently;
this foundation requires no real GCP credentials or IAM changes for its tests.

## Cloud Storage object listing

```http
GET /resources/{resourceId}/objects?prefix=documents%2F&pageSize=50&pageToken={opaqueToken}
```

`resourceId` is a Blacksmith GUID. Every request, including continuation requests,
must pass the [object-access policy and eligibility checks](#cloud-storage-object-access-foundation).
Access remains **disabled by default**, Development-only, restricted to the reviewed
local network/Host/Origin configuration, deployment enablement and approved project.
This is not a production user/Design authorization mechanism. A current successful
managed deployment and live bucket verification are required. No separate consent
header is needed for this read-only operation.

| Parameter | Contract |
| --- | --- |
| `prefix` | Optional exact object-name prefix; omitted/empty is equivalent. Maximum 1024 UTF-8 bytes, valid Unicode, no CR/LF. No trimming, case folding, path interpretation or Unicode normalization. |
| `pageSize` | Optional decimal integer, default 50, range 1–200. Omitted and explicit 50 are equivalent. |
| `pageToken` | Optional opaque Blacksmith token from the preceding response. Empty tokens are invalid. Maximum 8192 base64url characters. |

Only these parameters are accepted, once each (case-insensitive parameter names).
Malformed percent/UTF-8 encoding, repeated/unknown parameters, invalid ranges and
excessive lengths return 400. Percent-encode literal `+`, `%`, `#`, `?`, spaces,
slashes and Unicode as appropriate: for example, use `%2B` for a literal plus;
form-style `+` means a space. ASP.NET decodes the query once; `%252F` is the exact
prefix `%2F`, not `/`. Names are returned exactly as reported by GCS.

The encoded query is limited to **12 KiB**, with Kestrel's request-line limit set
to **16 KiB** to accommodate maximum supported prefixes plus protected cursors
and the resource path. Reverse proxies must allow this request-line/query size;
a lower upstream limit can reject a request before the controller. Requests beyond
Kestrel/proxy limits may have a transport-generated error rather than the application
error envelope. Values are never truncated. Provider cursors are limited internally
to 4096 UTF-8 bytes; if protection would exceed the public token budget, listing
fails with 503 instead of returning an unusable cursor.

Example response (illustrative):

```json
{
  "objects": [
    {
      "name": "documents/report.pdf",
      "sizeBytes": 15240,
      "contentType": "application/pdf",
      "updatedAt": "2027-01-02T12:00:00+00:00",
      "generation": "1730000000000001"
    }
  ],
  "nextPageToken": null
}
```

`objects` is always an array, including for an empty bucket/page. Sizes are
nonnegative byte counts; generations are authoritative positive decimal **strings**
to preserve precision. Content type and update timestamp can be null; timestamps
are UTC ISO 8601. Incomplete generation/size metadata is a sanitized provider failure,
not fabricated data or an empty success.

The adapter consumes **one natural GCS page** through `AsRawResponses()` and one
awaited `MoveNextAsync`, then disposes the iterator within the admitted callback.
It explicitly requests `Versions = false` and `SoftDeletedOnly = false`, without
delimiter/folder grouping, custom sorting, total counts or object-content reads.
Provider order is retained. Short **or empty** pages may still carry a next token;
use `nextPageToken`, not the item count, to determine completion. Pagination is
**not a snapshot**: concurrent external object changes can affect subsequent pages.

Tokens use ASP.NET Core Data Protection (`Blacksmith` application name, dedicated
`Blacksmith.StorageObjectListing` / `v1.live` purpose) and expire after **15 minutes**.
An authenticated payload contains the raw provider cursor, expiry/version and a
standard SHA-256 digest of the complete effective context: resource/Design,
deployment/revision, provider, project, bucket/location, verified project number,
bucket ID/metageneration, exact prefix, page size and fixed live-listing version.
Data Protection supplies integrity/confidentiality; no custom encryption is used.
Tokens are not access credentials and are never sent to GCS unchanged.

Each continuation is validated against the freshly admitted target **before object
listing** (required live bucket verification can already have occurred). A different
revision/deployment, bucket identity/metageneration, prefix or page size requires a
new listing. Invalid, tampered, expired or incompatible tokens return the same safe
400 `invalid_page_token`; the provider's raw cursor and SDK messages are not exposed.

No custom key store or key-management service is configured. Framework default
key discovery is retained: on the current Linux SDK container with a user profile,
keys normally reside in `/root/.aspnet/DataProtection-Keys`. The repository does not
mount that directory. A process restart can retain tokens while that same key ring
survives; container recreation, an unavailable profile/in-memory fallback, key loss,
or an instance with different keys invalidates outstanding tokens. Linux default
file keys are not automatically encrypted at rest; restrict access to the API's
operating-system identity. This MVP supports a single backend instance. Multiple
instances require an explicitly configured, shared and appropriately secured key
ring and identical application name/purpose; this PR does not provision one. See
[Microsoft's key persistence guidance](https://learn.microsoft.com/en-us/aspnet/core/security/data-protection/configuration/default-settings).

Errors use the existing `{ "code": "...", "error": "..." }` envelope:

| Status | Cases |
| --- | --- |
| 400 | `invalid_object_listing` (query), `invalid_page_token` (including a provider-rejected continuation). |
| 403 | Existing local/project policy denial, `provider_access_denied`. |
| 404 | `resource_not_found`, `bucket_not_found` (including disappearance after verification). |
| 409 | Existing `resource_not_eligible` and lifecycle restrictions. |
| 503 | Existing access busy/timeout/lost-lease errors, transient DB/provider failure; provider throttling uses existing `provider_unavailable`. |

A provider 400 **without a continuation cursor** is a backend/provider integration
failure (503), not blamed on a client cursor. Client disconnect cancellation
propagates. Success is returned only after all provider work, response construction
and confirmed lease release. Listing does not advance revisions, write receipts,
modify configuration or mutate buckets/objects. No names, cursors or provider
exceptions are logged by this feature. Existing ASP.NET log defaults suppress
informational request URLs; retain that restriction when configuring access logs
or reverse proxies, since queries contain potentially sensitive prefixes/cursors.

## Local development and database migrations

### Context and prerequisites

There is one SDK devcontainer (`mcr.microsoft.com/dotnet/sdk:8.0`, root user,
`/workspaces/backend`, `/root/.nuget/packages`) and one Compose file managing only
PostgreSQL 16 and pgAdmin. VS Code manages the SDK separately. HTTP uses 5100.
No command logs in to Google, deploys cloud resources or automatically applies
migrations during setup, build, run or ordinary tests.

The canonical entry point is [`scripts/blacksmith`](scripts/blacksmith). New
**devcontainer terminals** receive `/workspaces/backend/scripts` on PATH through
`remoteEnv`; no host installation or profile edit is required. Rebuild/reopen the
SDK manually after changing devcontainer configuration. Before rebuilding, use
`./scripts/blacksmith` directly inside the SDK. On the host, invoke the path from
any directory, for example `./backend/scripts/blacksmith db status` from the
repository root. The SDK deliberately does not include the host Docker socket/CLI.

| Command | Context | Behavior |
| --- | --- | --- |
| `help`, `--help`, `COMMAND --help` | Both | Usage, no side effects |
| `doctor` | Both | Read-only tool/configuration presence; host Compose status; no secret values, SQL or cloud calls |
| `setup` | SDK | Existing idempotent gcloud installation/verification and .NET restore |
| `restore` | SDK | Restore pinned local tools and solution packages |
| `build [-c CONFIG] [--no-restore]` | SDK | Build solution, Release by default |
| `run [-c CONFIG] [--no-build] [--no-restore] [--urls URLS]` | SDK | Foreground API, Development and `http://0.0.0.0:5100` by default |
| `test [--no-build] [--no-restore] [-- --filter EXPRESSION]` | SDK | Ordinary xUnit suites; PostgreSQL connection removed from the child environment, specialized facts explicitly skipped |
| `test postgres [--sdk-container ID] [-- --filter EXPRESSION]` | Host | PostgreSQL-specific xUnit suite in a new isolated PostgreSQL/SDK pair; zero executed tests is failure |
| `db start [--wait-timeout SECONDS]` | Host | Start `db`/`pgadmin`, bounded readiness (default 60 seconds), then confirm DB health |
| `db stop` | Host | Stop both services; retain containers, network and volume |
| `db status` | Host | Compose status including stopped services |
| `migration list` | SDK | Local EF chain with `--no-connect`; does not inspect database history |
| `migration add NAME` | SDK | Generate EF migration source only |
| `migration plan [--output ABSOLUTE_PATH]` | SDK | Generate local idempotent EF SQL; never apply it |
| `migration plan --dry-run` | Both | Text preview only, no file/DB operation |
| `migration verify --backup ABSOLUTE_PATH [--sdk-container ID]` | Host | Restore a supplied protected archive into a new disposable target and rehearse SQL there |
| `migration apply` | Both | **Blocked (exit 3)** until phase 3 establishes live-application safeguards |

Command-specific help lists supported overrides. Build/test accept configuration
and verbosity; ordinary tests also accept logger/results-directory switches.
`--` preserves boundaries for supported dotnet switches, such as a quoted filter.
Arbitrary runsettings/environment injection and unknown options are rejected.
Exit 0 means success, 2 invalid usage, 3 gated live apply; other underlying failures
remain nonzero. Interruptions clean owned test resources and return 130/143.
No arguments displays help, rather than starting a migration or service.

### Private configuration

The existing **`backend/.env` is the only local backend environment file**, ignored
by Git and protected with mode 0600. Never print, commit or shell-source it.

| Variable | Purpose |
| --- | --- |
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | Existing database role/password/database; Compose initialization inputs do not rotate an initialized volume's credentials |
| `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD` | Existing pgAdmin login |
| `ASPNETCORE_URLS` | SDK/API binding, normally `http://0.0.0.0:5100` |
| `BLACKSMITH_DB_CONNECTION_STRING` | Full Npgsql connection, `Host=db;Port=5432` inside the SDK, matching database credentials |
| `BLACKSMITH_DEPLOYMENT_ENABLED` | Explicit developer enablement; default disabled when absent |
| `BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0`, `_1`, etc. | Exact approved projects; environment and request consent safeguards still apply |
| `GOOGLE_APPLICATION_CREDENTIALS` | Container path `/run/secrets/blacksmith/gcp-service-account.json` |

Optional Compose host overrides retain their names: `POSTGRES_PORT` (5432),
`PGADMIN_PORT` (8081), `POSTGRES_BIND_ADDRESS` and `PGADMIN_BIND_ADDRESS` (both
`127.0.0.1`). The devcontainer's optional **host** `BLACKSMITH_DOCKER_NETWORK`
selector defaults to `backend_default`; Docker loads `.env` only into the SDK,
so that host selector is not read from the container environment file.

The existing composition root maps canonical names to `ConnectionStrings:BlacksmithDb`,
`BlacksmithDeployment:Enabled`, and indexed `BlacksmithDeployment:ApprovedProjects:N`.
Normal section defaults are below canonical values; explicit command-line section
keys remain highest priority. A supplied canonical project list replaces lower-
priority entries. The deployment policy/mapping and its xUnit tests are unchanged.
No deployment-token variable is needed.

Docker `--env-file` reads raw single-line assignments; Compose additionally parses
quotes/interpolation. Do not add `export` or shell-quote wrappers. Npgsql quoting
inside a connection string remains part of its value. For literal values such as
`$` that do not round-trip through both readers, preserve credentials and use the
explicit host fallback below, entering the five values from the same private file:

```bash
export COMPOSE_DISABLE_ENV_FILE=1
read -r -s -p 'Existing POSTGRES_USER: ' POSTGRES_USER
read -r -s -p 'Existing POSTGRES_PASSWORD: ' POSTGRES_PASSWORD
read -r -s -p 'Existing POSTGRES_DB: ' POSTGRES_DB
read -r -s -p 'Existing PGADMIN_DEFAULT_EMAIL: ' PGADMIN_DEFAULT_EMAIL
read -r -s -p 'Existing PGADMIN_DEFAULT_PASSWORD: ' PGADMIN_DEFAULT_PASSWORD
export POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB PGADMIN_DEFAULT_EMAIL PGADMIN_DEFAULT_PASSWORD
```

Keep these exports for all Compose/CLI DB commands in that host shell; export
nondefault host ports explicitly too. The SDK still reads the original raw `.env`.
Clear private exports when finished. This is not another dotenv loader.
For direct host .NET use outside this CLI, supply the same canonical connection
privately with `Host=127.0.0.1` and the published port; `.env` is not automatically
loaded by host dotnet. The CLI's daily SDK commands intentionally reject host use.

### Start the existing development environment

These are deliberate operator actions; CLI tests never start/stop the existing
services. Verify preserved identities before starting:

```bash
cd backend
docker volume inspect backend_blacksmith_pgdata --format '{{.Name}}'
docker network inspect backend_default --format '{{.Name}}'
test -r "$HOME/.config/blacksmith/gcp-service-account.json"
./scripts/blacksmith db start
./scripts/blacksmith db status
```

Project `backend`, network `backend_default` and volume `backend_blacksmith_pgdata`
remain unchanged. Do not reset the volume to resolve credential errors. DB commands
accept `--project NAME` for an intentionally separate project; changing project
selects different data. An alternate SDK network must also be selected explicitly
on the host. `db stop` never removes containers or volumes.

Open **backend/** in VS Code and choose **Dev Containers: Rebuild and Reopen in
Container** (or **Rebuild Container** if attached). Post-create still runs the small
[`install_dependencies.sh`](scripts/install_dependencies.sh) bootstrap: install or
verify Google Cloud CLI/core storage help, then restore pinned local tools and
solution dependencies. It installs only missing prerequisites, avoids duplicate
owned APT entries, rejects operator-managed/custom Google source conflicts, and
propagates failures. Existing gcloud skips APT installation. Setup does not
authenticate, select a project, generate keys or modify IAM.

The external ADC **source file is required to create this devcontainer**:
`$HOME/.config/blacksmith/gcp-service-account.json` on the Docker host is bound
read-only at `/run/secrets/blacksmith/gcp-service-account.json`. The selector in
`.env` points to the container path. The source remains outside Git and reattaches
after rebuild; remote Docker requires that source on its host. Valid ADC contents
are unnecessary for compilation/non-cloud operations; file presence is a separate
container-creation prerequisite. The provider resolves ADC lazily.

In a new devcontainer terminal:

```bash
blacksmith help
blacksmith doctor
blacksmith build
blacksmith test --no-build --no-restore
blacksmith run --no-build --no-restore
```

`run` explicitly selects Development without a launch profile and removes the
SDK image's lower-priority HTTP_PORTS/HTTPS_PORTS from that child process, avoiding
the 8080-versus-5100 warning. Production defaults and deployment guards are unchanged.
Verify localhost forwarding of 5100 in VS Code, then from the host:

```bash
curl --fail http://localhost:5100/cloud_services/ping
curl --fail http://localhost:5100/db/ping
```

These checks establish reachability/database time, not schema currency or cloud
permissions. Saving/CRUD needs the prepared schema. Startup never applies migrations.

### Migration preview and isolated rehearsal

The existing EF Core 8.0.11 tool and eight committed migrations remain authoritative:
initial/legacy Resource schema, ownership, catalog, configuration, occupancy/revision,
deployment records and deletion receipts. Use `migration list` for exact local IDs.
It deliberately does not query a database's applied history.

`migration add NAME` writes migration source files. `migration plan` builds the
startup project and writes idempotent SQL to a protected temporary directory, or
a new absolute `--output` file. Existing outputs are never overwritten. Neither
command reads/applies live database history. Review generated SQL and provider
transaction boundaries; do not assume whole-plan rollback.

For rehearsal, supply an existing reviewed archive **outside the checkout**, with
no group/other permissions (normally 0600). The CLI does not create a development
backup automatically:

```bash
./scripts/blacksmith migration plan --dry-run
./scripts/blacksmith migration verify --backup /private/path/reviewed.dump --sdk-container SDK_ID
```

Verify uses the same isolated PostgreSQL/SDK mechanism as `test postgres` below,
restores into `blacksmith_rehearsal`, generates local EF idempotent SQL, applies
it only there, compares Design/Resource/catalog counts, and records migration
history. It requires these three tables in the archive, matching the former
helper's scope. Equal counts do not establish row equality, configuration/recovery
record preservation, schema correctness or safe live locking. A successful rehearsal
is not permission or proof for live apply. Restored data and error logs are private;
artifacts remain in an owner-only temporary directory. The archive is not modified.

The old `migrations.sh --dry-run` maps to `migration plan --dry-run`; `--verify`
maps to `migration verify --backup ...`. Unlike the former helper, rehearsal uses
its own disposable server and removes that server on exit; protected SQL/logs/counts/
history remain for investigation, rather than retaining a DB on the development
server. Old cwd assumptions, fixed database/role and machine-specific SDK defaults
are removed. `--apply` has **no enabled replacement**: `migration apply` fails before
any side effect. Full-interval writer exclusion, explicit live target/plan binding,
protected live backup and recovery procedures remain phase 3 work. The legacy
scripts have been removed; there are no permanent wrappers or duplicate logic.

## Testing

The xUnit application, integration and PostgreSQL suites remain authoritative.
No frontend production, fixture or test contract is changed by this CLI.

| Suite | Coverage |
| --- | --- |
| `Blacksmith.Application.Tests` | In-memory use cases and validation |
| `Blacksmith.IntegrationTests` | HTTP/SQLite contracts, SDK adapter fakes, existing environment mapping/policy checks |
| `Blacksmith.PostgreSql.Tests` | Real PostgreSQL migrations, JSONB/FKs/indexes, locks/concurrency and cloud-lifecycle persistence with fake providers |

Ordinary `blacksmith test` clears `BLACKSMITH_TEST_POSTGRES` in the child process,
so PostgreSQL facts report their skips. Test filters retain quoted argument
boundaries; test-environment/runsettings injection is not supported. For explicit
PostgreSQL tests, run on the **host**:

```bash
./backend/scripts/blacksmith test postgres --sdk-container SDK_ID
./backend/scripts/blacksmith test postgres --sdk-container SDK_ID -- --filter 'FullyQualifiedName~MigrationTests'
```

Prerequisites: Docker daemon, cached `postgres:16` and .NET SDK 8 images, standard
Linux Bash/core utilities, and the backend SDK's restored NuGet cache. A unique
backend devcontainer is detected by its workspace label; otherwise pass its ID.
The cache container may be stopped and is never started or modified. The CLI copies
only `/root/.nuget/packages`; it does not inherit that container's environment,
private file, ADC or development connection. Missing packages fail offline rather
than falling back to another server. No host packages or users are installed.

Each run creates a labeled internal network, PostgreSQL 16 with tmpfs data and no
published ports, and a temporary SDK with a source/cache copy. Ownership and tmpfs
identity are checked before SQL. The new test connection is generated by the CLI;
xUnit creates/drops its own `blacksmith_issue7_<GUID>` databases. Only the PostgreSQL
project runs, so a passing SQLite suite cannot mask skipped PostgreSQL facts.
The command reports discovered/executed/passed/failed/skipped TRX counts and fails
if none execute. Configuration/filter/verbosity overrides are supported, but result
paths and build are owned by the command. NuGet auditing is disabled only in this
offline disposable snapshot, not normal project restore.

On success/failure/INT/TERM the CLI removes only its labeled SDK, PostgreSQL and
network, restoring temporary file ownership. Protected artifacts are retained
outside the checkout. No development volume/network is used or removed. This is
an isolated Docker test mechanism, not completion of phase 4 test infrastructure.

Small reproducible Bash regression checks replace the backend Python tooling layer:

```bash
bash -n backend/scripts/blacksmith
bash -n backend/scripts/install_dependencies.sh
bash backend/tests/cli-checks.sh
# When installed:
shellcheck backend/scripts/blacksmith backend/scripts/install_dependencies.sh backend/tests/cli-checks.sh
```

They exercise help/content, invalid inputs, exit codes, context rejection, live-apply
blocking, installer failures, source-conflict preservation and safe dry-run from
other directories. They need no Docker daemon, private config or network. Real
Compose readiness/stop, ADC mount, fresh-terminal PATH, gcloud installation/repeat,
API connectivity and PostgreSQL execution require disposable runtime validation;
static checks alone do not certify those behaviors. Some former APT mock branches
are no longer automated: package-selection/deduplication specifics remain manual
checks of the unchanged installer. Do not equate manual smoke checks with lost
regression coverage. ShellCheck availability and runtime results are reported
separately when validating a change.

## Current limitations

- GCP Cloud Storage only, exact provider type and the three-region/v1 subset above.
  Generic catalog entries are classifications, not implemented service adapters.
- Single-operator trusted-local boundary; no authentication, user isolation,
  hosted production deployment mode, rate limiting or restrictive CORS policy.
- No server-side Design/resource pagination or per-user list, whole-Design ETag,
  cross-request aggregate snapshot, whole-Design deployment or resource connections.
- Legacy writes remain unconditional. Direct SQL writers must maintain revisions
  and lifecycle rules; recovery receipts protect application paths, not arbitrary SQL.
- No automatic cloud retry/reconciliation worker, deletion cancellation/unfreeze,
  general tombstone service, durable client crash journal or user action audit log.
- Deployment retargeting/Resource reassignment with history, recursive/nonempty
  bucket deletion, bulk cloud Design destruction and deletion UI are unsupported.
- Save/Open do not continuously synchronize with Google. Provider status/ownership
  are observations; cloud failures retain saved intent and require explicit recovery.
