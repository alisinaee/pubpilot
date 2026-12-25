# PubPilot Design Specification

**Date:** 2026-12-25  
**Status:** Approved (autonomous recommended-defaults execution)  
**Target Repository:** `/Users/ali/Works/pubpilot` (`https://github.com/alisinaee/pubpilot`)  
**Package / Executable:** `pubpilot` (Pure Dart, SDK `^3.7.0`)

---

## 1. Purpose & Success Criteria

`pubpilot` is a standalone, open-source **Pub.dev Maintainer & Publisher** toolset (CLI + MCP server + cross-agent Skills) built in pure Dart. It fills the gap left by existing read-only pub.dev MCP servers by letting both humans and AI agents audit, score, version, orchestrate, publish, and monitor Dart/Flutter packages with **minimum human verification** while strictly respecting pub.dev's security boundaries.

### Success Criteria
1. **Single-package unified core:** One pure-Dart package (`pubpilot`) exposing both a full-featured CLI (`pubpilot <cmd> [--json]`) and a stdio MCP server (`pubpilot mcp`) with 1:1 behavioral parity and zero drift.
2. **Minimum human friction, safe boundaries:** Automates 100% of what pub.dev supports without human prompts (workspace graph, preflight checks, `pana` / static scoring, lossless version & changelog bumps, GitHub OIDC workflow generation, tag-triggered release, post-publish monitoring, live fleet health) while enforcing a single explicit confirmation gate for irreversible publishes and generating exact pub.dev Web Admin deep-links for web-session-only actions.
3. **Full AI agent & multi-model support:** Works across Claude Code, Codex, Cursor, Antigravity, Gemini CLI, Windsurf, VS Code Copilot, OpenCode, and Cline/Roo via:
   - Native MCP server (`dart_mcp`) with concise instructions, strict schemas, tool annotations, prompts, and resources.
   - Shell-first CLI with `--json`, deterministic exit codes, `pubpilot schema --json`, and `pubpilot agent-guide`.
   - Four modular open-standard Agent Skills (`skills/*/SKILL.md`) embedded into the binary (`skills.g.dart`) + one-command installer (`pubpilot setup-agents`).
4. **Native speed & pub.dev readiness:** Compiles to a native AOT executable (`dart compile exe` / `dart install`), passes `dart analyze --fatal-infos`, `dart format`, full automated test suite, and `dart pub publish --dry-run` with zero errors.

---

## 2. System Architecture & Module Layout

```text
pubpilot/
├── bin/pubpilot.dart                # Thin entrypoint routing `mcp` vs CLI commands
├── lib/
│   ├── pubpilot.dart                # Public library barrel
│   └── src/
│       ├── core/                    # Config, ExitCodes, Exceptions, ProcessRunner, DiskCache, Redactor, Version
│       ├── workspace/               # Single pkg, Dart pub workspace & Melos resolver + topological publish waves
│       ├── pub_api/                 # Typed pub.dev REST API client + TTL caching + version/score watcher
│       ├── auth/                    # Safe credential inspector, CI/OIDC detector, workflow generator, admin deep-links
│       ├── checks/                  # Dry-run parser, pana runner + built-in static rubric, full preflight gate
│       ├── release/                 # Lossless yaml_edit bumper, changelog updater, release planner, gated publisher
│       ├── cli/                     # ArgParser/CommandRunner, JSON/human renderer, schema, agent-guide, commands
│       ├── mcp/                     # dart_mcp stdio server (12 tools, 4 prompts, resources, untrusted-data framing)
│       └── agents/                  # Embedded skills.g.dart + cross-agent setup-agents configurator
├── skills/
│   ├── pubpilot-release/SKILL.md    # End-to-end safe single & monorepo release workflow
│   ├── pubpilot-audit/SKILL.md      # Pre-publish & pub.dev score optimization workflow
│   ├── pubpilot-oidc/SKILL.md       # GitHub Actions OIDC & GCP automated publishing setup
│   └── pubpilot-cli/SKILL.md        # Shell/CI reference for agents without MCP
├── tool/gen_skills.dart             # Generates lib/src/agents/skills.g.dart from skills/
├── .github/workflows/
│   ├── ci.yml                       # Format, analyze, test, dry-run, skills-sync check
│   └── release.yml                  # Cross-OS AOT binaries + GitHub Release + OIDC pub.dev publish
├── AGENTS.md                        # Repository agent instructions
├── llms.txt                         # Compact LLM index
├── llms-full.txt                    # Full LLM reference
└── test/                            # Unit, contract, MCP protocol, CLI, and fixture workspace tests
```

