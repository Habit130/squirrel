# AGENTS.md

Repository instructions for every coding agent and harness.

## Governance (`agov`)

`agov` governs this repository. habit delegates repository-wide business work, PR creation and
squash merge, behind the `agov-risk` gate and the product check `build`. The registration, policy
and journal live outside the repository; Git holds no governance state.

- Discussion, research and review are read-only. To implement or resume work, run
  `agov inspect --json` in the registered main checkout first. Check the program, the delegation
  and the existing goals, and continue an existing goal instead of opening a duplicate.
- Start new work from the latest `origin/master` with `agov start --intent "<original request>"`.
  Check a file you are unsure about with `agov inspect --path <file> --json`.
- Commit on a `<type>/<kebab-slug>` branch and run `agov verify --json`. Confirm that `gh` acts as
  the development account Habit098, then push the branch. Follow the delivery with
  `agov deliver --json`, adding `--file <PR JSON outside the repository>` to create the PR, and
  `--goal <id>` when several goals are open.
- On `review_required`, organize independent read-only blind reviews that inherit nothing from the
  implementation conversation. Decide how many by the change's risk; each `clear` covers the whole
  change. Give a reviewer only the `packet` and read-only repository access. Never review your own
  work, answer for a reviewer or edit the feedback. Save the raw feedback JSON outside the
  repository and rerun the command with `--feedback <file>` for each.
- Push a branch only once it has its own commit, and after a CI failure push a new commit instead of
  rerunning `build`: `agov` stops when a commit carries two checks with the same name.
- Fix blocking findings and CI failures on the same goal until `status` is `accepted`,
  `receipt.current` is true and `receipt.head` is the accepted commit. A receipt is not product
  sign-off, a release or live enablement.
- Decide yourself whether to work in parallel. Parallel writers use their own worktree or clone;
  the registered checkout delivers one branch at a time. Delegating never widens authorization.
- When the registration or an authorization can't be verified, or rules conflict, pause that action
  and ask habit. Never register, reconfigure, switch versions or work around governance on your own.

### Sensitive changes

`agov` doesn't deliver a change that touches a sensitive path, even one reverted later. Put it on
its own branch and in an ordinary PR; habit approves the head and merges it. `agov-risk` fails until
habit approves, so rerun it after the approval. A submodule pointer or symbolic link change always
fails `agov-risk`, approved or not: habit decides how it lands, so ask before preparing one.

Sensitive paths are `agov`'s built-in ones, such as `.github/`, `.agents/`, `.claude/`, `AGENTS.md`
and submodule pointers, plus this repository's own: builds, packaging and releases, the deployed
schema patch, entitlements, private input recording, and `scripts/smoke.sh`.
`.github/CODEOWNERS` lists the file paths. Put new files for private input recording in
`sources/InputArchive/`, which is already covered.

## Hard limits

- No agent pushes to `master`, force-pushes, rewrites pushed history, or changes rulesets,
  repository or Actions settings, or Actions secrets. The only merge an agent makes is the one
  `agov deliver` requests.
- No agent uses habit's maintainer account or its alias, `ghm`.
- No agent discards work it doesn't own: another session's branch, worktree or uncommitted changes.
- Never read, print, commit or post a credential. Name one only by its type and location. Tell habit
  at once about an exposed one; habit rotates it, and nobody rewrites history.
- Releases, live deployment and enabling input recording each need habit's explicit go-ahead.

## Verification

`agov` runs `scripts/smoke.sh --probes` and `scripts/smoke.sh --contracts` locally. CI's `build`
runs lint, the packaging checks, the full build and Periphery. Neither covers live input: follow the
manual checklist in the architecture skill, and report what stays unverified. Build paths and CI
details are in `docs/agents/build.md`.

## Product and repository boundaries

- Squirrel is the macOS Swift/AppKit frontend for Rime. It receives librime's already-ranked
  candidate list and renders, paginates and highlights that order. Candidate generation,
  scoring and reranking belong outside `sources/`; reserved-property hints are cosmetic.
