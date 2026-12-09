# Issue #99 — Attached Resource Configuration Editor

The configuration dialog was instantiated by an ordinary Dart controller that
owned direct Cubit callbacks. It is now an attached Godot `Control` script using
the existing scene, with native presentation owned locally and commands dispatched
by `DesignEditor3D`. Save, deployment consent and recovery remain in the existing
domain/backend. No visual or workflow change is intended.

## Baseline audit

Work stays on `issue_99`, starting at
`504eaee85203513974d80df6f97a4c8dfd1a3dce` (merged PR #98). The initial worktree
contained only this empty report. Design Browser's attached script, three-script
resolver, standalone native runner and disposal contract are present.

Installed runtime: Godot 4.4 `4c311cbee`; Dart 3.12.2;
`godot_dart 0.11.0` and `godot_dart_build 0.9.0`. No upgrade is planned.
Native SHA-256: `libgodot_dart.so`
`90303149af02958ebea398fa69b5453ef6f52f244070640698367479f6191bfb`;
`libdart_dll.so`
`24f42c6ef06302572c7899f0fd55ec082a78cfcdf35f7270fe15ea252d860db0`.
Native binaries are existing local artifacts; upstream build provenance is not
independently established by these hashes.

The checkout resolver has nine pre-existing differences from the lockfile.
Validation uses disposable copies resolved with
`dart pub get --offline --enforce-lockfile`; all 75 versions match. The checkout
resolver and existing lockfile are preserved. Fresh baseline: **241 Dart tests
PASS**, **24 Python tests PASS**. Generation exited 0 (139.462 s), preserving the
lockfile; test durations were 19.883 s and 3.822 s.

The existing configuration controller dynamically inserts one scene under
`DesignLayer`, before configuring the existing Browser. Root `Control` ignores
mouse events; hidden `Shade` stops them while visible. The dialog retains its
760 × 640 maximum, 32-pixel viewport margins and original absolute test address
`DesignLayer/ConfigurationControls/Shade/Dialog`.

`Isometric3DGrid` owns global input: Resources modal first, then Design Editor,
then Workspace; its unhandled input blocks the grid while a Design modal or
request is active. Design Editor owns one Cubit stream subscription, render,
resize and delegated Escape. Palette/Inspector request a configuration draft
through the existing Cubit. Configuration commands and repository methods remain
in the domain/data layers. Cancel cannot cancel a transmitted request; uncertain
draft closure retains the existing shared recovery guard.

Five derived Cubit getters supplement `DesignState`: `checksDeployment`,
`retriesDeployment`, `deploymentEnabled`, `validDeploymentTarget` and
`deploymentReview`. Their definitions remain authoritative. The presentation must
receive these synchronously with the corresponding live state, and must reject
stale draft/command dispatch before reprojecting. Text and consent changes require
immediate reprojection to preserve rapid native input without trusting a stale
asynchronous stream snapshot.

## Component and coordinator implementation

```text
Isometric3DGrid (unchanged global input / shared runtime)
  -> DesignEditor3D (single state subscription, live guards, commands)
       -> ResourceConfigurationEditor3D : Control
            state + ConfigurationCapabilities -> native projection
            five typed intentions -> coordinator -> existing DesignCubit
```

The existing configuration class is converted in place and attached to its
existing scene root. Dynamic instantiation moves to the coordinator, preserving
the original DesignLayer path, sibling insertion order and one-instance lifetime.
The coordinator adds the native PackedScene instance, obtains its typed Dart
object through `getNodeT`, configures after child readiness, projects current state
and sizes it. Authored hierarchy, labels, theme, filters and hidden shade remain.

`ConfigurationCapabilities` is a small immutable presentation value containing the
five existing derived getters. No business predicate is moved out of the Cubit.
The component has five callbacks (text, consent, save, deploy and cancel), no Cubit
instance, DI lookup, subscription, JSON parser, repository, HTTP or grid mutation.
Native text is updated only when different; consent uses a no-signal setter;
projection has a try/finally guard. Global input stays in the existing root; Escape
is delegated, consumes pending modal input and cannot cancel a transmitted request.

Every coordinator dispatch verifies the live pending state, exact immutable draft
instance and capability signature against the projection. An obsolete interaction
reprojects without executing a different write, deployment or recovery command.
Using object identity also rejects close/reopen sessions with equal draft values.
Immediate projection after a valid intent preserves rapid text entry/consent
invalidation while the stream is asynchronous. Async operations capture the Cubit,
not Godot controls; error handling and operation ownership are unchanged.

Native connections are idempotent with retained disconnect keys. Reconfiguration
replaces callback fields. Exit/detach clears owner references and cached state,
disconnects only owned signals and hides the shade without freeing children or
touching the shared draft. Re-entry supports Godot's once-only ready callback.
Guarded render, resize and input calls are inert before readiness and after
detach/removal/free. Parent disposal detaches both components before canceling its
subscription and never closes shared services.

Generated registration now includes root, Speed Dial, Browser and configuration
editor. Generation exited 0 (244.327 s) using the existing lock; the older locked
analyzer emits an SDK-support warning, but generation succeeds. No workaround or
dependency upgrade is used. The native-only cube preview excludes the third known
attachment before import and still rejects unexpected Dart references. Four focused
Python exclusion tests cover native resources/layout, idempotence, authored source
preservation and unexpected references, including the configuration scene itself.

Fresh implementation checks: **241 Dart tests PASS** (28.614 s), **25 Python tests
PASS** (7.286 s), **tracked cube dependencies PASS** (0.258 s). Initial analysis
reported three style infos, then one remaining multiline-if info; these were fixed.
Final analysis exits 0 with **No issues found** (12.106 s).

The reference visual run passed (481.429 s): eleven synthetic domain projections
at 1600×900, 1152×648 and 960×640, 33 actual native frames, zero outgoing IP
connections. Two earlier fixture attempts failed (428.419 s and 289.890 s): the
synthetic document initially omitted the v1 envelope and then used unsupported
`europe-west1`. Only fixture data was corrected, to the existing supported
`europe-west9`, and checked directly with the repository parser before retrying.
Production was unchanged until the passing baseline completed. Failed logs remain
in `visual-before-failed-envelope` and `visual-before-failed-location` evidence.

The standalone native suite now **PASS** (exit 0, 344.155 s), including dynamic
native/typed identity, actual GUI mouse/keyboard interactions, all five intents,
silent projection, caret/selection/scroll retention, pending/hidden guards, recovery
captions, three viewport sizes, three same-instance reentries, free/recreation,
late calls and live coordinator rejection of stale drafts/modes/capabilities.
The coordinator test also proves that equal-valued close/reopen sessions are
rejected and rapid edits invalidate consent without dropping characters. The
player trace contains zero outgoing IP connections.

**Initial native component attempt: FAIL** (exit 1, 436.730 s), on a newly added
focus assertion. It measured selected text before transferring focus to Save;
Godot's default `deselect_on_focus_loss` then cleared selection. A separate native
TextEdit probe, without any component rendering, demonstrated 59 selected characters
becoming zero on focus loss (exit 0, 1.457 s; no outgoing IP connections). The new
assertions were separated: caret/selection/scroll preservation while editing, and
absence of focus stealing after transferring focus. No production behavior was
changed in response, and no pre-existing assertion was removed or weakened.
Failure logs and original hook source remain in `component-failed-focus/`.

## Final validation

All required checks are complete. These are fresh issue #99 runs, not historical
#90/#92/#94/#97 results. Native processes ran sequentially with the unchanged
1,200-second **per-process** limit; a whole multi-process command can take longer.
No required check ended in TIMEOUT or remains BLOCKED/NOT RUN.

| Native/integration check | Result | Exit | Whole command duration |
| --- | --- | --- | --- |
| Standalone component + coordinator boundaries | PASS | 0 | 344.155 s |
| Application/editor/pack/reload/lifecycle + both production launches | PASS | 0 | 1931.993 s |
| Native-only four-model cube preview | PASS | 0 | 100.724 s |
| Full ordinary persistence Save/restart/Open/reload | PASS | 0 | 999.460 s |
| Independent SQL resource/configuration read-back | PASS | 0 | 1.673 s |
| Full fake-provider Save/Deploy/restart/Open | PASS | 0 | 1187.293 s |
| Additional Browser regression and asynchronous lifecycle | PASS | 0 | 761.175 s |
| Original configuration visual baseline | PASS | 0 | 481.429 s |
| Attached configuration matched visual projections | PASS | 0 | 630.090 s |

Final analysis: **No issues found**; 241 existing Dart tests and 25 Python tests
(24 baseline + one additional focused preview test) pass. The twelve original
launcher tests remain unchanged. Tracked dependencies for all 20 cube files pass.
Original persistence/deployment assertions and shared helpers are retained; the
persistence hook only adds a targeted pending-write reload scenario.

Application markers include `BLACKSMITH_DEFAULT_APPLICATION_PASSED`,
`BLACKSMITH_NORMAL_STARTUP_PASSED` and
`BLACKSMITH_WORKSPACE_SCENE_SAVE_PASSED` with `configuration_attachment=true`.
Two pack/save/reload cycles preserve attachments, viewport/camera, hidden defaults,
theme, layout and mouse filters. The editor startup registers scripts without
runtime DI. The separate scene-save fixture uses the existing runner/bootstrap and
ownership flags; it is not represented as an additional DI-free bootstrap.

### Ordinary persistence

Save PID `87592` and Open PID `94841` differ. The complete journey restores both
resources/configurations, verifies all three denied incompatible persisted-kind
replacements with zero writes/cloud calls, then reloads and shuts down.
`BLACKSMITH_ISSUE99_PENDING_CONFIGURATION_RELOAD_PASSED` proves reload while a
committed PUT response is held: old view freed, shared pending draft/operation
retained, replacement typed view initially projected, duplicate native Save/Escape
blocked, and completion committed into the new view. Existing rejection, response
loss, Check Save, stable UUID, no-op and revision assertions also pass.

SQL read-back independently verifies exactly two resource IDs/configurations,
revisions 2/1 and coordinates `(x=3,y=2)` / `(x=1,y=4)`. Final marker:
`BLACKSMITH_PERSISTENCE_RESTART_PASSED real_api=true resources=2 cloud_calls=0`.

### Fake-provider deployment

Save/Deploy PID `103829` and Open PID `111143` differ.
Both API and fixture hosts compile with zero warnings/errors. The host explicitly
advertises `fakeProvider=true`; the runner aborts otherwise. Existing native
assertions prove save-only, explicit consent, invalidation after editing, rejection,
explicit retry, lost response, read-only Check Save and Check deployment
reconciliation. Full restart/repeated Open restores identity, configuration,
revision and durable outcome without new writes or provider actions.

Final database/provider counts: **2 resources, 2 configurations, 1 durable
operation, 3 attempts, 2 simulated creates, 1 inspection, 1 simulated bucket**.
Marker: `BLACKSMITH_DEPLOYMENT_RESTART_PASSED real_api=true fake_provider=true resources=2`.

### Isolation, traces and cleanup

Tests used owned temporary SDK/PostgreSQL containers on a dedicated internal Docker
network, no published ports, synthetic data, PostgreSQL on tmpfs and only a
read-only NuGet-cache mount in the SDK. No production credentials/ADC mounts were
used; the SDK's ADC path was deliberately unusable. The database host was the owned
test service, not the development database. Original container states are unchanged.
Sanitized inspection and cached image digests are in `fixture-isolation-verified.json`.

12 final trace files pass: offline players, scene-save and
both production launches have zero outgoing IP connections; ordinary persistence
connects only to `172.19.0.3:5199`, deployment only to `172.19.0.3:5200`. The native
focus probe also has zero connections. Editor imports retain the existing runner's
tracing policy; no claim is made that every editor import was traced. Cloud
tripwires and fake-provider/database counters supplement the network checks.

Both successful fixture hosts and the initially failed readiness host exited 0,
stopped their APIs and dropped their unique databases. The outer launchers were
awaited before label-verified SDK/PostgreSQL/network removal. Owned temporary
Godot projects/caches and backend snapshots are removed after retaining evidence.
The supplementary native focus probe's own user log was verified by its dedicated
marker and removed; its future driver uses isolated XDG directories. No cleanup
failure remains. Persistent source snapshots, logs, traces and captures remain in
the ignored repository directory `.cache/issue_99/` rather than solely `/tmp`.

**Initial readiness orchestration: FAIL**, before any native persistence journey:
the host launch marker preceded the child API's HTTP binding, so the first probe
received connection refused. That fixture was cleaned successfully. Only the
disposable driver was corrected to retry connection-refused/startup timeout within
the existing readiness deadline; unexpected HTTP errors still fail. The replacement
ordinary fixture became ready in 45.642 s; deployment in 129.979 s. No backend,
fixture source or environment configuration was changed to fix readiness.

## Visual regression evidence

All **33 matched pairs** (eleven states × three sizes) are RGB pixel-identical:
zero changed pixels and zero mean absolute channel error. They use the same Godot
4.4/llvmpipe renderer, deterministic synthetic data and actual native frames.
Still-frame focus is released to exclude a blinking caret; interactive caret,
selection, scroll and focus preservation are separately asserted natively.
This establishes equality for these captured projections, not every possible frame.

| Configuration state | 1600 × 900 | 1152 × 648 | 960 × 640 |
| --- | --- | --- | --- |
| New | 0 pixels | 0 | 0 |
| Saved/reopened projection | 0 | 0 | 0 |
| Legacy unconfigured | 0 | 0 | 0 |
| Invalid JSON / long feedback | 0 | 0 | 0 |
| Pending | 0 | 0 | 0 |
| Approved target review | 0 | 0 | 0 |
| Check Save | 0 | 0 | 0 |
| Rejected deployment | 0 | 0 | 0 |
| Explicit retry | 0 | 0 | 0 |
| Unknown deployment | 0 | 0 | 0 |
| Verified deployment | 0 | 0 | 0 |

Compact metrics: [visual-comparison.json](validation/issue_99/visual-comparison.json).
Only four representative pairs are included in Git:

- New, 960: [before](validation/issue_99/new_960_before.png), [after](validation/issue_99/new_960_after.png).
- Long validation feedback, 1152: [before](validation/issue_99/invalid_long_1152_before.png), [after](validation/issue_99/invalid_long_1152_after.png).
- Unknown deployment, 1600: [before](validation/issue_99/unknown_1600_before.png), [after](validation/issue_99/unknown_1600_after.png).
- Verified deployment, 960: [before](validation/issue_99/verified_960_before.png), [after](validation/issue_99/verified_960_after.png).

## Commands and validation selection

From `src/` in the locked disposable frontend:

```sh
/usr/lib/dart/bin/dart pub get --offline --enforce-lockfile
/usr/lib/dart/bin/dart run build_runner build --delete-conflicting-outputs
/usr/lib/dart/bin/dart --suppress-analytics analyze
/usr/lib/dart/bin/dart --suppress-analytics test --reporter expanded
```

From that disposable frontend (`OUT` is the persistent evidence directory; endpoint
values below refer exclusively to the owned fixtures used for this run):

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests -p 'test_*.py'
python3 scripts/tests/test-godot.py --resource-configuration-component --trace-network --timeout 1200 --output "$OUT/component"
python3 scripts/tests/test-godot.py --application --trace-network --timeout 1200 --output "$OUT/application"
python3 scripts/preview/preview-resource-cubes.py --check --timeout 1200 --output "$OUT/native-cubes"
python3 scripts/tests/test-godot.py --persistence http://172.19.0.3:5199 --trace-network --timeout 1200 --output "$OUT/persistence"
python3 scripts/tests/test-godot.py --deployment http://172.19.0.3:5200 --trace-network --timeout 1200 --output "$OUT/deployment"
python3 scripts/tests/test-godot.py --design-browser --trace-network --timeout 1200 --output "$OUT/design-browser"
```

Tracked asset validation runs from repository root:
`python3 frontend/scripts/check_resource_cubes.py --require-tracked`.
The existing `start-design-test-backend.py` launcher builds and runs the unchanged
hosts in the owned SDK; `--verify-resource` supplies independent SQL verification,
and `--stop` is followed by outer-launcher completion and database-deletion checks.
Exact command vectors, durations, exits and all historical failures are retained.
The visual adapter runs the old and new production implementations against the
same synthetic projections in disposable copies; it never replaces production UI.

The full nine-scenario native matrix is **NOT RUN**. Browser is rerun because it
shares the coordinator/disposal path. Separate complete Empty Workspace and
Resources Modal suites are **NOT RUN**: application startup/workspace interactions
exercise no-active-Design and modal transitions, and both real API journeys cover
Resources/Inspector/configuration transitions; persistence retains its complete
incompatible-kind modal checks. Global routing, Workspace, palette and inspector
production code are unchanged. Backend tests are **NOT RUN** because backend code
is unchanged; required API/fixture compilation and real PostgreSQL journeys pass.

## Final scope and remaining observations

| Files | Change |
| --- | --- |
| `resource_configuration_editor_3d.dart`, `resource_configuration_controls.tscn` | Existing attached component, relative lookup, capabilities, projection and lifecycle |
| `design_editor_3d.dart` | Dynamic native instantiation, typed retrieval, live guards, consistent projection and disposal |
| `godot_dart_scripts.g.dart` | Generated fourth registration; generated parts remain ignored |
| `resource_configuration_component_checks.dart`, `persistence_journey_checks.dart` | Dedicated native boundary/lifecycle assertions and pending-write reload |
| `test-godot.py`, `check-workspace-scene-save.gd` | Native component mode and configuration pack/save/reload checks |
| `preview-resource-cubes.py`, `test_preview_resource_cubes.py` | Third known exclusion and stronger fail-closed preview checks |
| This report, `validation/issue_99/` | English implementation evidence and compact matched images/metrics |

All ten protected fingerprints match baseline. The ten code/scene/tooling files
match the validated source snapshot. Scene bytes match baseline after removing only
the expected script attachment/count adjustment. Backend, domain/data, entrypoints,
DI, shutdown, lockfile, dependency manifests, binaries, production global routing
and unrelated component code are unchanged. No generated Godot cache is tracked;
`git diff --check` passes. No additional architectural extraction is included.

Known pre-existing constraints remain: the checkout resolver's nine version
differences are preserved, and the older locked analyzer warns about SDK support
during successful generation. Root-script UID fallback and software-driver V-Sync
warnings occur without native errors. Existing generic uncertain-outcome wording
mentions Check deployment even for ordinary Check Save; it is preserved under the
ticket's wording restriction rather than silently changed here.

**Ready for review for issue #99.** No unresolved functional blocker in the required
scope. No commit, push, merge, new branch or pull request was performed.
