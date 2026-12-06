# Issue #92 validation evidence

These files preserve the migration inventory, commands, outcomes and unedited native screenshots for the canonical 3D frontend migration. Consult the [implementation report](../../issue_92_report.md) for current completion status, interpretation of interrupted attempts and remaining limitations.

- `run-context.json`: baseline commit, branch, locked toolchain, renderer and final completion status.
- `before/`: fresh reference screenshots from an immutable snapshot of the pre-migration source, using the locked dependencies.
- `after/`: actual screenshots from the migrated source. Window dimensions are verified during native checks.
- `screenshots.json`: screenshot dimensions and SHA-256 hashes.
- `visual-comparison.json`: before/after comparisons for the empty workspace and active four-resource board at 1600 × 900, 1152 × 648 and 960 × 640. Pixel equality compares all channels; difference statistics describe RGB values.
- `production-startup-comparison.json`, `empty-workspace-comparison.json`: the earlier completed startup/empty comparisons.
- `dependency-consistency.json`: both disposable snapshots match the same 75 locked hosted packages; no lockfile changes.
- `mechanical-migration.json`, `migration-review.json`: authored-code preservation, retired-source inventory, preserved shared layers/assets, test-file preservation and obsolete-reference checks.
- `baseline-results.json`: completed fresh reference commands.
- `results.json`: recorded validation attempts, commands, exit codes and durations. Interrupted attempts remain in the history; use the latest completed attempt of each mode alongside the report rather than treating an interruption as a pass.
- `markers.json`: final native assertion markers from the completed current suite outputs.
- `network-connects.json`: actual IP connection trace lines from the traced native phases. Offline modes forbid IP connections; persistence/deployment allow only their exact dedicated fixture endpoint.
- `graphics-probe-interruption.json`: process-state observations from the interrupted pre-Dart native startup; this does not establish the exact driver-lock cause.
- `tested-source-consistency.json`, `final-checks.json`: tested snapshot matches the active checkout, preserved runtime/dependency files and final diff review.
- `logs/`: compact raw static/native logs; full network trace summaries are preserved separately.
- `isolation.json`, `fixture-builds.json`: owned-container mounts, internal network, image identities, SDK version and API/fixture compilation results.
- `deployment-window-*.json`: minimized native-test window observation and restoration; no source/assertion/timeout changes.
- `after/persistence/independent-sql.json`, `after/deployment/final-provider.json`: independent persisted-resource verification and injected fake-provider counters.
- `fixture-cleanup.json`, `cleanup.json`: fixture launcher exits, isolated database cleanup and owned-container/network removal checks.

The artifact JSON files record actual run paths. Full native logs, source snapshots and orchestration helpers were retained in the temporary evidence root identified in `run-context.json`; those temporary paths are not durable across host cleanup or restart. This folder preserves selected evidence without depending on the historical issue #90 temporary artifacts, which were unavailable.

Screenshots were produced by Godot and copied unchanged. They are not mockups, image-generation outputs or edited comparisons. The renderer, window framing and production assets were not changed for the migration.
