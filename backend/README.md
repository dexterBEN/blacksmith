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

Environment overrides use `BlacksmithDeployment__Enabled` and indexed
`BlacksmithDeployment__ApprovedProjects__0` etc. Neither the frontend nor backend
needs `X-Blacksmith-Deployment-Token`; old fixture/helper names referring to a token
are compatibility leftovers, not authorization. Disabled/out-of-Development requests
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

### Tools and configuration ownership

The target remains .NET 8, with EF Core/Npgsql and local `dotnet-ef` **8.0.11**,
Google.Cloud.Storage.V1 **4.13.0**, OpenAPI **8.0.22** and Swashbuckle **6.6.2**.
The SDK image remains `mcr.microsoft.com/dotnet/sdk:8.0` (floating patch), PostgreSQL
`postgres:16` and pgAdmin `dpage/pgadmin4:8`. Use Docker Compose v2 supporting
`up --wait --wait-timeout` and long bind syntax `create_host_path: false`
(configuration checks were run with Compose 2.40.3).

**`backend/.env` is the only local environment file.** It already exists in this
workspace, is ignored by Git, and is never sourced as executable shell code.
Do not replace it or introduce another environment file. Edit it privately to add
missing settings, protect its permissions (0600), and do not commit it. Neither
`dotnet` nor a host shell automatically loads this file.

The inventory taken for issue #85 contained **names only**:
`BlacksmithDeployment__Enabled`, `BlacksmithDeployment__ApprovedProjects__0`, and
`BlacksmithDeployment__Token`. The token is a legacy, unused setting: the current
API does not require it. No existing private values were changed. An operator
must add the required database/application/pgAdmin settings below before creating
the new Compose/devcontainer environment. Missing or empty required settings fail
Compose validation with the variable name, without supplying fallback credentials.

| Variable in the existing `.env` | Purpose / required value |
| --- | --- |
| `POSTGRES_USER` | Required PostgreSQL role; match the role in the existing volume |
| `POSTGRES_PASSWORD` | Required private PostgreSQL password; match the existing role password |
| `POSTGRES_DB` | Required existing application database name |
| `PGADMIN_DEFAULT_EMAIL` | Required private pgAdmin login email |
| `PGADMIN_DEFAULT_PASSWORD` | Required private pgAdmin password |
| `ConnectionStrings__BlacksmithDb` | Required full Npgsql connection string; use `Host=db;Port=5432` inside the SDK container, with the matching database/role/password |
| `POSTGRES_PORT` | Optional published host port, default `5432`; container port stays 5432 |
| `PGADMIN_PORT` | Optional published host port, default `8081`; container port stays 80 |
| `POSTGRES_BIND_ADDRESS`, `PGADMIN_BIND_ADDRESS` | Optional host addresses, both default `127.0.0.1`; wider access must be deliberate |
| `COMPOSE_PROJECT_NAME` | Optional isolated project identity; **leave unset for the existing development volume** |
| `BLACKSMITH_ADC_FILE` | Cloud opt-in only: absolute path to an existing external ADC file on the Docker host |
| `BlacksmithDeployment__Enabled` | Cloud opt-in only: absent means false; local SDK configuration always forces false |
| `BlacksmithDeployment__ApprovedProjects__0` etc. | Cloud opt-in: exact approved project IDs; does not replace request consent |

Do not put placeholders into a live database configuration. Obtain the current
credentials privately. The database bootstrap variables and the full application
connection string describe the same database, but are consumed by different
processes; keep them consistent in this single private file. Use Npgsql quoting
for a password containing connection-string delimiters. For Compose `.env` syntax,
single-quote literal values containing `$`, spaces or interpolation-like text;
quotes delimit the value and are not passed into the process. Do not use shell
`source`, `eval` or command substitution to load secrets.

The propagation rules are deliberate:

1. Compose reads `backend/.env` for `${...}` interpolation; exported host variables
   take precedence for interpolated settings. This alone exports nothing to the API.