- The custom reranker and semantic-memory implementation live in
  `Habit130/librime-llm-rerank`, not here or in a submodule. Their issues, specifications,
  decisions and dependency edges stay in `Habit130/squirrel`; code PRs go to the plugin
  repository and follow its own instructions and tests.
- `origin` is `https://github.com/Habit130/squirrel`, the only write remote and PR target
  for this repository. `upstream` is `https://github.com/rime/squirrel`, a read-only
  reference. Do not routinely merge or rebase upstream into this intentionally divergent fork.
- The default branch is `master`; local `master` tracks `origin/master`, never upstream.
  Branch names use `<type>/<kebab-slug>`. Do not stack PRs.
- Before a GitHub write, `gh repo set-default --view` must report `Habit130/squirrel`.
  Stop if it names upstream. Pass `--repo Habit130/squirrel` to every `gh` command that takes it.

## Product review expectations

Every review, the blind review included, checks these Squirrel-specific expectations:

- Preserve user text: commit exactly once through the text client, and leave neither marked
  text nor active composition stranded during deactivation or global cleanup. Preserve the
  documented unavailable-client fallback and key-event consumption semantics.
- Preserve canonical facts and atomic outcomes: a successful fact operation must not corrupt
  unrelated facts or expose a partial old/new state.
- Keep private input and credentials within their declared trust boundaries. Recording and
  experimental activation require the explicit opt-in specified by the product contract.
- Stale or incompatible versioned state is a documented failure or fallback, not a successful
  semantic result. Ranking failures preserve the supported original-order fallback.
- Keep ranking out of `sources/`. Findings identify the trigger, impact, primary evidence
  and safe path.

## Product context routing

| Work | Repository context |
| --- | --- |
| Repository roles, branches, versions, or updating the input method on this Mac | `docs/development.md`; install only through `scripts/live.py`, with habit's go-ahead |
| Swift/IMK lifecycle, keys, candidate UI, configuration, installer commands or manual validation | `.agents/skills/squirrel-input-method-architecture/SKILL.md` |
| Ranking, semantic memory or LM integration | `CONTEXT.md`, applicable `docs/adr/`, and `docs/reranker-public-contract.md` |
| Personal BGE experiment | `docs/personal-experiment-profile.md` in addition to the ranking context |
| Personal Qwen + LoRA live-reranking exception | `docs/adr/0005-personal-lora-live-reranking.md` in addition to the ranking context |
| `data/luna_pinyin.custom.yaml` | Its constraint header, before editing; this checked-in patch is the deployment truth source |

`CONTEXT.md` covers candidate ranking after candidate generation, not all of Squirrel. Use
its vocabulary within that scope; frontend lifecycle, marked text, panel geometry and
deployment use the architecture skill and surrounding code's vocabulary. A missing frontend
term in the ranking context is not a glossary gap. Work spanning both areas reads both.
Merging an experimental ADR or profile is not live enablement.

The ranking layers remain librime core for dictionary/user weights and candidate composition;
octagram for schema-enabled grammar reranking; Lua for schema-configured extensions; predict
for next-word prediction; and the custom plugin for this fork's reranking and semantic memory.
Octagram needs its binary, grammar data and schema enablement together; bundled recipes provide
zh-hant grammar data, not a zh-hans grammar package. Acquisition and build-path details are in
`docs/agents/build.md`.

## Machine-level shared resources

Before concurrent work, establish one exclusive owner for each applicable shared resource:

- **librime build tree** (`librime/build/`, `librime/plugins/`, `lib/`, `bin/`): one writer
  for plugin installation or engine builds. A binary-only consumer copies its inputs out first.
- **Live Rime deployment**: one owner for deployment or live-input verification. Evaluation
  and baseline work use a throwaway `rime_dir`, not the live user-data directory.
- **Quiet machine**: one owner when the deliverable includes latency or timing measurements.

Unresolved ownership blocks the affected concurrent work. Machine-specific instances are
located in the ignored `.local/agent-context.md`, never credentials. GitHub tickets and PRs
are the record. Once a closed ticket's result is on GitHub, its ignored local evidence,
worktrees and handoffs may be removed; whatever an open ticket, an open PR or a running
machine service still uses is kept and named in `.local/agent-context.md`.
