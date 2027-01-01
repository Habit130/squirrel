# ADR-0007 — Send rolling text only when it is certain and typing has stopped

**Accepted on 2026-12-31.** habit set the goal below after using the result of
[ADR-0006](0006-rolling-commit-completion.md). This decision replaces its rule
for the last word. The rest of ADR-0006 still applies.

## Context

ADR-0006 let a finished local read send the last word and accepted some
premature commits. In use there were too many. Reads finish about 55 ms after
a letter and letters arrive about 100 ms apart, so most complete spellings
inside a phrase were sent. `qufujindeshudian` became 屈服 and then 进的书
([#234](https://github.com/Habit130/squirrel/issues/234)). Requiring at least
two characters did not help, because 屈服 has two.

habit's goal is to type without looking: if the pinyin is right, whatever goes
by itself is right.

Text in the client cannot be taken back. Pinyin that waits stays visible and
editable, and converts better with more letters after it. A wrong commit costs
much more than a late one.

## Decision

Two questions need separate answers, and both must be yes.

- **Is this text right?** The plugin decides. It compares the displayed text
  with every other reading of the same letters and requires a clear margin. It
  also requires that habit has chosen each word before. The same rule covers
  leading words and the last word.
- **Has typing stopped?** The frontend decides, because only it sees the keys.
  The last word waits for a pause of three times the recent interval between
  letters, at least 0.4 s and at most 1 s. Without a recent rhythm it waits
  0.6 s. A finished read is still required but is no longer a sign of a stop.

When typing stops and the text may not go, open the candidate list. This
includes a stop after BackSpace, because an edited spelling is never sent. The
next letter collapses it again.

## Consequences

Fewer words go by themselves. The rest needs one Space or a punctuation mark
for the whole line, with the choices in view. Nothing goes in a new dictionary
until words have been chosen. Only a choice of the word itself counts. Rime
does not count the words inside a line that is confirmed as a whole, and an
automatic commit teaches nothing, so a new word starts to go by itself after it
has been chosen on its own.

A pause inside a word can still send its first part when that part is certain
by itself, such as a long stop at `qufu` by someone who often writes 屈服. The
last word also appears later than before.

`rolling_commit/min_margin` in the plugin trades automatic commits against
mistakes. Ranking stays with the plugin. This decision enables no schema,
deploys nothing and changes no recording.