2. `db` and `pgadmin` receive only their explicit `environment` settings. The `sdk`
   service explicitly loads `.env` with **`env_file`**, then its `environment` map
   overrides the connection setting, API binding/environment and cloud flags.
   Other file entries, including indexed project IDs, reach the SDK through
   `env_file`; arbitrary host exports are not automatically copied into it.
3. ASP.NET Core reads the SDK process environment. The `__` delimiter maps
   `ConnectionStrings__BlacksmithDb` to `ConnectionStrings:BlacksmithDb`, overriding
   appsettings. No application dotenv loader or C# behavior was added.
4. Default SDK settings are `ASPNETCORE_ENVIRONMENT=Development`,
   `ASPNETCORE_URLS=http://0.0.0.0:5100`, `BlacksmithDeployment__Enabled=false`, and
   an empty ADC selector. The cloud override changes the selector and reads the
   enablement flag explicitly; it defaults to false if not set.

Use `docker compose config --quiet` to validate your private configuration.
**Do not print `docker compose config`, `docker inspect` environment arrays, or
`env` output with real settings.** Dev Containers diagnostic logs can also contain
resolved Compose settings; keep them private and sanitize before sharing.
See Docker's [environment precedence documentation](https://docs.docker.com/compose/how-tos/environment-variables/envvars-precedence/).

### Existing data and the operator-controlled transition

The Compose project now declares `name: backend`, retaining the historical Docker
volume **`backend_blacksmith_pgdata`** and network **`backend_default`**. The volume
key remains `blacksmith_pgdata`; no external volume renaming, copy, cleanup, role
change or migration is performed. Fixed container names are removed: address the
services as `db`, `pgadmin` and `sdk`, and use `docker compose ps -q SERVICE` to
obtain IDs. No caller in the frontend fixture depends on a fixed container name.

Before applying this configuration to an existing installation:

1. Privately add the required values to the existing `.env`, matching the database
   credentials and name already stored in the volume. Environment changes only
   initialize an **empty** PostgreSQL data directory; they do not rotate a password,
   rename a role/database, or update an existing pgAdmin installation's login.
2. Check the existing volume/network names using Docker metadata. If they differ
   from `backend_blacksmith_pgdata` / `backend_default`, stop and plan an explicit
   transition; do not start another project and assume it contains your data.
3. Schedule service replacement explicitly. Removing `container_name`, narrowing
   published ports and changing the devcontainer configuration requires container
   recreation. Coordinate any API/UI interruption and any pgAdmin settings you want
   to retain; the old standalone SDK container is not adopted automatically.
4. Reuse the **same** project and named volume when you authorize that recreation.
   Do not run volume deletion commands. Do not change `COMPOSE_PROJECT_NAME` or use
   `-p` on the existing installation: a different project creates a different volume.
   Separate projects are appropriate only for intentionally separate test data.

Previously tracked development credentials remain in Git history. Treat them as
exposed and arrange a separate, operator-controlled rotation, updating the database
role and private connection settings together. No credentials or Git history are
rewritten by this configuration change. Existing services are not stopped or
recreated as part of issue validation.

### Start locally without Google Cloud

Complete the transition review above first. On the host, from the repository root:

```bash
cd backend
docker compose config --quiet
docker compose up -d --wait --wait-timeout 60 db pgadmin
docker compose ps
```

PostgreSQL has a `pg_isready` healthcheck (2-second interval, 3-second timeout,
20 retries, 5-second start period). `pgadmin` and `sdk` require `service_healthy`;
startup order is not used as a readiness signal. The CLI wait has a **60-second
bound** and exits nonzero if readiness fails. A failed wait does not automatically
stop the containers. Inspect the selected project's status/logs privately before
retrying; a ready PostgreSQL server does not prove the application's password is
valid or its schema is current.