### Global Constraints
- **Dart SDK:** `^3.7.0`
- **Core dependencies:** `args`, `dart_mcp`, `http`, `path`, `pub_semver`, `yaml`, `yaml_edit` (pure Dart, zero native FFI or Node.js dependencies).
- **Injectable I/O:** All subprocess execution goes through `ProcessRunner`, HTTP goes through `http.Client`, and filesystem paths accept explicit roots so 100% of business logic is unit-testable offline.
- **No secret leakage:** `AuthInspector` parses `pub-credentials.json` metadata only (presence, expiry, scopes, refresh-token boolean) and never returns or logs raw tokens. `Redactor` scrubs OAuth/Bearer/GitHub/GCP key patterns from every error, log, and MCP output.
- **Untrusted external data framing:** Text fetched from pub.dev (descriptions, advisories, search snippets) is wrapped in `<pubdev-data-ID>...</pubdev-data-ID>` inside MCP responses, paired with server instructions telling models to treat it strictly as data.

---

## 3. Workspace Engine

`WorkspaceResolver.resolve(String rootPath)` detects repository topology:
1. **Dart pub workspace:** Root `pubspec.yaml` contains a `workspace:` list of relative package paths (supporting glob segments like `packages/*`).
2. **Melos monorepo:** Root contains `melos.yaml` or `melos:` key in `pubspec.yaml` with `packages:` globs.
3. **Single package:** Root `pubspec.yaml` defines a package `name:`.

For every discovered package, `PackageInfo` records: `name`, `path`, `relativePath`, `version`, `publishTo`, `isPublishable` (`publish_to != 'none'`), metadata fields (`description`, `repository`, `homepage`, `issueTracker`, `documentation`, `topics`, `platforms`), `isFlutter` (depends on `flutter` SDK), `dependencies`, `devDependencies`, `internalDependencies` (subset pointing to publishable sibling packages), and presence of `README.md`, `CHANGELOG.md`, `LICENSE`, `example/`.

### Topological Publish Waves & Constraint Verification
- Kahn's algorithm partitions publishable packages into ordered **waves** (`List<List<String>>`), sorted alphabetically within each wave for deterministic output.
- Detects dependency cycles (reported as a blocker).
- Validates that every internal dependency constraint (`pub_semver.VersionConstraint`) is satisfied by the sibling's current local version (flags stale constraints before dry-run/publish).

---

## 4. Minimum-Human Auth, Publishing & Safety Model

### Sanctioned Auth Paths (Never Scraping / Bypassing Google Login)
1. **GitHub Actions OIDC (Recommended for existing packages):**
   - One-time human step: enable Automated Publishing on `https://pub.dev/packages/<pkg>/admin` (after manual v1 publish).
   - `pubpilot oidc init` generates `.github/workflows/publish.yml` with `permissions: { id-token: write, contents: read }`, tag trigger matching `v*` or `*-v*`, preflight checks, and `dart pub publish --force` in topological order.
   - Day-to-day releases require zero browser login and zero stored secrets — only pushing the verified Git tag.
2. **Local Gated Publish (`pub-credentials.json`):**
   - One-time `dart pub login` creates OS-standard `pub-credentials.json` (macOS `~/Library/Application Support/dart/pub-credentials.json`, Linux `$XDG_CONFIG_HOME/dart/pub-credentials.json` or `~/.config/dart/pub-credentials.json`, Windows `%APPDATA%\dart\pub-credentials.json`), which `dart pub` auto-refreshes.
   - `pubpilot auth status` inspects validity/expiry without exposing tokens.
   - Local publish requires: (a) passing preflight, AND (b) explicit confirmation (`--confirm` CLI flag or MCP `--allow-publish` + `confirm: true`).
