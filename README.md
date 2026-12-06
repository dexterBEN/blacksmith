# Blacksmith

**Blacksmith** is a proof of concept for an interactive isometric cloud architecture editor built with [Godot 4](https://godotengine.org/) and [godot_dart](https://github.com/fuzzybinary/godot_dart), backed by an **ASP.NET Core 8 API** and **PostgreSQL**.

Development is **Google Cloud–first**: explicit Google Cloud Storage deployment, verification and empty-bucket deletion are implemented alongside database-only saving. AWS and Azure are **not implemented**.

Project documentation:

- [Backend architecture, API contracts, lifecycle and development](backend/README.md).
- [Frontend workflows](frontend/src/README.md) and [development scripts](frontend/scripts/README.md).

---

## 🎯 Project Context & Objectives

The main goals of this project are:

- Build an **interactive isometric grid** where resources can be placed dynamically.
- Expose a **modular cloud backend API** with separated domain, application, and infrastructure responsibilities.
- Model **designs**, **resources**, and **generic resource types** in PostgreSQL.
- Execute **real cloud operations** (currently: Google Cloud Storage bucket creation).
- Validate a **portable development workflow using devcontainers**.
- Preserve the option to support other cloud providers in the future without prematurely implementing them.

---

## 🎥 Preview (sample)

https://github.com/user-attachments/assets/6a8570f7-8b87-4de8-8a9c-fb4c8ad4aaca

---

## 🧱 Global Architecture Overview

<img width="1774" height="887" alt="image" src="https://github.com/user-attachments/assets/cd20bf5d-c839-4efb-bea7-4e1ba2198933" />


*Conceptual illustration: consult the [backend dependency and database diagrams](backend/README.md#architecture-and-project-structure) for the implemented structure. Application owns the current provisioning/deletion ports, GoogleCloud implements them, and Core retains a disabled legacy contract. The generic catalog is read-only and does not itself select a provider.*

### Current implementation

| Component | Implementation |
| --- | --- |
| Frontend | Godot 4 + Dart (`godot_dart`), canonical 3D `main.tscn` / `Isometric3DGrid`, shared `IsomapGridBloc` and `DesignCubit` |
| HTTP API | ASP.NET Core 8 (`CloudServices.Api`) |
| Application | `Blacksmith.Application` services, DTOs, and repository interfaces |
| Domain | `Blacksmith.Domain`: Designs, Resources, catalog, configuration and lifecycle records |
| Infrastructure | `Blacksmith.Infrastructure`: EF Core, Npgsql, repositories, migrations |
| Cloud integration | Application provider ports + `Providers.GoogleCloud` adapter; retained legacy Core interface |
| Database | PostgreSQL 16; pgAdmin 4 for development |
| Cloud provider | Google Cloud Storage (GCP only at present) |

The backend uses a **layered architecture with ports-and-adapters principles**.
Controllers call application services; persistence ports are implemented with EF
Core/Npgsql. Explicit cloud commands commit their durable intent before calling
Google, then record their outcome separately. Saving and opening Designs do not
provision cloud resources.

### Backend capabilities

- Create, list and update Designs; persist Resources with required Design ownership
  and unique Design/tile occupancy.
- Read the six-entry generic catalog and retain legacy Resource DTO compatibility.
- Save Cloud Storage v1 configuration through conditional aggregate writes, then
  restore canonical Resource/configuration data using the existing frontend.
- Explicitly Save & Deploy one bucket with reviewed target/consent, or reconcile
  an uncertain outcome. HTTP 200 alone is not evidence of cloud success.
- Explicitly delete one owned **empty** bucket with a durable receipt, including
  recovery when the bucket is already absent. Local Resource/Design DELETE never
  contacts Google and refuses deployment history that requires this workflow.

The [single backend reference](backend/README.md) contains every route, request
shape, ETag/precondition, policy, transaction boundary and recovery procedure.
The old `/cloud_services/create-bucket` route is retired (`410`), not a provisioning
shortcut. Backend startup does not apply database migrations.

The current API is for a trusted local operator: it has no user authentication or
per-user Design filtering. Cloud mutations are off by default and require Development
mode, approved projects and consent; no deployment token is required. The frontend's
other GCP visual representations remain local and are not deployable services.

---

## Local 3D editor

See the [frontend script guide](frontend/scripts/README.md) for `dev.sh build`,
`host-build`, `run`, `test`, `check` and `preview`, including the host/container
Dart configuration limitation.

See [backend local startup](backend/README.md#local-development-and-database-migrations)
for container context, port 5100, credential mounts and deliberate schema preparation.
The [frontend workflow](frontend/src/README.md) covers isolated native regressions.

On the Ubuntu host, open the Godot editor without a deployment token:

```bash
cd frontend
bash scripts/run_local.sh
# Optional Godot arguments are forwarded unchanged.
bash scripts/run_local.sh --verbose
```

Run this on the host, outside the backend Dev Container. The launcher requires no `backend/.env` file or deployment token. It sets the project
directory and preserves existing `LD_LIBRARY_PATH` entries. The same script can be
invoked by its path from any working directory. It performs no build or deployment; prepare
the existing Dart bindings and native libraries separately as described below.

Normal Godot project startup opens `main.tscn` with a centered
**No design open** welcome message. The full-window background and toolbar remain
visible; tiles, resource visuals and Speed Dial are hidden and tile input is blocked.
Use **New Design** or **Open** to activate a Design through the existing API flow.
Creation/loading failures and cancellation keep the welcome screen; no blank
Design is invented. Grid visibility follows `DesignState.active`, independently
of its persistence ID or resource-save status. Tiles are created lazily on first
activation; an active Design keeps the established camera framing.

With an active Design, the existing 3D scene supports selecting a tile and placing or replacing Cloud Storage,
Compute Engine, Cloud VPN and Cloud Load Balancing cubes through a native palette.
The 3D viewport and background fill the entire window. A compact, translucent
Design toolbar overlays the top edge with actions on the left and dynamic status
on the right; long status text elides and remains available in a tooltip. A compact **+** Speed Dial floats at the bottom-left. Open it to show
**Resources** and **Inspect** vertically above **×**. Resources opens a centered modal; select a tile first, choose a resource row,
then confirm with **Place Resource**. Row selection alone never places anything. Inspect shows current
tile/resource details and the existing Cloud Storage configuration entry point.
Inspect remains a floating panel. Resources dims and blocks the entire editor
behind its dialog, with a scrollable catalog, selected-tile context, Cancel and
Place Resource. Cancel, × and Escape preserve selection; clicking its backdrop
keeps it open and never reaches the grid. Neither UI changes viewport dimensions. The dial collapses when an action or
modal is opened. Transparent overlay areas keep normal grid input.
The catalog retains full service labels and tooltips. The workspace and New Design
dialog share one dark UI theme. Configuration/deployment dialogs retain their existing modal behavior.
Once a Design is active, other resource kinds stay in `IsomapGridBloc` memory
and placement makes no backend request.
Cloud Storage configuration requires an active Design, the API and PostgreSQL;
GCP credentials are not needed. Cancel and rejected saves preserve the original
grid and JSON draft. New templates use clearly labelled example identifiers;
legacy unconfigured resources open with missing required identifiers left blank.

The **New Design** action creates a persistent Design through the existing
`POST /designs` API and displays its backend ID/name for the current session.
This action requires the API and PostgreSQL. Set `BLACKSMITH_BACKEND_URL` before
launching Godot to override `http://localhost:5100`; no GCP credentials are needed.
Unsaved placements require explicit consent before they are cleared on successful
creation. Cancellation and failures preserve them. The header Save skips confirmed
configured resources and retains transitional metadata Save for older unconfigured
local snapshots. A lost configured-write response exposes **Check Save**, which
reconciles the original Resource UUID without another write. Closing the form keeps
this session guard; no durable journal is provided for a crash during an unknown write.
Use **Open** to browse the Designs returned by the backend, search by name, select
a row and restore its saved cubes. The browser shows available update dates, sorts
recent Designs first, and renders 50 rows per page. Copy ID remains available for
diagnostics; normal opening requires no identifier input. Unsaved local changes
require confirmation, and the current workspace is replaced only after a successful
canonical load. Loading, empty results and errors stay inside the browser with
Cancel, New Design or Retry as appropriate.
See [the Dart workflow](frontend/src/README.md) for the isolated persistence test.

Prepare the Dart sources and generated bindings once, with the existing compatible
Godot/Dart native libraries installed in `frontend/`. These commands explicitly
use this VM's Dart SDK at `/usr/lib/dart/bin/dart`:

```bash
cd frontend/src
export PUB_CACHE="${PUB_CACHE:-$PWD/../.pub-cache}"
/usr/lib/dart/bin/dart pub get
/usr/lib/dart/bin/dart run build_runner build --delete-conflicting-outputs
cd ../..

# First command-line run after checkout: import native Godot resources once.
# Opening the project in the Godot editor also performs this import.
godot --path frontend --editor --import

# Normal application: actual project settings and production Dart bootstrap.
godot --path frontend

# Explicitly launch the same canonical 3D application scene.
godot --path frontend res://main.tscn

# Production-bootstrap checks, clean-launch captures and optional Linux tracing.
python3 frontend/scripts/tests/test-godot.py --application --trace-network --timeout 1200 --output /tmp/blacksmith-startup
frontend/scripts/dev.sh test --empty-workspace --trace-network --timeout 1200 --output /tmp/blacksmith-empty

# Detailed 3D selection/placement checks and production startup regression.
python3 frontend/scripts/preview/run-isometric-3d.py --check --timeout 1200 --output /tmp/blacksmith-placement
python3 frontend/scripts/tests/test-godot.py --timeout 1200
```

Use Godot's **Run Project (F5)** for the 3D editor in `main.tscn`. Its Dart
presentation code lives in `src/lib/presentation/editor_3d/`; the superseded 2D
presentation has been retired. Shared domain models, BLoC/Cubit and repositories
remain the state and persistence owners.
The regression tools use temporary projects; normal application startup needs
neither a fixture nor test environment variables. `--trace-network` requires the
optional Linux `strace` tool. See [the Dart workflow](frontend/src/README.md) for
source-generation prerequisites.

The 3D window follows actual window dimensions, with a minimum size of
960 × 640, with at least 480 × 320 available for the map. The render viewport
fills the body inside the existing outer margins. Floating controls and popups
reserve no layout width or height; camera framing uses the actual render viewport
and includes maximum cube height even on an empty board, so placement does not
change the zoom. Full application restart clears in-memory placements
and active Design selection; use Open to load a previously saved Design. See
[the persistence workflow](frontend/src/README.md#explicit-multi-resource-persistence)
for save/read-back safeguards and isolated close-and-reopen checks.

---

## 🐳 Devcontainers

Blacksmith provides frontend and backend **VS Code Dev Container** configurations. The graphical Godot editor/player may run on the host; using a frontend devcontainer does not by itself mean the GUI runs inside Docker.

![Blacksmith development environments](images/blacksmith-dev-environments.png)

*Development workflow overview: the existing frontend installer prepares Dart and the extension for Godot on the host. Running the graphical editor inside a container is not established by the current setup. The backend image supplies .NET; setup installs Google Cloud CLI without authenticating.*

### Frontend Devcontainer

- Dart SDK and Godot/Dart integration tooling.
- Project setup through `.devcontainer/devcontainer.json` and `scripts/install.sh`.
- Godot Dart extension artifact setup and optional `dart pub get` / `build_runner` workflow.
- Portable development approach for Linux / Windows / WSL / VM, subject to host and GUI requirements.

**Tip:** Keep `dart pub get`, code generation (`build_runner`), and the Godot/Dart runtime artifacts aligned with the environment used to build and run the frontend.

### Backend Devcontainer

The standalone .NET 8 SDK devcontainer joins the PostgreSQL/pgAdmin Compose network
and forwards API port 5100 locally. Setup installs/verifies gcloud and restores
.NET dependencies without authenticating. The existing external ADC source file
is required to create the devcontainer; valid cloud credentials are not needed
for compilation or non-cloud application operations. Use `blacksmith` in new SDK
terminals, or `./backend/scripts/blacksmith` on the host for host commands.
Deployment settings and database/schema preparation remain developer-controlled.

Follow [backend setup and migration instructions](backend/README.md#local-development-and-database-migrations)
for exact paths, environment keys, Compose services, startup and health checks.
Use [isolated backend tests](backend/README.md#testing), never destructive migration
tests against the development database. PostgreSQL-specific tests explicitly skip
unless their separate test environment is configured.

---

## ☁️ Explicit Cloud Storage lifecycle

Ordinary Save persists intent; **Save & Deploy** additionally attempts Google
provisioning. **Check deployment** verifies the recorded target without creating
it. Empty-bucket deletion is a separate backend command with its own consent,
revision and recovery receipt. These operations are not whole-architecture
synchronization or continuous monitoring.

See [the backend lifecycle contract](backend/README.md#cloud-storage-lifecycle)
for ownership checks, ADC/IAM prerequisites, leases, retries and cleanup safeguards.
Current reproducible tests use simulated providers; no historical smoke test of the
retired endpoint establishes the behavior of the present lifecycle.

---

## 🧭 Roadmap and current limitations

- Extend persistence/deployment beyond Cloud Storage and support deliberate
  resource removal/replacement in the editor.
- Add Resource connections, which are not implemented in the current domain.
- Keep cloud operations explicit and provide a multi-user security model before
  exposing this local API as a hosted service.
- Continue with GCP while retaining boundaries for future providers.

See [verified backend limitations](backend/README.md#current-limitations) and
[frontend workflows](frontend/src/README.md) for the implemented boundaries.
