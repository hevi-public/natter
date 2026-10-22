# NatterSpeech

> Verified against source: 2026-09-26, commit da55fa4, by Claude (natter#191); pipeline-signal notes added 2026-09-28 over cf07dcc by Claude (natter#204 phase A); `SpeechPipeline` sections re-verified 2026-10-03 at the merge of main (0719562) into natter#204's branch by Claude; child-stdin notes added 2026-09-28 over 77750f8 by Claude (ADR 0020, child-stdin writes); `SpokenReplyFilter` notes added 2026-10-09 over 72a1d02 by Claude (ADR 0021, part A), run against the final code and suites 2026-10-10; `ReplySay` moved here and its notes added 2026-10-11 over 5b7e827 by Claude (natter#251; the type's code unchanged but for `public`, its tests unchanged but for an import); natter#135 notes added 2026-10-11 over efd403f by Claude (`SpokenSentenceBuffer`, `SentenceChunker.cutSentences`); natter#269 notes added 2026-10-11 over 32901b8 by Claude (`ReplySay` derived from the filter, `sayElements`, `isComplete`)

## Purpose

Text-to-speech and speech-recognition backends, plus the two-stage TTS
pipeline that pumps text into audio: `SpeechPipeline` (sentences →
synthesize → wavs → play, two stages so the next sentence synthesizes while
the current one plays; moved from `ChatEngine.startPipeline` in PR 4.2),
`Synthesizer` implementations (`LocalTTS`'s Kokoro/Qwen backends via a venv,
`AppleSynthesizer`, `NullSynthesizer` for headless runs), `SpeechSource`
implementations (`SpeechAnalyzerSource`, `NullSpeechSource`), `TTSWorker`
(concurrency around the local-model process), `SentenceChunker`, and `SpokenReplyFilter`, which decides
what of a reply is spoken at all (ADR 0021). Since
natter#191 the pipeline also times every sentence it synthesizes and plays
(`SpeechTiming`: generation seconds and outcome; the audio's length and how
long it played), measured on the `EngineClock` it is handed. The voice a
timing names is the one spoken: each `Synthesizer` resolves a default (nil)
request itself (`resolvedVoice`), since on the Apple engine nil means
whichever voice is best installed today. This
module has no `AudioBackend` — `NatterAudio` is a sibling client leaf, not a
dependency — so playback and wav→buffer conversion reach `SpeechPipeline`
as caller-supplied closures.

*As implemented 2026-09-28 (ADR 0020):* `TTSWorker` writes requests through
`NatterSupport.ChildStdin`. A request the worker can no longer read, because
it exited or `shutdown()` ran, fails every pending waiter. Before, the write
killed the process with SIGPIPE, or raised after `shutdown()`. It is not
silently dropped. If the worker died before the call, its termination handler
has already drained the queue, so a dropped request's waiter would never be
resumed, and `SpeechPipeline`'s serial synthesis stage would wait on it for
good. The pipeline skips a sentence whose synthesis throws.

*As implemented 2026-10-09 (ADR 0021, part A):* `SpokenReplyFilter` decides what of a reply is spoken:
prose as written, minus Markdown syntax that has no spoken form; fenced code and tables not at all;
`<say>…</say>` as the narration it is. `VoiceClient.replyText` / `replyFlush` / `replyDiscard` run every reply
delta through it in front of `SentenceChunker`, and nothing else does: `speak`, and with it approval
announcements and `present` steps, never sees it (decision 5). It is a struct, `feed(_:)` per delta at any
split, `flush()` when a content block ends, `discard()` on a new send or a barge-in. It returns
`SpokenPiece`s: the text, the UTF-16 range of the reply row's text it came from, and a `source` that is
`.prose` or `.say(narrates:)`, the raw range of the fence or table the narration follows. The spoken
text is a subsequence of the raw text (every rewrite is a deletion), apart from a newline added at each
edge of a `<say>` with an empty range, so a piece's text is exactly the raw text at its range; that is what
the read-along highlight (natter#135) takes its ranges from. What it reads, what it holds back and for how
long are in the type's doc comment, and the decisions behind them under "Details fixed while implementing"
in the ADR. A reply with none of it in it comes out byte for byte as it went in, and so does anything it
does not read (reference-style links, raw HTML, backslash escapes, `~~strikethrough~~`).
`SentenceChunker` and `cleanForSpeech` are unchanged.

Verified 2026-10-10 on this branch (over `72a1d02`) by running the suites below: none of the 18 replay goldens changes (the
scripted replies are plain sentences, and the two field traces never logged reply text).

*As implemented 2026-10-11 (natter#251):* `ReplySay` (`ReplySay.swift`) moved
here from NatterApp. It is the pure function that takes `<say>…</say>` out of
an assistant reply before it is shown (ADR 0021, part B). NatterApp's README
still has its grammar, under the part B note. It moved so that `natter chat`
can print a reply without its `<say>`s through the same function as the app's
bubble rather than through a copy. The type and its scan are byte for byte what
they were, except that `ReplySay`, `init`, `shown` and `removed` are `public`.
The scan stays `private`. Since this was integrated with natter#135 (2026-10-11),
`removedUTF8`, which natter#135 added for NatterApp's read-along map
(`ReplyReadAlong.swift`), is `public` too.

Why this module and not another (decided 2026-10-11):

- **No new edge.** NatterApp → NatterSpeech and `natter` → NatterSpeech are
  both allowed in `architecture/modules.json`, and both targets already import
  it. Verified 2026-10-11: `ChatStore.swift` and `SettingsSheet.swift` in
  NatterApp, and `Chat.swift`, `TTS.swift` and the STT files in `natter`.
- **ADR 0021 asks for one grammar.** Part A's `SpokenReplyFilter` lives here,
  and the ADR says part B "should reuse this grammar rather than restate it".
  The filter is on `claude/spoken-reply-filter` and is not on this branch's
  base (5b7e827 has no `SpokenReplyFilter.swift`). With both in one module,
  the later issue that makes them one function needs no new import, and it can
  test them against each other in one target.
- **Rejected:**
  - NatterSupport. Its README scopes it to the environment, the clocks and
    the shared primitives, and a reply grammar is none of those.
  - NatterProtocol, which holds wire types.
  - A new text module. It would add two edges and a target for one file, and
    the filter it has to agree with would still be here.

Its tests stayed in `Tests/NatterCompositionTests` (`ReplySayTests.swift` and
`ReplySayAgreementTests.swift`). The only change there is `import NatterSpeech`.
Several suites read the strip and the app's bubble together:
`ReplySayBubbleTests`, the bubble half of `ReplySayStreamingTests`, and
`ReplySayLinkTests`. The generated tests use `SeededGenerator` from the same
target. So moving them would have meant splitting tests that are one
statement each. Leaving them byte for byte is also the evidence that the move
changed nothing.

*As implemented 2026-10-11 (natter#135):* the read-along highlight takes its ranges from the filter, so the
reply path no longer joins the pieces into a plain string before cutting sentences. `SpokenSentenceBuffer`
keeps the pieces beside the string (`text` is the string `VoiceClient` used to keep, byte for byte) and gives
each sentence a `SpokenSentence`: its text, the span of the raw text its pieces cover (`rawRange`, UTF-16 from
the start of the block, as the pieces have it), and the source of its first piece (`.prose`, or
`.say(narrates:)`; the newline the filter adds at each edge of a `<say>` keeps the two out of one sentence).
`takeSentences` is `SentenceChunker`'s cut and `takeRest` is the trimmed remainder `replyFlush` always spoke.
The cut is shared, not copied: `extractSentences` is now `cutSentences(from:).map(\.text)`, where
`cutSentences` is the same loop reporting where each trimmed sentence stood in the buffer. The sentence text
spoken is therefore unchanged, which `SpokenSentenceBufferTests` checks against the old string path at
every cut of its corpus, and the replay suite was run unchanged (2026-10-11). The "`SentenceChunker` and
`cleanForSpeech` are unchanged" above is still true of what they return.

*As implemented 2026-10-11 (natter#269):* the bubble and the voice read one `<say>` grammar,
the filter's. `ReplySay` no longer scans the reply itself. `SpokenReplyFilter.sayElements(in:isComplete:)`
(internal) runs the filter over the reply, a line at a time. It returns the UTF-16 range of each
`<say>` element the filter narrated, from the `<` of `<say>` to just past `</say>`, tags
included. After those comes one more range, from the `<` to the end, for either:

- a `<say>` still open at the end, or
- while the reply is still arriving, a `<`, `<s`, `<sa` or `<say` that the filter is holding
  back where a line's content starts.

`ReplySay` converts those ranges to UTF-8 and shows the reply without them. The filter only
records these ranges beside what it already did: `SpokenPiece`, `feed` and `flush` are
unchanged, and so is every piece the filter's suites check. Part B's byte scan
(`ReplySayScan`) is gone from the sources. A frozen copy, `ReplySayReference` in this
module's tests, is the oracle the new reading is held to.

Which of the two shapes natter#269 named, and why (decided 2026-10-11):

- **Chosen: `ReplySay` derived from the filter.** ADR 0021's consequences asked for this:
  part B "should reuse this grammar rather than restate it", through "a field on
  `SpokenPiece`, or a second entry point". This is the second entry point. It keeps the
  speech side's public types as they were.
- **Rejected: a shared line classifier both call.** It would share the part of the grammar
  that never disagreed. Both disagreements found so far were about where narration *ends*,
  not where it opens:
  - a `</say>` inside an unclosed code span (a review finding, 2026-10-10);
  - a `</say>` inside a link's label or destination (part B's differential fuzz, 2026-10-10).

  Both are decided in the filter's inline layer. With a shared classifier, two state machines
  would still read "the outermost construct wins" and "`</say>` closes anywhere", and could
  drift there. Derived from the filter, the bubble follows any later change to how narration
  is read, and the oracle fuzz below fails on it. That failure is the signal that the grammar
  itself is changing, so the ADR, the agreement corpus and the oracle change with it.
- **Rejected: the `.say` pieces alone.** Their ranges cover the narration's text less what
  the filter drops from it: the tags, and the markup inside. A bubble built from them would
  show the tags. It needs the elements' own ranges.

**Completeness.** `ReplySay(_:isComplete:)` takes whether the reply has ended. The default is
false, the reading of a reply that may still grow, so a caller that passes nothing reads
exactly as before. `natter chat`'s `ShownReplyStream` is one of these, deliberately: it has
not changed. When the reply is complete, a begun tag at its very end is text, as the filter
speaks it once its block ends. That closes the one known difference between the two readings.
NatterApp passes `ChatTurn.isComplete` (its README, natter#269).

**Cost.** The filter does more per character than part B's byte scan did: it reads all the
Markdown it strips for speech. Measured 2026-10-11 in a release build of a scratch package on an
Apple-silicon Mac whose load average was 33 to 78, so these are upper bounds. The package held
the filter's files and `ReplySay.swift` as on this branch, with the old scan beside them.

- Old scan: 0.01 ms for a 1 KB reply, 0.1 ms at 20 KB, 0.5 ms at 100 KB.
- Now: 0.06 to 0.14 ms at 1 KB, 0.3 to 0.7 ms at 5 KB, 1.3 to 2.5 ms at 20 KB, and 6 to 11 ms at
  100 KB. One run of six took 75 ms at 100 KB, under the heaviest load.
- That is about 8% on top of the Markdown reading the bubble does anyway, which costs about
  1 ms per KB optimised (NatterApp's README).
- The worst shapes from part B's measurement took 5 to 24 ms, against 0.4 to 6 ms before: a
  136 KB line of 20,000 candidate tags, 20,000 list lines ending in `<sa`, a 351 KB fence that
  is never closed, and 20,000 one-line says.

Two things keep it there, both in `sayElements`:

- **The reply is fed a line at a time.** Fed whole, a link's removal shifted the rest of the
  reply's buffer each time, which made 100 KB cost 39 ms.
- **The bubble's run makes no pieces** (`speaks` false). It consumes what it decides without
  building the spoken text, which was 3 to 15 times the cost of the rest.

The reply path's filter speaks as before. It pays one more check per decision.

## Public surface

`SpeechPipeline`, `SpeechTiming`, `Synthesizer`, `LocalTTS`, `AppleSynthesizer`,
`NullSynthesizer`, `SpeechSource`, `SpeechResult`, `SpeechAnalyzerSource`,
`NullSpeechSource`, `TTSEngine`, `TTSWorker`, `SpeechRequest`,
`SentenceChunker`, `SpokenReplyFilter`, `SpokenPiece`, `SpokenSentenceBuffer`, `SpokenSentence` (natter#135),
`LocalVoiceProvisioner`, `VenvSetup`, `NatterSpeechModule`,
`ReplySay` (since natter#251; its `init` takes `isComplete:`, default false, since natter#269), and the free functions `bestVoice`, `bestFemaleVoice`, `renderToFile`
(Apple TTS) and `ensureMicrophoneAuthorization`, `makeTranscriber` (STT).

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`) — deliberately
NOT `NatterAudio`, per the caller-supplied-closure design above.

## Events it emits

No typed `EventKind`; `.spokenStart`/`.spokenEnd` are events the CALLER
raises once `onSpokenStart`/`onSpokenEnd` fire, not something this module
records itself. The same holds for timing: `onTiming` hands the caller a
`SpeechTiming` per synthesis and per playback, which `VoiceSession` records
as `tts.synth`/`tts.play` (natter#191). A sentence's synthesis report fires
before its `onSpokenStart`, and its playback report before its `onSpokenEnd`
(pinned by `SpeechPipelineTimingTests`).

*Added 2026-09-28 (natter#204):* every `SpeechRequest` carries a `SpeechID`
(defined in NatterProtocol, generated when the caller names none), and the
three callbacks carry it back: `onSpokenStart(id)`, `onSpokenEnd(id,
cancelled, type)`, and a new `onSpeechDropped(id)`, which fires at each of
the six places the pipeline used to `continue` silently — a stale epoch
before synthesis, after synthesis and at both playback checks, a synthesis
failure, and a conversion failure. A request that enters a stage ends in
exactly one of `onSpokenEnd` or `onSpeechDropped`, except at teardown, when
the caller cancels the stage tasks itself. The presentation scheduler
(`NatterDisplay`) is the consumer that needed this: it waits for one
particular step's start and end, and a step that never plays must not leave
it waiting.

## Tests that cover it

`Tests/NatterSpeechTests`: `NullSynthesizerOutputTests` (writes a decodable
silent WAV), `SentenceChunkerTests`, `TTSWorkerConcurrencyTests` (a dead
worker fails every pending waiter, not just the newest), `TTSWorkerDeadWorkerTests`
(exit tests: a request to a worker that has exited, or after `shutdown()`,
throws promptly instead of crashing or hanging), and since natter#191
`SpeechPipelineTests.swift`, which runs both stages over a stub synthesizer
and a stub `play` on a `ManualClock`: `SpeechPipelineTimingTests` (the
reported durations, lengths, outcomes and resolved voices, and their order
among the hooks) and
`SpeechPipelineEpochTests` (`INV-EPOCH-double-check`, directly: a barge-in
inside the conversion window). `NatterReplayTests/ReplayScenarioTests/
speechBargeIn` covers the same pipeline end to end, including the timing
reaching the recorder.

*Added 2026-09-28 (natter#204):* `SpeechPipelineSignalTests` drives the
real pipeline over stand-in synthesis, conversion and playback closures and
reaches each dropped path in turn, including the double-check itself (an
epoch bump inside the conversion, which it sees as a drop at the re-check).
natter#191 and natter#204 each added a direct test of the double-check
independently; since the two met (2026-10-03) both stand, and the card's
`verified_by` names `SpeechPipelineEpochTests`.

*Added 2026-10-09 (ADR 0021, part A):* `SpokenReplyFilter*Tests`, every case also run at every cut of the
text into deltas (by Unicode scalar, since a real delta can end between a ZWJ and its emoji or a `\r` and its
`\n`), a scalar at a time, and at seeded random cuts: `…IdentityTests` (a corpus of plain replies and 40 seeded
generated ones come out byte for byte as written, and make the same sentences through `SentenceChunker` as
before the filter; and the pin of the `cleanForSpeech` gap), `…FenceTests`, `…TableTests`, `…SayTests`,
`…LinkTests`, `…URLTests`, `…EmphasisTests`, `…InlineCodeTests`, `…LineMarkerTests`,
`…KnownLossTests` (the inline losses, pinned), `…HoldBackTests` (what is held back, and that a newline
never is), `…BlockEndTests` (decision 6, `flush`, `discard`),
`…RangeTests` (every piece is the raw text at its range, `narrates`, UTF-16 units), and `…FuzzTests` (250
seeded replies built from parts whose spoken form is known, and 600 seeded strings of Markdown's own
characters). Mutation-checked 2026-10-10: 116 one-change breaks of the filter, `VoiceClient`'s reply path and
`cleanForSpeech` (a fence closer's length, the info-string rule, a table's delimiter row, `<say>` mid-line, a
dropped separator, `narrates`, the UTF-16 count, a link's tail, a URL's host, port, credentials and
trailing punctuation, flanking, a held newline, each hold released too early, the three resets, the filter
moved into `speak`, `</say>` inside a code span or a link, an image's `!`, and so on). 115 are caught, and
every one of the 118 tests in these suites and in the client and composition suites below fails under at
least one of them. The one that is not drops only the first mark of an emphasis run and changes nothing
observable: the rest of the run goes one mark at a time under the same rule. The list, with how many tests
fail under each, is in the commit messages of the tests.

*Added 2026-10-11 (natter#251):* `ReplySay` is covered from
`Tests/NatterCompositionTests`, not from here: `ReplySayTests.swift`,
`ReplySayAgreementTests.swift` and `SystemPromptCompositionTests`'s two tag
tests. The reason is in the Purpose note above. NatterComposition's README
lists the suites.

*Added 2026-10-11 (natter#135):* `SpokenSentenceBufferTests`. Over 58 replies (part A's range corpus, 40 of
its fuzz replies and seven more that put a sentence end next to markup), each cut whole, at every scalar,
one scalar at a time and at seeded random points: the sentences are the ones the old string path queued,
and each sentence's raw range and source are what part A's own test-side account of them says
(`SentenceRanges.locate` in `SpokenReplyFilterRangeTests`). Four hand cases pin a range spanning a link's
destination, narration as its own sentence, UTF-16 across an emoji and the trimmed rest. Mutation-checked
2026-10-11; the list is in natter#135's PR body.

*Added 2026-10-11 (natter#269):* `ReplySayReferenceFuzzTests`, and `ReplySayReference.swift`, the
frozen oracle. Over seeded random replies, 12,000 a run, half a soup of `<say>`-grammar tokens and
half lines from 87 templates (tags behind markers, in fences, in code spans, in a link's label or
destination, mid-line), each with marker words between the tokens:
- While a reply arrives, `ReplySay` is the oracle byte for byte, `shown` and `removedUTF8` alike.
  For 160 of the replies this is checked at every prefix.
- When the reply is complete, it is the oracle less a last range that is only a begun tag.
- Every marker word the filter narrates is hidden, and every word it speaks as prose or
  drops (a fence, a table, markup) is shown.

A failure is shrunk to the fewest tokens that still fail, and names its seed. It takes about 4 s
in a debug `swift test`. This is the fuzz part B ran by hand on 2026-10-10, committed;
`ReplySayAgreementTests` (NatterCompositionTests) stays as the regression corpus. Mutation-checked
2026-10-11; the list is in natter#269's PR body.

## Open hazards

*Known gaps, 2026-10-09 (ADR 0021):* `cleanForSpeech` still runs after the filter on every sentence and strips
every `#`, `*` and backtick, so "issue #135" is spoken as "issue 135" (pinned by `…IdentityTests`, and not
the filter's to fix: `speak` serves announcements and `present` steps too). Emphasis marks are dropped by
flanking rules without a partner, so an unpaired `_private` loses its underscore. A table written without
leading pipes is spoken. `1984. A good year` at the start of a line is a list item. Indented code is spoken:
telling it from a nested list takes the list's context, which the filter does not track. A `<say>` not at the
start of a line is text.
A row sealed in the middle of a content block by a tool notice (ADR 0014 says the CLI does not produce one)
would start counting offsets again from the seal. Inline losses, found in review and pinned by
`…KnownLossTests`: `5*3` is spoken `53`, `all *.swift files` is `all .swift files`, a line starting `>=` loses
its `>`, `[r][ref]` and `~~strike~~` are spoken as written, and an unpaired backtick leaves the rest of its
line unprocessed; `cleanForSpeech` strips `*` anyway. A hold ends with its line (a table header's, with the
next one) but is not short: a `[` can hold back up to 1,600 characters (label 400, destination 1,200: several
sentences), a URL 2,048, and a line that starts with three backticks or tildes waits for its newline.

Carded in `docs/invariants/`: `INV-EPOCH-double-check`
(`SpeechPipeline`'s `Stages.playBack` since natter#191; `start` before), now
verified directly. The card records why its previous test could not fail for
it. See `docs/invariants/INDEX.md`.
