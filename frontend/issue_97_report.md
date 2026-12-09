# Issue #97 — Design Browser attached component

## Scope and implementation

Work is on `issue_97`, based on `02e531fbddf2a683554215ef49c35d4f68a050c8`.
The initial worktree contained only this empty report. This change converts the
existing `DesignBrowser3D` in place to an attached `Control`; it adds no parallel
browser implementation. The existing browser scene receives only its Dart script
resource, root attachment and the corresponding `load_steps` increment. Native
hierarchy, styles, labels, geometry and hidden defaults remain intact.

`DesignEditor3D` retrieves the existing child as `DesignBrowser3D`, configures typed
callbacks, retains its single Cubit stream subscription and immediately projects
current state. Commands resolve the live Cubit when dispatched. Page requests carry
a relative step, so consecutive native presses before the next projection use the
current page. Submission checks live `canSubmit`; pending operations retain their
existing guards. The component returns the accepted live selection to native row
highlighting, preserving repeated-row clicks when an identical Cubit state produces
no stream emission.

The component owns relative node lookup, native signals, row caching, rendering,
local focus/layout and delegated input. It receives immutable state snapshots and
callbacks, with no Cubit instance, service-locator access, subscription, repository,
HTTP client or global input handler. Existing public full-path constants remain
compatible with integration and persistence/deployment fixtures.

`Isometric3DGrid` retains global input routing and modal precedence. The coordinator
retains toolbar/other-dialog coordination and external Open-button focus restoration.
Filtering, sorting, 50-row pagination, stable IDs, UTC dates, request generation
checks, list cancellation policy and atomic hydration remain in existing domain code.
Canonical loading still cannot be canceled; browsing does not write or provision.

## Ownership and native lifecycle

- Child ready initializes only scene-local controls and stays hidden until explicit
  parent configuration and projection. An unconfigured standalone scene is inert.
- Reconfiguration replaces callback fields and never duplicates signal connections.
  Static and dynamic row connection keys are retained and explicitly disconnected.
- Replaced rows disconnect before removal/`queueFree`. Unchanged entries retain row
  instances, keyboard focus and scroll position.
- Exit clears owner callbacks and projection cache. Retained native rows are left
  structurally intact during tree-exit traversal, with their callbacks disconnected;
  the first fresh projection rebuilds them after re-entry. Godot's once-only ready
  callback is not required again.
- Parent disposal marks itself disposed, detaches the child, then cancels its own
  stream subscription. Late projection calls short circuit before native access.
  Scene/component removal never closes shared runtime services or cancels I/O.

## Tooling and regression changes

The Dart-free cube preview strips only the known Speed Dial and Design Browser
attachments in its disposable scene copies, before import, adjusting `load_steps`.
It rejects any remaining Dart scene reference. Three focused Python tests cover
both exclusions, idempotence, preservation of native references/layout and rejection
of an unexpected reference (including one in an otherwise known scene).

A dedicated `--design-browser-component` native runner mode loads the production
browser scene without application DI. It checks all intent callbacks and exact
counts, silent projection, repeated-row highlighting, stable row IDs, obsolete-row
cleanup, UTC/fallback metadata, recovery, pending guards, bounded pagination,
focus/scroll, delegated input, callback replacement, three same-instance reentries,
free/recreation and late presentation calls.

The existing browser suite keeps every original assertion. Matching before/after
reference captures are added for selected-ready, failure, first-page and last-page
states at 1600 × 900, 1152 × 648 and 960 × 640. Additional completer-controlled
repository operations exercise reload while listing/loading, completion after
coordinator disposal, initial projection into the new child, live page/submit guards,
noncancelable loading and atomic workspace replacement. Existing stale-list,
cancel/reopen and retry coverage remains unchanged. Scene save/reload checks also
verify the browser attachment and hidden row-template defaults.

## Dependency and binding evidence

