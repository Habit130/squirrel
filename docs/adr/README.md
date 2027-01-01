# Architecture Decision Records

Record durable decisions that constrain future implementation. Create an ADR only after
the decision and its tradeoff are confirmed.

Use sequential filenames: `NNNN-kebab-case-title.md`.

Each ADR contains:

- Title
- Status: proposed, accepted, superseded, or rejected
- Context
- Decision
- Consequences
- Supersedes / Superseded by, when applicable

## Records

- [ADR-0001](0001-inference-process-boundary.md) — Inference process boundary
- [ADR-0002](0002-windowed-stateless-scoring.md) — Windowed, stateless scoring
- [ADR-0003](0003-candidate-conditioned-semantic-representation.md) — Candidate-conditioned semantic representation
- [ADR-0004](0004-personal-experimental-first-use.md) — Personal experimental first-use exception
- [ADR-0005](0005-personal-lora-live-reranking.md) — Personal LoRA live reranking
- [ADR-0006](0006-rolling-commit-completion.md) — Finish rolling input on a completed local read
- [ADR-0007](0007-certain-rolling-commits.md) — Send rolling text only when it is certain and typing has stopped
