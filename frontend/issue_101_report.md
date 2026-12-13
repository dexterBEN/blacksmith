# Issue #101 — Scene-owned Design Editor

The Design Editor previously existed as a manually constructed Dart coordinator
that also looked up and controlled widgets in the separate Workspace scene. It
is now attached to the existing `DesignControls` root. An explicit toolbar port
keeps native header widgets in the Workspace, while the editor routes intentions
to the shared DesignCubit and coordinates the existing browser/configuration UI.

Implementation and required validation are complete on `issue_101`. All final
checks passed, including the native component, integrated API journeys and all
54 deterministic before/after visual comparisons.

## Baseline and environment

- Branch: `issue_101`; starting HEAD:
  `d5b3feecee7da93913bb17c19d292c446ee344a4` (merged PR #100).
- Initial working tree: only the user-created, empty, untracked
  `frontend/issue_101_report.md`. Existing application files were unchanged.
- The authoritative local sources had four registered scripts and the #99 live
  configuration draft/capability guards. Full initial hashes and dependency
  resolution are recorded in `.cache/issue_101/initial.json`.
  `baseline-source-hashes.json` verifies the inspected frozen source files against
  the exact starting commit, including both child scripts and native runners.
- Godot `4.4.stable.official.4c311cbee`; host Dart SDK `3.12.2`; GLIBC `2.39`.
  The unchanged native pair reports embedded Dart VM `3.8.2`.
  Locked dependencies: `godot_dart 0.11.0`, `godot_dart_build 0.9.0`,
  `build_runner 2.4.13`. No dependency, OS, container or native artifact upgrade.
- Both native libraries passed `ldd` with the frontend directory in
  `LD_LIBRARY_PATH`; no unresolved library or GLIBC version was reported. The
  same native pair is used throughout validation:

| Library | SHA-256 |
| --- | --- |
| `libgodot_dart.so` | `90303149af02958ebea398fa69b5453ef6f52f244070640698367479f6191bfb` |
| `libdart_dll.so` | `24f42c6ef06302572c7899f0fd55ec082a78cfcdf35f7270fe15ea252d860db0` |

The checkout's generated package resolver used 11 versions different from the
lockfile. Validation therefore resolves dependencies in disposable copies with
`dart pub get --offline --enforce-lockfile`. All resolved versions there match
the existing lockfile, whose SHA-256 is
`9df8be89ae963e2fe37179cb7cc01116e663fd30103ff79e5d3d9da2623e696a`.
The original resolver and lockfile are preserved.

## Ownership and implementation

Before:

```text
Isometric3DGrid
  + constructs plain DesignEditor3D
      + owns Cubit subscription and New dialog signals
      + reaches into Workspace header widgets
      + creates ConfigurationControls sibling
      + configures attached Browser and Configuration Editor
  + constructs Workspace3D
```

After:

```text
Isometric3DGrid — composition, global input, resize, scene shutdown
  + creates/reuses one ConfigurationControls under DesignLayer
  + constructs Workspace3D / WorkspaceDesignToolbar
  + retrieves attached DesignEditor3D and injects dependencies
      + one guarded scene subscription to the shared DesignCubit
      + local New dialog controls and native connections
      + typed toolbar intentions / presentation / focus requests
      + attached DesignBrowser3D child
      + injected ResourceConfigurationEditor3D sibling

DesignLayer
  + DesignControls (attached DesignEditor3D)
  |   + Shade/Dialog
  |   + DesignBrowser (existing attached script)
  + ConfigurationControls (existing attached script, root-owned sibling)
```

- `design_controls.tscn` attaches the existing `design_editor_3d.dart` file to
  its root Control. Existing node names, anchors, theme, filters, order and
  integration-test addresses are retained.
- `DesignEditor3D` uses the established 0.11 constructors, generated type
  information and lifecycle callbacks. Ready initializes only local controls;
  it does not access DI or create a Cubit. Explicit configuration also supports
  a nullable Cubit and missing toolbar/sibling in standalone previews.
- `design_toolbar.dart` defines a small immutable projection, typed intentions
  and a presentation port. `WorkspaceDesignToolbar`, a plain Dart adapter in
  `workspace_3d.dart`, owns header lookup, signal keys, default tooltip and focus.
  It has no Cubit, repository or DI access. Binding release is owner-specific.
- Workspace initialization now precedes editor configuration, so the first
  state publication cannot observe a partially initialized Workspace. Grid,
  palette and shared dependencies are established before that publication.
- The composition root owns the configuration sibling's physical lifetime.
  Editor reconfiguration never instantiates another sibling. Detaching/removing
  only DesignControls clears and hides the sibling for explicit reuse by the
  replacement editor; the root frees it with DesignLayer.
- Configure/detach/exit invalidate prior generations, cancel the old scene
  subscription, disconnect stable native signal keys, release the toolbar,
  detach browser/configuration callbacks and clear external references. Reentry
  does not restore an old owner and does not depend on another ready callback.
- Configuration received before tree entry is staged until both scenes are
  ready. Activation after the sibling's ready signal is deferred to a microtask,
  avoiding modification of 0.11's signal subscriptions during synchronous
  iteration. This uses the installed API without an upgrade or replacement API.
- Shared Cubit, grid, active Design, drafts, pending requests and recovery state
  remain owned by existing runtime/DI code. Scene cleanup never closes or resets
  them and never cancels a transmitted request.
- New/Open/Save/Copy dispatch checks current state, including modal, pending and
  closed-Cubit conditions. Copy reads the current active ID. Save and Check Save
  retain their existing Cubit command. Rendering is guarded against native
  feedback; text/discard projection emits no business intention.
- Existing browser selection/page/focus contracts and #99 configuration draft
  identity, live capabilities and synchronous text/consent projection remain in
  the coordinator. No child public contract changed.
- Global Resources → Design Browser/configuration → unblocked Workspace input
  ordering remains at Isometric3DGrid. No independent global input handler was
  introduced. Its blocking guards read the authoritative shared modal/pending
  state, so detaching the editor cannot release input during a live request.
  The persistence journey now probes another visible tile with native input
  after double detach and before reload. New Design retains its existing Escape
  behavior.
- The resolver contains exactly five registrations. `main.dart`, production
  bootstrap, DI, shutdown code, shared domain/data and backend are unchanged.

## Native fixtures and serialization

- New `--design-editor-component` runner mode and
  `design_editor_component_checks.dart` exercise real attached controls with a
  real Cubit and isolated repositories, without DI/HTTP. Assertions cover silent
  projection, native intentions, current Copy ID, Check Save, invalid/pending
  guards, one subscription, repeat configuration/detach, three reinsertions,
  stale bindings/emissions, Cubit rebinding, delayed creation across free/reload,
  toolbar focus, closed-Cubit guards and three resize sizes. The final fixture
  also verifies pre-entry configuration with the sibling entering last, no early
  publication, and exactly one activation. Clipboard contents are restored after
  the fixture.
- Existing #99 coordinator tests now retrieve the attached editor and inject
  the sibling/toolbar; their dispatch and lifecycle assertions remain intact.
- The Dart-free cube preview removes the known DesignControls attachment in its
  disposable copy before import. Previous exclusions and the unexpected-Dart
  fail-fast scan remain. Python coverage verifies the real scene's theme,
  browser and dialog survive exclusion and that the source is untouched.
- The editor scene-save check now packs/reloads DesignControls twice, verifies
  both editor/browser attachments and hierarchy, and ensures the runtime
  configuration sibling is not accidentally serialized into main.tscn.
  This native serialization check has passed.

## Validation results

Evidence is ignored under `.cache/issue_101/`; large binary artifacts are not
added to the PR. Every orchestration result has command, cwd, exit status and
elapsed time in its companion JSON file. Godot budgets are 1,200 seconds **per
process**, with native suites executed sequentially because of fixed VM ports.

| Check | Current result |
| --- | --- |
| Locked baseline generation and static analysis | PASS |
| Baseline full Dart / Python tests | PASS: 241 / 25 |
| Fresh baseline empty-workspace/create/open/reload and production startup | PASS; 1,535.457 seconds total across three processes; zero HTTP/IP connections |
| Baseline deterministic visual fixture | PASS: 54 captures, 18 states × 3 sizes; HTTP=0 |
| Updated generation and static analysis | PASS; five valid script registrations |
| Updated full Dart / Python tests | PASS: 241 / 26 |
| New native Design Editor component | PASS final run; 388.119 seconds; staged sibling readiness, native intentions, one listener, three reinsertions, stale callbacks, pending reload, closed Cubit, clipboard restoration, three sizes; HTTP=0 |
| Existing configuration component | PASS; 359.991 seconds; original #99 assertions preserved |
| Application startup/editor/serialization/interactions/reload/shutdown/default/direct launches | PASS; 1,639.049 seconds total; one BLoC, four kinds, repository/HTTP calls=0 in interaction fixture |
| Empty workspace / creation/open/lifecycle/normal launch | PASS; 678.914 seconds; no inactive flash and HTTP=0 |
| New Design native UI | PASS; 551.877 seconds; validation/cancel/duplicate guard/discard-after-success/reload; cloud calls=0 |
| Design Browser | PASS; 597.972 seconds; search/pagination/retry/open/failure preservation and lifecycle guards |
| Persistence journey | PASS; 773.851 seconds; two resources restored across process restart, SQL identity/configuration checks, #99 pending reload and native input blocking after editor detach |
| Fake-provider deployment journey | PASS; 500.333 seconds; consent, save-only, deployment/retry/reconciliation and restart; provider creates=2, inspections=1, buckets=1 |
| Workspace / Resources / Speed Dial | PASS; 300.645 seconds; native input priority, focus, transparent spaces, 84 rapid toggles, callbacks once, same-instance reentry |
| Dart-free native cube preview | PASS headless (24.971 seconds) and rendered (60.010 seconds) |
| Before/after pixel comparison | PASS: all 54 whole frames have identical pixels (18 states × 1600×900, 1152×648, 960×640) |
| Scope and protected hashes | PASS; 76 source hashes match validated copy; main/DI/shutdown/lock/package configuration/native pair/backend unchanged; `.godot` ignored |
| Network and isolated API cleanup | PASS; 19 network traces, zero unexpected IP connections; both test databases dropped and APIs stopped; owned SDK/PostgreSQL containers, internal network and 15 temporary directories removed |
| Final native loader and formatting | PASS; both unchanged libraries resolve with `ldd`; all seven touched Dart sources formatted without changes; `git diff --check` passes |

Representative commands (repository root, with the disposable source copy where
applicable):

```bash
cd .cache/issue_101/after/frontend/src
export PUB_CACHE=/home/dexter/Documents/isometric_map_test/blacksmith/frontend/.pub-cache
/usr/lib/dart/bin/dart pub get --offline --enforce-lockfile
/usr/lib/dart/bin/dart run build_runner build --delete-conflicting-outputs
/usr/lib/dart/bin/dart analyze
/usr/lib/dart/bin/dart test --reporter expanded
cd ..
python3 -m unittest discover -s scripts/tests -p 'test_*.py'
python3 scripts/tests/test-godot.py --design-editor-component --trace-network \
  --timeout 1200 --output /path/to/owned-evidence
```

Other native commands executed from the disposable frontend (each with
`--timeout 1200` and an issue-owned `--output` directory):

```bash
python3 scripts/tests/test-godot.py --resource-configuration-component --trace-network
python3 scripts/tests/test-godot.py --application --trace-network
python3 scripts/tests/test-godot.py --empty-workspace --trace-network
python3 scripts/tests/test-godot.py --design --trace-network
python3 scripts/tests/test-godot.py --design-browser --trace-network
python3 scripts/preview/run-isometric-3d.py --toolbar-overlay --check
python3 scripts/preview/preview-resource-cubes.py --headless
python3 scripts/preview/preview-resource-cubes.py --check
python3 scripts/tests/test-godot.py --persistence http://172.19.0.3:5199 --trace-network
python3 scripts/tests/test-godot.py --deployment http://172.19.0.3:5200 --trace-network
```

The API URLs above belonged exclusively to the disposable internal-network SDK
container, not the development API. The existing
`scripts/fixtures/start-design-test-backend.py` launcher ran against
`blacksmith-issue101-sdk` on ports 5199/5200, with `--deployment` for the latter.
Both launcher processes exited 0 after explicit stop and database cleanup. All
successful validation commands in the table exited 0; exact expanded commands,
cwd, durations and output paths are retained in `manifest.json` and the individual
result JSON files.

Evidence index (ignored repository-root `.cache/issue_101/`): `manifest.json`
records commands, source hashes and capture paths; `native-markers.json` indexes
pass markers; `visual-comparison.json` records every matched frame and hash;
`network-audit.json`, `final-native-loader.json`, and `temporary-cleanup.json`
record the final environment checks and cleanup. Captures remain under
`before/visual/` and `after/visual/`. Temporary projects were removed only after
their logs and captures were retained in this evidence directory.

## Request counts and isolation

- Persistence save phase: two Design POSTs, one explicit legacy-resource fixture
  POST, five configuration PUTs (one expected validation rejection, two creates,
  two updates), and 31 GETs. Restart/open: six GETs and zero writes. The held-write
  duplicate guard and detached-editor native click added no writes. Two resource
  IDs, coordinates, configurations and revisions survived restart; a separate
  SQL check confirmed both stored identities and configuration rows.
- Fake deployment save phase: one Design POST, one save-only resource PUT, one
  deployment PUT, one retry POST, one reconciliation POST and 23 GETs.
  Restart/open: six GETs and zero writes. Final provider counters were two create
  attempts, one inspection and one fake bucket; database counters were two
  resources, two configurations, one operation and three attempts. Restart did
  not increase provider counters.
- No real cloud request occurred. Test SDK/PostgreSQL containers used an internal
  network, no published ports, PostgreSQL tmpfs, no credential mounts and an
  unusable ADC path. The development database and original containers were not
  modified. Cleanup is recorded in `persistence-cleaned.json`,
  `deployment-cleaned.json` and `docker-cleaned.json`.

## Touched files

- Production: `design_controls.tscn`, `design_editor_3d.dart`, the new
  `design_toolbar.dart`, `workspace_3d.dart`, `isometric_3d_grid.dart`, and the
  regenerated `godot_dart_scripts.g.dart` resolver. Generated script parts were
  produced with the pinned generator and remain ignored under existing rules.
- Targeted validation: the new native component fixture, the existing
  configuration/persistence fixtures, native runner, cube-preview exclusion and
  its Python coverage, and the scene-save check. Existing assertions were
  preserved; the full Python suite increased from 25 to 26 tests.

## Observations and limitations

- Baseline native logs include the existing unsupported V-Sync warning and an
  invalid main-script UID resolved through its text path in disposable imports.
  These are recorded separately from product failures and are not suppressed.
- The first supplemental visual fixture mistakenly reloaded its own fixture
  main scene. It failed on a missing dialog path. The corrected fixture keeps
  the production scene under a separate path; it then passed all 54 captures.
  Failed logs are retained as `before-visual-failed-fixture.*`.
- Incremental regeneration after resynchronizing the validation mirror emitted
  invalid native metadata (`Object` / `null.nativeTypeName`). The analysis also
  identified a `hasNode` call requiring NodePath. After correcting that call and
  performing a clean locked generation, native parent metadata is correctly
  `Control` / `Node3D` and full analysis passes. No generated metadata was fixed
  by hand and no dependency/artifact upgrade was used. Failure logs are retained.
  An independent final clean generation reproduced all five script parts
  byte-for-byte; see `generated-reproducibility.json`.
- Persistence/deployment tests use an owned SDK and PostgreSQL on an internal
  network, tmpfs database storage, no published ports, no development database
  access and no credential mounts. The sole SDK mount is a read-only copied
  NuGet cache. A fake provider is mandatory; no real GCP operation is permitted.
- Validation is specific to the existing Linux/Godot 4.4/OpenGL compatibility
  environment and pinned native pair. It does not establish compatibility with
  newer upstream binaries, other operating systems, or real GCP deployment.
  Network tracing covers the native runtime phases that expose the option;
  ordinary import phases are not all traced.
- No commit, push or merge has been performed.