Versions are unchanged: Godot 4.4 (`4c311cbee`), `godot_dart 0.11.0`,
`godot_dart_build 0.9.0`; host Dart is 3.12.2 at `/usr/lib/dart/bin/dart`.
Before production attachment, a disposable minimal probe proved typed nested-child
retrieval, child-ready order, parent configuration, exactly-once callbacks, three
same-instance reentries and scene reload without DI. All four stages exited 0:
locked resolution 0.708 s, generation 116.593 s, editor import 95.896 s and runtime
71.974 s. Marker: `BLACKSMITH_ISSUE97_BINDING_PROBE_PASSED`.
No installed-binding limitation was demonstrated; no workaround or upgrade was used.

Both baseline and implementation copies resolve with
`dart pub get --offline --enforce-lockfile`, then compare all 75 locked package
versions against the actual package map. Generation uses the existing
`DART_BIN=/usr/lib/dart/bin/dart PUB_CACHE=<checkout>/frontend/.pub-cache bash scripts/dev.sh build`.
The lockfile is checked byte-for-byte afterward. Generated registration includes
exactly the existing root, Speed Dial and new browser scripts. Generated parts stay
ignored; generated sources are not edited manually. The checkout resolver, native
binaries, entrypoints, DI/bootstrap, runtime shutdown and dependency manifests are
fingerprinted: all ten final checks match. The pre-existing checkout package map
has nine version differences from the lockfile (for example, `bloc 9.2.2` versus locked
`9.2.1`). It is intentionally preserved; all validation package maps match the 75 locked
versions. Reproduction should resolve the lockfile in its own disposable environment.

## Validation results

Detailed commands, exit codes, durations, source copies, traces and captures are
outside Git at `/tmp/blacksmith-issue97-lezjh8if/`. Native processes run sequentially
with the existing 1,200-second per-process ceiling, original assertions, exception/
leak checks and network guards. All results below are fresh for this issue.

| Check | Result | Evidence |
| --- | --- | --- |
| Original browser baseline | PASS | Exit 0, 397.138 s, `BLACKSMITH_ISSUE81_BROWSER_PASSED`; all original browser assertions and no-write/cloud guards |
| Main binding generation | PASS | Exit 0, 133.953 s; three registered scripts, lock unchanged |
| Dart analyze | PASS | Exit 0, 6.935 s final run; three initial style infos corrected; `No issues found!` |
| Existing Dart tests | PASS | Exit 0, 241 tests, 21.966 s |
| Python tests | PASS | Exit 0, 24 tests (21 existing + 3 new), 5.354 s |
| Resource dependencies | PASS | Exit 0, 20 files, 0.222 s |
| Standalone browser native fixture | PASS | Exit 0, 293.361 s; `BLACKSMITH_ISSUE97_COMPONENT_PASSED`, no DI, duplicate callbacks, native errors or leaks; runtime trace has zero outgoing IP connections |
| Browser native suite | PASS | Exit 0, 501.783 s; existing browser marker + `BLACKSMITH_ISSUE97_BROWSER_LIFECYCLE_PASSED`; native keyboard, reload/list/load/disposal/live-state checks; player trace has zero outgoing IP connections |
| Application native suite | PASS | Exit 0, 1075.502 s; six processes: import, editor, two scene-save cycles, application interactions, normal and direct launches; shared BLoC/shutdown; four traced phases have zero outgoing IP connections |
| Empty workspace native suite | PASS | Exit 0, 767.982 s; `BLACKSMITH_ISSUE79_EMPTY_PASSED` + normal startup; three sizes, pending/cancel/failure/atomic restoration; traced players have zero outgoing IP connections |
| Dart-free cube preview | PASS | Exit 0, 49.268 s; native import, scene checks and real captures; both known Dart attachments excluded before import |
| Save/Open/full restart + SQL | PASS | Journey exit 0, 783.233 s; `BLACKSMITH_PERSISTENCE_RESTART_PASSED real_api=true resources=2 cloud_calls=0`; SQL exit 0, 1.081 s; isolated API stopped and database dropped |
| Matched visual comparison | PASS | All 12 before/after pairs have zero changed RGB pixels and zero mean absolute channel error |

