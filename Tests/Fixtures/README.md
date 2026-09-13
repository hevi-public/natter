# Test fixtures

Fixtures live **with the test target that reads them** for now:
`Tests/<Target>Tests/Fixtures/`, declared on that target with
`resources: [.copy("Fixtures")]` and read through `Bundle.module` (passed to
`NatterTestSupport.Fixtures`). SwiftPM cannot declare one target's resource
directory from another, so a shared `Tests/Fixtures/` tree would be
unreachable from the tests that need it.

Today:

- `Tests/NatterApprovalsTests/Fixtures/narration-cases.json` — every
  `check template …` row of `scripts/verify-narration.sh`. Change a row only
  together with the script. (It was in the characterization target until PR 5.1
  moved it with `NarrationTests.swift`; that target is `NatterCompositionTests`
  since PR 8.1 and holds no fixtures.)
- `Tests/NatterAgentTests/Fixtures/stream-json/*.json` — one recorded
  `claude --output-format stream-json` line per file, the shapes
  `ClaudeCLIHarness.parse(line:)` handles plus the ones it must ignore. Seed of
  the future `ScriptedAgentHarness`. Moved here from the characterization target
  (`NatterCompositionTests` since PR 8.1) with the parser in PR 2.2.
- `Tests/NatterTraceTests/Fixtures/legacy-golden-lines.log` — lines copied
  verbatim from `docs/traces/*.log`; `LegacyLineFormatTests` rebuilds each as
  a `.raw` event and requires the rendered line to match byte for byte.
- `Tests/NatterTraceTests/Fixtures/legacy-log-vocabulary.txt` — every literal
  the recorder-reading `scripts/verify-*.sh` grep or awk for, one per line.
  `scripts/check-log-vocabulary.sh` (dev-loop gate) fails when a probe uses a
  literal missing here or the file lists one no probe uses; regenerate with
  `scripts/check-log-vocabulary.sh --print`. Retired with the probes' move to
  JSONL (plan Phase 8.5).

When a fixture is needed by more than one target (protocol goldens, replay
captures), move it to a small `NatterFixtures` resource library rather than
copying it.
