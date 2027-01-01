# ADR-0006 — Finish rolling input on a completed local read

**Accepted on 2026-12-31, confirmed by habit.** The rule for the last word was
replaced on the same day by [ADR-0007](0007-certain-rolling-commits.md).

## Context

The original goal for the frontend was to send the remaining first
candidate after a pause in continuous input. A word can be fully spelled
and still extend into a different word. For example, both background
reads for `youxian` can finish in 30 ms while the next letter, `g`, would
normally arrive 100 ms after the preceding key. An empty event queue at
30 ms gives no evidence that typing has stopped.

## Decision

For this case habit chose completion of the local inference, accepting
some premature commits. This replaces the initial requirement to detect
a typing pause before sending the last word. There is no extra wait for
the next key, including a delay calculated from recent typing speed.

The processor can send a stable leading word as more letters arrive.
By default, leave at least two characters on each side of that cut.
For the remaining fully spelled candidate, use a matching local read.
When a spelling can still grow and the first result comes quickly, use
one more read to prepare likely continuations after punctuation. Let
queued edits run and check the destination and displayed choice again
before delivering a result once. Never simulate Space.

## Consequences

In the example above, a `g` processed before delivery cancels the old
result. If delivery wins, `g` starts new input. The same boundary applies
to manual correction. Already committed characters belong to the text
client. Faster inference can increase the number of early commits.

Without a matching read or a suitable client, keep the remaining
composition editable. In a follow-up decision, habit asked to turn off
candidate display during continuous input. Collapse the list for the
current rolling offer, keep the spelling editable and allow explicit
navigation to show the choices. The engine still owns the first page
and must recheck the exact candidate before sending it. In list mode,
an invisible candidate still cannot authorize delivery.
The decision leaves ranking with the plugin and does not enable a
schema, deploy a reader or change recording.
