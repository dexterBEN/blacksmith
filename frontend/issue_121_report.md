# Issue #121 — Explicit placement intent and command acknowledgement

Implemented [issue #121](https://github.com/dexterBEN/blacksmith/issues/121) on the existing `issue_121` branch, starting at `5d29562d761d32724aee7bad31f26898b4499393`. The only initial untracked file was this empty report. The issue contained no image; the user confirmed that its textual requirements were sufficient.

The confirmed programmatic placement race is covered by permanent regression tests and corrected at the BLoC boundary. **Stale intent is rejected**, rather than redirected or applied to an old target. This does not claim that ordinary native Godot interaction reproduced the original bug: no native application was launched for this task.

## Implementation

### Captured target and context

`PlaceResource` now requires an explicit `GridPos target` and an opaque `context`, in addition to the resource kind. `IsomapGridState.placementContext` is an instance-local identity token:

- Changing the selection, including A → B → A, replaces the token.
- Clearing an existing selection replaces it.
- Resetting or successfully restoring a complete grid snapshot replaces it, including an otherwise identical snapshot.
- Invalid clicks and rejected restores preserve it.
- Re-selecting the same tile and resource-only updates preserve it, so valid repeated placement can remain an identity-preserving no-op.
- Independent BLoCs start with different tokens. It is not a persisted Design ID, a resource revision, or a REST/API field.

One token covers the implemented selection and grid-context boundaries; separate counters or global serialization are unnecessary. Successful New/Open already restores the grid through `DesignCubit._hydrate`, so those Design transitions revoke old placement intent without changing `DesignCubit` or its API contracts. Including the token in state equality also makes context-only replacement observable.

`ResourcePalette3D.open()` captures the token from the **same state snapshot** as the draft's target. Confirmation forwards that captured value; it does not refresh it from the live BLoC. The palette invalidates a draft if a subsequently rendered context differs, even at identical coordinates. `ResourcePickerDraft` remains pure Dart: its `observe()` method accepts a context-invalidated flag and retains its existing sticky invalidation and pending/session semantics.

### Authoritative validation and exact outcome

The synchronous placement handler validates bounds, pending deletion, current selection and token identity **before** mutation. It then preserves the existing persisted-resource restriction and local replacement rules.

Each event owns a `Completer<ResourcePlacementResult>`:

| Result | Meaning |
| --- | --- |
| `applied` | This command changed the resource map at its valid captured target. |
| `noOp` | The intent is still valid and the target already has that kind; its identity is preserved. |
| `rejected` | The command was invalid or blocked; it did not mutate the map. |

Every handled path completes its own acknowledgement, including rejection and no-op paths that emit no state. Re-delivery of the same completed command cannot apply or complete it twice.

The local root callback now awaits `command.completed.future`. It no longer infers success from unrelated state-stream events, uses a same-kind acknowledgement shortcut, or starts the old ten-second state-observation timeout. A completed placement remains successful if selection changes afterward. A rejected command cannot subsequently perform a queued mutation.

```text
Open Resources: capture target A + context C
  -> confirm: PlaceResource(kind, target: A, context: C)
  -> BLoC: validate target, current selection, context and replacement rules
  -> complete this command: applied / noOp / rejected
  -> palette: deliver UI feedback only if attachment/session is still current
```

There is no claim of cancellation on detach. Already-dispatched work can complete; the existing component generation/session checks prevent obsolete delivery to a newer session. A permanent test confirms that BLoC close drains an accepted placement and resolves its result. Existing modal precedence, global input routing and component signal ownership remain intact.

### Cloud Storage and compatibility callers

The Cloud Storage branch still opens its existing configuration draft, with captured Design/position/original-resource checks. Configuration, persistence, deployment, deletion and provider code were not changed. Legacy direct Storage placements in test fixtures remain supported as local setup operations; they do not become deployment commands.

All production, unit-test and native-support `PlaceResource` producers were adapted to the explicit contract. Fixture loops that previously enqueued selection and placement together now await the selected state before capturing the new placement context. Existing functional assertions were retained.

The native palette lifecycle fixture now holds **command acknowledgements**, rather than grid-stream notifications. It still uses the real reducer and preserves its assertions about an accepted business effect, exactly-once dispatch and ignored obsolete UI results. Additional native assertions check context forwarding and same-coordinate context invalidation. These native checks were adapted and statically inspected, **not executed**.

## Changed files

Paths below are relative to `frontend/`.

| Files | Purpose |
| --- | --- |
| `src/lib/domain/bloc/isomap_grid/isomap_grid_event.dart` | Explicit target/context and command-specific result. |
| `src/lib/domain/bloc/isomap_grid/isomap_grid_state.dart` | Opaque placement validity token and invalidation on selection/context transitions. |
| `src/lib/domain/bloc/isomap_grid/isomap_grid_bloc.dart` | Restore invalidation, authoritative validation, mutation/no-op/rejection acknowledgement. |
| `src/lib/presentation/editor_3d/isometric_3d_grid.dart` | Await the exact local command result; retain the Storage configuration branch. |
| `src/lib/presentation/editor_3d/resource_palette_3d.dart` | Capture/forward context at open; invalidate obsolete drafts. |
| `src/lib/presentation/editor_3d/resource_picker_draft.dart` | Pure Dart context-invalidation input. |
| `src/test/resource_placement_race_test.dart` | 22 permanent deterministic regression cases. |
| `src/test/isomap_grid_state_test.dart`, `src/test/resource_picker_draft_test.dart` | Three additional context/draft cases. |
| Existing grid, identity, DI, Design browser/Cubit, persistence, configuration and deletion unit tests | Mandatory event-constructor compatibility adjustments; original assertions retained. |
| Native startup, selection, placement, workspace, modal and palette-component support files | Explicit intent producers, selected-state synchronization and acknowledgement-holding fixture. |
| `src/README.md` | Document intent capture, invalidation, result and teardown semantics. |

Only six production Dart files changed. No scene, generated binding/registry, entry point, dependency, backend, database or provider file was modified. The tracked registry still registers ten production scripts; no Godot-exposed method/signature changed and no binding generation was performed.

## Regression proof and validation

Validation used disposable source copies under `/tmp/blacksmith-issue121-ljvt3h5f/`. Their package configurations retained the existing resolved cache paths and redirected only the application package to the copy. The developer's resolver and lockfile were not rewritten, and no dependency resolution/install/upgrade was run.

Before changing production code, four permanent regression scenarios were written against the old contract and executed on a frozen copy of the unchanged BLoC. **All four failed on the unwanted extra resource-map entry**, reproducing:

1. Queued selection B redirecting confirmation intended for A.
2. Selection away and back to A accepting an obsolete intent.
3. Already-same-kind A allowing an extra placement at B.
4. Restore plus same-coordinate re-selection accepting an old intent.

Those resource-map assertions remain in the corrected tests. The new suite adds exact outcome, complete-map/identity, opposite ordering, clear/reset, identical restore, no-op without emission, persisted metadata protection, local replacement, bounds, deletion pending, independent acknowledgements, duplicate event delivery, invalid restore, independent BLoCs, close and late draft-result coverage. The new tests use actual BLoC scheduling, existing fail-closed cloud/HTTP fakes, acknowledged events and event-loop sentinels. They do not delay production reducers, replace the event transformer or use arbitrary sleeps.

| Validation | Result |
| --- | --- |
| Frozen pre-fix reproductions | **4 failed as expected**, exit 1. |
| Initial relevant Dart suites | **190 passed**, exit 0. |
| Final entire Dart unit suite | **336 passed**, exit 0, including 25 new cases. |
| Python launcher/dispatcher/native-preview preparation unit checks | **30 passed**, exit 0; no Godot launch. |
| Static analysis of `lib/` | **No diagnostics**, exit 0. |
| Project-wide static analysis, initial and final copies | **The same six pre-existing errors**, exit 3; no added diagnostic. |
| `git diff --check` | Passed. |
| Existing assertion removal review | No existing `expect`, `_check` or `assert` lines removed. |
| Snapshot/source and protected-file hashes | Passed; final tested Dart sources match the working tree. |

The fake deployment/configuration/deletion suites passed without accessing the development API/database or GCP. Placement regressions assert zero calls to the registered cloud repository and zero requests through its fail-closed HTTP client. HTTP repository tests use their existing mock clients. No packet/syscall network capture was performed.

Final unit command, executed from the disposable `working` directory:

```bash
/usr/lib/dart/bin/dart --disable-dart-dev \
  --packages=/tmp/blacksmith-issue121-ljvt3h5f/working/.dart_tool/package_config.json \
  /home/dexter/Documents/isometric_map_test/blacksmith/frontend/.pub-cache/hosted/pub.dev/test-1.25.8/bin/test.dart \
  --reporter expanded --no-color --concurrency=2 test
```

Other validation commands:

```bash
# From the disposable working copy:
/usr/lib/dart/bin/dart --suppress-analytics analyze --format=machine lib
/usr/lib/dart/bin/dart --suppress-analytics analyze --format=machine
# The same full analysis was run on the frozen baseline copy.

# From the repository root:
python3 -m unittest discover -s frontend/scripts/tests -p 'test_*.py' -v
git diff --check
```

## Environment and remaining limitations

Dart SDK `3.12.2` was used. Resolved dependencies were `bloc 9.2.2`, `godot_dart 0.11.0`, `godot_dart_build 0.9.0`, `http 1.7.0` and `test 1.25.8`.

The previously reported dependency inconsistency remains: declarations specify Godot Dart `0.13.1` / builder `0.11.0`, while the lockfile/resolver retain `0.11.0` / `0.9.0`; the lockfile also specifies BLoC `9.2.1` and HTTP `1.6.0`. This task did not resolve that separate concern. Tests describe the existing resolved environment, not a fresh locked build.

Full analysis is blocked by six existing `UNDEFINED_FUNCTION` diagnostics: `main.dart` and five native support entry points call `populateScriptResolver`, while the unchanged registry defines `attachScriptResolver`. The baseline and final diagnostics match by file, diagnostic code and message, allowing for shifted line numbers in an adapted fixture. They prevent a clean full-project/native bootstrap validation and were left outside this issue's scope. Neither a shim nor an unrelated entry-point change was introduced.

Initial analysis attempts also hit the SDK's attempt to write telemetry outside the workspace. Rerunning with `--suppress-analytics` produced the results above. The original failed-attempt logs were retained.

No native Godot run, visual validation, backend fixture process, database operation, real cloud operation, dependency upgrade, install script or native-library replacement was performed. Native ordinary-user reachability therefore remains unverified, as in #120. Native component lifecycle/input assertions are retained/adapted but require later execution after resolving the independent bootstrap mismatch.

## Retained evidence and repository state

Local evidence is retained under `/tmp/blacksmith-issue121-ljvt3h5f/`:

- `baseline/`: unchanged pre-fix production sources and the four failing reproduction tests.
- `working/`: final tested source snapshot and its isolated resolver.
- `red-baseline.log`, `green-unit-01.log`, `green-unit-final.log`, `python-regressions.log`.
- Baseline/final full-analysis logs, clean `analyze-lib-final.log`, and initial telemetry-failure logs.
- `baseline.json` and `integrity.json`: resolved paths, protected hashes, snapshot comparison, matching diagnostic review and assertion-removal check.

The final Dart log ends with `00:11 +336: All tests passed!`; this runner timing excludes cold runner startup. Its SHA-256 is `9e5433500c10c7aa539ecc178090ed895025f1cca71798255a425a53c484486a`. The failing baseline log SHA-256 is `096165d36df7ad23ccd8010676d767b389684a04ee581b89e6e4167f4e4bf7e5`.

Protected original hashes confirm unchanged `pubspec.yaml`, lockfile, package resolver, both native libraries and tracked script registry. No backend changes or removed existing assertions were found. Changes remain on the existing `issue_121` branch; no commit, new branch, GitHub issue or PR was created, and nothing was merged. Temporary artifacts were intentionally retained outside the working tree; `/tmp` is not durable storage.
