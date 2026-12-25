---
name: pubpilot-cli
description: Complete shell-only reference for the `pubpilot` CLI when MCP tools are unavailable, in CI pipelines, or for scripting pub.dev audits, version bumps, OIDC setup, and releases with JSON output and deterministic exit codes.
---

# Maintain & Publish Pub.dev Packages with `pubpilot` CLI

Use this skill when running in a shell without `pubpilot` MCP tools, inside CI, or when generating exact commands for the user. If the `pubpilot` MCP server is connected, prefer its tools (`pubpilot-release`, `pubpilot-audit`, `pubpilot-oidc`).

## Quick Discovery

```bash
pubpilot --version                 # missing: dart pub global activate pubpilot (or dart install pubpilot)
pubpilot agent-guide               # compact prompt-ready workflow cheat sheet
pubpilot schema --json             # full machine-readable command & flag schema
```

Always pass `--json` when parsing output programmatically, and `--path <dir>` if not in the workspace root.

## Core Commands

```bash
# 1. Environment, auth & workspace status
pubpilot doctor --json
pubpilot status --json
pubpilot auth status --json
pubpilot auth admin-links [package] --json

# 2. Live pub.dev health, outdated deps & search
pubpilot health [package | --all] --json
pubpilot outdated [package] [--direct-only] --json
pubpilot search "<query>" --limit 10 --json

# 3. Pre-publish checks (git, pubspec, deps, changelog, format, analyze, test, dry-run, pana/rubric, live, release already running)
pubpilot preflight [package] --json
pubpilot preflight --allow-dirty --skip-tests --json

# 4. Draft release notes & bump version/CHANGELOG (dry-run by default; --apply writes files)
pubpilot notes [package] [--date] [--format github] --json
pubpilot bump patch --from-git --json
pubpilot bump minor --apply --note "- Add new feature." --json

# 5. GitHub OIDC workflow setup
pubpilot oidc init --json
pubpilot oidc init --write --json

# 6. Wave-ordered release plan & gated publish
pubpilot plan --json
pubpilot publish --dry-run --json
pubpilot publish --confirm --watch --json          # ONLY after explicit user approval!

# 7. Follow the release: GitHub run + every package until live
pubpilot watch --stop-on-approval --json           # exit 5: a person must approve; run again after that
pubpilot watch --wait-score --json                 # also wait for the new scores
pubpilot watch --tag v1.3.0 --json                 # another release
pubpilot watch <package> <version> --timeout 300 --json

# 8. Configure MCP + Skills across AI agents
pubpilot setup-agents --all --dry-run
pubpilot setup-agents claude cursor codex antigravity
```

## Exit Codes

- `0` — Success
- `1` — General / external tool error
- `2` — Package, workspace or watched release tag not found
- `3` — Timeout (`watch` or subprocess)
- `4` — Pre-flight gate / score threshold / first-publish policy failed
- `5` — Missing authentication, missing `--confirm` approval, or a GitHub run waits for approval by a person
- `64` — Invalid CLI arguments / usage

Never print or copy `pub-credentials.json`, `PUB_TOKEN`, or GCP keys. Never pass `--confirm` on `pubpilot publish` without explicit user approval. Never approve a waiting GitHub run for the user.
