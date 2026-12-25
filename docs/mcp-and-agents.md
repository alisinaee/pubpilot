# MCP Server & AI Agents Guide

`pubpilot` ships a native pure-Dart **Model Context Protocol (MCP)** stdio server (`pubpilot mcp`) built with Google's official `dart_mcp`, plus **4 embedded universal Agent Skills** that work with every major AI coding agent and model tier.

---

## One-Command Setup (9 AI Agents)

```bash
# Preview changes safely
pubpilot setup-agents --all --dry-run

# Project-scoped setup
pubpilot setup-agents claude codex cursor antigravity

# Global setup across every repo on your machine
pubpilot setup-agents antigravity claude --scope global
```

Existing MCP servers and user settings are always preserved. Malformed JSON files, and TOML files with an unterminated multi-line string, are refused cleanly rather than overwritten.

| Target | Project MCP Config | Global MCP Config | Skills Directory |
| :--- | :--- | :--- | :--- |
| `claude` | `.mcp.json` | `~/.claude.json` | `.claude/skills/` (`~/.claude/skills/`) |
| `codex` | `.codex/config.toml` | `~/.codex/config.toml` | `.agents/skills/` (`~/.agents/skills/`) |
| `cursor` | `.cursor/mcp.json` | `~/.cursor/mcp.json` | `.cursor/skills/` (`~/.cursor/skills/`) |
| `antigravity` | `.agent/mcp.json` | `~/.gemini/antigravity/mcp_config.json` | `.agent/skills/` (`~/.gemini/config/skills/`) |
| `gemini` | `.gemini/settings.json` | `~/.gemini/settings.json` | `.gemini/skills/` (`~/.gemini/skills/`) |
| `vscode` | `.vscode/mcp.json` (`servers`) | `~/.vscode/mcp.json` (`servers`) | `.github/skills/` (`~/.copilot/skills/`) |
| `windsurf` | `.windsurf/mcp.json` | `~/.codeium/windsurf/mcp_config.json` | `.windsurf/skills/` (`~/.codeium/windsurf/skills/`) |
| `opencode` | `opencode.json` (`mcp`) | `~/.config/opencode/opencode.json` (`mcp`) | `.agents/skills/` (`~/.agents/skills/`) |
| `cline` | `.roo/mcp.json` | `~/.roo/mcp.json` | `.agents/skills/` (`~/.agents/skills/`) |

> **Tip for GUI apps:** When configuring globally on macOS/Linux, you can set `"command"` to the full binary path (for example `/Users/you/.local/bin/pubpilot`) so GUI apps launched with a minimal `PATH` always find it.

---

## MCP Tools (14)

### Read-Only Tools (11)
| Tool | Purpose |
| :--- | :--- |
| `doctor` | Inspect Dart/Flutter SDK, git, `pana`, auth state, and workspace layout |
| `workspace_status` | Workspace packages, topological publish waves, dependency issues, live pub.dev drift, and the state of the GitHub release run |
| `auth_status` | Safe `pub-credentials.json` metadata (no tokens), CI env, and OIDC workflow detection |
| `admin_links` | Direct `pub.dev/packages/<pkg>/admin` URLs and copy-pasteable config fields (defaults from `tag_pattern` / `github_environment`) |
| `package_health` | Live score, 30-day downloads, likes, verified publisher, versions, and advisories |
| `pub_search` | Search pub.dev with enriched latest versions and scores |
| `preflight_check` | Full 11-point pre-publish gate suite + `pana` / 2026 static 160-pt rubric |
| `check_outdated` | Audit outdated, discontinued, retracted, and advisory-affected dependencies |
| `draft_release_notes` | Draft categorized *Keep a Changelog* or GitHub release notes from Conventional Commits |
| `release_plan` | Wave-ordered release plan from the existing workflow and tag, v1 warnings, recommended modes, and releases already under way |
| `watch_version` | Without `package`: follow the GitHub run and every package of the release, and return at once with the link and steps when a person must approve. With `package` + `version`: poll pub.dev for that one |

### Mutating / Gated Tools (3)
| Tool | Default Safety | Purpose |
| :--- | :--- | :--- |
| `oidc_workflow` | `write: false` (preview) | Preview or generate `.github/workflows/publish.yml` using config `tag_pattern` and `github_environment` |
| `bump_version` | `dry_run: true` (preview) | Lossless `yaml_edit` version bump, sibling dep sync, and `CHANGELOG.md` update |
| `publish_package` | Without `--allow-publish`, only `dry_run: true` calls are accepted; a live publish also needs `confirm: true` (`dry_run` defaults to `false`) | Execute gated release (`auto`, `oidc`, `local`, or `service-account`) |

---

## MCP Prompts (4)

- `audit_release_readiness` — Full readiness audit across score, dry-run, dependencies, and advisories.
- `prepare_release` — Safe bump preview, preflight, and wave plan ending with one confirmation question.
- `setup_automated_publishing` — Inspect auth, preview OIDC workflow, and output pub.dev Web Admin fields.
- `monitor_published_fleet` — Check version drift, scores, downloads, and security advisories for all workspace packages.

## MCP Resources (5)

- `pubpilot://guide` — Ultra-compact cheat sheet for any model tier.
- `pubpilot://skills/pubpilot-release`
- `pubpilot://skills/pubpilot-audit`
- `pubpilot://skills/pubpilot-oidc`
- `pubpilot://skills/pubpilot-cli`

---

## Security & Prompt-Injection Defenses

1. **Zero secret exposure:** `auth_status` reports only metadata from `pub-credentials.json` (path, validity, expiry, token-presence booleans, and scopes), never token values.
2. **Automatic redaction:** `Redactor` scrubs Google OAuth (`ya29.*`), refresh tokens (`1//*`), Bearer headers, GitHub PATs (`ghp_*`, `github_pat_*`), JSON token fields, and PEM private keys from every error and subprocess output.
3. **Untrusted-data framing:** pub.dev data returned by `workspace_status` (unless `offline`), `package_health`, and `pub_search` is wrapped inside `<pubdev-data-ID>...</pubdev-data-ID>` nonce boundaries so agents treat external descriptions and advisories strictly as data.
4. **Publish safety gate:** Even when `pubpilot mcp --allow-publish` is enabled, `publish_package` requires both passing preflight AND explicit `confirm: true`.
5. **Read-only GitHub access:** `pubpilot` sends only `GET` requests to GitHub. No tool can approve, cancel or rerun a release run.
