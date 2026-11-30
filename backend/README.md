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
| `Aggregate` | `id,designId,resourceTypeId,name,x,y,type,createdAtUtc,revision,configurationState,configuration`; optional `deployment` is omitted when no operation exists |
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

## Local development and database migrations

### One development environment

The backend uses one [devcontainer](.devcontainer/devcontainer.json), based on
`mcr.microsoft.com/dotnet/sdk:8.0`, with root user, `/workspaces/backend`, and
`/root/.nuget/packages`. The original VS Code extensions and SDK workflow remain.
The single [Compose file](docker-compose.yml) manages **PostgreSQL and pgAdmin
only**. There is no Compose SDK service, profile, cloud override or alternate
backend environment. Closing VS Code stops its SDK container; Compose services
have a separate lifecycle.

Framework/tool versions are unchanged: .NET target 8, EF Core/Npgsql/local
`dotnet-ef` **8.0.11**, Google.Cloud.Storage.V1 **4.13.0**, OpenAPI **8.0.22**,
Swashbuckle **6.6.2**. PostgreSQL uses `postgres:16`, pgAdmin `dpage/pgadmin4:8`.
The SDK image and Google CLI APT package follow their existing update channels;
this change does not upgrade project dependencies or pin an SDK patch.

### Private environment configuration

**`backend/.env` remains the only local environment file**, ignored by Git and
protected with mode 0600. Do not print it, commit it or source it as shell code.
The final issue #85 revision completed this existing file from verified historical
Compose/devcontainer configuration and the stopped SDK's configuration. Existing
database/pgAdmin credentials and deployment settings were preserved. This was a
configuration cross-check, not a login to the existing database. The connection
uses Docker service `db:5432`; no missing values currently require user input.

| Setting | Owner and purpose |
| --- | --- |
| `POSTGRES_USER` | Required Compose input: existing PostgreSQL role |
| `POSTGRES_PASSWORD` | Required Compose input: existing role password |
| `POSTGRES_DB` | Required Compose input: existing application database |
| `PGADMIN_DEFAULT_EMAIL` | Required Compose input: private pgAdmin login |
| `PGADMIN_DEFAULT_PASSWORD` | Required Compose input: private pgAdmin password |
| `ASPNETCORE_URLS` | SDK/API HTTP binding: `http://0.0.0.0:5100` |
| `BLACKSMITH_DB_CONNECTION_STRING` | Full Npgsql connection using `Host=db;Port=5432` in the devcontainer, matching the existing database/role/password |
| `BLACKSMITH_DEPLOYMENT_ENABLED` | Existing developer-controlled enablement; absent means disabled by default |
| `BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0`, `_1`, etc. | Exact approved project IDs; Development mode and request consent remain required |
| `GOOGLE_APPLICATION_CREDENTIALS` | Container path `/run/secrets/blacksmith/gcp-service-account.json`, supplied by the external read-only bind below |
| `POSTGRES_PORT`, `PGADMIN_PORT` | Optional host ports, default 5432 and 8081; container ports stay 5432 and 80 |
| `POSTGRES_BIND_ADDRESS`, `PGADMIN_BIND_ADDRESS` | Optional host interfaces, default `127.0.0.1` |
| `COMPOSE_PROJECT_NAME` | Optional Compose override; use explicit `-p backend` for the preserved development data |
| `BLACKSMITH_DOCKER_NETWORK` | Optional **host environment** input to Dev Containers; default `backend_default`, not loaded from the container's `.env` |

Blacksmith-specific application variables use UPPER_SNAKE_CASE. Standard tool
variables retain their standard names. The obsolete deployment-token setting has
been removed rather than renamed: neither API policy nor frontend requests use
it. Google SDK access tokens are unrelated and unchanged.

[`Program.cs`](src/CloudServices.Api/Program.cs) maps the canonical application
keys immediately after `WebApplication.CreateBuilder(args)`:

| Environment key | Existing .NET configuration key |
| --- | --- |
| `BLACKSMITH_DB_CONNECTION_STRING` | `ConnectionStrings:BlacksmithDb` |
| `BLACKSMITH_DEPLOYMENT_ENABLED` | `BlacksmithDeployment:Enabled` |
| `BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_N` | `BlacksmithDeployment:ApprovedProjects:N` |

