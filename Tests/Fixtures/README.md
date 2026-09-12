# Test fixtures

Fixtures live **with the test target that reads them** for now:
`Tests/<Target>Tests/Fixtures/`, declared on that target with
`resources: [.copy("Fixtures")]` and read through `Bundle.module` (passed to
`NatterTestSupport.Fixtures`). SwiftPM cannot declare one target's resource
directory from another, so a shared `Tests/Fixtures/` tree would be
unreachable from the tests that need it.

Today:

- `Tests/NatterCharacterizationTests/Fixtures/narration-cases.json` — every
  `check template …` row of `scripts/verify-narration.sh`. Change a row only
  together with the script.
- `Tests/NatterCharacterizationTests/Fixtures/stream-json/*.json` — one
  recorded `claude --output-format stream-json` line per file, the shapes
  `ClaudeStream.parse(line:)` handles plus the ones it must ignore. Seed of the
  future `ScriptedAgentHarness`.

When a fixture is needed by more than one target (protocol goldens, replay
captures), move it to a small `NatterFixtures` resource library rather than
copying it.