Open **backend/** in VS Code and select the default
[local Dev Container configuration](.devcontainer/devcontainer.json). It uses the
same Compose file, project and service network, with workspace `/workspaces/backend`.
The `sdk` service is behind the `devcontainer` profile, so ordinary Compose startup
does not launch an SDK/API container. Dev Containers starts its selected `sdk`
service and dependencies; it does **not** start the API process. Closing the editor
uses `shutdownAction: none`, preserving services for other terminals.

The post-create command now runs only the deterministic .NET preparation:

```bash
bash scripts/install_dependencies.sh
```

This runs `dotnet tool restore`, then `dotnet restore BlacksmithBackend.sln`, from
the backend directory, regardless of the caller's working directory. Errors stop
setup with a nonzero status. It does not install OS packages or gcloud, require
ADC, or apply migrations. `--help` needs no SDK/cloud/DB. Run it again after changes
to project dependencies or the tool manifest. In the container terminal:

```bash
cd /workspaces/backend
dotnet build BlacksmithBackend.sln --configuration Release --no-restore
dotnet run --project src/CloudServices.Api --urls http://0.0.0.0:5100
```

Restore/build/non-cloud tests can also run with a host SDK, without any database
or cloud credentials. If using a one-off SDK service for those operations,
`docker compose run --rm --no-deps sdk bash scripts/install_dependencies.sh`
skips DB startup (Compose still needs the required private configuration).
The SDK remains root, keeping `/root/.nuget/packages` compatible with the frontend
snapshot launcher; run restore to populate that cache in a new SDK container.
No gcloud installation or ADC mount exists in the default configuration.

PostgreSQL and pgAdmin publish only on host loopback by default. Custom host ports
use `POSTGRES_PORT` / `PGADMIN_PORT`; container clients still use `db:5432`.
Setting a bind address such as `0.0.0.0` deliberately widens access and requires
an operator's network/security decision; this trusted local API has no authentication.

The API listens on `0.0.0.0:5100` **inside the container** for forwarding/container
access, and has no Docker-published host port. Dev Containers forwards 5100 locally
(`remote.localPortHost=localhost`, requested local port 5100); verify the Ports panel
keeps the forward private/loopback, especially on remote Docker/SSH hosts. Container
binding and host exposure are different boundaries. HTTP launch settings use
`http://localhost:5100`, including IIS Express; HTTPS keeps
`https://localhost:7147` plus HTTP 5100 (IIS Express SSL port 44342 is retained).
`--urls` explicitly overrides those profiles; `--no-launch-profile` lets the process
use its `ASPNETCORE_URLS`. Explicit test-harness port overrides remain supported.

From the host with 5100 forwarded:

```bash
curl --fail http://localhost:5100/cloud_services/ping
curl --fail http://localhost:5100/db/ping
```

The first is a read-only reachability check without a DB/cloud call; it is also the
request in `src/CloudServices.Api/CloudServices.Api.http`. The second tests database
connectivity/time, **not migrations**. Local Design/resource operations require
PostgreSQL and a deliberately prepared schema. Startup never applies migrations.
Frontend `BLACKSMITH_BACKEND_URL` still defaults to `http://localhost:5100`; set it
explicitly for another forwarded URL. Other containers must route to the API
container, rather than their own localhost.

For **direct host API execution**, `.env` interpolation does not export application
settings into the host shell. Supply `ConnectionStrings__BlacksmithDb` privately
from the same file, adapting the connection to `Host=127.0.0.1` and the published
`POSTGRES_PORT`. One interactive Bash option avoids values in shell history/output:

```bash
read -r -s -p 'Local host DB connection (from private configuration): ' ConnectionStrings__BlacksmithDb
export ConnectionStrings__BlacksmithDb
export BlacksmithDeployment__Enabled=false
dotnet run --project src/CloudServices.Api --urls http://127.0.0.1:5100
unset ConnectionStrings__BlacksmithDb
```

Do not expect the host's connection string to use the container-only hostname `db`.
Running a DLL/`--no-launch-profile` also requires selecting the desired ASP.NET
Core environment explicitly. Swagger is Development-only. `UseHttpsRedirection`
may warn about an unspecified HTTPS port for HTTP-only local use; explicit TLS
configuration remains necessary for access beyond trusted local development.

### Optional cloud-enabled development

The SDK adapter still resolves credentials lazily. Metadata CRUD, dependency
restore, builds and non-cloud tests do not need ADC or gcloud. The Google Cloud
CLI is **optional** and no longer installed by post-create; if you need it, install
it deliberately on your chosen host/container using the official
[Google Cloud CLI instructions](https://cloud.google.com/sdk/docs/install).
Installing the CLI does not enable deployment or authorize the API.

To use real cloud operations deliberately:

1. Obtain an appropriate external ADC/service-account file through your existing
   private process. Protect the host file/directory (0600/0700); do not copy it into
   the repository, fabricate credentials, or commit it.
2. Add `BLACKSMITH_ADC_FILE` with its absolute Docker-host path to the **existing**
   `.env`. Review existing `BlacksmithDeployment__Enabled` and indexed approved
   project settings before using the cloud configuration; old private enablement
   values are honored only by this opt-in configuration.
3. Select [.devcontainer/cloud/devcontainer.json](.devcontainer/cloud/devcontainer.json)
   in Dev Containers (CLI equivalent, if installed: `devcontainer up
   --workspace-folder . --config .devcontainer/cloud/devcontainer.json`). It loads
   the base Compose file plus [.devcontainer/docker-compose.cloud.yml](.devcontainer/docker-compose.cloud.yml).
   Validate that combination privately with `docker compose -f docker-compose.yml
   -f .devcontainer/docker-compose.cloud.yml config --quiet` before an authorized
   container recreation. Switching configurations can replace the SDK service;
   coordinate this explicitly rather than disturbing a running API.
4. The override mounts the existing external file read-only at
   `/run/secrets/blacksmith/gcp-service-account.json` and sets the ADC selector.
   Missing source configuration fails; missing files are not created as directories.
   The override defaults deployment to false, and **never sets it to true itself**.

Actual mutation still requires Development, explicit enablement, exact project
allowlist membership and per-request mutation consent. Tokens remain unnecessary.
No real cloud operations are part of setup or normal validation.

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

Configuration/setup regression checks use Python's standard library. From the
repository root:

```bash
python3 -m unittest discover -s backend/tests/tooling -v
bash -n backend/scripts/install_dependencies.sh
```

The model checks need the Docker Compose CLI, not a running daemon. They copy the
tracked configuration to a temporary directory and write **synthetic** `.env`
fixtures there; they never load the private `backend/.env`. They check required
settings, literal-value interpolation, loopback defaults and overrides, volume/
network identity, readiness, cloud opt-in and setup failure propagation. Five
runtime cases are skipped unless explicitly enabled:

```bash
BLACKSMITH_TOOLING_DOCKER_TESTS=1 python3 -m unittest discover -s backend/tests/tooling -v
```

Those cases need Docker access and the declared images. They create generated
`blacksmith_issue85_<UUID>` projects, separate networks/volumes, synthetic private
settings and random host ports. Cleanup deletes **only those test projects and
their volumes**. They exercise actual process environment propagation, cloud mount
metadata with an invalid dummy file, missing-file rejection, bounded unhealthy DB
failure, restore/build/non-cloud suites and the existing API/DB ping endpoints.
No EF migration is applied. `BLACKSMITH_TOOLING_NUGET_CACHE` can point to a copy of
a package cache for offline restore; it is copied into the disposable SDK rather
than mounted writable. With that option, the temporary snapshot uses only the
cache package source and disables NuGet vulnerability auditing; it does not change
repository restore settings. `BLACKSMITH_TOOLING_RESULTS` optionally retains logs
and TRX counters at a chosen external path. Never supply an ADC or a live DB
connection for these checks. Full editor forwarding and Godot E2E remain separate
manual/integration checks; static configuration tests do not establish those.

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
