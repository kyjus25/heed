# Agent Instructions

Heed follows the OSGi module shape used by no-carrier. Keep bundle boundaries,
parent configuration, and build conventions aligned with the reference project:

- Reference instructions: `~/opencode-work/no-carrier/AGENTS.md`
- Reference architecture, especially §15: `~/opencode-work/no-carrier/ARCHITECTURE.md`

Use the reference only for the OSGi module shape; Heed's HTTP contract and
product behavior remain defined by this repository's PRD and GitHub Issues.

## Repository workflow

Heed follows the issue-based rules no-carrier adopted on 2026-12-11:

- **Every repo change starts from a GitHub issue** on `sdempsay/heed`. If no
  issue exists for the work, file one first.
- **Log work as comments on that issue**, not in a repo file. One comment per
  meaningful step: what changed (files and behavior), which commits, what was
  run to verify it and the result, plus any blockers or follow-ups.
- **`ACTIONS.md` is frozen history.** No new entries.
- **`TODO.md` is a pointer to GitHub Issues.** The issue list is the only
  index, and issue status lives on GitHub.
- **PRs don't edit `TODO.md` or `ACTIONS.md`.**
- The issue, branch, and `Fixes #N` commit flow is unchanged.

The reference instructions at `~/opencode-work/no-carrier/AGENTS.md` follow
these rules on no-carrier `master`; this file states them here so agents do
not depend on which branch that checkout is on.

## Coding-model provenance

Every new implementation commit records the coding-model provenance in Git
trailers, whether the code was produced through a builder tool (such as
OpenCode) or directly by an agent:

- `AI-Model: <provider>/<exact-model-id>` is required — the exact model
  selected in the tool, or the exact runtime model identifier when an agent
  works directly (e.g. `AI-Model: nanobot/<exact-model-id>`).
- `AI-Model-Version: <version>` is optional when a distinct version is
  available.
- Document the convention and the recorded model in the PR description.
- Do not rewrite existing commits to add provenance; apply this rule only to
  new commits.
