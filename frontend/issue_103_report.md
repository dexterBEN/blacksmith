# Issue #103 — Componentize Resource Palette with an attached Dart script

`ResourcesOverlay` is now a standalone PackedScene with an attached Dart Control. The component owns its native controls and local UI lifecycle; Workspace retains modal policy and Isometric3DGrid retains authoritative placement. Required validation is complete, including 48 identical before/after captures. The two approved domain-event limitations remain unchanged. Evidence retention limits and the unresolved intermittent Resources test failure are documented below.

Implementation on `issue_103`, starting at `34e4edfa2b5fcd09d71f5c81408893ae12c10255` (PR #102 included). The preliminary audit was approved before implementation. Its original report is retained as `.cache/issue_103/preliminary-audit.md` and the audit evidence remains in `.cache/resources_overlay_audit_20261213/`.

## Behavior and ownership

`ResourcesOverlay` is now `scenes/isometric_3d/resource_palette.tscn`, instantiated once at the original `WorkspaceLayer/Workspace/ResourcesOverlay` path. Its attached `ResourcePalette3D extends Control` owns all four resource rows, Place, Close, Cancel, guidance/feedback, focus traversal, local dialog geometry and scrim hit testing. It uses only relative child paths and supplied callbacks/state snapshots.

Workspace still decides which panel is visible, closes competing panels, manages the Speed Dial and restores its focus on dismissal. `Isometric3DGrid` retrieves/configures the attached child and keeps the existing shared grid subscription and authoritative business callback. The callback's active Design, modal, selection, closed-BLoC, configuration capability, acknowledgment and ten-second timeout protections are unchanged. Cloud Storage still enters the existing DesignCubit configuration flow; the palette performs no HTTP, persistence or deployment.

The pure Dart `ResourcePickerDraft`, domain events, BLoC, Cubit, repositories, application bootstrap, primary scene composition, theme and camera are unchanged. No generic component base class or new port was added.

## Lifecycle

The attachment/configuration generation revokes old owners, callbacks and subscriptions. A separate UI session generation changes on open/close; asynchronous success and failure must pass both guards before rendering or notifying the parent. The draft's existing internal generation remains unchanged. Pending is set synchronously before yielding, and a delivered-session guard prevents repeated success notifications even if a test owner leaves the palette visible.

A callback can synchronously close, detach, reconfigure or remove its own component. The component checks ownership immediately after dispatch and again after await; it never restores focus from an asynchronous completion. Exit revokes ownership and releases signals; reinserted instances require explicit configuration and do not depend on Godot calling ready a second time. Configuration/rendering before ready stages safely.

In godot_dart 0.11.0, Signal0 iterates a live Dart subscription map. Removing/rebinding subscriptions inside the currently emitted signal risks concurrent modification. The component invalidates its generation immediately, then reconciles its own connections in a microtask after emission when necessary. Disconnect closures capture Signal0 itself rather than fetching a property from a freed native button. This is local lifecycle handling, with no global input hook or event bus.

## Scene preservation

A structural comparison verifies that the extracted subtree's node names, order and native properties are byte-identical after rebasing parent paths. The only root additions are the attached Script and an explicit reference to the same inherited workspace theme, required for independent loading. Existing textures, atlas crop, three styles, local ButtonGroup, filters, z-index, margins, text and modal geometry are retained. The palette remains the final Workspace sibling. The pre-import native preview exclusion list explicitly strips this fifth known child script in its disposable copy and still rejects unknown Dart attachments.

## Accepted pre-existing limitations

These are deliberately not fixed by this structural issue:

1. `PlaceResource(kind)` carries no target coordinates. Queued selection events can change which tile the reducer sees. The root still checks the captured target before dispatch; changing the event/reducer contract is a separate issue.
2. An already-dispatched confirmation can succeed after selection invalidation in the same still-open draft. ResourcePickerDraft's existing success semantics are preserved and now explicitly tested.

Neither limitation permits an old UI completion to update a newer palette session or a detached/freed/reconfigured component. The controlled integrated native test defers acknowledgment, without changing production events or undoing an accepted business effect.

## Environment

Godot `4.4.stable.official.4c311cbee`, godot_dart `0.11.0`, godot_dart_build `0.9.0`, build_runner `2.4.13`; host Dart `3.12.2`, embedded Dart `3.8.2`, GLIBC `2.39`. Existing lockfile, compatible native libraries and developer package resolver are preserved. Validation resolves offline with `--enforce-lockfile` in disposable copies, using the existing package cache. Neither installation/upgrade script was executed.

| Protected file | SHA-256 |
| --- | --- |
| `libgodot_dart.so` | `90303149af02958ebea398fa69b5453ef6f52f244070640698367479f6191bfb` |
| `libdart_dll.so` | `24f42c6ef06302572c7899f0fd55ec082a78cfcdf35f7270fe15ea252d860db0` |
| `src/pubspec.lock` | `9df8be89ae963e2fe37179cb7cc01116e663fd30103ff79e5d3d9da2623e696a` |

Both libraries passed ldd before and after implementation. The existing resolver has 11 differences from the lockfile; it was not rewritten. Native checks use locked disposable resolvers. No backend source, devcontainer, developer database, GLIBC or package dependency was modified.

## Baseline and validation evidence

All detailed evidence is retained under the ignored repository-root `.cache/issue_103/`, outside Godot's production resource tree. Commands, exits, runtime JSON, stdout, failed attempts, network traces and original source snapshots are retained. No screenshots, package/build caches, binaries or credentials are added to the PR.

The missing deterministic visual baseline was completed before production changes: 48 full viewport PNGs, 16 states at each of 1600×900, 1152×648 and 960×640. Editor import passed in 355.723 s; the player passed in 778.459 s, with 48 captures and zero HTTP. The baseline manifest includes image dimensions, hashes and the completion timestamp.

States: no tile, eligible empty tile, Compute selected, Storage selected, Storage unavailable, persisted replacement denial, pending, typed failure, retry pending, generic failure, successful close, invalidated target, target restored while invalidated, focused/scrolled row, Cloud Storage modal handoff, configuration cancellation. The same fixture composes real components with controlled snapshots and completions; its three construction adapters differ after extraction. Actual production input/business composition is exercised separately by the native journeys.

Validation after extraction:

- Locked clean generator: six production registrations, all existing scripts retained.
- `dart analyze`: no issues.
- Full `dart test`: 245 passing (241 existing + four draft lifecycle/contract cases).
- Full Python discovery: 27 passing (26 existing + real palette extraction coverage; existing exclusion coverage expanded).
- Native-only cube preview, headless and rendered, including real screenshots.

The required integrated native, visual, persistence and deployment checks also passed. Their results, failed attempts and final cleanup evidence are recorded below.

## Failed attempts and toolchain observations

- The first offline baseline resolution omitted PUB_CACHE and failed creating active-root metadata under the read-only user cache (exit 66). It was rerun successfully with the existing validation cache. No developer resolver was changed.
- First static analysis found nine style/null-assertion warnings in new code; corrected without changing assertions.
- Incremental generation with the pinned analyzer/godot_dart_build under host Dart 3.12.2 produced Object/null metadata in generated bindings. The failed snapshot/logs are retained. A fresh locked workspace regenerates correct Control metadata and passes full analysis/tests. Generated bindings were not hand-edited and no dependency was upgraded. A second fresh generation reproduced all six per-script parts byte for byte and retained the same six registrations (`generated-reproducibility.json`, `registry-review.json`).
- Expected host V-Sync/llvmpipe messages and the pinned analyzer's SDK-version recommendation do not justify environment changes. Native exception, shader error, leaked-object and network guards remain enabled.

Native palette validation passed in 544.773 s, including the standalone component and real-root controlled race. Markers prove two ordinary placement commands, one cube after scene replacement, retained accepted business effects, no stale UI mutation, surviving shared services and Cloud Storage handoff with zero HTTP. The standalone marker includes three reinsertions, independent scenes, pending duplicate suppression, stale success/error rejection, reentrant signals, native keyboard and three bounds checks.

The first component attempt stopped at its outside-click assertion because its standalone parent omitted canvas bounds; `(1,1)` was therefore inside the default uncentered dialog. The fixture now supplies bounds just like Workspace. The assertion and production code were unchanged; the failed attempt/logs are retained. A separate Dart-free preflight established that Godot intentionally shares local resources for GEN_EDIT_STATE_MAIN editor instances. The save test consequently checks editable structure and independent groups on two normal runtime instances before saving the editable scene.

Visual extraction validation passed: all 48 complete viewport PNGs are pixel-identical and have identical file SHA-256 values across 1600×900, 1152×648 and 960×640. No masks or cropping. After-import: 453.355 s; after-player: 713.638 s. Detailed per-image evidence is in `visual-comparison.json`.

The full existing 3D placement runner passed in 773.226 s. Markers cover scene mapping/shared mesh, all 36 centers and gaps/GUI routing, reload and fallback disposal, six framing sizes with 216 tile centers, 84 rapid Speed Dial toggles and three reinsertions, four resource kinds, replacement/replay/removal/corners, freed nodes and a single shared listener. Repository/HTTP counters remain zero.

One initial original Resources modal run stopped at the second-size Speed Dial assertion (432.836 s). The failure, first-size screenshots and exact source were retained. Diagnostic copies of the original pre-extraction production code and the extracted version both passed the same assertions (273.558 s and 259.147 s). Native signal observations show the overlay opens, actions collapse and trigger disables correctly at both sizes. The initial assertion alone does not establish whether the fixture's Library click opened the overlay; its helper did not check that precondition. The initial cause remains unestablished. No speculative production correction or assertion weakening was introduced; the original uninstrumented rerun and subsequent coverage are described next.

The original uninstrumented Resources runner subsequently passed in 274.762 s, with its source byte-identical to HEAD and no production changes. The first failure remains an unresolved intermittent observation, not a proven domain defect or a claimed correction. `resources-modal-failure-review.json` records the comparison and original source hash; the Toolbar journey exercises the same Resources sequence again.

Toolbar passed in 326.583 s, including the original Resources sequence again (both native sizes) and Speed Dial regression. Application editor/import and the two-cycle scene serialization phase also passed: palette attachment/theme/path/order/independent runtime group and non-serialized configuration sibling all remain intact.

The full application runner passed in 1,320.756 s overall (individual processes retained their 1,200 s budgets). It includes editor import/open, two scene save/reload cycles, production-bootstrap interactions with one BLoC and zero HTTP, then independent normal/default and direct main.tscn launches with real captures and no fixture entrypoint.

The empty-workspace interaction phase passed at three sizes: lazy tile creation, asynchronous create/open, cancellation/failure/pending UI, clearing/reload, placement/Inspector/discard, and no startup flash; HTTP counter zero. Its additional normal-launch capture also passed.

Empty workspace passed in 719.803 s, New Design in 425.866 s and Design Browser in 456.176 s. Browser coverage includes three sizes, native Shift+Tab/echo,125-entry paging, atomic open, failure preservation, discard and stale responses, plus reload during listing/loading and completion after disposal; no HTTP writes/cloud requests.

Design Editor component passed in 438.387 s and configuration component in 353.376 s. Persistence passed in 903.533 s with distinct save/open PIDs, two resources and zero cloud calls. The persisted replacement denial covers all three incompatible kinds and preserves identity/configuration/revision/nodes without writes. Independent SQL verification passed (1.349 s); fixture stop/drop passed (0.450 s).

## Files changed

| Files | Purpose |
| --- | --- |
| `scenes/isometric_3d/resource_palette.tscn`, `workspace_controls.tscn` | Extract and instance the original overlay subtree; move its exclusive icons/styles/atlas/group while retaining Workspace toolbar resources. |
| `src/lib/presentation/editor_3d/resource_palette_3d.dart` | Attach the existing palette as a Control; own local signals, projection, geometry, focus and guarded asynchronous completion. |
| `src/lib/presentation/editor_3d/workspace_3d.dart`, `isometric_3d_grid.dart` | Delegate local UI work to the typed child while retaining parent policy, shared subscription and live business callback. |
| `src/godot_dart_scripts.g.dart` | Register the sixth production script through the pinned generator. Generated per-script parts, including the new palette part, follow the repository's existing ignored-file convention; they are generated and validated, not hand-written. |
| `src/test_support/resource_palette_component_checks.dart`, `scripts/tests/test-godot.py` | Add the native component mode and controlled real-root pending-placement lifecycle journey. |
| `src/test/resource_picker_draft_test.dart` | Preserve all seven existing draft tests and add four late-completion/public-contract cases. |
| `scripts/tests/check-workspace-scene-save.gd` | Check two save/reload cycles, palette attachment/paths/order/theme/controls and independent runtime ButtonGroups. |
| `scripts/preview/preview-resource-cubes.py`, `scripts/tests/test_preview_resource_cubes.py` | Exclude the explicitly known palette attachment before native-only import; retain fail-closed unknown-attachment coverage and verify real scene resources/hierarchy. |
| `issue_103_report.md` | Implementation, results, evidence, failed attempts, limitations and reviewer checklist. |

No existing regression assertion was removed, weakened or skipped. The existing Resources modal test remains byte-identical to the starting commit; its diagnostic variants live only in ignored disposable copies. No frontend production file outside the extraction/integration/registry scope changed.

## Executed validation results

Durations are wall-clock seconds per recorded command (native runners include their individual import/player phases). Native process budgets remained 1,200 seconds; tests were run sequentially where VM ports or fixture state were shared.

| Evidence command | Result | Seconds |
| --- | --- | ---: |
| `after-resolve` | PASS | 0.606 |
| `after-generate` | PASS | 121.929 |
| `generator-final-resolve` | PASS | 1.051 |
| `generator-final-generate` | PASS | 191.809 |
| `after-analyze` | PASS | 6.753 |
| `after-dart` | PASS | 16.524 |
| `after-python` | PASS | 5.924 |
| `after-resource-palette-component` | PASS | 544.773 |
| `after-native-cubes-headless` | PASS | 54.404 |
| `after-native-cubes` | PASS | 82.632 |
| `after-full-placement` | PASS | 773.226 |
| `after-resources-modal` | PASS | 274.762 |
| `after-toolbar` | PASS | 326.583 |
| `after-application` | PASS | 1320.756 |
| `after-empty-workspace` | PASS | 719.803 |
| `after-design` | PASS | 425.866 |
| `after-design-browser` | PASS | 456.176 |
| `after-design-editor-component` | PASS | 438.387 |
| `after-resource-configuration-component` | PASS | 353.376 |
| `persistence` | PASS | 903.533 |
| `deployment` | PASS | 649.041 |
| `persistence-sql` | PASS | 1.349 |
| `persistence-stop` | PASS | 0.450 |
| `deployment-stop` | PASS | 0.202 |
| `before-visual-import` | PASS | 355.723 |
| `before-visual-player` | PASS | 778.459 |
| `after-visual-import` | PASS | 453.355 |
| `after-visual-player` | PASS | 713.638 |

## Deterministic visual comparison

| Resolution | States compared | Changed pixels |
| --- | ---: | ---: |
| 1600 × 900 | 16 | 0 |
| 1152 × 648 | 16 | 0 |
| 960 × 640 | 16 | 0 |

All 48 complete viewport images are pixel-identical. No masks, cropping or nondeterministic regions were used. `visual-comparison.json` records dimensions, per-image pixel counts and both PNG SHA-256 values; `before-visual-manifest.json` records that baseline capture completed before production edits.

## Placement, persistence and deployment coverage

The standalone component mode exercises real native button signals with no dependency injection or HTTP: synchronous reentrancy, reconfiguration, three removal/reinsertion cycles, independent PackedScene instances, exactly-once intent delivery, duplicate pending confirmation suppression, late success/failure, detached/freed controls, keyboard focus and three dialog bounds. A separate integrated phase loads the real root, delays acknowledgments and checks that old accepted business effects remain valid while obsolete palette owners cannot mutate a newer session, invoke old callbacks or restore focus. Its final marker records two placement commands, one cube, zero stale UI mutations, surviving shared services and a Cloud Storage handoff without HTTP.

Full placement and Resources journeys retain the existing active-Design and selection guards, persisted replacement denial, same-kind identity, modal precedence, transparent-space input routing, configuration cancellation and one shared grid listener. The existing global input route remains the only global handler. Resources may still open when an active Design has no selected tile, showing guidance rather than allowing placement.

Persistence uses an isolated PostgreSQL/API fixture and distinct save/open Godot processes (`939734` and `946205`). Two configured resources are restored; incompatible replacement attempts for all three other kinds preserve resource IDs, configuration, revision and native nodes without writes. Independent SQL verification confirms both resources and their coordinates. Cloud calls remain zero.

The deployment journey passed in 649.041 seconds, using the same isolated fixture architecture with an explicitly enabled fake provider. Distinct Godot processes (`954473` and `959005`) save and reopen the Design. The final provider state is two create calls, one inspection, one bucket, two resources, two configurations, one operation and three attempts. Retry/reconciliation and saved-only behavior are checked by the existing journey. This is a simulated provider test; no real GCP deployment was performed. Both journey launchers stopped successfully and dropped their disposable databases (`persistence-cleaned.json`, `deployment-cleaned.json`).

## Network review and fixture isolation

The final review covers 20 retained network traces, including the failed initial component attempt and both persistence/deployment save-and-restart phases. There are **zero unexpected IP connections**. The two visual editor imports each connect only to their advertised Dart VM service on loopback. API journey players connect only to the owned fixture address `172.19.0.3`, on port `5199` or `5200`; other traced players have no IP connections. Exact records and allow rules are in `network-review.json` and `review_network.py`. Runs without a network trace are covered by their existing repository/HTTP counters or the native-only preview's exclusion of Dart/GDExtension; they are not represented as packet-traced runs.

The SDK and PostgreSQL containers used the dedicated internal network `blacksmith-issue103-internal`, no published ports and no development network. The SDK had only a read-only existing package-cache mount, an unusable ADC path and a connection string targeting the owned PostgreSQL fixture. PostgreSQL data used tmpfs and no named volume. Inspection before deletion confirmed these properties and the owner label `blacksmith.issue103.run=20261213` (`fixture-isolation-verified.json`). No developer credentials were mounted.

## Cleanup and environment observations

Finalization resumed after the interrupted validation session. Both owned containers were already stopped. Cleanup validated all ownership labels before making changes, removed only `blacksmith-issue103-sdk`, `blacksmith-issue103-db` and their internal network, and verified that no issue-owned container or network remained. It did not restart a container or use force removal. The identities and states of every unowned container match immediately before and after cleanup (`docker-cleaned.json`, `cleanup-unowned-containers-before.json`, `cleanup-unowned-containers-after.json`).

The original developer SDK container `pensive_wing` was running in the initial validation inventory but was already stopped at finalization; the developer PostgreSQL and pgAdmin containers were running. Consequently, `original_container_states_unchanged` in the isolation review is **false**. No cause is inferred from that observation, and the finalization did not restart or modify those services. The before/after cleanup comparison establishes only that this cleanup preserved their observed identities and states.

All 20 exact logged native project paths under `/tmp` were already absent when finalization resumed. No wildcard deletion or deletion of unrelated paths was performed. `native-cleanup.json` distinguishes this pre-existing absence from deletion by the task: 20 already absent, zero removed during finalization. Logs, command results, failed-attempt diagnostics, screenshots, image hashes and before/after/generator/diagnostic source mirrors remain under `.cache/issue_103/`.

**Retention limitation:** the vanished `/tmp` projects could not be archived retroactively. Their exact runtime directory trees and any serialized scene files that existed only there are unavailable. The two-cycle save/reload assertion log, source fixtures, scene sources and resulting screenshots remain available; the report does not claim to retain those missing temporary trees. A separate earlier native-only preflight's small accidental userdata log was archived and its exact newly created directory removed, with the parent and existing userdata left untouched (`adhoc-native-cleanup.json`).

## Evidence map and final source checks

All paths below are relative to the ignored repository-root `.cache/issue_103/`; these local artifacts are not attached to the PR automatically.

| Evidence | Contents |
| --- | --- |
| `initial.json`, `issue.json`, `preliminary-audit.md` | Starting commit/environment, original issue and approved audit. |
| `before/`, `after/`, `generator-final/` | Before and validated after source mirrors, independently regenerated bindings, logs and captures. |
| `after-incremental-failed/`, `*-attempt1.*`, `before-diagnostic/`, `after-diagnostic/` | Failed attempts and diagnostic copies, retained without overwriting successful results. |
| `scene-extraction.json`, `registry-review.json`, `generated-reproducibility.json` | Preserved hierarchy/properties, six registrations and reproducible generated parts. |
| `before-visual-manifest.json`, `visual-comparison.json` | Baseline timing, 48 image dimensions, zero changed pixels and before/after SHA-256 values. |
| `after-*.json`, matching `.log`, `persistence/`, `deployment/` | Full commands, exit codes, durations, native assertions, restart records, HTTP counters, traces and screenshots. |
| `resources-modal-failure-review.json` | Unestablished initial Resources failure, unchanged assertion/source and subsequent passing runs. |
| `network-review.json`, `fixture-isolation*.json`, `*-cleaned.json`, `native-cleanup.json` | Network review, isolation inspection, fixture shutdown/database removal and cleanup evidence. |
| `final-source-check.json`, `protected-files-current.json`, `after-environment.json` | Current source/snapshot equality, unchanged protected hashes, registry count, native linkage and environment. |
| `evidence-index.json` | SHA-256 and byte size of retained logs, results, helper sources and captures; image dimensions; hash of the final report. Large frontend mirrors are explicitly excluded from this compact index and retained separately. |

Final source verification confirms that all 12 committed implementation files match the tested after snapshot byte for byte. All protected file hashes still match, exactly six production scripts are registered, the backend diff is empty, and Git whitespace checks pass. The existing implementation commit is `5c0daeaf183d496bbb10b1d19cf4e23d8a4398c1` on `issue_103`. Finalization changes the report and ignored evidence only; it introduces no production change requiring another native matrix run. Completed checks were not rerun merely to replace their results.

The two approved domain limitations remain separate follow-up work. The unresolved initial Resources assertion is not attributed to either limitation, not established as an extraction regression, and not claimed fixed by a passing retry. The incremental generation compatibility observation and missing temporary-tree retention are also explicit limitations. No known reproducible extraction failure remains in the completed checks.

## Manual reviewer smoke checklist

- Open an active Design without a selected tile, expand Speed Dial and open Resources; verify guidance and disabled placement.
- Select a tile, choose a local kind, cancel, then reopen and confirm; verify one cube and Speed Dial focus return.
- Verify Tab/Shift+Tab, Escape, scrolling, outside clicks and resize at the three reference sizes.
- Open Resources on a saved resource; verify replacement denial and same-kind identity preservation.
- Choose Cloud Storage on an empty tile; verify configuration opens once, cancel creates nothing, and deployment still requires the existing explicit consent.

These are optional reviewer checks; they do not replace the completed automated validation. The implementation commit was already present when finalization resumed. No additional commit, push or pull-request merge was performed during finalization. No real cloud deployment was performed.