## Native input investigation

**Initial expanded browser attempt: FAIL** (exit 1, 413.292 s), on a newly added echo-Tab
expectation. The local delegated handler ignores echoes, but Godot subsequently
performs native focus navigation. The assertion incorrectly expected no focus change.
No original assertion was removed or weakened, and production input handling was not
changed in response. A fresh pre-extraction run with the same native keyboard probes
passed (exit 0, 796.909 s), including the original full browser assertions. The
corrected new assertion checks Godot's exact next valid focus inside the modal, while the standalone check continues
to verify that local handling leaves echoed events to native controls.

The complete passing browser run supplies the final visual evidence below. The
failed-attempt captures are retained separately outside Git and are not the final evidence.

## Visual comparison

All twelve matching captures from the complete passing run are pixel-identical after
decoding to RGB: zero changed pixels and zero mean absolute channel error in every pair.
Representative final images were also inspected for readable metadata, accessible footer,
selection styling, pagination and error/retry state. Geometry and rendering are unchanged.

| State | 1600 × 900 | 1152 × 648 | 960 × 640 |
| --- | --- | --- | --- |
| Ready with selection | 0 changed pixels | 0 | 0 |
| List failure/retry | 0 | 0 | 0 |
| First page of 125 entries | 0 | 0 | 0 |
| Last page (101–125) | 0 | 0 | 0 |

Only six representative native PNGs are kept in `validation/issue_97/`:

- Selected-ready, 960 × 640: [before](validation/issue_97/ready_selected_960_before.png), [after](validation/issue_97/ready_selected_960_after.png).
- List failure, 1600 × 900: [before](validation/issue_97/failure_1600_before.png), [after](validation/issue_97/failure_1600_after.png).
- Last page, 1152 × 648: [before](validation/issue_97/last_page_1152_before.png), [after](validation/issue_97/last_page_1152_after.png).

The complete images, numeric comparison and detailed traces remain outside Git.

## Isolated API preparation

The existing API and fixture host compile successfully in the existing .NET 8
Dev Container. **Initial readiness attempt: FAIL.** The temporary orchestration assertion incorrectly
expected an empty Design collection: migration `AddDesignOwnership` intentionally
inserts the fixed Legacy design even in a new database. The API returned HTTP 200;
this was a readiness-check assumption, not an API or frontend regression. That
fixture was stopped and its uniquely named database was dropped successfully.

The corrected orchestration checks exactly that known Legacy design and zero
resources. The replacement fixture started successfully (42.852 s) on port 5197
and was stopped and cleaned after the completed journey.
Repository fixture assertions, API code, migrations and development configuration
remain unchanged. Its native journey remains sequential with all other Godot runs.

## Conditional validation and limitations

The opening callback and component lifetime change, so the complete isolated
persistence journey was run. Save exited in PID `116334`; Open ran in distinct PID
`122194`, restored both resources/configurations and passed the existing replacement
rejection checks without writes. SQL read-back verified exactly two unique resources,
two configurations, revisions 2/1 and coordinates `(x=3,y=2)` / `(x=1,y=4)`.
The fixture applied existing migrations only to its uniquely prefixed database,
used unusable cloud credentials, stopped its own API and dropped its own database.
Cleanup exited 0 with `BLACKSMITH_DESIGN_BACKEND_CLEANED`; both the initially failed
readiness fixture and the final successful fixture were cleaned. Development data
and backend configuration were not modified.

Ten trace files were reviewed: eight offline traces contain no outgoing IP
connections; Save's six and Open's four connections target only the dedicated
`172.18.0.4:5197` API. Existing exception/leak guards and all trace allowlists remain
unchanged. Editor import phases use the runner's existing tracing policy; the
native cube preview uses no Dart or HTTP bootstrap.

