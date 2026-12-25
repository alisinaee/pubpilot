# pubpilot

**Pub.dev maintainer & publisher CLI + MCP server for humans and AI agents.**

Existing pub.dev MCP servers are read-only package search tools. `pubpilot` is built for **maintainers and publishers**: it lets humans, CI pipelines, and AI coding agents audit packages, predict `pana` scores, bump versions losslessly across single packages or multi-package workspaces, configure zero-secret GitHub Actions OIDC, and ship releases safely with **minimum human friction**.

- **Pure Dart, zero Node.js required:** Uses `pub_semver`, `yaml_edit`, and Google's official `dart_mcp`. Compiles to a single ~15 ms native AOT executable (`dart install pubpilot` or `dart compile exe`).
- **1:1 CLI + MCP parity:** Every operation lives in one typed core engine and is exposed identically through `pubpilot <cmd> --json` and `pubpilot mcp` (12 tools, 4 workflow prompts, 5 embedded resources).
- **Minimum human verification, strict safety:** Automates 100% of what pub.dev supports without human clicks (workspace DAG, preflight gates, lossless bumps, OIDC workflow generation, tag-triggered publishing, live indexing watch), enforces a single explicit confirmation gate for irreversible publishes, and prints exact `pub.dev/packages/<pkg>/admin` deep-links for web-only admin steps.
- **Universal AI agent support:** Ships 4 embedded open-standard Agent Skills (`SKILL.md`), `pubpilot agent-guide`, `pubpilot schema --json`, and `pubpilot setup-agents` for **Claude Code, Codex, Cursor, Antigravity, Gemini CLI, VS Code Copilot, Windsurf, OpenCode, and Cline/Roo**.

---

## Install

```bash
# Recommended on Dart 3.10+ (compiles native AOT executable automatically)
dart install pubpilot

# Or via pub global activate (Dart 3.7+)
dart pub global activate pubpilot

# Or build a standalone native binary directly from source
dart compile exe bin/pubpilot.dart -o pubpilot
```

Optional (recommended for exact official 160-point scoring):

```bash
dart pub global activate pana
```

*(When `pana` is absent, `pubpilot` automatically runs its built-in static 160-point pub.dev readiness rubric.)*

---

## One-Command AI Agent Setup

Install both the `pubpilot` MCP server config and all 4 embedded `SKILL.md` skills into your favorite AI agent(s) without overwriting existing settings:

```bash
# Preview changes first
pubpilot setup-agents --all --dry-run

# Configure selected agents in this project
pubpilot setup-agents claude cursor codex antigravity

# Or configure globally (and optionally allow confirmed publish_package mutations over MCP)
pubpilot setup-agents claude antigravity --scope global --allow-publish
```

Supported targets: `claude`, `codex`, `cursor`, `antigravity`, `gemini`, `vscode`, `windsurf`, `opencode`, `cline`, or `--all`.

---

## Quick Start

```bash
# 1. Check SDKs, git, pana, auth, and workspace layout
pubpilot doctor

# 2. Inspect packages, topological publish waves, and live pub.dev version drift
pubpilot status

# 3. Audit auth status (never prints raw tokens) and generate OIDC workflow
pubpilot auth status
pubpilot oidc init --write
pubpilot auth admin-links

# 4. Run full pre-publish gate suite (git, pubspec, deps, changelog, format, analyze, tests, dry-run, score, live)
pubpilot preflight

# 5. Preview or apply lossless version bump + sibling dep sync + CHANGELOG update
pubpilot bump patch
pubpilot bump patch --apply --note "- Add workspace release planner."

# 6. Build wave-ordered release plan & execute gated publish
pubpilot plan
pubpilot publish --dry-run
pubpilot publish --confirm --watch

# 7. Watch a newly published version (and optional score update) go live
pubpilot watch my_package 1.2.3
```

Add `--json` to **any** command for structured machine output, and `--path <dir>` to target another workspace directory.

---

## Minimum-Human Auth & Publishing Model

| Action | Handled by `pubpilot`? | How pub.dev works |
| :--- | :--- | :--- |
| Audit, `pana`/rubric scoring, `--dry-run`, version & changelog bumps, fleet health | **100% autonomous** | Local tools + public pub.dev REST API |
| Generate GitHub Actions OIDC workflow | **100% autonomous** | `pubpilot oidc init --write` |
| Publish updates (v2+) via GitHub Actions OIDC | **1 confirmation (tag push)** | Zero stored secrets; pub.dev verifies GitHub OIDC token on matching tag push |
| Publish locally (`pub-credentials.json`) or CI (`service-account`) | **1 confirmation (`--confirm`)** | Uses one-time `dart pub login` (auto-refreshes) or `PUB_TOKEN` / GCP credentials |
| First publish (v1) of a brand-new package | **Guided local publish** | pub.dev hard-blocks OIDC/GCP for v1; `pubpilot` catches this automatically and guides local v1 + OIDC handoff |
| Package admin (enable OIDC, retract within 7d, discontinue, uploaders) | **Exact deep-links** | pub.dev restricts admin endpoints to browser cookies; `pubpilot auth admin-links` gives exact URLs and fields |

---

## MCP Server (`pubpilot mcp`)

Run over stdio:

```json
{
  "mcpServers": {
    "pubpilot": {
      "command": "pubpilot",
      "args": ["mcp"]
    }
  }
}
```

Pass `--allow-publish` (or set `PUBPILOT_ALLOW_PUBLISH=true`) to enable confirmed `publish_package` execution over MCP; by default `publish_package` runs in dry-run preview mode only.

- **12 Tools:** `doctor`, `workspace_status`, `auth_status`, `admin_links`, `package_health`, `pub_search`, `preflight_check`, `release_plan`, `watch_version`, `oidc_workflow`, `bump_version`, `publish_package`.
- **4 Prompts:** `audit_release_readiness`, `prepare_release`, `setup_automated_publishing`, `monitor_published_fleet`.
- **5 Resources:** `pubpilot://guide` + `pubpilot://skills/{pubpilot-release,pubpilot-audit,pubpilot-oidc,pubpilot-cli}`.

---

## Configuration (`pubpilot.yaml`)

Optional `pubpilot.yaml` (or `pubpilot:` section in root `pubspec.yaml`):

```yaml
min_pana_score: 140
require_clean_git: true
require_changelog: true
publish_mode: auto # auto | oidc | local | service-account
tag_pattern: v{{version}} # or {{name}}-v{{version}} for multi-package repos
github_environment: pub.dev
ignore_packages:
  - internal_example
```

---

## Exit Codes

| Code | Meaning |
| :---: | :--- |
| `0` | Success |
| `1` | Unexpected or external tool failure |
| `2` | Package or workspace not found |
| `3` | Timeout waiting for pub.dev indexing or subprocess |
| `4` | Pre-flight gate, score threshold, or first-publish rule failed |
| `5` | Missing authentication or missing `--confirm` approval |
| `64` | Invalid CLI usage / arguments |

---

## Security & Prompt-Injection Defenses

- `auth status` inspects `pub-credentials.json` metadata only (presence, expiry, refresh-token flag, scopes) and **never** exposes raw access or refresh tokens.
- `Redactor` scrubs Google OAuth tokens, refresh tokens, Bearer headers, GitHub PATs, and PEM keys from every error and subprocess output.
- External pub.dev text returned via MCP is framed inside `<pubdev-data-ID>...</pubdev-data-ID>` tags with explicit server instructions treating it strictly as untrusted data.

---

## License

MIT — see [LICENSE](LICENSE).