3. **GCP Service Account / CI Token (`service-account` mode):**
   - Detects `PUB_TOKEN`, `GOOGLE_APPLICATION_CREDENTIALS`, or `dart pub token list` for non-interactive non-GitHub CI pipelines, still enforcing all preflight gates.

### First-Publish & Web-Admin Boundaries
- If pub.dev returns 404 for a package (`isFirstPublish: true`), `pubpilot` automatically marks `oidc` and `service-account` modes ineligible for v1 (matching pub.dev server rules), instructs a one-time manual `dart pub publish`, and outputs the exact `admin-links` values to link GitHub Actions right afterward.
- For web-cookie-only admin operations (enable OIDC, enable GCP, retract within 7 days, discontinue, uploader/publisher transfer), `pubpilot auth admin-links` outputs the direct `https://pub.dev/packages/<pkg>/admin` URL and copy-pasteable settings.

### Pre-Flight Gate Suite (`PreflightService`)
Runs up to 9 structured checks per package:
1. `git_clean` — Working tree clean (skippable via `--allow-dirty`).
2. `pubspec_metadata` — Valid semver, description length (60–180 chars recommended), `repository`/`homepage`, `topics` count (<=5), `LICENSE`, `README.md`, `example/`.
3. `workspace_deps` — Intra-workspace dependency constraints match sibling versions; no cycles.
4. `changelog` — `CHANGELOG.md` exists and contains a non-empty section matching the current version.
5. `format` — `dart format --output=none --set-exit-if-changed .`.
6. `analyze` — `dart analyze` (or `flutter analyze` for Flutter packages).
7. `tests` — `dart test` (or `flutter test`, skippable via `--skip-tests`).
8. `dry_run` — `dart pub publish --dry-run` (parsed into warnings, errors, archive file list & byte count).
9. `score` — Runs `pana --json` when installed (enforcing `--min-score` if set), or falls back cleanly to the built-in static pub.dev readiness score rubric (with explicit note that `pana` is not installed).
10. `pub_dev_live` — Checks pub.dev API for `isFirstPublish`, prevents duplicate version upload (`versionAlreadyPublished` blocker), and checks monotonicity vs latest stable/prerelease version.

---

## 5. CLI & MCP Surface (1:1 Parity)

### Deterministic Exit Codes
| Code | Meaning |
| :--- | :--- |
| `0` | Success |
| `1` | Unexpected / external tool failure |
| `2` | Package or target not found / ambiguous |
| `3` | Watch timeout waiting for pub.dev indexing |
| `4` | Preflight or validation gate failed |
| `5` | Auth missing or explicit publish confirmation required |
| `64` | Invalid CLI usage / arguments |

### CLI Commands (`--path`, `--json`, `--no-cache` global flags)
| CLI Command | MCP Tool | Mutates? | Purpose |
| :--- | :--- | :--- | :--- |
| `pubpilot doctor` | `doctor` | No | Environment, SDKs, `pana`, git, auth, workspace check |
| `pubpilot status` | `workspace_status` | No | Packages, publish waves, local vs live pub.dev diff |
| `pubpilot health [pkg]` | `package_health` | No | Live pub.dev score, advisories, publisher, versions |
| `pubpilot search <q>` | `pub_search` | No | Search pub.dev with scores & versions |
| `pubpilot auth status` | `auth_status` | No | Credential metadata, CI/OIDC detection (no secrets) |
| `pubpilot auth admin-links [pkg]` | `admin_links` | No | Exact pub.dev admin URLs + OIDC/retract/discontinue configs |
| `pubpilot oidc init [--write]` | `oidc_workflow` | Optional (`write`) | Preview or write `.github/workflows/publish.yml` |
| `pubpilot preflight [pkg]` | `preflight_check` | No | Full pre-publish gate suite + `pana`/static score |
| `pubpilot bump <spec> [--apply]` | `bump_version` | Optional (`apply`) | Lossless `pubspec.yaml` + internal deps + `CHANGELOG.md` bump |
| `pubpilot plan` | `release_plan` | No | Wave-ordered release plan, tags, first-publish notices |
| `pubpilot publish [pkg] [--confirm]` | `publish_package` | Gated | OIDC tag push, local gated publish, or CI service-account publish |
| `pubpilot watch <pkg> <ver>` | `watch_version` | No | Poll pub.dev until version (and optionally score) is live |
| `pubpilot mcp [--allow-publish]` | — | — | Start MCP stdio server |
| `pubpilot setup-agents [targets]` | — | Yes (`--dry-run`) | Configure MCP + Skills for 9 AI agents |
| `pubpilot skills <list\|show\|export>` | Resource | Optional | Inspect or export embedded `SKILL.md` skills |
| `pubpilot agent-guide` | Resource | No | Ultra-compact prompt cheat sheet for any LLM |
| `pubpilot schema --json` | — | No | Machine-readable command/flag/exit-code schema |