The sections, options and deployment policy remain unchanged. Precedence is:
standard configuration sections (including appsettings) **< canonical keys mapped
at startup < explicit command-line section overrides**. Canonical command-line
keys are also projected; the command-line provider is reapplied last. Do not pass
secrets on the command line. Remove stale exported hierarchical environment names;
they are no longer the documented environment contract, although the standard
.NET provider can still read hierarchical section keys.

If any canonical project entry is supplied, that canonical list replaces the
lower-priority section list instead of retaining previously approved projects.
Indices must be nonnegative canonical integers (`0`, `1`, ...); gaps are supported.
Invalid indices fail startup with a value-free error. An absent canonical list
preserves section defaults; an empty project value authorizes no project.
Tests cover precedence, multiple entries, malformed indices and the existing
Development/enablement/consent/exact-project safeguards.

The complete connection string remains explicit, using Npgsql's existing parser.
Keep bootstrap variables and connection string consistent in the same private
file. For Npgsql, double-quote values containing delimiters and double embedded
quotes; the regression fixture uses semicolons, quotes and whitespace. No
connection-string assembler or alternative configuration framework was added.

The two consumers of `.env` have different syntax rules:

- Docker `--env-file` injects literal `KEY=value` lines into the SDK process.
  Use single-line assignments without `export` or surrounding shell-quote wrappers;
  Npgsql quotes **inside** a connection string remain part of its value.
- Compose normally reads `.env` for interpolation and passes only the five explicit
  DB/pgAdmin `environment` settings to those containers. This does **not** export
  application settings into the SDK or host shell. Docker's `--env-file` provides
  SDK propagation; the composition root maps the canonical Blacksmith names above.
- Compose also interprets quotes, `$` and some comment syntax. For a private value
  that does not round-trip literally through both readers, do not change the
  credential to fit the tooling. On the **host**, disable Compose's dotenv reader
  and enter the five literal values from the same private file via hidden prompts:

```bash
export COMPOSE_DISABLE_ENV_FILE=1
read -r -s -p 'Existing POSTGRES_USER: ' POSTGRES_USER
read -r -s -p 'Existing POSTGRES_PASSWORD: ' POSTGRES_PASSWORD
read -r -s -p 'Existing POSTGRES_DB: ' POSTGRES_DB
read -r -s -p 'Existing PGADMIN_DEFAULT_EMAIL: ' PGADMIN_DEFAULT_EMAIL
read -r -s -p 'Existing PGADMIN_DEFAULT_PASSWORD: ' PGADMIN_DEFAULT_PASSWORD
export POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB PGADMIN_DEFAULT_EMAIL PGADMIN_DEFAULT_PASSWORD
```

Compose then interpolates the literal host environment values without parsing
another environment file. Keep these settings for **all** Compose-based commands
in that shell, including migration helpers; export optional ports/project settings
explicitly too if needed. The SDK continues reading the original raw `.env`.
Do not use `eval`, shell-source the file, or print values for debugging. Clear
private host exports when finished. This explicit fallback avoids introducing a
second file or a generic dotenv/connection-string loader.