Deployment validation is **NOT RUN**. Deployment coordinator, API contracts,
consent, resource configuration and shared browser selection helper are unchanged.
The successful real Save/Open/restart, configuration restoration and SQL read-back
cover the common Open/rehydration path affected by this extraction. There is no
uncovered deployment integration change requiring the fake-provider deployment
journey. The complete nine-scenario native matrix is **NOT RUN**, as requested;
all mandatory targeted checks and the applicable persistence journey passed.

The pre-existing root-script UID fallback and software-driver V-Sync warnings occur
in both reference and final native runs. They do not conceal native errors: the
existing guards reject errors and leaked objects. The nine pre-existing local
package-map differences remain documented above; validation uses the lockfile.
No library upgrade, native binary change or out-of-scope workaround was needed.

Native signal assertions measure connection/callback behavior; actual pointer,
keyboard and modal blocking are also covered by browser/application interaction
suites. No required check ended in TIMEOUT or remains BLOCKED. The initial new
keyboard assertion failure and readiness-orchestration failure are documented above,
with their subsequent passing validations; they are not reported as passing first attempts.

## Commands and final scope check

From the locked, regenerated disposable frontend copy, native commands were:

```sh
python3 scripts/tests/test-godot.py --design-browser-component --trace-network --timeout 1200
python3 scripts/tests/test-godot.py --design-browser --trace-network --timeout 1200
python3 scripts/tests/test-godot.py --application --trace-network --timeout 1200
python3 scripts/tests/test-godot.py --empty-workspace --trace-network --timeout 1200
python3 scripts/preview/preview-resource-cubes.py --check --timeout 1200
python3 scripts/tests/test-godot.py --persistence http://172.18.0.4:5197 --trace-network --timeout 1200
```

Each command also received its corresponding `--output` directory under the evidence
root above. Fast checks used `dart --suppress-analytics analyze`,
`dart --suppress-analytics test --reporter expanded`,
`python3 -m unittest discover -s scripts/tests -p 'test_*.py' -v` and
`python3 scripts/check_resource_cubes.py`. Binding commands and pinned versions are
documented in the dependency section; original command vectors, exits and durations
are retained in the JSON result files outside Git.

| Files | Change |
| --- | --- |
| `src/lib/presentation/editor_3d/design_browser_3d.dart`, `scenes/isometric_3d/design_browser.tscn` | In-place attached component and scene-local presentation/lifecycle |
| `src/lib/presentation/editor_3d/design_editor_3d.dart` | Typed retrieval, callback configuration, live-state guards and detachment |
| `src/godot_dart_scripts.g.dart` | Regenerated three-script registration |
| `src/test_support/design_browser_component_checks.dart`, `design_browser_checks.dart` | Standalone native boundary and expanded integration/capture assertions |
| `scripts/tests/test-godot.py`, `check-workspace-scene-save.gd` | Dedicated component mode and browser attachment/default checks |
| `scripts/preview/preview-resource-cubes.py`, `scripts/tests/test_preview_resource_cubes.py` | Bounded Dart exclusions and three guard tests |
| This report, `validation/issue_97/` | English implementation evidence and six representative native images |

Final audit: all ten protected files match their initial fingerprints; the ten
changed code/scene files match the validation snapshot; registration contains exactly
three scripts; `git diff --check` passes; backend diff and tracked `.godot/` files are
empty. All 241 existing Dart and 21 existing Python tests remain intact (24 Python
with the three new preview checks). No frontend domain/repository, bootstrap, global
input, configuration/deployment workflow, dependency, native binary or backend
configuration changes are included.

**Readiness: ready for review/merge for issue #97, with no unresolved functional
blocker in the required scope.** No commit, push, pull-request creation or merge has
been performed. The existing Dev Container remains available; the temporary test API
and its database have been removed.