### MCP Prompts & Resources
- **Prompts:** `audit_release_readiness`, `prepare_release`, `setup_automated_publishing`, `monitor_published_fleet`.
- **Resources:** `pubpilot://guide` (agent guide), `pubpilot://skills/<name>` (each embedded skill).
- **Publish safety in MCP:** `publish_package` is registered with `destructiveHint: true`. Unless started with `--allow-publish` (or `PUBPILOT_ALLOW_PUBLISH=true`), `publish_package` runs in dry-run / plan-only mode and returns the exact human-approval command rather than publishing silently. Even with `--allow-publish`, `confirm: true` AND passing preflight are mandatory.

---

## 6. Universal Cross-Agent Skills & Installer

Four compact, self-contained `SKILL.md` files (following the open Agent Skills spec) are authored under `skills/` and compiled into `lib/src/agents/skills.g.dart` via `dart run tool/gen_skills.dart`:
1. `pubpilot-release` — Complete single-package & multi-package release flow.
2. `pubpilot-audit` — Pre-flight gate & pub.dev score optimization.
3. `pubpilot-oidc` — Zero-secret GitHub Actions OIDC & GCP setup + web admin handoffs.
4. `pubpilot-cli` — Shell-only / non-MCP / CI agent workflow.

`pubpilot setup-agents` safely writes MCP config (preserving all existing keys/tables; refusing malformed JSON/TOML rather than corrupting user configs) and installs the 4 skills for:
- `claude` (`.mcp.json` + `.claude/skills/`)
- `codex` (`.codex/config.toml` + `.agents/skills/`)
- `cursor` (`.cursor/mcp.json` + `.cursor/skills/`)
- `antigravity` (`~/.gemini/antigravity/mcp_config.json` / `.agent/skills/` + `~/.gemini/config/skills/`)
- `gemini` (`.gemini/settings.json` + `.gemini/skills/`)
- `vscode` (`.vscode/mcp.json` using `servers` key + `.github/skills/`)
- `windsurf` (`.windsurf/mcp.json` + `.windsurf/skills/`)
- `opencode` (`opencode.json` using `mcp` key + `.agents/skills/`)
- `cline` (`.roo/mcp.json` + `.agents/skills/`)

---

## 7. Testing & Verification Strategy

- **Unit tests:** `Redactor`, `DiskCache`, `WorkspaceResolver` (single, pub workspace, Melos, cycles, constraint mismatches), `PubDevClient` (mock HTTP client, caching, retries, 404 first-publish, `watchVersion`), `AuthInspector` (macOS/Linux/Windows credential paths, expiry, zero secret leakage), `DryRunParser`, `PanaRunner` (real JSON parse + fallback rubric), `VersionBumper` (lossless `yaml_edit` preserving comments + changelog promotion), `OidcGenerator`, `ReleasePlanner`, `PublisherService` (all 3 modes + gate blocking + first-publish guard), `AgentSetup` (JSON/TOML non-destructive merging + malformed-file refusal).
- **Protocol & CLI tests:** End-to-end `PubpilotMcpServer` tests over in-memory `StreamChannel` (tool listing, prompt listing, resource reading, read-only & gated-publish behavior, error framing), CLI command runner tests (`--json`, exit codes, `schema --json`, `agent-guide`).
- **Dogfooding & real-world validation:** Run compiled native binary against `/Users/ali/Works/pubpilot` itself and read-only against `/Users/ali/Works/logspy` (5-package workspace) to verify real wave ordering, preflight, and startup speed.