Missing/empty Compose-required settings fail with their variable names and no
credential defaults. A missing application connection does not block restore or
compilation, but must be supplied for persistence. For private validation use
`docker compose config --quiet`, not rendered configuration/environment dumps.
Protect `.env` (0600) and sanitize diagnostic logs before sharing.
See Docker's [environment precedence](https://docs.docker.com/compose/how-tos/environment-variables/envvars-precedence/)
and [Compose environment controls](https://docs.docker.com/compose/how-tos/environment-variables/envvars/).

### Existing data and manual transition

Compose explicitly retains project `backend`, volume key `blacksmith_pgdata`,
Docker volume **`backend_blacksmith_pgdata`**, and network **`backend_default`**.
Container names are generated; use the unchanged service names `db` and `pgadmin`
with `docker compose ps -q SERVICE`. The standalone SDK is identified by VS Code's
container name/ID, not by Compose. No data, credentials, migration history or
existing services are changed automatically.

The previous PostgreSQL/pgAdmin containers were already removed manually; their
volume and network remain. This implementation did not start, remove or rebuild
any existing user Docker resource, apply migrations, or connect to that database.
Changing initialization variables does not rotate credentials in an initialized
PostgreSQL volume or automatically change a persisted pgAdmin login. The
recovered values match existing configuration; validate the real connection only
after manual reconstruction.

### Recreate PostgreSQL/pgAdmin, then rebuild the devcontainer

These commands are **manual operator steps**, not commands executed against the
existing development environment during this issue. From the repository root:

```bash
cd backend
docker volume inspect backend_blacksmith_pgdata --format '{{.Name}}'
docker network inspect backend_default --format '{{.Name}}'
test -r "$HOME/.config/blacksmith/gcp-service-account.json"
docker compose -p backend config --quiet
docker compose -p backend up -d --wait --wait-timeout 60 db pgadmin
docker compose -p backend ps
```

Stop if either preserved identity is missing or differs; do not initialize a
replacement volume. The explicit project selector keeps the existing identity
even if a host `COMPOSE_PROJECT_NAME` override exists. Preserve the named volume;
do not reset it, prune Docker or use a volume-removing shutdown. No migration or
database reset is needed merely to recreate these containers.

The DB healthcheck uses `pg_isready` (2-second interval, 3-second timeout, 20 retries,
5-second start period). pgAdmin requires `service_healthy`. The CLI wait is bounded
at 60 seconds and returns nonzero on failure; it does not stop failed containers.
Readiness does not prove password validity or current migrations. Inspect status/
logs privately on failure. Start Compose first so its network exists before the
standalone SDK joins it; opening VS Code does not orchestrate Compose services.

Open **backend/** in VS Code and choose **Dev Containers: Rebuild and Reopen in
Container** (or **Rebuild Container** if already attached). This deliberate rebuild
recreates the SDK with the updated environment and mount. Initial attachment can
use **Reopen in Container**. If the standalone `devcontainer` CLI is already
installed, its manual equivalent from `backend/` is:

```bash
devcontainer up --workspace-folder "$PWD" --config .devcontainer/devcontainer.json --remove-existing-container
```

That command deliberately replaces the SDK for this workspace. VS Code's command
works without installing a standalone CLI. The single image-based configuration mounts that folder at `/workspaces/backend`,
joins `backend_default` (or the explicit host network override), loads `.env` using
Docker `--env-file`, mounts the existing external ADC file read-only, and forwards
5100. The host file is a startup prerequisite; its contents are not required by
compilation or non-cloud tests.
The API is started manually after preparation; no API process or migration is
launched automatically.

### Dependency preparation and Google Cloud CLI

Post-create runs:

```bash
bash scripts/install_dependencies.sh
```

The same script is safe to run again. It checks the SDK first; if gcloud is absent,
it installs the official Google APT key/repository and `google-cloud-cli`, using
noninteractive commands and only missing `ca-certificates`, `curl`, `gnupg`
prerequisites. It maintains one entry in its dedicated repository file, and stops
for manual review instead of adding a duplicate alongside an operator-managed
Google repository elsewhere. It rejects unrelated content in the dedicated file.
When gcloud already exists it avoids APT/network installation, verifies `gcloud
--version` and the core `gcloud storage --help` group, then restores .NET local tools
and `BlacksmithBackend.sln`. Broken installations/downloads/restore return nonzero.
`--help` performs no installation. The first missing-CLI installation requires root,
APT and Internet access; the original SDK container user remains root.

No optional GCP packages are needed: the provider calls Google.Cloud.Storage.V1
in process, not `gsutil`, Kubernetes, App Engine or emulators. No optional components
are installed separately. CLI presence is independent of deployment enablement.
The script never logs in, generates service-account keys, selects a project,
changes IAM, calls cloud resources or edits private deployment settings.
See the official [Google Cloud CLI APT instructions](https://docs.cloud.google.com/sdk/docs/install-sdk#deb).

### Google authentication through the existing external file

The single devcontainer restores the original external ADC bind:

| Location | Path |
| --- | --- |
| Host source, resolved before container creation | `$HOME/.config/blacksmith/gcp-service-account.json` |
| Read-only container target | `/run/secrets/blacksmith/gcp-service-account.json` |
| Private `.env` selector | `GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/blacksmith/gcp-service-account.json` |

The tracked source uses `${localEnv:HOME}`, not a machine-specific absolute path.
The existing source file was verified by metadata only; it was not opened or
copied. Keep it outside Git and readable by Docker. On a remote Docker host the
bind source must exist on that host; this configuration assumes the local Docker
workflow. A missing source makes container creation fail rather than silently
switching credentials. No second environment is provided.

Rebuilding the SDK reattaches the same external file and injects the selector
from the same `.env`. The adapter still resolves ADC lazily. Compilation and
non-cloud tests do not authenticate, but the configured file bind must exist to
create this particular devcontainer. Isolated automated validation uses an invalid
synthetic file at a temporary external source with the same target/read-only mode;
it never mounts the developer's credentials.

No automatic login, key generation, IAM change or project selection occurs.
Google Cloud CLI remains installed by default; CLI login and application ADC are
separate mechanisms. Real mutation still requires valid ADC, Development mode,
explicit enablement, an exact approved project and request consent. File presence
and successful mounting do not prove credential validity or IAM permissions;
real cloud operations were not executed for this issue.

### Build, run and verify the API

In the devcontainer terminal after successful post-create:

```bash
cd /workspaces/backend
test "$GOOGLE_APPLICATION_CREDENTIALS" = /run/secrets/blacksmith/gcp-service-account.json
test -r "$GOOGLE_APPLICATION_CREDENTIALS"
gcloud --version
dotnet build BlacksmithBackend.sln --configuration Release --no-restore
dotnet run --project src/CloudServices.Api --urls http://0.0.0.0:5100
```

HTTP launch profiles, including IIS Express, use 5100. HTTPS retains 7147 (IIS
Express SSL 44342). `--urls` remains an explicit override; DLL/`--no-launch-profile`
execution uses `ASPNETCORE_URLS` and needs an explicit environment selection when
Development is desired. Swagger is Development-only. HTTP-only use can warn about
HTTPS redirection; trusted-local forwarding does not substitute for external TLS.

The container listens on `0.0.0.0:5100` for forwarding/container access. No Docker
host port is published by this SDK configuration. VS Code requests a localhost
forward; verify the Ports panel keeps it private/loopback, especially with remote
hosts. From the host with 5100 forwarded:

```bash
curl --fail http://localhost:5100/cloud_services/ping
curl --fail http://localhost:5100/db/ping
```

The first is a read-only non-cloud reachability check (also in the `.http` example);
the second checks database time/connectivity, not migrated schema. Local CRUD needs
the prepared schema; **startup never applies migrations**. Frontend
`BLACKSMITH_BACKEND_URL` still defaults to `http://localhost:5100`; explicit fixture
ports remain valid. The unchanged frontend snapshot launcher takes the SDK ID and
uses `/workspaces/backend`, root's NuGet cache and the SDK's connection setting.
Find the standalone SDK in VS Code/Docker, for example from `backend/` on the host:

```bash
docker ps --filter "label=devcontainer.local_folder=$PWD" --format '{{.ID}} {{.Names}}'
```

Supply that ID through `DOTNET_CONTAINER` when using the legacy migration helper;
its machine-specific default cannot identify every developer's SDK. `PG_USER` is
also independent: supply the existing database role, and respect the helper's
fixed database assumption described below. No migration runner refactor is included.
The private PostgreSQL test runner remains separate and needs its own unprivileged
OS user and server binaries; the SDK's root user is intentionally unchanged.

A host SDK can build/test without cloud authentication. For direct host API use,
`.env` is not automatically loaded into the host process. Privately supply the
same application settings, adapting the DB connection to `Host=127.0.0.1` and the
published `POSTGRES_PORT`, rather than the container-only hostname `db`:

```bash
read -r -s -p 'Host Npgsql connection from private configuration: ' BLACKSMITH_DB_CONNECTION_STRING
export BLACKSMITH_DB_CONNECTION_STRING
dotnet run --project src/CloudServices.Api --urls http://127.0.0.1:5100
unset BLACKSMITH_DB_CONNECTION_STRING
```

Developer cloud policy must likewise be supplied explicitly for direct host use;
neither host `dotnet` nor Compose interpolation loads it automatically.

### Migration chain and deliberate application

**Startup never applies migrations.** The committed chain is:

| Migration ID | Effect |
| --- | --- |
| `20251229003351_InitialCreate` | Original Resource table |
| `20251229011642_AddResourcesTable` | Rename x/y/time columns; timestamp default |
| `20261019050301_AddDesignOwnership` | Designs, stable compatibility owner/backfill, required restrictive owner FK |
| `20261019094942_AddResourceTypeCatalog` | Six entries, optional classification, exact-code backfill/index/FK |
| `20261025205111_AddResourceConfigurations` | One JSONB configuration per Resource, version check, cascade |
| `20261026040000_EnforceResourceIdentityAndOccupancy` | Locked duplicate preflight; revision backfill 1; unique Design/tile index |
| `20261027011918_AddStorageDeployments` | Durable deployment intent/attempts, keys/checks/constraints |
| `20261029053949_AddStorageDeletions` | Independent deletion receipts/attempts, keys/checks/constraints |

Inspect/generate without applying, from `backend/`, using the local tool manifest:

```bash
dotnet tool restore
dotnet ef migrations list --no-connect --project src/Blacksmith.Infrastructure --startup-project src/CloudServices.Api
dotnet ef migrations has-pending-model-changes --project src/Blacksmith.Infrastructure --startup-project src/CloudServices.Api
dotnet ef migrations script --idempotent --project src/Blacksmith.Infrastructure --startup-project src/CloudServices.Api --output /tmp/blacksmith-reviewed-migrations.sql
```

Before an authorized update: select/verify the target connection and history, pause
writers, take a protected backup **outside Git**, list its archive and prove restore
to a separate disposable database. Record IDs/coordinates/configuration and
recovery-record counts. Inspect duplicate groups:

```sql
SELECT design_id, x, y, count(*)
FROM resources
GROUP BY design_id, x, y
HAVING count(*) > 1;
```

The occupancy migration locks writers and aborts if duplicates exist; it never
silently deletes or relocates records. Investigate groups explicitly before
retrying. Review generated SQL/locking and rehearse on the restored copy. Apply
only to the selected target after backup/review, with secrets supplied through
protected runtime configuration, not CLI passwords:

```bash
dotnet ef database update 20261029053949_AddStorageDeletions --project src/Blacksmith.Infrastructure --startup-project src/CloudServices.Api
```

Then inspect history, preserved rows/configurations/receipts, revision backfill,
JSONB/FKs/indexes and canonical API read-back before resuming writers. This is an
operator procedure, not an action performed by this documentation change.

[`scripts/migrations.sh`](scripts/migrations.sh) is a retained host-side rehearsal/
apply helper, not a general migration manager. Its `--help` incorrectly names
`manage_migrations.sh`; invoke the actual file. `--dry-run` has no DB effect;
`--verify` restores an existing backup into a new DB on the Compose server and
retains it. `--apply` creates a fresh backup in the backend checkout, rehearses,
then requires interactive `APPLY blacksmith_db` and no active DB clients. It is
hard-coded to `blacksmith_db`, defaults to a machine-specific .NET container name,
and compares only Design/Resource/catalog counts. `BACKUP_FILE` overrides verify
input only, not apply output. Its checks do not validate configuration/recovery
records or replace the protected-backup/preflight procedure above. The helper is
unchanged; do not run its apply mode as part of ordinary documentation/test work.

Migration-helper hardening, its stale help filename, and migration-add guidance
are deferred to the migration tooling phase. Its legacy `PG_USER` default is not
derived from `.env`; an operator must supply the correct role explicitly if
using that helper. This phase does not apply migrations or change its behavior.

Downgrades are not lossless: configuration Down drops documents; catalog Down
loses explicit classifications; ownership Down loses Design metadata/relations;
revision/index Down loses conflict protection. Dropping deployment or deletion
records destroys recovery evidence while remote effects may still exist. Prefer
a compatible application rollback with additive schema retained; preserve backups
and never downgrade/purge lifecycle records while cloud outcomes remain relevant.

## Testing

Configuration/setup checks use Python's standard library. From the repository root:

```bash
python3 -m unittest discover -s backend/tests/tooling -v
bash -n backend/scripts/install_dependencies.sh
```

The model checks need the Docker Compose CLI but no daemon. Synthetic temporary
fixtures replace the private `.env`; tests never read its values or real ADC.
They cover the single-environment contract, required settings, explicit special-
character handling, loopback/network/volume defaults, readiness, script compatibility,
CLI verification/install failure propagation, repeat execution and repository
handling. A test-only copy relocates APT paths and stubs executables for deterministic
installation logic checks; no privileged host changes or network calls are made.

Five runtime cases are explicitly opt-in:

```bash
BLACKSMITH_TOOLING_DOCKER_TESTS=1 python3 -m unittest discover -s backend/tests/tooling -v
```

They require Docker, the declared images, Internet for first gcloud installation,
and a Dev Containers CLI (standalone or the existing VS Code extension's bundled
CLI with Node). Set `BLACKSMITH_DEVCONTAINER_CLI` to a CLI executable or bundled
`.js` path if needed. An unavailable CLI is reported as a skip, not success.

Runtime validation creates generated `blacksmith_issue85_<UUID>` Compose projects
with separate DB networks/volumes and random loopback host ports. It starts the
**actual single image-based devcontainer via the CLI**, rather than substituting a
Compose SDK service. Startup uses `--skip-post-create` only to preload a copied
NuGet cache when supplied, then runs the real configured lifecycle hook with
`run-user-commands`. It checks real gcloud installation and repeated preparation,
canonical developer flags/ADC selector and multiple project entries, root cache
compatibility, Release build, non-cloud .NET tests, both frontend test-host builds,
API port 5100, and DB connectivity with a delimiter/quote-containing synthetic
password. The external ADC source alone is replaced by an invalid temporary
fixture; Docker mount metadata must show the configured target and read-only mode. A separate disposable unhealthy DB verifies bounded
failure. No migration or cloud deployment is executed.

`BLACKSMITH_TOOLING_NUGET_CACHE` optionally supplies a **copy** of a package cache;
it is copied into the disposable SDK, never mounted writable. Offline snapshot
restore then uses only that cache and disables NuGet vulnerability auditing; it
never changes repository restore settings. `BLACKSMITH_TOOLING_RESULTS` optionally
retains synthetic logs/counters outside the repository. Cleanup removes only the
SDK identified by its generated workspace label and the generated Compose project/
volumes, restoring ownership of its temporary root-written snapshot first.

This validates CLI startup and lifecycle commands, not the graphical VS Code
connection, port-forward UI, HTTPS or Godot E2E. The real ADC file is never
mounted by tests; its validity, actual cloud authorization and the reconstructed
development database connection remain operator checks. Frontend test hosts are
compiled rather than executed because their normal startup applies migrations.

Run from `backend/`, with .NET 8 and restored dependencies:

```bash
dotnet restore BlacksmithBackend.sln
dotnet build BlacksmithBackend.sln --configuration Release --no-restore
dotnet test BlacksmithBackend.sln --configuration Release --no-build --no-restore
```

| Suite | Boundary and coverage |
| --- | --- |
| `Blacksmith.Application.Tests` | In-memory repository ports; services, classification and strict validation |
| `Blacksmith.IntegrationTests` | Real controllers/services/EF with in-memory SQLite; fake provider/health; Npgsql model/snapshot checks without DB connection; SDK adapter tests with injected Storage clients/project resolver |
| `Blacksmith.PostgreSql.Tests` | Real migrations, native JSONB, FKs, unique occupancy, parent/advisory locks, concurrent writes, claims and cleanup recovery; per-test disposable databases and fake provider |

PostgreSQL cases are explicitly **skipped** without `BLACKSMITH_TEST_POSTGRES`.
SQLite passing does not validate PostgreSQL migrations or concurrency semantics.
That variable must identify an **isolated test server** permitting CREATE DATABASE;
fixtures create/drop only random `blacksmith_issue7_<UUID>` databases. The supplied
administrative database is not migrated/cleared. Never point it at a development
or production server for destructive tests.

The preferred private-server helper requires PostgreSQL 16 `initdb`/`pg_ctl` and an
unprivileged OS user (initdb refuses root). From a machine with SDK/server binaries:

```bash
PG_BINDIR=/usr/lib/postgresql/16/bin bash scripts/test-postgresql.sh --no-build --no-restore
```

[`test-postgresql.sh`](scripts/test-postgresql.sh) initializes its own cluster under
`/tmp/blacksmith-pg-tests.*`, disables TCP, restricts its Unix socket, exports a
private test connection, runs the full solution in Release and stops only its own
server on exit. Logs/files remain for inspection. It ignores the application's
connection/Docker volumes. `PG_BINDIR` selects binaries; `DOTNET_COMMAND` selects
the SDK command. The SDK devcontainer does **not** install PostgreSQL server binaries
or provide an unprivileged test user automatically; use a separately prepared test
environment rather than reusing the running development database.

`DeploymentApiFactory` replaces provisioner/deleter ports in test DI; production
has no configuration switch selecting a fake provider. The frontend's separate
[fake-provider persistence/deployment harness](../frontend/src/README.md) additionally
uses a dedicated test API/database, full Godot quit/reopen and recovery checks.
This is simulated cloud behavior, not live GCP validation. No real provisioning or
deletion is required for normal tests or this documentation.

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
